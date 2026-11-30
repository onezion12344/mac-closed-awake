import Foundation

public protocol HelperSending: Sendable {
    func send(_ command: String) async throws -> String
}

public enum HelperError: LocalizedError, Equatable {
    case notRunning
    case timeout
    case invalidResponse(String)
    case command(String)
    case socket(String)

    public var errorDescription: String? {
        switch self {
        case .notRunning:
            return "MacClosedAwake helper is not running. Open the app to install or repair it."
        case .timeout:
            return "MacClosedAwake helper timed out."
        case .invalidResponse(let reply):
            return "Unexpected helper response: \(reply)"
        case .command(let detail):
            return detail
        case .socket(let detail):
            return "Helper socket error: \(detail)"
        }
    }
}

/// Line-for-line client for the socket protocol the Electron helper, MCP server
/// and skill already speak: connect, write one command, half-close, read to EOF.
public struct HelperClient: HelperSending, Sendable {
    public static let defaultSocketPath = "/tmp/com.mca.helper.sock"

    public let socketPath: String
    public let timeout: TimeInterval

    public init(socketPath: String = HelperClient.defaultSocketPath, timeout: TimeInterval = 5) {
        self.socketPath = socketPath
        self.timeout = timeout
    }

    public func send(_ command: String) async throws -> String {
        let path = socketPath
        let timeout = timeout
        return try await Task.detached(priority: .utility) {
            try Self.sendSync(command, path: path, timeout: timeout)
        }.value
    }

    /// Sends STATUS and converts the protocol's one-character reply into a Bool.
    public func sleepDisabled() async throws -> Bool {
        try Self.parseFlag(try await send("STATUS"))
    }

    public func lowPowerMode() async throws -> Bool {
        try Self.parseFlag(try await send("LOWPOWER_STATUS"))
    }

    public static func parseFlag(_ reply: String) throws -> Bool {
        switch reply.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "1": return true
        case "0": return false
        default: throw HelperError.invalidResponse(reply)
        }
    }

    private static func sendSync(_ command: String, path: String, timeout: TimeInterval) throws -> String {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw HelperError.socket(String(cString: strerror(errno))) }
        defer { close(fd) }

        var tv = timeval(
            tv_sec: Int(timeout),
            tv_usec: suseconds_t((timeout - floor(timeout)) * 1_000_000)
        )
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw HelperError.socket("socket path too long")
        }
        bytes.withUnsafeBytes { source in
            withUnsafeMutableBytes(of: &address.sun_path) { destination in
                destination.copyMemory(from: source)
            }
        }
        let length = socklen_t(MemoryLayout<sa_family_t>.size + bytes.count)
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, length)
            }
        }
        guard connected == 0 else {
            if errno == ENOENT || errno == ECONNREFUSED || errno == ENXIO {
                throw HelperError.notRunning
            }
            throw HelperError.socket(String(cString: strerror(errno)))
        }

        let payload = Array(command.utf8)
        var written = 0
        while written < payload.count {
            let count = payload.withUnsafeBytes { raw in
                write(fd, raw.baseAddress!.advanced(by: written), payload.count - written)
            }
            if count <= 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK { throw HelperError.timeout }
                throw HelperError.socket(String(cString: strerror(errno)))
            }
            written += count
        }
        shutdown(fd, Int32(SHUT_WR))

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count == 0 { break }
            if count < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK { throw HelperError.timeout }
                throw HelperError.socket(String(cString: strerror(errno)))
            }
            data.append(buffer, count: count)
        }
        guard let reply = String(data: data, encoding: .utf8) else {
            throw HelperError.invalidResponse("<non-UTF-8>")
        }
        return try parseResponse(reply)
    }

    static func parseResponse(_ reply: String) throws -> String {
        let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("ERR") else { return trimmed }
        let detail = trimmed.dropFirst(3).trimmingCharacters(
            in: CharacterSet(charactersIn: ": ")
                .union(.whitespacesAndNewlines)
        )
        throw HelperError.command(
            detail.isEmpty ? "MacClosedAwake helper rejected the command." : detail
        )
    }
}
