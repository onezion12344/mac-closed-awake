import Foundation
import Testing
@testable import MCACore

@Suite("Bounded process")
struct BoundedProcessTests {
    @Test("A stalled command is killed at its deadline and reports a timeout")
    func timeoutKillsCommand() throws {
        let started = ContinuousClock.now
        do {
            _ = try BoundedProcess.run(
                executable: "/bin/sleep",
                arguments: ["30"],
                timeout: 0.25
            )
            Issue.record("A 30 s sleep returned before its deadline")
        } catch let error as BoundedProcessError {
            guard case .timedOut(let seconds) = error else {
                Issue.record("Expected a timeout, got \(error)")
                return
            }
            #expect(seconds == 0.25)
        }
        #expect(started.duration(to: .now) < .seconds(2))
    }

    @Test("Standard output and a zero status are returned")
    func capturesOutput() throws {
        let result = try BoundedProcess.run(
            executable: "/bin/echo",
            arguments: ["hello"],
            timeout: 2
        )
        #expect(result.status == 0)
        #expect(result.stdout == "hello\n")
        #expect(result.stderr == "")
    }

    @Test("A non-zero status surfaces the command's error text")
    func reportsFailure() throws {
        do {
            _ = try BoundedProcess.run(
                executable: "/bin/sh",
                arguments: ["-c", "printf 'nope\\n' >&2; exit 7"],
                timeout: 2
            )
            Issue.record("A failing command was reported as success")
        } catch let error as BoundedProcessError {
            guard case .failed(let status, let message) = error else {
                Issue.record("Expected a command failure, got \(error)")
                return
            }
            #expect(status == 7)
            #expect(message == "nope")
        }
    }
}
