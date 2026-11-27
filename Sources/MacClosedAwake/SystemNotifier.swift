import Foundation
import MCACore
import UserNotifications

/// User-facing notifications. A bare SwiftPM executable has no bundle proxy,
/// so notification APIs are only touched once the app is packaged (Task 5).
struct SystemNotifier: SessionNotifying {
    func notify(title: String, body: String) async {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        try? await UNUserNotificationCenter.current().add(request)
    }

    func requestAuthorization() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }
}

enum Format {
    static func clock(_ seconds: Int) -> String {
        guard seconds > 0 else { return "00:00" }
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let secs = seconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    static func short(_ seconds: Int) -> String {
        guard seconds > 0 else { return "0m" }
        if seconds >= 3600 {
            let hours = Double(seconds) / 3600
            return hours.rounded() == hours
                ? "\(Int(hours))h"
                : String(format: "%.1fh", hours)
        }
        return "\(max(1, seconds / 60))m"
    }

    static func megabytes(_ mb: Int) -> String {
        if mb >= 1024 { return String(format: "%.1f GB", Double(mb) / 1024) }
        return "\(mb) MB"
    }
}
