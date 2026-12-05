import SwiftUI

/// Memory, heat and core assignment answer one question — what is this Mac
/// doing, and where is it running — so they share one sidebar entry. The
/// process table and the per-app rule list stay separate views because each
/// one is dense on its own; the switch is part of the tab, not the sidebar.
struct WorkloadTab: View {
    @EnvironmentObject private var state: AppState
    @State private var mode: Mode = .processes

    private enum Mode: String, CaseIterable, Identifiable {
        case processes = "Processes"
        case core = "Core rules"

        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("View", selection: $mode) {
                    ForEach(Mode.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 240)

                Text(
                    mode == .processes
                        ? "Memory, CPU and freeze controls"
                        : "Efficiency cores, performance cores and Auto"
                )
                .font(Theme.label(10))
                .foregroundStyle(Theme.muted)
                .lineLimit(1)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(Theme.surface)

            Rectangle()
                .fill(Theme.border)
                .frame(height: 1)

            switch mode {
            case .processes:
                MemoryTab()
            case .core:
                CoreTab()
            }
        }
    }
}
