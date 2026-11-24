# Sleep Control

One-click Mac sleep prevention — Electron app + MCP server + Claude Code skill.

## Architecture

```
sleep-control/
├── main.js          # Electron main process
├── core.js          # per-app scheduler policy (taskpolicy), rules, focus watcher
├── memory.js        # per-app footprint + SIGSTOP/SIGCONT freeze
├── footprint_probe.c# libproc probe, compiled at first run into userData
├── preload.js       # Secure bridge (contextBridge)
├── index.html       # Web control panel
├── test/            # node --test: core logic + live taskpolicy integration
├── mcp/server.ts    # MCP stdio server (Bun)
├── skill/SKILL.md   # Claude Code skill — auto-configures MCP
└── .github/workflows/build.yml  # CI build macOS .dmg
```

## Memory panel (v1.8.0)

Measured, not assumed — these numbers came from running the code:

| Source | Reports | Cost on this machine |
|--------|---------|----------------------|
| `ps -o rss` | resident set only — **3× low** (762 MB vs 2164 MB for one pid) | ~100 ms |
| `top -o mem` | `phys_footprint` (correct) | **0.8 s idle → 11.5 s loaded** |
| `footprint_probe.c` | `phys_footprint` via `proc_pid_rusage` | **~350 ms flat** |

So: `ps` for path/cpu/state, the native probe for memory, merged by pid. The
probe is compiled into `userData` on first use (no binary in the repo → nothing
to sign); if no compiler exists it degrades to `top`.

Key invariants for this panel:

- **Freeze ≠ free RAM.** `SIGSTOP` zeroes CPU immediately; the pages only go
  cold and the compressor/swap reclaim them later. There is no macOS API to
  push one process out of memory. The UI says this out loud.
- **`purge` is not a memory tool.** Its own manpage: "It does not affect
  anonymous memory that has been allocated through malloc, vm_allocate, etc."
  It empties the disk buffer cache only.
- **Frozen state is read from the kernel** (`ps` state `T` / probe status `SSTOP`),
  never from our own bookkeeping.
- **Grouped by outermost `.app`** — partially freezing an app's helpers wedges it.
- **Self-protection**: own pid + every ancestor, plus `NEVER` (WindowServer,
  Dock, Finder, launchd, …) are refused. Verified: freezing `Finder` returns
  `ok=false`.
- **Always thaw on quit** (`doCleanup`) and **before Nuclear** — a stopped
  process cannot receive the graceful SIGTERM, so Nuclear would skip to
  force-kill and silently lose the app's unsaved-work prompt.
- **Crash safety**: `frozen.json` is replayed at startup, so a previous run
  that died cannot leave someone's app frozen.
- `kill -9` still works on a stopped process (verified: state `TN` → gone),
  so a frozen app is never unkillable.

Three interfaces, one backend:

| Interface | Entry | For |
|-----------|-------|-----|
| **Electron app** | Click GUI buttons | End users — menu bar, timed presets |
| **MCP server** | `bun run mcp/server.ts` | AI agents — `sleep_disable/…` tools |
| **Skill** | `/sleep-control` | Claude Code — natural language → MCP calls |

All three call `sudo pmset -a disablesleep 1/0` via `osascript` admin prompt.

## Core control (v1.10.0)

macOS has **no cpuset/taskset**. The only lever is QoS through
`/usr/sbin/taskpolicy`:

| Action | Command | Meaning |
|--------|---------|---------|
| Eco | `taskpolicy -b -p <pid>` | `PRIO_DARWIN_BG`; scheduler biases to E-cores |
| Full | `taskpolicy -B -p <pid>` | restores the OS default |

- **You cannot force P-cores.** `taskpolicy -c` only accepts
  `utility\|background\|maintenance` — it clamps down. `user-interactive` and
  `default` are rejected. "Full" is the OS default, and the UI says so.
- **No root needed** for same-uid processes, so this never touches the helper.
- **Background QoS is inherited** by child processes; existing helpers are
  covered by walking the ppid tree once per bundle.
- **Focus comes from `lsappinfo list`** (`(in front)`, `bundleID`, `pid`,
  `type="Foreground|UIElement|BackgroundOnly"`). No Accessibility or Automation
  permission prompt, unlike AppleScript/System Events.
- **Live state is kernel truth**: `footprint_probe.c` now also prints
  `pti_priority` from `proc_pidinfo(PROC_PIDTASKINFO)`; the Memory panel marks
  a row `eco` / `partial` from that, never from our rule book. Do **not** use
  `ps -o pri` for the UI — it is a live thread priority and drifts (0/4/7/25/31).
- **Everything is restored on quit** (`core.restoreAll()` in `doCleanupOnce`).
  A demoted process still runs, but the user would lose the only UI that can
  undo it.
- **Rules persist** in `core-rules.json` and are re-applied by a 2 s watcher
  when an app relaunches. The watcher early-returns when there is nothing to
  enforce, so an idle app costs no process scans.
- **Crash safety**: demoted pids are recorded in `core-applied.json`;
  `init()` promotes them synchronously before the watcher starts, so a run
  that was force-killed cannot leave an app stranded in background QoS.
  `restoreAll()` on quit clears the file.
- **Grouping**: one row per outermost `.app`; the Memory panel's
  pid group is mapped to a bundle via `bundleForPids`, never a helper's bundle.

Licence split, enforced in the main process (not just the renderer):

| | Free | Pro |
|---|---|---|
| Assigned apps | 5 | unlimited |
| Full / Eco | yes | yes |
| Auto (Eco while not frontmost) | — | yes |
| Master "Auto for background apps" | — | yes |

Over-limit rules left by a downgraded install are **promoted and shown
`locked`**, not silently enforced. `tier`/`ts` in the activation code are still
ignored — see the licensing note above — so the gate is a boolean `isPro`.

Run the tests with `npm test` (`node --test test/*.test.js`; the directory form
trips Node's ESM loader). The integration tests spawn real busy loops and apply
real `taskpolicy`; run them at low priority (`nice -n 19 npm test`) when the
machine is in use.

## MCP Registration

```bash
claude mcp add sleep-control --transport stdio -- /opt/homebrew/bin/bun run ~/Projects/sleep-control-app/mcp/server.ts
```

## Dev

```bash
npm install
npm start        # Launch Electron app
```

## Build

```bash
npm run build    # → dist/Sleep Control-1.0.0.dmg
```

GitHub Actions auto-builds on `v*` tags.

## Versioning & Releases

**Every user-visible fix/feature bumps the version.** Users see "an update" whenever an issue is fixed, so there must be a new release each time.

- Patch version (`x.y.<z>`): a bug fix → e.g. `1.2.0` → `1.2.1`
- Minor (`x.<y>.0`): new feature/behavior → e.g. `1.1.0` → `1.2.0`
- Files to bump together: `package.json` `"version"` (Electron reads this via `app.getVersion()` — the footer version display is dynamic now)
- Release flow:
  ```bash
  npm version <major|minor|patch>   # bumps package.json + tags vX.Y.Z + commits
  git push origin master --tags     # CI builds & uploads release assets
  ```
  Or manually: edit `package.json` version → commit → `git tag vX.Y.Z` → `git push origin master --tags`
- CI (`.github/workflows/build.yml`) auto-builds the .dmg/.zip and creates a GitHub Release on every `v*` tag. After pushing the tag, verify `gh run list` succeeded and the release exists.
- The locally installed app at `/Applications` is separate — after a version bump, rebuild + reinstall locally to stay in sync (`npm run dist` → mount DMG → `ditto` to `/Applications`).

**Release checklist when finishing a fix:**
1. Bump version (patch for fixes)
2. Commit the fix + version bump
3. Tag `vX.Y.Z` and push tag (triggers CI release)
4. Rebuild + reinstall locally so the running copy matches
