import Foundation
import Testing
@testable import MCACore

// MARK: - Helpers

private func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("MCACoreVaultTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory)
}

/// A temp `/Applications`-like root plus a vault and manifest. Tests never
/// point an application root at a real `/Applications`.
private struct VaultFixture {
    let directory: URL
    let applications: URL
    let vaultDir: URL
    let manifestURL: URL
    let vault: AppVault

    init(directory: URL) throws {
        self.directory = directory
        self.applications = directory.appendingPathComponent("Applications", isDirectory: true)
        self.vaultDir = directory.appendingPathComponent("vault", isDirectory: true)
        self.manifestURL = directory.appendingPathComponent("vault-manifest.json", isDirectory: false)
        try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
        self.vault = AppVault(
            manifestURL: manifestURL,
            vaultDir: vaultDir,
            applicationRoots: [applications]
        )
    }

    func makeFakeApp(named name: String) throws -> URL {
        let url = applications.appendingPathComponent("\(name).app", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data("fake bundle".utf8).write(to: url.appendingPathComponent("Info.plist"))
        return url
    }

    func reloadedVault() -> AppVault {
        AppVault(manifestURL: manifestURL, vaultDir: vaultDir, applicationRoots: [applications])
    }
}

private func isHidden(_ url: URL) throws -> Bool {
    try url.resourceValues(forKeys: [.isHiddenKey]).isHidden == true
}

// MARK: - Eligibility

@Suite("AppVault eligibility")
struct AppVaultEligibilityTests {
    @Test("default roots are /Applications and ~/Applications")
    func defaultRoots() {
        let paths = AppVault.defaultApplicationRoots().map(\.path)

        #expect(paths.contains("/Applications"))
        #expect(paths.contains { $0.hasSuffix("/Applications") && $0 != "/Applications" })
    }

    @Test("a user bundle under an application root is eligible")
    func eligibleUserBundle() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let app = try fixture.makeFakeApp(named: "Fake")

            #expect(fixture.vault.eligibility(bundleId: "com.example.fake", bundlePath: app.path) == .eligible)
        }
    }

    @Test("the application root itself is refused")
    func applicationRootIsRefused() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)

            #expect(fixture.vault.eligibility(bundleId: "com.example.root", bundlePath: fixture.applications.path) == .outsideApplications)

            #expect(throws: VaultError.ineligible(.outsideApplications)) {
                _ = try fixture.vault.vault(bundleId: "com.example.root", name: "Applications", bundlePath: fixture.applications.path)
            }

            var isDirectory = ObjCBool(false)
            #expect(FileManager.default.fileExists(atPath: fixture.applications.path, isDirectory: &isDirectory))
            #expect(isDirectory.boolValue)
        }
    }

    @Test("a plain file under the root is not a bundle")
    func plainFileIsRefused() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let notes = fixture.applications.appendingPathComponent("Notes.txt", isDirectory: false)
            try Data("notes".utf8).write(to: notes)

            #expect(fixture.vault.eligibility(bundleId: "com.example.notes", bundlePath: notes.path) == .outsideApplications)

            #expect(throws: VaultError.ineligible(.outsideApplications)) {
                _ = try fixture.vault.vault(bundleId: "com.example.notes", name: "Notes", bundlePath: notes.path)
            }

            #expect(FileManager.default.fileExists(atPath: notes.path))
        }
    }

    @Test("an executable nested inside a bundle is refused")
    func nestedExecutableIsRefused() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let bundle = try fixture.makeFakeApp(named: "Foo")
            let executable = bundle.appendingPathComponent("Contents/MacOS/Foo", isDirectory: false)
            try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("binary".utf8).write(to: executable)

            #expect(fixture.vault.eligibility(bundleId: "com.example.foo", bundlePath: executable.path) == .outsideApplications)

            #expect(throws: VaultError.ineligible(.outsideApplications)) {
                _ = try fixture.vault.vault(bundleId: "com.example.foo", name: "Foo", bundlePath: executable.path)
            }

            #expect(try String(contentsOf: executable, encoding: .utf8) == "binary")
            #expect(FileManager.default.fileExists(atPath: bundle.path))
        }
    }

    @Test("a bundle nested inside another bundle is refused")
    func nestedBundleIsRefused() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let outer = try fixture.makeFakeApp(named: "Outer")
            let nested = outer.appendingPathComponent("Contents/Nested.app", isDirectory: true)
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)

            #expect(fixture.vault.eligibility(bundleId: "com.example.nested", bundlePath: nested.path) == .outsideApplications)

            #expect(throws: VaultError.ineligible(.outsideApplications)) {
                _ = try fixture.vault.vault(bundleId: "com.example.nested", name: "Nested", bundlePath: nested.path)
            }

            #expect(FileManager.default.fileExists(atPath: nested.path))
            #expect(FileManager.default.fileExists(atPath: outer.path))
        }
    }

    @Test("a symlinked parent cannot escape the application root")
    func symlinkedParentEscapeIsRefused() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let outside = directory.appendingPathComponent("Outside/Real", isDirectory: true)
            let realBundle = outside.appendingPathComponent("Fake.app", isDirectory: true)
            try FileManager.default.createDirectory(at: realBundle, withIntermediateDirectories: true)
            let link = fixture.applications.appendingPathComponent("Link", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
            let viaLink = link.appendingPathComponent("Fake.app", isDirectory: true).path

            #expect(fixture.vault.eligibility(bundleId: "com.example.fake", bundlePath: viaLink) == .outsideApplications)

            #expect(throws: VaultError.ineligible(.outsideApplications)) {
                _ = try fixture.vault.vault(bundleId: "com.example.fake", name: "Fake", bundlePath: viaLink)
            }

            #expect(FileManager.default.fileExists(atPath: realBundle.path))
            #expect(FileManager.default.fileExists(atPath: link.path))
        }
    }

    @Test("a missing path is reported missing")
    func missingBundle() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let path = fixture.applications.appendingPathComponent("Ghost.app").path

            #expect(fixture.vault.eligibility(bundleId: "com.example.ghost", bundlePath: path) == .missing)
        }
    }

    @Test("com.apple bundle identifiers are always system apps")
    func appleBundleIdIsSystem() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let app = try fixture.makeFakeApp(named: "AppleFake")

            #expect(fixture.vault.eligibility(bundleId: "com.apple.Fake", bundlePath: app.path) == .systemApp)
        }
    }

    @Test("paths under /System/Applications are system apps")
    func systemApplicationsPath() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)

            #expect(
                fixture.vault.eligibility(
                    bundleId: "com.example.fake",
                    bundlePath: "/System/Applications/Fake.app"
                ) == .systemApp
            )
            #expect(
                fixture.vault.eligibility(
                    bundleId: "com.example.fake",
                    bundlePath: "/System/Applications/Utilities/Fake.app"
                ) == .systemApp
            )
        }
    }

    @Test("an existing bundle outside every root is refused")
    func outsideApplications() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let elsewhere = directory.appendingPathComponent("Elsewhere/Fake.app", isDirectory: true)
            try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)

            #expect(fixture.vault.eligibility(bundleId: "com.example.fake", bundlePath: elsewhere.path) == .outsideApplications)
        }
    }

    @Test("an empty bundle path is missing, never the current directory")
    func emptyPathIsMissing() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)

            #expect(fixture.vault.eligibility(bundleId: "com.example.fake", bundlePath: "") == .missing)
        }
    }

    @Test("a dot-dot path cannot escape an application root")
    func pathTraversalIsRefused() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let escapedTarget = directory.appendingPathComponent("Elsewhere/Fake.app", isDirectory: true)
            try FileManager.default.createDirectory(at: escapedTarget, withIntermediateDirectories: true)
            let escaped = fixture.applications
                .appendingPathComponent("../Elsewhere/Fake.app", isDirectory: true)
                .path

            #expect(fixture.vault.eligibility(bundleId: "com.example.fake", bundlePath: escaped) == .outsideApplications)
        }
    }
}

// MARK: - Vault

@Suite("AppVault vaulting")
struct AppVaultVaultTests {
    @Test("vaulting moves the bundle and records an entry")
    func vaultMovesBundle() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let app = try fixture.makeFakeApp(named: "Fake")

            let entry = try fixture.vault.vault(bundleId: "com.example.fake", name: "Fake", bundlePath: app.path)

            #expect(entry.bundleId == "com.example.fake")
            #expect(entry.name == "Fake")
            #expect(entry.originalPath == app.path)
            #expect(entry.vaultPath == fixture.vaultDir.appendingPathComponent("com.example.fake.app").path)
            #expect(abs(entry.hiddenAt.timeIntervalSinceNow) < 5)
            #expect(fixture.vault.entries == [entry])

            #expect(FileManager.default.fileExists(atPath: app.path) == false)
            #expect(FileManager.default.fileExists(atPath: entry.vaultPath))
            #expect(try isHidden(URL(fileURLWithPath: entry.vaultPath)))
            #expect(FileManager.default.fileExists(atPath: fixture.manifestURL.path))
        }
    }

    @Test("vaulting never deletes the bundle contents")
    func vaultPreservesContents() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let app = try fixture.makeFakeApp(named: "Fake")

            let entry = try fixture.vault.vault(bundleId: "com.example.fake", name: "Fake", bundlePath: app.path)

            let payload = URL(fileURLWithPath: entry.vaultPath).appendingPathComponent("Info.plist")
            #expect(try String(contentsOf: payload, encoding: .utf8) == "fake bundle")
        }
    }

    @Test("the manifest round-trips through a fresh instance")
    func manifestRoundTrip() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let app = try fixture.makeFakeApp(named: "Fake")
            let entry = try fixture.vault.vault(bundleId: "com.example.fake", name: "Fake", bundlePath: app.path)

            let reloaded = fixture.reloadedVault()
            try reloaded.load()

            #expect(reloaded.entries == [entry])
        }
    }

    @Test("a corrupt manifest load throws instead of forgetting entries")
    func corruptManifestThrowsOnLoad() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            try Data("{\"not\": [valid".utf8).write(to: fixture.manifestURL)

            #expect(throws: (any Error).self) {
                try fixture.vault.load()
            }

            #expect(fixture.vault.entries.isEmpty)
        }
    }

    @Test("vaulting refuses to overwrite a manifest it never loaded")
    func refusesToOverwriteUnloadedManifest() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let firstApp = try fixture.makeFakeApp(named: "First")
            let first = try fixture.vault.vault(bundleId: "com.example.first", name: "First", bundlePath: firstApp.path)

            // A fresh instance with an existing manifest, deliberately without
            // load(): its in-memory entries know nothing about `first`.
            let secondApp = try fixture.makeFakeApp(named: "Second")
            let unsynchronized = fixture.reloadedVault()

            #expect(throws: VaultError.manifestNotLoaded(fixture.manifestURL.path)) {
                _ = try unsynchronized.vault(bundleId: "com.example.second", name: "Second", bundlePath: secondApp.path)
            }

            #expect(FileManager.default.fileExists(atPath: secondApp.path))
            #expect(unsynchronized.entries.isEmpty)
            let onDisk = fixture.reloadedVault()
            try onDisk.load()
            #expect(onDisk.entries == [first])

            // Loading first makes the same operation safe.
            let synchronized = fixture.reloadedVault()
            try synchronized.load()
            let second = try synchronized.vault(bundleId: "com.example.second", name: "Second", bundlePath: secondApp.path)
            #expect(synchronized.entries == [first, second])
        }
    }

    @Test("an empty manifest saves and loads as an empty list")
    func emptyManifestRoundTrip() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)

            try fixture.vault.save()

            let reloaded = fixture.reloadedVault()
            try reloaded.load()
            #expect(reloaded.entries.isEmpty)
        }
    }

    @Test("Apple bundles are refused and left in place")
    func refusesAppleBundle() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let app = try fixture.makeFakeApp(named: "AppleFake")

            #expect(throws: VaultError.ineligible(.systemApp)) {
                _ = try fixture.vault.vault(bundleId: "com.apple.Fake", name: "AppleFake", bundlePath: app.path)
            }

            #expect(FileManager.default.fileExists(atPath: app.path))
            #expect(fixture.vault.entries.isEmpty)
            #expect(FileManager.default.fileExists(atPath: fixture.vaultDir.appendingPathComponent("com.apple.Fake.app").path) == false)
        }
    }

    @Test("bundles outside the application roots are refused and left in place")
    func refusesOutsideRoots() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let elsewhere = directory.appendingPathComponent("Elsewhere/Fake.app", isDirectory: true)
            try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)

            #expect(throws: VaultError.ineligible(.outsideApplications)) {
                _ = try fixture.vault.vault(bundleId: "com.example.fake", name: "Fake", bundlePath: elsewhere.path)
            }

            #expect(FileManager.default.fileExists(atPath: elsewhere.path))
            #expect(fixture.vault.entries.isEmpty)
        }
    }

    @Test("a missing bundle is refused")
    func refusesMissingBundle() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let path = fixture.applications.appendingPathComponent("Ghost.app").path

            #expect(throws: VaultError.ineligible(.missing)) {
                _ = try fixture.vault.vault(bundleId: "com.example.ghost", name: "Ghost", bundlePath: path)
            }

            #expect(fixture.vault.entries.isEmpty)
        }
    }

    @Test("a bundle id that could escape the vault is refused")
    func refusesUnsafeBundleId() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let app = try fixture.makeFakeApp(named: "Fake")

            #expect(throws: VaultError.invalidBundleId("../escaped")) {
                _ = try fixture.vault.vault(bundleId: "../escaped", name: "Fake", bundlePath: app.path)
            }

            #expect(FileManager.default.fileExists(atPath: app.path))
            #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("escaped.app").path) == false)
            #expect(fixture.vault.entries.isEmpty)
        }
    }

    @Test("vaulting the same bundle twice is refused")
    func refusesDuplicateVault() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let app = try fixture.makeFakeApp(named: "Fake")
            _ = try fixture.vault.vault(bundleId: "com.example.fake", name: "Fake", bundlePath: app.path)

            #expect(throws: VaultError.alreadyVaulted("com.example.fake")) {
                _ = try fixture.vault.vault(bundleId: "com.example.fake", name: "Fake", bundlePath: app.path)
            }

            #expect(fixture.vault.entries.count == 1)
        }
    }

    @Test("an occupied vault destination is refused without moving the source")
    func refusesOccupiedDestination() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let app = try fixture.makeFakeApp(named: "Fake")
            try FileManager.default.createDirectory(at: fixture.vaultDir, withIntermediateDirectories: true)
            let occupied = fixture.vaultDir.appendingPathComponent("com.example.fake.app", isDirectory: true)
            try FileManager.default.createDirectory(at: occupied, withIntermediateDirectories: true)

            #expect(throws: VaultError.destinationOccupied(occupied.path)) {
                _ = try fixture.vault.vault(bundleId: "com.example.fake", name: "Fake", bundlePath: app.path)
            }

            #expect(FileManager.default.fileExists(atPath: app.path))
            #expect(fixture.vault.entries.isEmpty)
        }
    }

    @Test("a manifest write failure rolls the moved bundle back")
    func rollsBackWhenManifestCannotBeWritten() throws {
        try withTemporaryDirectory { directory in
            let applications = directory.appendingPathComponent("Applications", isDirectory: true)
            let vaultDir = directory.appendingPathComponent("vault", isDirectory: true)
            try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
            // A regular file where the manifest's parent directory should be:
            // the move succeeds, then save() cannot create the directory.
            let blocker = directory.appendingPathComponent("blocker", isDirectory: false)
            try Data("not a directory".utf8).write(to: blocker)
            let vault = AppVault(
                manifestURL: blocker.appendingPathComponent("vault-manifest.json"),
                vaultDir: vaultDir,
                applicationRoots: [applications]
            )
            let app = applications.appendingPathComponent("Fake.app", isDirectory: true)
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)

            #expect(throws: (any Error).self) {
                _ = try vault.vault(bundleId: "com.example.fake", name: "Fake", bundlePath: app.path)
            }

            #expect(FileManager.default.fileExists(atPath: app.path))
            #expect(try isHidden(app) == false)
            #expect(vault.entries.isEmpty)
            #expect(FileManager.default.fileExists(atPath: vaultDir.appendingPathComponent("com.example.fake.app").path) == false)
        }
    }
}

// MARK: - Preflight

@Suite("AppVault preflight")
struct AppVaultPreflightTests {
    @Test("an eligible bundle passes and is left in place")
    func eligibleBundlePasses() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let app = try fixture.makeFakeApp(named: "Fake")

            try fixture.vault.preflightVault(bundleId: "com.example.fake", bundlePath: app.path)

            #expect(FileManager.default.fileExists(atPath: app.path))
            #expect(fixture.vault.entries.isEmpty)
            #expect(FileManager.default.fileExists(atPath: fixture.manifestURL.path) == false)
        }
    }

    @Test("an Apple bundle is refused before anything moves")
    func systemBundleRefused() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let app = try fixture.makeFakeApp(named: "AppleFake")

            #expect(throws: VaultError.ineligible(.systemApp)) {
                try fixture.vault.preflightVault(bundleId: "com.apple.Fake", bundlePath: app.path)
            }

            #expect(FileManager.default.fileExists(atPath: app.path))
        }
    }

    @Test("an unloaded manifest is refused before anything moves")
    func unloadedManifestRefused() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let firstApp = try fixture.makeFakeApp(named: "First")
            _ = try fixture.vault.vault(
                bundleId: "com.example.first",
                name: "First",
                bundlePath: firstApp.path
            )
            let secondApp = try fixture.makeFakeApp(named: "Second")
            let unsynchronized = fixture.reloadedVault()

            #expect(throws: VaultError.manifestNotLoaded(fixture.manifestURL.path)) {
                try unsynchronized.preflightVault(
                    bundleId: "com.example.second",
                    bundlePath: secondApp.path
                )
            }

            #expect(FileManager.default.fileExists(atPath: secondApp.path))
            #expect(unsynchronized.entries.isEmpty)
        }
    }

    @Test("an already vaulted bundle is refused")
    func alreadyVaultedRefused() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let app = try fixture.makeFakeApp(named: "Fake")
            _ = try fixture.vault.vault(
                bundleId: "com.example.fake",
                name: "Fake",
                bundlePath: app.path
            )

            #expect(throws: VaultError.alreadyVaulted("com.example.fake")) {
                try fixture.vault.preflightVault(
                    bundleId: "com.example.fake",
                    bundlePath: app.path
                )
            }
        }
    }

    @Test("an occupied vault destination is refused")
    func occupiedDestinationRefused() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let app = try fixture.makeFakeApp(named: "Fake")
            try FileManager.default.createDirectory(
                at: fixture.vaultDir,
                withIntermediateDirectories: true
            )
            let occupied = fixture.vaultDir.appendingPathComponent(
                "com.example.fake.app",
                isDirectory: true
            )
            try FileManager.default.createDirectory(at: occupied, withIntermediateDirectories: true)

            #expect(throws: VaultError.destinationOccupied(occupied.path)) {
                try fixture.vault.preflightVault(
                    bundleId: "com.example.fake",
                    bundlePath: app.path
                )
            }

            #expect(FileManager.default.fileExists(atPath: app.path))
        }
    }

    @Test("an unsafe bundle id is refused")
    func unsafeBundleIdRefused() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let app = try fixture.makeFakeApp(named: "Fake")

            #expect(throws: VaultError.invalidBundleId("../escaped")) {
                try fixture.vault.preflightVault(
                    bundleId: "../escaped",
                    bundlePath: app.path
                )
            }

            #expect(FileManager.default.fileExists(atPath: app.path))
        }
    }

    @Test("a missing bundle is refused")
    func missingBundleRefused() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let path = fixture.applications.appendingPathComponent("Ghost.app").path

            #expect(throws: VaultError.ineligible(.missing)) {
                try fixture.vault.preflightVault(
                    bundleId: "com.example.ghost",
                    bundlePath: path
                )
            }
        }
    }
}

// MARK: - Restore

@Suite("AppVault restore")
struct AppVaultRestoreTests {
    @Test("restoring moves the bundle back and clears the entry")
    func restoreMovesBundleBack() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let app = try fixture.makeFakeApp(named: "Fake")
            let entry = try fixture.vault.vault(bundleId: "com.example.fake", name: "Fake", bundlePath: app.path)

            let restored = try fixture.vault.restore(bundleId: "com.example.fake")

            #expect(restored.path == app.path)
            #expect(FileManager.default.fileExists(atPath: app.path))
            #expect(FileManager.default.fileExists(atPath: entry.vaultPath) == false)
            #expect(try isHidden(app) == false)
            #expect(fixture.vault.entries.isEmpty)

            let reloaded = fixture.reloadedVault()
            try reloaded.load()
            #expect(reloaded.entries.isEmpty)
        }
    }

    @Test("restoring an unknown bundle is refused")
    func restoreUnknownBundle() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)

            #expect(throws: VaultError.notVaulted("com.example.unknown")) {
                _ = try fixture.vault.restore(bundleId: "com.example.unknown")
            }
        }
    }

    @Test("restoring an unsafe bundle id is refused before building a path")
    func restoreUnsafeBundleId() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)

            #expect(throws: VaultError.invalidBundleId("../escaped")) {
                _ = try fixture.vault.restore(bundleId: "../escaped")
            }
        }
    }

    @Test("restoring over an occupied original path is refused and keeps the vault")
    func refusesOccupiedOriginalPath() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let app = try fixture.makeFakeApp(named: "Fake")
            let entry = try fixture.vault.vault(bundleId: "com.example.fake", name: "Fake", bundlePath: app.path)
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            try Data("occupied".utf8).write(to: app.appendingPathComponent("Info.plist"))

            #expect(throws: VaultError.originalPathOccupied(app.path)) {
                _ = try fixture.vault.restore(bundleId: "com.example.fake")
            }

            #expect(try String(contentsOf: app.appendingPathComponent("Info.plist"), encoding: .utf8) == "occupied")
            #expect(FileManager.default.fileExists(atPath: entry.vaultPath))
            #expect(fixture.vault.entries == [entry])
        }
    }

    @Test("a missing vaulted bundle is reported and the entry is kept")
    func reportsMissingVaultedBundle() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let app = try fixture.makeFakeApp(named: "Fake")
            let entry = try fixture.vault.vault(bundleId: "com.example.fake", name: "Fake", bundlePath: app.path)
            try FileManager.default.removeItem(atPath: entry.vaultPath)

            #expect(throws: VaultError.vaultedBundleMissing(entry.vaultPath)) {
                _ = try fixture.vault.restore(bundleId: "com.example.fake")
            }

            #expect(fixture.vault.entries == [entry])
        }
    }

    @Test("a manifest original path outside the roots is refused")
    func refusesTamperedOriginalPath() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let app = try fixture.makeFakeApp(named: "Fake")
            let entry = try fixture.vault.vault(bundleId: "com.example.fake", name: "Fake", bundlePath: app.path)

            let tampered = VaultEntry(
                bundleId: entry.bundleId,
                name: entry.name,
                originalPath: directory.appendingPathComponent("Elsewhere/Fake.app").path,
                vaultPath: entry.vaultPath,
                hiddenAt: entry.hiddenAt
            )
            try JSONEncoder().encode([tampered]).write(to: fixture.manifestURL, options: .atomic)

            let reloaded = fixture.reloadedVault()
            try reloaded.load()

            #expect(throws: VaultError.ineligible(.outsideApplications)) {
                _ = try reloaded.restore(bundleId: "com.example.fake")
            }

            #expect(FileManager.default.fileExists(atPath: entry.vaultPath))
        }
    }

    @Test("a manifest write failure during restore puts the bundle back in the vault")
    func rollsBackWhenRestoreManifestCannotBeWritten() throws {
        try withTemporaryDirectory { directory in
            let applications = directory.appendingPathComponent("Applications", isDirectory: true)
            let vaultDir = directory.appendingPathComponent("vault", isDirectory: true)
            let store = directory.appendingPathComponent("store", isDirectory: true)
            try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
            let vault = AppVault(
                manifestURL: store.appendingPathComponent("vault-manifest.json"),
                vaultDir: vaultDir,
                applicationRoots: [applications]
            )
            let app = applications.appendingPathComponent("Fake.app", isDirectory: true)
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            let entry = try vault.vault(bundleId: "com.example.fake", name: "Fake", bundlePath: app.path)

            // Replace the manifest directory with a regular file so the save
            // that follows the move back cannot succeed.
            try FileManager.default.removeItem(at: store)
            try Data("not a directory".utf8).write(to: store)

            #expect(throws: (any Error).self) {
                _ = try vault.restore(bundleId: "com.example.fake")
            }

            #expect(FileManager.default.fileExists(atPath: app.path) == false)
            #expect(FileManager.default.fileExists(atPath: entry.vaultPath))
            #expect(try isHidden(URL(fileURLWithPath: entry.vaultPath)))
            #expect(vault.entries == [entry])
        }
    }

    @Test("a manifest path outside the vault is refused")
    func refusesTamperedManifestPath() throws {
        try withTemporaryDirectory { directory in
            let fixture = try VaultFixture(directory: directory)
            let app = try fixture.makeFakeApp(named: "Fake")
            let entry = try fixture.vault.vault(bundleId: "com.example.fake", name: "Fake", bundlePath: app.path)

            let tampered = VaultEntry(
                bundleId: entry.bundleId,
                name: entry.name,
                originalPath: entry.originalPath,
                vaultPath: directory.appendingPathComponent("Elsewhere/Fake.app").path,
                hiddenAt: entry.hiddenAt
            )
            let data = try JSONEncoder().encode([tampered])
            try data.write(to: fixture.manifestURL, options: .atomic)

            let reloaded = fixture.reloadedVault()
            try reloaded.load()

            #expect(throws: VaultError.invalidVaultPath(tampered.vaultPath)) {
                _ = try reloaded.restore(bundleId: "com.example.fake")
            }
        }
    }
}

// MARK: - Safety

@Suite("AppVault safety")
struct AppVaultSafetyTests {
    @Test("a real system bundle is never eligible and is never touched")
    func realSystemBundleIsNotEligible() {
        let vault = AppVault(
            manifestURL: FileManager.default.temporaryDirectory.appendingPathComponent("unused-manifest.json"),
            vaultDir: FileManager.default.temporaryDirectory.appendingPathComponent("unused-vault", isDirectory: true)
        )

        #expect(vault.eligibility(bundleId: "com.apple.Safari", bundlePath: "/System/Applications/Safari.app") == .systemApp)
        #expect(vault.eligibility(bundleId: "com.apple.finder", bundlePath: "/System/Library/CoreServices/Finder.app") == .systemApp)
    }

    @Test("save creates the manifest parent directory")
    func saveCreatesManifestParent() throws {
        try withTemporaryDirectory { directory in
            let manifest = directory
                .appendingPathComponent("nested/deeper", isDirectory: true)
                .appendingPathComponent("vault-manifest.json", isDirectory: false)
            let vault = AppVault(
                manifestURL: manifest,
                vaultDir: directory.appendingPathComponent("vault", isDirectory: true),
                applicationRoots: [directory.appendingPathComponent("Applications", isDirectory: true)]
            )

            try vault.save()

            #expect(FileManager.default.fileExists(atPath: manifest.path))
        }
    }
}
