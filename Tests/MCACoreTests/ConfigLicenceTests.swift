import CryptoKit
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
        #expect(config.isAwake == false)
        #expect(config.isPro == false)
        #expect(config.keepDisplayAwake == true)
        #expect(config.licenseKey == "")
        #expect(config.nuclearSudoInstalled == false)
        #expect(config.proEmail == "")
        #expect(config.proPlan == "")
        #expect(config.proUpdatesUntil == nil)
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
            config.isAwake = true
            config.isPro = true
            config.keepDisplayAwake = false
            config.licenseKey = validActivationCode
            config.nuclearSudoInstalled = true
            config.proEmail = "native-vector@example.com"
            config.proPlan = "lifetime"
            config.proUpdatesUntil = 1_900_000_000_000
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

    @Test("reads plan and updates window from a Paddle-era payload")
    func readsPlanAndUpdatesWindow() {
        let key = Curve25519.Signing.PrivateKey()
        let issuedAt: Int64 = 1_800_000_000_000
        let updatesUntil = issuedAt + 365 * 24 * 60 * 60 * 1000
        let token = licenceToken(key, payload: [
            "email": "buyer@example.com",
            "plan": "pro",
            "tier": "pro",
            "issued_at": issuedAt,
            "updates_until": updatesUntil,
            "ts": issuedAt,
        ])

        let result = Licence.verify(
            token,
            now: Date(timeIntervalSince1970: Double(issuedAt) / 1000),
            publicKey: key.publicKey
        )

        #expect(result.valid == true)
        #expect(result.email == "buyer@example.com")
        #expect(result.plan == "pro")
        #expect(result.issuedAt == issuedAt)
        #expect(result.updatesUntil == updatesUntil)
        #expect(result.updatesExpired == false)
    }

    @Test("expired updates keep the license valid after the grace window")
    func expiredUpdatesStayValid() {
        let key = Curve25519.Signing.PrivateKey()
        let issuedAt: Int64 = 1_700_000_000_000
        let updatesUntil = issuedAt + 365 * 24 * 60 * 60 * 1000
        let token = licenceToken(key, payload: [
            "email": "pro@example.com",
            "plan": "pro",
            "issued_at": issuedAt,
            "updates_until": updatesUntil,
        ])

        let withinGrace = Licence.verify(
            token,
            now: Date(timeIntervalSince1970: Double(updatesUntil + 2 * 24 * 60 * 60 * 1000) / 1000),
            publicKey: key.publicKey
        )
        #expect(withinGrace.valid == true)
        #expect(withinGrace.updatesExpired == false)

        let afterGrace = Licence.verify(
            token,
            now: Date(timeIntervalSince1970: Double(updatesUntil + 8 * 24 * 60 * 60 * 1000) / 1000),
            publicKey: key.publicKey
        )
        #expect(afterGrace.valid == true)
        #expect(afterGrace.updatesExpired == true)
    }

    @Test("lifetime tokens never expire the updates window")
    func lifetimeNeverExpiresUpdates() {
        let key = Curve25519.Signing.PrivateKey()
        let token = licenceToken(key, payload: [
            "email": "lifetime@example.com",
            "plan": "lifetime",
            "issued_at": 1_700_000_000_000,
        ])

        let result = Licence.verify(
            token,
            now: Date(timeIntervalSince1970: 2_000_000_000),
            publicKey: key.publicKey
        )
        #expect(result.valid == true)
        #expect(result.plan == "lifetime")
        #expect(result.updatesUntil == nil)
        #expect(result.updatesExpired == false)
    }

    @Test("a tampered Paddle-era payload fails signature verification")
    func rejectsTamperedPaddlePayload() {
        let key = Curve25519.Signing.PrivateKey()
        let token = licenceToken(key, payload: [
            "email": "buyer@example.com",
            "plan": "pro",
            "issued_at": 1_700_000_000_000,
        ])

        var characters = Array(token)
        characters[4] = characters[4] == "A" ? "B" : "A"
        let tampered = String(characters)
        #expect(Licence.verify(tampered, publicKey: key.publicKey).valid == false)
    }
}

private func licenceToken(
    _ privateKey: Curve25519.Signing.PrivateKey,
    payload: [String: Any]
) -> String {
    let data = try! JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    let payloadText = base64URL(data)
    let signature = try! privateKey.signature(for: Data(payloadText.utf8))
    return "MCA-\(payloadText).\(base64URL(signature))"
}

private func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}
