# Liquid Glass

2026-12-06. The native UI now uses a shared liquid-glass language instead of
flat navy cards and the system segmented control. The reference is Telegram
Mac's compact glass switcher: one translucent capsule, a selection pill that
slides between options, and restrained highlights rather than a hard accent
block.

## What is glass

| Piece | Implementation |
|---|---|
| Cards and panels | `.ultraThinMaterial` + a dark tint + a top highlight + a gradient edge + a soft shadow (`LiquidGlassPanel`). |
| Buttons | A rounded glass fill with a bright edge; primary buttons use the gold/amber glass. Press scales to 0.97. |
| Segmented controls | One outer glass capsule; the selected option is a gold glass pill that moves with `matchedGeometryEffect` and a spring. |
| Toggles | A glass track, a tinted fill when on, and a small specular knob. |
| Sidebar | The selected tab is a glass pill that slides between rows, matching the Telegram switcher. |
| Rule buttons | Full/Eco/Auto/Default and agent Eco/Full/Default share the same selected-pill material. |
| Search field | A glass input surface rather than the native rounded border. |

## Motion

- One spring only: `.spring(response: 0.34, dampingFraction: 0.80)`.
- The moving selection is the only continuous animation; there are no looping
  shimmer or particle effects. This keeps the heat cost near zero.
- `accessibilityReduceMotion` replaces the spring with an immediate state
  change.
- `accessibilityReduceTransparency` replaces the material with a nearly opaque
  dark surface; the layout and contrast do not depend on the blur.

## Why not `glassEffect`

The app deploys to macOS 14. SwiftUI's native Liquid Glass APIs arrive much
later, and using them would either raise the minimum OS or produce a different
look on older Macs. The custom material is a deliberate approximation:

- `.ultraThinMaterial` supplies the blur within the window.
- A dark tint keeps the existing text contrast.
- The edge/highlight gradients supply the "glass" read without pretending to
  refract the desktop.
- When the minimum OS eventually moves, `LiquidGlassPanel` and
  `LiquidSegmentedControl` are the two places to swap in a native effect.

## Scope

Applied to every `Card`, every secondary/primary button, all segmented pickers
(Workload sort/filter, Frost settings, Focus challenge, Settings), all toggles,
the sidebar, the app-rule selector, agent-rule selector, Focus mode pills,
battery warning chips, and the Workload search field.

The dense process table rows stay flat on purpose: glass per row would add
noise and cost without helping scanability. The table itself sits in a glass
container.

## Verification

- 2.17.0 screenshots: Workload table, Workload settings popover, sidebar
  selection and the Default rule pills.
- 221 tests / 39 suites pass.
- No new permissions, no private API, no macOS 26-only symbols.
