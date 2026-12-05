import SwiftUI

/// Shared paywall card for Pro-only panels. Free keeps the core keep-awake
/// features; Memory, Focus, Disk and Auto live behind Pro (or an active trial).
struct ProGateCard: View {
    @EnvironmentObject private var state: AppState

    let feature: String
    let detail: String

    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "lock.fill")
                    .foregroundStyle(Theme.gold)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(feature) is part of Pro")
                        .font(Theme.label(12, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text(detail)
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
}
