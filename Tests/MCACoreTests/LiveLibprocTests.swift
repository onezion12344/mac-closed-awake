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

    /// The regression that made a frozen terminal need a restart: freeze used
    /// the panel's snapshot, so a shell child outside the app bundle was never
    /// stopped; thaw then had no record of it. This runs the real signals on a
    /// synthetic app bundle whose child is `/bin/sleep` — a path the label
    /// filter hides, exactly like a terminal's shells.
    @Test("Live freeze stops the whole tree and thaw resumes it")
    func liveFreezeTree() async throws {
        // Not under /var or /private: `proc_pidpath` canonicalises those to
        // /private/..., which the system-path filter deliberately hides.
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".mca-freeze-live-\(UUID().uuidString)", isDirectory: true)
        let macos = dir.appendingPathComponent("MCAFreezeTest.app/Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // A copied Apple platform binary is killed by the kernel; compile our
        // own tiny parent that forks two children, like a terminal session.
        let source = macos.appendingPathComponent("main.c")
        try """
        #include <unistd.h>
        #include <sys/wait.h>
        int main(void) {
            if (fork() == 0) { execl("/bin/sleep", "sleep", "30", (char *)0); _exit(1); }
            if (fork() == 0) { execl("/bin/sleep", "sleep", "30", (char *)0); _exit(1); }
            wait(0);
            wait(0);
            return 0;
        }
        """.write(to: source, atomically: true, encoding: .utf8)
        let executable = macos.appendingPathComponent("MCAFreezeTest")
        let compile = Process()
        compile.executableURL = URL(fileURLWithPath: "/usr/bin/cc")
        compile.arguments = ["-O0", "-o", executable.path, source.path]
        try compile.run()
        compile.waitUntilExit()
        #expect(compile.terminationStatus == 0)

        let parent = Process()
        parent.executableURL = executable
        try parent.run()
        let parentPid = parent.processIdentifier
        var tree = Set<pid_t>([parentPid])
        defer {
            // Re-enumerate: a failed freeze may have left processes that were
            // not in the first snapshot stopped.
            var all = tree
            all.formUnion(LibprocProcessTree().descendants(of: parentPid))
            for pid in all {
                _ = Darwin.kill(pid, SIGCONT)
                _ = Darwin.kill(pid, SIGKILL)
            }
            if parent.isRunning { parent.terminate() }
        }

        // Wait for the shell to fork its children; a fresh `sh -c` may take a
        // few milliseconds.
        for _ in 0 ..< 100 {
            tree = LibprocProcessTree().descendants(of: parentPid)
            if tree.count >= 2 { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(tree.count >= 2)

        let listing = LibprocProcessListing()
        let sampler = Sampler(
            listing: listing,
            metrics: NativeSystemMetrics(),
            frozenURL: dir.appendingPathComponent("frozen.json"),
            signaler: { Sampler.signal($0, $1) },
            thawOnInit: false
        )
        let snapshot = await sampler.snapshot()
        guard let app = snapshot.apps.first(where: { $0.name == "MCAFreezeTest" }) else {
            Issue.record("the synthetic app bundle was not sampled")
            return
        }

        let frozen = await sampler.freeze(app)
        #expect(frozen.ok)
        #expect(frozen.procs >= tree.count)
        for pid in tree {
            #expect(listing.record(for: pid)?.status == 4)
        }

        let thawed = await sampler.thaw(name: app.name)
        #expect(thawed.ok)
        for pid in tree {
            #expect(listing.record(for: pid)?.status != 4)
        }
    }
}
