import MCACore
import SwiftUI

struct SleepBlockersTab: View {
    @EnvironmentObject private var state: AppState
    @State private var pending: SleepAssertion?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("\(state.assertions.count) active assertion\(state.assertions.count == 1 ? "" : "s")")
                        .font(Theme.label(12, weight: .medium))
                        .foregroundStyle(Theme.text)
                    Spacer()
                    Button {
                        Task { await state.refreshAssertions() }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }

                table

                if let updated = state.assertionsUpdated {
                    Text("Updated \(updated.formatted(date: .omitted, time: .standard))")
                        .font(Theme.label(9))
                        .foregroundStyle(Theme.muted)
                }

                Text("An assertion belongs to the process that took it. macOS offers no API to release someone else's assertion, so this list is strictly read-only except for asking the holder to stop. System daemons are labelled and never actioned.")
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
        }
        .alert(
            pending.map { state.action(for: $0) == .stop ? "Stop caffeinate?" : "Quit \($0.name)?" } ?? "Stop blocker?",
            isPresented: Binding(
                get: { pending != nil },
                set: { if !$0 { pending = nil } }
            ),
            presenting: pending
        ) { row in
            Button(state.action(for: row) == .stop ? "Stop" : "Quit", role: .destructive) {
                pending = nil
                Task { await state.stopBlocker(row) }
            }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: { row in
            Text(
                state.action(for: row) == .stop
                    ? "Sends SIGTERM to caffeinate. It cannot refuse, but any process that relied on it may let the Mac sleep."
                    : "Asks \(row.name) to quit gracefully. Unsaved work may prompt inside that app. If it does not quit, its assertion stays listed."
            )
        }
    }

    private var table: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Process").frame(maxWidth: .infinity, alignment: .leading)
                Text("Held").frame(width: 74, alignment: .trailing)
                Text("").frame(width: 60)
            }
            .font(Theme.label(10, weight: .semibold))
            .foregroundStyle(Theme.muted)
            .padding(.vertical, 6)

            if state.assertions.isEmpty {
                Text("No process is blocking sleep.")
                    .font(Theme.label(12))
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
            }

            ForEach(state.assertions) { row in
                Divider().overlay(Theme.border)
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(row.name)
                                .font(Theme.label(12, weight: .medium))
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                            Text("pid \(row.pid)")
                                .font(Theme.number(9))
                                .foregroundStyle(Theme.muted)
                        }
                        Text("\(row.kind) — \(row.reason)")
                            .font(Theme.label(9))
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Text(row.held)
                        .font(Theme.number(10))
                        .foregroundStyle(Theme.text)
                        .frame(width: 74, alignment: .trailing)

                    switch state.action(for: row) {
                    case .stop:
                        Button("Stop") { pending = row }
                            .buttonStyle(SecondaryButtonStyle())
                            .frame(width: 60)
                    case .quit:
                        Button("Quit") { pending = row }
                            .buttonStyle(SecondaryButtonStyle())
                            .frame(width: 60)
                    case .system:
                        Text("system")
                            .font(Theme.label(9))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 60)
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
}
