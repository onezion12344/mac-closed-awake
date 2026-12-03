import MCACore
import SwiftUI

/// The opt-in "Agent sessions" block above the Core app table. It is a second
/// rule dimension, not a replacement: bundle rules stay the default and this
/// section only renders while `config.agentNativeRules` is on.
struct AgentSessionsSection: View {
    @EnvironmentObject private var state: AppState
    /// Per-session scope choice. The default is "this session"; a choice lives
    /// for as long as the row does, and a resumed session is a new row.
    @State private var scopes: [String: AgentRuleTarget] = [:]

    private var rows: [AgentRulesState.SessionRow] {
        state.agentRulesState.sessions
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    SectionTitle(text: "Agent sessions")
                    Text("BETA")
                        .font(Theme.label(8, weight: .bold))
                        .foregroundStyle(Theme.gold)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Theme.gold.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    Spacer(minLength: 0)
                }

                if rows.isEmpty {
                    Text("No agent sessions detected.")
                        .font(Theme.label(12))
                        .foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                } else {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 {
                            Divider().overlay(Theme.border)
                        }
                        sessionRow(row)
                    }
                }
            }
        }
    }

    private func sessionRow(_ row: AgentRulesState.SessionRow) -> some View {
        let session = row.session
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(session.harness.displayName)
                        .font(Theme.label(12, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    if let match = row.match {
                        Text(match.mode.rawValue.uppercased())
                            .font(Theme.label(8, weight: .bold))
                            .foregroundStyle(match.mode == .eco ? Theme.teal : Theme.gold)
                    }
                }
                Text(
                    "\(session.projectName) · pid \(session.rootPid) · "
                        + "\(session.pids.count) procs · \(session.memoryMB) MB"
                )
                .font(Theme.label(9))
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
                .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            modeButtons(row)
            scopeMenu(row)

            if let match = row.match {
                Button("Clear") {
                    Task { await state.clearAgentRule(target: match.target) }
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(state.busy.contains("agentRules"))
                .help("Remove the rule and restore Full")
                .accessibilityLabel("Clear agent rule for \(session.harness.displayName)")
            }
        }
        .padding(.vertical, 2)
    }

    private func modeButtons(_ row: AgentRulesState.SessionRow) -> some View {
        HStack(spacing: 4) {
            ForEach([RuleMode.eco, .full], id: \.self) { mode in
                let selected = row.match?.mode == mode
                Button {
                    Task { await state.setAgentRule(target: scope(for: row), mode: mode) }
                } label: {
                    HStack(spacing: 2) {
                        Text(mode.rawValue.capitalized)
                        if !state.isPro {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 7))
                        }
                    }
                    .font(Theme.label(9, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color(hex: 0x1A1206) : Theme.muted)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(
                        selected
                            ? AnyShapeStyle(Theme.accent)
                            : AnyShapeStyle(Theme.surface)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!state.isPro || state.busy.contains("agentRules"))
            }
        }
    }

    private func scope(for row: AgentRulesState.SessionRow) -> AgentRuleTarget {
        scopes[row.id] ?? .session(row.session.id)
    }

    private func scopeMenu(_ row: AgentRulesState.SessionRow) -> some View {
        let session = row.session
        let current = scope(for: row)
        return Menu {
            Button("This session") {
                scopes[row.id] = .session(session.id)
            }
            Button("This project") {
                scopes[row.id] = .project(session.projectPath)
            }
            .disabled(session.projectPath.isEmpty)
            Button("All \(session.harness.displayName)") {
                scopes[row.id] = .harness(session.harness.rawValue)
            }
        } label: {
            HStack(spacing: 3) {
                Text(scopeLabel(current, harness: session.harness))
                    .font(Theme.label(9))
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .bold))
            }
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(!state.isPro || state.busy.contains("agentRules"))
        .help("Rule scope")
        .accessibilityLabel("Rule scope")
    }

    private func scopeLabel(_ target: AgentRuleTarget, harness: AgentHarness) -> String {
        switch target {
        case .session: return "This session"
        case .project: return "This project"
        case .harness: return "All \(harness.displayName)"
        }
    }
}
