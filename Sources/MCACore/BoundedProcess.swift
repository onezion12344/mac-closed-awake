import Darwin
import Foundation

public enum BoundedProcessError: LocalizedError, Equatable {
    case timedOut(TimeInterval)
    case failed(status: Int32, message: String)

    public var errorDescription: String? {
        switch self {
        case .timedOut(let seconds):
            return "Command timed out after \(Int(seconds)) s."
        case .failed(_, let message):
            return message.isEmpty ? "Command failed." : message
        }
    }
}

public struct BoundedProcessResult: Equatable, Sendable {
    public let status: Int32
    public let stdout: String
    public let stderr: String

    public init(status: Int32, stdout: String, stderr: String) {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }
}

/// Runs a short-lived command and kills it, with its children, when it
/// outlives the deadline. Small-output commands only: stdout and stderr are
/// collected after exit.
public enum BoundedProcess {
    public static func run(
        executable: String,
        arguments: [String],
        timeout: TimeInterval
    ) throws -> BoundedProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors

        let finished = DispatchGroup()
        finished.enter()
        process.terminationHandler = { _ in finished.leave() }
        do {
            try process.run()
        } catch {
            throw BoundedProcessError.failed(status: -1, message: error.localizedDescription)
        }

        if finished.wait(timeout: .now() + .milliseconds(Int(timeout * 1000))) == .timedOut {
            signalTree(of: process.processIdentifier, signal: SIGTERM)
            if finished.wait(timeout: .now() + .seconds(1)) == .timedOut {
                signalTree(of: process.processIdentifier, signal: SIGKILL)
                _ = finished.wait(timeout: .now() + .seconds(1))
            }
            // Descendants may still hold the pipe, so do not drain it here.
            try? output.fileHandleForReading.close()
            try? errors.fileHandleForReading.close()
            throw BoundedProcessError.timedOut(timeout)
        }

        let stdout = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let stderr = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let status = process.terminationStatus
        guard status == 0 else {
            throw BoundedProcessError.failed(status: status, message: stderr)
        }
        return BoundedProcessResult(status: status, stdout: stdout, stderr: stderr)
    }

    private static func signalTree(of root: pid_t, signal: Int32) {
        guard root > 1 else { return }
        let own = getpid()
        for pid in LibprocProcessTree().descendants(of: root) where pid > 1 && pid != own {
            _ = kill(pid, signal)
        }
    }
}
