import Darwin
import Foundation
import Testing
@testable import MCACore

@Suite("Agent source")
struct AgentSourceTests {
    @Test("the process environment is readable for the current uid")
    func environment() {
        let env = LibprocProcessEnvironment().environment(of: getpid())
        #expect(env["HOME"] != nil || env["PATH"] != nil)
        #expect(env["PATH"]?.isEmpty == false)
    }

    @Test("a missing pid yields an empty environment, not a crash")
    func missingPid() {
        #expect(LibprocProcessEnvironment().environment(of: 0).isEmpty)
        #expect(LibprocProcessEnvironment().environment(of: 999_999).isEmpty)
    }

    @Test("an agent session carries a source app and project")
    func sessionFields() {
        let session = AgentSession(
            id: "1:1",
            rootPid: 1,
            startedAt: nil,
            harness: .claude,
            executable: "/usr/local/bin/claude",
            projectPath: "/Users/me/orca/projects/demo",
            projectName: "demo",
            sourceName: "Orca",
            sourceBundleId: "com.stablyai.orca",
            pids: [1],
            cpu: 0,
            memoryMB: 10
        )
        #expect(session.sourceName == "Orca")
        #expect(session.sourceBundleId == "com.stablyai.orca")
        #expect(session.projectName == "demo")
    }
}
