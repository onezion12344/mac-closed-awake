# MacClosedAwake — Native 2.0

One-click Mac sleep prevention — a normal native app (AppKit + SwiftUI) with
a Dock icon, dashboard window and menu-bar shortcut, a socket helper, an MCP
server and a Claude Code skill. Electron 1.12 is frozen at tag
`electron-1.12.0`; its source still sits at the repo root for reference but is
no longer built or shipped.

## Architecture

```
Sources/
├── MCACore/            # no AppKit: logic and system probes
│   ├── Session.swift   # timer engine, persistence, battery guard
│   ├── HelperClient.swift
│   ├── HelperInstaller.swift  # launchd + sudoers provisioning
│   ├── Rules.swift     # per-app taskpolicy rules keyed by bundle id
│   ├── Sampler.swift   # libproc sampling, SIGSTOP/SIGCONT freeze
│   ├── ProcessModel.swift
│   ├── Thermal.swift
│   ├── DiskCleanup.swift
│   └── Config.swift    # same config.json as 1.12
├── MacClosedAwake/     # AppKit shell
│   ├── AppDelegate.swift   # status item, popover, dashboard, cleanup
│   ├── AppState.swift      # one observable façade for the views
│   └── *Tab.swift          # Timer, Memory & Heat, Core, Disk, Blockers, Settings
└── mca-helper/         # socket daemon (Swift, no Node)
```

`MCACore` is testable without a running app. Live tests cover libproc and
`taskpolicy` because a wrong struct cast or background-QoS inheritance cannot
be caught with a fake.

Three interfaces, one backend:

| Interface | Entry | For |
|-----------|-------|-----|
| **App** | Dock icon / Finder opens the dashboard; status item click → popover; right-click → menu | End users |
| **MCP server** | `bun run mcp/server.ts` | AI agents — sleep, workload declarations and the full app control catalog (`mca_control`/`mca_app_status`) |
| **Skill** | `/sleep-control` | Claude Code — natural language → MCP calls |

The app is a regular foreground app (`LSUIElement = false`): launching it
opens the dashboard, closing the window keeps it running, and clicking the
Dock icon reopens it. The dashboard is draggable/edge-resizable and also takes
**Ctrl + −** / **Ctrl + =** for ten-percent keyboard resizing. With Stage Manager enabled, macOS scales background app
windows into thumbnails; AppKit/AX still report the real 1001×896 frame, so a
small WindowServer capture of a background window is not a sizing defect.

## Helper

Protocol unchanged from 1.12:

- socket `/tmp/com.mca.helper.sock`, mode 0600
- commands `ENABLE`, `DISABLE`, `STATUS`, `LOWPOWER_ON`, `LOWPOWER_OFF`,
  `LOWPOWER_STATUS`, `SLEEPNOW`
- replies `OK`, `0|1`, `ERR`, `ERR: <message>`; 5 s client timeout
- every `pmset` call is capped at 4 s and its process tree is killed on expiry,
  so a stalled power daemon becomes an `ERR` instead of a dead connection
- status reads run unprivileged; only mutations use the sudoers grant
- the daemon ignores `SIGPIPE`; a timed-out client closing its socket must not
  take the helper down with it
- the LaunchAgent uses `ProcessType Standard`, not `Background`, so power
  commands are not throttled to background QoS in Low Power Mode
- `AppState.refreshHelper` is single-flight; overlapping 3 s polls cannot queue
  behind one stalled status call

Native 2.0 ships a compiled Swift helper at `~/.mca/mca-helper` under
LaunchAgent `com.mca.helper.v3` (v2 = `com.mca.helper.v2` + `~/.mca/helper.js`,
legacy v1 = `com.mca.helper`). It runs as the user and reaches privilege only
through two grants:

```
/etc/sudoers.d/mac-closed-awake-native-pmset   <user> ALL=(ALL) NOPASSWD: /usr/bin/pmset
/etc/sudoers.d/mac-closed-awake-shutdown       <user> ALL=(ALL) NOPASSWD: /sbin/shutdown
```

Rules are written to `/tmp`, checked with `visudo -cf`, then installed
`root:wheel 0440`; the payload is base64-encoded into the `osascript` command
so a username cannot inject a second sudoers line. An admin prompt appears only
when a grant is missing. v2/v1 are retired only when v3 bootstraps; a failed
bootstrap restores v2. Settings → Install / Repair re-runs the sequence and
polls `STATUS` for up to 5 s before reporting success.

## Session invariants

- **Persist, then DISABLE.** Config is written before the helper call, so a
  crash cannot lose the fact that sleep is disabled.
- **A stop always wins.** `generation` is bumped by every stop; an in-flight
  start re-checks it after `DISABLE` and compensates with `ENABLE` rather than
  leave sleep disabled with no session owning it.
- **Idle quit sends nothing.** A dev copy shares the socket with the installed
  app; quitting the copy must not restore sleep under the app that owns the
  live session. `SessionStore.shutdown()` returns early when idle.
- **Stale-flag cleanup** runs on idle resume, but only when `MCA_CONFIG_DIR` is
  unset. A smoke copy must never clear the installed app's flag.
- **Battery guard** re-checks idle before and after every await; a stop during
  the power read cannot orphan a grace timer.
- **Always restore on quit**: frozen apps thawed, `taskpolicy` rules promoted,
  sleep restored when this copy owns the session.

## Core control

macOS has no cpuset/taskset. The only lever is QoS via `/usr/sbin/taskpolicy`:

| Action | Command | Meaning |
|--------|---------|---------|
| Eco | `taskpolicy -b -p <pid>` | background QoS; biased to E-cores |
| Full | `taskpolicy -B -p <pid>` | restores the OS default |

You cannot force P-cores: `taskpolicy -c` only accepts
`utility|background|maintenance`. No root is needed for same-uid processes.
Background QoS is inherited by children. The process tree is built from a
full parent map (`proc_listpids` + `PROC_PIDTBSDINFO`), not
`proc_listchildpids`: on current macOS that call returns a pid count rather
than a byte count, and the old byte arithmetic silently dropped three of
every four children. The tree is re-walked on every 2 s tick so helpers an
app spawns after the rule is set still get the mode. Rules persist in
`core-rules.json`, are keyed by `CFBundleIdentifier` (never a display name).
Demoted pids are recorded in `core-applied.json`. Startup promotes them in a
background task before any rule is applied, so a force-killed run cannot
strand an app in background QoS, and a large file cannot block the window.
`taskpolicy` waits on a termination handler rather than `waitUntilExit()`:
the latter services a run loop and costs ~60 ms per spawn, which made a
77-pid restore take five seconds.

The live core badge follows the bundle's own executable. Helper processes
are not a verdict on the rule: hidden Chromium/CEF renderers (WeChat's
mini-program hosts, Electron renderers) put themselves into background QoS
and no `taskpolicy -b/-B/-t` call lifts them, so an aggregate badge pinned
every such app at `partial` forever. Binary rows with no bundle keep the
aggregate eco/partial/full rule.

**Focus** comes from `NSWorkspace.shared.frontmostApplication?.bundleIdentifier`
for the app, and `lsappinfo` for the watcher. The `(in front)` marker inside
`lsappinfo list` is not authoritative; match the ASN from `lsappinfo front`
first. No Accessibility permission is involved.

Licence split, enforced in the main process (not just the renderer):

| | Free | Pro |
|---|---|---|
| Assigned apps | 5 | unlimited |
| Full / Eco | yes | yes |
| Auto (Eco while not frontmost) | — | yes |

There is no global "auto for background apps" switch. Over-limit rules left by
a downgraded install are shown `locked`, not silently enforced. `tier`/`ts` in
an activation code are ignored; the gate is the boolean `isPro`.

## Focus Shield

The Focus tab blocks or hides selected apps during a focus session. It is
friction, not a security boundary: quitting MacClosedAwake ends the session,
and an admin can undo a vault by moving the bundle back.

- **Block** adds the bundle id to `focus-shield.json`. While a session is
  active, `FocusController` observes
  `NSWorkspace.didActivateApplicationNotification`; a blocked app is hidden and
  a borderless `NSPanel` at `.screenSaver` level asks a math, wait, or typing
  challenge. Passing grants a per-app grace window (default 5 minutes);
  “Give up” keeps it hidden.
- **Vault** quits the app, moves its `.app` bundle to `<config>/vault`, writes
  `vault-manifest.json`, and runs `lsregister -u` on the original path.
  Restoring requires the same challenge, then moves the bundle back and runs
  `lsregister -f`. Only user-installed apps under `/Applications` or
  `~/Applications` are eligible; Apple/system apps (`/System/Applications`,
  `com.apple.*`) are block-only. The core refuses roots, non-`.app` paths,
  nested bundles, and symlink escapes; `preflightVault` runs before the app is
  quit. Bundles are never deleted.
- Session state persists; grace does not. Quitting stops and saves the
  session. There is no watchdog and no Screen Recording, Accessibility, or
  Automation permission.
- Data: `focus-shield.json`, `vault-manifest.json`, `vault/` beside
  `config.json`; `MCA_CONFIG_DIR` redirects all of them.

## Memory & Heat

- **Memory** is `phys_footprint` from `proc_pid_rusage` in a compiled probe
  (`footprint_probe.c`, compiled into userData on first use). `ps -o rss` reads
  ~3× low; `top -o mem` costs 0.8–11.5 s. The probe is ~350 ms flat.
- **CPU is a delta**, not `ps -o pcpu` (a lifetime average). The panel keeps
  the previous cumulative `ps -o time=` per pid and divides by wall time;
  `cpuExact: false` marks the first sample.
- **Frozen state is read from the kernel** (`ps` state `T` / probe `SSTOP`),
  never from bookkeeping. Freeze zeroes CPU immediately; it does not free RAM.
- **Grouped by outermost `.app`**; partially freezing helpers wedges an app.
- **Heat**: disk pressure from `statfs`; sleep assertions are read-only
  (they belong to the process that took them); the thermal guard demotes up to
  three background apps ≥8 % CPU at `serious`/`critical`, skipping the front
  app and any app with a rule.
- **Panel work follows the visible tab.** The sampler runs only while Memory &
  Heat is selected and the dashboard is on screen and not occluded; closing,
  minimising or covering the window stops it. The Disk scan and the sleep
  assertion read start on first selection of their tab, not at launch — the
  disk scan alone runs four `du` processes over tens of gigabytes of caches.
- **Animations**: the native app has none. The 1.12 animation-policy setting is
  read for compatibility and otherwise unused.

## Data compatibility

Paths are unchanged from 1.12:

- `~/Library/Application Support/mac-closed-awake/config.json`
- `core-rules.json`, `core-applied.json`, `frozen.json` beside it
- activation codes verify offline exactly as before

The dev bundle `com.onezion.mac-closed-awake.dev` shares the same data path on
purpose. Set `MCA_CONFIG_DIR=/tmp/...` for throwaway state.

## Build, test, release

```bash
./scripts/test.sh        # Swift Testing; 2026 CLT needs the bundled workaround
./scripts/build-app.sh   # release .app, helper bundled, ad-hoc signed
./scripts/package-dmg.sh # build/MacClosedAwake-<version>.dmg (+ sha256)
./scripts/install-dev.sh # ~/Applications/MacClosedAwake Dev.app
```

Run integration tests at normal QoS (`taskpolicy -B -p $$ ./scripts/test.sh`):
the Bash shell itself starts at `pri=4`, and children inherit it, which breaks
"a fresh process is not demoted" assertions.

The release signs the helper first, then the app, and never uses
`codesign --deep`. CI (`.github/workflows/native-build.yml`) runs on `v2.*`
tags and `workflow_dispatch`, tests, packages, and uploads the DMG artifact; it
does not publish releases.

**Every user-visible fix bumps the version.** Patch for a fix, minor for a
feature. Version lives in `Resources/Info.plist` (and the packaging script
reads it). Release flow:

```bash
git tag vX.Y.Z && git push origin master --tags
```

The installed copy at `/Applications/MacClosedAwake.app` is separate; rebuild,
then replace it so the running copy matches.

## Known limits

- Eco is a scheduler bias, not a core pin; Full is the OS default.
- Freeze does not free RAM; sleep assertions are read-only.
- The prebuilt DMG is arm64 only.
- Nuclear is unit-tested and its ordering enforced; the full power-off path was
  not exercised end to end during development.

Reply in English in this repo.
