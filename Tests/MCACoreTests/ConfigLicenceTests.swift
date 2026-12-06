import Foundation
import Testing
@testable import MCACore

private let validActivationCode = """
MCA-eyJlbWFpbCI6Im5hdGl2ZS12ZWN0b3JAZXhhbXBsZS5jb20iLCJ0aWVyIjoibGlmZXRpbWUiLCJ0cyI6MTc5NTc1MDEzNzM0OX0.HJxcxOc_XiJGfpQMw37W68UMIFkbgAYQx9SIP86mPayOcrzUWiSCp82wFF_OW6NHxHC7W5CFX-Y9pIvRd4gABQ
"""

private func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("MCACoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory)
}

@Suite("AppConfig")
struct AppConfigTests {
    @Test("defaults match the 1.12 configuration contract")
    func defaultsMatchContract() {
        let config = AppConfig()

        #expect(config.agentNativeRules == false)
        #expect(config.animationPolicy == "strict")
        #expect(config.batteryProtect == true)
        #expect(config.forceSleep == false)
        #expect(config.lowMotionInLowPower == true)
        #expect(config.setupCompleted == false)
        #expect(config.language == .system)
        #expect(config.uiStyle == .friendly)
        #expect(config.backpack.enabled == false)
        #expect(config.backpack.intensity == .moderate)
        #expect(config.backpack.lowerPriority == true)
        #expect(config.isAwake == false)
        #expect(config.isPro == false)
        #expect(config.keepDisplayAwake == true)
        #expect(config.licenseKey == "")
        #expect(config.nuclearSudoInstalled == false)
        #expect(config.proEmail == "")
        #expect(config.remaining == 0)
        #expect(config.restoreWindow == true)
        #expect(config.sleepGrace == true)
        #expect(config.thermalGuard == true)
        #expect(config.totalDuration == 0)
        #expect(config.windowBounds == nil)
        #expect(config.helperInstalled == false)
    }

    @Test("the store stays in Application Support even outside an app bundle")
    func storeUsesStableApplicationSupportPath() {
        let url = AppConfig.defaultStoreURL()

        #expect(url.deletingLastPathComponent().lastPathComponent == "mac-closed-awake")
        #expect(url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "Application Support")
        #expect(url.lastPathComponent == "config.json")
    }

    @Test("save and load round-trip every represented setting")
    func atomicRoundTrip() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("nested/config.json")
            var config = AppConfig()
            config.agentNativeRules = true
            config.animationPolicy = "visible"
            config.batteryProtect = false
            config.forceSleep = true
            config.lowMotionInLowPower = false
            config.setupCompleted = true
            config.language = .chinese
            config.uiStyle = .technical
            config.backpack.enabled = true
            config.backpack.intensity = .aggressive
            config.backpack.basis = .workload
            config.backpack.workloadThreshold = 55
            config.backpack.freezeOrder = .myList
            config.backpack.customOrder = ["com.example.editor", "com.example.browser"]
            config.backpack.whitelist = ["com.example.keep"]
            config.isAwake = true
            config.isPro = true
            config.keepDisplayAwake = false
            config.licenseKey = validActivationCode
            config.nuclearSudoInstalled = true
            config.proEmail = "native-vector@example.com"
            config.remaining = -1
            config.restoreWindow = false
            config.sleepGrace = false
            config.thermalGuard = false
            config.totalDuration = 0
            config.windowBounds = WindowBounds(x: 120, y: 80, width: 960, height: 720)
            config.helperInstalled = true

            try config.save(to: url)
            let loaded = try AppConfig.load(from: url)

            #expect(loaded == config)
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["nested"])
        }
    }

    @Test("unknown persisted keys survive a load-save cycle")
    func unknownKeysSurviveRoundTrip() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.json")
            let fixture = """
            {
              "remaining": 42,
              "futureFlag": "keep-me",
              "futureObject": { "enabled": true, "levels": [1, 2, 3] }
            }
            """
            try Data(fixture.utf8).write(to: url)

            let loaded = try AppConfig.load(from: url)
            try loaded.save(to: url)
            let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]

            #expect(object["remaining"] as? Int == 42)
            #expect(object["futureFlag"] as? String == "keep-me")
            let futureObject = object["futureObject"] as? [String: Any]
            #expect(futureObject?["enabled"] as? Bool == true)
            #expect((futureObject?["levels"] as? [Any])?.count == 3)
            #expect(object["animationPolicy"] as? String == "strict")
        }
    }

    @Test("low-motion preference defaults on for configs written before it existed")
    func lowMotionDefaultsOnForOlderConfigs() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.json")
            try Data(#"{"remaining": 42}"#.utf8).write(to: url)

            let loaded = try AppConfig.load(from: url)

            #expect(loaded.lowMotionInLowPower == true)
        }
    }

    @Test("an existing config counts as set up; a fresh one does not")
    func setupCompletionDefaultsByAge() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.json")
            try Data(#"{"remaining": 42}"#.utf8).write(to: url)

            #expect(try AppConfig.load(from: url).setupCompleted == true)
            #expect(AppConfig().setupCompleted == false)
        }
    }

    @Test("a partial backpack object decodes with safe defaults")
    func partialBackpackDecodes() throws {
        let fixture = #"{"backpack": {"enabled": true, "intensity": "aggressive"}}"#
        let config = try JSONDecoder().decode(AppConfig.self, from: Data(fixture.utf8))

        #expect(config.backpack.enabled == true)
        #expect(config.backpack.intensity == .aggressive)
        #expect(config.backpack.basis == .temperature)
        #expect(config.backpack.freezeApps == false)
        #expect(config.backpack.onlyWhenLidClosed == true)
        #expect(config.backpack.customOrder.isEmpty)
    }

    @Test("missing files use defaults and malformed files fail loudly")
    func missingAndMalformedFiles() throws {
        try withTemporaryDirectory { directory in
            let missing = directory.appendingPathComponent("missing/config.json")
            #expect(try AppConfig.load(from: missing) == AppConfig())

            let malformed = directory.appendingPathComponent("malformed.json")
            try Data("not json".utf8).write(to: malformed)
            #expect(throws: DecodingError.self) {
                try AppConfig.load(from: malformed)
            }
        }
    }
}

@Suite("Licence")
struct LicenceTests {
    @Test("accepts the activation vector generated by generate-activation.js")
    func acceptsNodeGeneratedVector() {
        let result = Licence.verify("  \(validActivationCode)\n")

        #expect(result.valid == true)
        #expect(result.email == "native-vector@example.com")
        #expect(result.tier == "lifetime")
        #expect(result.reason == nil)
    }

    @Test("rejects malformed activation-code envelopes")
    func rejectsMalformedEnvelopes() {
        let malformed: [String?] = [nil, "", "not-a-code", "MCA-no-dot", "MCA-.signature", "MCA-payload."]
        for code in malformed {
            #expect(Licence.verify(code).valid == false)
        }
    }

    @Test("rejects a modified payload even though its envelope is valid")
    func rejectsTamperedPayload() {
        var characters = Array(validActivationCode)
        characters[4] = "X" // first payload character: still valid base64url, wrong signature
        let tampered = String(characters)
        #expect(tampered != validActivationCode)
        #expect(Licence.verify(tampered).valid == false)
    }

    @Test("rejects malformed and wrong-length signatures")
    func rejectsInvalidSignatures() {
        let envelope = "MCA-\(validActivationCode.split(separator: ".")[0])"
        #expect(Licence.verify("\(envelope).%%%").valid == false)
        #expect(Licence.verify("\(envelope).AA").valid == false)
        #expect(Licence.verify("\(envelope).AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA").valid == false)
    }
}
