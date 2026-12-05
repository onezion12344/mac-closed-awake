import SwiftUI

/// A plain-language guide to Workload. The table is dense by design; this is
/// where the controls get the explanation an Apple app would give them.
struct WorkloadGuideView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle()
                .fill(Theme.border)
                .frame(height: 1)
            ScrollView {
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
                        icon: "snowflake",
                        tint: Theme.teal,
                        title: "Freeze & Unfreeze",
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
                    section(
                        icon: "person.2",
                        tint: Theme.muted,
                        title: "Agent sessions",
                        body: "With Agent-native rules on, Workload also lists Claude Code, Codex and OpenCode sessions. Set a rule for one session, a project folder or a whole harness — or let the harness declare a budget with mca_declare_workload. A declaration expires on its own, and your manual rule always wins."
                    )
                }
                .padding(22)
            }
            .scrollIndicators(.visible)

            footer
        }
        .frame(width: 560, height: 660)
        .background(Theme.background)
        .preferredColorScheme(.dark)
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
