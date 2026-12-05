import Foundation
import Testing
@testable import MCACore

// MARK: - Helpers

private func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("MCACoreFocusTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory)
}

private func makeShield(in directory: URL) -> FocusShield {
    FocusShield(configURL: directory.appendingPathComponent("focus-shield.json", isDirectory: false))
}

/// SplitMix64. Deterministic so a challenge can be regenerated and compared.
private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private func expectedAnswer(for problem: MathProblem) -> Int {
    switch problem.operation {
    case .add: return problem.left + problem.right
    case .subtract: return problem.left - problem.right
    case .multiply: return problem.left * problem.right
    }
}

// MARK: - FocusConfig

@Suite("FocusConfig")
struct FocusConfigTests {
    @Test("defaults match the focus contract")
    func defaults() {
        let config = FocusConfig()

        #expect(config.blockedBundleIds.isEmpty)
        #expect(config.vaultedBundleIds.isEmpty)
        #expect(config.challenge == .math)
        #expect(config.graceSeconds == 300)
        #expect(config.waitSeconds == 60)
        #expect(config.mathProblems == 3)
        #expect(config.sessionEnd == nil)
    }

    @Test("every challenge kind round-trips through JSON")
    func challengeCodableRoundTrip() throws {
        for challenge in FocusChallenge.allCases {
            let data = try JSONEncoder().encode(challenge)
            let decoded = try JSONDecoder().decode(FocusChallenge.self, from: data)
            #expect(decoded == challenge)
        }
    }

    @Test("the whole config round-trips through JSON")
    func configCodableRoundTrip() throws {
        let sessionEnd = Date(timeIntervalSince1970: 1_800_000_000)
        let config = FocusConfig(
            blockedBundleIds: ["com.example.blocked"],
            vaultedBundleIds: ["com.example.vaulted"],
            challenge: .wait,
            graceSeconds: 120,
            waitSeconds: 30,
            mathProblems: 4,
            sessionEnd: sessionEnd
        )

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(FocusConfig.self, from: data)

        #expect(decoded == config)
    }
}

@Test("A hidden app is sent away with no challenge")
func hiddenAppDecision() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("hidden-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("focus-shield.json")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let shield = FocusShield(configURL: url)
    shield.config.hiddenBundleIds = ["com.example.hidden"]
    #expect(shield.decision(bundleId: "com.example.hidden") == .hidden)
    #expect(shield.decision(bundleId: "com.example.other") == .allowed)
    shield.grantGrace(bundleId: "com.example.hidden")
    // Hide is an access rule, not a challenge: grace never applies.
    #expect(shield.decision(bundleId: "com.example.hidden") == .hidden)
}

@Test("A pre-2.13 focus config without hiddenBundleIds still loads")
func legacyFocusConfig() throws {
    let json = #"""
    {
      "blockedBundleIds": ["com.example.blocked"],
      "challenge": "math",
      "graceSeconds": 300,
      "mathProblems": 3,
      "vaultedBundleIds": [],
      "waitSeconds": 60
    }
    """#
    let config = try JSONDecoder().decode(FocusConfig.self, from: Data(json.utf8))
    #expect(config.blockedBundleIds == ["com.example.blocked"])
    #expect(config.hiddenBundleIds.isEmpty)
}

// MARK: - Session lifecycle and decisions

@Suite("FocusShield sessions")
struct FocusShieldSessionTests {
    @Test("a fresh shield has no active session")
    func freshShieldIsIdle() throws {
        try withTemporaryDirectory { directory in
            let shield = makeShield(in: directory)

            #expect(shield.isActive(at: Date()) == false)
            #expect(shield.decision(bundleId: "com.example.anything", at: Date()) == .allowed)
        }
    }

    @Test("a timed session is active until its expiry")
    func timedSessionExpires() throws {
        try withTemporaryDirectory { directory in
            let shield = makeShield(in: directory)
            let now = Date()

            shield.startSession(minutes: 25)

            #expect(shield.isActive(at: now))
            #expect(shield.isActive(at: now.addingTimeInterval(24 * 60)))
            #expect(shield.isActive(at: now.addingTimeInterval(25 * 60 + 1)) == false)

            // Pin the deadline so the exact boundary is not at the mercy of
            // the clock tick between `now` and the Date() inside startSession.
            shield.config.sessionEnd = now.addingTimeInterval(25 * 60)
            #expect(shield.isActive(at: now.addingTimeInterval(25 * 60 - 1)))
            #expect(shield.isActive(at: now.addingTimeInterval(25 * 60)) == false)

            // Exercise the expiry branch against a session that was started
            // and then aged past its deadline.
            shield.config.sessionEnd = now.addingTimeInterval(-1)
            #expect(shield.isActive(at: now) == false)
        }
    }

    @Test("an open-ended session runs until stopped")
    func openEndedSessionRunsUntilStopped() throws {
        try withTemporaryDirectory { directory in
            let shield = makeShield(in: directory)

            shield.startSession(minutes: nil)
            #expect(shield.config.sessionEnd == nil)
            #expect(shield.isActive(at: Date().addingTimeInterval(365 * 24 * 60 * 60)))

            shield.stopSession()
            #expect(shield.config.sessionEnd == nil)
            #expect(shield.isActive(at: Date()) == false)
        }
    }

    @Test("stopping a timed session makes it immediately inactive")
    func stopEndsTimedSession() throws {
        try withTemporaryDirectory { directory in
            let shield = makeShield(in: directory)

            shield.startSession(minutes: 90)
            #expect(shield.isActive(at: Date()))

            shield.stopSession()
            #expect(shield.isActive(at: Date()) == false)
            #expect(shield.config.sessionEnd == nil)
        }
    }

    @Test("an enormous duration does not overflow")
    func enormousDurationDoesNotOverflow() throws {
        try withTemporaryDirectory { directory in
            let shield = makeShield(in: directory)

            shield.startSession(minutes: Int.max)

            #expect(shield.isActive(at: Date()))
            #expect(shield.config.sessionEnd != nil)
        }
    }

    @Test("blocked apps are blocked whether or not a session runs")
    func decisionsAreIndependentOfSessionState() throws {
        try withTemporaryDirectory { directory in
            let shield = makeShield(in: directory)
            shield.config.blockedBundleIds = ["com.example.blocked"]
            shield.config.vaultedBundleIds = ["com.example.vaulted"]
            let now = Date()

            // No session: the Block rule is already in force.
            #expect(shield.decision(bundleId: "com.example.blocked", at: now) == .blocked)
            #expect(shield.decision(bundleId: "com.example.vaulted", at: now) == .blocked)
            #expect(shield.decision(bundleId: "com.example.other", at: now) == .allowed)

            // The optional timer does not change the verdict.
            shield.startSession(minutes: 50)
            #expect(shield.decision(bundleId: "com.example.blocked", at: now) == .blocked)
            #expect(shield.decision(bundleId: "com.example.vaulted", at: now) == .blocked)
            #expect(shield.decision(bundleId: "com.example.other", at: now) == .allowed)

            shield.stopSession()
            #expect(shield.decision(bundleId: "com.example.blocked", at: now) == .blocked)
            #expect(shield.decision(bundleId: "com.example.vaulted", at: now) == .blocked)
        }
    }

    @Test("an expired timer leaves blocking on")
    func expiredSessionStillBlocks() throws {
        try withTemporaryDirectory { directory in
            let shield = makeShield(in: directory)
            let now = Date()
            shield.config.blockedBundleIds = ["com.example.blocked"]

            shield.startSession(minutes: 10)
            shield.config.sessionEnd = now.addingTimeInterval(-1)

            #expect(shield.isActive(at: now) == false)
            #expect(shield.decision(bundleId: "com.example.blocked", at: now) == .blocked)
        }
    }
}

// MARK: - Grace

@Suite("FocusShield grace")
struct FocusShieldGraceTests {
    @Test("grace unblocks one app until the configured window expires")
    func graceIsPerBundleAndExpires() throws {
        try withTemporaryDirectory { directory in
            let shield = makeShield(in: directory)
            let now = Date()
            let blocked = "com.example.blocked"
            let other = "com.example.other"
            shield.config.blockedBundleIds = [blocked, other]
            shield.startSession(minutes: 50)

            shield.grantGrace(bundleId: blocked, at: now)

            #expect(shield.isInGrace(bundleId: blocked, at: now))
            #expect(shield.isInGrace(bundleId: blocked, at: now.addingTimeInterval(299)))
            #expect(shield.decision(bundleId: blocked, at: now.addingTimeInterval(299)) == .allowed)
            #expect(shield.isInGrace(bundleId: blocked, at: now.addingTimeInterval(300)) == false)
            #expect(shield.decision(bundleId: blocked, at: now.addingTimeInterval(300)) == .blocked)
            #expect(shield.isInGrace(bundleId: other, at: now) == false)
            #expect(shield.decision(bundleId: other, at: now) == .blocked)
        }
    }

    @Test("grace uses graceSeconds from the config")
    func graceHonoursConfiguredSeconds() throws {
        try withTemporaryDirectory { directory in
            let shield = makeShield(in: directory)
            let now = Date()
            shield.config.graceSeconds = 30
            shield.config.blockedBundleIds = ["com.example.blocked"]
            shield.startSession(minutes: 10)

            shield.grantGrace(bundleId: "com.example.blocked", at: now)

            #expect(shield.isInGrace(bundleId: "com.example.blocked", at: now.addingTimeInterval(29)))
            #expect(shield.isInGrace(bundleId: "com.example.blocked", at: now.addingTimeInterval(30)) == false)
        }
    }

    @Test("stopping the timer leaves an outstanding grace intact")
    func stopKeepsGrace() throws {
        try withTemporaryDirectory { directory in
            let shield = makeShield(in: directory)
            let now = Date()
            shield.config.blockedBundleIds = ["com.example.blocked"]
            shield.startSession(minutes: 10)
            shield.grantGrace(bundleId: "com.example.blocked", at: now)

            shield.stopSession()

            #expect(shield.isInGrace(bundleId: "com.example.blocked", at: now))
            #expect(shield.decision(bundleId: "com.example.blocked", at: now.addingTimeInterval(299)) == .allowed)
            #expect(shield.decision(bundleId: "com.example.blocked", at: now.addingTimeInterval(300)) == .blocked)
        }
    }

    @Test("starting the timer leaves an outstanding grace intact")
    func startKeepsGrace() throws {
        try withTemporaryDirectory { directory in
            let shield = makeShield(in: directory)
            let now = Date()
            shield.config.blockedBundleIds = ["com.example.blocked"]
            shield.startSession(minutes: 10)
            shield.grantGrace(bundleId: "com.example.blocked", at: now)

            shield.startSession(minutes: 10)

            #expect(shield.isInGrace(bundleId: "com.example.blocked", at: now))
        }
    }
}

// MARK: - Persistence

@Suite("FocusShield persistence")
struct FocusShieldPersistenceTests {
    @Test("save and load preserve configuration and a running timed session")
    func saveAndLoadRoundTrip() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("focus-shield.json", isDirectory: false)
            let shield = FocusShield(configURL: url)
            shield.config.blockedBundleIds = ["com.example.a", "com.example.b"]
            shield.config.vaultedBundleIds = ["com.example.c"]
            shield.config.challenge = .type
            shield.config.graceSeconds = 90
            shield.config.waitSeconds = 10
            shield.config.mathProblems = 5
            shield.startSession(minutes: 40)

            try shield.save()

            let reloaded = FocusShield(configURL: url)
            try reloaded.load()

            #expect(reloaded.config == shield.config)
            #expect(reloaded.isActive(at: Date()))
            #expect(reloaded.config.challenge == .type)
        }
    }

    @Test("save creates the parent directory")
    func saveCreatesParentDirectory() throws {
        try withTemporaryDirectory { directory in
            let url = directory
                .appendingPathComponent("nested/config", isDirectory: true)
                .appendingPathComponent("focus-shield.json", isDirectory: false)
            let shield = FocusShield(configURL: url)
            shield.config.blockedBundleIds = ["com.example.blocked"]

            try shield.save()

            #expect(FileManager.default.fileExists(atPath: url.path))
            let reloaded = FocusShield(configURL: url)
            try reloaded.load()
            #expect(reloaded.config.blockedBundleIds == ["com.example.blocked"])
        }
    }

    @Test("a corrupt config file fails to load and leaves state unchanged")
    func corruptConfigThrowsOnLoad() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("focus-shield.json", isDirectory: false)
            try Data("{\"config\": {\"challenge\":".utf8).write(to: url)
            let shield = FocusShield(configURL: url)

            #expect(throws: (any Error).self) {
                try shield.load()
            }

            #expect(shield.config == FocusConfig())
            #expect(shield.isActive(at: Date()) == false)
        }
    }

    @Test("loading a missing file leaves defaults untouched")
    func loadMissingFileKeepsDefaults() throws {
        try withTemporaryDirectory { directory in
            let shield = FocusShield(configURL: directory.appendingPathComponent("missing.json"))
            shield.config.blockedBundleIds = ["com.example.blocked"]

            try shield.load()

            #expect(shield.config.blockedBundleIds == ["com.example.blocked"])
            #expect(shield.isActive(at: Date()) == false)
        }
    }

    @Test("a stopped session stays stopped after a reload")
    func stoppedSessionDoesNotResume() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("focus-shield.json", isDirectory: false)
            let shield = FocusShield(configURL: url)
            shield.startSession(minutes: nil)
            try shield.save()
            shield.stopSession()
            try shield.save()

            let reloaded = FocusShield(configURL: url)
            try reloaded.load()

            #expect(reloaded.isActive(at: Date()) == false)
            #expect(reloaded.config.sessionEnd == nil)
        }
    }
}

// MARK: - Math challenge

@Suite("MathChallenge")
struct MathChallengeTests {
    @Test("make produces the requested number of solvable problems")
    func makeProducesSolvableProblems() {
        var generator = SeededGenerator(seed: 7)

        let challenge = MathChallenge.make(count: 4, using: &generator)

        #expect(challenge.problems.count == 4)
        for problem in challenge.problems {
            #expect(problem.left >= 1)
            #expect(problem.right >= 1)
            #expect(problem.answer >= 0)
            #expect(problem.answer == expectedAnswer(for: problem))
        }
    }

    @Test("validate accepts exactly the generated answers")
    func validateAcceptsOnlyCorrectAnswers() {
        var generator = SeededGenerator(seed: 11)
        let challenge = MathChallenge.make(count: 3, using: &generator)
        let correct = challenge.problems.map(\.answer)

        #expect(challenge.validate(correct))
        #expect(challenge.validate(Array(correct.dropLast())) == false)

        var wrong = correct
        wrong[0] += 1
        #expect(challenge.validate(wrong) == false)

        #expect(challenge.validate([]) == false)
    }

    @Test("the same seed generates the same challenge")
    func seededGenerationIsDeterministic() {
        var first = SeededGenerator(seed: 42)
        var second = SeededGenerator(seed: 42)

        let a = MathChallenge.make(count: 5, using: &first)
        let b = MathChallenge.make(count: 5, using: &second)

        #expect(a == b)
    }

    @Test("the unseeded initializer validates its own answers")
    func unseededMakeValidatesOwnAnswers() {
        let challenge = MathChallenge.make(count: 3)

        #expect(challenge.problems.count == 3)
        #expect(challenge.validate(challenge.problems.map(\.answer)))
    }

    @Test("zero problems validate an empty answer list")
    func zeroCountIsValid() {
        let challenge = MathChallenge.make(count: 0)

        #expect(challenge.problems.isEmpty)
        #expect(challenge.validate([]))
    }
}

// MARK: - Wait challenge

@Suite("WaitChallenge")
struct WaitChallengeTests {
    @Test("wait counts down and completes exactly at its deadline")
    func countdownAndCompletion() {
        let start = Date()
        let challenge = WaitChallenge(start: start, seconds: 60)

        #expect(challenge.remaining(at: start) == 60)
        #expect(challenge.remaining(at: start.addingTimeInterval(15)) == 45)
        #expect(challenge.isComplete(at: start) == false)
        #expect(challenge.isComplete(at: start.addingTimeInterval(59)) == false)
        #expect(challenge.isComplete(at: start.addingTimeInterval(60)))
        #expect(challenge.remaining(at: start.addingTimeInterval(60)) == 0)
        #expect(challenge.remaining(at: start.addingTimeInterval(300)) == 0)
    }

    @Test("remaining never goes negative when the clock moves backwards")
    func clockSkewDoesNotUnderflow() {
        let start = Date()
        let challenge = WaitChallenge(start: start, seconds: 30)

        #expect(challenge.remaining(at: start.addingTimeInterval(-5)) == 35)
        #expect(challenge.isComplete(at: start.addingTimeInterval(-5)) == false)
    }
}

// MARK: - Type challenge

@Suite("TypeChallenge")
struct TypeChallengeTests {
    @Test("the exact passage validates")
    func exactPassageValidates() {
        let challenge = TypeChallenge()

        #expect(challenge.validate(TypeChallenge.passage))
    }

    @Test("surrounding whitespace is ignored")
    func surroundingWhitespaceIsTrimmed() {
        let challenge = TypeChallenge()

        #expect(challenge.validate("  \n\(TypeChallenge.passage)\n\t "))
    }

    @Test("any interior difference fails")
    func interiorDifferencesFail() {
        let challenge = TypeChallenge()

        #expect(challenge.validate(TypeChallenge.passage.lowercased()) == false)
        #expect(challenge.validate(TypeChallenge.passage + " extra") == false)
        #expect(challenge.validate("") == false)
        #expect(challenge.validate(" " + TypeChallenge.passage.dropFirst()) == false)
    }
}
