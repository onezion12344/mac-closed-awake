import SwiftUI

enum Theme {
    static let background = Color(hex: 0x0D1B2A)
    static let surface = Color(hex: 0x13233A)
    static let card = Color(hex: 0x162236)
    static let border = Color(hex: 0x1E3050)
    static let text = Color(hex: 0xF5EEDA)
    static let muted = Color(hex: 0x8A9AB0)
    static let teal = Color(hex: 0x3A8A8A)
    static let gold = Color(hex: 0xF0C04A)
    static let orange = Color(hex: 0xE8935A)

    static let accent = LinearGradient(
        colors: [gold, orange],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static func number(_ size: CGFloat) -> Font {
        .system(size: size, weight: .semibold, design: .rounded).monospacedDigit()
    }

    static func label(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                LiquidGlassPanel(cornerRadius: 12)
            }
    }
}

struct SectionTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Theme.label(11, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(Theme.muted)
            .textCase(.uppercase)
    }
}

struct BannerView: View {
    let text: String
    let tone: Tone

    enum Tone {
        case info
        case warning
        case error

        var color: Color {
            switch self {
            case .info: return Theme.teal
            case .warning: return Theme.gold
            case .error: return Color(hex: 0xE06C5A)
            }
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: tone == .error ? "exclamationmark.octagon.fill" : "info.circle.fill")
                .foregroundStyle(tone.color)
            Text(text)
                .font(Theme.label(12))
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(tone.color.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(tone.color.opacity(0.35), lineWidth: 1)
        )
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    @ViewBuilder
    private var primaryBackground: some View {
        if #available(macOS 26.0, *) {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(.clear)
                .glassEffect(.regular.tint(Theme.gold.opacity(0.52)).interactive(), in: .rect(cornerRadius: 9))
                .allowsHitTesting(false)
        } else {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(LiquidGlass.selected)
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(LiquidGlass.highlight)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(LiquidGlass.edge, lineWidth: 1)
                )
                .shadow(color: Theme.gold.opacity(0.28), radius: 8, y: 3)
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.label(13, weight: .semibold))
            .foregroundStyle(Color(hex: 0x1A1206))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background {
                primaryBackground
            }
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.88 : 1)
            .animation(LiquidGlass.spring, value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    /// Dense table rows opt out of per-button native glass; the visible rows
    /// still get the glass look from the surrounding panel, and the window
    /// server is not asked to compose dozens of small effects while scrolling.
    let cheap: Bool

    init(cheap: Bool = false) {
        self.cheap = cheap
    }

    @ViewBuilder
    private var secondaryBackground: some View {
        if #available(macOS 26.0, *), !cheap {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.clear)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 8))
                .allowsHitTesting(false)
        } else {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.075), Theme.surface.opacity(0.80)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(LiquidGlass.edge, lineWidth: 1)
                )
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.label(12, weight: .medium))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background {
                secondaryBackground
            }
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(LiquidGlass.spring, value: configuration.isPressed)
    }
}

struct StatusDot: View {
    let active: Bool

    var body: some View {
        Circle()
            .fill(active ? Theme.teal : Theme.muted)
            .frame(width: 8, height: 8)
    }
}
