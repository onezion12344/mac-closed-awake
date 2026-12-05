import Foundation

/// The challenge a user must pass to use a blocked app during a focus session.
public enum FocusChallenge: String, Codable, CaseIterable, Sendable {
    case math
    case wait
    case type
}

/// The verdict for one bundle id at one moment.
public enum FocusDecision: Equatable, Sendable {
    case allowed
    /// Hidden without a challenge: the app is sent away whenever it opens.
    case hidden
    case blocked
}

/// The persisted focus-shield configuration. Session and grace state are
/// owned by `FocusShield`; `sessionEnd` records the deadline of a timed
/// session so a relaunch can resume it.
public struct FocusConfig: Codable, Equatable, Sendable {
    public var blockedBundleIds: Set<String>
    /// Apps that are hidden on every activation with no challenge. This is the
    /// light "just get it out of the way" mode; Vault is the strong one.
    public var hiddenBundleIds: Set<String>
    public var vaultedBundleIds: Set<String>
    public var challenge: FocusChallenge
    /// How long a granted grace window lasts, in seconds.
    public var graceSeconds: Int
    /// How long the "wait" challenge makes the user wait, in seconds.
    public var waitSeconds: Int
    /// How many arithmetic problems the "math" challenge asks.
    public var mathProblems: Int
    /// Deadline of a timed session. `nil` means the session, if running, has
    /// no deadline and lasts until `stopSession()`.
    public var sessionEnd: Date?

    public init(
        blockedBundleIds: Set<String> = [],
        hiddenBundleIds: Set<String> = [],
        vaultedBundleIds: Set<String> = [],
        challenge: FocusChallenge = .math,
        graceSeconds: Int = 300,
        waitSeconds: Int = 60,
        mathProblems: Int = 3,
        sessionEnd: Date? = nil
    ) {
        self.blockedBundleIds = blockedBundleIds
        self.hiddenBundleIds = hiddenBundleIds
        self.vaultedBundleIds = vaultedBundleIds
        self.challenge = challenge
        self.graceSeconds = graceSeconds
        self.waitSeconds = waitSeconds
        self.mathProblems = mathProblems
        self.sessionEnd = sessionEnd
    }

    private enum CodingKeys: String, CodingKey {
        case blockedBundleIds
        case hiddenBundleIds
        case vaultedBundleIds
        case challenge
        case graceSeconds
        case waitSeconds
        case mathProblems
        case sessionEnd
    }

    /// A hand-written decoder so a focus-shield.json written by 2.12 or
    /// earlier (no `hiddenBundleIds`) still loads instead of resetting the
    /// user's block and vault lists.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        blockedBundleIds = try c.decodeIfPresent(Set<String>.self, forKey: .blockedBundleIds) ?? []
        hiddenBundleIds = try c.decodeIfPresent(Set<String>.self, forKey: .hiddenBundleIds) ?? []
        vaultedBundleIds = try c.decodeIfPresent(Set<String>.self, forKey: .vaultedBundleIds) ?? []
        challenge = try c.decodeIfPresent(FocusChallenge.self, forKey: .challenge) ?? .math
        graceSeconds = try c.decodeIfPresent(Int.self, forKey: .graceSeconds) ?? 300
        waitSeconds = try c.decodeIfPresent(Int.self, forKey: .waitSeconds) ?? 60
        mathProblems = try c.decodeIfPresent(Int.self, forKey: .mathProblems) ?? 3
        sessionEnd = try c.decodeIfPresent(Date.self, forKey: .sessionEnd)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(blockedBundleIds, forKey: .blockedBundleIds)
        try c.encode(hiddenBundleIds, forKey: .hiddenBundleIds)
        try c.encode(vaultedBundleIds, forKey: .vaultedBundleIds)
        try c.encode(challenge, forKey: .challenge)
        try c.encode(graceSeconds, forKey: .graceSeconds)
        try c.encode(waitSeconds, forKey: .waitSeconds)
        try c.encode(mathProblems, forKey: .mathProblems)
        try c.encodeIfPresent(sessionEnd, forKey: .sessionEnd)
    }
}

/// Session + challenge policy for the Focus Shield.
///
/// This type is pure logic: no AppKit, no `NSWorkspace`, no process control.
/// The app controller observes activation, asks `decision(bundleId:at:)`, and
/// runs the challenge. State is only written to disk when `save()` is called;
/// callers should save after changing configuration or starting/stopping a
/// session. `load()` is explicit — `init` never reads the file, so a caller
/// cannot silently inherit a stale session by constructing the object.
///
/// Grace windows are deliberately in-memory only: a relaunch re-blocks every
/// app, which is the safe direction if the process died unexpectedly.
public final class FocusShield {
    public let configURL: URL
    /// The configuration. Mutating this does not persist; call `save()`.
    public var config: FocusConfig

    /// `sessionEnd == nil` is ambiguous on its own (never started vs.
    /// running until stopped), so the running flag is tracked separately.
    private var isSessionRunning = false
    private var graceExpiry: [String: Date] = [:]

    public init(configURL: URL) {
        self.configURL = configURL
        self.config = FocusConfig()
    }

    // MARK: - Session

    /// Starts an optional focus timer. `minutes == nil` runs until
    /// `stopSession()`. The timer is independent of blocking: setting an app to
    /// Block hides it whenever it is opened, with or without a session.
    public func startSession(minutes: Int?) {
        isSessionRunning = true
        if let minutes {
            // Convert before multiplying: `minutes * 60` would trap on an
            // absurd Int.max from a hand-edited config or a future slider.
            let seconds = TimeInterval(max(0, minutes)) * 60
            config.sessionEnd = Date().addingTimeInterval(seconds)
        } else {
            config.sessionEnd = nil
        }
    }

    public func stopSession() {
        isSessionRunning = false
        config.sessionEnd = nil
    }

    public func isActive(at now: Date = Date()) -> Bool {
        guard isSessionRunning else { return false }
        guard let end = config.sessionEnd else { return true }
        return now < end
    }

    // MARK: - Decisions

    /// Blocked and vaulted bundle ids are refused whenever they are activated,
    /// with or without a focus session. The session is an optional timer; a
    /// live grace window is the one temporary exception.
    public func decision(bundleId: String, at now: Date = Date()) -> FocusDecision {
        if config.hiddenBundleIds.contains(bundleId) { return .hidden }
        let protected = config.blockedBundleIds.contains(bundleId)
            || config.vaultedBundleIds.contains(bundleId)
        guard protected else { return .allowed }
        return isInGrace(bundleId: bundleId, at: now) ? .allowed : .blocked
    }

    public func grantGrace(bundleId: String, at now: Date = Date()) {
        let seconds = TimeInterval(max(0, config.graceSeconds))
        graceExpiry[bundleId] = now.addingTimeInterval(seconds)
    }

    public func isInGrace(bundleId: String, at now: Date = Date()) -> Bool {
        guard let until = graceExpiry[bundleId] else { return false }
        return now < until
    }

    // MARK: - Persistence

    /// The file is a small wrapper rather than a bare `FocusConfig` so an
    /// open-ended session ("until stopped", `sessionEnd == nil`) can survive a
    /// relaunch without being confused with "never started".
    private struct PersistedState: Codable {
        var config: FocusConfig
        var sessionRunning: Bool
    }

    public func save() throws {
        try FileManager.default.createDirectory(
            at: configURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let state = PersistedState(config: config, sessionRunning: isSessionRunning)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(state)
        try data.write(to: configURL, options: .atomic)
    }

    /// Loads configuration and session state. A missing file is not an error;
    /// the current in-memory state is kept. Expired timed sessions load as
    /// inactive. Grace windows are never persisted.
    public func load() throws {
        guard FileManager.default.fileExists(atPath: configURL.path) else { return }
        let data = try Data(contentsOf: configURL)
        let state = try JSONDecoder().decode(PersistedState.self, from: data)
        config = state.config
        isSessionRunning = state.sessionRunning
        graceExpiry.removeAll()
    }
}

// MARK: - Math challenge

public enum MathOperation: String, Codable, CaseIterable, Sendable {
    case add
    case subtract
    case multiply

    public var symbol: String {
        switch self {
        case .add: return "+"
        case .subtract: return "-"
        case .multiply: return "×"
        }
    }
}

public struct MathProblem: Equatable, Sendable {
    public let left: Int
    public let right: Int
    public let operation: MathOperation
    public let answer: Int

    public init(left: Int, right: Int, operation: MathOperation) {
        self.left = left
        self.right = right
        self.operation = operation
        switch operation {
        case .add: answer = left + right
        case .subtract: answer = left - right
        case .multiply: answer = left * right
        }
    }

    public var text: String {
        "\(left) \(operation.symbol) \(right)"
    }
}

public struct MathChallenge: Equatable, Sendable {
    public var problems: [MathProblem]

    public init(problems: [MathProblem] = []) {
        self.problems = problems
    }

    public static func make(count: Int) -> MathChallenge {
        var generator = SystemRandomNumberGenerator()
        return make(count: count, using: &generator)
    }

    /// Deterministic generation for tests: the same seeded generator produces
    /// the same challenge.
    public static func make<G: RandomNumberGenerator>(
        count: Int,
        using generator: inout G
    ) -> MathChallenge {
        let wanted = max(0, count)
        var problems: [MathProblem] = []
        problems.reserveCapacity(wanted)
        for _ in 0..<wanted {
            let operation = MathOperation.allCases.randomElement(using: &generator) ?? .add
            let left: Int
            let right: Int
            switch operation {
            case .add:
                left = Int.random(in: 11...99, using: &generator)
                right = Int.random(in: 11...99, using: &generator)
            case .subtract:
                left = Int.random(in: 20...99, using: &generator)
                right = Int.random(in: 1...left, using: &generator)
            case .multiply:
                left = Int.random(in: 3...12, using: &generator)
                right = Int.random(in: 3...12, using: &generator)
            }
            problems.append(MathProblem(left: left, right: right, operation: operation))
        }
        return MathChallenge(problems: problems)
    }

    public func validate(_ answers: [Int]) -> Bool {
        guard answers.count == problems.count else { return false }
        return zip(problems, answers).allSatisfy { pair in
            pair.0.answer == pair.1
        }
    }
}

// MARK: - Wait challenge

public struct WaitChallenge: Equatable, Sendable {
    public let start: Date
    public let seconds: Int

    public init(start: Date, seconds: Int) {
        self.start = start
        self.seconds = max(0, seconds)
    }

    /// Seconds left, floored at zero. A clock that moves backwards reports a
    /// longer wait rather than a negative one.
    public func remaining(at now: Date) -> TimeInterval {
        max(0, TimeInterval(seconds) - now.timeIntervalSince(start))
    }

    public func isComplete(at now: Date) -> Bool {
        remaining(at: now) <= 0
    }
}

// MARK: - Type challenge

public struct TypeChallenge: Equatable, Sendable {
    public static let passage = "Focus is a decision I make once, not a negotiation I repeat."

    public init() {}

    /// Exact match after trimming surrounding whitespace. Case, punctuation
    /// and interior spacing must match — that is the friction.
    public func validate(_ input: String) -> Bool {
        input.trimmingCharacters(in: .whitespacesAndNewlines) == Self.passage
    }
}
