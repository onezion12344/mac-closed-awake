import MCACore
import SwiftUI

struct PopoverView: View {
    @EnvironmentObject private var state: AppState

    private let presets: [(String, Int)] = [
        ("30m", 1800),
        ("1h", 3600),
        ("2h", 7200),
        ("4h", 14_400),
    ]

    var body: some View {
        // The popover height is clamped to the screen in AppDelegate, so on a
        // short display or with a banner showing the controls would be clipped.
        // ViewThatFits keeps the natural height when it fits and falls back to
        // a scroller when it does not.
        ViewThatFits(in: .vertical) {
            content.padding(16)
            ScrollView(.vertical, showsIndicators: false) {
                content.padding(16)
            }
        }
        .frame(width: 340)
        .background(Theme.background)
        .preferredColorScheme(.dark)
        .environment(\.mcaLowMotion, state.lowMotionActive)
    }

    private var content: some View {
        VStack(spacing: 14) {
            header
            CountdownRing(snapshot: state.sessionSnapshot)
            presetGrid
            if let warning = state.batteryWarning {
                BannerView(text: warning, tone: .warning)
            }
            if let error = state.helperError {
                BannerView(text: "Helper: \(error)", tone: .error)
            }
            if let banner = state.banner {
                BannerView(text: banner.text, tone: banner.tone)
                    .onTapGesture { state.banner = nil }
            }
            controls
            if !state.frozenNames.isEmpty {
                frozenCard
            }
            footer
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: state.sessionActive ? "moon.zzz.fill" : "moon.fill")
                .font(.system(size: 18))
                .foregroundStyle(state.sessionActive ? Theme.gold : Theme.muted)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.statusTitle)
                    .font(Theme.label(15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(state.statusSubtitle)
                    .font(Theme.label(11))
                    .foregroundStyle(Theme.muted)
            }
            Spacer()
            StatusDot(active: state.sessionActive)
        }
    }

    private var presetGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            ForEach(presets, id: \.1) { label, seconds in
                Button(label) {
                    Task { await state.startTimed(seconds) }
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(state.busy.contains("session"))
            }
            Button("∞ Forever") {
                Task { await state.startForever() }
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(state.busy.contains("session"))
            Button("Restore") {
                Task { await state.stopSession() }
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(state.busy.contains("session") || !state.sessionActive)
        }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            Toggle(isOn: Binding(
                get: { state.config.keepDisplayAwake },
                set: { state.setKeepDisplayAwake($0) }
            )) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Keep display awake")
                        .font(Theme.label(12, weight: .medium))
                        .foregroundStyle(Theme.text)
                    Text("Screen stays on while sleep is disabled")
                        .font(Theme.label(10))
                        .foregroundStyle(Theme.muted)
                }
            }
            .toggleStyle(.switch)
            .tint(Theme.teal)

            HStack(spacing: 8) {
                Text("Low Power Mode")
                    .font(Theme.label(12, weight: .medium))
                    .foregroundStyle(Theme.text)
                Spacer()
                Text(state.lowPowerMode == true ? "ON" : state.lowPowerMode == false ? "OFF" : "—")
                    .font(Theme.label(11, weight: .semibold))
                    .foregroundStyle(state.lowPowerMode == true ? Theme.teal : Theme.muted)
                Text("System Settings → Battery")
                    .font(Theme.label(9))
                    .foregroundStyle(Theme.muted)
            }
        }
    }

    private var frozenCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "snowflake")
                    .foregroundStyle(Theme.teal)
                Text("\(state.frozenNames.count) frozen")
                    .font(Theme.label(12, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Spacer()
                Button("Unfreeze All") {
                    Task { await state.thawAll() }
                }
                .buttonStyle(SecondaryButtonStyle())
            }
            ForEach(state.frozenNames.prefix(4), id: \.self) { name in
                HStack(spacing: 6) {
                    Text(name)
                        .font(Theme.label(11))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("Unfreeze") {
                        Task { await state.thaw(name: name) }
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
            }
            if state.frozenNames.count > 4 {
                Text("+\(state.frozenNames.count - 4) more in Workload")
                    .font(Theme.label(9))
                    .foregroundStyle(Theme.muted)
            }
            Text("Right-click the MacClosedAwake Dock icon for the same list.")
                .font(Theme.label(9))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        )
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button("Open Dashboard") {
                state.openDashboardAction?()
            }
            .buttonStyle(PrimaryButtonStyle())

            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(SecondaryButtonStyle())
            .help("Quit MacClosedAwake")
            .accessibilityLabel("Quit MacClosedAwake")

            Spacer()
            Text("v\(state.appVersion)")
                .font(Theme.label(9))
                .foregroundStyle(Theme.muted)
        }
    }
}

struct CountdownRing: View {
    let snapshot: SessionSnapshot

    @Environment(\.mcaLowMotion) private var lowMotion
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var haloProgress: CGFloat = 1

    private var progress: Double {
        guard snapshot.kind == .timed, snapshot.totalDuration > 0 else {
            return snapshot.kind == .forever ? 1 : 0
        }
        return min(1, max(0, Double(snapshot.remaining) / Double(snapshot.totalDuration)))
    }

    private var value: String {
        switch snapshot.kind {
        case .idle: return "00:00"
        case .forever: return "∞"
        case .timed: return Format.clock(snapshot.remaining)
        }
    }

    private var isActive: Bool { snapshot.kind != .idle }
    private var motionDisabled: Bool { reduceMotion || lowMotion }

    private var statusText: String {
        switch snapshot.kind {
        case .idle: return "ready"
        case .forever: return "forever"
        case .timed: return "left"
        }
    }

    private var sweepAnimation: Animation? {
        motionDisabled ? nil : .easeOut(duration: 0.65)
    }

    private var scaleAnimation: Animation? {
        motionDisabled ? nil : .spring(response: 0.38, dampingFraction: 0.62)
    }

    private var ringShadowColor: Color {
        isActive ? Theme.gold.opacity(0.45) : Color.clear
    }

    private var ringShadowRadius: CGFloat {
        isActive ? 7 : 0
    }

    private var haloScale: CGFloat {
        1 + 0.30 * haloProgress
    }

    private var haloOpacity: Double {
        max(0, 0.55 * (1 - Double(haloProgress)))
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Theme.gold, lineWidth: 2)
                .scaleEffect(haloScale)
                .opacity(haloOpacity)
            Circle()
                .stroke(Theme.border, lineWidth: 10)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(
                    Theme.accent,
                    style: StrokeStyle(lineWidth: 10, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .shadow(color: ringShadowColor, radius: ringShadowRadius)
                .animation(sweepAnimation, value: snapshot.kind)
            VStack(spacing: 1) {
                Text(value)
                    .font(Theme.number(32))
                    .foregroundStyle(Theme.text)
                Text(LocalizedStringKey(statusText))
                    .font(Theme.label(10, weight: .medium))
                    .foregroundStyle(Theme.muted)
            }
        }
        .frame(width: 146, height: 146)
        .scaleEffect(isActive && !motionDisabled ? 1.03 : 1)
        .animation(scaleAnimation, value: snapshot.kind)
        .onChange(of: snapshot.kind) { oldKind, newKind in
            guard oldKind == .idle, newKind != .idle, !motionDisabled else { return }
            haloProgress = 0
            withAnimation(.easeOut(duration: 0.85)) { haloProgress = 1 }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Session \(value)")
    }
}
