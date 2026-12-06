import SwiftUI

enum DashboardTab: String, CaseIterable, Identifiable {
    case timer = "Timer"
    case workload = "Workload"
    case focus = "Focus"
    case disk = "Disk"
    case blockers = "Sleep blockers"
    case settings = "Settings"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .timer: return "timer"
        case .workload: return "gauge.medium"
        case .focus: return "shield.lefthalf.filled"
        case .disk: return "internaldrive"
        case .blockers: return "moon.zzz"
        case .settings: return "gearshape"
        }
    }
}

struct DashboardView: View {
    @EnvironmentObject private var state: AppState
    @State private var tab: DashboardTab = DashboardView.initialTab
    @State private var showWorkloadSettings = false
    @State private var showWorkloadGuide = false
    @Namespace private var sidebarNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The window's contentMinSize owns the real minimum; the view must only
    /// fill it. A view-level minHeight larger than the content area pushes the
    /// sidebar footer below the window edge. `MCA_SMOKE_TAB` lets a headless
    /// smoke run open a specific tab for screenshots.
    private static var initialTab: DashboardTab {
        guard let raw = ProcessInfo.processInfo.environment["MCA_SMOKE_TAB"] else { return .timer }
        // The old smoke-test names still select the merged tab.
        if raw == "Memory & Heat" || raw == "Core" { return .workload }
        return DashboardTab(rawValue: raw) ?? .timer
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle()
                .fill(Theme.border)
                .frame(width: 1)
            VStack(spacing: 0) {
                header
                Rectangle().fill(Theme.border).frame(height: 1)
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
        .preferredColorScheme(.dark)
        .environment(\.mcaLowMotion, state.lowMotionActive)
        .sheet(isPresented: $state.setupVisible) {
            SetupView()
                .environmentObject(state)
        }
        .onAppear {
            if let requested = state.consumeRequestedTab() {
                tab = requested
            }
            state.setVisibleTab(tab)
        }
        .onChange(of: tab) { _, newTab in state.setVisibleTab(newTab) }
        .onChange(of: state.tabRequestNonce) { _, _ in
            if let requested = state.consumeRequestedTab() {
                tab = requested
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "moon.zzz.fill")
                    .foregroundStyle(Theme.gold)
                Text("MacClosedAwake")
                    .font(Theme.label(14, weight: .semibold))
                    .foregroundStyle(Theme.text)
            }
            .padding(.horizontal, 14)
            .padding(.top, 18)
            .padding(.bottom, 12)

            ForEach(DashboardTab.allCases) { item in
                Button {
                    // Switch content immediately. The spring is scoped to the
                    // sidebar below; animating the whole tab tree made the
                    // table re-layout and re-composite while it slid.
                    tab = item
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: item.icon)
                            .frame(width: 16)
                        Text(LocalizedStringKey(item.rawValue))
                            .font(Theme.label(12, weight: tab == item ? .semibold : .regular))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(tab == item ? Theme.text : Theme.muted)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background {
                        if tab == item {
                            if state.lowMotionActive {
                                sidebarSelectionPill
                            } else {
                                sidebarSelectionPill
                                    .matchedGeometryEffect(id: "sidebarSelection", in: sidebarNamespace)
                            }
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
            }

            Spacer()

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    StatusDot(active: state.helperHealthy)
                    Text(state.helperHealthy ? "Helper connected" : "Helper unavailable")
                        .font(Theme.label(10, weight: .medium))
                        .foregroundStyle(state.helperHealthy ? Theme.muted : Theme.orange)
                }
                Text(state.config.isPro ? "Pro" : (state.isTrialActive ? "Trial · \(state.trialDaysRemaining)d" : "Free"))
                    .font(Theme.label(10, weight: .semibold))
                    .foregroundStyle(state.isPro ? Theme.gold : Theme.muted)
            }
            .padding(14)
        }
        .frame(width: 180)
        .background(Theme.background)
        .animation(
            reduceMotion || state.lowMotionActive ? nil : LiquidGlass.spring,
            value: tab
        )
    }

    /// A moving native glass panel re-blurs on every spring frame. The
    /// selection is a cheap static gradient with the same highlight/edge; only
    /// the geometry moves, and in Low Motion it does not even move.
    private var sidebarSelectionPill: some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [Color.white.opacity(0.10), Theme.surface.opacity(0.74)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(LiquidGlass.edge, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.16), radius: 5, y: 2)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(LocalizedStringKey(tab.rawValue))
                    .font(Theme.label(20, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(LocalizedStringKey(subtitle))
                    .font(Theme.label(11))
                    .foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 8)
            if let banner = state.banner {
                BannerView(text: banner.text, tone: banner.tone)
                    .frame(maxWidth: 320)
                    .onTapGesture { state.banner = nil }
            }
            if tab == .timer {
                pinButton
            }
            if tab == .workload {
                Button {
                    showWorkloadGuide = true
                } label: {
                    Image(systemName: "questionmark.circle")
                        .font(Theme.label(12, weight: .medium))
                }
                .buttonStyle(SecondaryButtonStyle())
                .help("How Workload works")
                .accessibilityLabel("How Workload works")
                .sheet(isPresented: $showWorkloadGuide) {
                    WorkloadGuideView()
                }
                Button {
                    showWorkloadSettings.toggle()
                } label: {
                    Label("Settings", systemImage: "slider.horizontal.3")
                        .font(Theme.label(11, weight: .medium))
                }
                .buttonStyle(SecondaryButtonStyle())
                .fixedSize()
                .help("Workload settings")
                .accessibilityLabel("Workload settings")
                .popover(isPresented: $showWorkloadSettings, arrowEdge: .bottom) {
                    WorkloadSettingsPanel()
                        .environmentObject(state)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var pinButton: some View {
        Button {
            state.setPinned(!state.config.pinWindow)
        } label: {
            Image(systemName: state.config.pinWindow ? "pin.fill" : "pin")
                .font(Theme.label(12, weight: .medium))
        }
        .buttonStyle(SecondaryButtonStyle())
        .help(
            state.config.pinWindow
                ? "Stop keeping the dashboard in front"
                : "Keep the dashboard in front of other apps"
        )
        .accessibilityLabel(
            state.config.pinWindow ? "Unpin dashboard" : "Pin dashboard on top"
        )
    }

    private var subtitle: String {
        switch tab {
        case .timer: return state.statusSubtitle
        case .workload: return "Measured with libproc — memory, CPU and core scheduling in one place"
        case .focus: return "Hide sends an app away; Block adds a challenge; Vault moves the bundle"
        case .disk: return "Read-only scan — only rebuildable caches can be deleted"
        case .blockers: return "Assertions belong to the process that took them"
        case .settings: return "Licence, helper, startup and Nuclear"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .timer: TimerTab()
        case .workload: WorkloadTab()
        case .focus: FocusTab()
        case .disk: DiskTab()
        case .blockers: SleepBlockersTab()
        case .settings: SettingsTab()
        }
    }
}
