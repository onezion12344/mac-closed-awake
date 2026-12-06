import MCACore
import SwiftUI

/// A plain-language guide to Workload. The same page can be a short,
/// IKEA-style legend or the full technical explanation; the choice is stored
/// in Settings and can be switched here without leaving the page.
struct WorkloadGuideView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var state: AppState
    @State private var mode: UIWritingStyle = .friendly

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle()
                .fill(Theme.border)
                .frame(height: 1)
            ScrollView {
                Group {
                    switch mode {
                    case .friendly: friendlyGuide
                    case .technical: technicalGuide
                    }
                }
                .padding(22)
            }
            .scrollIndicators(.visible)

            footer
        }
        .frame(width: 560, height: 660)
        .background(Theme.background)
        .preferredColorScheme(.dark)
        .onAppear { mode = state.config.uiStyle }
    }

    private var friendlyGuide: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Workload shows what is using your Mac, and lets you slow it down or pause it. Nothing here is a benchmark; the numbers come from macOS.")
                .font(Theme.label(12))
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)

            legend

            section(
                icon: "memorychip",
                tint: Theme.teal,
                title: "Memory and CPU",
                body: "By RAM puts the biggest memory users on top. By CPU puts the busiest on top. By Eco groups apps by the rule you gave them: Auto, then Eco, then Full, then Default."
            )
            section(
                icon: "cpu",
                tint: Theme.teal,
                title: "Eco, Full, Boost, Auto, Default",
                body: "Eco makes an app cooler and easier on the battery. Full is the normal macOS scheduler. Boost adds the highest QoS tiers on top. Auto is Eco in the background and Full when the app is in front. Default removes the rule."
            )
            section(
                icon: "snowflake",
                tint: Theme.teal,
                title: "Freeze pauses, Kill quits",
                body: "Freeze is experimental for large apps. It stops the app and its helpers without closing it. It does not free RAM, and it is reversible, but a big app can take seconds to wake. Kill asks the app to quit and force-quits only what refuses. Unsaved work can be lost."
            )
            section(
                icon: "person.2",
                tint: Theme.gold,
                title: "Agent rows",
                body: "A row marked agent is Claude Code, Codex or OpenCode running in Orca, Terminal or another app. Project is the folder it is working in; Source is the app that launched it. The controls are the same as for any app."
            )
            section(
                icon: "sparkles",
                tint: Theme.teal,
                title: "The ice layer",
                body: "Frozen apps can show an optional ice overlay. Choose its look and animation in Workload → Settings. Freezing works with the overlay off."
            )
        }
    }

    /// The two Core readings are the part users misread most often: a badge is
    /// a fact, a button is a request. Icons make that distinction visible
    /// before any prose is read.
    private var legend: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("The two Core readings")
                .font(Theme.label(11, weight: .semibold))
                .foregroundStyle(Theme.text)
            legendRow(
                icon: "dot.radiowaves.left.and.right",
                tint: Theme.teal,
                title: "live eco · live full · live partial",
                text: "What macOS is doing right now."
            )
            legendRow(
                icon: "hand.tap",
                tint: Theme.gold,
                title: "Eco · Full · Auto · Default",
                text: "The rule you set. A badge can differ until the next tick."
            )
            legendRow(
                icon: "exclamationmark.triangle",
                tint: Theme.orange,
                title: "bin · partial stop",
                text: "A bare binary has no app bundle; a partial stop means only some processes are paused."
            )
        }
        .padding(12)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func legendRow(icon: String, tint: Color, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(Theme.label(10, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(text)
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var technicalGuide: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Workload gives you an honest look at what your Mac is doing, and a few levers to change it. Nothing here is a benchmark; the numbers are read from the kernel.")
                .font(Theme.label(12))
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)

            section(
                icon: "chart.bar.xaxis",
                tint: Theme.teal,
                title: "Memory & CPU",
                body: "Memory is the same phys_footprint Activity Monitor reports, not the smaller RSS number. CPU is a live delta between samples; a lifetime average would make an app that has been idle for an hour look busy forever."
            )
            section(
                icon: "cpu",
                tint: Theme.teal,
                title: "The Core column",
                body: "It has two parts. The badge — live eco, live full, or live partial — is what the kernel is doing right now. “Partial” means the app's helpers have mixed priorities. The buttons are the rule you set:"
            )
            bullets([
                ("Eco", "Nudges this app and every helper it spawned toward the efficiency cores. Cooler and easier on the battery."),
                ("Full", "Restores the normal macOS scheduler. macOS has no API to pin an app to performance cores, so Full means “not demoted”, not “maximum power”."),
                ("Boost", "Full plus the highest latency and throughput QoS tiers. A stronger hint to the scheduler, still not a P-core pin and not a CPU quota."),
                ("Auto", "Eco while the app is in the background, Full when it is in front. Part of Pro."),
                ("Default", "No preference: remove the rule and let macOS schedule the app normally. The live badge still shows what the kernel is doing."),
            ])
            section(
                icon: "link",
                tint: Theme.gold,
                title: "Why some rows say “follows …”",
                body: "A bare binary such as claude.exe has no app bundle, so it cannot own a bundle rule. It inherits the rule of the app that launched it. Its Core cell shows that app's rule and lets you set it there — that steers the whole terminal session. There are no Full/Eco/Auto buttons on a binary row because a control that targeted only the binary would be a lie."
            )
            section(
                icon: "person.2",
                tint: Theme.teal,
                title: "Agent sessions",
                body: "Claude Code, Codex and OpenCode sessions are rows in the same table. Project is the session's working directory; Source is the app that launched it (Orca, Terminal, iTerm, VS Code). Auto means Full while that source app is frontmost, Eco otherwise. A rule can target one session, a project folder or a whole harness."
            )
            section(
                icon: "snowflake",
                tint: Theme.teal,
                title: "Freeze & Unfreeze (experimental for large apps)",
                body: "Freeze pauses the app and every child process it spawned. CPU drops to zero immediately; memory does not — freezing does not hand RAM back. Frozen windows get the optional ice layer and an Unfreeze pill. A frozen app cannot answer its own Dock icon, so recover it from Workload, the MacClosedAwake Dock menu, or the menu bar. Unfreeze resumes the whole tree, and Unfreeze All does every frozen app at once."
            )
            section(
                icon: "xmark.octagon",
                tint: Theme.orange,
                title: "Kill",
                body: "A gentler force quit: the app is asked to quit first, and only force-quit if it is still there after two seconds. Unsaved work can be lost. This is the only destructive button in Workload."
            )
            section(
                icon: "sparkles",
                tint: Theme.teal,
                title: "The ice overlay",
                body: "Choose Off, Frost, Edge or Glass; whether it appears only on the frontmost app or stays on the visible part of a background app; and Melt, Fade or None for the unfreeze animation — all in Workload → Settings. Freezing works even with the overlay off."
            )
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "gauge.medium")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(Theme.gold)
                .frame(width: 40, height: 40)
                .background(Theme.gold.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("How Workload works")
                    .font(Theme.label(17, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text("What the numbers and buttons mean")
                    .font(Theme.label(11))
                    .foregroundStyle(Theme.muted)
            }
            Spacer()
            LiquidSegmentedControl(
                options: UIWritingStyle.allCases,
                selection: $mode,
                title: { $0.title },
                compact: true
            )
            .frame(maxWidth: 190)
            Button("Done") { dismiss() }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
        }
        .padding(20)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(Theme.muted)
            Text("Freeze is reversible. Kill is the only destructive action.")
                .font(Theme.label(10))
                .foregroundStyle(Theme.muted)
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Theme.surface)
        .overlay(Rectangle().fill(Theme.border).frame(height: 1), alignment: .top)
    }

    private func section(
        icon: String,
        tint: Color,
        title: String,
        body: String
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(Theme.label(13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(body)
                    .font(Theme.label(11))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func bullets(_ items: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(items.indices, id: \.self) { index in
                let (label, text) = items[index]
                HStack(alignment: .top, spacing: 8) {
                    Text(label)
                        .font(Theme.label(10, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .frame(width: 46, alignment: .leading)
                    Text(text)
                        .font(Theme.label(10))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.leading, 34)
    }
}
