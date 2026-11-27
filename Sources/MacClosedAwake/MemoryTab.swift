import MCACore
import SwiftUI

struct MemoryTab: View {
    @EnvironmentObject private var state: AppState
    @State private var sort: SortMode = .memory
    @State private var query = ""
    @State private var pendingFreeze: SampledApp?
    @State private var tableWidth: CGFloat = 0

    private enum SortMode: String, CaseIterable {
        case memory = "By memory"
        case cpu = "By CPU"
    }

    private struct TableWidthKey: PreferenceKey {
        static var defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
            value = max(value, nextValue())
        }
    }

    /// At the 640 pt window minimum the content column is only ~395 pt wide.
    /// The process count is a nice-to-have; the app name is not, so the column
    /// is dropped before the name is allowed to collapse.
    private var showsProcessCount: Bool { tableWidth >= 450 }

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
                Text("Freezing stops CPU immediately by sending SIGSTOP. It does not free RAM — the pages stay allocated and only go cold. Frozen apps are shown from kernel state and thawed automatically on quit.")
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
                Button("Thaw All") {
                    Task { await state.thawAll() }
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(state.frozenNames.isEmpty || state.busy.contains("memory"))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(Theme.surface)
            .overlay(Rectangle().fill(Theme.border).frame(height: 1), alignment: .top)
        }
        .alert(
            "Freeze \(pendingFreeze?.name ?? "app")?",
            isPresented: Binding(
                get: { pendingFreeze != nil },
                set: { if !$0 { pendingFreeze = nil } }
            ),
            presenting: pendingFreeze
        ) { app in
            Button("Freeze", role: .destructive) {
                pendingFreeze = nil
                Task { await state.freeze(app) }
            }
            Button("Cancel", role: .cancel) { pendingFreeze = nil }
        } message: { app in
            Text("Every process in \(app.name) gets SIGSTOP. An app that holds a shared resource can wedge while frozen — you can always thaw it here. Partial freezing is never attempted.")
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
                Text("Memory").frame(width: 80, alignment: .trailing)
                Text("CPU").frame(width: 56, alignment: .trailing)
                if showsProcessCount {
                    Text("Procs").frame(width: 42, alignment: .trailing)
                }
                Text("Core").frame(width: 50, alignment: .trailing)
                Text("").frame(width: 70)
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
                    .frame(width: 80, alignment: .trailing)

                    Text(String(format: "%.1f%%", app.cpu))
                        .font(Theme.number(11))
                        .foregroundStyle(app.cpu >= 50 ? Theme.orange : Theme.text)
                        .frame(width: 56, alignment: .trailing)

                    if showsProcessCount {
                        Text("\(app.processCount)")
                            .font(Theme.number(11))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 42, alignment: .trailing)
                    }

                    Text(app.core)
                        .font(Theme.label(10, weight: .medium))
                        .foregroundStyle(app.core == "eco" ? Theme.teal : Theme.muted)
                        .frame(width: 50, alignment: .trailing)

                    Button(app.frozen ? "Thaw" : "Freeze") {
                        if app.frozen {
                            Task { await state.thaw(name: app.name) }
                        } else {
                            pendingFreeze = app
                        }
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .frame(width: 70)
                    .disabled(
                        state.busy.contains("memory")
                            || (!app.frozen && !Sampler.isPauseable(app.name))
                    )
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
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: TableWidthKey.self, value: proxy.size.width)
            }
        )
        .onPreferenceChange(TableWidthKey.self) { tableWidth = $0 }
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
