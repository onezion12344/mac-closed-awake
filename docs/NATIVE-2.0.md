# Native 2.0

Native 2.0 replaces the Electron app with AppKit + SwiftUI while keeping the
same data files, helper protocol, MCP server and `/sleep-control` skill. The
Electron 1.12 app remains at tag `electron-1.12.0`; it is frozen, not deleted.

## Why

Measured on the development Mac (Apple Silicon, macOS 26):

| | Electron 1.12 | Native 2.0 |
|---|---|---|
| Idle CPU | helper + renderer + GPU process, always resident | **0.0 %** (second `top` sample, window open on Settings) |
| GPU helper | `MacClosedAwake Helper --type=gpu-process` | **none** — zero child processes |
| Resident memory | several hundred MB across processes | **96 MB** |
| Window | fixed 380×690, controls clipped | resizable, `contentMinSize` 640×600, every tab scrolls |

The Electron window carried a dozen infinite CSS animations; the native app
has none. The GPU process existed only to composite them.

## Layout

```
Sources/
├── MCACore/            # no AppKit: logic and system probes
│   ├── Session.swift   # timer engine, persistence, battery guard
│   ├── HelperClient.swift
│   ├── HelperInstaller.swift  # launchd + sudoers provisioning (2.0)
│   ├── Rules.swift     # per-app taskpolicy rules, focus watcher integration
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

`MCACore` is testable without a running app; live tests cover libproc and
taskpolicy because a wrong struct cast or a background-QoS inheritance bug
cannot be caught with a fake.

## Helper

The protocol is unchanged:

- socket `/tmp/com.mca.helper.sock`, mode 0600
- commands `ENABLE`, `DISABLE`, `STATUS`, `LOWPOWER_ON`, `LOWPOWER_OFF`,
  `LOWPOWER_STATUS`, `SLEEPNOW`
- replies `OK`, `0|1`, `ERR`, `ERR: <message>`; 5 s client timeout

What changed is the implementation: a compiled Swift binary at
`~/.mca/mca-helper` under LaunchAgent `com.mca.helper.v3`, instead of
`helper.js` under Node. It runs as the user and reaches privilege only through
`sudo -n` grants:

```
/etc/sudoers.d/mac-closed-awake-native-pmset   <user> ALL=(ALL) NOPASSWD: /usr/bin/pmset
/etc/sudoers.d/mac-closed-awake-shutdown       <user> ALL=(ALL) NOPASSWD: /sbin/shutdown
```

Installation asks for an administrator password **only when a grant is
missing**. Both files are written to `/tmp`, checked with `visudo -cf`, then
installed `root:wheel 0440`. The rule text is base64-encoded into the
`osascript` command, so a username can never inject a second sudoers line.
v2/v1 are retired only at the moment v3 is bootstrapped; if v3 fails to
answer, the installer restores v2 instead of leaving no helper.

`Install / Repair` in Settings re-runs the whole sequence. The app verifies
v3 by polling `STATUS` for up to five seconds before it reports success.

## Nuclear

Order matters, and it is enforced:

1. obtain the shutdown grant (prompt happens before anything is touched)
2. unfreeze every frozen app and restore sleep
3. ask every regular app to terminate; wait five seconds
4. force-terminate stragglers
5. `sudo -n /sbin/shutdown -h|-r now`

Quitting the app itself does **not** restore sleep when this copy never owned
a session. Two builds can share one helper socket; without that guard a dev
copy would send `ENABLE` under the installed app's live Forever session.

## Data compatibility

Paths are unchanged, so upgrading loses nothing:

- `~/Library/Application Support/mac-closed-awake/config.json`
- `core-rules.json`, `core-applied.json`, `frozen.json` beside it
- activation codes verify offline exactly as before

The development bundle id `com.onezion.mac-closed-awake.dev` shares the same
data path on purpose. Set `MCA_CONFIG_DIR=/tmp/...` for throwaway state.

## Build and test

Command Line Tools only; no Xcode install required.

```bash
./scripts/test.sh        # Swift Testing; works around the 2026 CLT packaging
./scripts/build-app.sh   # release .app with bundled helper, ad-hoc signed
./scripts/package-dmg.sh # -> build/MacClosedAwake-<version>.dmg (+ sha256)
./scripts/install-dev.sh # -> ~/Applications/MacClosedAwake Dev.app
```

`swift test` directly needs the workaround in `scripts/test.sh`: the CLT ships
`Testing.framework` outside the default search path and with a broken
Foundation cross-import descriptor. The script copies the framework and drops
the descriptor.

The release build signs the helper first, then the app, and deliberately does
not use `codesign --deep` — deep signing adopts whatever it finds.

CI (`.github/workflows/native-build.yml`) runs on `macos-14`, tests, packages,
and uploads the DMG artifact. It does not publish releases.

## Known limits

- **Eco is a scheduler bias, not a core pin.** `taskpolicy -b` sets background
  QoS; macOS has no API to force a process onto P-cores. “Full” restores the
  OS default.
- **Freeze does not free RAM.** `SIGSTOP` zeroes CPU instantly; pages go cold
  and the compressor/swap reclaim them later.
- **Sleep assertions are read-only.** They belong to the process that took
  them; the panel offers Stop only for `caffeinate` and Quit for user apps.
- **The release DMG is arm64 only.** Building a universal binary would need
  `swift build --arch arm64 --arch x86_64`; the current scripts build for the
  host.
- **Nuclear was not executed end to end during development** — it powers the
  machine off. Its command construction and ordering are unit-tested; the
  real quit/app-termination path has not been exercised.

## Versioning

Native 2.0 starts at `2.0.0`. Continues the same rule as 1.x: every
user-visible fix bumps the version, tag `vX.Y.Z`, CI builds the artifact.
