import MCACore
import SwiftUI

struct TimerTab: View {
    @EnvironmentObject private var state: AppState
    @State private var showBackpackSettings = false

    private let presets: [(String, Int)] = [
        ("30 minutes", 1800),
        ("1 hour", 3600),
        ("2 hours", 7200),
        ("4 hours", 14_400),
    ]

    var body: some View {
        GeometryReader { proxy in
            // Wide windows put the power settings beside the timer, so the
            // timer can stay vertically centred and the settings are not
            // pushed under the fold. Narrow windows keep the timer centred in
            // a capped hero area and let the settings follow below.
            let wide = proxy.size.width >= 1_000
            ScrollView {
                if wide {
                    HStack(alignment: .center, spacing: 28) {
                        coreBlock(width: proxy.size.width)
                        secondaryContentBlock
                            .frame(width: 350)
                    }
                    .frame(
                        maxWidth: .infinity,
                        minHeight: proxy.size.height,
                        alignment: .center
                    )
                    .padding(.horizontal, 24)
                } else {
                    VStack(spacing: 24) {
                        coreBlock(width: proxy.size.width)
                            .frame(
                                maxWidth: .infinity,
                                minHeight: min(proxy.size.height * 0.32, 240),
                                alignment: .center
                            )
                        secondaryContentBlock
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .onAppear {
            // QA hook, matching MCA_SMOKE_TAB: open the sheet for a screenshot
            // without driving the scroll view.
            if ProcessInfo.processInfo.environment["MCA_SMOKE_SHEET"] == "backpack" {
                showBackpackSettings = true
            }
        }
    }

    private var secondaryContentBlock: some View {
        secondaryContent
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
    }

    @ViewBuilder
    private func coreBlock(width: CGFloat) -> some View {
        let wide = width >= 520
        Group {
            if wide {
                HStack(alignment: .center, spacing: 20) {
                    ringColumn
                    controlsColumn
                }
            } else {
                VStack(spacing: 20) {
                    ringColumn
                    controlsColumn
                        .frame(maxWidth: 460)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.horizontal, 20)
    }

    private var ringColumn: some View {
        VStack(spacing: 10) {
            CountdownRing(snapshot: state.sessionSnapshot)
            Text(LocalizedStringKey(state.statusTitle))
                .font(Theme.label(15, weight: .semibold))
                .foregroundStyle(Theme.text)
                .multilineTextAlignment(.center)
        }
        .frame(width: 160)
    }

    private var controlsColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(text: "Start a session")
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2),
                spacing: 8
            ) {
                ForEach(presets, id: \.1) { label, seconds in
                    presetButton(label, seconds: seconds)
                }
            }
            Button {
                Task { await state.startForever() }
            } label: {
                Label("Forever", systemImage: "infinity")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(state.busy.contains("session"))

            Button {
                Task { await state.stopSession() }
            } label: {
                Label("Restore Sleep", systemImage: "moon.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(state.busy.contains("session") || !state.sessionActive)

            if state.sessionActive {
                Button("Cancel timer and restore sleep") {
                    Task { await state.stopSession() }
                }
                .buttonStyle(.plain)
                .font(Theme.label(11))
                .foregroundStyle(Theme.muted)
                .disabled(state.busy.contains("session"))
            }
        }
        .frame(maxWidth: 420)
    }

    private var secondaryContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let warning = state.batteryWarning {
                BannerView(text: warning, tone: .warning)
            }

            if let error = state.helperError {
                BannerView(
                    text: "Helper not reachable: \(error). Sleep changes will fail until it is installed or repaired.",
                    tone: .error
                )
            }

            if let power = state.powerSnapshot {
                Card {
                    HStack {
                        Label(
                            LocalizedStringKey(power.onAC ? "On charger" : "On battery"),
                            systemImage: power.onAC ? "bolt.fill" : "battery.50"
                        )
                            .font(Theme.label(12, weight: .medium))
                            .foregroundStyle(Theme.text)
                        Spacer()
                        if let percent = power.percent {
                            Text("\(percent)%")
                                .font(Theme.number(14))
                                .foregroundStyle(power.onAC ? Theme.teal : Theme.gold)
                        }
                    }
                }
            }

            Card {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Low Power Mode")
                                .font(Theme.label(12, weight: .medium))
                                .foregroundStyle(Theme.text)
                            Text("Read-only here — the toggle lives in System Settings → Battery.")
                                .font(Theme.label(10))
                                .foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Text(state.lowPowerMode == true ? "ON" : state.lowPowerMode == false ? "OFF" : "—")
                            .font(Theme.label(11, weight: .semibold))
                            .foregroundStyle(state.lowPowerMode == true ? Theme.teal : Theme.muted)
                    }
                    Divider().overlay(Theme.border)
                    settingToggle(
                        title: "Low Motion in Low Power Mode",
                        detail: "Turns off glass blur and spring animations in this app while macOS Low Power Mode is on.",
                        isOn: Binding(
                            get: { state.config.lowMotionInLowPower },
                            set: { state.setLowMotionInLowPower($0) }
                        )
                    )
                    if state.lowMotionActive {
                        HStack(spacing: 5) {
                            Image(systemName: "bolt.batteryblock.fill")
                                .font(.system(size: 9, weight: .semibold))
                            Text("Low Motion is active — glass blur and spring animations are off.")
                                .font(Theme.label(9, weight: .medium))
                        }
                        .foregroundStyle(Theme.teal)
                    }
                }
            }

            Card {
                VStack(alignment: .leading, spacing: 12) {
                    SectionTitle(text: "Power protection")
                    settingToggle(
                        title: "Keep display awake",
                        detail: "Holds a display assertion while a session is active.",
                        isOn: Binding(
                            get: { state.config.keepDisplayAwake },
                            set: { state.setKeepDisplayAwake($0) }
                        )
                    )
                    settingToggle(
                        title: "Battery protection (≤2%)",
                        detail: "Restores sleep automatically so macOS can shut down cleanly.",
                        isOn: Binding(
                            get: { state.config.batteryProtect },
                            set: { state.setBatteryProtect($0) }
                        )
                    )
                    settingToggle(
                        title: "Force sleep at ≤2%",
                        detail: "Sleep immediately at critical battery, even with the lid open.",
                        isOn: Binding(
                            get: { state.config.forceSleep },
                            set: { state.setForceSleep($0) }
                        )
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        settingToggle(
                            title: "One-minute grace",
                            detail: "Wait 60 seconds for a charger before the forced sleep.",
                            isOn: Binding(
                                get: { state.config.sleepGrace },
                                set: { state.setSleepGrace($0) }
                            )
                        )
                        .disabled(!state.config.forceSleep)
                        if !state.config.forceSleep {
                            Text("Available when Force sleep is on.")
                                .font(Theme.label(9))
                                .foregroundStyle(Theme.muted)
                        }
                    }
                    .padding(.leading, 22)
                    batteryNotifications
                }
            }

            backpackCard

            Text("Sessions persist in config.json; a crash or relaunch resumes them. Restore Sleep is the only action that re-enables sleep.")
                .font(Theme.label(10))
                .foregroundStyle(Theme.muted)
        }
    }

    private var backpackCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "backpack.fill")
                        .foregroundStyle(Theme.gold)
                        .font(.system(size: 15, weight: .medium))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Backpack Mode")
                                .font(Theme.label(12, weight: .medium))
                                .foregroundStyle(Theme.text)
                            Text("EXPERIMENTAL")
                                .font(Theme.label(8, weight: .bold))
                                .foregroundStyle(Theme.orange)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Theme.orange.opacity(0.12))
                                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                        Text("For a Mac in a bag: while the lid is closed, it lowers priority on the heaviest apps. Auto-pause is experimental — a paused app can take seconds to wake, so lower priority is the safe default.")
                            .font(Theme.label(10))
                            .foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { state.config.backpack.enabled },
                        set: { enabled in
                            updateBackpack { $0.enabled = enabled }
                        }
                    ))
                    .toggleStyle(.switch)
                    .tint(Theme.teal)
                    .labelsHidden()
                }

                if state.config.backpack.enabled {
                    LiquidSegmentedControl(
                        options: BackpackIntensity.allCases,
                        selection: Binding(
                            get: { state.config.backpack.intensity },
                            set: { intensity in
                                updateBackpack {
                                    $0.intensity = intensity
                                    $0.temperatureThreshold = nil
                                    $0.workloadThreshold = nil
                                }
                            }
                        ),
                        title: { $0.title },
                        compact: true
                    )
                    .frame(maxWidth: 300)

                    HStack(spacing: 6) {
                        Circle()
                            .fill(state.backpackStatus.active ? Theme.orange : Theme.teal)
                            .frame(width: 6, height: 6)
                        Text(backpackStatusLine)
                            .font(Theme.label(10, weight: .medium))
                            .foregroundStyle(state.backpackStatus.active ? Theme.orange : Theme.muted)
                            .lineLimit(2)
                        Spacer(minLength: 0)
                    }

                    Toggle(isOn: Binding(
                        get: { state.config.backpack.freezeApps },
                        set: { enabled in
                            updateBackpack { $0.freezeApps = enabled }
                        }
                    )) {
                        HStack(spacing: 4) {
                            Text("Pause apps automatically")
                                .font(Theme.label(10, weight: .medium))
                                .foregroundStyle(Theme.text)
                            Text("EXPERIMENTAL")
                                .font(Theme.label(7, weight: .bold))
                                .foregroundStyle(Theme.orange)
                        }
                    }
                    .toggleStyle(.switch)
                    .tint(Theme.teal)
                    .controlSize(.small)

                    HStack(spacing: 8) {
                        Button("Advanced…") { showBackpackSettings = true }
                            .buttonStyle(SecondaryButtonStyle())
                        Spacer()
                        Text(
                            state.sessionSnapshot.isActive
                                ? "Active while this session keeps the Mac awake."
                                : "Start a session to use it in a bag."
                        )
                        .font(Theme.label(9))
                        .foregroundStyle(Theme.muted)
                    }
                }
            }
        }
        .sheet(isPresented: $showBackpackSettings) {
            BackpackSettingsView(settings: state.config.backpack)
                .environmentObject(state)
        }
    }

    private var backpackStatusLine: String {
        let status = state.backpackStatus
        if !status.hasSample { return "Starting…" }
        if status.lidClosed == false, state.config.backpack.onlyWhenLidClosed {
            return "Lid open — no action"
        }
        if status.active {
            let frozen = status.frozenNames.isEmpty
                ? ""
                : " · paused \(status.frozenNames.count)"
            return "Active · \(status.reason)\(frozen)"
        }
        if status.temperatureC == nil, state.config.backpack.basis == .temperature {
            let lid = status.lidClosed == true ? " · lid closed" : ""
            return "Monitoring thermal pressure\(lid) · \(status.thermal.rawValue.capitalized)"
        }
        let lid = status.lidClosed == true ? " · lid closed" : ""
        return "Monitoring\(lid) · \(status.reason)"
    }

    private func updateBackpack(_ mutate: (inout BackpackSettings) -> Void) {
        var settings = state.config.backpack
        mutate(&settings)
        state.setBackpack(settings)
    }

    @ViewBuilder
    private var batteryNotifications: some View {
        Divider().overlay(Theme.border)
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Low-battery notifications")
                    .font(Theme.label(12, weight: .medium))
                    .foregroundStyle(Theme.text)
                Text("Reminders while a session is active. Allow MacClosedAwake in System Settings → Notifications.")
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Toggle("", isOn: Binding(
                get: { state.config.batteryNotify },
                set: { state.setBatteryNotify($0) }
            ))
            .toggleStyle(.switch)
            .tint(Theme.teal)
            .labelsHidden()
        }
        if state.config.batteryNotify {
            HStack(spacing: 8) {
                Text("Warn me at")
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.muted)
                ForEach([10, 5, 3], id: \.self) { percent in
                    warnChip(percent)
                }
                Spacer(minLength: 0)
            }
            Text("The 2% critical alert is always sent. Its wording follows the protections above.")
                .font(Theme.label(9))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func warnChip(_ percent: Int) -> some View {
        let selected = state.config.batteryWarnPercents.contains(percent)
        return Button {
            state.toggleBatteryWarnPercent(percent)
        } label: {
            Text("\(percent)%")
                .font(Theme.label(10, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color(hex: 0x1A1206) : Theme.muted)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background { LiquidChoiceBackground(selected: selected) }
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .help("Send a low-battery reminder at \(percent)%.")
        .accessibilityLabel("Notify at \(percent) percent")
    }

    private func presetButton(_ label: String, seconds: Int) -> some View {
        let selected = state.sessionSnapshot.kind == .timed
            && state.sessionSnapshot.totalDuration == seconds
        return Button {
            Task { await state.startTimed(seconds) }
        } label: {
            HStack {
                Text(LocalizedStringKey(label))
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(SecondaryButtonStyle())
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(selected ? Theme.gold : Color.clear, lineWidth: 1)
        )
        .disabled(state.busy.contains("session"))
    }

    private func settingToggle(
        title: String,
        detail: String,
        isOn: Binding<Bool>
    ) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(title))
                    .font(Theme.label(12, weight: .medium))
                    .foregroundStyle(Theme.text)
                Text(LocalizedStringKey(detail))
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.switch)
        .tint(Theme.teal)
    }
}
