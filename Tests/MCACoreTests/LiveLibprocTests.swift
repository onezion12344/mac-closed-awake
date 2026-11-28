import Darwin
import Foundation
import Testing
@testable import MCACore

/// Live libproc checks. These call the real kernel APIs — no fakes — because a
/// wrong buffer cast for `proc_pid_rusage` crashes the process with a stack
/// canary failure instead of returning an error, which a fake cannot catch.
struct LiveLibprocTests {
    @Test("Live libproc reports a real footprint for our own process")
    func ownProcessFootprint() {
        let listing = LibprocProcessListing()
        let pid = getpid()
        let record = listing.record(for: pid)
        #expect(record != nil)
        guard let record else { return }
        #expect(record.pid == pid)
        #expect(record.footprintBytes > 0)
        #expect(record.residentBytes > 0)
        #expect(record.path.isEmpty == false)
        #expect(record.status == 2 || record.status == 4)
    }

    @Test("Live process list contains our own pid")
    func processListContainsSelf() {
        let listing = LibprocProcessListing()
        let pids = listing.allPids()
        #expect(pids.contains(getpid()))
        #expect(pids.count > 1)
    }

    /// A single child is the case that exposed the old `proc_listchildpids`
    /// misread: one child used to look like zero, so an app with fewer than
    /// four helpers was never controlled at all.
    @Test("Live process tree finds a child process")
    func childIsFound() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["20"]
        try child.run()
        defer { if child.isRunning { child.terminate() } }

        let tree = LibprocProcessTree().descendants(of: getpid())
        #expect(tree.contains(getpid()))
        #expect(tree.contains(child.processIdentifier))
    }
}
