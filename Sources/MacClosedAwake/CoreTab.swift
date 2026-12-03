import MCACore
import SwiftUI

struct CoreTab: View {
    @EnvironmentObject private var state: AppState
    @State private var query = ""
    @State private var filter: Filter = .all

    private enum Filter: String, CaseIterable {
        case all = "All"
        case eco = "Eco"
        case full = "Full"
        case auto = "Auto"
    }

    private struct Row: Identifiable {
        let bundleId: String
        let name: String
        let mode: RuleMode?
        let locked: Bool
        let running: Bool

        var id: String { bundleId }
    }

    private var rows: [Row] {
        let configured = state.rulesState.rules.map { rule in
            Row(
                bundleId: rule.bundleId,
                name: rule.name,
                mode: rule.mode,
                locked: rule.locked,
                running: state.runningApps.contains { $0.bundleId == rule.bundleId }
            )
        }
        let configuredIds = Set(configured.map(\.bundleId))
        let unconfigured = state.runningApps
            .filter { !configuredIds.contains($0.bundleId) }
            .map {
                Row(
                    bundleId: $0.bundleId,
                    name: $0.name,
                    mode: nil,
                    locked: false,
                    running: true
                )
            }
        var result = configured + unconfigured
        if !query.isEmpty {
            result = result.filter {
                $0.name.localizedCaseInsensitiveContains(query)
                    || $0.bundleId.localizedCaseInsensitiveContains(query)
            }
        }
        switch filter {
        case .all: break
        case .eco: result = result.filter { $0.mode == .eco }
        case .full: result = result.filter { $0.mode == .full }
        case .auto: result = result.filter { $0.mode == .auto }
        }
        return result.sorted {
            if $0.mode == nil, $1.mode != nil { return false }
            if $0.mode != nil, $1.mode == nil { return true }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    TextField("Search apps or bundle IDs", text: $query)
                        .textFieldStyle(.roundedBorder)
                    Button {
                        state.refreshRunningApps()
                        Task { await state.rulesTick() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .help("Refresh running apps")
                    .accessibilityLabel("Refresh running apps")
                }

                HStack {
                    Picker("Filter", selection: $filter) {
                        ForEach(Filter.allCases, id: \.self) { value in
                            Text(value.rawValue).tag(value)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 300, alignment: .leading)
                    Spacer(minLength: 0)
                }

                if !state.isPro {
                    Card {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: "lock.fill")
                                .foregroundStyle(Theme.gold)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(state.rulesState.activeCount) of \(state.rulesState.limit) free app rules in use")
                                    .font(Theme.label(12, weight: .semibold))
                                    .foregroundStyle(Theme.text)
                                Text("Free covers manual Eco or Full for five apps. Auto follows the front app and is part of Pro. Rules beyond the free limit stay on disk but are shown locked and are never enforced.")
                                    .font(Theme.label(10))
                                    .foregroundStyle(Theme.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            Button("Unlock Pro") { state.openUpgrade() }
                                .buttonStyle(SecondaryButtonStyle())
                        }
                    }
                }

                if state.config.agentNativeRules {
                    AgentSessionsSection()
                }

                table
            }
            .padding(20)
        }
        .safeAreaInset(edge: .bottom) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle")
                    .foregroundStyle(Theme.muted)
                Text("Eco applies taskpolicy background QoS to the app and its helpers, biasing them to efficiency cores. Full restores the OS default. macOS has no API to force performance cores — Full means “not demoted”, not “pinned to P-cores”. The badge is the kernel priority of the app's own process; hidden helpers that put themselves to sleep stay low on their own.")
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(Theme.surface)
            .overlay(Rectangle().fill(Theme.border).frame(height: 1), alignment: .top)
        }
    }

    private var table: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("App").frame(maxWidth: .infinity, alignment: .leading)
                Text("Live core").frame(width: 56, alignment: .center)
                Text("Mode").frame(width: 145, alignment: .trailing)
                Text("").frame(width: 24)
            }
            .font(Theme.label(10, weight: .semibold))
            .foregroundStyle(Theme.muted)
            .padding(.vertical, 6)

            if rows.isEmpty {
                Text("No apps match.")
                    .font(Theme.label(12))
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
            }

            ForEach(rows) { row in
                Divider().overlay(Theme.border)
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(row.name)
                                .font(Theme.label(12, weight: .medium))
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                                .layoutPriority(1)
                            if !row.running {
                                Text("not running")
                                    .font(Theme.label(8))
                                    .foregroundStyle(Theme.muted)
                            }
                            if row.locked {
                                Text("LOCKED")
                                    .font(Theme.label(8, weight: .bold))
                                    .foregroundStyle(Theme.gold)
                            }
                        }
                        Text(row.bundleId)
                            .font(Theme.label(9))
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Text(coreState(for: row))
                        .font(Theme.label(9, weight: .semibold))
                        .foregroundStyle(coreState(for: row) == "eco" ? Theme.teal : Theme.muted)
                        .frame(width: 56)

                    if row.locked {
                        Button("Set Full") {
                            Task {
                                await state.setRule(
                                    bundleId: row.bundleId,
                                    name: row.name,
                                    mode: .full,
                                    pids: nil
                                )
                            }
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .frame(width: 145, alignment: .trailing)
                    } else {
                        modeControl(row: row)
                            .frame(width: 145, alignment: .trailing)
                    }

                    if row.mode != nil {
                        Button {
                            Task {
                                await state.removeRule(bundleId: row.bundleId, pids: [])
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .help("Remove rule and restore Full")
                        .accessibilityLabel("Remove rule for \(row.name)")
                        .frame(width: 24)
                    } else {
                        Spacer().frame(width: 24)
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .padding(.horizontal, 12)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        )
    }

    private func coreState(for row: Row) -> String {
        let apps = state.memory?.apps ?? []
        // Identity is the bundle id. Falling back to the display name would
        // paint Docker's badge onto any other process called "Docker".
        if let match = apps.first(where: { $0.bundleId == row.bundleId }) {
            return match.core
        }
        return apps.first { $0.bundleId == nil && $0.name == row.name }?.core ?? "—"
    }

    private func modeControl(row: Row) -> some View {
        HStack(spacing: 4) {
            ForEach(RuleMode.allCases, id: \.self) { mode in
                let selected = row.mode == mode
                let proGated = mode == .auto && !state.isPro
                Button {
                    Task {
                        await state.setRule(
                            bundleId: row.bundleId,
                            name: row.name,
                            mode: mode,
                            pids: nil
                        )
                    }
                } label: {
                    HStack(spacing: 2) {
                        Text(mode.rawValue.capitalized)
                        if proGated {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 7))
                        }
                    }
                    .font(Theme.label(9, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color(hex: 0x1A1206) : Theme.muted)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(selected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.surface))
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(state.busy.contains("rules"))
            }
        }
    }
}
