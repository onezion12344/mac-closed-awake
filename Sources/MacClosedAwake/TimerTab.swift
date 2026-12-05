import MCACore
import SwiftUI

struct TimerTab: View {
    @EnvironmentObject private var state: AppState

    private let presets: [(String, Int)] = [
        ("30 minutes", 1800),
        ("1 hour", 3600),
        ("2 hours", 7200),
        ("4 hours", 14_400),
    ]

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 24) {
                    // The timer and the session controls are the product's
                    // front page. Keep their centre on the content centre as
                    // the window grows and shrinks; the secondary power
                    // settings live below the fold so they cannot push the
                    // core off-centre.
                    coreBlock(width: proxy.size.width)
                        .frame(
                            maxWidth: .infinity,
                            minHeight: proxy.size.height,
                            alignment: .center
                        )
                    secondaryContent
                        .frame(maxWidth: 760)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 24)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder
    private func coreBlock(width: CGFloat) -> some View {
        let wide = width >= 760
        Group {
            if wide {
                HStack(alignment: .center, spacing: 32) {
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
        .padding(.horizontal, 24)
    }

    private var ringColumn: some View {
        VStack(spacing: 10) {
            CountdownRing(snapshot: state.sessionSnapshot)
            Text(state.statusTitle)
                .font(Theme.label(15, weight: .semibold))
                .foregroundStyle(Theme.text)
                .multilineTextAlignment(.center)
        }
        .frame(width: 190)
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
        .frame(maxWidth: 460)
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
                        Label(power.onAC ? "On charger" : "On battery", systemImage: power.onAC ? "bolt.fill" : "battery.50")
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
                }
            }

            Card {
                VStack(alignment: .leading, spacing: 14) {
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
                        title: "One-minute grace",
                        detail: "On critical battery, wait 60 seconds for the charger before restoring sleep.",
                        isOn: Binding(
                            get: { state.config.sleepGrace },
                            set: { state.setSleepGrace($0) }
                        )
                    )
                    settingToggle(
                        title: "Force sleep at ≤2%",
                        detail: "Sleep immediately after the grace period, even with the lid open.",
                        isOn: Binding(
                            get: { state.config.forceSleep },
                            set: { state.setForceSleep($0) }
                        )
                    )
                }
            }

            Text("Sessions persist in config.json; a crash or relaunch resumes them. Restore Sleep is the only action that re-enables sleep.")
                .font(Theme.label(10))
                .foregroundStyle(Theme.muted)
        }
    }

    private func presetButton(_ label: String, seconds: Int) -> some View {
        let selected = state.sessionSnapshot.kind == .timed
            && state.sessionSnapshot.totalDuration == seconds
        return Button {
            Task { await state.startTimed(seconds) }
        } label: {
            HStack {
                Text(label)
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
                Text(title)
                    .font(Theme.label(12, weight: .medium))
                    .foregroundStyle(Theme.text)
                Text(detail)
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.switch)
        .tint(Theme.teal)
    }
}
