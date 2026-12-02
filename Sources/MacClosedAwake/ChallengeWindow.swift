import AppKit
import MCACore
import SwiftUI

/// Owns the challenge panel. A blocked app cannot be made usable until the
/// user passes the configured challenge; "Give up" leaves it blocked.
///
/// The panel is deliberately not dismissible: it has no close button, Escape
/// is swallowed, and losing focus does not close it. Only pass or give-up
/// closes it.
@MainActor
final class ChallengeWindowController {
    struct Request {
        let key: String
        let appName: String
        let icon: NSImage?
        let submitLabel: String
        let challenge: FocusChallenge
        let math: MathChallenge
        let wait: WaitChallenge
        let type: TypeChallenge
        let onPass: () -> Void
        let onGiveUp: () -> Void
    }

    private var panel: ChallengePanel?
    private var request: Request?

    /// What is currently being challenged, so a second activation of the same
    /// app does not stack panels.
    var presentedKey: String? { panel == nil ? nil : request?.key }
    var isPresented: Bool { panel != nil }

    func present(_ request: Request) {
        dismiss()
        self.request = request
        let view = ChallengeView(
            request: request,
            onPass: { [weak self] in self?.finish(passed: true) },
            onGiveUp: { [weak self] in self?.finish(passed: false) }
        )
        let hosting = NSHostingView(rootView: view)
        hosting.autoresizingMask = [.width, .height]

        let panel = ChallengePanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 420),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.contentView = hosting
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.isFloatingPanel = true

        // The view pins its own width; height comes from its content with a
        // floor so a zero fitting size before first layout cannot clip it.
        let fitting = hosting.fittingSize
        panel.setContentSize(NSSize(
            width: max(440, fitting.width),
            height: max(420, fitting.height)
        ))
        panel.center()
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func dismiss() {
        guard let panel else {
            request = nil
            return
        }
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
        self.panel = nil
        request = nil
    }

    /// Re-fronts an already-presented challenge. A blocked app can be
    /// re-activated from the Dock or Spotlight while its panel is open; the
    /// app is hidden again and the panel must become key so the challenge
    /// stays usable.
    func bringToFront() {
        guard let panel else { return }
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func finish(passed: Bool) {
        guard let request else { return }
        // Close first: a completion that re-activates the app must not be
        // mistaken for a second challenge.
        dismiss()
        if passed {
            request.onPass()
        } else {
            request.onGiveUp()
        }
    }
}

/// A borderless panel cannot become key by default, and a panel that is not
/// key cannot receive the challenge's keystrokes.
private final class ChallengePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Escape must not dismiss the challenge. `cancelOperation` is the path
    /// AppKit takes for Escape when no control consumes it.
    override func cancelOperation(_ sender: Any?) {}

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { return }
        super.keyDown(with: event)
    }
}

private struct ChallengeView: View {
    let request: ChallengeWindowController.Request
    let onPass: () -> Void
    let onGiveUp: () -> Void

    @State private var answers: [String]
    @State private var typed = ""
    @State private var error: String?

    init(
        request: ChallengeWindowController.Request,
        onPass: @escaping () -> Void,
        onGiveUp: @escaping () -> Void
    ) {
        self.request = request
        self.onPass = onPass
        self.onGiveUp = onGiveUp
        _answers = State(
            initialValue: Array(repeating: "", count: request.math.problems.count)
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            Divider().overlay(Theme.border)
            Text(prompt)
                .font(Theme.label(12, weight: .medium))
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            challengeBody
            if let error {
                Text(error)
                    .font(Theme.label(11, weight: .medium))
                    .foregroundStyle(Theme.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button("Give up") { onGiveUp() }
                    .buttonStyle(SecondaryButtonStyle())
                Spacer()
                submitButton
            }
            Text("Friction, not a lock. Giving up leaves the app blocked.")
                .font(Theme.label(9))
                .foregroundStyle(Theme.muted)
        }
        .padding(22)
        .frame(width: 440)
        .background(Theme.background)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        )
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack(spacing: 12) {
            if let icon = request.icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 44, height: 44)
            } else {
                Image(systemName: "app.dashed")
                    .font(.system(size: 28))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 44, height: 44)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(request.appName)
                    .font(Theme.label(16, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text("\(request.submitLabel) it by passing a \(request.challenge.rawValue) challenge.")
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.muted)
            }
        }
    }

    private var prompt: String {
        switch request.challenge {
        case .math: return "Solve every problem. A wrong answer keeps the app closed."
        case .wait: return "The app stays closed until the wait is over."
        case .type: return "Type the passage exactly, punctuation included."
        }
    }

    @ViewBuilder
    private var challengeBody: some View {
        switch request.challenge {
        case .math:
            VStack(alignment: .leading, spacing: 8) {
                ForEach(request.math.problems.indices, id: \.self) { index in
                    HStack(spacing: 8) {
                        Text("\(request.math.problems[index].text) =")
                            .font(Theme.number(15))
                            .foregroundStyle(Theme.text)
                            .frame(width: 96, alignment: .trailing)
                        TextField("Answer", text: $answers[index])
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 84)
                    }
                }
            }
        case .wait:
            TimelineView(.periodic(from: request.wait.start, by: 0.25)) { context in
                let remaining = request.wait.remaining(at: context.date)
                Text(remaining > 0 ? "Available in \(Int(ceil(remaining)))s" : "Ready.")
                    .font(Theme.number(22))
                    .foregroundStyle(remaining > 0 ? Theme.muted : Theme.teal)
            }
        case .type:
            VStack(alignment: .leading, spacing: 8) {
                Text(TypeChallenge.passage)
                    .font(Theme.label(13, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                TextField("Type the passage exactly", text: $typed, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(2...4)
            }
        }
    }

    @ViewBuilder
    private var submitButton: some View {
        switch request.challenge {
        case .math:
            Button(request.submitLabel) { submitMath() }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(answers.contains {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                })
        case .wait:
            TimelineView(.periodic(from: request.wait.start, by: 0.25)) { context in
                let remaining = request.wait.remaining(at: context.date)
                Button(remaining > 0 ? "Wait \(Int(ceil(remaining)))s" : request.submitLabel) {
                    onPass()
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(remaining > 0)
            }
        case .type:
            Button(request.submitLabel) { submitType() }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func submitMath() {
        let parsed = answers.map {
            Int($0.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard parsed.allSatisfy({ $0 != nil }) else {
            error = "Enter a whole number for every problem."
            return
        }
        if request.math.validate(parsed.compactMap { $0 }) {
            onPass()
        } else {
            error = "Not quite. Try again."
        }
    }

    private func submitType() {
        if request.type.validate(typed) {
            onPass()
        } else {
            error = "That does not match the passage. Type it exactly."
        }
    }
}
