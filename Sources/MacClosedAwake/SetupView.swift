import MCACore
import SwiftUI

/// First-run setup: language, dependencies, a short tour, then the trial.
/// Every step is skippable; nothing here is required to use the app, and the
/// whole sheet can be re-opened from Settings.
struct SetupView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var step = 0

    private let steps = ["Welcome", "Dependencies", "Tour", "Pro"]

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.border).frame(height: 1)
            ScrollView {
                Group {
                    switch step {
                    case 0: welcomeStep
                    case 1: dependencyStep
                    case 2: tourStep
                    default: trialStep
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            footer
        }
        .frame(width: 720, height: 620)
        .background(Theme.background)
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "moon.zzz.fill")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Theme.gold)
                .frame(width: 40, height: 40)
                .background(Theme.gold.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("Welcome to MacClosedAwake")
                    .font(Theme.label(17, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text("A minute of setup. Everything can be changed later.")
                    .font(Theme.label(11))
                    .foregroundStyle(Theme.muted)
            }
            Spacer()
            HStack(spacing: 5) {
                ForEach(steps.indices, id: \.self) { index in
                    Capsule()
                        .fill(index == step ? Theme.gold : Theme.border)
                        .frame(width: index == step ? 18 : 6, height: 6)
                }
            }
            Button("Skip") { finish() }
                .buttonStyle(.plain)
                .font(Theme.label(11))
                .foregroundStyle(Theme.muted)
        }
        .padding(20)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if step > 0 {
                Button("Back") { step -= 1 }
                    .buttonStyle(SecondaryButtonStyle())
            }
            Spacer()
            Button(step == steps.count - 1 ? "Start Using MacClosedAwake" : "Continue") {
                if step == steps.count - 1 {
                    finish()
                } else {
                    step += 1
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(Theme.surface)
        .overlay(Rectangle().fill(Theme.border).frame(height: 1), alignment: .top)
    }

    // MARK: - Steps

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("First, how should the app talk to you?")
                .font(Theme.label(16, weight: .semibold))
                .foregroundStyle(Theme.text)

            settingBlock(
                title: "Language",
                detail: "The app follows macOS unless you choose otherwise. A new choice applies the next time the app launches."
            ) {
                LiquidSegmentedControl(
                    options: AppLanguage.allCases,
                    selection: Binding(
                        get: { state.config.language },
                        set: { state.setLanguage($0) }
                    ),
                    title: { $0.title },
                    compact: true
                )
                .frame(maxWidth: 280)
            }

            settingBlock(
                title: "Explanation style",
                detail: "Simple keeps labels short and uses a legend. Technical explains the scheduler and the kernel readings."
            ) {
                LiquidSegmentedControl(
                    options: UIWritingStyle.allCases,
                    selection: Binding(
                        get: { state.config.uiStyle },
                        set: { state.setUIWritingStyle($0) }
                    ),
                    title: { $0.title },
                    compact: true
                )
                .frame(maxWidth: 240)
                Text(state.config.uiStyle.detail)
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var dependencyStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("One privileged helper")
                .font(Theme.label(16, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text("macOS only lets a root-owned helper turn sleep off. Installing it asks for an administrator password once and writes a narrow sudoers rule for `pmset` and `shutdown`.")
                .font(Theme.label(11))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)

            Card {
                HStack(alignment: .top, spacing: 10) {
                    StatusDot(active: state.helperHealthy)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(state.helperHealthy ? "Helper is running" : "Helper is not installed yet")
                            .font(Theme.label(12, weight: .medium))
                            .foregroundStyle(Theme.text)
                        Text("Without it, starting a session cannot change sleep. The timer, Workload and Disk still work.")
                            .font(Theme.label(10))
                            .foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        if let error = state.helperError {
                            Text(error)
                                .font(Theme.label(9))
                                .foregroundStyle(Theme.orange)
                        }
                    }
                    Spacer()
                    Button(state.helperHealthy ? "Reinstall" : "Install") {
                        Task { await state.installHelper() }
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
            }

            Text("You can install it later from Settings → Privileged helper.")
                .font(Theme.label(10))
                .foregroundStyle(Theme.muted)
        }
    }

    private var tourStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("The four things this app does")
                .font(Theme.label(16, weight: .semibold))
                .foregroundStyle(Theme.text)
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                spacing: 12
            ) {
                tourCard(
                    icon: "timer",
                    title: "Timer",
                    text: "Keep the Mac awake with the lid closed for 30 minutes, 1 hour, or forever. Restore Sleep is the only action that gives sleep back."
                )
                tourCard(
                    icon: "gauge.medium",
                    title: "Workload",
                    text: "One table for RAM, CPU, Eco/Full, freeze and kill — plus the agent sessions Orca and your terminal spawn."
                )
                tourCard(
                    icon: "backpack.fill",
                    title: "Backpack Mode",
                    text: "For a Mac in a bag: watch heat, slow or pause the heaviest apps, and restore sleep at critical temperatures."
                )
                tourCard(
                    icon: "shield.lefthalf.filled",
                    title: "Focus & Disk",
                    text: "Hide or block distracting apps, vault the bundle, and see what rebuildable caches are using disk space."
                )
            }
            Text("The ? button in Workload opens a guide written for the style you chose.")
                .font(Theme.label(10))
                .foregroundStyle(Theme.muted)
        }
    }

    private var trialStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Your first three months are Pro")
                .font(Theme.label(16, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text("The trial starts automatically on this Mac. No card, no account, no licence check.")
                .font(Theme.label(11))
                .foregroundStyle(Theme.muted)

            VStack(alignment: .leading, spacing: 8) {
                proRow("Unlimited Eco/Full rules", "The free tier keeps five apps.")
                proRow("Auto", "Eco in the background, Full when the app is in front.")
                proRow("Agent-native rules", "Rules for one session, a project folder, or a whole harness.")
                proRow("Everything else", "Timer, Backpack Mode, Workload, Focus, Disk and Sleep blockers.")
            }

            if state.isTrialActive {
                HStack(spacing: 8) {
                    Image(systemName: "gift.fill")
                        .foregroundStyle(Theme.gold)
                    Text("\(state.trialDaysRemaining) days left")
                        .font(Theme.label(12, weight: .semibold))
                        .foregroundStyle(Theme.text)
                }
            }

            HStack(spacing: 8) {
                Button("Unlock Pro now") { state.openUpgrade() }
                    .buttonStyle(SecondaryButtonStyle())
                Text("You can keep using the free tier after the trial.")
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.muted)
            }
        }
    }

    // MARK: - Pieces

    private func settingBlock<Content: View>(
        title: String,
        detail: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedStringKey(title))
                .font(Theme.label(12, weight: .medium))
                .foregroundStyle(Theme.text)
            Text(LocalizedStringKey(detail))
                .font(Theme.label(10))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            content()
        }
    }

    private func tourCard(icon: String, title: String, text: String) -> some View {
        Card {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Theme.gold)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(LocalizedStringKey(title))
                        .font(Theme.label(12, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text(LocalizedStringKey(text))
                        .font(Theme.label(10))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func proRow(_ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Theme.gold)
            VStack(alignment: .leading, spacing: 1) {
                Text(LocalizedStringKey(title))
                    .font(Theme.label(11, weight: .medium))
                    .foregroundStyle(Theme.text)
                Text(LocalizedStringKey(detail))
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func finish() {
        state.setSetupCompleted(true)
        dismiss()
    }
}
