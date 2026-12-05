# Product ideas — 2026-12-05

Saved for the owner to choose from. No implementation yet.

## The intent

MacClosedAwake started as a sleep switch. It is now a **quiet guardian for a working Mac**: it keeps the Mac doing what the owner asked — awake, cool, focused, uncluttered — while the owner is away. The stance matters:

- **Measured, not guessed.** Numbers come from the kernel; the UI says what it does not know.
- **Friction, not locks.** The owner decides once; the app keeps watch. Nothing is a password or a cage.
- **Permission-free by default.** No Accessibility, no Screen Recording. A feature that needs one has to earn it.
- **Quiet.** The app should remove decisions, not add another dashboard to check.

The first three jobs are already covered: keep awake, keep the workload sane, keep attention. The next features should make the *guardian* smarter, not the control panel bigger.

## What exists in 2.10.0

Keep-awake sessions (timed/forever), battery/thermal guards, Nuclei, whole-tree freeze/thaw/kill, the frost overlay (Off/Frost/Edge/Glass; frontmost/always; Melt/Fade/None), Focus Shield (Block/Vault with a challenge), Workload (memory, CPU, core rules, agent sessions, disk), the Dock/menu-bar recovery for frozen apps, the in-app Workload guide, MCP + the `/sleep-control` skill, and a remote-control **plan** (not built).

## The Intent opportunity

The Mac has **104 Shortcuts** — Endel/Focus music, study/relax/sleep soundscapes, health and meditation, VPN and hotspot, ChatGPT, timers, tasks, recording, PDF. Those are the owner's rituals, already written. The app has **no App Intents** yet; it cannot be called from Shortcuts/Siri, and it cannot run a shortcut as part of a session.

The app should become a **Shortcuts citizen**, not another shortcut library.

### App Intents (the app as an action)

Add intents for the things the app already does:

| Intent | Input | What it does |
|---|---|---|
| Start Keep Awake | minutes, or forever | Starts a session |
| Stop Keep Awake | — | Restores sleep |
| Get Session | — | Kind, remaining, battery/thermal state |
| Freeze App | app name/bundle | Freezes the app and its tree |
| Unfreeze App / Unfreeze All | app, or all | Resumes |
| Start Focus Session | minutes | Starts the Focus timer + Block rules |
| Stop Focus Session | — | Stops the timer, keeps Block rules |
| Get Workload | — | Memory pressure, top apps, frozen count |

This gives Siri ("keep my Mac awake for an hour"), Shortcuts, and the foundation for widgets/Control Center. All are permission-free.

### Rituals (the app as an orchestrator)

A **Ritual** is one click that combines the app's controls with one of the owner's shortcuts. Examples:

- **Study** — keep awake for 50 minutes, apply the Study block list, keep the display on, run `Play Endel` or `Play Focus`.
- **Build / Overnight** — keep awake until the tracked build/agent exits, low-power on, notify when done.
- **Meeting / Recording** — keep awake + display on, run `Start Recording`.
- **Sleep** — stop the session, restore sleep, run `Play Sleep`/`Sleep White Noise`.

The ritual editor is a small list: duration, block list, display, low-power, optional shortcut. It uses `/usr/bin/shortcuts run` (no permissions) or lets the user build the same flow in Shortcuts with the App Intents. This is the feature that makes the app feel like the owner's life rather than a utility.

## Feature proposals

### Do next (small, high leverage)

1. **App Intents + Shortcuts actions.** 2–4 days. The table above; Siri; a "Get Session" action for menu-bar/Shortcut widgets. Unlocks everything else.
2. **Rituals.** 3–5 days. Study/Build/Overnight/Meeting presets; optional shortcut; one click from the menu bar. Uses the 104 shortcuts instead of duplicating them.
3. **Auto keep-awake for tracked work.** 2–4 days. The owner picks a running app/process (or a known build/agent name); the app keeps awake while it runs and ends the session when it exits. A small threshold guards against false positives; battery/thermal guards still win. This is the "set it and forget it" promise.
4. **Notifications for the guardian moments.** 1–2 days. Session ending, battery guard fired, thermal serious, tracked work finished, a frozen app is still frozen. One notification, not a stream.

### Do after that

5. **Workload / energy report.** 3–5 days. A daily card: awake time, what kept the Mac awake, top CPU/memory, thermal/battery events, frozen apps, focus blocks. Apple-style, read-only; export as text/JSON. Pro feature candidate.
6. **Memory "Calm down".** 2–3 days. When memory pressure/swap is high, one confirmation to freeze the top background apps (excluding the front app and protected processes); Unfreeze All remains one click. Never auto-kill.
7. **Control Center + desktop widget.** 3–6 days. A keep-awake toggle and a small timer/frozen-count widget, both powered by App Intents. Check the current ControlWidget limits first; the earlier spike found packaging constraints.
8. **Focus schedules.** 3–5 days. Block lists by day/time ("Study hours"); a schedule editor; no new permissions. The session is still an optional timer; Block rules stay always-on.
9. **Remote control.** 1–2 weeks. The existing plan: a localhost bridge + `tailscale serve`, iOS Shortcuts/App Intents first, Android HTTP later. Status/start/stop in phase 1; freeze is a bigger blast radius.
10. **Finish agent-native rules.** 1–2 weeks. The plan in `docs/agent-native-rules.md`: session/project/harness targets, persisted project/harness rules, MCP tools, Auto. This is the proper answer to "claude.exe has no core control": treat the session as the unit, not the bare name. Per-binary rules should ride on this identity, never on a name that can collide.

### Not now

- **Website blocking** — needs an extension or Accessibility; breaks the permission-free promise.
- **Fan control / battery charge cap** — no public API; macOS owns both.
- **Automatic kill of memory hogs** — too destructive; keep the confirmation.
- **A second dashboard / more charts** — the app should stay quiet.
- **Multi-Mac sync** — not needed yet.

## Recommended sequence

1. **2.11 — App Intents + Rituals.** The smallest release that makes the app part of the owner's Shortcuts life. Study and Build rituals first.
2. **2.12 — Auto keep-awake + notifications + Workload report.** The guardian watches the work; the report explains what happened.
3. **3.0 — Agent-native rules + remote control.** The session becomes the unit of core control; the phone becomes a remote.

Every item stays permission-free.

## Naming

The name has to cover awake + workload + focus + clean, fit the yellow-sheep mascot, sound calm rather than controlling, and survive a Dock label, a menu bar, a DMG, and a sentence.

### Recommendation

- **Product:** **Sheep**
- **House brand:** **Yellow Sheep**
- **CLI / codename:** **SheepMacie**

**Sheep** is one syllable, calm, and the mascot is already the product. It scales to every feature without another rename, and the tagline carries the job: *“Sheep for Mac — keep your Mac awake, cool and focused.”* In the Dock and menu bar it is just “Sheep”; the landing page says “Yellow Sheep” where the brand matters. **SheepMacie** is the owner's affectionate coinage; it is better as the CLI (`sheepmacie`) or the internal codename than as the product name, where “Macie” reads like a pet name and hides the job.

If the owner wants **one name everywhere**, use **Yellow Sheep**: it is distinctive, already the brand, and owns the mascot, at the cost of being longer and less descriptive. If the owner wants the **playful** identity, **SheepMacie** is the most ownable/searchable of the three, at the cost of sounding like a toy next to a paid utility.

A useful test: *does the name promise a companion or a warden?* Sheep, Yellow Sheep and SheepMacie all pass. Names built on lock/guard/control/focus-cop fail the product's own philosophy, the same way “Full” would fail if it claimed a P-core pin.

The detailed shortlist and rename mechanics are in `docs/NAMING.md`. Keep the bundle identifier `com.onezion.mac-closed-awake` and the repo `mac-closed-awake` until the identity is final; a display-name change keeps TCC/login-item/settings, a new bundle id resets them.
