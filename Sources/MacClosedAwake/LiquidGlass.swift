import SwiftUI

/// Low-motion mode is owned by `AppState.lowMotionActive` (macOS Low Power
/// Mode + the user's preference). It is injected as an environment value so
/// every glass surface can opt out of blur and spring animation without
/// threading a Bool through each initializer.
struct MCALowMotionKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var mcaLowMotion: Bool {
        get { self[MCALowMotionKey.self] }
        set { self[MCALowMotionKey.self] = newValue }
    }
}

/// The shared liquid-glass language: a translucent surface, a bright top edge,
/// a soft dark bottom edge, and a restrained inner glow. Everything is static;
/// only the selection pill and toggle knob animate.
enum LiquidGlass {
    static let selected = LinearGradient(
        colors: [Theme.gold.opacity(0.96), Theme.orange.opacity(0.84)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let edge = LinearGradient(
        colors: [Color.white.opacity(0.30), Color.white.opacity(0.06)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let highlight = LinearGradient(
        colors: [Color.white.opacity(0.17), Color.clear],
        startPoint: .top,
        endPoint: .bottom
    )

    static let spring = Animation.spring(response: 0.34, dampingFraction: 0.80)
}

/// A rounded glass panel. `Material` gives the live blur; the tint and gradients
/// keep text legible when the desktop behind the window is bright.
struct LiquidGlassPanel: View {
    var cornerRadius: CGFloat = 14
    var tint: Color = Theme.card
    var material: Material = .ultraThinMaterial

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.mcaLowMotion) private var lowMotion

    @ViewBuilder
    var body: some View {
        if #available(macOS 26.0, *), !lowMotion {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.clear)
                .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
                .shadow(color: Color.black.opacity(0.26), radius: 12, y: 7)
                .allowsHitTesting(false)
        } else {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            // Low Power Mode: no live blur and no translucent material. A
            // near-opaque fill keeps the same silhouette at a fraction of the
            // compositing cost.
            let opaque = reduceTransparency || lowMotion
            shape
                .fill(opaque ? AnyShapeStyle(tint.opacity(0.97)) : AnyShapeStyle(material))
                .overlay(shape.fill(tint.opacity(opaque ? 0.0 : 0.62)))
                .overlay(shape.fill(LiquidGlass.highlight))
                .overlay(
                    shape.strokeBorder(LiquidGlass.edge, lineWidth: 1)
                )
                .clipShape(shape)
                .shadow(color: Color.black.opacity(0.22), radius: 12, y: 7)
                .allowsHitTesting(false)
        }
    }
}

/// A capsule-shaped glass surface used by segmented controls, buttons and the
/// movable selection pill.
struct LiquidGlassCapsule: View {
    var selected: Bool = false
    var tint: Color = Theme.surface

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.mcaLowMotion) private var lowMotion

    @ViewBuilder
    var body: some View {
        if #available(macOS 26.0, *), !lowMotion {
            Capsule(style: .continuous)
                .fill(.clear)
                .glassEffect(
                    selected
                        ? .regular.tint(Theme.gold.opacity(0.55)).interactive()
                        : .regular,
                    in: .capsule
                )
                .shadow(color: Color.black.opacity(0.24), radius: 7, y: 3)
                .allowsHitTesting(false)
        } else {
            let shape = Capsule(style: .continuous)
            let opaque = reduceTransparency || lowMotion
            shape
                .fill(opaque ? AnyShapeStyle(tint.opacity(0.96)) : AnyShapeStyle(.ultraThinMaterial))
                .overlay(
                    shape.fill(
                        selected
                            ? AnyShapeStyle(LiquidGlass.selected)
                            : AnyShapeStyle(tint.opacity(opaque ? 0.96 : 0.48))
                    )
                )
                .overlay(shape.fill(selected ? AnyShapeStyle(Color.clear) : AnyShapeStyle(LiquidGlass.highlight)))
                .overlay(shape.strokeBorder(LiquidGlass.edge, lineWidth: 1))
                .clipShape(shape)
                .shadow(
                    color: selected ? Theme.gold.opacity(0.26) : Color.black.opacity(0.14),
                    radius: selected ? 8 : 5,
                    y: selected ? 3 : 2
                )
                .allowsHitTesting(false)
        }
    }
}

/// A Telegram-style segmented switcher: one glass capsule with a selection
/// pill that slides between options. Text is used instead of icons because the
/// labels carry meaning (Eco, Full, Auto, Default; Melt, Fade, None).
struct LiquidSegmentedControl<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var compact = false

    @Namespace private var namespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.mcaLowMotion) private var lowMotion

    var body: some View {
        Group {
            if #available(macOS 26.0, *), !lowMotion {
                GlassEffectContainer(spacing: 4) {
                    controlContent
                        .glassEffect(.regular, in: .capsule)
                        .shadow(color: Color.black.opacity(0.24), radius: 8, y: 4)
                }
            } else {
                controlContent
                    .background {
                        LiquidGlassCapsule(tint: Theme.surface)
                    }
            }
        }
        .animation(reduceMotion || lowMotion ? nil : LiquidGlass.spring, value: selection)
    }

    private var controlContent: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isSelected = selection == option
                Button {
                    if reduceMotion || lowMotion {
                        selection = option
                    } else {
                        withAnimation(LiquidGlass.spring) {
                            selection = option
                        }
                    }
                } label: {
                    Text(LocalizedStringKey(title(option)))
                        .font(Theme.label(compact ? 9 : 10, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color(hex: 0x1A1206) : Theme.text.opacity(0.78))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, compact ? 4 : 5)
                        .background {
                            if isSelected {
                                if lowMotion {
                                    LiquidGlassCapsule(selected: true)
                                } else {
                                    LiquidGlassCapsule(selected: true)
                                        .matchedGeometryEffect(id: "selection", in: namespace)
                                }
                            }
                        }
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title(option))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
    }
}

/// A single selectable pill for the dense row controls (Focus modes, battery
/// thresholds, agent rules). Keeping it separate from the segmented control
/// lets each row use the same material without creating a namespace per row.
struct LiquidChoiceBackground: View {
    var selected: Bool

    @Environment(\.mcaLowMotion) private var lowMotion

    @ViewBuilder
    var body: some View {
        if #available(macOS 26.0, *), selected, !lowMotion {
            // Native Liquid Glass on macOS 26. Dense table rows only pay for
            // the selected pill; the unselected pills use a static gradient.
            Capsule(style: .continuous)
                .fill(.clear)
                .glassEffect(.regular.tint(Theme.gold.opacity(0.50)).interactive(), in: .capsule)
                .shadow(color: Color.black.opacity(0.20), radius: 5, y: 2)
                .allowsHitTesting(false)
        } else {
            let shape = Capsule(style: .continuous)
            if selected {
                shape
                    .fill(LiquidGlass.selected)
                    .overlay(shape.fill(Color.white.opacity(0.12)))
                    .overlay(shape.strokeBorder(LiquidGlass.edge, lineWidth: 1))
                    .allowsHitTesting(false)
            } else {
                shape
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.075), Theme.surface.opacity(0.78)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(shape.strokeBorder(LiquidGlass.edge, lineWidth: 1))
                    .allowsHitTesting(false)
            }
        }
    }
}

private struct LiquidGlassFieldModifier: ViewModifier {
    var cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background {
                LiquidGlassPanel(cornerRadius: cornerRadius, tint: Theme.surface)
            }
    }
}

extension View {
    /// A glass input surface matching the rest of the controls. The challenge
    /// window is deliberately left native: it is the one place where the
    /// answer field should look unmistakably like a field.
    func liquidGlassField(cornerRadius: CGFloat = 9) -> some View {
        modifier(LiquidGlassFieldModifier(cornerRadius: cornerRadius))
    }
}


private struct LiquidGlassPanelModifier: ViewModifier {
    var cornerRadius: CGFloat
    var tint: Color

    @Environment(\.mcaLowMotion) private var lowMotion

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !lowMotion {
            content
                .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
                .shadow(color: Color.black.opacity(0.30), radius: 16, y: 10)
        } else {
            content.background {
                LiquidGlassPanel(cornerRadius: cornerRadius, tint: tint)
            }
        }
    }
}

extension View {
    /// Apply the panel material to the view itself, not to a background shape.
    /// The native Liquid Glass renderer needs the content in the glass view to
    /// get its floating shadow and specular edge.
    func liquidGlassPanel(cornerRadius: CGFloat = 14, tint: Color = Theme.card) -> some View {
        modifier(LiquidGlassPanelModifier(cornerRadius: cornerRadius, tint: tint))
    }
}

/// A button surface applied to the label itself, so the native glass renderer
/// sees the content and gives it the floating shadow/edge rather than a flat
/// background plate. Dense table rows use `cheap` and get a static gradient.
struct LiquidButtonSurface: ViewModifier {
    var cornerRadius: CGFloat
    var tint: Color?
    var cheap: Bool

    @Environment(\.mcaLowMotion) private var lowMotion

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !cheap, !lowMotion {
            content
                .glassEffect(
                    tint.map { Glass.regular.tint($0).interactive() }
                        ?? Glass.regular.interactive(),
                    in: .rect(cornerRadius: cornerRadius)
                )
                .shadow(color: Color.black.opacity(0.28), radius: 8, y: 4)
        } else {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            content
                .background {
                    shape
                        .fill(
                            tint.map { AnyShapeStyle($0.opacity(0.88)) }
                                ?? AnyShapeStyle(
                                    LinearGradient(
                                        colors: [Color.white.opacity(0.075), Theme.surface.opacity(0.80)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                        )
                        .overlay(shape.fill(LiquidGlass.highlight))
                        .overlay(shape.strokeBorder(LiquidGlass.edge, lineWidth: 1))
                }
        }
    }
}
