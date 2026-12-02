import AppKit
import Foundation

/// One `.app` bundle found in an application root.
struct InstalledApp: Identifiable, Equatable, Sendable {
    let bundleId: String
    let name: String
    let path: String
    let isSystem: Bool

    var id: String { bundleId }
}

/// Scans the standard application roots once and caches the result on the
/// main actor. The directory walk runs off the main thread; the Focus tab
/// triggers it only when it is first selected.
@MainActor
final class InstalledAppsStore {
    private var cache: [InstalledApp]?

    @discardableResult
    func loadIfNeeded() async -> [InstalledApp] {
        if let cache { return cache }
        return await reload()
    }

    @discardableResult
    func reload() async -> [InstalledApp] {
        let apps = await Task.detached(priority: .utility) {
            InstalledAppsStore.scan()
        }.value
        cache = apps
        return apps
    }

    /// Top-level `.app` bundles only. Folders such as `Utilities` are not
    /// descended into: the tab lists launchable apps, not helpers.
    nonisolated static func scan() -> [InstalledApp] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let roots: [(url: URL, isSystem: Bool)] = [
            (URL(fileURLWithPath: "/Applications", isDirectory: true), false),
            (URL(fileURLWithPath: "/Applications/Utilities", isDirectory: true), false),
            (home.appendingPathComponent("Applications", isDirectory: true), false),
            (URL(fileURLWithPath: "/System/Applications", isDirectory: true), true),
            (URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true), true),
        ]

        var found: [String: InstalledApp] = [:]
        for root in roots {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: root.url,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for entry in entries where entry.pathExtension.lowercased() == "app" {
                let isDirectory = (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?
                    .isDirectory ?? false
                guard isDirectory, let app = read(entry, isSystemRoot: root.isSystem) else {
                    continue
                }
                if let existing = found[app.bundleId] {
                    // A user copy shadows the system copy: it is the one the
                    // user can vault, and the one Launch Services prefers.
                    if existing.isSystem, !app.isSystem {
                        found[app.bundleId] = app
                    }
                } else {
                    found[app.bundleId] = app
                }
            }
        }

        return found.values.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private nonisolated static func read(_ url: URL, isSystemRoot: Bool) -> InstalledApp? {
        let infoURL = url.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data,
                  options: [],
                  format: nil
              ) as? [String: Any],
              let bundleId = plist["CFBundleIdentifier"] as? String,
              !bundleId.isEmpty
        else { return nil }

        let name = (plist["CFBundleDisplayName"] as? String)
            ?? (plist["CFBundleName"] as? String)
            ?? url.deletingPathExtension().lastPathComponent
        return InstalledApp(
            bundleId: bundleId,
            name: name,
            path: url.path,
            isSystem: isSystemRoot || bundleId.hasPrefix("com.apple.")
        )
    }
}
