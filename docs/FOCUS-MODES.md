# Focus modes — design notes

2026-12-06. Written after the owner asked why Block needs a math challenge,
what Vault does to app data, and whether Block could be an overlay like Freeze.

## What exists now (2.13.0)

| Mode | What it does | Challenge | Entry point |
|---|---|---|---|
| **Hide** | Sends the app away whenever it opens | none | Dock/Launchpad icon stays |
| **Block** | Hides the app and shows the challenge | math / wait / type | Dock/Launchpad icon stays |
| **Vault** | Quits, moves only the `.app` bundle to a private folder, unregisters it from Launch Services | challenge to restore | icon disappears from Launchpad/Spotlight; Dock tile stays if pinned |
| **Eco** (Workload) | `taskpolicy -b`; a scheduler bias toward efficiency cores | none | app still runs |
| **Freeze** (Workload) | `SIGSTOP` the app and its tree; CPU 0 | none | app cannot respond |

The math challenge is the **unlock** for Block, not part of hiding. If the
owner only wants the app out of the way, Hide is the answer; if math is
unwanted, set Challenge to Wait or Type. Vault is the only mode that removes
the app from Launchpad/Spotlight, and it **never touches documents, settings
or app data** — it moves the bundle and can move it back.

## The two axes

Access and CPU are different questions and should not share one Mode column:

- **Access:** Off / Hide / Block / Vault.
  - Hide is cheap friction: no challenge, icon remains, switch to Off to use.
  - Block is the challenge-bearing access rule.
  - Vault is entry removal, bundle-level.
- **CPU:** Full / Eco / Freeze.
  - Eco is the only public scheduling lever (`taskpolicy -b`); it can feel
    laggy.
  - Freeze is the hard pause (`SIGSTOP`), not a throttle.
  - **There is no public CPU quota or cgroup on macOS.** A deliberate
    “throttle” would mean pulsing `SIGSTOP`/`SIGCONT` (e.g. stopped 70% of the
    time). That makes an app laggy but is fragile, can break timers/IO, and is
    not an Apple-like control. Recommendation: ship Eco and Freeze only; an
    “Experimental throttle” can be added behind an advanced toggle if wanted.

## Block as an overlay

The owner’s model is right: Block can reuse the frost overlay’s geometry.

- **App stays running.** Do not freeze it: the traffic lights (close,
  minimise, zoom) are handled by the app, and the owner wants them usable.
- **Cover the content, leave the title bar.** Our overlay window is placed over
  each app window, inset 32 pt from the top so the traffic lights remain
  exposed. The app content is covered and clicks are intercepted; the window
  controls still work.
- **Full-screen.** No title bar; cover the whole screen. The overlay needs its
  own **Unlock** and **Close** controls (Close = quit/hide; Unlock = challenge)
  because there are no traffic lights to expose. The app can also be left with
  the existing challenge panel above the overlay.
- **Window tracking.** The app is running, so its windows can move/resize. The
  frost overlay assumes a stopped app and a fixed frame. A block overlay needs
  to poll `CGWindowListCopyWindowInfo` while a Block overlay is visible
  (~0.4–0.5 s) and move/recreate the overlay; no Accessibility or Screen
  Recording. This is the one real cost.
- **New windows** of the app are picked up by the same poll. A window that is
  fully off-screen/minimised has no overlay; the app row remains blocked.
- **Challenge placement.** Keep the existing challenge panel above the overlay,
  or embed the challenge in the overlay. Reusing the panel is less code; the
  overlay is the visual block.
- **Opening.** Clicking the Dock icon opens the app; the overlay appears over
  its content and the challenge is shown. No need to hide the app first. If the
  app is already open when Block is set, show the overlay immediately.
- **Give up.** Leave the overlay in place; the traffic lights still let the
  owner close/minimise, and another attempt re-opens the challenge.

## Proposed phases

1. **2.13 (this release):** Hide mode + Vault explanation. No architecture
   change beyond a third bundle-id set.
2. **Block overlay:** the window-tracking overlay above, reusing FrostGeometry;
   traffic lights exposed; full-screen Unlock/Close. Medium-size, no new
   permission.
3. **CPU axis:** keep Eco/Freeze in Workload; optionally add a per-row
   “Pause” shortcut. Throttle only if the owner accepts the pulsed-stop
   experiment.

## Decisions for the owner

1. **Hide semantics:** keep Hide as the challenge-free “send it away” mode
   (icons remain), with Vault as the only true entry removal? Or make Hide
   remove the Dock/Launchpad entry too (that is Vault; no permission-free
   lighter version exists).
2. **Block overlay:** approve the content-only overlay with a 32 pt title-bar
   strip and 0.4–0.5 s window tracking. For full-screen, approve our own
   Unlock/Close controls.
3. **Throttle:** skip it (Eco + Freeze only), or ship an experimental pulsed
   `SIGSTOP` duty cycle?
4. **CPU modes placement:** keep them in Workload, or surface Eco/Freeze in the
   Focus table as a second column? They are different from access and should
   not be one enum.

The current release implements #1 as Hide plus Vault explanation; #2 and #3
are waiting for the owner’s call.
