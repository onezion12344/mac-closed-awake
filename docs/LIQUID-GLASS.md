# Liquid Glass

2026-12-06. The native UI uses **Apple's Liquid Glass** on macOS 26+. Updated in 2.19.0 with agent rows, Backpack Mode, Setup/localization and the experimental freeze guidance. The
earlier revision replaced the system controls with a custom approximation and
was wrong: the app now calls SwiftUI's native `glassEffect` API for panels,
capsules and buttons, and uses the native switch style for toggles. macOS
14–15 get a static material fallback because the API does not exist there.

## What is native

| Piece | Implementation on macOS 26 |
|---|---|
| Cards and panels | `.glassEffect(.regular, in: .rect(cornerRadius:))` applied to the content (`liquidGlassPanel`), plus a floating shadow and rim. |
| Segmented controls | The outer capsule and the sliding selected pill both use `.glassEffect`; the pill still moves with `matchedGeometryEffect` and the project spring. |
| Buttons | Native glass is applied to the button label itself, so it floats with the label; primary buttons add a gold tint, secondary buttons stay clear. Dense row actions opt out. |
| Toggles | Restored to native `.toggleStyle(.switch)`; the system renders its Liquid Glass switch. |
| Sidebar | Native glass selection pill with the same sliding spring. |
| Search/licence fields | Native glass background behind a plain text field. |
| Rule pills (Full/Eco/Auto/Default) | Selected pill uses native glass with a gold tint; unselected pills use a static gradient. |

The **dense process table** and its row action buttons use a static
glass-look gradient rather than a native glass effect per row. With 80+ apps,
composing native effects for every row was what made the window server work
hard; the table container and the selected rule pill still carry the native
material.

## Low Motion in Low Power Mode

macOS Low Power Mode is a system state, not a per-app one, so the app offers an
explicit preference on the Timer page: **Low Motion in Low Power Mode** (on by
default). While it is on and Low Power Mode is active:

- `glassEffect`, `GlassEffectContainer`, blur materials and moving native-glass
  pills are replaced by the static opaque fallback.
- Sidebar and segmented selections change without the spring; the sidebar pill
  is not even moved with `matchedGeometryEffect`.
- The Timer start sweep is skipped.
- The dense Workload table keeps its lazy rows and cheap row actions.

The state comes from the helper's `pmset` reading, falling back to
`ProcessInfo.isLowPowerModeEnabled` when the helper cannot answer. Switching the
preference or the system state updates the environment live; no relaunch is
needed. `mca_config_set` accepts `lowMotionInLowPower`.

## Motion

- One spring: `.spring(response: 0.34, dampingFraction: 0.80)`.
- Starting a keep-awake session sweeps the countdown ring from empty to the
  selected duration over 0.65 s, lifts the ring 3% and sends one soft gold
  halo outward; stopping drains the ring. The per-second countdown itself is
  not animated, so the ring never lags the clock.
- The frost overlay gets a one-shot specular sweep when it appears; the melt
  keeps its outward hole, shards and droplets.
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
- Sidebar switching does not animate the tab tree. The spring is scoped to the
  sidebar selection, and that selection is a static glass gradient rather than
  a native glass panel that would re-blur every frame. Heavy tab loads yield
  for 80 ms before starting.
- Unselected row pills and row action buttons use static gradients instead of
  per-row native glass.
- One `glassEffect` per panel/control, not per text label.
- Measured on 2.18.x: idle app CPU ~2.2%, not a continuous animation loop.
- Sidebar tab changes no longer re-layout/re-composite the incoming table
  under the spring.

The Mac still has very little free disk space (the app itself warns at ≥90%);
system-level slowness from disk pressure is separate from the glass.

## Verification

- 2.18.1 screenshots: Workload table at 964 pt and full width, native gold
  selected pills, sidebar glass, Freeze/Kill buttons.
- Mouse-click test on Timer: 1 hour and 2 hours both changed the session;
  Restore Sleep returned to normal.
- Timer layout: at 900 pt the settings are visible below the compact hero; at
  1347 pt they sit beside it. The old full-height hero that pushed settings
  under the fold is gone.
- Low Motion screenshot at 1347 pt: static opaque surfaces, full ring
  immediately after starting, and the "Low Motion is active" note.
- Timer start animation caught mid-sweep at 0.1 s in a normal-mode screenshot;
  the ring was partially filled while the digits already read 1:00:00.
- 222 tests / 39 suites pass.
- No private API; deployment target remains macOS 14.
