import Foundation
import Testing
@testable import MCACore

// MARK: - Doubles

private struct AgentFakeListing: ProcessListing {
    var records: [pid_t: ProcessRecord] = [:]
    var parents: [pid_t: pid_t] = [:]

    func allPids() -> [pid_t] { records.keys.sorted() }
    func record(for pid: pid_t) -> ProcessRecord? { records[pid] }
    func parent(of pid: pid_t) -> pid_t? { parents[pid] }
}

private struct AgentFakeCwd: ProcessCwdReading {
    var map: [pid_t: String] = [:]
    func cwd(of pid: pid_t) -> String? { map[pid] }
}

private final class AgentFakeTree: ProcessTreeReading, @unchecked Sendable {
    var map: [pid_t: Set<pid_t>]

    init(_ map: [pid_t: Set<pid_t>]) { self.map = map }

    func descendants(of root: pid_t) -> Set<pid_t> { map[root] ?? [root] }
}

private final class AgentFakeReader: AgentSessionReading, @unchecked Sendable {
    var stored: [AgentSession]

    init(_ sessions: [AgentSession]) { self.stored = sessions }

    func sessions() -> [AgentSession] { stored }
}

private final class AgentRecordingRunner: TaskpolicyRunning, @unchecked Sendable {
    struct Call: Equatable {
        let mode: RuleMode
        let pid: pid_t
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    var succeeds = true

    func apply(_ mode: RuleMode, to pid: pid_t) async -> Bool {
        lock.withLock {
            recorded.append(Call(mode: mode, pid: pid))
            return succeeds
        }
    }

    func applySync(_ mode: RuleMode, to pid: pid_t) -> Bool { false }

    var calls: [Call] { lock.withLock { recorded } }

    func modes(for pid: pid_t) -> [RuleMode] {
        lock.withLock { recorded.filter { $0.pid == pid }.map(\.mode) }
    }
}

// MARK: - Fixtures

private func agentTemporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("MCACoreAgentRules-\(UUID().uuidString)", isDirectory: true)
}

private func agentRecord(
    pid: pid_t,
    path: String,
    footprintMB: UInt64,
    started: Date?
) -> ProcessRecord {
    ProcessRecord(
        pid: pid,
        path: path,
        footprintBytes: footprintMB * 1_048_576,
        residentBytes: 0,
        cpuTimeNanos: 0,
        status: 2,
        priority: 31,
        startedAt: started
    )
}

private func agentSession(
    rootPid: pid_t,
    harness: AgentHarness = .claude,
    projectPath: String,
    startedAt: Date? = Date(timeIntervalSince1970: 1_000_000),
    pids: [pid_t]? = nil,
    memoryMB: Int = 10
) -> AgentSession {
    AgentSession(
        id: AgentSession.identifier(rootPid: rootPid, startedAt: startedAt),
        rootPid: rootPid,
        startedAt: startedAt,
        harness: harness,
        executable: "/Users/me/bin/\(harness.rawValue)",
        projectPath: projectPath,
        projectName: AgentProjectPath.name(for: projectPath),
        pids: pids ?? [rootPid],
        cpu: 0,
        memoryMB: memoryMB
    )
}

@MainActor
private func agentStore(
    dir: URL,
    reader: AgentSessionReading,
    tree: ProcessTreeReading,
    runner: TaskpolicyRunning,
    intentsURL: URL? = nil
) -> AgentRulesStore {
    AgentRulesStore(
        rulesURL: dir.appendingPathComponent("agent-rules.json"),
        intentsURL: intentsURL ?? dir.appendingPathComponent("agent-intents.json"),
        reader: reader,
        tree: tree,
        runner: runner
    )
}

private func writeAgentIntents(_ intents: [[String: Any]], to dir: URL) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let data = try JSONSerialization.data(
        withJSONObject: ["version": 1, "intents": intents]
    )
    try data.write(to: dir.appendingPathComponent("agent-intents.json"), options: .atomic)
}

private func agentIntentObject(
    id: String,
    mode: String,
    project: String? = nil,
    harness: String? = nil,
    rootPid: Int? = nil,
    maxConcurrent: Int? = nil,
    ttlSeconds: Int = 600,
    createdAt: Int64 = Int64(Date().timeIntervalSince1970)
) -> [String: Any] {
    var object: [String: Any] = [
        "id": id,
        "mode": mode,
        "ttlSeconds": ttlSeconds,
        "createdAt": createdAt,
    ]
    if let project { object["project"] = project }
    if let harness { object["harness"] = harness }
    if let rootPid { object["rootPid"] = rootPid }
    if let maxConcurrent { object["maxConcurrent"] = maxConcurrent }
    return object
}

// MARK: - Discovery

@Suite("Agent discovery")
struct AgentDiscoveryTests {
    @Test("Harness detection is an exact basename allowlist that strips .exe")
    func harnessDetection() {
        #expect(AgentHarness.detect(executablePath: "/Users/me/bin/claude") == .claude)
        #expect(AgentHarness.detect(executablePath: "/Users/me/bin/Claude.EXE") == .claude)
        #expect(AgentHarness.detect(executablePath: "/Users/me/bin/codex") == .codex)
        #expect(AgentHarness.detect(executablePath: "/opt/homebrew/bin/opencode") == .opencode)
        #expect(AgentHarness.detect(executablePath: "/Users/me/bin/opencode-cli") == nil)
        #expect(AgentHarness.detect(executablePath: "/opt/homebrew/bin/node") == nil)
        #expect(AgentHarness.detect(executablePath: "") == nil)
    }

    @Test("Discovery takes the topmost harness root, groups descendants, and ignores other processes")
    func discovery() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let records: [pid_t: ProcessRecord] = [
            100: agentRecord(
                pid: 100,
                path: "/Users/me/bin/claude.exe",
                footprintMB: 100,
                started: start
            ),
            101: agentRecord(
                pid: 101,
                path: "/opt/homebrew/bin/node",
                footprintMB: 30,
                started: start
            ),
            102: agentRecord(
                pid: 102,
                path: "/opt/homebrew/bin/rg",
                footprintMB: 20,
                started: start.addingTimeInterval(5)
            ),
            // A second `claude` inside the first one's tree: same harness,
            // so the topmost process is the only root.
            300: agentRecord(
                pid: 300,
                path: "/Users/me/bin/claude",
                footprintMB: 5,
                started: start
            ),
            400: agentRecord(
                pid: 400,
                path: "/Users/me/bin/codex",
                footprintMB: 40,
                started: start
            ),
            500: agentRecord(
                pid: 500,
                path: "/Users/me/bin/opencode",
                footprintMB: 8,
                started: start
            ),
            600: agentRecord(
                pid: 600,
                path: "/usr/bin/python3",
                footprintMB: 999,
                started: start
            ),
            700: agentRecord(
                pid: 700,
                path: "/Users/me/bin/opencode-cli",
                footprintMB: 7,
                started: start
            ),
        ]
        let listing = AgentFakeListing(
            records: records,
            parents: [100: 1, 101: 100, 102: 101, 300: 100, 400: 1, 500: 1, 600: 1, 700: 600]
        )
        let tree = AgentFakeTree([
            100: [100, 101, 102, 300],
            400: [400],
            500: [500],
        ])
        let cwd = AgentFakeCwd(map: [100: "/Users/me/proj/", 400: "/Users/me/repo", 700: "/elsewhere"])
        let reader = LibprocAgentSessionReader(listing: listing, tree: tree, cwd: cwd)
        let sessions = reader.sessions()

        #expect(sessions.count == 3)
        #expect(sessions.map(\.rootPid) == [100, 400, 500])

        let claude = sessions.first { $0.rootPid == 100 }
        #expect(claude?.harness == .claude)
        #expect(claude?.projectPath == "/Users/me/proj")
        #expect(claude?.projectName == "proj")
        #expect(claude?.pids == [100, 101, 102, 300])
        #expect(claude?.memoryMB == 155)
        #expect(claude?.startedAt == start)
        #expect(claude?.id == AgentSession.identifier(rootPid: 100, startedAt: start))

        #expect(sessions.first { $0.rootPid == 400 }?.harness == .codex)
        // No cwd readable: the session is still listed, with no project.
        #expect(sessions.first { $0.rootPid == 500 }?.projectPath == "")
        #expect(sessions.first { $0.rootPid == 500 }?.projectName == "")
        // The nested claude and the non-allowlisted binaries are not roots.
        #expect(sessions.contains { $0.rootPid == 300 } == false)
        #expect(sessions.contains { $0.rootPid == 600 } == false)
        #expect(sessions.contains { $0.rootPid == 700 } == false)
    }
}

// MARK: - Matching

@Suite("Agent rule matching")
@MainActor
struct AgentRuleMatchingTests {
    @Test("A project rule matches its own path and subdirectories, not name prefixes")
    func projectMatching() async throws {
        let dir = agentTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date(timeIntervalSince1970: 1_000_000)
        let exact = agentSession(rootPid: 100, projectPath: "/repo/a", startedAt: start)
        let sub = agentSession(rootPid: 200, projectPath: "/repo/a/sub", startedAt: start)
        let boundary = agentSession(rootPid: 300, projectPath: "/repo/ab", startedAt: start)
        let runner = AgentRecordingRunner()
        let store = agentStore(
            dir: dir,
            reader: AgentFakeReader([exact, sub, boundary]),
            tree: AgentFakeTree([100: [100], 200: [200, 201], 300: [300]]),
            runner: runner
        )

        // The trailing slash is canonicalised away before matching.
        let result = await store.set(target: .project("/repo/a/"), mode: .eco, isPro: true)
        #expect(result == .ok(.eco))

        let state = store.state(isPro: true)
        let expected = AgentRuleMatch(target: .project("/repo/a"), mode: .eco)
        #expect(state.sessions.first { $0.session.rootPid == 100 }?.match == expected)
        #expect(state.sessions.first { $0.session.rootPid == 200 }?.match == expected)
        #expect(state.sessions.first { $0.session.rootPid == 300 }?.match == nil)
        #expect(runner.modes(for: 201) == [.eco])
        #expect(runner.modes(for: 300).isEmpty)
    }

    @Test("A harness rule matches only that executable signature")
    func harnessMatching() async throws {
        let dir = agentTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date(timeIntervalSince1970: 1_000_000)
        let claude = agentSession(
            rootPid: 100,
            harness: .claude,
            projectPath: "/repo/a",
            startedAt: start
        )
        let codex = agentSession(
            rootPid: 200,
            harness: .codex,
            projectPath: "/repo/b",
            startedAt: start
        )
        let runner = AgentRecordingRunner()
        let store = agentStore(
            dir: dir,
            reader: AgentFakeReader([claude, codex]),
            tree: AgentFakeTree([100: [100], 200: [200]]),
            runner: runner
        )

        let result = await store.set(target: .harness("Codex"), mode: .eco, isPro: true)
        #expect(result == .ok(.eco))

        let state = store.state(isPro: true)
        #expect(
            state.sessions.first { $0.session.rootPid == 200 }?.match
                == AgentRuleMatch(target: .harness("codex"), mode: .eco)
        )
        #expect(state.sessions.first { $0.session.rootPid == 100 }?.match == nil)
        #expect(runner.modes(for: 200) == [.eco])
        #expect(runner.modes(for: 100).isEmpty)
    }

    @Test("Session beats project beats harness; removing the session rule reveals the project rule")
    func precedence() async throws {
        let dir = agentTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date(timeIntervalSince1970: 1_000_000)
        let ruled = agentSession(
            rootPid: 100,
            harness: .claude,
            projectPath: "/repo/a",
            startedAt: start
        )
        let other = agentSession(
            rootPid: 200,
            harness: .claude,
            projectPath: "/repo/b",
            startedAt: start
        )
        let runner = AgentRecordingRunner()
        let store = agentStore(
            dir: dir,
            reader: AgentFakeReader([ruled, other]),
            tree: AgentFakeTree([100: [100], 200: [200]]),
            runner: runner
        )

        #expect(await store.set(target: .harness("claude"), mode: .eco, isPro: true) == .ok(.eco))
        #expect(await store.set(target: .project("/repo/a"), mode: .full, isPro: true) == .ok(.full))
        let sessionResult = await store.set(target: .session(ruled.id), mode: .eco, isPro: true)
        #expect(sessionResult == .ok(.eco))

        var state = store.state(isPro: true)
        #expect(
            state.sessions.first { $0.session.rootPid == 100 }?.match
                == AgentRuleMatch(target: .session(ruled.id), mode: .eco)
        )
        #expect(
            state.sessions.first { $0.session.rootPid == 200 }?.match
                == AgentRuleMatch(target: .harness("claude"), mode: .eco)
        )
        #expect(runner.modes(for: 100).last == .eco)
        #expect(runner.modes(for: 200).last == .eco)

        let removed = await store.remove(target: .session(ruled.id))
        #expect(removed)
        state = store.state(isPro: true)
        #expect(
            state.sessions.first { $0.session.rootPid == 100 }?.match
                == AgentRuleMatch(target: .project("/repo/a"), mode: .full)
        )
        #expect(runner.modes(for: 100).last == .full)
    }
}

// MARK: - Enforcement

@Suite("Agent rule enforcement")
@MainActor
struct AgentRuleEnforcementTests {
    @Test("Every tick re-walks the session tree, and removal restores every pid")
    func rewalkAndRestore() async throws {
        let dir = agentTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date(timeIntervalSince1970: 1_000_000)
        let session = agentSession(rootPid: 100, projectPath: "/repo/a", startedAt: start)
        let runner = AgentRecordingRunner()
        let tree = AgentFakeTree([100: [100, 101]])
        let store = agentStore(
            dir: dir,
            reader: AgentFakeReader([session]),
            tree: tree,
            runner: runner
        )

        #expect(await store.set(target: .project("/repo/a"), mode: .eco, isPro: true) == .ok(.eco))
        #expect(runner.modes(for: 100) == [.eco])
        #expect(runner.modes(for: 101) == [.eco])

        // The harness spawned a helper after the rule was set.
        tree.map[100] = [100, 101, 102]
        await store.tick()
        #expect(runner.modes(for: 102) == [.eco])
        #expect(store.controlled[session.id]?.pids == Set([100, 101, 102]))

        // Removing the rule promotes the whole set, not just the root.
        let removed = await store.remove(target: .project("/repo/a"))
        #expect(removed)
        #expect(runner.modes(for: 100).last == .full)
        #expect(runner.modes(for: 102).last == .full)
        #expect(store.controlled.isEmpty)
        #expect(store.lastApplied.isEmpty)
    }

    @Test("A session that exits has its pids promoted on the next tick")
    func sessionExitRestores() async throws {
        let dir = agentTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date(timeIntervalSince1970: 1_000_000)
        let session = agentSession(rootPid: 100, projectPath: "/repo/a", startedAt: start)
        let runner = AgentRecordingRunner()
        let reader = AgentFakeReader([session])
        let store = agentStore(
            dir: dir,
            reader: reader,
            tree: AgentFakeTree([100: [100, 101]]),
            runner: runner
        )

        #expect(await store.set(target: .project("/repo/a"), mode: .eco, isPro: true) == .ok(.eco))
        #expect(store.lastApplied[101] == .eco)

        reader.stored = []
        await store.tick()
        #expect(runner.modes(for: 100).last == .full)
        #expect(runner.modes(for: 101).last == .full)
        #expect(store.controlled.isEmpty)
        #expect(store.lastApplied.isEmpty)
        #expect(store.sessions.isEmpty)
    }

    @Test("restoreAll promotes everything and clears bookkeeping")
    func restoreAllPromotes() async throws {
        let dir = agentTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date(timeIntervalSince1970: 1_000_000)
        let session = agentSession(rootPid: 100, projectPath: "/repo/a", startedAt: start)
        let runner = AgentRecordingRunner()
        let store = agentStore(
            dir: dir,
            reader: AgentFakeReader([session]),
            tree: AgentFakeTree([100: [100, 101]]),
            runner: runner
        )

        #expect(await store.set(target: .project("/repo/a"), mode: .eco, isPro: true) == .ok(.eco))
        #expect(store.controlled.count == 1)

        await store.restoreAll()
        #expect(runner.modes(for: 100).last == .full)
        #expect(runner.modes(for: 101).last == .full)
        #expect(store.controlled.isEmpty)
        #expect(store.lastApplied.isEmpty)
        // The persisted rule survives the quit path.
        #expect(store.document.rules.count == 1)
    }
}

// MARK: - Persistence

@Suite("Agent rule persistence")
@MainActor
struct AgentRulePersistenceTests {
    @Test("Project and harness rules persist; session rules never reach the file")
    func persistenceRoundTrip() async throws {
        let dir = agentTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date(timeIntervalSince1970: 1_000_000)
        let session = agentSession(rootPid: 100, projectPath: "/repo/a", startedAt: start)
        let runner = AgentRecordingRunner()
        let store = agentStore(
            dir: dir,
            reader: AgentFakeReader([session]),
            tree: AgentFakeTree([100: [100]]),
            runner: runner
        )

        #expect(await store.set(target: .project("/repo/a"), mode: .eco, isPro: true) == .ok(.eco))
        #expect(await store.set(target: .harness("claude"), mode: .full, isPro: true) == .ok(.full))
        #expect(await store.set(target: .session(session.id), mode: .eco, isPro: true) == .ok(.eco))

        let data = try Data(contentsOf: store.rulesURL)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let raw = try #require(object)
        let fileRules = try #require(raw["rules"] as? [[String: Any]])
        #expect(fileRules.count == 2)
        #expect(fileRules.contains { $0["target"] as? String == "session" } == false)
        #expect(fileRules.contains {
            $0["target"] as? String == "project" && $0["value"] as? String == "/repo/a"
        })
        #expect(fileRules.contains {
            $0["target"] as? String == "harness" && $0["value"] as? String == "claude"
        })

        let restarted = agentStore(
            dir: dir,
            reader: AgentFakeReader([session]),
            tree: AgentFakeTree([100: [100]]),
            runner: AgentRecordingRunner()
        )
        #expect(restarted.document.rules.count == 2)
        #expect(restarted.sessionRules.isEmpty)
        // Project still wins over harness after a restart.
        #expect(
            restarted.match(for: session)
                == AgentRuleMatch(target: .project("/repo/a"), mode: .eco)
        )
    }

    @Test("Loading drops session targets, invalid modes, and duplicates but keeps Auto")
    func documentLoading() throws {
        let dir = agentTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("agent-rules.json")
        let json: [String: Any] = [
            "version": 1,
            "rules": [
                ["target": "project", "value": "/repo/a/", "mode": "eco"],
                ["target": "harness", "value": "claude", "mode": "auto"],
                ["target": "session", "value": "100:1000000", "mode": "eco"],
                ["target": "harness", "value": "codex", "mode": "full"],
                ["target": "harness", "value": "codex", "mode": "eco"],
                ["target": "project", "value": "", "mode": "eco"],
                ["target": "project", "value": "/ok", "mode": "bogus"],
            ],
        ]
        try JSONSerialization.data(withJSONObject: json).write(to: url)

        let document = AgentRuleDocument.load(from: url)
        #expect(document.rules.count == 3)
        #expect(document.rules.contains {
            $0.target == "project" && $0.value == "/repo/a" && $0.mode == .eco
        })
        #expect(document.rules.contains {
            $0.target == "harness" && $0.value == "claude" && $0.mode == .auto
        })
        let codex = document.rules.first { $0.target == "harness" && $0.value == "codex" }
        #expect(codex?.mode == .eco)
    }
}

// MARK: - Gating

@Suite("Agent rule gating")
@MainActor
struct AgentRuleGatingTests {
    @Test("Manual rules are Pro-only; Auto is accepted and resolves per session")
    func proGating() async throws {
        let dir = agentTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date(timeIntervalSince1970: 1_000_000)
        let session = agentSession(rootPid: 100, projectPath: "/repo/a", startedAt: start)
        let runner = AgentRecordingRunner()
        let store = agentStore(
            dir: dir,
            reader: AgentFakeReader([session]),
            tree: AgentFakeTree([100: [100]]),
            runner: runner
        )

        let project = AgentRuleTarget.project("/repo/a")
        #expect(await store.set(target: project, mode: .eco, isPro: false) == .pro)
        #expect(store.document.rules.isEmpty)
        #expect(store.sessionRules.isEmpty)
        #expect(runner.calls.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.rulesURL.path))

        // Auto is resolved by the store: Full when the source app is
        // frontmost, Eco otherwise. A launchd session has no source app, so
        // this fixture resolves to Eco.
        #expect(await store.set(target: project, mode: .auto, isPro: true) == .ok(.auto))
        #expect(await store.set(target: .project(""), mode: .eco, isPro: true) == .invalid)
        #expect(await store.set(target: .project("   "), mode: .eco, isPro: true) == .invalid)
        #expect(await store.set(target: .harness("unknown"), mode: .eco, isPro: true) == .invalid)
        #expect(await store.set(target: .harness(""), mode: .eco, isPro: true) == .invalid)
        #expect(await store.set(target: .session(""), mode: .eco, isPro: true) == .invalid)
    }
}

// MARK: - Agent declarations

@Suite("Agent intent declarations")
struct AgentIntentDocumentTests {
    @Test("Invalid, expired, targetless and auto declarations are dropped")
    func parsing() throws {
        let now = Int64(Date().timeIntervalSince1970)
        let iso = ISO8601DateFormatter().string(
            from: Date(timeIntervalSince1970: TimeInterval(now - 10))
        )
        let json: [String: Any] = [
            "version": 1,
            "intents": [
                [
                    "id": "keep",
                    "mode": "eco",
                    "project": "/repo/a/",
                    "ttlSeconds": 600,
                    "createdAt": now - 10,
                    "maxConcurrent": 2,
                ],
                [
                    "id": "expired",
                    "mode": "full",
                    "project": "/repo/b",
                    "ttlSeconds": 60,
                    "createdAt": now - 120,
                ],
                [
                    "id": "auto",
                    "mode": "auto",
                    "project": "/repo/c",
                    "ttlSeconds": 600,
                    "createdAt": now - 10,
                ],
                [
                    "id": "no-target",
                    "mode": "eco",
                    "ttlSeconds": 600,
                    "createdAt": now - 10,
                ],
                [
                    "id": "bad-harness",
                    "mode": "eco",
                    "harness": "nope",
                    "ttlSeconds": 600,
                    "createdAt": now - 10,
                ],
                [
                    "id": "iso",
                    "mode": "full",
                    "harness": "claude",
                    "ttlSeconds": 600,
                    "createdAt": iso,
                ],
                // Duplicate id: the last one wins, as the writer replaces by id.
                [
                    "id": "keep",
                    "mode": "full",
                    "project": "/repo/d",
                    "ttlSeconds": 600,
                    "createdAt": now - 5,
                ],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        let intents = AgentIntentDocument.decode(data, now: now)
        #expect(intents.count == 2)

        let keep = intents.first { $0.id == "keep" }
        #expect(keep?.mode == .full)
        #expect(keep?.project == "/repo/d")
        #expect(keep?.maxConcurrent == nil)

        let isoIntent = intents.first { $0.id == "iso" }
        #expect(isoIntent?.mode == .full)
        #expect(isoIntent?.harness == "claude")
        #expect(isoIntent?.project == nil)
    }

    @Test("A declaration applies, a manual rule wins, and clearing it reveals the declaration")
    @MainActor
    func manualRuleWins() async throws {
        let dir = agentTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date(timeIntervalSince1970: 1_000_000)
        let session = agentSession(rootPid: 100, projectPath: "/repo/a", startedAt: start)
        let runner = AgentRecordingRunner()
        let store = agentStore(
            dir: dir,
            reader: AgentFakeReader([session]),
            tree: AgentFakeTree([100: [100, 101]]),
            runner: runner
        )
        try writeAgentIntents([
            agentIntentObject(
                id: "claude-a",
                mode: "eco",
                project: "/repo/a",
                maxConcurrent: 2
            ),
        ], to: dir)

        await store.tick(isPro: true)
        #expect(runner.modes(for: 100) == [.eco])
        #expect(runner.modes(for: 101) == [.eco])
        var state = store.state(isPro: true)
        var row = state.sessions.first { $0.session.rootPid == 100 }
        #expect(row?.match == nil)
        #expect(row?.declaration?.id == "claude-a")
        #expect(row?.declaration?.maxConcurrent == 2)
        #expect(row?.effectiveMode == .eco)

        // The owner's explicit rule wins over the agent's declaration.
        #expect(await store.set(target: .project("/repo/a"), mode: .full, isPro: true) == .ok(.full))
        #expect(runner.modes(for: 100).last == .full)
        state = store.state(isPro: true)
        row = state.sessions.first { $0.session.rootPid == 100 }
        #expect(row?.match == AgentRuleMatch(target: .project("/repo/a"), mode: .full))
        #expect(row?.declaration?.mode == .eco)
        #expect(row?.effectiveMode == .full)

        // Removing the manual rule reveals the still-live declaration.
        #expect(await store.remove(target: .project("/repo/a")))
        #expect(runner.modes(for: 100).last == .eco)
        state = store.state(isPro: true)
        row = state.sessions.first { $0.session.rootPid == 100 }
        #expect(row?.match == nil)
        #expect(row?.effectiveMode == .eco)
    }

    @Test("Root pid beats project, project beats harness; manual rules stay per-session")
    @MainActor
    func declarationPrecedence() async throws {
        let dir = agentTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date(timeIntervalSince1970: 1_000_000)
        let exact = agentSession(rootPid: 100, projectPath: "/repo/a", startedAt: start)
        let sub = agentSession(rootPid: 200, projectPath: "/repo/a/sub", startedAt: start)
        let other = agentSession(rootPid: 300, projectPath: "/repo/b", startedAt: start)
        let runner = AgentRecordingRunner()
        let store = agentStore(
            dir: dir,
            reader: AgentFakeReader([exact, sub, other]),
            tree: AgentFakeTree([
                100: [100],
                200: [200],
                300: [300],
            ]),
            runner: runner
        )
        let now = Int64(Date().timeIntervalSince1970)
        try writeAgentIntents([
            agentIntentObject(
                id: "harness",
                mode: "full",
                harness: "claude",
                createdAt: now - 30
            ),
            agentIntentObject(
                id: "project",
                mode: "eco",
                project: "/repo/a",
                createdAt: now - 20
            ),
            agentIntentObject(
                id: "pid",
                mode: "full",
                rootPid: 100,
                createdAt: now - 10
            ),
        ], to: dir)

        await store.tick(isPro: true)
        let state = store.state(isPro: true)
        #expect(
            state.sessions.first { $0.session.rootPid == 100 }?.declaration?.id == "pid"
        )
        #expect(
            state.sessions.first { $0.session.rootPid == 200 }?.declaration?.id == "project"
        )
        #expect(
            state.sessions.first { $0.session.rootPid == 300 }?.declaration?.id == "harness"
        )
        #expect(runner.modes(for: 100) == [.full])
        #expect(runner.modes(for: 200) == [.eco])
        #expect(runner.modes(for: 300) == [.full])
    }

    @Test("An expired declaration is ignored and a removed one promotes its pids")
    @MainActor
    func expiryAndRemoval() async throws {
        let dir = agentTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date(timeIntervalSince1970: 1_000_000)
        let session = agentSession(rootPid: 100, projectPath: "/repo/a", startedAt: start)
        let runner = AgentRecordingRunner()
        let store = agentStore(
            dir: dir,
            reader: AgentFakeReader([session]),
            tree: AgentFakeTree([100: [100, 101]]),
            runner: runner
        )
        let now = Int64(Date().timeIntervalSince1970)

        // A declaration that was already expired when the app read it.
        try writeAgentIntents([
            agentIntentObject(
                id: "old",
                mode: "eco",
                project: "/repo/a",
                ttlSeconds: 60,
                createdAt: now - 120
            ),
        ], to: dir)
        await store.tick(isPro: true)
        #expect(store.state(isPro: true).sessions.first?.declaration == nil)
        #expect(runner.calls.isEmpty)

        // A live declaration applies, then replacing the file with an expired
        // one restores the pids.
        try writeAgentIntents([
            agentIntentObject(
                id: "live",
                mode: "eco",
                project: "/repo/a",
                ttlSeconds: 600,
                createdAt: now
            ),
        ], to: dir)
        await store.tick(isPro: true)
        #expect(runner.modes(for: 101) == [.eco])

        try writeAgentIntents([
            agentIntentObject(
                id: "live",
                mode: "eco",
                project: "/repo/a",
                ttlSeconds: 60,
                createdAt: now - 120
            ),
        ], to: dir)
        await store.tick(isPro: true)
        #expect(runner.modes(for: 100).last == .full)
        #expect(runner.modes(for: 101).last == .full)
        #expect(store.controlled.isEmpty)
        #expect(store.state(isPro: true).sessions.first?.declaration == nil)
    }

    @Test("Declarations are ignored for Free users and can be shown locked")
    @MainActor
    func proGating() async throws {
        let dir = agentTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date(timeIntervalSince1970: 1_000_000)
        let session = agentSession(rootPid: 100, projectPath: "/repo/a", startedAt: start)
        let runner = AgentRecordingRunner()
        let store = agentStore(
            dir: dir,
            reader: AgentFakeReader([session]),
            tree: AgentFakeTree([100: [100]]),
            runner: runner
        )
        try writeAgentIntents([
            agentIntentObject(id: "free-blocked", mode: "eco", project: "/repo/a"),
        ], to: dir)

        await store.tick(isPro: false)
        #expect(runner.calls.isEmpty)
        #expect(store.state(isPro: false).sessions.first?.declaration == nil)

        await store.tick(isPro: true)
        #expect(runner.modes(for: 100) == [.eco])
        #expect(store.state(isPro: true).sessions.first?.declaration?.id == "free-blocked")
    }
}
