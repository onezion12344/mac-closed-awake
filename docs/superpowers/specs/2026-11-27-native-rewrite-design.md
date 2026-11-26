# MacClosedAwake 2.0 — native rewrite (design)

**Date:** 2026-11-27
**Status:** draft for owner review
**Decision:** all-in native. The Electron app is frozen at tag
`electron-1.12.0` — deliberately not `v*` so pushing it can never trigger the
CI release workflow — and stays installable until 2.0 reaches parity.

## 1. Why

Three problems share one root — a browser engine running a menu-bar utility:

1. **Energy.** A persistent Chromium + GPU helper. Measured on this Mac:
   ~20 % of one core with the animated window visible, ~5 % hidden. A native
   menu-bar app is ~0 % when idle; the target is no GPU process at all.
2. **Layout.** Clipping is not a CSS bug to fix once. A fixed-height window
   with nested scrollers and content that grows with data re-breaks every time
   a control is added. Native layout sizes to content and scrolls by default.
3. **Menu bar.** Status-bar control is a first-class requirement now, and
   `NSStatusItem` + `NSMenu` is how that is done natively.

## 2. Product shape

- `LSUIElement` menu-bar app, **macOS 14+**, Apple silicon + Intel.
- **Left-click the status item** → popover: current state, presets
  (30 m / 1 h / 2 h / 4 h), Forever, Restore Sleep, display-awake toggle,
  "Open dashboard…".
- **Right-click** → native menu with the same actions plus Quit.
- **Dashboard window** (resizable, minimum 640 × 600, everything scrolls):
  tabs **Timer · Memory & Heat · Core · Disk · Sleep blockers · Settings**.
- Same visual language (navy / gold / teal) drawn natively. No continuous
  background animation, so there is nothing to pause.

## 3. Architecture

```
mac-closed-awake/
├── Package.swift                 # SwiftPM, macOS 14
├── Sources/
│   ├── MCACore/                  # logic only, no UI (testable)
│   │   ├── Config.swift          # same config.json keys as 1.12
│   │   ├── Licence.swift         # Ed25519, same key + code format
│   │   ├── HelperClient.swift    # /tmp/com.mca.helper.sock, same protocol
│   │   ├── Session.swift         # idle / timed / forever state machine
│   │   ├── Rules.swift           # eco / full / auto, persistence, crash safety
│   │   ├── Focus.swift           # NSWorkspace.frontmostApplication
│   │   ├── Sampler.swift         # footprint, CPU delta, disk, assertions
│   │   ├── Thermal.swift         # thermal state + guard
│   │   ├── Cleanup.swift         # disk scan + cache purge
│   │   └── Nuclear.swift         # shutdown / restart + sudoers
│   ├── MacClosedAwake/           # AppKit shell + SwiftUI views
│   └── mca-helper/               # tiny root-free daemon for pmset
├── Resources/                    # Info.plist, icon, launchd template
├── Tests/MCACoreTests/           # Swift Testing
├── scripts/build-app.sh          # swift build + bundle + ad-hoc sign
├── scripts/test.sh               # Swift Testing wrapper (CLT workaround)
└── scripts/package-dmg.sh        # hdiutil
```

**Unchanged contracts** (this is why the rewrite is affordable):

- `mcp/server.ts` and `skill/SKILL.md` stay as they are. They speak to
  `/tmp/com.mca.helper.sock` and never needed the UI.
- The helper protocol is unchanged: `ENABLE`, `DISABLE`, `STATUS`,
  `LOWPOWER_*`, `SLEEPNOW`.
- Activation codes are unchanged (same Ed25519 public key, same
  `MCA-<payload>.<sig>` format).
- `config.json` keys are unchanged, so `isPro`, `licenseKey`, `isAwake`,
  `remaining`, `batteryProtect`, `sleepGrace`, `forceSleep`,
  `keepDisplayAwake`, `restoreWindow` carry over.
- `core-rules.json` is read as-is; the dashboard shows the same seven rules.

**Helper v3.** Port the 100-line Node helper to a Swift binary
(`~/.mca/mca-helper`, LaunchAgent `com.mca.helper.v3`, same socket path and
protocol). The app boots out v2 only after v3 answers `STATUS`. This removes
the Node-interpreter-discovery problem and drops the helper's footprint.

The installer must also provision the passwordless rule the helper depends on
(`/etc/sudoers.d/…`: `NOPASSWD: /usr/bin/pmset`) through the same one-shot
admin prompt, validated with `visudo -c` before install. On this machine that
rule already exists, but how it was created is undocumented — a fresh Mac
would otherwise install a helper that cannot run `pmset`.

## 4. Feature parity checklist (2.0 is done when all of these pass)

| # | Feature | Acceptance |
|---|---------|-----------|
| 1 | Presets 30 m / 1 h / 2 h / 4 h, Forever, countdown ring | start → status shows remaining; auto-restore at 0 |
| 2 | Crash resume | kill -9 mid-session → relaunch resumes remaining |
| 3 | Quit cleanup | thaw all, promote all demoted pids, `disablesleep 0` |
| 4 | Battery protect ≤ 2 % + 60 s grace | notification, plugging in cancels |
| 5 | Force sleep after critical restore | `SLEEPNOW` fires only when enabled |
| 6 | Display-awake toggle | IOKit display assertion present/absent |
| 7 | Low Power Mode read-only row | matches System Settings |
| 8 | Licence: free 5 apps, Auto Pro, locked over-limit | same behaviour, same keys |
| 9 | Core rules eco/full/auto + focus watcher | front app promoted in < 1 s |
| 10 | Rule persistence + crash safety | relaunch re-applies; stale pids promoted |
| 11 | Memory/heat: footprint, CPU delta, sort, disk warning | numbers match 1.12 |
| 12 | Freeze / thaw / thaw-all | `ps` state `T`, never partial-freeze an app |
| 13 | Sleep blockers + actions | see §5 |
| 14 | Thermal guard | demote at serious, restore on cool/off |
| 15 | Disk scan + cache purge | same candidate list, second-click confirm |
| 16 | Nuclear shutdown / restart | sudoers path works once installed |
| 17 | Helper install / repair | one admin prompt, retry without reinstall |
| 18 | Dashboard frame restore | same window size/position on relaunch |
| 19 | Menu-bar controls | presets, stop, display toggle, dashboard |

## 5. Sleep blockers — the approved actions

- **`caffeinate` rows** → **Stop**. Only offered when the executable path is
  `/usr/bin/caffeinate`; `kill(SIGTERM)`. The man page is the guarantee:
  assertions persist until caffeinate exits.
- **App rows** → **Quit**, with a confirmation sheet. Implemented with
  `NSRunningApplication.terminate()` — the same graceful quit request as
  Dock → Quit, **no AppleScript and no TCC prompt**. An app with unsaved work
  shows its own save prompt and may refuse.
- **Daemon rows (`powerd`, `coreaudiod`, WindowServer …)** → no action. They
  reflect system state, not a stray holder; killing them is harmful and the
  assertion returns immediately.
- **Restore Sleep** in the popover remains the global "let it sleep now"
  (`disablesleep 0`), independent of every assertion.

## 6. Engine notes

- **One state machine.** `idle` / `timed(remaining)` / `forever`. Timers exist
  only while a session exists: 1 s countdown for timed, 5 s reconcile for both
  (macOS can clear `disablesleep` after maintenance/clamshell/thermal sleep).
- **Focus** comes from `NSWorkspace.shared.frontmostApplication` +
  `didActivateApplicationNotification` — authoritative, no `lsappinfo` parsing.
- **Rules**: per-bundle mode; descendants via `proc_listchildpids`;
  `taskpolicy` (same process spawn) as the only lever; verify with
  `PROC_PIDTASKINFO.pti_priority`; `pinned` set for thermal demotions.
- **Sampler**: `proc_listpids` + `proc_pidinfo(PROC_PIDTASKINFO)` for
  footprint and cumulative CPU; instantaneous CPU = delta of cumulative CPU
  time over wall time (same definition as 1.12). Disk via `statfs`.
  Assertions via `IOPMCopyAssertionsByProcess`, falling back to parsing
  `pmset -g assertions`.
- **Thermal** via `ProcessInfo.processInfo.thermalState` +
  `thermalStateDidChangeNotification`.
- **Self-protection** everywhere: never act on our own pid tree, `launchd`,
  WindowServer, Dock, Finder.

## 7. Layout contract (the clipping fix)

- Every dashboard tab is a single `ScrollView`; headers and action bars are
  pinned with `safeAreaInset`. Content never relies on a fixed window height.
- The popover has a fixed width and intrinsic height, capped with a scroll for
  extreme content.
- Acceptance test: at the minimum window size, every control on every tab is
  reachable by scroll (enumerated via the accessibility tree), and the popover
  never exceeds the screen.

## 8. Build, test, release

- **Local build with Command Line Tools only** (no Xcode installed; the disk
  is 94 % full and Xcode would cost ~15 GB). SwiftUI/AppKit compile under CLT;
  Swift Testing needs a documented wrapper: `scripts/test.sh` builds with
  `-F Library/Developer/Frameworks` and places `Testing.framework` on the
  test bundle's rpath. Verified on this machine (Swift 6.2.3, SDK 26.2).
- **CI** runs on a macOS runner with Xcode, so `swift test` there is standard.
- **Bundle**: id `com.onezion.mac-closed-awake`, `LSUIElement = true`,
  version 2.0.0; ad-hoc `codesign --force --deep -s -`; DMG via `hdiutil`.
- **Swap**: quit 1.12 → install 2.0 over `/Applications/MacClosedAwake.app`
  → install helper v3 (one admin prompt) → restore the live session with the
  existing config + `DISABLE` before launch, exactly as the 1.12 reinstall
  procedure does.

## 9. Risks and mitigations

| Risk | Mitigation |
|------|-----------|
| Licence / battery / rules regressions | Port the JS unit vectors into Swift Testing first; keep 1.12 runnable |
| Helper v3 install fails | v2 stays; banner says so; retry path without reinstall |
| Ad-hoc signing + XProtect | Same documented ad-hoc re-sign flow as 1.12 |
| Rewrite drags | Six phases, each runnable; 1.12 stays installed until phase 6 |
| No Xcode locally | CLT-only build/test path verified before phase 1 |

## 10. Phases

1. **Skeleton** — SwiftPM, `MCACore` config + licence + helper client, status
   item, popover with status / Restore Sleep, helper v3 install/repair
   (including the sudoers rule, tested on a clean user account if possible).
2. **Session engine** — presets, forever, countdown, crash resume, quit
   cleanup, display assertion, battery + grace, notifications.
3. **Core** — rules engine, focus watcher, crash safety, Core tab.
4. **Memory & heat** — sampler, freeze/thaw, thermal guard, Memory tab.
5. **Remaining panels** — disk/cleanup, sleep blockers + approved actions,
   settings + licence, nuclear.
6. **Parity & swap** — checklist, energy measurement, DMG, bundle-id swap,
   tag `v2.0.0`.

## 11. Definition of done

- 24 h soak in Forever mode: no missed re-assert; no leaked timers.
- Energy: < 0.1 % CPU idle with the popover closed; no GPU process.
- Every row of §4 demonstrated against the installed app.
- Existing licence key validates; Free/Pro gating identical.
- Every tab passes the §7 clipping test at minimum size.
