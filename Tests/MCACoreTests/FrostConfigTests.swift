import Foundation
import Testing
@testable import MCACore

struct FrostConfigTests {
    @Test("Legacy frostOverlay false loads as Off")
    func legacyOff() throws {
        let data = Data(#"{"frostOverlay": false}"#.utf8)
        let config = try JSONDecoder().decode(AppConfig.self, from: data)
        #expect(config.frostEffect == .off)
        #expect(config.frostOverlay == false)
        #expect(config.frostVisibility == .always)
        #expect(config.frostAnimation == .melt)
    }

    @Test("Effect, visibility and animation round-trip and keep the legacy boolean")
    func roundTrip() throws {
        var config = AppConfig()
        config.frostEffect = .edge
        config.frostVisibility = .frontmost
        config.frostAnimation = .fade

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(AppConfig.self, from: data)
        #expect(decoded == config)
        #expect(decoded.frostEffect == .edge)
        #expect(decoded.frostVisibility == .frontmost)
        #expect(decoded.frostAnimation == .fade)

        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(object?["frostOverlay"] as? Bool == true)
        #expect(object?["frostEffect"] as? String == "edge")
        #expect(object?["frostVisibility"] as? String == "frontmost")
        #expect(object?["frostAnimation"] as? String == "fade")
    }

    @Test("Unknown frost values fall back to the defaults")
    func invalidValues() throws {
        let json = #"{"frostEffect":"neon","frostVisibility":"sometimes","frostAnimation":"spin"}"#
        let config = try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
        #expect(config.frostEffect == .frost)
        #expect(config.frostVisibility == .always)
        #expect(config.frostAnimation == .melt)
    }
}
