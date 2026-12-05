# Liquid Glass

2026-12-06. The native UI uses **Apple's Liquid Glass** on macOS 26+. The
earlier revision replaced the system controls with a custom approximation and
was wrong: the app now calls SwiftUI's native `glassEffect` API for panels,
capsules and buttons, and uses the native switch style for toggles. macOS
14–15 get a static material fallback because the API does not exist there.

## What is native

| Piece | Implementation on macOS 26 |
|---|---|
| Cards and panels | `.glassEffect(.regular, in: .rect(cornerRadius:))` (`LiquidGlassPanel`). |
| Segmented controls | The outer capsule and the sliding selected pill both use `.glassEffect`; the pill still moves with `matchedGeometryEffect` and the project spring. |
| Buttons | Native glass backgrounds; primary buttons add a gold tint, secondary buttons stay clear. |
| Toggles | Restored to native `.toggleStyle(.switch)`; the system renders its Liquid Glass switch. |
| Sidebar | Native glass selection pill with the same sliding spring. |
| Search/licence fields | Native glass background behind a plain text field. |
| Rule pills (Full/Eco/Auto/Default) | Selected pill uses native glass with a gold tint; unselected pills use a static gradient. |

The **dense process table** and its row action buttons use a static
glass-look gradient rather than a native glass effect per row. With 80+ apps,
composing native effects for every row was what made the window server work
hard; the table container and the selected rule pill still carry the native
material.

## Motion

- One spring: `.spring(response: 0.34, dampingFraction: 0.80)`.
- The selected segmented pill and sidebar selection slide with
  `matchedGeometryEffect`; this is the Telegram-style switcher behaviour.
- Reduce Motion switches immediately.
- Reduce Transparency is honoured by the fallback surfaces.

## Hit testing

Glass is **decoration**, not a control. Every decorative glass background uses
`.allowsHitTesting(false)`; buttons and segmented labels keep their own
`.contentShape`. This is why the Timer preset buttons work again after the
native-glass pass — the glass no longer swallows the click.

## Performance

- `LazyVStack` for the Workload table; `Focus` was already lazy.
- Unselected row pills and row action buttons use static gradients instead of
  per-row native glass.
- One `glassEffect` per panel/control, not per text label.
- Measured on 2.18.0: idle app CPU ~2.2%, not a continuous animation loop.

The Mac still has very little free disk space (the app itself warns at ≥90%);
system-level slowness from disk pressure is separate from the glass.

## Verification

- 2.18.0 screenshots: Workload table at 964 pt and full width, native gold
  selected pills, sidebar glass, Freeze/Kill buttons.
- Mouse-click test on Timer: 1 hour and 2 hours both changed the session;
  Restore Sleep returned to normal.
- 221 tests / 39 suites pass.
- No private API; deployment target remains macOS 14.
