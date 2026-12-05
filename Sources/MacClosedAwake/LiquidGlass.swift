import SwiftUI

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

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(reduceTransparency ? AnyShapeStyle(tint.opacity(0.97)) : AnyShapeStyle(material))
            .overlay(shape.fill(tint.opacity(reduceTransparency ? 0.0 : 0.62)))
            .overlay(shape.fill(LiquidGlass.highlight))
            .overlay(
                shape.strokeBorder(LiquidGlass.edge, lineWidth: 1)
            )
            .clipShape(shape)
            .shadow(color: Color.black.opacity(0.22), radius: 12, y: 7)
    }
}

/// A capsule-shaped glass surface used by segmented controls, buttons and the
/// movable selection pill.
struct LiquidGlassCapsule: View {
    var selected: Bool = false
    var tint: Color = Theme.surface

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = Capsule(style: .continuous)
        shape
            .fill(reduceTransparency ? AnyShapeStyle(tint.opacity(0.96)) : AnyShapeStyle(.ultraThinMaterial))
            .overlay(
                shape.fill(
                    selected
                        ? AnyShapeStyle(LiquidGlass.selected)
                        : AnyShapeStyle(tint.opacity(reduceTransparency ? 0.96 : 0.48))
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

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isSelected = selection == option
                Button {
                    if reduceMotion {
                        selection = option
                    } else {
                        withAnimation(LiquidGlass.spring) {
                            selection = option
                        }
                    }
                } label: {
                    Text(title(option))
                        .font(Theme.label(compact ? 9 : 10, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color(hex: 0x1A1206) : Theme.text.opacity(0.78))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, compact ? 4 : 5)
                        .background {
                            if isSelected {
                                Capsule(style: .continuous)
                                    .fill(LiquidGlass.selected)
                                    .overlay(
                                        Capsule(style: .continuous)
                                            .fill(Color.white.opacity(0.10))
                                    )
                                    .matchedGeometryEffect(id: "selection", in: namespace)
                                    .shadow(color: Theme.gold.opacity(0.24), radius: 6, y: 2)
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
        .background {
            Capsule(style: .continuous)
                .fill(reduceTransparency ? AnyShapeStyle(Theme.surface.opacity(0.94)) : AnyShapeStyle(.ultraThinMaterial))
                .overlay(Capsule(style: .continuous).fill(Theme.surface.opacity(0.34)))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(LiquidGlass.edge, lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.18), radius: 6, y: 3)
        }
        .animation(reduceMotion ? nil : LiquidGlass.spring, value: selection)
    }
}

/// A switch that belongs to the same material language: a glass track, a
/// tinted fill when on, and a small specular knob. The whole label is tappable.
struct LiquidToggleStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    toggle(configuration)
                }

            Button {
                toggle(configuration)
            } label: {
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule(style: .continuous)
                        .fill(.ultraThinMaterial)
                        .overlay(
                            Capsule(style: .continuous)
                                .fill(configuration.isOn ? Theme.teal.opacity(0.60) : Color.black.opacity(0.24))
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(LiquidGlass.edge, lineWidth: 1)
                        )
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.white, Color(hex: 0xE8E2D2)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .overlay(Circle().stroke(Color.white.opacity(0.65), lineWidth: 0.5))
                        .shadow(color: Color.black.opacity(0.30), radius: 2, y: 1)
                        .padding(3)
                }
                .frame(width: 46, height: 27)
                .shadow(color: Color.black.opacity(0.16), radius: 5, y: 2)
                .animation(reduceMotion ? nil : LiquidGlass.spring, value: configuration.isOn)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Toggle")
            .accessibilityValue(configuration.isOn ? "On" : "Off")
            .accessibilityAddTraits(.isButton)
        }
    }

    private func toggle(_ configuration: Configuration) {
        if reduceMotion {
            configuration.isOn.toggle()
        } else {
            withAnimation(LiquidGlass.spring) {
                configuration.isOn.toggle()
            }
        }
    }
}

extension ToggleStyle where Self == LiquidToggleStyle {
    static var liquidGlass: LiquidToggleStyle { LiquidToggleStyle() }
}

/// A single selectable pill for the dense row controls (Focus modes, battery
/// thresholds, agent rules). Keeping it separate from the segmented control
/// lets each row use the same material without creating a namespace per row.
struct LiquidChoiceBackground: View {
    var selected: Bool

    var body: some View {
        if selected {
            Capsule(style: .continuous)
                .fill(LiquidGlass.selected)
                .overlay(Capsule(style: .continuous).fill(Color.white.opacity(0.10)))
                .overlay(Capsule(style: .continuous).strokeBorder(LiquidGlass.edge, lineWidth: 1))
                .shadow(color: Theme.gold.opacity(0.20), radius: 5, y: 2)
        } else {
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(Capsule(style: .continuous).fill(Theme.surface.opacity(0.46)))
                .overlay(Capsule(style: .continuous).strokeBorder(LiquidGlass.edge, lineWidth: 1))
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
