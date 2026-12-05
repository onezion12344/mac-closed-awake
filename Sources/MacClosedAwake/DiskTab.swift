import MCACore
import SwiftUI

struct DiskTab: View {
    @EnvironmentObject private var state: AppState
    @State private var confirming: String?
    @State private var confirmPurge = false

    private var disk: DiskUsage? { state.memory?.system.disk }
    private var ramGB: Double {
        Double(state.memory?.system.totalRAMMB ?? 0) / 1024
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                usage
                warning
                if !state.isPro {
                    ProGateCard(
                        feature: "Disk cleanup",
                        detail: "Scanning stays free. Deleting rebuildable caches and purging the disk buffer need Pro; chat history, models and app profiles are never touched either way."
                    )
                }
                HStack {
                    SectionTitle(text: "Cleanup candidates")
                    Spacer()
                    Button {
                        Task { await state.refreshDisk() }
                    } label: {
                        Label("Rescan", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(state.scanningDisk)
                }
                rows
                purgeCard
                Text("Only rebuildable caches are deleted by this app. Chat history, models, VM disks and app profiles stay read-only: the Finder button opens them so you can decide yourself.")
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
        }
        .alert("Purge disk buffer cache?", isPresented: $confirmPurge) {
            Button("Purge", role: .destructive) {
                Task { await state.purgeCaches() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("macOS asks for an administrator password once. purge empties the disk buffer cache; it does not touch anonymous memory or swap, and it does not make apps use less RAM.")
        }
    }

    @ViewBuilder
    private var usage: some View {
        Card {
            if let disk {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Disk")
                            .font(Theme.label(12, weight: .semibold))
                            .foregroundStyle(Theme.text)
                        Spacer()
                        Text("\(String(format: "%.0f", disk.freeGB)) GB free of \(String(format: "%.0f", disk.totalGB)) GB")
                            .font(Theme.label(10))
                            .foregroundStyle(Theme.muted)
                    }
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.surface)
                            Capsule()
                                .fill(disk.usedPct >= 90 ? AnyShapeStyle(Theme.orange) : AnyShapeStyle(Theme.accent))
                                .frame(width: max(4, proxy.size.width * Double(disk.usedPct) / 100))
                        }
                    }
                    .frame(height: 8)
                    Text("\(disk.usedPct)% used")
                        .font(Theme.label(9))
                        .foregroundStyle(Theme.muted)
                }
            } else {
                Text("Waiting for the first system sample…")
                    .font(Theme.label(12))
                    .foregroundStyle(Theme.muted)
            }
        }
    }

    @ViewBuilder
    private var warning: some View {
        if let disk, ramGB > 0, disk.freeGB < ramGB * 0.8 {
            BannerView(
                text: "Free space is below 80% of installed RAM. A hibernation image may not fit; free some space before a long lid-closed session.",
                tone: .warning
            )
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            if state.diskItems.isEmpty {
                Text(state.scanningDisk ? "Scanning…" : "No candidates found.")
                    .font(Theme.label(12))
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
            }
            ForEach(state.diskItems) { item in
                Divider().overlay(Theme.border)
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name)
                            .font(Theme.label(12, weight: .medium))
                            .foregroundStyle(Theme.text)
                        Text(item.path)
                            .font(Theme.label(9))
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Text(item.size)
                        .font(Theme.number(11))
                        .foregroundStyle(Theme.text)
                        .frame(width: 76, alignment: .trailing)

                    Button {
                        state.openInFinder(item.path)
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .help("Show in Finder")
                    .accessibilityLabel("Show \(item.name) in Finder")

                    if item.cleanable {
                        if confirming == item.id {
                            HStack(spacing: 4) {
                                Button("Confirm") {
                                    confirming = nil
                                    Task { await state.deleteCache(id: item.id) }
                                }
                                .buttonStyle(SecondaryButtonStyle())
                                .disabled(!state.isPro)
                                Button {
                                    confirming = nil
                                } label: {
                                    Image(systemName: "xmark")
                                }
                                .buttonStyle(SecondaryButtonStyle())
                            }
                        } else {
                            Button("Delete") {
                                confirming = item.id
                            }
                            .buttonStyle(SecondaryButtonStyle())
                            .disabled(state.scanningDisk || !state.isPro)
                            .help(state.isPro ? "Delete this rebuildable cache." : "Disk cleanup is part of Pro.")
                        }
                    } else {
                        Text("open only")
                            .font(Theme.label(9))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 76)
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

    private var purgeCard: some View {
        Card {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Purge disk buffer cache")
                        .font(Theme.label(12, weight: .medium))
                        .foregroundStyle(Theme.text)
                    Text("Runs /usr/sbin/purge with one administrator prompt. It does not free app memory; macOS has no API for that.")
                        .font(Theme.label(10))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Purge…") { confirmPurge = true }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(!state.isPro)
                    .help(state.isPro ? "Purge the disk buffer cache." : "Purging is part of Pro.")
            }
        }
    }
}
