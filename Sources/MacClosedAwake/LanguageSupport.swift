import Foundation
import MCACore

/// Persists the chosen language where AppKit reads it. The change takes
/// effect on the next launch: swapping `Bundle` localizations underneath a
/// live SwiftUI tree is not supported, and relaunching would thaw frozen apps
/// on the way out. Saying "next launch" is more honest than a broken switch.
enum LanguageSupport {
    static let appleLanguagesKey = "AppleLanguages"

    static func apply(_ language: AppLanguage, defaults: UserDefaults = .standard) {
        if let code = language.appleLanguageCode {
            defaults.set([code], forKey: appleLanguagesKey)
        } else {
            defaults.removeObject(forKey: appleLanguagesKey)
        }
    }

    /// The language macOS will actually use, for a setup preview label.
    static func effectiveCode(for language: AppLanguage) -> String {
        language.appleLanguageCode
            ?? Locale.preferredLanguages.first
            ?? "en"
    }
}
