import AppKit
import Foundation
import MCACore

private struct ControlFailure: Error {
    let code: String
    let message: String
}

/// The app-side implementation of the MCP control surface. Every command is
/// intentionally explicit: an agent should not be able to reach a private
/// SwiftUI action by guessing a selector, and destructive commands require a
/// separate confirmation argument.
@MainActor
final class AppControlAPI {
    private let state: AppState

    init(state: AppState) {
        self.state = state
    }

    func handle(_ data: Data) async -> Data {
        let object: [String: Any]
        do {
            guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw ControlFailure(code: "bad_request", message: "Expected a JSON object.")
            }
            object = parsed
        } catch {
            return Self.encode(
                id: "",
                ok: false,
                result: nil,
                error: ["code": "bad_request", "message": "Invalid JSON."]
            )
        }

        let id = (object["id"] as? String) ?? ""
        guard let command = object["command"] as? String, !command.isEmpty else {
            return Self.encode(
                id: id,
                ok: false,
                result: nil,
                error: ["code": "bad_request", "message": "Missing command."]
            )
        }
        let args = (object["args"] as? [String: Any]) ?? [:]

        do {
            let result = try await dispatch(command, args: args)
            return Self.encode(id: id, ok: true, result: result, error: nil)
        } catch let failure as ControlFailure {
            return Self.encode(
                id: id,
                ok: false,
                result: nil,
                error: ["code": failure.code, "message": failure.message]
            )
        } catch {
            return Self.encode(
                id: id,
                ok: false,
                result: nil,
                error: ["code": "failed", "message": error.localizedDescription]
            )
        }
    }

    // MARK: - Dispatch

    private func dispatch(_ command: String, args: [String: Any]) async throws -> Any {
        switch command {
        case "capabilities":
            return Self.capabilities
        case "status":
            return status()
        case "config.get":
            return configObject()
        case "config.set":
            return try await setConfig(args)
        case "session.start":
            return try await startSession(args)
        case "session.stop":
            await state.stopSession()
            return status()
        case "rules.list":
            return rulesObject()
        case "rules.set":
            return try await setRule(args)
        case "rules.remove":
            return try await removeRule(args)
        case "workload.snapshot":
            return await workloadSnapshot()
        case "workload.freeze":
            return try await freezeApp(args)
        case "workload.unfreeze":
            return try await unfreezeApp(args)
        case "workload.unfreeze_all":
            await state.thawAll()
            return await workloadSnapshot()
        case "workload.kill":
            return try await killApp(args)
        case "agents.list":
            return agentsObject()
        case "agents.set_rule":
            return try await setAgentRule(args)
        case "agents.clear_rule":
            return try await clearAgentRule(args)
        case "focus.status":
            return focusObject()
        case "focus.apps":
            return await focusApps()
        case "focus.start":
            return try startFocus(args)
        case "focus.stop":
            state.stopFocusSession()
            return focusObject()
        case "focus.set_challenge":
            return try setFocusChallenge(args)
        case "focus.set_grace":
            return try setFocusGrace(args)
        case "focus.set_app_mode":
            return try await setFocusAppMode(args)
        case "focus.restore":
            return try restoreVault(args)
        case "disk.scan":
            return await diskScan()
        case "disk.delete":
            return try await diskDelete(args)
        case "disk.purge":
            return try await diskPurge(args)
        case "blockers.list":
            await state.refreshAssertions()
            return blockersObject()
        case "blockers.stop":
            return try await stopBlocker(args)
        case "licence.status":
            return licenceObject()
        case "licence.activate":
            return try activateLicence(args)
        case "licence.deactivate":
            state.deactivateLicence()
            return licenceObject()
        case "helper.status":
            return helperObject()
        case "helper.install":
            let ok = await state.installHelper()
            return ["ok": ok, "helper": helperObject()]
        case "nuclear.run":
            return try nuclear(args)
        case "ui.open":
            return try openUI(args)
        case "app.quit":
            return try quitApp(args)
        default:
            throw ControlFailure(code: "unknown_command", message: "Unknown command: \(command)")
        }
    }

    // MARK: - Status

    private func status() -> [String: Any] {
        [
            "app": [
                "version": state.appVersion,
                "dashboard_visible": state.dashboardVisible,
                "visible_tab": state.visibleTab?.rawValue ?? NSNull(),
                "is_pro": state.isPro,
                "trial_days": state.trialDaysRemaining,
            ],
            "session": sessionObject(),
            "config": configObject(),
            "helper": helperObject(),
            "power": powerObject(),
            "thermal": state.thermalLevel.rawValue,
            "nuclear_ready": state.nuclearReady,
            "frozen": state.frozenNames,
            "rules": rulesObject(),
            "agents": agentsObject(),
            "focus": focusObject(),
            "memory": memoryObject(),
            "disk_scanned": state.diskItems.count,
        ]
    }

    private func sessionObject() -> [String: Any] {
        let snapshot = state.sessionSnapshot
        return [
            "kind": snapshot.kind.rawValue,
            "active": snapshot.isActive,
            "remaining": snapshot.remaining,
            "total": snapshot.totalDuration,
            "title": state.statusTitle,
        ]
    }

    private func configObject() -> [String: Any] {
        guard let data = try? JSONEncoder().encode(state.config),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        object.removeValue(forKey: "licenseKey")
        object.removeValue(forKey: "proEmail")
        return object
    }

    private func helperObject() -> [String: Any] {
        [
            "healthy": state.helperHealthy,
            "sleep_disabled": state.helperSleepDisabled ?? NSNull(),
            "low_power_mode": state.lowPowerMode ?? NSNull(),
            "error": state.helperError ?? NSNull(),
        ]
    }

    private func powerObject() -> [String: Any] {
        guard let power = state.powerSnapshot else { return [:] }
        return ["on_ac": power.onAC, "percent": power.percent ?? NSNull()]
    }

    private func rulesObject() -> [[String: Any]] {
        state.rulesState.rules.map { row in
            [
                "bundle_id": row.bundleId,
                "name": row.name,
                "mode": row.mode.rawValue,
                "added_at": row.addedAt,
                "locked": row.locked,
            ]
        }
    }

    private func agentsObject() -> [[String: Any]] {
        state.agentRulesState.sessions.map { row in
            let declaration = row.declaration
            return [
                "session_id": row.session.id,
                "harness": row.session.harness.rawValue,
                "project": row.session.projectPath,
                "project_name": row.session.projectName,
                "source": row.session.sourceName,
                "source_bundle_id": row.session.sourceBundleId ?? NSNull(),
                "root_pid": Int(row.session.rootPid),
                "pids": row.session.pids.map(Int.init),
                "memory_mb": row.session.memoryMB,
                "manual_rule": row.match.map {
                    ["scope": $0.target.kind, "value": $0.target.value, "mode": $0.mode.rawValue]
                } ?? NSNull(),
                "declared": declaration.map {
                    [
                        "id": $0.id,
                        "mode": $0.mode.rawValue,
                        "max_concurrent": $0.maxConcurrent ?? NSNull(),
                        "expires_at": $0.expiresAt,
                        "remaining": $0.remainingSeconds(),
                    ]
                } ?? NSNull(),
                "effective_mode": row.effectiveMode?.rawValue ?? NSNull(),
            ]
        }
    }

    private func focusObject() -> [String: Any] {
        let focus = state.focusState
        return [
            "active": focus.isActive,
            "session_end": focus.sessionEnd.map { ISO8601DateFormatter().string(from: $0) } ?? NSNull(),
            "challenge": focus.challenge.rawValue,
            "grace_seconds": focus.graceSeconds,
            "blocked": focus.blockedBundleIds.sorted(),
            "hidden": focus.hiddenBundleIds.sorted(),
            "vaulted": focus.vaultedBundleIds.sorted(),
            "vault": focus.vaultEntries.map {
                [
                    "bundle_id": $0.bundleId,
                    "name": $0.name,
                    "original_path": $0.originalPath,
                ]
            },
            "last_error": focus.lastError ?? NSNull(),
            "load_warning": focus.loadWarning ?? NSNull(),
            "vault_unavailable": focus.vaultUnavailable,
        ]
    }

    private func memoryObject() -> [String: Any] {
        guard let memory = state.memory else { return [:] }
        let system = memory.system
        return [
            "cpu_exact": memory.cpuExact,
            "timestamp": ISO8601DateFormatter().string(from: memory.timestamp),
            "total_ram_mb": system.totalRAMMB,
            "pressure_free_pct": system.pressureFreePct ?? NSNull(),
            "swap": system.swap.map {
                ["used_mb": $0.usedMB, "total_mb": $0.totalMB]
            } ?? NSNull(),
            "apps": memory.apps.map(appObject),
        ]
    }

    private func appObject(_ app: SampledApp) -> [String: Any] {
        [
            "name": app.name,
            "bundle_id": app.bundleId ?? NSNull(),
            "kind": app.kind,
            "memory_mb": app.memMB,
            "memory_percent": app.memPercent,
            "cpu": app.cpu,
            "process_count": app.processCount,
            "pids": app.pids.map(Int.init),
            "frozen": app.frozen,
            "partial": app.partial,
            "core": app.core,
            "origins": app.origins.map { $0.name },
        ]
    }

    private func blockersObject() -> [[String: Any]] {
        state.assertions.map {
            [
                "pid": Int($0.pid),
                "name": $0.name,
                "kind": $0.kind,
                "held": $0.held,
                "reason": $0.reason,
                "action": blockerActionName(state.action(for: $0)),
            ]
        }
    }

    private func blockerActionName(_ action: AppState.BlockerAction) -> String {
        switch action {
        case .stop: return "stop"
        case .quit: return "quit"
        case .system: return "system"
        }
    }

    private func licenceObject() -> [String: Any] {
        [
            "is_pro": state.isPro,
            "trial_active": state.isTrialActive,
            "trial_days": state.trialDaysRemaining,
            "licensed": state.config.isPro,
        ]
    }

    // MARK: - Config

    private func setConfig(_ args: [String: Any]) async throws -> [String: Any] {
        guard let key = args["key"] as? String else {
            throw ControlFailure(code: "bad_request", message: "config.set needs key and value.")
        }
        guard let value = args["value"] else {
            throw ControlFailure(code: "bad_request", message: "config.set needs value.")
        }

        switch key {
        case "keepDisplayAwake":
            state.setKeepDisplayAwake(try bool(value, key))
        case "batteryProtect":
            state.setBatteryProtect(try bool(value, key))
        case "batteryNotify":
            state.setBatteryNotify(try bool(value, key))
        case "lowMotionInLowPower":
            state.setLowMotionInLowPower(try bool(value, key))
        case "forceSleep":
            state.setForceSleep(try bool(value, key))
        case "sleepGrace":
            if try bool(value, key), !state.config.forceSleep {
                throw ControlFailure(
                    code: "dependency",
                    message: "Enable forceSleep before sleepGrace."
                )
            }
            state.setSleepGrace(try bool(value, key))
        case "thermalGuard":
            state.setThermalGuard(try bool(value, key))
        case "restoreWindow":
            state.setRestoreWindow(try bool(value, key))
        case "agentNativeRules":
            state.setAgentNativeRules(try bool(value, key))
        case "language":
            guard let language = AppLanguage(rawValue: try string(value, key)) else {
                throw ControlFailure(code: "bad_request", message: "Unknown language.")
            }
            state.setLanguage(language)
        case "uiStyle":
            guard let style = UIWritingStyle(rawValue: try string(value, key)) else {
                throw ControlFailure(code: "bad_request", message: "Unknown uiStyle.")
            }
            state.setUIWritingStyle(style)
        case "setupCompleted":
            state.setSetupCompleted(try bool(value, key))
        case "backpack":
            guard let object = value as? [String: Any],
                  JSONSerialization.isValidJSONObject(object)
            else {
                throw ControlFailure(
                    code: "bad_request",
                    message: "backpack needs an object of BackpackSettings fields."
                )
            }
            let data = try JSONSerialization.data(withJSONObject: object)
            do {
                let settings = try JSONDecoder().decode(BackpackSettings.self, from: data)
                state.setBackpack(settings)
            } catch {
                throw ControlFailure(
                    code: "bad_request",
                    message: "backpack: \(error.localizedDescription)"
                )
            }
        case "backpackEnabled":
            var settings = state.config.backpack
            settings.enabled = try bool(value, key)
            state.setBackpack(settings)
        case "pinned":
            state.setPinned(try bool(value, key))
        case "frostOverlay":
            state.setFrostOverlay(try bool(value, key))
        case "frostEffect":
            guard let effect = FrostEffect(rawValue: try string(value, key)) else {
                throw ControlFailure(code: "bad_request", message: "Unknown frostEffect.")
            }
            state.setFrostEffect(effect)
        case "frostVisibility":
            guard let visibility = FrostVisibility(rawValue: try string(value, key)) else {
                throw ControlFailure(code: "bad_request", message: "Unknown frostVisibility.")
            }
            state.setFrostVisibility(visibility)
        case "frostAnimation":
            guard let animation = FrostAnimation(rawValue: try string(value, key)) else {
                throw ControlFailure(code: "bad_request", message: "Unknown frostAnimation.")
            }
            state.setFrostAnimation(animation)
        case "batteryWarnPercents":
            guard let raw = value as? [Any] else {
                throw ControlFailure(code: "bad_request", message: "batteryWarnPercents must be an array.")
            }
            let percents = raw.compactMap { ($0 as? NSNumber)?.intValue }
            state.setBatteryWarnPercents(percents)
        default:
            throw ControlFailure(code: "unknown_key", message: "Unknown config key: \(key)")
        }
        return ["config": configObject(), "session": sessionObject()]
    }

    private func startSession(_ args: [String: Any]) async throws -> [String: Any] {
        let seconds = try integer(args["seconds"] ?? 0, "seconds")
        guard seconds >= 0 else {
            throw ControlFailure(code: "bad_request", message: "seconds must be >= 0.")
        }
        if let keepDisplay = args["keep_display_awake"] as? Bool {
            state.setKeepDisplayAwake(keepDisplay)
        }
        if seconds == 0 {
            await state.startForever()
        } else {
            await state.startTimed(seconds)
        }
        return ["session": sessionObject(), "config": configObject()]
    }

    // MARK: - Workload

    private func workloadSnapshot() async -> [String: Any] {
        await state.refreshMemory(force: true)
        await state.rulesTick()
        return [
            "memory": memoryObject(),
            "frozen": state.frozenNames,
            "rules": rulesObject(),
            "agents": agentsObject(),
            "timestamp": ISO8601DateFormatter().string(from: Date()),
        ]
    }

    private func findApp(_ args: [String: Any]) async throws -> SampledApp {
        if state.memory == nil {
            await state.refreshMemory(force: true)
        }
        guard let apps = state.memory?.apps else {
            throw ControlFailure(code: "unavailable", message: "Could not sample processes.")
        }
        if let bundleId = args["bundle_id"] as? String,
           let app = apps.first(where: { $0.bundleId == bundleId }) {
            return app
        }
        if let name = args["name"] as? String,
           let app = apps.first(where: { $0.name == name }) {
            return app
        }
        throw ControlFailure(
            code: "not_found",
            message: "No running app matches name or bundle_id. Call workload.snapshot first."
        )
    }

    private func freezeApp(_ args: [String: Any]) async throws -> [String: Any] {
        let app = try await findApp(args)
        await state.freeze(app)
        return ["app": appObject(app), "frozen": state.frozenNames]
    }

    private func unfreezeApp(_ args: [String: Any]) async throws -> [String: Any] {
        guard let name = args["name"] as? String else {
            throw ControlFailure(code: "bad_request", message: "unfreeze needs name.")
        }
        await state.thaw(name: name)
        return ["frozen": state.frozenNames]
    }

    private func killApp(_ args: [String: Any]) async throws -> [String: Any] {
        guard try confirmed(args) else {
            throw ControlFailure(code: "confirmation", message: "kill needs confirm=true.")
        }
        let app = try await findApp(args)
        await state.kill(app)
        return ["app": appObject(app), "frozen": state.frozenNames]
    }

    // MARK: - Rules

    private func setRule(_ args: [String: Any]) async throws -> [String: Any] {
        let bundleId = try string(args["bundle_id"], "bundle_id")
        let name = (args["name"] as? String) ?? bundleId
        if try isDefaultMode(args["mode"]) {
            let removed = await state.removeRule(bundleId: bundleId)
            return ["result": removed ? "default" : "invalid", "rules": rulesObject()]
        }
        let mode = try appRuleMode(args["mode"])
        let result = await state.setRule(bundleId: bundleId, name: name, mode: mode)
        return ["result": ruleResultName(result), "rules": rulesObject()]
    }

    private func removeRule(_ args: [String: Any]) async throws -> [String: Any] {
        let bundleId = try string(args["bundle_id"], "bundle_id")
        let removed = await state.removeRule(bundleId: bundleId)
        return ["removed": removed, "rules": rulesObject()]
    }

    private func setAgentRule(_ args: [String: Any]) async throws -> [String: Any] {
        let target = try agentTarget(args)
        if try isDefaultMode(args["mode"]) {
            let removed = await state.clearAgentRule(target: target)
            return ["result": removed ? "default" : "invalid", "agents": agentsObject()]
        }
        let mode = try agentRuleMode(args["mode"])
        let result = await state.setAgentRule(target: target, mode: mode)
        return ["result": ruleResultName(result), "agents": agentsObject()]
    }

    private func clearAgentRule(_ args: [String: Any]) async throws -> [String: Any] {
        let target = try agentTarget(args)
        let removed = await state.clearAgentRule(target: target)
        return ["removed": removed, "agents": agentsObject()]
    }

    private func agentTarget(_ args: [String: Any]) throws -> AgentRuleTarget {
        let scope = try string(args["scope"], "scope")
        let value = try string(args["value"], "value")
        switch scope {
        case "session": return .session(value)
        case "project": return .project(value)
        case "harness": return .harness(value)
        default:
            throw ControlFailure(code: "bad_request", message: "scope must be session, project or harness.")
        }
    }

    private func appRuleMode(_ value: Any?) throws -> RuleMode {
        let raw = try string(value, "mode").lowercased()
        guard let mode = RuleMode(rawValue: raw) else {
            throw ControlFailure(code: "bad_request", message: "mode must be eco, full or auto.")
        }
        return mode
    }

    private func agentRuleMode(_ value: Any?) throws -> RuleMode {
        let raw = try string(value, "mode").lowercased()
        guard let mode = RuleMode(rawValue: raw), mode != .auto else {
            throw ControlFailure(code: "bad_request", message: "mode must be eco or full.")
        }
        return mode
    }

    private func isDefaultMode(_ value: Any?) throws -> Bool {
        try string(value, "mode").lowercased() == "default"
    }

    private func ruleResultName(_ result: RuleChangeResult) -> String {
        switch result {
        case .ok(let mode): return "ok:\(mode.rawValue)"
        case .invalid: return "invalid"
        case .pro: return "pro_required"
        case .limit(let limit): return "limit:\(limit)"
        }
    }

    // MARK: - Focus

    private func focusApps() async -> [[String: Any]] {
        await state.refreshFocusApps(force: true)
        return state.installedFocusApps.map { app in
            [
                "bundle_id": app.bundleId,
                "name": app.name,
                "path": app.path,
                "system": app.isSystem,
                "vault_eligible": state.focusVaultEligibility[app.bundleId] == .eligible,
            ]
        }
    }

    private func startFocus(_ args: [String: Any]) throws -> [String: Any] {
        let minutes: Int?
        if let raw = args["minutes"] {
            let value = try integer(raw, "minutes")
            guard value > 0, value <= 1440 else {
                throw ControlFailure(code: "bad_request", message: "minutes must be 1–1440.")
            }
            minutes = value
        } else {
            minutes = nil
        }
        state.startFocusSession(minutes: minutes)
        return focusObject()
    }

    private func setFocusChallenge(_ args: [String: Any]) throws -> [String: Any] {
        let raw = try string(args["challenge"], "challenge")
        guard let challenge = FocusChallenge(rawValue: raw) else {
            throw ControlFailure(code: "bad_request", message: "challenge must be math, wait or type.")
        }
        state.setFocusChallenge(challenge)
        return focusObject()
    }

    private func setFocusGrace(_ args: [String: Any]) throws -> [String: Any] {
        let minutes = try integer(args["minutes"], "minutes")
        guard minutes >= 1, minutes <= 60 else {
            throw ControlFailure(code: "bad_request", message: "minutes must be 1–60.")
        }
        state.setFocusGraceMinutes(minutes)
        return focusObject()
    }

    private func setFocusAppMode(_ args: [String: Any]) async throws -> [String: Any] {
        let bundleId = try string(args["bundle_id"], "bundle_id")
        let rawMode = try string(args["mode"], "mode")
        guard let mode = FocusAppMode(rawValue: rawMode.capitalized) else {
            throw ControlFailure(code: "bad_request", message: "mode must be Off, Hide, Block or Vault.")
        }
        if mode == .vault, try !confirmed(args) {
            throw ControlFailure(code: "confirmation", message: "Vault needs confirm=true.")
        }

        await state.refreshFocusApps(force: true)
        let installed = state.installedFocusApps.first { $0.bundleId == bundleId }
        let running = state.runningApps.first { $0.bundleId == bundleId }
        let name = (args["name"] as? String) ?? installed?.name ?? running?.name ?? bundleId
        let path = (args["path"] as? String) ?? installed?.path ?? running?.bundlePath ?? ""
        guard !path.isEmpty || mode != .vault else {
            throw ControlFailure(
                code: "not_found",
                message: "Vault needs an installed app path; pass path or refresh focus.apps."
            )
        }
        await state.setFocusModeNow(mode, bundleId: bundleId, name: name, path: path)
        return focusObject()
    }

    private func restoreVault(_ args: [String: Any]) throws -> [String: Any] {
        let bundleId = try string(args["bundle_id"], "bundle_id")
        state.restoreVaultedApp(bundleId: bundleId)
        return [
            "challenge_shown": true,
            "focus": focusObject(),
        ]
    }

    // MARK: - Disk

    private func diskScan() async -> [[String: Any]] {
        await state.refreshDisk()
        return state.diskItems.map(diskObject)
    }

    private func diskDelete(_ args: [String: Any]) async throws -> [String: Any] {
        guard try confirmed(args) else {
            throw ControlFailure(code: "confirmation", message: "disk.delete needs confirm=true.")
        }
        let id = try string(args["id"], "id")
        let freed: Int64
        do {
            freed = try await Task.detached(priority: .utility) {
                try DiskCleanup.delete(id: id)
            }.value
        } catch {
            throw ControlFailure(code: "delete_failed", message: error.localizedDescription)
        }
        await state.refreshDisk()
        return ["freed_kb": freed, "items": state.diskItems.map(diskObject)]
    }

    private func diskPurge(_ args: [String: Any]) async throws -> [String: Any] {
        guard try confirmed(args) else {
            throw ControlFailure(code: "confirmation", message: "disk.purge needs confirm=true.")
        }
        switch await DiskCleanup.purgeCaches() {
        case .success:
            return ["ok": true, "message": "Disk buffer cache purged; app memory is untouched."]
        case .failure(let error):
            throw ControlFailure(code: "purge_failed", message: error.localizedDescription)
        }
    }

    private func diskObject(_ item: CleanupItem) -> [String: Any] {
        [
            "id": item.id,
            "name": item.name,
            "path": item.path,
            "kb": item.kb,
            "size": item.size,
            "cleanable": item.cleanable,
        ]
    }

    // MARK: - Blockers

    private func stopBlocker(_ args: [String: Any]) async throws -> [String: Any] {
        guard try confirmed(args) else {
            throw ControlFailure(code: "confirmation", message: "blockers.stop needs confirm=true.")
        }
        let pid = pid_t(try integer(args["pid"], "pid"))
        let kind = try string(args["kind"], "kind")
        await state.refreshAssertions()
        guard let assertion = state.assertions.first(where: { $0.pid == pid && $0.kind == kind }) else {
            throw ControlFailure(code: "not_found", message: "That assertion is gone.")
        }
        await state.stopBlocker(assertion)
        return ["blockers": blockersObject()]
    }

    // MARK: - Licence / helper / nuclear / UI

    private func activateLicence(_ args: [String: Any]) throws -> [String: Any] {
        let code = try string(args["code"], "code")
        state.activateLicence(code)
        return licenceObject()
    }

    private func nuclear(_ args: [String: Any]) throws -> [String: Any] {
        let raw = try string(args["mode"], "mode")
        guard raw == "shutdown" || raw == "restart" else {
            throw ControlFailure(code: "bad_request", message: "mode must be shutdown or restart.")
        }
        guard (args["confirm"] as? String) == raw else {
            throw ControlFailure(
                code: "confirmation",
                message: "Pass confirm=\"\(raw)\" to run Nuclear."
            )
        }
        let mode: NuclearMode = raw == "restart" ? .restart : .shutdown
        Task { await state.runNuclear(mode) }
        return ["started": true, "mode": raw]
    }

    private func openUI(_ args: [String: Any]) throws -> [String: Any] {
        let raw = try string(args["tab"], "tab")
        let normalized = raw.lowercased()
        let tab: DashboardTab
        switch normalized {
        case "timer": tab = .timer
        case "workload": tab = .workload
        case "focus": tab = .focus
        case "disk": tab = .disk
        case "blockers", "sleep blockers": tab = .blockers
        case "settings": tab = .settings
        default:
            throw ControlFailure(code: "bad_request", message: "Unknown tab: \(raw)")
        }
        state.requestTab(tab)
        return ["tab": tab.rawValue]
    }

    private func quitApp(_ args: [String: Any]) throws -> [String: Any] {
        guard try confirmed(args) else {
            throw ControlFailure(code: "confirmation", message: "app.quit needs confirm=true.")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            NSApp.terminate(nil)
        }
        return ["quitting": true]
    }

    // MARK: - Argument helpers

    private func string(_ value: Any?, _ key: String) throws -> String {
        guard let text = value as? String, !text.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw ControlFailure(code: "bad_request", message: "\(key) must be a non-empty string.")
        }
        return text
    }

    private func integer(_ value: Any?, _ key: String) throws -> Int {
        guard let number = value as? NSNumber else {
            throw ControlFailure(code: "bad_request", message: "\(key) must be a number.")
        }
        let double = number.doubleValue
        guard double.rounded() == double else {
            throw ControlFailure(code: "bad_request", message: "\(key) must be an integer.")
        }
        return number.intValue
    }

    private func bool(_ value: Any, _ key: String) throws -> Bool {
        guard let number = value as? NSNumber else {
            throw ControlFailure(code: "bad_request", message: "\(key) must be a boolean.")
        }
        return number.boolValue
    }

    private func confirmed(_ args: [String: Any]) throws -> Bool {
        guard let number = args["confirm"] as? NSNumber, number.boolValue else {
            return false
        }
        return true
    }

    // MARK: - Encoding

    private static func encode(
        id: String,
        ok: Bool,
        result: Any?,
        error: [String: Any]?
    ) -> Data {
        var object: [String: Any] = ["id": id, "ok": ok]
        if let result { object["result"] = result }
        if let error { object["error"] = error }
        if !JSONSerialization.isValidJSONObject(object) {
            object["result"] = ["error": "Result was not JSON-serialisable."]
        }
        return (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
    }

    // MARK: - Capability catalogue

    /// The MCP server reads this to advertise named tools. Keeping the
    /// schemas here means the app, not a second TypeScript copy, is the source
    /// of truth for what an agent can call.
    static let capabilities: [[String: Any]] = [
        capability("mca_app_status", "status", "Full app state: session, config, helper, power, rules, agents, focus, memory summary.", [:], false),
        capability("mca_session_start", "session.start", "Start a keep-awake session. seconds=0 means forever.", ["seconds": ["type": "number"], "keep_display_awake": ["type": "boolean"]], false),
        capability("mca_session_stop", "session.stop", "Stop the keep-awake session and restore normal sleep.", [:], false),
        capability("mca_config_get", "config.get", "Read the sanitised app configuration.", [:], false),
        capability("mca_config_set", "config.set", "Set one configuration key. Destructive settings are guarded by the same validation as the UI.", ["key": ["type": "string"], "value": [:]], false),
        capability("mca_rules_list", "rules.list", "List per-app Full/Eco/Auto rules.", [:], false),
        capability("mca_rule_set", "rules.set", "Set an app rule by bundle id.", ["bundle_id": ["type": "string"], "name": ["type": "string"], "mode": ["type": "string", "enum": ["eco", "full", "auto", "default"]]], false),
        capability("mca_rule_remove", "rules.remove", "Remove an app rule.", ["bundle_id": ["type": "string"]], false),
        capability("mca_workload_snapshot", "workload.snapshot", "Force a memory/CPU sample and return apps, rules and agent sessions.", [:], false),
        capability("mca_freeze_app", "workload.freeze", "SIGSTOP an app and its whole process tree.", ["name": ["type": "string"], "bundle_id": ["type": "string"]], false),
        capability("mca_unfreeze_app", "workload.unfreeze", "Unfreeze an app tree.", ["name": ["type": "string"]], false),
        capability("mca_unfreeze_all", "workload.unfreeze_all", "Unfreeze every frozen app.", [:], false),
        capability("mca_kill_app", "workload.kill", "SIGTERM then SIGKILL an app tree. Requires confirm=true.", ["name": ["type": "string"], "bundle_id": ["type": "string"], "confirm": ["type": "boolean"]], true),
        capability("mca_agent_sessions", "agents.list", "List discovered agent sessions and their rules/declarations.", [:], false),
        capability("mca_agent_rule_set", "agents.set_rule", "Set a manual Eco/Full rule, or Default to clear it, for a session, project or harness.", ["scope": ["type": "string", "enum": ["session", "project", "harness"]], "value": ["type": "string"], "mode": ["type": "string", "enum": ["eco", "full", "default"]]], false),
        capability("mca_agent_rule_clear", "agents.clear_rule", "Clear a manual agent rule.", ["scope": ["type": "string", "enum": ["session", "project", "harness"]], "value": ["type": "string"]], false),
        capability("mca_focus_status", "focus.status", "Focus Shield state: session, challenge, blocked/hidden/vaulted apps.", [:], false),
        capability("mca_focus_apps", "focus.apps", "Scan installed apps and report Vault eligibility.", [:], false),
        capability("mca_focus_start", "focus.start", "Start a Focus session, optionally for N minutes.", ["minutes": ["type": "number"]], false),
        capability("mca_focus_stop", "focus.stop", "Stop the Focus session.", [:], false),
        capability("mca_focus_set_challenge", "focus.set_challenge", "Set the unlock challenge to math, wait or type.", ["challenge": ["type": "string", "enum": ["math", "wait", "type"]]], false),
        capability("mca_focus_set_grace", "focus.set_grace", "Set the grace window in minutes (1–60).", ["minutes": ["type": "number"]], false),
        capability("mca_focus_set_app_mode", "focus.set_app_mode", "Set Off/Hide/Block/Vault for an app. Vault requires confirm=true.", ["bundle_id": ["type": "string"], "mode": ["type": "string", "enum": ["Off", "Hide", "Block", "Vault"]], "name": ["type": "string"], "path": ["type": "string"], "confirm": ["type": "boolean"]], true),
        capability("mca_focus_restore", "focus.restore", "Restore a vaulted app; this presents the in-app challenge.", ["bundle_id": ["type": "string"]], false),
        capability("mca_disk_scan", "disk.scan", "Scan rebuildable caches and report sizes.", [:], false),
        capability("mca_disk_delete", "disk.delete", "Delete one cleanable cache by id. Requires confirm=true.", ["id": ["type": "string"], "confirm": ["type": "boolean"]], true),
        capability("mca_disk_purge", "disk.purge", "Purge the disk buffer cache. Requires confirm=true.", ["confirm": ["type": "boolean"]], true),
        capability("mca_blockers_list", "blockers.list", "List macOS sleep assertions and whether they can be stopped.", [:], false),
        capability("mca_blocker_stop", "blockers.stop", "Stop/quit a stoppable assertion. Requires confirm=true.", ["pid": ["type": "number"], "kind": ["type": "string"], "confirm": ["type": "boolean"]], true),
        capability("mca_licence_status", "licence.status", "Read Pro/trial status.", [:], false),
        capability("mca_licence_activate", "licence.activate", "Activate a signed offline licence code.", ["code": ["type": "string"]], false),
        capability("mca_licence_deactivate", "licence.deactivate", "Remove the local licence.", [:], false),
        capability("mca_helper_status", "helper.status", "Read helper health, sleep and Low Power Mode state.", [:], false),
        capability("mca_helper_install", "helper.install", "Install/repair the privileged helper. May show an admin prompt.", [:], false),
        capability("mca_nuclear", "nuclear.run", "Restore sleep, unfreeze, quit apps, then shut down/restart. Requires confirm=mode.", ["mode": ["type": "string", "enum": ["shutdown", "restart"]], "confirm": ["type": "string"]], true),
        capability("mca_open_tab", "ui.open", "Open the dashboard on a tab.", ["tab": ["type": "string", "enum": ["Timer", "Workload", "Focus", "Disk", "Sleep blockers", "Settings"]]], false),
        capability("mca_quit", "app.quit", "Quit MacClosedAwake after restoring its state. Requires confirm=true.", ["confirm": ["type": "boolean"]], true),
    ]

    private static func capability(
        _ name: String,
        _ command: String,
        _ description: String,
        _ properties: [String: Any],
        _ destructive: Bool
    ) -> [String: Any] {
        [
            "name": name,
            "command": command,
            "description": description,
            "inputSchema": [
                "type": "object",
                "properties": properties,
                "required": [],
            ],
            "destructive": destructive,
        ]
    }

}
