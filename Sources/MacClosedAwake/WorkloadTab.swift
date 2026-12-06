import MCACore
import SwiftUI

/// One table for everything the Mac is doing: memory and CPU, the live core
/// badge, the per-app Eco/Full/Auto rule, and freeze/thaw/kill. Core rules are
/// edited in the same row as the process they steer — there is no second view
/// to switch to, and no parallel list of the same apps.
struct WorkloadTab: View {
    @EnvironmentObject private var state: AppState
    @State private var sort: WorkloadSort = .ram
    @State private var query = ""
    @State private var pendingAction: PendingAction?
    @State private var tableWidth: CGFloat = 0
    /// Per-session scope for an agent rule. The default is "this session"; a
    /// project or harness choice lasts as long as the row does.
    @State private var agentScopes: [String: AgentRuleTarget] = [:]

    /// One alert for both destructive actions. Two `.alert` modifiers on the
    /// same view are not reliably presented together on macOS.
    private enum PendingAction: Identifiable {
        case freeze(SampledApp)
        case kill(SampledApp)

        var id: String {
            switch self {
            case .freeze(let app): return "freeze:\(app.name)"
            case .kill(let app): return "kill:\(app.name)"
            }
        }
    }

    private struct TableWidthKey: PreferenceKey {
        static var defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
            value = max(value, nextValue())
        }
    }

    /// A process row and a rule-only row are the same thing here: an app the
    /// user can steer, optionally with a live sample attached. Configured apps
    /// that are not running still get a row so their rule stays editable.
    private struct Row: Identifiable {
        let id: String
        let name: String
        let kind: String
        let bundleId: String?
        let running: Bool
        let memMB: Int?
        let memPercent: Double?
        let cpu: Double?
        let processCount: Int?
        let liveCore: String?
        let frozen: Bool
        let partial: Bool
        let origins: [ProcessOrigin]
        let rule: RuleMode?
        let locked: Bool
        let sample: SampledApp?
        /// Set only for an agent-session row. The same table renders both so
        /// the owner does not have to learn a second set of controls.
        var agent: AgentSession? = nil
        var project: String? = nil
        var source: String? = nil
    }

    /// At the 640 pt window minimum the content column is only ~395 pt wide.
    /// The process count is a nice-to-have; the app name, the memory numbers
    /// and the actions are not, so that column drops first.
    private var showsProcessCount: Bool { tableWidth >= 620 }
    /// At the minimum window width the three rule segments do not fit in a
    /// column; the compact form keeps the same column and moves the choices
    /// into a menu.
    private var showsCoreSegments: Bool { tableWidth >= 600 }
    private var compactColumns: Bool { tableWidth < 500 }
    /// Project and Source are real columns on a wide window and fold into the
    /// subtitle at the 640 pt minimum. The table must never squeeze the action
    /// buttons off screen to show metadata.
    private var showsAgentColumns: Bool {
        tableWidth >= 960
            && state.config.agentNativeRules
            && !state.agentRulesState.sessions.isEmpty
    }
    private var projectWidth: CGFloat { 118 }
    private var sourceWidth: CGFloat { 92 }
    private var memoryWidth: CGFloat { compactColumns ? 58 : 74 }
    private var cpuWidth: CGFloat { compactColumns ? 40 : 50 }
    private var coreWidth: CGFloat { showsCoreSegments ? 226 : 92 }
    private var actionsWidth: CGFloat { compactColumns ? 98 : 124 }
    private var primaryActionWidth: CGFloat { compactColumns ? 60 : 76 }
    private var killActionWidth: CGFloat { compactColumns ? 34 : 44 }

    /// Any row that is stopped, recorded or not. Unfreeze All must cover a partial
    /// group whose record was lost; otherwise the row offers no way back.
    private var hasStoppedRows: Bool {
        (state.memory?.apps.contains { $0.frozen || $0.partial }) == true
    }

    private var coresBusy: Double {
        (state.memory?.apps.reduce(0) { $0 + $1.cpu } ?? 0) / 100
    }

    private var ruleIndex: [String: RulesState.Row] {
        var out: [String: RulesState.Row] = [:]
        for rule in state.rulesState.rules {
            out[rule.bundleId] = rule
        }
        return out
    }

    private var allRows: [Row] {
        let index = ruleIndex
        var byBundle: [String: Row] = [:]
        var binaries: [Row] = []

        for app in state.memory?.apps ?? [] {
            if let bundleId = app.bundleId, !bundleId.isEmpty {
                let rule = index[bundleId]
                byBundle[bundleId] = Row(
                    id: bundleId,
                    name: app.name,
                    kind: app.kind,
                    bundleId: bundleId,
                    running: true,
                    memMB: app.memMB,
                    memPercent: app.memPercent,
                    cpu: app.cpu,
                    processCount: app.processCount,
                    liveCore: app.core,
                    frozen: app.frozen,
                    partial: app.partial,
                    origins: app.origins,
                    rule: rule?.mode,
                    locked: rule?.locked ?? false,
                    sample: app
                )
            } else {
                binaries.append(Row(
                    id: "bin:\(app.name):\(app.pids.first ?? 0)",
                    name: app.name,
                    kind: app.kind,
                    bundleId: nil,
                    running: true,
                    memMB: app.memMB,
                    memPercent: app.memPercent,
                    cpu: app.cpu,
                    processCount: app.processCount,
                    liveCore: app.core,
                    frozen: app.frozen,
                    partial: app.partial,
                    origins: app.origins,
                    rule: nil,
                    locked: false,
                    sample: app
                ))
            }
        }

        // A configured app that is not running has no process sample, but its
        // rule must remain visible and editable.
        for rule in state.rulesState.rules where byBundle[rule.bundleId] == nil {
            byBundle[rule.bundleId] = Row(
                id: rule.bundleId,
                name: rule.name,
                kind: "app",
                bundleId: rule.bundleId,
                running: false,
                memMB: nil,
                memPercent: nil,
                cpu: nil,
                processCount: nil,
                liveCore: nil,
                frozen: false,
                partial: false,
                origins: [],
                rule: rule.mode,
                locked: rule.locked,
                sample: nil
            )
        }

        // Agent sessions live in the same table as apps. Orca, Terminal and
        // iTerm spawn them, so "Source" and "Project" are columns, not a
        // second section with a second set of controls.
        var agentRows: [Row] = []
        if state.config.agentNativeRules {
            let totalRAM = state.memory?.system.totalRAMMB ?? 0
            for sessionRow in state.agentRulesState.sessions {
                let session = sessionRow.session
                let live = state.memory?.apps.first {
                    !Set($0.pids).isDisjoint(with: session.pids)
                }
                let percent = totalRAM > 0
                    ? (Double(session.memoryMB) / Double(totalRAM) * 1000).rounded() / 10
                    : 0
                let display = "\(session.harness.displayName) · \(session.projectName)"
                let stopped = state.frozenNames.contains(display)
                let sample = SampledApp(
                    name: display,
                    kind: "bin",
                    memMB: session.memoryMB,
                    memPercent: percent,
                    cpu: 0,
                    processCount: session.pids.count,
                    pids: session.pids,
                    frozen: stopped || (live?.frozen ?? false),
                    partial: live?.partial ?? false,
                    core: live?.core ?? "unknown"
                )
                agentRows.append(Row(
                    id: "agent:\(session.id)",
                    name: session.harness.displayName,
                    kind: "agent",
                    bundleId: nil,
                    running: true,
                    memMB: session.memoryMB,
                    memPercent: percent,
                    cpu: nil,
                    processCount: session.pids.count,
                    liveCore: live?.core,
                    frozen: stopped || (live?.frozen ?? false),
                    partial: live?.partial ?? false,
                    origins: [],
                    rule: sessionRow.match?.mode,
                    locked: !state.isPro,
                    sample: sample,
                    agent: session,
                    project: session.projectName,
                    source: session.sourceName
                ))
            }
        }

        return Array(byBundle.values) + binaries + agentRows
    }

    private var rows: [Row] {
        var result = allRows
        if !query.isEmpty {
            result = result.filter {
                $0.name.localizedCaseInsensitiveContains(query)
                    || ($0.bundleId?.localizedCaseInsensitiveContains(query) ?? false)
                    || ($0.project?.localizedCaseInsensitiveContains(query) ?? false)
                    || ($0.source?.localizedCaseInsensitiveContains(query) ?? false)
            }
        }
        return WorkloadOrdering.sorted(
            result,
            by: sort,
            name: { $0.name },
            memoryMB: { $0.memMB },
            cpu: { $0.cpu },
            rule: { $0.rule }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                summary
                diskStrip
                if !state.isPro {
                    freeTierCard
                }
                controls
                if let snapshot = state.memory, !snapshot.cpuExact {
                    Text("CPU figures are lifetime averages until the second sample lands; they are labelled rather than passed off as live.")
                        .font(Theme.label(10))
                        .foregroundStyle(Theme.muted)
                }
                table
                helpCard
            }
            .padding(20)
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Text("\(rows.count) \(rows.count == 1 ? "app" : "apps") · \(String(format: "%.1f", coresBusy)) cores busy")
                    .font(Theme.label(11))
                    .foregroundStyle(Theme.muted)
                Spacer()
                Button(state.frozenNames.isEmpty ? "Unfreeze All" : "Unfreeze All (\(state.frozenNames.count))") {
                    Task { await state.thawAll() }
                }
                .buttonStyle(SecondaryButtonStyle())
                .help("Resume every frozen app at once.")
                .disabled(!hasStoppedRows || state.busy.contains("memory"))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(Theme.surface)
            .overlay(Rectangle().fill(Theme.border).frame(height: 1), alignment: .top)
        }
        .alert(
            pendingAction.map { action -> Text in
                switch action {
                case .freeze(let app): return Text("Freeze \(app.name)?")
                case .kill(let app): return Text("Kill \(app.name)?")
                }
            } ?? Text(""),
            isPresented: Binding(
                get: { pendingAction != nil },
                set: { if !$0 { pendingAction = nil } }
            ),
            presenting: pendingAction
        ) { action in
            switch action {
            case .freeze(let app):
                Button("Freeze", role: .destructive) {
                    pendingAction = nil
                    Task { await state.freeze(app) }
                }
            case .kill(let app):
                Button("Kill", role: .destructive) {
                    pendingAction = nil
                    Task { await state.kill(app) }
                }
            }
            Button("Cancel", role: .cancel) { pendingAction = nil }
        } message: { action in
            switch action {
            case .freeze(let app):
                Text("Freeze is experimental for large GUI apps. Every process in \(app.name) — including child processes such as shells and helpers — gets SIGSTOP. An app that holds a shared resource can wedge while frozen, and a big app can take seconds to wake. Unfreeze resumes the whole tree; if it stays unresponsive, use Kill.")
            case .kill(let app):
                Text("Sends SIGTERM first so \(app.name) can quit cleanly, then SIGKILLs anything still running after two seconds. Unsaved work can be lost.")
            }
        }
    }

    // MARK: - Header

    private var summary: some View {
        Card {
            HStack(alignment: .top, spacing: 24) {
                if let system = state.memory?.system {
                    metric("RAM", Format.megabytes(system.totalRAMMB))
                    metric(
                        "Pressure free",
                        system.pressureFreePct.map { String(format: "%.0f%%", $0) } ?? "—"
                    )
                    metric(
                        "Swap",
                        system.swap.map { Format.megabytes($0.usedMB) } ?? "—"
                    )
                } else {
                    Text("Sampling…")
                        .font(Theme.label(12))
                        .foregroundStyle(Theme.muted)
                }
                Spacer()
            }
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(Theme.label(10))
                .foregroundStyle(Theme.muted)
            Text(value)
                .font(Theme.number(16))
                .foregroundStyle(Theme.text)
        }
    }

    @ViewBuilder
    private var diskStrip: some View {
        if let disk = state.memory?.system.disk, disk.usedPct >= 90 {
            BannerView(
                text: "Disk \(disk.usedPct)% full — \(String(format: "%.0f", disk.freeGB)) GB free. A low disk can make hibernation fail.",
                tone: .warning
            )
        }
    }

    private var freeTierCard: some View {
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

    private var controls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                LiquidSegmentedControl(
                    options: WorkloadSort.allCases,
                    selection: $sort,
                    title: { $0.title }
                )
                .frame(maxWidth: 260)

                TextField("Search apps, bundle IDs, projects or sources", text: $query)
                    .textFieldStyle(.plain)
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background {
                        LiquidGlassPanel(cornerRadius: 9, tint: Theme.surface)
                    }
                    .frame(maxWidth: 280)

                Spacer(minLength: 0)

                Button {
                    Task { await state.refreshMemory() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(SecondaryButtonStyle())
                .help("Refresh sample")
                .accessibilityLabel("Refresh workload sample")
            }
            Text("Full restores the normal macOS scheduler. Boost also asks for the highest latency and throughput QoS tiers; it is a stronger hint, not a P-core pin.")
                .font(Theme.label(9))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Table

    private var table: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("App").frame(maxWidth: .infinity, alignment: .leading)
                if showsAgentColumns {
                    Text("Project").frame(width: projectWidth, alignment: .leading)
                    Text("Source").frame(width: sourceWidth, alignment: .leading)
                }
                Text("Memory").frame(width: memoryWidth, alignment: .trailing)
                Text("CPU").frame(width: cpuWidth, alignment: .trailing)
                if showsProcessCount {
                    Text("Procs").frame(width: 38, alignment: .trailing)
                }
                HStack(spacing: 3) {
                    Text("Core")
                    Image(systemName: "info.circle")
                        .font(.system(size: 8))
                        .help("Badge = what macOS is doing. Buttons = the rule you set. Full restores the default scheduler; Boost also asks for the highest latency and throughput QoS tiers. A bare binary follows its launcher app.")
                }
                .frame(width: coreWidth, alignment: .trailing)
                Text("").frame(width: actionsWidth)
            }
            .font(Theme.label(10, weight: .semibold))
            .foregroundStyle(Theme.muted)
            .padding(.vertical, 6)

            if rows.isEmpty {
                Text(state.memory == nil ? "Sampling…" : "No apps match.")
                    .font(Theme.label(12))
                    .foregroundStyle(Theme.muted)
                    .padding(.vertical, 18)
                    .frame(maxWidth: .infinity)
            }

            LazyVStack(spacing: 0) {
                ForEach(rows) { row in
                    Divider().overlay(Theme.border)
                    rowView(row)
                }
            }
        }
        .padding(.horizontal, 12)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        )
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: TableWidthKey.self, value: proxy.size.width)
            }
        )
        .onPreferenceChange(TableWidthKey.self) { tableWidth = $0 }
    }

    private func rowView(_ row: Row) -> some View {
        HStack(alignment: .center, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.name)
                        .font(Theme.label(12, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if row.kind == "bin" {
                        Text("bin")
                            .font(Theme.label(9))
                            .foregroundStyle(Theme.muted)
                            .fixedSize()
                    }
                    if row.kind == "agent" {
                        Text("agent")
                            .font(Theme.label(9))
                            .foregroundStyle(Theme.teal)
                            .fixedSize()
                    }
                    if !row.running {
                        Text("not running")
                            .font(Theme.label(8))
                            .foregroundStyle(Theme.muted)
                            .fixedSize()
                    }
                    if row.locked {
                        Text("LOCKED")
                            .font(Theme.label(8, weight: .bold))
                            .foregroundStyle(Theme.gold)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Theme.gold.opacity(0.15))
                            .clipShape(Capsule())
                            .fixedSize()
                    }
                    if row.frozen {
                        Text("FROZEN")
                            .font(Theme.label(8, weight: .bold))
                            .foregroundStyle(Theme.gold)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Theme.gold.opacity(0.15))
                            .clipShape(Capsule())
                            .fixedSize()
                    }
                    if row.partial {
                        Text("partial stop")
                            .font(Theme.label(8, weight: .medium))
                            .foregroundStyle(Theme.orange)
                            .fixedSize()
                    }
                }
                Text(rowSubtitle(row))
                    .font(Theme.label(9))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(rowSubtitleHelp(row))
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if showsAgentColumns {
                Text(row.project ?? "—")
                    .font(Theme.label(9))
                    .foregroundStyle(row.project == nil ? Theme.muted.opacity(0.5) : Theme.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: projectWidth, alignment: .leading)
                Text(row.source ?? "—")
                    .font(Theme.label(9))
                    .foregroundStyle(row.source == nil ? Theme.muted.opacity(0.5) : Theme.muted)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: sourceWidth, alignment: .leading)
            }

            memoryCell(row)
            cpuCell(row)
            if showsProcessCount {
                procsCell(row)
            }
            coreCell(row)
            actions(row)
        }
        .padding(.vertical, 6)
        .contextMenu {
            // Rule-only rows have no process to act on.
            if let app = row.sample {
                if row.partial {
                    Button("Finish freeze") { pendingAction = .freeze(app) }
                }
                if row.frozen || row.partial {
                    Button("Unfreeze") { Task { await state.thaw(name: app.name) } }
                }
                Button("Kill…") { pendingAction = .kill(app) }
            }
            if let agent = row.agent {
                Divider()
                Menu("Agent rule scope") {
                    Button("This session") {
                        agentScopes[agent.id] = .session(agent.id)
                    }
                    Button("This project") {
                        agentScopes[agent.id] = .project(agent.projectPath)
                    }
                    .disabled(agent.projectPath.isEmpty)
                    Button("All \(agent.harness.displayName)") {
                        agentScopes[agent.id] = .harness(agent.harness.rawValue)
                    }
                }
                Text("Current: \(agentScopeLabel(agentScope(for: agent), harness: agent.harness))")
            }
        }
    }

    /// The Core column owns both facts: the kernel's live badge and the rule
    /// that steers the app. Binaries cannot carry a bundle rule, so their
    /// column names the app rule they inherit instead of offering a no-op.
    @ViewBuilder
    private func coreCell(_ row: Row) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text("live \(row.liveCore ?? "—")")
                .font(Theme.label(9, weight: .semibold))
                .foregroundStyle(liveCoreColor(row.liveCore))
                .lineLimit(1)
                .fixedSize()
                .help("What the kernel says right now. “partial” means the app's helpers have mixed priorities.")

            if let agent = row.agent {
                agentModeControl(row: row, session: agent)
            } else if let bundleId = row.bundleId {
                if showsCoreSegments {
                    HStack(spacing: 3) {
                        if row.locked, row.rule != nil {
                            Button("Set Full") {
                                Task {
                                    await state.setRule(
                                        bundleId: bundleId,
                                        name: row.name,
                                        mode: .full,
                                        pids: nil
                                    )
                                }
                            }
                            .buttonStyle(SecondaryButtonStyle())
                            .help("This rule is beyond the free limit. Setting Full makes it enforceable.")
                            .accessibilityLabel("Set Full for \(row.name)")
                            defaultRuleButton(row: row, bundleId: bundleId)
                        } else {
                            modeControl(row: row, bundleId: bundleId)
                        }
                    }
                } else {
                    compactRuleControl(row: row, bundleId: bundleId)
                }
            } else if let target = originTarget(row) {
                binaryRuleMenu(row: row, target: target)
            } else {
                Text(originRuleLabel(row))
                    .font(Theme.label(9))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(originRuleHelp(row))
            }
        }
        .frame(width: coreWidth, alignment: .trailing)
    }

    private func compactRuleControl(row: Row, bundleId: String) -> some View {
        Menu {
            ForEach(RuleMode.allCases, id: \.self) { mode in
                Button {
                    Task {
                        await state.setRule(
                            bundleId: bundleId,
                            name: row.name,
                            mode: mode,
                            pids: nil
                        )
                    }
                } label: {
                    if row.rule == mode {
                        Label(mode.rawValue.capitalized, systemImage: "checkmark")
                    } else {
                        Text(LocalizedStringKey(mode.rawValue.capitalized))
                    }
                }
            }
            Divider()
            Button {
                Task { await state.removeRule(bundleId: bundleId, pids: []) }
            } label: {
                if row.rule == nil {
                    Label("Default", systemImage: "checkmark")
                } else {
                    Text("Default")
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(LocalizedStringKey(row.rule?.rawValue.capitalized ?? "Default"))
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .bold))
            }
            .font(Theme.label(9, weight: .semibold))
            .foregroundStyle(row.rule == nil ? Theme.muted : Theme.text)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Choose Full, Eco, Auto or Default. Default removes the rule and lets macOS schedule normally.")
        .accessibilityLabel("Core rule for \(row.name)")
    }


    /// A bare binary has no bundle rule of its own; it follows the app that
    /// launched it. Offer that app's rule here instead of a no-op control.
    private func originTarget(_ row: Row) -> (bundleId: String, name: String)? {
        guard let origin = row.origins.first else { return nil }
        if let app = state.runningApps.first(where: {
            Self.nameMatches($0.name, origin.name)
        }) {
            return (app.bundleId, app.name)
        }
        if let rule = state.rulesState.rules.first(where: {
            Self.nameMatches($0.name, origin.name)
        }) {
            return (rule.bundleId, rule.name)
        }
        return nil
    }

    private func binaryRuleMenu(
        row: Row,
        target: (bundleId: String, name: String)
    ) -> some View {
        let current = state.rulesState.rules.first {
            $0.bundleId == target.bundleId
        }?.mode
        return Menu {
            ForEach(RuleMode.allCases, id: \.self) { mode in
                Button {
                    Task {
                        await state.setRule(
                            bundleId: target.bundleId,
                            name: target.name,
                            mode: mode,
                            pids: nil
                        )
                    }
                } label: {
                    if current == mode {
                        Label(mode.rawValue.capitalized, systemImage: "checkmark")
                    } else {
                        Text(LocalizedStringKey(mode.rawValue.capitalized))
                    }
                }
            }
            Divider()
            Button {
                Task {
                    await state.removeRule(bundleId: target.bundleId, pids: [])
                }
            } label: {
                if current == nil {
                    Label("Default", systemImage: "checkmark")
                } else {
                    Text("Default")
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(
                    current.map { "\(target.name): \($0.rawValue.capitalized)" }
                        ?? "follows \(target.name)"
                )
                .lineLimit(1)
                .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .bold))
            }
            .font(Theme.label(9, weight: .semibold))
            .foregroundStyle(current == nil ? Theme.muted : Theme.text)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("This is a bare binary; it follows \(target.name). Choose a rule here to steer that app and its session.")
        .accessibilityLabel("Core rule for \(target.name), inherited by \(row.name)")
    }

    private func originRuleLabel(_ row: Row) -> String {
        guard let origin = row.origins.first else { return "app rule" }
        if let rule = state.rulesState.rules.first(where: {
            Self.nameMatches($0.name, origin.name)
        }) {
            return "\(rule.name): \(rule.mode.rawValue.capitalized)"
        }
        return "follows \(origin.name)"
    }

    private func originRuleHelp(_ row: Row) -> String {
        guard let origin = row.origins.first else {
            return "Core rules target an app bundle; a binary inherits its launcher's rule."
        }
        return "This binary inherits the core rule of \(origin.name). Set the rule on that app in Workload; a bundle rule cannot target a bare binary."
    }

    private static func nameMatches(_ a: String, _ b: String) -> Bool {
        let x = a.lowercased()
        let y = b.lowercased()
        guard !x.isEmpty, !y.isEmpty else { return false }
        return x == y || x.hasPrefix(y) || y.hasPrefix(x)
    }

    private var helpCopy: String {
        switch state.config.uiStyle {
        case .friendly:
            return "The badge says what macOS is doing; the buttons say what you asked for. Freeze pauses an app without closing it, and Kill quits it. A row marked agent is a Claude Code, Codex or OpenCode session; Project is its folder and Source is the app that launched it. Open the ? guide for a picture-and-legend version."
        case .technical:
            return "The Core column has two parts: the badge is what macOS is doing right now, the buttons are the rule you set. A row that says “follows Orca” is a bare binary — it inherits the rule of the app that launched it. Agent rows are terminal sessions with a Project and a Source app; Auto follows the source app being frontmost. Freeze pauses CPU, not memory. Kill is the only destructive action."
        }
    }

    /// Plain-language explanation for the three rule buttons. Tooltips are
    /// the first place a user looks; the full guide is behind the ? button.
    private func ruleHelp(_ mode: RuleMode) -> String {
        switch mode {
        case .eco:
            return "Eco — bias this app and its helpers to efficiency cores. Cooler and easier on the battery."
        case .full:
            return "Full — use the normal macOS scheduler. macOS cannot pin an app to performance cores."
        case .boost:
            return "Boost — Full plus the highest latency and throughput QoS tiers. A stronger hint to the scheduler, still not a P-core pin."
        case .auto:
            return "Auto — Eco in the background, Full when in front (Pro)."
        }
    }

    private var helpCard: some View {
        Card {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lightbulb")
                    .foregroundStyle(Theme.gold)
                VStack(alignment: .leading, spacing: 4) {
                    Text("New to Workload?")
                        .font(Theme.label(12, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text(helpCopy)
                        .font(Theme.label(10))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func liveCoreColor(_ core: String?) -> Color {
        switch core {
        case "eco": return Theme.teal
        case "partial": return Theme.orange
        default: return Theme.muted
        }
    }

    @ViewBuilder
    private func memoryCell(_ row: Row) -> some View {
        if let mem = row.memMB, let percent = row.memPercent {
            VStack(alignment: .trailing, spacing: 1) {
                Text(Format.megabytes(mem))
                    .font(Theme.number(11))
                    .foregroundStyle(Theme.text)
                Text(String(format: "%.1f%%", percent))
                    .font(Theme.label(9))
                    .foregroundStyle(Theme.muted)
            }
            .frame(width: memoryWidth, alignment: .trailing)
        } else {
            Text("—")
                .font(Theme.number(11))
                .foregroundStyle(Theme.muted)
                .frame(width: memoryWidth, alignment: .trailing)
        }
    }

    @ViewBuilder
    private func cpuCell(_ row: Row) -> some View {
        if let cpu = row.cpu {
            Text(String(format: "%.1f%%", cpu))
                .font(Theme.number(11))
                .foregroundStyle(cpu >= 50 ? Theme.orange : Theme.text)
                .frame(width: cpuWidth, alignment: .trailing)
        } else {
            Text("—")
                .font(Theme.number(11))
                .foregroundStyle(Theme.muted)
                .frame(width: cpuWidth, alignment: .trailing)
        }
    }

    @ViewBuilder
    private func procsCell(_ row: Row) -> some View {
        Text(row.processCount.map(String.init) ?? "—")
            .font(Theme.number(11))
            .foregroundStyle(Theme.muted)
            .frame(width: 38, alignment: .trailing)
    }

    @ViewBuilder
    private func actions(_ row: Row) -> some View {
        if let app = row.sample {
            let stopped = row.frozen
                || row.partial
                || state.frozenNames.contains(app.name)
            HStack(spacing: 4) {
                Button(stopped ? "Unfreeze" : "Freeze") {
                    if stopped {
                        Task { await state.thaw(name: app.name) }
                    } else {
                        pendingAction = .freeze(app)
                    }
                }
                .buttonStyle(SecondaryButtonStyle(cheap: true))
                .frame(width: primaryActionWidth)
                .disabled(
                    state.busy.contains("memory")
                        || (!stopped && !Sampler.isPauseable(app.name))
                )
                .help(
                    stopped
                        ? "Resume \(row.name) and its whole process tree."
                        : "Pause \(row.name) and all its child processes. CPU stops; memory stays."
                )
                .accessibilityLabel("\(stopped ? "Unfreeze" : "Freeze") \(row.name)")

                Button("Kill") {
                    pendingAction = .kill(app)
                }
                .buttonStyle(SecondaryButtonStyle(cheap: true))
                .frame(width: killActionWidth)
                .disabled(
                    state.busy.contains("memory")
                        || !Sampler.isPauseable(app.name)
                )
                .help("Ask \(row.name) to quit, then force-quit whatever is left after two seconds.")
                .accessibilityLabel("Kill \(row.name)")
            }
            .frame(width: actionsWidth)
        } else {
            Spacer().frame(width: actionsWidth)
        }
    }

    private func modeControl(row: Row, bundleId: String) -> some View {
        HStack(spacing: 3) {
            ForEach(RuleMode.allCases, id: \.self) { mode in
                let selected = row.rule == mode
                let proGated = mode == .auto && !state.isPro
                Button {
                    Task {
                        await state.setRule(
                            bundleId: bundleId,
                            name: row.name,
                            mode: mode,
                            pids: nil
                        )
                    }
                } label: {
                    HStack(spacing: 2) {
                        Text(LocalizedStringKey(mode.rawValue.capitalized))
                        if proGated {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 7))
                        }
                    }
                    .font(Theme.label(9, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color(hex: 0x1A1206) : Theme.muted)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background { LiquidChoiceBackground(selected: selected) }
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(state.busy.contains("rules"))
                .help(ruleHelp(mode))
                .accessibilityLabel("Set \(mode.rawValue.capitalized) for \(row.name)")
            }
            defaultRuleButton(row: row, bundleId: bundleId)
        }
    }

    /// Agent sessions get the same Eco/Full/Auto/Default controls as apps.
    /// Auto means Full while the app that launched the session is frontmost,
    /// Eco otherwise — an agent has no window of its own to compare.
    @ViewBuilder
    private func agentModeControl(row: Row, session: AgentSession) -> some View {
        if showsCoreSegments {
            HStack(spacing: 3) {
                ForEach(RuleMode.allCases, id: \.self) { mode in
                    let selected = row.rule == mode
                    let proGated = mode == .auto && !state.isPro
                    Button {
                        Task {
                            await state.setAgentRule(
                                target: agentScope(for: session),
                                mode: mode
                            )
                        }
                    } label: {
                        HStack(spacing: 2) {
                            Text(LocalizedStringKey(mode.rawValue.capitalized))
                            if proGated {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 7))
                            }
                        }
                        .font(Theme.label(9, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Color(hex: 0x1A1206) : Theme.muted)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background { LiquidChoiceBackground(selected: selected) }
                        .contentShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(!state.isPro || state.busy.contains("agentRules"))
                    .help(agentRuleHelp(mode, source: row.source))
                    .accessibilityLabel("Set \(mode.rawValue.capitalized) for \(row.name)")
                }
                agentDefaultButton(row: row, session: session)
            }
        } else {
            Menu {
                ForEach(RuleMode.allCases, id: \.self) { mode in
                    Button {
                        Task {
                            await state.setAgentRule(
                                target: agentScope(for: session),
                                mode: mode
                            )
                        }
                    } label: {
                        if row.rule == mode {
                            Label(mode.rawValue.capitalized, systemImage: "checkmark")
                        } else {
                            Text(LocalizedStringKey(mode.rawValue.capitalized))
                        }
                    }
                }
                Divider()
                Button {
                    Task { await state.clearAgentRule(target: agentScope(for: session)) }
                } label: {
                    if row.rule == nil {
                        Label("Default", systemImage: "checkmark")
                    } else {
                        Text("Default")
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(LocalizedStringKey(row.rule?.rawValue.capitalized ?? "Default"))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7, weight: .bold))
                }
                .font(Theme.label(9, weight: .semibold))
                .foregroundStyle(row.rule == nil ? Theme.muted : Theme.text)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(!state.isPro || state.busy.contains("agentRules"))
            .help("Choose Full, Eco, Auto or Default for this session.")
        }
    }

    private func agentDefaultButton(row: Row, session: AgentSession) -> some View {
        let selected = row.rule == nil
        return Button {
            Task { await state.clearAgentRule(target: agentScope(for: session)) }
        } label: {
            Text("Default")
                .font(Theme.label(9, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color(hex: 0x1A1206) : Theme.muted)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background { LiquidChoiceBackground(selected: selected) }
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!state.isPro || state.busy.contains("agentRules"))
        .help("Default — no manual preference. An agent declaration still applies if one exists.")
        .accessibilityLabel("Set Default for \(row.name)")
    }

    private func agentScope(for session: AgentSession) -> AgentRuleTarget {
        agentScopes[session.id] ?? .session(session.id)
    }

    private func agentRuleHelp(_ mode: RuleMode, source: String?) -> String {
        switch mode {
        case .eco:
            return "Eco — bias this session and all its workers toward efficiency cores."
        case .full:
            return "Full — restore the normal macOS scheduler for this session."
        case .boost:
            return "Boost — Full plus the highest QoS tiers for this session. A hint, not a P-core pin."
        case .auto:
            return "Auto — Full while \(source ?? "the app that launched it") is frontmost, Eco otherwise."
        }
    }

    private func agentScopeLabel(_ target: AgentRuleTarget, harness: AgentHarness) -> String {
        switch target {
        case .session: return "This session"
        case .project: return "This project"
        case .harness: return "All \(harness.displayName)"
        }
    }

    private func defaultRuleButton(row: Row, bundleId: String) -> some View {
        let selected = row.rule == nil
        return Button {
            Task { await state.removeRule(bundleId: bundleId, pids: []) }
        } label: {
            Text("Default")
                .font(Theme.label(9, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color(hex: 0x1A1206) : Theme.muted)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background { LiquidChoiceBackground(selected: selected) }
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(state.busy.contains("rules"))
        .help("Default — no preference. Remove the rule and let macOS schedule the app normally.")
        .accessibilityLabel("Set Default for \(row.name)")
    }

    /// "via zsh · Orca Agents" for a binary started by a shell inside an app;
    /// "via launchd" for a daemon. The immediate parent is the part the user
    /// recognises, the app is the part that tells them where to look.
    private func originSummary(_ row: Row) -> String {
        guard let first = row.origins.first else { return "" }
        let extra = row.origins.count > 1 ? " +\(row.origins.count - 1)" : ""
        if let parent = first.chain.first, parent != first.name {
            return "via \(parent) · \(first.name)\(extra)"
        }
        return "via \(first.name)\(extra)"
    }

    /// Agent rows have no bundle id. Their identity is the project and the
    /// app that launched them; at wide widths those are their own columns, so
    /// the subtitle keeps the pid facts instead of repeating them.
    private func rowSubtitle(_ row: Row) -> String {
        if let agent = row.agent {
            if showsAgentColumns {
                return "pid \(agent.rootPid) · \(agent.pids.count) procs"
            }
            let project = row.project?.isEmpty == false ? row.project! : "no project"
            return "\(project) · via \(row.source ?? "launchd")"
        }
        if let bundleId = row.bundleId { return bundleId }
        return row.kind == "bin" ? originSummary(row) : ""
    }

    private func rowSubtitleHelp(_ row: Row) -> String {
        if let agent = row.agent {
            let project = agent.projectPath.isEmpty ? "no working directory" : agent.projectPath
            return "\(project)\nLaunched by \(row.source ?? "launchd")\nRoot pid \(agent.rootPid)"
        }
        if row.kind == "bin" { return originDetail(row) }
        return row.bundleId ?? ""
    }

    private func originDetail(_ row: Row) -> String {
        row.origins.map { origin in
            let chain = origin.chain.joined(separator: " ← ")
            return "\(origin.name) ×\(origin.count)" + (chain.isEmpty ? "" : "\n\(chain)")
        }.joined(separator: "\n\n")
    }


}

/// Quick toggles for the Workload tab. The full Settings tab still owns the
/// licence, helper and startup; these are the switches that change what the
/// workload table does, kept next to the data instead of below it.
struct WorkloadSettingsPanel: View {
    @EnvironmentObject private var state: AppState
    @State private var confirmAgentOff = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Workload settings")
                    .font(Theme.label(13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Spacer()
                Text("Thermal \(state.thermalLevel.rawValue.capitalized)")
                    .font(Theme.label(9, weight: .semibold))
                    .foregroundStyle(state.thermalLevel.isHot ? Theme.orange : Theme.teal)
            }

            toggle(
                title: "Thermal guard",
                detail: "At serious or critical thermal state, up to three background apps burning ≥8% CPU are slowed to Eco and restored when the Mac cools.",
                isOn: Binding(
                    get: { state.config.thermalGuard },
                    set: { state.setThermalGuard($0) }
                )
            )

            Divider().overlay(Theme.border)

            frostSettings

            Divider().overlay(Theme.border)

            toggle(
                title: "Agent-native rules",
                detail: "Show agent sessions as rows in this table, with Project and Source columns and the same Eco/Full/Boost/Auto controls as apps.",
                isOn: Binding(
                    get: { state.config.agentNativeRules },
                    set: { enabled in
                        if enabled {
                            state.setAgentNativeRules(true)
                        } else {
                            confirmAgentOff = true
                        }
                    }
                )
            )

            Text("Backpack Mode's automatic pause is experimental and off by default. Manual Freeze is separate and unchanged.")
                .font(Theme.label(9))
                .foregroundStyle(Theme.orange.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)

            Text("More in Settings: licence, helper, startup, Nuclear and window behaviour.")
                .font(Theme.label(9))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(width: 360)
        .liquidGlassPanel(cornerRadius: 18, tint: Theme.background)
        .preferredColorScheme(.dark)
        .confirmationDialog(
            "Turn off Agent-native rules?",
            isPresented: $confirmAgentOff,
            titleVisibility: .visible
        ) {
            Button("Turn Off and Restore Defaults", role: .destructive) {
                state.setAgentNativeRules(false)
                confirmAgentOff = false
            }
            Button("Cancel", role: .cancel) { confirmAgentOff = false }
        } message: {
            Text("Every agent session returns to the normal macOS scheduler immediately. Saved project and harness rules stay on disk for next time.")
        }
    }

    private var frostSettings: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Frost overlay")
                .font(Theme.label(12, weight: .medium))
                .foregroundStyle(Theme.text)

            Text("A visual layer over apps that are frozen. Freezing itself always stops the app — the overlay only shows which ones are paused.")
                .font(Theme.label(10))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)

            LiquidSegmentedControl(
                options: FrostEffect.allCases,
                selection: Binding(
                    get: { state.config.frostEffect },
                    set: { state.setFrostEffect($0) }
                ),
                title: { $0.title },
                compact: true
            )

            Text(state.config.frostEffect.detail)
                .font(Theme.label(10))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)

            if state.config.frostEffect != .off {
                Divider().overlay(Theme.border)
                VStack(alignment: .leading, spacing: 4) {
                    Text("WHERE THE ICE SHOWS")
                        .font(Theme.label(8, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                    LiquidSegmentedControl(
                        options: FrostVisibility.allCases,
                        selection: Binding(
                            get: { state.config.frostVisibility },
                            set: { state.setFrostVisibility($0) }
                        ),
                        title: { $0.title },
                        compact: true
                    )
                    Text(state.config.frostVisibility.detail)
                        .font(Theme.label(10))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("WHEN YOU UNFREEZE")
                        .font(Theme.label(8, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                    LiquidSegmentedControl(
                        options: FrostAnimation.allCases,
                        selection: Binding(
                            get: { state.config.frostAnimation },
                            set: { state.setFrostAnimation($0) }
                        ),
                        title: { $0.title },
                        compact: true
                    )
                    Text(state.config.frostAnimation.detail)
                        .font(Theme.label(10))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("A frozen app cannot be minimised or reopened until it is unfrozen. If its window is minimised, use the frozen list on the MacClosedAwake Dock icon, or Unfreeze here.")
                    .font(Theme.label(9))
                    .foregroundStyle(Theme.orange.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func toggle(
        title: String,
        detail: String,
        isOn: Binding<Bool>
    ) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 3) {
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
    }
}
