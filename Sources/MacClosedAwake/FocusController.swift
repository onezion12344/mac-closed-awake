import AppKit
import Combine
import Foundation
import MCACore

/// What the Focus tab can set for one app.
enum FocusAppMode: String, CaseIterable, Sendable {
    case off = "Off"
    case hide = "Hide"
    case block = "Block"
    case vault = "Vault"
}

/// A render-ready snapshot of the shield. `FocusShield` and `AppVault` stay
/// the source of truth; views read only this value.
struct FocusSnapshot: Equatable {
    var isActive = false
    var sessionEnd: Date?
    var blockedBundleIds: Set<String> = []
    var hiddenBundleIds: Set<String> = []
    var vaultedBundleIds: Set<String> = []
    var challenge: FocusChallenge = .math
    var graceSeconds = 300
    var vaultEntries: [VaultEntry] = []
    var lastError: String?
    var loadWarning: String?
    var busy = false
    /// True when the manifest could not be read. Vault actions stay disabled
    /// rather than quitting an app and then failing the move.
    var vaultUnavailable = false
}

/// Wires the pure `FocusShield` + `AppVault` cores to AppKit: activation is
/// observed, blocked apps are hidden and challenged, and vault moves happen
/// only after the app quits. No Accessibility, Screen Recording or Automation
/// permission is involved — `NSWorkspace` and `NSRunningApplication` are
/// public APIs.
@MainActor
final class FocusController: ObservableObject {
    @Published private(set) var snapshot = FocusSnapshot()

    let shield: FocusShield
    let vault: AppVault

    private let challenge = ChallengeWindowController()
    private var observer: NSObjectProtocol?
    private var isBusy = false
    private var lastError: String?
    private var loadWarning: String?
    private var vaultUnavailable = false
    /// Called after a bundle moves into or out of the vault, so the app list
    /// and running markers can be rescanned.
    var onVaultChanged: (() -> Void)?
    /// The last manifest read taken on the main actor. `AppVault.entries` is
    /// mutated by the detached move/restore tasks, so the render snapshot and
    /// lookups never read it while `isBusy` is true.
    private var cachedVaultEntries: [VaultEntry] = []

    init(configDirectory: URL? = nil) {
        let directory = configDirectory
            ?? AppConfig.defaultStoreURL().deletingLastPathComponent()
        self.shield = FocusShield(
            configURL: directory.appendingPathComponent("focus-shield.json", isDirectory: false)
        )
        self.vault = AppVault(
            manifestURL: directory.appendingPathComponent(
                "vault-manifest.json",
                isDirectory: false
            ),
            vaultDir: directory.appendingPathComponent("vault", isDirectory: true)
        )
    }

    // MARK: - Lifecycle

    /// Explicit load, then observation. A corrupt shield file is moved aside
    /// and replaced so a decode failure cannot wedge the tab forever; a vault
    /// manifest is never replaced, because its entries are the only record of
    /// where moved bundles came from.
    func start() {
        do {
            try shield.load()
        } catch {
            let corruptURL = shield.configURL.appendingPathExtension("corrupt")
            try? FileManager.default.removeItem(at: corruptURL)
            let moved = (try? FileManager.default.moveItem(
                at: shield.configURL,
                to: corruptURL
            )) != nil
            if moved {
                loadWarning = "Focus settings were unreadable and were reset. "
                    + "The old file is kept as \(corruptURL.lastPathComponent)."
            } else {
                loadWarning = "Focus settings could not be read: \(error.localizedDescription)"
            }
            // Missing file loads as defaults; the corrupt one is out of the way.
            try? shield.load()
        }

        do {
            try vault.load()
            vaultUnavailable = false
        } catch {
            vaultUnavailable = true
            loadWarning = [
                loadWarning,
                "The vault manifest could not be read: \(error.localizedDescription). "
                    + "Vault actions are disabled until it is fixed.",
            ]
            .compactMap { $0 }
            .joined(separator: " ")
        }
        cachedVaultEntries = vault.entries

        if observer == nil {
            observer = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                MainActor.assumeIsolated { () -> Void in
                    guard let self,
                          let app = note.userInfo?[NSWorkspace.applicationUserInfoKey]
                            as? NSRunningApplication
                    else { return }
                    self.handleActivation(app)
                }
            }
        }
        refreshSnapshot()
    }

    /// Quitting the app ends the session. The save is best effort: the process
    /// is going away, and the next launch must not resume "until stopped".
    func shutdown() {
        shield.stopSession()
        challenge.dismiss()
        try? shield.save()
        refreshSnapshot()
    }

    deinit {
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    // MARK: - Snapshot

    func refreshSnapshot() {
        var next = FocusSnapshot()
        next.isActive = shield.isActive()
        next.sessionEnd = shield.config.sessionEnd
        next.blockedBundleIds = shield.config.blockedBundleIds
        next.hiddenBundleIds = shield.config.hiddenBundleIds
        next.vaultedBundleIds = shield.config.vaultedBundleIds
        next.challenge = shield.config.challenge
        next.graceSeconds = shield.config.graceSeconds
        next.vaultEntries = cachedVaultEntries
        next.lastError = lastError
        next.loadWarning = loadWarning
        next.busy = isBusy
        next.vaultUnavailable = vaultUnavailable
        if next != snapshot { snapshot = next }
    }

    func clearError() {
        lastError = nil
        refreshSnapshot()
    }

    func eligibility(bundleId: String, path: String) -> VaultEligibility {
        vault.eligibility(bundleId: bundleId, bundlePath: path)
    }

    // MARK: - Session

    func startSession(minutes: Int?) {
        shield.startSession(minutes: minutes)
        lastError = nil
        persistShield()
        refreshSnapshot()
    }

    func stopSession() {
        shield.stopSession()
        challenge.dismiss()
        persistShield()
        refreshSnapshot()
    }

    // MARK: - Settings

    func setChallenge(_ value: FocusChallenge) {
        shield.config.challenge = value
        persistShield()
        refreshSnapshot()
    }

    /// The UI works in whole minutes; the core stores seconds. Clamped so a
    /// zero-second grace window can never be configured.
    func setGraceMinutes(_ minutes: Int) {
        let clamped = min(max(minutes, 1), 60)
        shield.config.graceSeconds = clamped * 60
        persistShield()
        refreshSnapshot()
    }

    // MARK: - App modes

    func setMode(bundleId: String, name: String, path: String, mode: FocusAppMode) async {
        guard !isBusy else { return }
        guard bundleId != Bundle.main.bundleIdentifier else {
            lastError = "MacClosedAwake cannot block or vault itself."
            refreshSnapshot()
            return
        }
        if cachedVaultEntries.contains(where: { $0.bundleId == bundleId }) {
            lastError = "\(name) is in the vault. Restore it instead."
            refreshSnapshot()
            return
        }

        switch mode {
        case .off:
            shield.config.blockedBundleIds.remove(bundleId)
            shield.config.hiddenBundleIds.remove(bundleId)
            shield.config.vaultedBundleIds.remove(bundleId)
            lastError = nil
            persistShield()
            refreshSnapshot()
        case .hide:
            let wasHidden = shield.config.hiddenBundleIds.contains(bundleId)
            shield.config.hiddenBundleIds.insert(bundleId)
            shield.config.blockedBundleIds.remove(bundleId)
            shield.config.vaultedBundleIds.remove(bundleId)
            lastError = nil
            persistShield()
            refreshSnapshot()
            if !wasHidden {
                applyHideNow(bundleId: bundleId)
            }
        case .block:
            let wasBlocked = shield.config.blockedBundleIds.contains(bundleId)
            shield.config.blockedBundleIds.insert(bundleId)
            shield.config.hiddenBundleIds.remove(bundleId)
            shield.config.vaultedBundleIds.remove(bundleId)
            lastError = nil
            persistShield()
            refreshSnapshot()
            // A rule the user just set must do something now. Waiting for the
            // app's next activation meant clicking Block on an app that was
            // already open looked broken.
            if !wasBlocked {
                applyBlockNow(bundleId: bundleId)
            }
        case .vault:
            await vaultApp(bundleId: bundleId, name: name, path: path)
        }
    }

    private func vaultApp(bundleId: String, name: String, path: String) async {
        guard bundleId != Bundle.main.bundleIdentifier else {
            lastError = "MacClosedAwake cannot vault itself."
            refreshSnapshot()
            return
        }
        guard !vaultUnavailable else {
            lastError = "Vault actions are disabled because the vault manifest could not be read."
            refreshSnapshot()
            return
        }
        // Preflight everything the core checks before the move, so a failure
        // never costs the user a quit app.
        do {
            try vault.preflightVault(bundleId: bundleId, bundlePath: path)
        } catch {
            lastError = "Could not vault \(name): \(error.localizedDescription)"
            refreshSnapshot()
            return
        }

        isBusy = true
        lastError = nil
        refreshSnapshot()
        defer {
            // The detached call has finished by now, so re-reading the
            // manifest here is safe and picks up any rollback the core did.
            cachedVaultEntries = vault.entries
            isBusy = false
            refreshSnapshot()
        }

        // Never move a running bundle. terminate() still lets the app run its
        // own save prompts; a refusal aborts the vault rather than forcing it.
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
        for app in running where !app.isTerminated {
            _ = app.terminate()
        }
        guard await waitForTermination(running) else {
            lastError = "\(name) did not quit, so it was not vaulted."
            return
        }
        // A relaunch during the quit wait puts a running bundle back under the
        // move; abort rather than vault an app that is open.
        let relaunched = NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleId)
            .filter { !$0.isTerminated }
        guard relaunched.isEmpty else {
            lastError = "\(name) was relaunched while quitting, so it was not vaulted."
            return
        }

        do {
            let vault = self.vault
            let entry = try await Task.detached(priority: .userInitiated) {
                try vault.vault(bundleId: bundleId, name: name, bundlePath: path)
            }.value
            await Self.runLsregister(["-u", entry.originalPath])
            shield.config.vaultedBundleIds.insert(bundleId)
            shield.config.blockedBundleIds.remove(bundleId)
            shield.config.hiddenBundleIds.remove(bundleId)
            persistShield()
            onVaultChanged?()
        } catch {
            lastError = "Could not vault \(name): \(error.localizedDescription)"
        }
    }

    // MARK: - Restore

    func beginRestore(bundleId: String) {
        guard !isBusy else { return }
        guard let entry = cachedVaultEntries.first(where: { $0.bundleId == bundleId }) else {
            lastError = "That app is not in the vault."
            refreshSnapshot()
            return
        }
        guard !challenge.isPresented else {
            lastError = "Finish the open challenge before restoring another app."
            refreshSnapshot()
            return
        }

        presentChallenge(
            key: "restore:\(bundleId)",
            appName: entry.name,
            icon: NSWorkspace.shared.icon(forFile: entry.vaultPath),
            submitLabel: "Restore"
        ) { [weak self] in
            Task { await self?.restore(bundleId: bundleId) }
        } onGiveUp: {}
    }

    private func restore(bundleId: String) async {
        guard !isBusy else { return }
        guard let entry = cachedVaultEntries.first(where: { $0.bundleId == bundleId }) else {
            return
        }

        isBusy = true
        lastError = nil
        refreshSnapshot()
        defer {
            cachedVaultEntries = vault.entries
            isBusy = false
            refreshSnapshot()
        }

        do {
            let vault = self.vault
            let url = try await Task.detached(priority: .userInitiated) {
                try vault.restore(bundleId: bundleId)
            }.value
            await Self.runLsregister(["-f", url.path])
            shield.config.vaultedBundleIds.remove(bundleId)
            persistShield()
            onVaultChanged?()
            let configuration = NSWorkspace.OpenConfiguration()
            _ = try? await NSWorkspace.shared.openApplication(
                at: url,
                configuration: configuration
            )
        } catch {
            lastError = "Could not restore \(entry.name): \(error.localizedDescription)"
        }
    }

    // MARK: - Activation

    /// Applies a rule that was just saved to instances already open. Without
    /// this, blocking an app while it is running would do nothing until it is
    /// reactivated, which made the button look inert.
    private func applyBlockNow(bundleId: String) {
        let running = NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleId)
            .filter { !$0.isTerminated }
        for app in running {
            handleActivation(app)
        }
    }

    /// A hidden app has no challenge: it is simply sent away every time it
    /// opens. Switching the rule to Off is the way back.
    private func applyHideNow(bundleId: String) {
        let running = NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleId)
            .filter { !$0.isTerminated }
        for app in running {
            _ = app.hide()
        }
        if challenge.presentedKey == "grant:\(bundleId)" {
            challenge.dismiss()
        }
    }

    private func handleActivation(_ app: NSRunningApplication) {
        guard let bundleId = app.bundleIdentifier else { return }
        // The challenge panel activates this app; never challenge ourselves.
        guard bundleId != Bundle.main.bundleIdentifier else { return }

        switch shield.decision(bundleId: bundleId) {
        case .allowed:
            return
        case .hidden:
            _ = app.hide()
            if challenge.presentedKey == "grant:\(bundleId)" {
                challenge.dismiss()
            }
            return
        case .blocked:
            break
        }

        // Hide before the pending-challenge guard. Clicking the blocked app's
        // Dock icon or reopening it from Spotlight unhides and activates it;
        // returning early would leave it usable around the open panel.
        _ = app.hide()
        guard challenge.presentedKey != "grant:\(bundleId)" else {
            challenge.bringToFront()
            return
        }

        presentChallenge(
            key: "grant:\(bundleId)",
            appName: app.localizedName ?? bundleId,
            icon: app.icon,
            submitLabel: "Open"
        ) { [weak self, weak app] in
            guard let self else { return }
            self.shield.grantGrace(bundleId: bundleId)
            self.refreshSnapshot()
            app?.unhide()
            _ = app?.activate()
        } onGiveUp: { [weak app] in
            // A hide can be refused (for example while a modal sheet is up).
            // Retry so giving up never leaves the app usable.
            _ = app?.hide()
        }
    }

    private func presentChallenge(
        key: String,
        appName: String,
        icon: NSImage?,
        submitLabel: String,
        onPass: @escaping () -> Void,
        onGiveUp: @escaping () -> Void
    ) {
        let config = shield.config
        challenge.present(ChallengeWindowController.Request(
            key: key,
            appName: appName,
            icon: icon,
            submitLabel: submitLabel,
            challenge: config.challenge,
            // Clamp at use: a hand-edited config with zero must still produce
            // a challenge that can be passed.
            math: MathChallenge.make(count: max(1, config.mathProblems)),
            wait: WaitChallenge(start: Date(), seconds: max(1, config.waitSeconds)),
            type: TypeChallenge(),
            onPass: onPass,
            onGiveUp: onGiveUp
        ))
    }

    // MARK: - Helpers

    private func persistShield() {
        do {
            try shield.save()
        } catch {
            lastError = "Could not save focus settings: \(error.localizedDescription)"
        }
    }

    private func waitForTermination(_ apps: [NSRunningApplication]) async -> Bool {
        guard !apps.isEmpty else { return true }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if apps.allSatisfy({ $0.isTerminated }) { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return apps.allSatisfy({ $0.isTerminated })
    }

    /// Launch Services registration is slow and can hang; run it off the main
    /// thread with a hard cap so a stuck process cannot freeze the dashboard.
    private nonisolated static func runLsregister(_ arguments: [String]) async {
        let lsregisterPath =
            "/System/Library/Frameworks/CoreServices.framework/Frameworks/"
            + "LaunchServices.framework/Support/lsregister"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: lsregisterPath)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return
        }
        let deadline = Date().addingTimeInterval(10)
        while process.isRunning, Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        if process.isRunning { process.terminate() }
    }
}
