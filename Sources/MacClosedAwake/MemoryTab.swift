import MCACore
import SwiftUI

struct MemoryTab: View {
    @EnvironmentObject private var state: AppState
    @State private var sort: SortMode = .memory
    @State private var query = ""
    @State private var pendingAction: PendingAction?
    @State private var tableWidth: CGFloat = 0

    private enum SortMode: String, CaseIterable {
        case memory = "By memory"
        case cpu = "By CPU"
    }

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

    /// At the 640 pt window minimum the content column is only ~395 pt wide.
    /// The process count and core badge are nice-to-haves; the app name and the
    /// Freeze/Kill actions are not, so those columns drop first.
    private var showsProcessCount: Bool { tableWidth >= 450 }
    private var showsCore: Bool { tableWidth >= 450 }

    /// Any row that is stopped, recorded or not. Thaw All must cover a partial
    /// group whose record was lost; otherwise the row offers no way back.
    private var hasStoppedRows: Bool {
        (state.memory?.apps.contains { $0.frozen || $0.partial }) == true
    }

    private var apps: [SampledApp] {
        guard let snapshot = state.memory else { return [] }
        let filtered = query.isEmpty
            ? snapshot.apps
            : snapshot.apps.filter { $0.name.localizedCaseInsensitiveContains(query) }
        return filtered.sorted {
            sort == .memory ? $0.memMB > $1.memMB : $0.cpu > $1.cpu
        }
    }

    private var coresBusy: Double {
        (state.memory?.apps.reduce(0) { $0 + $1.cpu } ?? 0) / 100
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                summary
                diskStrip
                controls
                if let snapshot = state.memory, !snapshot.cpuExact {
                    Text("CPU figures are lifetime averages until the second sample lands; they are labelled rather than passed off as live.")
                        .font(Theme.label(10))
                        .foregroundStyle(Theme.muted)
                }
                rows
                thermalCard
                Text("Freezing sends SIGSTOP to the app and every child process it spawned — a terminal session's shells and agents included — so CPU stops immediately. It does not free RAM: the pages stay allocated and only go cold. Thaw resumes the whole tree, and frozen apps are thawed automatically on quit. Kill is gentler than Activity Monitor's force quit: SIGTERM first, SIGKILL only after two seconds.")
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Text("\(apps.count) apps · \(String(format: "%.1f", coresBusy)) cores busy")
                    .font(Theme.label(11))
                    .foregroundStyle(Theme.muted)
                Spacer()
                Button(state.frozenNames.isEmpty ? "Thaw All" : "Thaw All (\(state.frozenNames.count))") {
                    Task { await state.thawAll() }
                }
                .buttonStyle(SecondaryButtonStyle())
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
                Text("Every process in \(app.name) — including child processes such as shells and helpers — gets SIGSTOP. An app that holds a shared resource can wedge while frozen; Thaw resumes the whole tree.")
            case .kill(let app):
                Text("Sends SIGTERM first so \(app.name) can quit cleanly, then SIGKILLs anything still running after two seconds. Unsaved work can be lost.")
            }
        }
    }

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

    private var controls: some View {
        HStack(spacing: 10) {
            Picker("Sort", selection: $sort) {
                ForEach(SortMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 220)

            TextField("Search apps", text: $query)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 220)

            Spacer()

            Button {
                Task { await state.refreshMemory() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(SecondaryButtonStyle())
            .help("Refresh sample")
            .accessibilityLabel("Refresh memory sample")
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            HStack {
                Text("App").frame(maxWidth: .infinity, alignment: .leading)
                Text("Memory").frame(width: 74, alignment: .trailing)
                Text("CPU").frame(width: 50, alignment: .trailing)
                if showsProcessCount {
                    Text("Procs").frame(width: 38, alignment: .trailing)
                }
                if showsCore {
                    Text("Core").frame(width: 42, alignment: .trailing)
                }
                Text("").frame(width: 110)
            }
            .font(Theme.label(10, weight: .semibold))
            .foregroundStyle(Theme.muted)
            .padding(.vertical, 6)

            if apps.isEmpty {
                Text(state.memory == nil ? "Sampling…" : "No matching apps.")
                    .font(Theme.label(12))
                    .foregroundStyle(Theme.muted)
                    .padding(.vertical, 18)
                    .frame(maxWidth: .infinity)
            }

            ForEach(apps) { app in
                Divider().overlay(Theme.border)
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(app.name)
                                .font(Theme.label(12, weight: .medium))
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                                .layoutPriority(1)
                            Text(app.kind)
                                .font(Theme.label(9))
                                .foregroundStyle(Theme.muted)
                                .lineLimit(1)
                            if app.kind == "bin", !app.origins.isEmpty {
                                Text(originSummary(app))
                                    .font(Theme.label(9))
                                    .foregroundStyle(Theme.muted)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .help(originDetail(app))
                            }
                            if app.frozen {
                                Text("FROZEN")
                                    .font(Theme.label(8, weight: .bold))
                                    .foregroundStyle(Theme.gold)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Theme.gold.opacity(0.15))
                                    .clipShape(Capsule())
                            }
                            if app.partial {
                                Text("partial stop")
                                    .font(Theme.label(8, weight: .medium))
                                    .foregroundStyle(Theme.orange)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .trailing, spacing: 1) {
                        Text(Format.megabytes(app.memMB))
                            .font(Theme.number(11))
                            .foregroundStyle(Theme.text)
                        Text(String(format: "%.1f%%", app.memPercent))
                            .font(Theme.label(9))
                            .foregroundStyle(Theme.muted)
                    }
                    .frame(width: 74, alignment: .trailing)

                    Text(String(format: "%.1f%%", app.cpu))
                        .font(Theme.number(11))
                        .foregroundStyle(app.cpu >= 50 ? Theme.orange : Theme.text)
                        .frame(width: 50, alignment: .trailing)

                    if showsProcessCount {
                        Text("\(app.processCount)")
                            .font(Theme.number(11))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 38, alignment: .trailing)
                    }

                    if showsCore {
                        Text(app.core)
                            .font(Theme.label(10, weight: .medium))
                            .foregroundStyle(app.core == "eco" ? Theme.teal : Theme.muted)
                            .frame(width: 42, alignment: .trailing)
                    }

                    // A partial stop is still stopped: the primary action
                    // must resume it. Offering "Freeze" here is how a stuck
                    // terminal row had no way back.
                    let stopped = app.frozen || app.partial
                    HStack(spacing: 4) {
                        Button(stopped ? "Thaw" : "Freeze") {
                            if stopped {
                                Task { await state.thaw(name: app.name) }
                            } else {
                                pendingAction = .freeze(app)
                            }
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .frame(width: 62)
                        .disabled(
                            state.busy.contains("memory")
                                || (!stopped && !Sampler.isPauseable(app.name))
                        )

                        Button("Kill") {
                            pendingAction = .kill(app)
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .frame(width: 44)
                        .disabled(
                            state.busy.contains("memory")
                                || !Sampler.isPauseable(app.name)
                        )
                    }
                    .frame(width: 110)
                }
                .padding(.vertical, 6)
                .contextMenu {
                    if app.partial {
                        Button("Finish freeze") { pendingAction = .freeze(app) }
                    }
                    if app.frozen || app.partial {
                        Button("Thaw") { Task { await state.thaw(name: app.name) } }
                    }
                    Button("Kill…") { pendingAction = .kill(app) }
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

    /// "via zsh · Orca Agents" for a binary started by a shell inside an app;
    /// "via launchd" for a daemon. The immediate parent is the part the user
    /// recognises, the app is the part that tells them where to look.
    private func originSummary(_ app: SampledApp) -> String {
        guard let first = app.origins.first else { return "" }
        let extra = app.origins.count > 1 ? " +\(app.origins.count - 1)" : ""
        if let parent = first.chain.first, parent != first.name {
            return "via \(parent) · \(first.name)\(extra)"
        }
        return "via \(first.name)\(extra)"
    }

    private func originDetail(_ app: SampledApp) -> String {
        app.origins.map { origin in
            let chain = origin.chain.joined(separator: " ← ")
            return "\(origin.name) ×\(origin.count)" + (chain.isEmpty ? "" : "\n\(chain)")
        }.joined(separator: "\n\n")
    }

    private var thermalCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Thermal guard")
                            .font(Theme.label(12, weight: .medium))
                            .foregroundStyle(Theme.text)
                        Text("At serious or critical thermal state, up to three background apps burning ≥8% CPU are slowed to Eco and restored when the Mac cools.")
                            .font(Theme.label(10))
                            .foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { state.config.thermalGuard },
                        set: { state.setThermalGuard($0) }
                    ))
                    .toggleStyle(.switch)
                    .tint(Theme.teal)
                    .labelsHidden()
                }
                HStack(spacing: 8) {
                    Text("Thermal state")
                        .font(Theme.label(10))
                        .foregroundStyle(Theme.muted)
                    Text(state.thermalLevel.rawValue.capitalized)
                        .font(Theme.label(10, weight: .semibold))
                        .foregroundStyle(state.thermalLevel.isHot ? Theme.orange : Theme.teal)
                }
            }
        }
    }
}
