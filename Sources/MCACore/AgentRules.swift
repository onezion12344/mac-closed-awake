import Foundation

// MARK: - Targets

/// The three scopes a user can rule on. Session ids are memory-only: a
/// resumed session is a new pid, so persisting one would create a rule that
/// can never match again (or worse, match a recycled pid).
public enum AgentRuleTarget: Hashable, Sendable {
    case session(String)
    case project(String)
    case harness(String)

    public var kind: String {
        switch self {
        case .session: return "session"
        case .project: return "project"
        case .harness: return "harness"
        }
    }

    public var value: String {
        switch self {
        case .session(let value), .project(let value), .harness(let value):
            return value
        }
    }
}

public struct AgentRule: Codable, Equatable, Sendable {
    /// "project" or "harness" on disk; session rules never reach the file.
    public var target: String
    public var value: String
    public var mode: RuleMode
    public var addedAt: Int64

    public init(target: String, value: String, mode: RuleMode, addedAt: Int64) {
        self.target = target
        self.value = value
        self.mode = mode
        self.addedAt = addedAt
    }
}

/// On-disk shape of `agent-rules.json`, beside `core-rules.json`:
///
/// ```json
/// { "version": 1,
///   "rules": [ { "target": "project", "value": "/repo", "mode": "eco" } ] }
/// ```
///
/// Loading is defensive in the same spirit as `RulesDocument`: an unknown
/// target, an unknown/`auto` mode, an empty value, or a session target is
/// dropped instead of poisoning the store. Project values are canonicalised
/// and duplicate target+value pairs collapse (last one wins).
public struct AgentRuleDocument: Equatable, Sendable {
    public static let persistedTargets: Set<String> = ["project", "harness"]

    public var version: Int
    public var rules: [AgentRule]

    public init(version: Int = 1, rules: [AgentRule] = []) {
        self.version = version
        self.rules = rules
    }

    public static func load(from url: URL) -> AgentRuleDocument {
        guard let data = try? Data(contentsOf: url),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawRules = raw["rules"] as? [[String: Any]]
        else { return AgentRuleDocument() }

        var rules: [AgentRule] = []
        var indexByKey: [String: Int] = [:]
        for object in rawRules {
            guard let target = object["target"] as? String,
                  persistedTargets.contains(target),
                  let rawValue = object["value"] as? String,
                  let modeText = object["mode"] as? String,
                  let mode = RuleMode(rawValue: modeText)
            else { continue }

            let value = target == "project"
                ? AgentProjectPath.canonical(rawValue)
                : rawValue.lowercased()
            guard !value.isEmpty else { continue }

            let rule = AgentRule(
                target: target,
                value: value,
                mode: mode,
                addedAt: (object["addedAt"] as? NSNumber)?.int64Value ?? 0
            )
            let key = "\(target)\u{0}\(value)"
            if let index = indexByKey[key] {
                rules[index] = rule
            } else {
                indexByKey[key] = rules.count
                rules.append(rule)
            }
        }
        return AgentRuleDocument(version: 1, rules: rules)
    }

    public func save(to url: URL) throws {
        let encoded = rules
            .filter { Self.persistedTargets.contains($0.target) }
            .map { rule -> [String: Any] in
                [
                    "target": rule.target,
                    "value": rule.value,
                    "mode": rule.mode.rawValue,
                    "addedAt": rule.addedAt,
                ]
            }
        let object: [String: Any] = ["version": 1, "rules": encoded]
        let data = try JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys]
        )
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }
}

// MARK: - Effective rule

public struct AgentRuleMatch: Equatable, Sendable {
    public let target: AgentRuleTarget
    public let mode: RuleMode

    public init(target: AgentRuleTarget, mode: RuleMode) {
        self.target = target
        self.mode = mode
    }
}

public struct AgentRulesState: Equatable, Sendable {
    public struct SessionRow: Identifiable, Equatable, Sendable {
        public let session: AgentSession
        /// A rule the owner set in the app. It wins over a declaration.
        public let match: AgentRuleMatch?
        /// A budget the harness declared through the MCP server. It is shown
        /// even when a manual rule wins, so the row never hides who asked for
        /// what.
        public let declaration: AgentIntent?

        public var id: String { session.id }

        /// What the store is actually applying: the owner's rule first, then
        /// the agent's declaration.
        public var effectiveMode: RuleMode? { match?.mode ?? declaration?.mode }

        public init(
            session: AgentSession,
            match: AgentRuleMatch?,
            declaration: AgentIntent? = nil
        ) {
            self.session = session
            self.match = match
            self.declaration = declaration
        }
    }

    public let sessions: [SessionRow]
    public let rules: [AgentRule]
    public let isPro: Bool

    public init(sessions: [SessionRow], rules: [AgentRule], isPro: Bool) {
        self.sessions = sessions
        self.rules = rules
        self.isPro = isPro
    }
}

// MARK: - Store

/// The agent-native rule engine, a second rule dimension beside `RulesStore`.
///
/// Bundle rules cannot target a bare harness binary (`claude`, `claude.exe`,
/// `codex`): there is no `CFBundleIdentifier` to key on. This store keys on
/// the session, its project cwd, or its harness instead, and applies the same
/// `taskpolicy` Eco/Full calls the app rules use.
///
/// Scope: manual Eco/Full plus agent-declared Eco/Full budgets read from
/// `agent-intents.json`. A manual rule always outranks a declaration. Auto
/// needs a frontmost-window notion and is a follow-up slice; `set` rejects it
/// rather than coercing it. The whole section is Pro-gated — Free users see
/// the session rows but every picker is locked and declarations are ignored.
@MainActor
public final class AgentRulesStore {
    nonisolated public static let defaultRulesURL = AppConfig.defaultStoreURL()
        .deletingLastPathComponent()
        .appendingPathComponent("agent-rules.json")

    nonisolated public static let defaultIntentsURL = AppConfig.defaultStoreURL()
        .deletingLastPathComponent()
        .appendingPathComponent("agent-intents.json")

    public let rulesURL: URL
    public let intentsURL: URL

    /// Project/harness rules, loaded from disk.
    public private(set) var document: AgentRuleDocument
    /// Session rules, keyed by session id. Memory only, by design.
    public private(set) var sessionRules: [String: AgentRule] = [:]
    /// Agent-declared budgets, refreshed on each tick and filtered by TTL.
    public private(set) var intents: [AgentIntent] = []
    /// The last discovery result, so `state` is cheap to call from a view.
    public private(set) var sessions: [AgentSession] = []
    /// Session id -> the pid set this store currently holds at a mode.
    public private(set) var controlled: [String: Controlled] = [:]
    public private(set) var lastApplied: [pid_t: RuleMode] = [:]
    public private(set) var lastError: String?

    public struct Controlled: Equatable, Sendable {
        public var pids: Set<pid_t>
        public var root: pid_t
        public var mode: RuleMode
        public var target: AgentRuleTarget

        public init(pids: Set<pid_t>, root: pid_t, mode: RuleMode, target: AgentRuleTarget) {
            self.pids = pids
            self.root = root
            self.mode = mode
            self.target = target
        }
    }

    private let reader: AgentSessionReading
    private let tree: ProcessTreeReading
    private let runner: TaskpolicyRunning
    private var ticking = false

    /// Auto for an agent session means: Full while the app that launched the
    /// session (Orca, Terminal, iTerm, VS Code) is frontmost, Eco otherwise.
    /// An agent has no window of its own, so its source app is the best
    /// available proxy for "the owner is looking at this session".
    public var frontmostBundle: () -> String? = { nil }

    public init(
        rulesURL: URL = AgentRulesStore.defaultRulesURL,
        intentsURL: URL = AgentRulesStore.defaultIntentsURL,
        reader: AgentSessionReading = LibprocAgentSessionReader(),
        tree: ProcessTreeReading = LibprocProcessTree(),
        runner: TaskpolicyRunning = TaskpolicyRunner()
    ) {
        self.rulesURL = rulesURL
        self.intentsURL = intentsURL
        self.reader = reader
        self.tree = tree
        self.runner = runner
        self.document = AgentRuleDocument.load(from: rulesURL)
    }

    // MARK: - Queries

    /// Persisted project/harness rules plus live session rules, oldest first.
    public var rules: [AgentRule] {
        let all = document.rules + Array(sessionRules.values)
        return all.sorted { lhs, rhs in
            if lhs.addedAt != rhs.addedAt { return lhs.addedAt < rhs.addedAt }
            if lhs.target != rhs.target { return lhs.target < rhs.target }
            return lhs.value < rhs.value
        }
    }

    /// Precedence: session > project (longest matching prefix) > harness.
    /// `nil` means no rule matches and the session must not be touched.
    public func match(for session: AgentSession) -> AgentRuleMatch? {
        if let rule = sessionRules[session.id] {
            return AgentRuleMatch(target: .session(session.id), mode: rule.mode)
        }

        let projects = document.rules.filter {
            $0.target == "project"
                && AgentProjectPath.matches(rule: $0.value, path: session.projectPath)
        }
        if let best = projects.max(by: { $0.value.count < $1.value.count }) {
            return AgentRuleMatch(target: .project(best.value), mode: best.mode)
        }

        if let rule = document.rules.first(where: {
            $0.target == "harness" && $0.value == session.harness.rawValue
        }) {
            return AgentRuleMatch(target: .harness(rule.value), mode: rule.mode)
        }
        return nil
    }

    /// Precedence for agent declarations: exact root pid > longest matching
    /// project > harness. A later declaration wins a tie. This is separate
    /// from `match(for:)` because a manual rule always outranks a declaration;
    /// the store still returns the declaration so the row can show both.
    public func declaration(for session: AgentSession) -> AgentIntent? {
        if let byPid = intents
            .filter({ $0.rootPid == session.rootPid })
            .max(by: { $0.createdAt < $1.createdAt }) {
            return byPid
        }

        let projects = intents.filter {
            guard let project = $0.project else { return false }
            return AgentProjectPath.matches(rule: project, path: session.projectPath)
        }
        if let byProject = projects.max(by: { lhs, rhs in
            if lhs.project?.count != rhs.project?.count {
                return (lhs.project?.count ?? 0) < (rhs.project?.count ?? 0)
            }
            return lhs.createdAt < rhs.createdAt
        }) {
            return byProject
        }

        return intents
            .filter { $0.harness == session.harness.rawValue }
            .max(by: { $0.createdAt < $1.createdAt })
    }

    /// Turns the selected Auto into the mode the scheduler should get right
    /// now. Eco/Full pass through unchanged.
    public func resolve(_ mode: RuleMode, session: AgentSession) -> RuleMode {
        guard mode == .auto else { return mode }
        guard let source = session.sourceBundleId else { return .eco }
        return frontmostBundle() == source ? .full : .eco
    }

    public func state(isPro: Bool) -> AgentRulesState {
        AgentRulesState(
            sessions: sessions.map { session in
                AgentRulesState.SessionRow(
                    session: session,
                    match: match(for: session),
                    declaration: isPro ? declaration(for: session) : nil
                )
            },
            rules: rules,
            isPro: isPro
        )
    }

    // MARK: - Mutations

    /// Stores a rule and enforces it immediately. Auto resolves per session:
    /// Full while the source app is frontmost, Eco otherwise.
    @discardableResult
    public func set(
        target: AgentRuleTarget,
        mode: RuleMode,
        isPro: Bool
    ) async -> RuleChangeResult {
        // The section is Pro-gated as a whole (design doc): Free users see the
        // rows, not the controls. Manual Eco/Full is therefore Pro-only here.
        guard isPro else { return .pro }

        switch target {
        case .session(let id):
            guard !id.isEmpty else { return .invalid }
            sessionRules[id] = AgentRule(
                target: "session",
                value: id,
                mode: mode,
                addedAt: sessionRules[id]?.addedAt ?? Self.nowMillis()
            )
        case .project(let path):
            let value = AgentProjectPath.canonical(path)
            guard !value.isEmpty else { return .invalid }
            let previous = document.rules
            upsertPersisted(target: "project", value: value, mode: mode)
            do {
                try document.save(to: rulesURL)
            } catch {
                document.rules = previous
                lastError = "agent-rules write failed: \(error.localizedDescription)"
                return .invalid
            }
        case .harness(let value):
            let name = value.lowercased()
            guard let harness = AgentHarness(rawValue: name), harness != .unknown else {
                return .invalid
            }
            let previous = document.rules
            upsertPersisted(target: "harness", value: name, mode: mode)
            do {
                try document.save(to: rulesURL)
            } catch {
                document.rules = previous
                lastError = "agent-rules write failed: \(error.localizedDescription)"
                return .invalid
            }
        }

        await tick(isPro: isPro)
        return .ok(mode)
    }

    /// Removes a rule and promotes whatever pids it was holding on the next
    /// tick. A missing rule is a no-op success.
    @discardableResult
    public func remove(target: AgentRuleTarget, isPro: Bool = true) async -> Bool {
        switch target {
        case .session(let id):
            guard sessionRules.removeValue(forKey: id) != nil else { return true }
        case .project(let path):
            let value = AgentProjectPath.canonical(path)
            guard !value.isEmpty else { return true }
            guard removePersisted(target: "project", value: value) else { return false }
        case .harness(let value):
            let name = value.lowercased()
            guard !name.isEmpty else { return true }
            guard removePersisted(target: "harness", value: name) else { return false }
        }
        await tick(isPro: isPro)
        return true
    }

    // MARK: - Enforcement

    /// One pass of the 2 s watcher. Discovery and every session tree are
    /// re-read each tick: harnesses spawn helpers (node, rg, tsserver, MCP
    /// servers) long after the rule is set, and a cached pid set would leave
    /// them on the default QoS forever. Pids no longer covered by any rule —
    /// a removed rule, an exited session, a child that was reaped — are
    /// promoted back to Full.
    public func tick(isPro: Bool = true) async {
        guard !ticking else { return }
        ticking = true
        defer { ticking = false }

        // The intent file is tiny and written by another process, so read it
        // on every tick. A malformed or missing file simply produces no
        // declarations; the manual rule path is unaffected.
        intents = AgentIntentDocument.load(from: intentsURL)

        // Discovery walks the whole process table; keep it off the main
        // thread the same way TaskpolicyRunner keeps its spawns off it.
        let reader = self.reader
        let discovered = await Task.detached(priority: .utility) {
            reader.sessions()
        }.value
        sessions = discovered

        // A manual rule always outranks an agent declaration. When no manual
        // rule exists, the declaration supplies the mode; the session id is
        // used as the controlled target because a declaration is not a
        // persisted `AgentRuleTarget`.
        var targets: [String: (session: AgentSession, mode: RuleMode, target: AgentRuleTarget)] = [:]
        for session in discovered {
            let manual = match(for: session)
            let declared = isPro ? declaration(for: session) : nil
            guard let rawMode = manual?.mode ?? declared?.mode else { continue }
            let mode = resolve(rawMode, session: session)
            targets[session.id] = (
                session,
                mode,
                manual?.target ?? .session(session.id)
            )
        }

        var nextControlled: [String: Controlled] = [:]
        for id in targets.keys.sorted() {
            guard let target = targets[id] else { continue }
            let pids = tree.descendants(of: target.session.rootPid)
            nextControlled[id] = Controlled(
                pids: pids,
                root: target.session.rootPid,
                mode: target.mode,
                target: target.target
            )
            for pid in pids.sorted() where lastApplied[pid] != target.mode {
                if await runner.apply(target.mode, to: pid) {
                    lastApplied[pid] = target.mode
                }
            }
        }

        var live: Set<pid_t> = []
        for record in nextControlled.values { live.formUnion(record.pids) }

        var promote: Set<pid_t> = []
        for (id, record) in controlled where nextControlled[id] == nil {
            promote.formUnion(record.pids)
        }
        for pid in lastApplied.keys where !live.contains(pid) {
            promote.insert(pid)
        }

        for pid in promote.sorted() where !live.contains(pid) && lastApplied[pid] != .full {
            if await runner.apply(.full, to: pid) {
                lastApplied[pid] = .full
            }
        }

        // Array(...) because removing from a dictionary while iterating its
        // Keys view is undefined behaviour.
        for pid in Array(lastApplied.keys) where !live.contains(pid) {
            lastApplied.removeValue(forKey: pid)
        }
        controlled = nextControlled
    }

    /// Quit path. Promote everything this store ever demoted, then clear the
    /// bookkeeping. Nothing persisted is touched: the rules survive a restart.
    public func restoreAll() async {
        var pids: Set<pid_t> = []
        for record in controlled.values { pids.formUnion(record.pids) }
        pids.formUnion(lastApplied.keys)
        for pid in pids.sorted() {
            _ = await runner.apply(.full, to: pid)
        }
        controlled.removeAll()
        lastApplied.removeAll()
    }

    // MARK: - Helpers

    private func upsertPersisted(target: String, value: String, mode: RuleMode) {
        if let index = document.rules.firstIndex(where: {
            $0.target == target && $0.value == value
        }) {
            document.rules[index].mode = mode
        } else {
            document.rules.append(
                AgentRule(
                    target: target,
                    value: value,
                    mode: mode,
                    addedAt: Self.nowMillis()
                )
            )
        }
    }

    private func removePersisted(target: String, value: String) -> Bool {
        let previous = document.rules
        let filtered = previous.filter {
            !($0.target == target && $0.value == value)
        }
        guard filtered.count != previous.count else { return true }
        document.rules = filtered
        do {
            try document.save(to: rulesURL)
            return true
        } catch {
            document.rules = previous
            lastError = "agent-rules write failed: \(error.localizedDescription)"
            return false
        }
    }

    private static func nowMillis() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }
}
