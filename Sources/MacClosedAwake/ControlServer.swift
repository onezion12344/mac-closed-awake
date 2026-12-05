import Darwin
import Foundation

/// A same-user Unix-socket bridge between the app and the MCP server.
///
/// The socket is inside the app-support directory and is chmod 0600; every
/// accepted client is re-checked with `getpeereid`, so another local account
/// cannot drive the app. One request per connection keeps the framing simple:
/// the client writes one JSON line, the server writes one JSON line back.
final class AppControlServer: @unchecked Sendable {
    private let path: String
    private let queue = DispatchQueue(label: "com.onezion.mac-closed-awake.control")
    private let handler: @Sendable (Data) async -> Data
    private let lock = NSLock()
    private var listening = false
    private var listenFD: Int32 = -1

    init(path: URL, handler: @escaping @Sendable (Data) async -> Data) {
        self.path = path.path
        self.handler = handler
    }

    func start() {
        queue.async { [weak self] in self?.run() }
    }

    func stop() {
        lock.lock()
        listening = false
        let fd = listenFD
        listenFD = -1
        lock.unlock()
        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
        unlink(path)
    }

    private func isListening() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return listening
    }

    private func run() {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8CString)
        guard pathBytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            close(fd)
            return
        }
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: pathBytes.count) { destination in
                pathBytes.withUnsafeBufferPointer { source in
                    guard let base = source.baseAddress else { return }
                    destination.update(from: base, count: pathBytes.count)
                }
            }
        }

        // A crash can leave the inode behind; the app is the only owner of this
        // path, so removing a stale socket is safe. A live second instance is
        // prevented by the app's single-instance behaviour.
        unlink(path)
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, size)
            }
        }
        guard bound == 0 else {
            close(fd)
            return
        }
        chmod(path, 0o600)
        guard listen(fd, 16) == 0 else {
            close(fd)
            return
        }

        lock.lock()
        listening = true
        listenFD = fd
        lock.unlock()

        while isListening() {
            let client = accept(fd, nil, nil)
            guard client >= 0 else { break }

            var uid: uid_t = 0
            var gid: gid_t = 0
            guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else {
                close(client)
                continue
            }

            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.serve(client)
            }
        }

        unlink(path)
    }

    private func serve(_ client: Int32) {
        defer { close(client) }
        var timeout = timeval(tv_sec: 60, tv_usec: 0)
        setsockopt(
            client,
            SOL_SOCKET,
            SO_RCVTIMEO,
            &timeout,
            socklen_t(MemoryLayout<timeval>.size)
        )

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < 1_048_576 {
            let count = read(client, &buffer, buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
            if data.contains(0x0A) { break }
        }
        guard let newline = data.firstIndex(of: 0x0A) else { return }
        let line = data[..<newline]

        let semaphore = DispatchSemaphore(value: 0)
        var response = Data()
        Task {
            response = await handler(Data(line))
            semaphore.signal()
        }
        // The handler is on the main actor; do not block the main thread.
        // Waiting is on this background connection thread, which is cheap.
        _ = semaphore.wait(timeout: .now() + 60)
        guard !response.isEmpty else { return }
        var payload = response
        payload.append(0x0A)
        payload.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = write(client, base.advanced(by: offset), raw.count - offset)
                guard written > 0 else { return }
                offset += written
            }
        }
    }
}
