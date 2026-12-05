import AppKit
import MCACore
import SwiftUI

struct FocusTab: View {
    @EnvironmentObject private var state: AppState
    @State private var query = ""
    @State private var pendingVault: AppRow?

    private struct AppRow: Identifiable {
        let bundleId: String
        let name: String
        let path: String
        let running: Bool
        let mode: FocusAppMode
        let canVault: Bool

        var id: String { bundleId }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let warning = state.focusState.loadWarning {
                    BannerView(text: warning, tone: .warning)
                }
                if let error = state.focusState.lastError {
                    BannerView(text: error, tone: .error)
                        .onTapGesture { state.clearFocusError() }
                }
                if !state.isPro {
                    ProGateCard(
                        feature: "Focus Shield",
                        detail: "Free keeps lid-close keep-awake, timers, Forever and five manual Eco/Full rules. Hide, Block, Vault and focus sessions are Pro. Turning a rule off always works."
                    )
                }
                sessionCard
                Text("Hide sends an app away with no challenge. Block adds the math / wait / typing challenge. Vault moves only the .app bundle — your documents, settings and app data stay where they are.")
                    .font(Theme.label(9))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                appList
                if !state.focusState.vaultEntries.isEmpty {
                    vaultCard
                }
                optionsCard
            }
            .padding(20)
        }
        .safeAreaInset(edge: .bottom) { footer }
        .confirmationDialog(
            "Vault \(pendingVault?.name ?? "this app")?",
            isPresented: Binding(
                get: { pendingVault != nil },
                set: { if !$0 { pendingVault = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingVault
        ) { row in
            Button("Vault \(row.name)", role: .destructive) {
                state.setFocusMode(
                    .vault,
                    bundleId: row.bundleId,
                    name: row.name,
                    path: row.path
                )
                pendingVault = nil
            }
            Button("Cancel", role: .cancel) { pendingVault = nil }
        } message: { row in
            Text("MacClosedAwake quits \(row.name), moves only the app bundle into the vault and unregisters it from Launch Services. Your documents, settings and app data stay where they are. Restoring requires the challenge.")
        }
    }

    // MARK: - Rows

    private var rows: [AppRow] {
        let focus = state.focusState
        var byId: [String: AppRow] = [:]

        for app in state.installedFocusApps {
            guard !focus.vaultedBundleIds.contains(app.bundleId) else { continue }
            byId[app.bundleId] = AppRow(
                bundleId: app.bundleId,
                name: app.name,
                path: app.path,
                running: state.runningApps.contains { $0.bundleId == app.bundleId },
                mode: focus.hiddenBundleIds.contains(app.bundleId)
                    ? .hide
                    : (focus.blockedBundleIds.contains(app.bundleId) ? .block : .off),
                canVault: state.focusVaultEligibility[app.bundleId] == .eligible
            )
        }

        for app in state.runningApps where byId[app.bundleId] == nil {
            guard !focus.vaultedBundleIds.contains(app.bundleId) else { continue }
            byId[app.bundleId] = AppRow(
                bundleId: app.bundleId,
                name: app.name,
                path: app.bundlePath,
                running: true,
                mode: focus.hiddenBundleIds.contains(app.bundleId)
                    ? .hide
                    : (focus.blockedBundleIds.contains(app.bundleId) ? .block : .off),
                canVault: state.focusCanVault(bundleId: app.bundleId, path: app.bundlePath)
            )
        }

        // A configured id whose bundle is gone still gets a row, so the user
        // can turn the rule off instead of being stuck with an invisible entry.
        for bundleId in focus.blockedBundleIds.union(focus.hiddenBundleIds)
        where byId[bundleId] == nil && !focus.vaultedBundleIds.contains(bundleId) {
            byId[bundleId] = AppRow(
                bundleId: bundleId,
                name: bundleId,
                path: "",
                running: false,
                mode: focus.hiddenBundleIds.contains(bundleId) ? .hide : .block,
                canVault: false
            )
        }

        var result = Array(byId.values)
        // This app can neither block nor vault itself.
        if let ownBundleId = Bundle.main.bundleIdentifier {
            result = result.filter { $0.bundleId != ownBundleId }
        }
        if !query.isEmpty {
            result = result.filter {
                $0.name.localizedCaseInsensitiveContains(query)
                    || $0.bundleId.localizedCaseInsensitiveContains(query)
            }
        }
        return result.sorted {
            let leftConfigured = $0.mode != .off
            let rightConfigured = $1.mode != .off
            if leftConfigured != rightConfigured { return leftConfigured }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    // MARK: - Session

    private var sessionCard: some View {
        Card {
            TimelineView(.periodic(from: Date(), by: 1)) { context in
                sessionContent(now: context.date)
            }
        }
    }

    @ViewBuilder
    private func sessionContent(now: Date) -> some View {
        let snapshot = state.focusState
        let active = snapshot.isActive && (snapshot.sessionEnd.map { now < $0 } ?? true)

        let blockedCount = snapshot.blockedBundleIds.count
        let hiddenCount = snapshot.hiddenBundleIds.count
        let managed = blockedCount + hiddenCount
        // Blocking no longer needs a session, so "Not running" next to a
        // non-empty rule list read as "the shield is off". Say what is on.
        let armed = active || managed > 0
        let status: String = {
            if active { return "Focus active" }
            if blockedCount > 0, hiddenCount > 0 {
                return "Blocking \(blockedCount) · hiding \(hiddenCount)"
            }
            if blockedCount > 0 {
                return "Blocking \(blockedCount) \(blockedCount == 1 ? "app" : "apps")"
            }
            if hiddenCount > 0 {
                return "Hiding \(hiddenCount) \(hiddenCount == 1 ? "app" : "apps")"
            }
            return "Not running"
        }()

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                SectionTitle(text: "Session")
                Spacer()
                StatusDot(active: armed)
                Text(status)
                    .font(Theme.label(11, weight: .semibold))
                    .foregroundStyle(armed ? Theme.teal : Theme.muted)
            }

            if active {
                Text(remainingText(now: now, end: snapshot.sessionEnd))
                    .font(Theme.number(22))
                    .foregroundStyle(Theme.text)
                Text("\(blockedCount) blocked · \(hiddenCount) hidden · \(snapshot.vaultEntries.count) vaulted. Blocked apps ask for a challenge; hidden apps just disappear. The session is only a timer.")
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Stop Session") { state.stopFocusSession() }
                    .buttonStyle(SecondaryButtonStyle())
                    .help("Stops the timer. Blocked apps stay blocked.")
            } else {
                if snapshot.isActive, let end = snapshot.sessionEnd, now >= end {
                    Text("The timed session has ended.")
                        .font(Theme.label(10, weight: .medium))
                        .foregroundStyle(Theme.orange)
                }
                Text("Hidden apps disappear whenever they open; blocked apps ask for a challenge. Start a session only if you also want a focus timer; quitting MacClosedAwake keeps the rules.")
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if blockedCount == 0, hiddenCount == 0 {
                    Text("No apps are managed yet. Press Hide or Block on an app below; Hide needs no challenge.")
                        .font(Theme.label(10, weight: .medium))
                        .foregroundStyle(Theme.teal)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    ForEach([25, 50, 90], id: \.self) { minutes in
                        Button("\(minutes) min") {
                            state.startFocusSession(minutes: minutes)
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(!state.isPro)
                    }
                    Button("Until stopped") {
                        state.startFocusSession(minutes: nil)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!state.isPro)
                }
            }
        }
    }

    private func remainingText(now: Date, end: Date?) -> String {
        guard let end else { return "Until you stop it" }
        let seconds = max(0, Int(end.timeIntervalSince(now).rounded(.up)))
        return "\(Format.clock(seconds)) left"
    }

    // MARK: - App list

    private var appList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                TextField("Search apps or bundle IDs", text: $query)
                    .textFieldStyle(.roundedBorder)
                Button {
                    state.refreshRunningApps()
                    Task { await state.refreshFocusApps(force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(SecondaryButtonStyle())
                .help("Rescan installed apps")
                .accessibilityLabel("Rescan installed apps")
            }

            if state.installedFocusApps.isEmpty {
                Text("Scanning installed apps…")
                    .font(Theme.label(11))
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text("App").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Status").frame(width: 56, alignment: .center)
                    Text("Mode").frame(width: 200, alignment: .trailing)
                }
                .font(Theme.label(10, weight: .semibold))
                .foregroundStyle(Theme.muted)
                .padding(.vertical, 6)

                if rows.isEmpty, !state.installedFocusApps.isEmpty {
                    Text("No apps match.")
                        .font(Theme.label(12))
                        .foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                }

                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        // An explicit hairline keeps every separator
                        // horizontal; a Divider inside a lazy stack can be
                        // stretched by a row whose content wrapped.
                        Rectangle()
                            .fill(Theme.border)
                            .frame(height: 1)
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
        }
    }

    private func rowView(_ row: AppRow) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                if row.path.isEmpty {
                    Image(systemName: "app.dashed")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 18, height: 18)
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: row.path))
                        .resizable()
                        .frame(width: 18, height: 18)
                }
                VStack(alignment: .leading, spacing: 1) {
                    // The system/Block-only distinction already lives in the
                    // Mode column. A second tag here was compressed to zero
                    // width at the 640 pt minimum and wrapped vertically.
                    Text(row.name)
                        .font(Theme.label(12, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                    Text(row.bundleId)
                        .font(Theme.label(9))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(row.running ? "running" : "—")
                .font(Theme.label(9))
                .foregroundStyle(row.running ? Theme.teal : Theme.muted)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(width: 56)

            modeControl(row)
                .frame(width: 200, alignment: .trailing)
        }
        .padding(.vertical, 6)
        // Every label above is single-line, so this pins one row height
        // regardless of name length or eligibility.
        .frame(minHeight: 38)
    }

    private func modeControl(_ row: AppRow) -> some View {
        HStack(spacing: 4) {
            segment(
                "Off",
                label: "Turn off blocking for \(row.name)",
                help: "Stop blocking \(row.name)",
                selected: row.mode == .off,
                requiresPro: false
            ) {
                state.setFocusMode(
                    .off,
                    bundleId: row.bundleId,
                    name: row.name,
                    path: row.path
                )
            }
            segment(
                "Hide",
                label: "Hide \(row.name) without a challenge",
                help: "Send \(row.name) away whenever it opens; no challenge",
                selected: row.mode == .hide
            ) {
                state.setFocusMode(
                    .hide,
                    bundleId: row.bundleId,
                    name: row.name,
                    path: row.path
                )
            }
            segment(
                "Block",
                label: "Block \(row.name)",
                help: "Hide \(row.name) whenever it opens",
                selected: row.mode == .block
            ) {
                state.setFocusMode(
                    .block,
                    bundleId: row.bundleId,
                    name: row.name,
                    path: row.path
                )
            }
            if row.canVault {
                if state.focusState.vaultUnavailable {
                    Text("Vault unavailable")
                        .font(Theme.label(9))
                        .foregroundStyle(Theme.orange)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 6)
                } else {
                    segment(
                        "Vault",
                        label: "Vault \(row.name)",
                        help: "Move only the .app bundle; your documents and settings stay",
                        selected: false
                    ) {
                        pendingVault = row
                    }
                }
            } else {
                Text("Block only")
                    .font(Theme.label(9))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 6)
            }
        }
    }

    private func segment(
        _ title: String,
        label: String,
        help: String,
        selected: Bool,
        requiresPro: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(Theme.label(9, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color(hex: 0x1A1206) : Theme.muted)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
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
        .help(help)
        .accessibilityLabel(label)
        .disabled(state.focusState.busy || (requiresPro && !state.isPro))
    }

    // MARK: - Vault

    private var vaultCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle(text: "Vault")
                ForEach(state.focusState.vaultEntries, id: \.bundleId) { entry in
                    HStack(spacing: 8) {
                        Image(systemName: "archivebox.fill")
                            .foregroundStyle(Theme.gold)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.name)
                                .font(Theme.label(12, weight: .medium))
                                .foregroundStyle(Theme.text)
                            Text(entry.originalPath)
                                .font(Theme.label(9))
                                .foregroundStyle(Theme.muted)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Button("Restore…") {
                            state.restoreVaultedApp(bundleId: entry.bundleId)
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(state.focusState.busy)
                    }
                }
                Text("Vault moves only the .app bundle. Your documents, settings and app data stay where they are; Restore moves the bundle back and registers it with Launch Services again.")
                    .font(Theme.label(9))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .font(Theme.label(9))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Challenge and grace

    private var optionsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(text: "Challenge & grace")
                HStack(spacing: 10) {
                    Text("Challenge")
                        .font(Theme.label(11))
                        .foregroundStyle(Theme.muted)
                    Picker(
                        "Challenge",
                        selection: Binding(
                            get: { state.focusState.challenge },
                            set: { state.setFocusChallenge($0) }
                        )
                    ) {
                        ForEach(FocusChallenge.allCases, id: \.self) { value in
                            Text(value.rawValue.capitalized).tag(value)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 260)
                    Spacer(minLength: 0)
                }
                HStack(spacing: 10) {
                    Text("Grace after passing")
                        .font(Theme.label(11))
                        .foregroundStyle(Theme.muted)
                    Stepper(
                        value: Binding(
                            get: { max(1, state.focusState.graceSeconds / 60) },
                            set: { state.setFocusGraceMinutes($0) }
                        ),
                        in: 1...60
                    ) {
                        Text("\(max(1, state.focusState.graceSeconds / 60)) min")
                            .font(Theme.label(11, weight: .medium))
                            .foregroundStyle(Theme.text)
                    }
                    Spacer(minLength: 0)
                }
                Text("Passing the challenge grants the app a grace window. When it expires the shield blocks it again.")
                    .font(Theme.label(9))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(Theme.muted)
            Text("Friction, not a lock. Blocking works while MacClosedAwake is running.")
                .font(Theme.label(10))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(Theme.surface)
        .overlay(Rectangle().fill(Theme.border).frame(height: 1), alignment: .top)
    }
}
