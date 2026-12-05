import MCACore
import SwiftUI

struct SettingsTab: View {
    @EnvironmentObject private var state: AppState
    @State private var licence = ""
    @State private var confirmDeactivate = false
    @State private var confirmNuclear: NuclearMode?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                licenceCard
                helperCard
                windowCard
                frostCard
                agentRulesCard
                nuclearCard
                aboutCard
            }
            .padding(20)
        }
        .alert(
            confirmNuclear == .restart ? "Restart this Mac?" : "Shut down this Mac?",
            isPresented: Binding(
                get: { confirmNuclear != nil },
                set: { if !$0 { confirmNuclear = nil } }
            ),
            presenting: confirmNuclear
        ) { mode in
            Button(mode == .restart ? "Restart" : "Shut Down", role: .destructive) {
                confirmNuclear = nil
                Task { await state.runNuclear(mode) }
            }
            Button("Cancel", role: .cancel) { confirmNuclear = nil }
        } message: { _ in
            Text("Nuclear quits every user app, force-quits stragglers after five seconds, then shuts down or restarts. Unsaved work can be lost. It restores sleep and unfreezes frozen apps first.")
        }
    }

    private var licenceCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(text: "Licence")
                if state.config.isPro {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(Theme.gold)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(state.proPlanLabel) activated")
                                .font(Theme.label(12, weight: .semibold))
                                .foregroundStyle(Theme.text)
                            if !state.config.proEmail.isEmpty {
                                Text(state.config.proEmail)
                                    .font(Theme.label(10))
                                    .foregroundStyle(Theme.muted)
                            }
                            if state.config.proPlan.lowercased() == "lifetime" {
                                Text("Lifetime license · lifetime updates")
                                    .font(Theme.label(9))
                                    .foregroundStyle(Theme.muted)
                            } else if let until = state.licenceUpdatesUntilDate {
                                Text(
                                    state.licenceUpdatesExpired
                                        ? "Updates window ended \(until.formatted(date: .abbreviated, time: .omitted)) · the app keeps working"
                                        : "Updates through \(until.formatted(date: .abbreviated, time: .omitted))"
                                )
                                .font(Theme.label(9))
                                .foregroundStyle(state.licenceUpdatesExpired ? Theme.orange : Theme.muted)
                            }
                        }
                        Spacer()
                        Button("Deactivate") { confirmDeactivate = true }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                } else {
                    if state.isTrialActive {
                        HStack(spacing: 8) {
                            Image(systemName: "gift.fill")
                                .foregroundStyle(Theme.gold)
                            Text("Pro trial · \(state.trialDaysRemaining) days left")
                                .font(Theme.label(12, weight: .semibold))
                                .foregroundStyle(Theme.text)
                            Spacer()
                        }
                        Text("Every install includes 3 months of Pro. No card required.")
                            .font(Theme.label(10))
                            .foregroundStyle(Theme.muted)
                    } else {
                        Text("Your Pro trial has ended. Free keeps lid-close keep-awake, timers and Forever; activate a code to unlock Memory, Focus, Disk and Auto.")
                            .font(Theme.label(10))
                            .foregroundStyle(Theme.muted)
                    }

                    HStack(spacing: 8) {
                        TextField("MCA-… activation code", text: $licence)
                            .textFieldStyle(.roundedBorder)
                        Button("Activate") {
                            state.activateLicence(licence)
                            if state.isPro { licence = "" }
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(licence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                Divider().overlay(Theme.border)

                VStack(alignment: .leading, spacing: 6) {
                    featureRow("Lid-close keep-awake, timers, Forever", free: "Included", pro: "Included")
                    featureRow("Manual Eco / Full rules", free: "5 apps", pro: "Unlimited")
                    featureRow("Memory: freeze, kill, process tree", free: "—", pro: "Included")
                    featureRow("Focus Shield: Hide, Block, Vault", free: "—", pro: "Included")
                    featureRow("Disk cleanup", free: "—", pro: "Included")
                    featureRow("Auto and agent-native rules", free: "—", pro: "Included")
                    featureRow("Thermal guard and battery protection", free: "Included", pro: "Included")
                }
                if !state.isPro {
                    Button("Unlock Pro") { state.openUpgrade() }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
        }
        .confirmationDialog(
            "Deactivate Pro on this Mac?",
            isPresented: $confirmDeactivate,
            titleVisibility: .visible
        ) {
            Button("Deactivate", role: .destructive) { state.deactivateLicence() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Memory, Focus, Disk, Auto rules and rules beyond the free limit stop being enforced. You need the activation code again to re-enable Pro.")
        }
    }

    private func featureRow(_ name: String, free: String, pro: String) -> some View {
        HStack {
            Text(name)
                .font(Theme.label(10))
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(free)
                .font(Theme.label(10, weight: .medium))
                .foregroundStyle(state.isPro ? Theme.muted : Theme.text)
                .frame(width: 80, alignment: .trailing)
            Text(pro)
                .font(Theme.label(10, weight: .semibold))
                .foregroundStyle(Theme.gold)
                .frame(width: 80, alignment: .trailing)
        }
    }

    private var helperCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(text: "Privileged helper")
                HStack(alignment: .top, spacing: 10) {
                    StatusDot(active: state.helperHealthy)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.helperHealthy ? "Helper running" : "Helper not reachable")
                            .font(Theme.label(12, weight: .medium))
                            .foregroundStyle(Theme.text)
                        Text("The helper owns the one privileged call: sudo pmset disablesleep. Installing it asks for an administrator password once and writes a validated sudoers rule.")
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
                    Button("Install / Repair") {
                        Task { await state.installHelper() }
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
            }
        }
    }

    private var windowCard: some View {
        Card {
            Toggle(isOn: Binding(
                get: { state.config.restoreWindow },
                set: { state.setRestoreWindow($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Restore dashboard size and position")
                        .font(Theme.label(12, weight: .medium))
                        .foregroundStyle(Theme.text)
                    Text("Saved in config.json on every move or resize.")
                        .font(Theme.label(10))
                        .foregroundStyle(Theme.muted)
                }
            }
            .toggleStyle(.switch)
            .tint(Theme.teal)
        }
    }

    private var frostCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Text("Frost overlay")
                    .font(Theme.label(12, weight: .medium))
                    .foregroundStyle(Theme.text)

                Picker("Effect", selection: Binding(
                    get: { state.config.frostEffect },
                    set: { state.setFrostEffect($0) }
                )) {
                    ForEach(FrostEffect.allCases, id: \.self) { effect in
                        Text(effect.title).tag(effect)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text(state.config.frostEffect.detail)
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Visibility and animation are configured in Workload → Settings.")
                    .font(Theme.label(9))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var agentRulesCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(text: "Agent-native rules")
                Toggle(isOn: Binding(
                    get: { state.config.agentNativeRules },
                    set: { state.setAgentNativeRules($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Control Claude Code, Codex and OpenCode sessions")
                            .font(Theme.label(12, weight: .medium))
                            .foregroundStyle(Theme.text)
                        Text("Adds an Agent sessions section to Workload. A rule targets one session, a project folder, or a whole harness. Agents can declare their own Eco/Full budget with mca_declare_workload.")
                            .font(Theme.label(10))
                            .foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .tint(Theme.teal)
                .disabled(!state.isPro)

                if !state.isPro {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(Theme.gold)
                        Text("Agent-native rules are part of Pro.")
                            .font(Theme.label(10))
                            .foregroundStyle(Theme.muted)
                        Spacer()
                        Button("Unlock Pro") { state.openUpgrade() }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                }
            }
        }
    }

    private var nuclearCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(text: "Nuclear")
                Text("Quits every user app, force-quits stragglers after five seconds, then powers off or restarts. Unfreezes frozen apps and restores sleep first, so an unsaved-work prompt is never silently skipped.")
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    StatusDot(active: state.nuclearReady)
                    Text(state.nuclearReady ? "Passwordless shutdown ready" : "First press asks for an administrator password once")
                        .font(Theme.label(10))
                        .foregroundStyle(Theme.muted)
                    Spacer()
                    Button("Shut Down…") { confirmNuclear = .shutdown }
                        .buttonStyle(SecondaryButtonStyle())
                    Button("Restart…") { confirmNuclear = .restart }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
        }
    }

    private var aboutCard: some View {
        Card {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("MacClosedAwake \(state.appVersion)")
                        .font(Theme.label(11, weight: .medium))
                        .foregroundStyle(Theme.text)
                    Text("Native 2.0 · SwiftUI + libproc · no Electron")
                        .font(Theme.label(9))
                        .foregroundStyle(Theme.muted)
                }
                Spacer()
                Button("README") { state.openREADME() }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
    }
}
