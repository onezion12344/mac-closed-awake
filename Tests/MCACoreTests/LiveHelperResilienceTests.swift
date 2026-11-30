import Darwin
import Foundation
import Testing
@testable import MCACore

/// Exercises the shipped helper process, not a fake. `scripts/test.sh` builds
/// it and supplies the path; direct `swift test` runs skip these live tests.
@Suite("Live helper resilience")
struct LiveHelperResilienceTests {
    private func startHelper() throws -> (Process, String) {
        guard let binary = ProcessInfo.processInfo.environment["MCA_HELPER_TEST_BINARY"] else {
            throw HelperTestError.missingBinary
        }
        // /tmp keeps the path inside sockaddr_un's 104-byte sun_path. The
        // per-user temporary directory can exceed it and make bind() fail.
        let socket = "/tmp/mca-live-\(UUID().uuidString).sock"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["--socket", socket]
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        do {
            for _ in 0..<1000 {
                if !process.isRunning {
                    let detail = String(
                        decoding: errors.fileHandleForReading.readDataToEndOfFile(),
                        as: UTF8.self
                    ).trimmingCharacters(in: .whitespacesAndNewlines)
                    throw HelperTestError.helperExited(detail)
                }
                if FileManager.default.fileExists(atPath: socket) {
                    // bind() creates the path just before listen(). Retry the
                    // connection so this test does not race that tiny window.
                    for _ in 0..<1000 {
                        if let fd = try? connect(to: socket) {
                            close(fd)
                            return (process, socket)
                        }
                        usleep(5_000)
                    }
                }
                usleep(5_000)
            }
            throw HelperTestError.socketNotReady
        } catch {
            stop(process, socket: socket)
            throw error
        }
    }

    private func stop(_ process: Process, socket: String) {
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
        try? FileManager.default.removeItem(atPath: socket)
    }

    private func connect(to path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw HelperTestError.socketFailed }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            close(fd)
            throw HelperTestError.socketFailed
        }
        bytes.withUnsafeBytes { source in
            withUnsafeMutableBytes(of: &address.sun_path) { destination in
                destination.copyMemory(from: source)
            }
        }
        let length = socklen_t(MemoryLayout<sa_family_t>.size + bytes.count)
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, length)
            }
        }
        guard connected == 0 else {
            close(fd)
            throw HelperTestError.socketFailed
        }
        return fd
    }

    @Test("A client disconnect does not kill the helper with SIGPIPE")
    func disconnectDoesNotKillHelper() async throws {
        guard ProcessInfo.processInfo.environment["MCA_HELPER_TEST_BINARY"] != nil else { return }
        let (process, path) = try startHelper()
        defer { stop(process, socket: path) }

        let fd = try connect(to: path)
        // Freeze the daemon after accept but before it can answer. The command
        // is then delivered to a peer that has already closed, forcing the
        // reply write to hit EPIPE instead of relying on a timing race.
        guard kill(process.processIdentifier, SIGSTOP) == 0 else {
            close(fd)
            throw HelperTestError.signalFailed
        }
        guard write(fd, "STATUS\n", 7) == 7 else {
            kill(process.processIdentifier, SIGCONT)
            close(fd)
            throw HelperTestError.writeFailed
        }
        shutdown(fd, SHUT_WR)
        close(fd)
        guard kill(process.processIdentifier, SIGCONT) == 0 else {
            throw HelperTestError.signalFailed
        }

        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(process.isRunning)
        guard process.isRunning else { return }
        let reply = try await HelperClient(socketPath: path, timeout: 2).send("STATUS")
        #expect(reply == "0" || reply == "1")
    }
}

private enum HelperTestError: Error {
    case missingBinary
    case helperExited(String)
    case socketNotReady
    case socketFailed
    case signalFailed
    case writeFailed
}
