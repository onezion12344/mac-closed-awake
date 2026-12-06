import MCACore
import SwiftUI

/// The advanced half of Backpack Mode: thresholds, actions, freeze order and
/// the two exception lists. The Timer card owns the on/off switch and the
/// intensity; this sheet is where the behaviour gets tuned.
struct BackpackSettingsView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var draft: BackpackSettings
    @State private var pickerTarget: PickerTarget?

    private enum PickerTarget: String, Identifiable {
        case whitelist
        case blacklist
        case custom

        var id: String { rawValue }
    }

    init(settings: BackpackSettings) {
        _draft = State(initialValue: settings)
    }

    private var runningNames: [String] {
        state.runningApps.map(\.name)
    }

    private var temperatureAvailable: Bool {
        state.backpackStatus.hasSample && state.backpackStatus.temperatureC != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.border).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    basisCard
                    actionsCard
                    orderCard
                    exceptionsCard
                }
                .padding(20)
            }
            footer
        }
        .frame(width: 580, height: 680)
        .background(Theme.background)
        .preferredColorScheme(.dark)
        .sheet(item: $pickerTarget) { target in
            AppPickerView(
                apps: state.runningApps,
                alreadyAdded: addedBundleIds(for: target)
            ) { bundleId in
                add(bundleId, to: target)
                pickerTarget = nil
            }
            .environmentObject(state)
        }
    }

    private func addedBundleIds(for target: PickerTarget) -> Set<String> {
        switch target {
        case .whitelist: return Set(draft.whitelist)
        case .blacklist: return Set(draft.blacklist)
        case .custom: return Set(draft.customOrder)
        }
    }

    private func add(_ bundleId: String, to target: PickerTarget) {
        switch target {
        case .whitelist:
            if !draft.whitelist.contains(bundleId) { draft.whitelist.append(bundleId) }
        case .blacklist:
            if !draft.blacklist.contains(bundleId) { draft.blacklist.append(bundleId) }
        case .custom:
            if !draft.customOrder.contains(bundleId) { draft.customOrder.append(bundleId) }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "backpack.fill")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Theme.gold)
                .frame(width: 40, height: 40)
                .background(Theme.gold.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Backpack Mode")
                        .font(Theme.label(17, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text("EXPERIMENTAL")
                        .font(Theme.label(8, weight: .bold))
                        .foregroundStyle(Theme.orange)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Theme.orange.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                Text("What happens while the lid is closed and the Mac stays awake")
                    .font(Theme.label(11))
                    .foregroundStyle(Theme.muted)
            }
            Spacer()
        }
        .padding(20)
    }

    private var basisCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(text: "When to act")
                LiquidSegmentedControl(
                    options: BackpackBasis.allCases,
                    selection: $draft.basis,
                    title: { $0.title }
                )
                .frame(maxWidth: 260)

                if draft.basis == .temperature {
                    Text(
                        !state.backpackStatus.hasSample
                            ? "Reading the temperature sensor…"
                            : (temperatureAvailable
                                ? "The Mac reports a temperature sensor; the guard uses it."
                                : "No numeric sensor is readable right now, so the guard follows macOS thermal pressure instead. The threshold below is used when a sensor is available.")
                    )
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)

                    thresholdRow(
                        title: "Temperature",
                        value: draft.temperatureThreshold ?? draft.intensity.temperatureC,
                        range: 60 ... 95,
                        suffix: "°C",
                        enabled: temperatureAvailable
                    ) { draft.temperatureThreshold = $0 }
                } else {
                    Text("System-wide CPU busy, including hidden system work. A Mac in a bag usually fails to cool because one or two apps keep every core warm.")
                        .font(Theme.label(10))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    thresholdRow(
                        title: "Workload",
                        value: draft.workloadThreshold ?? draft.intensity.workloadPercent,
                        range: 30 ... 100,
                        suffix: "%",
                        enabled: true
                    ) { draft.workloadThreshold = $0 }
                }

                HStack(spacing: 8) {
                    Text("Preset")
                        .font(Theme.label(10))
                        .foregroundStyle(Theme.muted)
                    ForEach(BackpackIntensity.allCases, id: \.self) { intensity in
                        Button {
                            draft.intensity = intensity
                            draft.temperatureThreshold = nil
                            draft.workloadThreshold = nil
                        } label: {
                            Text(intensity.title)
                                .font(Theme.label(10, weight: draft.intensity == intensity ? .semibold : .regular))
                                .foregroundStyle(draft.intensity == intensity ? Color(hex: 0x1A1206) : Theme.muted)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background {
                                    LiquidChoiceBackground(selected: draft.intensity == intensity)
                                }
                                .contentShape(Capsule(style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help(intensity.detail)
                    }
                    Spacer()
                    if draft.temperatureThreshold != nil || draft.workloadThreshold != nil {
                        Button("Use preset") {
                            draft.temperatureThreshold = nil
                            draft.workloadThreshold = nil
                        }
                        .buttonStyle(.plain)
                        .font(Theme.label(10))
                        .foregroundStyle(Theme.gold)
                    }
                }
            }
        }
    }

    private func thresholdRow(
        title: String,
        value: Double,
        range: ClosedRange<Double>,
        suffix: String,
        enabled: Bool,
        set: @escaping (Double) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(LocalizedStringKey(title))
                    .font(Theme.label(11, weight: .medium))
                    .foregroundStyle(Theme.text)
                Spacer()
                Text(String(format: "%.0f\(suffix)", value))
                    .font(Theme.number(12))
                    .foregroundStyle(Theme.gold)
            }
            Slider(
                value: Binding(get: { value }, set: set),
                in: range,
                step: 1
            )
            .tint(Theme.gold)
            .disabled(!enabled)
        }
    }

    private var actionsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(text: "What it may do")
                toggle("Lower scheduler priority", "Slows the app without pausing it. Reversible and safe.", $draft.lowerPriority)
                toggle(
                    "Pause apps (experimental)",
                    "Freezes the chosen apps. A large app can take seconds to wake and may hold a lock while it restarts. Start with lower priority only.",
                    $draft.freezeApps
                )
                if draft.freezeApps {
                    toggle(
                        "Allow pausing apps over 1 GB",
                        "Off by default. Large apps such as Notion or ChatGPT are the ones that take seconds to wake and can hold a lock while restarting.",
                        $draft.allowLargeAppFreeze
                    )
                    Text("Only ordinary foreground apps are paused. Input methods, menu-bar agents, terminals, IDEs, Orca, Magpie and agent harnesses are always protected.")
                        .font(Theme.label(9))
                        .foregroundStyle(Theme.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                toggle("Restore sleep", "At critical heat, ends the keep-awake session so the Mac can cool. Recommended.", $draft.restoreSleep)
                Divider().overlay(Theme.border)
                toggle(
                    "Only while the lid is closed",
                    "Uses the Hall sensor (AppleClamshellState). Opening the lid immediately thaws anything this mode paused.",
                    $draft.onlyWhenLidClosed
                )
                toggle(
                    "Leave apps alone after I unfreeze",
                    "A manual unfreeze starts a \(draft.manualThawCooldownSeconds / 60)-minute cooldown so the next tick cannot re-freeze the app.",
                    $draft.respectManualThaw
                )
            }
        }
    }

    private var orderCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(text: "Which apps first")
                LiquidSegmentedControl(
                    options: BackpackFreezeOrder.allCases,
                    selection: $draft.freezeOrder,
                    title: { $0.title },
                    compact: true
                )
                Text(draft.freezeOrder.detail)
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)

                if draft.freezeOrder == .myList {
                    myListEditor
                }
            }
        }
    }

    private var myListEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(draft.customOrder.enumerated()), id: \.element) { index, bundleId in
                HStack(spacing: 8) {
                    Text("\(index + 1).")
                        .font(Theme.number(10))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 18, alignment: .trailing)
                    Text(displayName(for: bundleId))
                        .font(Theme.label(10))
                        .foregroundStyle(Theme.text)
                    Spacer()
                    Button {
                        move(bundleId, by: -1)
                    } label: {
                        Image(systemName: "arrow.up")
                    }
                    .buttonStyle(.plain)
                    .disabled(index == 0)
                    Button {
                        move(bundleId, by: 1)
                    } label: {
                        Image(systemName: "arrow.down")
                    }
                    .buttonStyle(.plain)
                    .disabled(index == draft.customOrder.count - 1)
                    Button {
                        draft.customOrder.removeAll { $0 == bundleId }
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.plain)
                }
                .font(Theme.label(10))
            }
            addMenu(title: "Add to my list", target: .custom)
        }
        .padding(.leading, 4)
    }

    private var exceptionsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(text: "Exceptions")
                Text("Whitelist apps are never slowed or paused. Blacklist apps are paused first. macOS system services are always protected and cannot be added.")
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)

                listEditor(
                    title: "Never touch",
                    values: $draft.whitelist,
                    target: .whitelist
                )
                Divider().overlay(Theme.border)
                listEditor(
                    title: "Pause first",
                    values: $draft.blacklist,
                    target: .blacklist
                )
            }
        }
    }

    private func listEditor(
        title: String,
        values: Binding<[String]>,
        target: PickerTarget
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(LocalizedStringKey(title))
                .font(Theme.label(11, weight: .medium))
                .foregroundStyle(Theme.text)
            if values.wrappedValue.isEmpty {
                Text("None")
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.muted)
            } else {
                FlowChips(
                    values: values.wrappedValue,
                    label: displayName(for:)
                ) { bundleId in
                    values.wrappedValue.removeAll { $0 == bundleId }
                }
            }
            addMenu(title: "Add app", target: target)
        }
    }

    private func addMenu(title: String, target: PickerTarget) -> some View {
        Button {
            pickerTarget = target
        } label: {
            Label(title, systemImage: "plus")
                .font(Theme.label(10))
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private func displayName(for bundleId: String) -> String {
        state.runningApps.first { $0.bundleId == bundleId }?.name
            ?? state.memory?.apps.first { $0.bundleId == bundleId }?.name
            ?? bundleId
    }

    private func move(_ bundleId: String, by offset: Int) {
        guard let index = draft.customOrder.firstIndex(of: bundleId) else { return }
        let target = index + offset
        guard draft.customOrder.indices.contains(target) else { return }
        draft.customOrder.swapAt(index, target)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(Theme.muted)
            Text("Auto-pause never touches system services, input methods, menu-bar agents, terminals, IDEs or agent harnesses.")
                .font(Theme.label(10))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Cancel") { dismiss() }
                .buttonStyle(SecondaryButtonStyle())
            Button("Done") {
                state.setBackpack(draft)
                dismiss()
            }
            .buttonStyle(PrimaryButtonStyle())
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Theme.surface)
        .overlay(Rectangle().fill(Theme.border).frame(height: 1), alignment: .top)
    }

    private func toggle(_ title: String, _ detail: String, _ value: Binding<Bool>) -> some View {
        Toggle(isOn: value) {
            VStack(alignment: .leading, spacing: 2) {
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
        .tint(Theme.teal)
    }
}

/// A searchable running-app picker. A `Menu` cannot hold a text field on
/// macOS, and the running list is long enough that scrolling a menu is worse
/// than typing two letters.
struct AppPickerView: View {
    @Environment(\.dismiss) private var dismiss
    let apps: [RunningApp]
    let alreadyAdded: Set<String>
    let onPick: (String) -> Void
    @State private var query = ""

    private var filtered: [RunningApp] {
        let base = apps.filter { !$0.bundleId.isEmpty }
        let matched: [RunningApp]
        if query.isEmpty {
            matched = base
        } else {
            matched = base.filter {
                $0.name.localizedCaseInsensitiveContains(query)
                    || $0.bundleId.localizedCaseInsensitiveContains(query)
            }
        }
        return matched.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Add an app")
                    .font(Theme.label(15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(SecondaryButtonStyle())
            }
            .padding(16)

            TextField("Search apps or bundle IDs", text: $query)
                .liquidGlassField()
                .padding(.horizontal, 16)
                .padding(.bottom, 10)

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(filtered, id: \.bundleId) { app in
                        let added = alreadyAdded.contains(app.bundleId)
                        Button {
                            if !added { onPick(app.bundleId) }
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(app.name)
                                        .font(Theme.label(12, weight: .medium))
                                        .foregroundStyle(Theme.text)
                                    Text(app.bundleId)
                                        .font(Theme.label(9))
                                        .foregroundStyle(Theme.muted)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                if added {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Theme.gold)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 7)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(added)
                        Divider().overlay(Theme.border)
                    }
                }
            }

            HStack {
                Text("\(filtered.count) running app\(filtered.count == 1 ? "" : "s")")
                    .font(Theme.label(9))
                    .foregroundStyle(Theme.muted)
                Spacer()
            }
            .padding(12)
            .background(Theme.surface)
        }
        .frame(width: 430, height: 520)
        .background(Theme.background)
        .preferredColorScheme(.dark)
    }
}

/// A wrapping row of removable chips. SwiftUI has no flow layout in the
/// deployment target, so this uses a simple horizontal stack that scrolls
/// rather than wrapping; the list is short in practice.
private struct FlowChips: View {
    let values: [String]
    let label: (String) -> String
    let remove: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(values, id: \.self) { id in
                    HStack(spacing: 4) {
                        Text(label(id))
                            .font(Theme.label(10))
                            .foregroundStyle(Theme.text)
                        Button {
                            remove(id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 7, weight: .bold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.muted)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Theme.surface)
                    .clipShape(Capsule(style: .continuous))
                }
            }
        }
    }
}
