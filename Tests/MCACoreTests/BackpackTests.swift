import Foundation
import Testing
@testable import MCACore

private func sampleApp(
    _ name: String,
    bundleId: String? = nil,
    kind: String = "app",
    memMB: Int = 100,
    cpu: Double = 10,
    frozen: Bool = false,
    pids: [pid_t] = [100]
) -> SampledApp {
    SampledApp(
        name: name,
        bundleId: bundleId,
        kind: kind,
        memMB: memMB,
        memPercent: 1,
        cpu: cpu,
        processCount: pids.count,
        pids: pids,
        frozen: frozen,
        partial: false,
        core: "full"
    )
}

private func settings(
    enabled: Bool = true,
    intensity: BackpackIntensity = .moderate,
    basis: BackpackBasis = .temperature,
    temperature: Double? = nil,
    workload: Double? = nil,
    order: BackpackFreezeOrder = .usage
) -> BackpackSettings {
    var value = BackpackSettings()
    value.enabled = enabled
    value.intensity = intensity
    value.basis = basis
    value.temperatureThreshold = temperature
    value.workloadThreshold = workload
    value.freezeOrder = order
    // The production default is bias-only; these tests exercise the freeze
    // path, so opt in explicitly.
    value.freezeApps = true
    return value
}

@Suite("Backpack policy")
struct BackpackPolicyTests {
    @Test("temperature basis triggers at the threshold and only cools past hysteresis")
    func temperatureTriggerAndHysteresis() {
        let base = BackpackPolicy.Input(
            settings: settings(temperature: 82),
            thermal: .fair,
            temperatureC: 82,
            workloadPercent: 10,
            apps: [sampleApp("Safari")]
        )
        #expect(BackpackPolicy.triggered(base) == true)
        #expect(
            BackpackPolicy.triggered(
                BackpackPolicy.Input(
                    settings: base.settings,
                    thermal: .fair,
                    temperatureC: 81.9,
                    workloadPercent: 10,
                    apps: []
                )
            ) == false
        )
        #expect(
            BackpackPolicy.cooled(
                BackpackPolicy.Input(
                    settings: base.settings,
                    thermal: .fair,
                    temperatureC: 77,
                    workloadPercent: 10,
                    apps: [],
                    wasActive: true
                )
            ) == true
        )
    }

    @Test("without a sensor the thermal state selects the intensity's trigger")
    func thermalFallbackByIntensity() {
        func triggered(_ intensity: BackpackIntensity, _ level: ThermalLevel) -> Bool {
            BackpackPolicy.triggered(
                BackpackPolicy.Input(
                    settings: settings(intensity: intensity),
                    thermal: level,
                    temperatureC: nil,
                    workloadPercent: 0,
                    apps: []
                )
            )
        }
        #expect(triggered(.aggressive, .fair) == true)
        #expect(triggered(.moderate, .fair) == false)
        #expect(triggered(.moderate, .serious) == true)
        #expect(triggered(.lenient, .serious) == false)
        #expect(triggered(.lenient, .critical) == true)
    }

    @Test("workload basis compares system-wide CPU, not memory")
    func workloadBasis() {
        let input = BackpackPolicy.Input(
            settings: settings(basis: .workload, workload: 75),
            thermal: .nominal,
            temperatureC: nil,
            workloadPercent: 75,
            apps: []
        )
        #expect(BackpackPolicy.triggered(input) == true)
    }

    @Test("usage order freezes the biggest CPU user first")
    func usageOrder() {
        let apps = [
            sampleApp("Editor", bundleId: "com.example.editor", memMB: 700, cpu: 5),
            sampleApp("Browser", bundleId: "com.example.browser", memMB: 900, cpu: 60),
            sampleApp("Chat", bundleId: "com.example.chat", memMB: 300, cpu: 20),
        ]
        let input = BackpackPolicy.Input(
            settings: settings(temperature: 80),
            thermal: .serious,
            temperatureC: 85,
            workloadPercent: 50,
            apps: apps
        )
        let plan = BackpackPolicy.plan(input)
        guard case .freeze(let names) = plan.commands.first(where: {
            if case .freeze = $0 { return true }
            return false
        }) else {
            Issue.record("expected a freeze command")
            return
        }
        #expect(names == ["Browser", "Chat"])
    }

    @Test("importance order takes bare binaries and small bundles first")
    func importanceOrder() {
        let apps = [
            sampleApp("Big App", bundleId: "com.example.big", kind: "app", memMB: 900, cpu: 5),
            sampleApp("helper", kind: "bin", memMB: 20, cpu: 1),
            sampleApp("Small App", bundleId: "com.example.small", kind: "app", memMB: 80, cpu: 1),
        ]
        let input = BackpackPolicy.Input(
            settings: settings(temperature: 80, order: .importance),
            thermal: .serious,
            temperatureC: 85,
            workloadPercent: 50,
            apps: apps
        )
        let candidates = BackpackPolicy.orderedCandidates(input)
        #expect(candidates.map(\.name) == ["helper", "Small App", "Big App"])
    }

    @Test("my list follows the saved order and puts unlisted apps last")
    func myListOrder() {
        var value = settings(temperature: 80, order: .myList)
        value.customOrder = ["com.example.b", "com.example.a"]
        let apps = [
            sampleApp("A", bundleId: "com.example.a", cpu: 50),
            sampleApp("Unlisted", bundleId: "com.example.u", cpu: 99),
            sampleApp("B", bundleId: "com.example.b", cpu: 1),
        ]
        let input = BackpackPolicy.Input(
            settings: value,
            thermal: .serious,
            temperatureC: 85,
            workloadPercent: 50,
            apps: apps
        )
        #expect(
            BackpackPolicy.orderedCandidates(input).map(\.name)
                == ["B", "A", "Unlisted"]
        )
    }

    @Test("system services, Apple apps, whitelist and frozen apps are never candidates")
    func safetyFilter() {
        var value = settings(temperature: 80)
        value.whitelist = ["com.example.keep"]
        let apps = [
            sampleApp("MacClosedAwake", bundleId: "com.onezion.mac-closed-awake"),
            sampleApp("Safari", bundleId: "com.apple.Safari"),
            sampleApp("Keep", bundleId: "com.example.keep"),
            sampleApp("Already", bundleId: "com.example.already", frozen: true),
            sampleApp("Eligible", bundleId: "com.example.eligible"),
        ]
        let input = BackpackPolicy.Input(
            settings: value,
            thermal: .critical,
            temperatureC: 95,
            workloadPercent: 100,
            apps: apps
        )
        #expect(BackpackPolicy.orderedCandidates(input).map(\.name) == ["Eligible"])
    }

    @Test("a single tick pauses at most two apps")
    func freezeCapsPerTick() {
        let apps = (1 ... 6).map {
            sampleApp("App\($0)", bundleId: "com.example.app\($0)", cpu: Double($0))
        }
        let input = BackpackPolicy.Input(
            settings: settings(temperature: 80),
            thermal: .serious,
            temperatureC: 90,
            workloadPercent: 100,
            apps: apps
        )
        let plan = BackpackPolicy.plan(input)
        let freeze = plan.commands.compactMap { command -> [String]? in
            if case .freeze(let names) = command { return names }
            return nil
        }.first
        #expect(freeze?.count == BackpackPolicy.maxFreezePerStep)
    }

    @Test("critical thermal state restores sleep even on the workload basis")
    func criticalRestoresSleep() {
        let input = BackpackPolicy.Input(
            settings: settings(basis: .workload, workload: 60),
            thermal: .critical,
            temperatureC: nil,
            workloadPercent: 10,
            apps: []
        )
        let plan = BackpackPolicy.plan(input)
        #expect(plan.commands.contains(.restoreSleep))
        // Critical heat is itself a trigger even when the workload threshold
        // is not met; the card should still show the guard as active.
        #expect(plan.triggered == true)
    }

    @Test("a critical sensor reading restores sleep eight degrees above the threshold")
    func hotSensorRestoresSleep() {
        let input = BackpackPolicy.Input(
            settings: settings(temperature: 82),
            thermal: .serious,
            temperatureC: 90,
            workloadPercent: 10,
            apps: []
        )
        #expect(BackpackPolicy.plan(input).commands.contains(.restoreSleep))
    }

    @Test("an app with a manual rule is not demoted but may be frozen")
    func ruleWinsOverBias() {
        let input = BackpackPolicy.Input(
            settings: settings(temperature: 80),
            thermal: .serious,
            temperatureC: 85,
            workloadPercent: 10,
            apps: [sampleApp("Ruled", bundleId: "com.example.ruled")],
            appNamesWithRules: ["Ruled"]
        )
        let plan = BackpackPolicy.plan(input)
        let biased = plan.commands.contains {
            if case .lowerPriority(let ids) = $0 { return ids.contains("Ruled") }
            return false
        }
        #expect(!biased)
        let froze = plan.commands.contains {
            if case .freeze(let names) = $0 { return names == ["Ruled"] }
            return false
        }
        #expect(froze)
    }

    @Test("disabled settings produce no commands")
    func disabledDoesNothing() {
        let input = BackpackPolicy.Input(
            settings: settings(enabled: false, temperature: 60),
            thermal: .critical,
            temperatureC: 99,
            workloadPercent: 100,
            apps: [sampleApp("App", bundleId: "com.example.app")]
        )
        #expect(BackpackPolicy.plan(input).commands.isEmpty)
    }
}

@Suite("Workload ordering")
struct WorkloadOrderingTests {
    private struct Item {
        let name: String
        let mem: Int?
        let cpu: Double?
        let rule: RuleMode?
    }

    private func sorted(_ items: [Item], by mode: WorkloadSort) -> [String] {
        WorkloadOrdering.sorted(
            items,
            by: mode,
            name: { $0.name },
            memoryMB: { $0.mem },
            cpu: { $0.cpu },
            rule: { $0.rule }
        ).map(\.name)
    }

    @Test("By RAM and By CPU put the largest value first")
    func numericSorts() {
        let items = [
            Item(name: "A", mem: 10, cpu: 50, rule: nil),
            Item(name: "B", mem: 90, cpu: 5, rule: .eco),
            Item(name: "C", mem: 50, cpu: 20, rule: .auto),
        ]
        #expect(sorted(items, by: .ram) == ["B", "C", "A"])
        #expect(sorted(items, by: .cpu) == ["A", "C", "B"])
    }

    @Test("By Eco orders Auto, Eco, Full, Default and memory within a group")
    func ecoSort() {
        let items = [
            Item(name: "Default", mem: 999, cpu: 0, rule: nil),
            Item(name: "Full", mem: 10, cpu: 0, rule: .full),
            Item(name: "EcoSmall", mem: 10, cpu: 0, rule: .eco),
            Item(name: "Auto", mem: 10, cpu: 0, rule: .auto),
            Item(name: "EcoBig", mem: 500, cpu: 0, rule: .eco),
        ]
        #expect(
            sorted(items, by: .eco)
                == ["Auto", "EcoBig", "EcoSmall", "Full", "Default"]
        )
    }

    @Test("missing samples sort last")
    func missingValuesLast() {
        let items = [
            Item(name: "Gone", mem: nil, cpu: nil, rule: nil),
            Item(name: "Live", mem: 1, cpu: 1, rule: .eco),
        ]
        #expect(sorted(items, by: .ram) == ["Live", "Gone"])
        #expect(sorted(items, by: .cpu) == ["Live", "Gone"])
    }
}

@Suite("Backpack safety")
struct BackpackSafetyTests {
    @Test("an open lid stops the guard and releases what it paused")
    func lidOpenStops() {
        var value = settings(temperature: 80)
        value.onlyWhenLidClosed = true
        let input = BackpackPolicy.Input(
            settings: value,
            thermal: .serious,
            temperatureC: 90,
            workloadPercent: 90,
            apps: [sampleApp("Browser", bundleId: "com.example.browser")],
            wasActive: true,
            lidClosed: false
        )
        let plan = BackpackPolicy.plan(input)
        #expect(plan.commands.isEmpty)
        #expect(plan.cooling)
    }

    @Test("an open lid still restores sleep at critical heat")
    func lidOpenStillSleepsAtCritical() {
        var value = settings(temperature: 80)
        value.onlyWhenLidClosed = true
        let input = BackpackPolicy.Input(
            settings: value,
            thermal: .critical,
            temperatureC: 95,
            workloadPercent: 90,
            apps: [],
            lidClosed: false
        )
        #expect(BackpackPolicy.plan(input).commands == [.restoreSleep])
    }

    @Test("a name on the manual-thaw cooldown is not frozen again")
    func cooldownIsRespected() {
        let input = BackpackPolicy.Input(
            settings: settings(temperature: 80),
            thermal: .serious,
            temperatureC: 90,
            workloadPercent: 90,
            apps: [
                sampleApp("Notion", bundleId: "notion.id", cpu: 99),
                sampleApp("Other", bundleId: "com.example.other", cpu: 1),
            ],
            cooldownNames: ["Notion"]
        )
        let plan = BackpackPolicy.plan(input)
        let frozen = plan.commands.compactMap { command -> [String]? in
            if case .freeze(let names) = command { return names }
            return nil
        }.first
        #expect(frozen == ["Other"])
    }

    @Test("agent harnesses, terminals and menu-bar proxies are never auto-paused")
    func protectedNamesAreNotFrozen() {
        let input = BackpackPolicy.Input(
            settings: settings(temperature: 80),
            thermal: .serious,
            temperatureC: 90,
            workloadPercent: 90,
            apps: [
                sampleApp("claude.exe", bundleId: nil, kind: "bin", cpu: 400),
                sampleApp("magpie", bundleId: "com.yetone.magpie", cpu: 300),
                sampleApp("Orca", bundleId: "com.stablyai.orca", cpu: 200),
                sampleApp("Browser", bundleId: "com.example.browser", cpu: 1),
            ]
        )
        let plan = BackpackPolicy.plan(input)
        let frozen = plan.commands.compactMap { command -> [String]? in
            if case .freeze(let names) = command { return names }
            return nil
        }.first
        #expect(frozen == ["Browser"])
    }

    @Test("input methods and non-regular apps are protected by bundle id")
    func protectedBundlesAreNotFrozen() {
        let input = BackpackPolicy.Input(
            settings: settings(temperature: 80),
            thermal: .serious,
            temperatureC: 90,
            workloadPercent: 90,
            apps: [
                sampleApp("DoubaoIME", bundleId: "com.bytedance.inputmethod.doubaoime", cpu: 90),
                sampleApp("Browser", bundleId: "com.example.browser", cpu: 1),
            ],
            protectedBundleIds: ["com.bytedance.inputmethod.doubaoime"]
        )
        let plan = BackpackPolicy.plan(input)
        let frozen = plan.commands.compactMap { command -> [String]? in
            if case .freeze(let names) = command { return names }
            return nil
        }.first
        #expect(frozen == ["Browser"])
    }

    @Test("large GUI apps are biased but not auto-paused by default")
    func largeAppsAreSkipped() {
        let apps = [
            sampleApp("Notion", bundleId: "notion.id", memMB: 2400, cpu: 90),
            sampleApp("Small", bundleId: "com.example.small", memMB: 100, cpu: 1),
        ]
        let input = BackpackPolicy.Input(
            settings: settings(temperature: 80),
            thermal: .serious,
            temperatureC: 90,
            workloadPercent: 90,
            apps: apps
        )
        let frozen = BackpackPolicy.plan(input).commands.compactMap { command -> [String]? in
            if case .freeze(let names) = command { return names }
            return nil
        }.first
        #expect(frozen == ["Small"])

        var allow = settings(temperature: 80)
        allow.allowLargeAppFreeze = true
        let optedIn = BackpackPolicy.Input(
            settings: allow,
            thermal: .serious,
            temperatureC: 90,
            workloadPercent: 90,
            apps: apps
        )
        let optedFrozen = BackpackPolicy.plan(optedIn).commands.compactMap { command -> [String]? in
            if case .freeze(let names) = command { return names }
            return nil
        }.first
        #expect(optedFrozen?.contains("Notion") == true)
    }

    @Test("auto-pause is off by default; bias is the safe first experience")
    func defaultsAreBiasOnly() {
        let value = BackpackSettings()
        #expect(value.enabled == false)
        #expect(value.lowerPriority == true)
        #expect(value.freezeApps == false)
        #expect(value.onlyWhenLidClosed == true)
        #expect(value.respectManualThaw == true)
    }
}

@Suite("Boost mode")
@MainActor
struct BoostModeTests {
    @Test("Boost uses the highest throughput and latency tiers")
    func arguments() {
        #expect(
            TaskpolicyRunner.arguments(for: .boost, pid: 42)
                == ["-B", "-t", "0", "-l", "0", "-p", "42"]
        )
        #expect(TaskpolicyRunner.arguments(for: .eco, pid: 42) == ["-b", "-p", "42"])
        #expect(TaskpolicyRunner.arguments(for: .full, pid: 42) == ["-B", "-p", "42"])
    }

    @Test("Boost is full-like: it never consumes a free rule slot")
    func freeLimit() {
        #expect(RuleMode.boost.isFullLike)
        #expect(
            RulesStore.validateChange(
                isPro: false,
                mode: .boost,
                existingMode: nil,
                activeCount: RulesStore.freeLimit
            ) == .ok(.boost)
        )
        #expect(RulesStore.desiredMode(ruleMode: .boost, isFront: false) == .boost)
    }
}

@Suite("SMC temperature")
struct SMCTemperatureTests {
    @Test("reads a plausible CPU temperature when AppleSMC is available")
    func liveReading() {
        guard let sensor = SMCTemperature() else {
            // Intel Macs may expose only sp78 keys this probe does not use, and
            // a future macOS may remove the user client. No sensor is a valid
            // runtime state; the policy falls back to thermal pressure.
            return
        }
        let value = sensor.celsius()
        #expect(value != nil)
        if let value {
            #expect(value > -20)
            #expect(value < 130)
        }
    }
}
