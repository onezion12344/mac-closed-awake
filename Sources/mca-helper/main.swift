import Darwin
import Foundation

private var socketPath = "/tmp/com.mca.helper.sock"
private let version = "3.0.0"

private var serverFD: Int32 = -1
private var signalSources: [DispatchSourceSignal] = []

private func pidFileURL() -> URL {
    FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".mca/mca-helper.pid")
}

private func log(_ message: String) {
    FileHandle.standardError.write(Data("[mca-helper] \(message)\n".utf8))
}

private func pmset(_ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
    process.arguments = ["-n", "/usr/bin/pmset"] + arguments
    let output = Pipe()
    let errors = Pipe()
    process.standardOutput = output
    process.standardError = errors
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    let errorData = errors.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        let detail = String(decoding: errorData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        throw NSError(
            domain: "mca-helper",
            code: Int(process.terminationStatus),
            userInfo: [NSLocalizedDescriptionKey: detail.isEmpty ? "pmset failed" : detail]
        )
    }
    return String(decoding: data, as: UTF8.self)
}

private func value(in output: String, for key: String) -> String? {
    for line in output.split(separator: "\n") {
        let fields = line.split(whereSeparator: \.isWhitespace)
        if fields.first == Substring(key), fields.count >= 2 {
            return String(fields[1])
        }
    }
    return nil
}

private func handle(_ command: String) -> String {
    switch command {
    case "ENABLE":
        return run("OK") { try pmset(["-a", "disablesleep", "0"]) }
    case "DISABLE":
        return run("OK") { try pmset(["-a", "disablesleep", "1"]) }
    case "STATUS":
        do {
            let output = try pmset(["-g"])
            return value(in: output, for: "SleepDisabled") ?? "ERR: SleepDisabled missing"
        } catch {
            return "ERR: \(error.localizedDescription)"
        }
    case "LOWPOWER_ON":
        return run("OK") { try pmset(["-a", "lowpowermode", "1"]) }
    case "LOWPOWER_OFF":
        return run("OK") { try pmset(["-a", "lowpowermode", "0"]) }
    case "LOWPOWER_STATUS":
        do {
            let output = try pmset(["-g"])
            return value(in: output, for: "lowpowermode") ?? "ERR: lowpowermode missing"
        } catch {
            return "ERR: \(error.localizedDescription)"
        }
    case "SLEEPNOW":
        return run("OK") { try pmset(["sleepnow"]) }
    default:
        return "ERR"
    }
}

private func run(_ success: String, _ body: () throws -> String) -> String {
    do {
        _ = try body()
        return success
    } catch {
        return "ERR: \(error.localizedDescription)"
    }
}

private func writeAll(_ text: String, to fd: Int32) {
    let bytes = Array(text.utf8)
    var offset = 0
    while offset < bytes.count {
        let written = bytes.withUnsafeBytes { raw in
            write(fd, raw.baseAddress!.advanced(by: offset), bytes.count - offset)
        }
        guard written > 0 else { return }
        offset += written
    }
}

private func serve(_ client: Int32) {
    defer { close(client) }
    var tv = timeval(tv_sec: 30, tv_usec: 0)
    setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
        let count = read(client, &buffer, buffer.count)
        if count <= 0 { break }
        data.append(buffer, count: count)
    }
    let command = String(decoding: data, as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    writeAll(handle(command), to: client)
}

private func acceptLoop() {
    while true {
        let client = accept(serverFD, nil, nil)
        if client < 0 {
            if errno == EINTR { continue }
            break
        }
        // One client that connects and never writes must not block every
        // other command for the 30 s receive timeout. 1.12's Node server was
        // concurrent per connection; match it.
        DispatchQueue.global(qos: .utility).async {
            serve(client)
        }
    }
}

/// True when the socket path still names the socket this process bound.
///
/// During an upgrade the new helper unlinks the old path and binds its own.
/// The old helper's SIGTERM handler must not then delete the new helper's
/// socket, which would leave a running daemon nobody can reach.
private func ownsSocketPath() -> Bool {
    guard serverFD >= 0 else { return false }
    var pathInfo = stat()
    var socketInfo = stat()
    guard lstat(socketPath, &pathInfo) == 0, fstat(serverFD, &socketInfo) == 0 else {
        return false
    }
    return pathInfo.st_dev == socketInfo.st_dev && pathInfo.st_ino == socketInfo.st_ino
}

private func shutdownHelper() {
    if serverFD >= 0 {
        if ownsSocketPath() { unlink(socketPath) }
        close(serverFD)
        serverFD = -1
    }
    if socketPath == "/tmp/com.mca.helper.sock" {
        try? FileManager.default.removeItem(at: pidFileURL())
    }
    exit(0)
}

private func installSignalHandlers() {
    for sig in [SIGTERM, SIGINT] {
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        source.setEventHandler { shutdownHelper() }
        source.resume()
        signalSources.append(source)
    }
}

private func runHelper() -> Never {
    let arguments = CommandLine.arguments
    if arguments.contains("--version") {
        print("mca-helper \(version)")
        exit(0)
    }
    if let index = arguments.firstIndex(of: "--socket"), index + 1 < arguments.count {
        socketPath = arguments[index + 1]
    }
    let usesDefaultSocket = socketPath == "/tmp/com.mca.helper.sock"

    installSignalHandlers()
    umask(0o077)
    unlink(socketPath)

    serverFD = socket(AF_UNIX, SOCK_STREAM, 0)
    guard serverFD >= 0 else {
        log("socket() failed: \(String(cString: strerror(errno)))")
        exit(1)
    }
    var reuse: Int32 = 1
    setsockopt(serverFD, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(socketPath.utf8CString)
    bytes.withUnsafeBytes { source in
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            destination.copyMemory(from: source)
        }
    }
    let length = socklen_t(MemoryLayout<sa_family_t>.size + bytes.count)
    let bound = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(serverFD, $0, length)
        }
    }
    guard bound == 0 else {
        log("bind failed: \(String(cString: strerror(errno)))")
        exit(1)
    }
    chmod(socketPath, 0o600)
    guard listen(serverFD, 16) == 0 else {
        log("listen failed: \(String(cString: strerror(errno)))")
        exit(1)
    }

    if usesDefaultSocket {
        let pidURL = pidFileURL()
        try? FileManager.default.createDirectory(at: pidURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? String(ProcessInfo.processInfo.processIdentifier).write(to: pidURL, atomically: true, encoding: .utf8)
    }
    log("listening on \(socketPath), pid \(ProcessInfo.processInfo.processIdentifier)")

    DispatchQueue.global(qos: .utility).async {
        acceptLoop()
    }
    dispatchMain()
}

runHelper()
