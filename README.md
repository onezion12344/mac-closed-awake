# MacClosedAwake

<p align="center">
  <img src="icon.svg" width="128" height="128" alt="MacClosedAwake icon">
</p>

<h3 align="center">Close the lid. Stay awake.</h3>

<p align="center">The yellow sheep keeps your Mac running — lid closed, no external display, no sleep.</p>

<p align="center">
  <img src="landing/demo.gif" alt="MacClosedAwake Demo" width="400">
</p>

## Why?

You're vibe coding with Claude Code, Cursor, or Copilot. A 2-hour build is running. You close your lid to go grab coffee. **Everything dies.**

Not anymore.

## Features

- ⚡ **Lid-close safe** — stays awake even when MacBook lid is closed
- 🧊 **Low Power Mode + awake, together** — long headless runs stay cool (LPM no longer conflicts with keep-awake)
- ⏱️ **Timed** — 30min / 1h / 2h / 4h / 8h / 12h presets
- ♾️ **Forever mode** — stays on until you manually stop
- 🔋 **Battery protection (≤2%)** — auto-restores sleep before the battery dies, so shutdown is clean (no errors)
- 😴 **Force sleep at ≤2%** — sleeps instantly at critical battery; next boot needs no "charge to 1%" dance — plug in (even 5V1A) and power on
- 🪟 **Resizable window** — drag it to any size, or use **Ctrl + −** / **Ctrl + =** to step it down or up; contents scroll instead of getting clipped
- ☢️ **NUCLEAR (Shut Down / Restart)** — macOS doesn't auto-kill hung apps on reboot like Windows does. Nuclear gracefully quits every app, force-quits stragglers, then shuts down or reboots. 🎉 **Easter egg hidden next to it** — enable the "Countdown show" toggle and confirm: fullscreen 5→0 alarm + ticks before the machine goes dark.
- 🔄 **Auto-restore** — sleep re-enabled automatically when timer ends
- ❄️ **Memory & frozen apps** — every app's real memory footprint (the number Activity Monitor shows), sorted. Hit **Pause** to freeze a runaway app with `SIGSTOP`: CPU drops to 0 instantly, resume mid-operation with no data loss. Honest about what freezing does *not* do — it doesn't hand its RAM back; macOS only compresses/swaps those pages later.
- ⚙️ **Core control** — steer each app's scheduler toward the efficiency cores. Background builds stay on E-cores (cooler, less battery) while the app you're using keeps the OS default for the P-cores. Eco is a scheduler bias, not a hard pin, and Full means the OS default — macOS has no way to force P-cores. Free covers 5 apps with manual Full/Eco; Pro adds Auto (Eco while not frontmost).
- 🪟 **Normal app + menu bar shortcut** — Dock icon and dashboard on launch; the tray icon opens a quick popover
- 🔐 **No password prompts** — install helper once, done forever

## Perfect for

- **Vibe coding sessions** — Claude Code, Cursor, Copilot running overnight
- **Long builds** — Xcode, Gradle, CMake compiling while you sleep
- **Deployments** — Vercel, Railway, Cloudflare deploys mid-lid-close
- **Training runs** — Local LLM fine-tuning, model training
- **Downloads** — Large files transferring, can't afford sleep interruption

## How it works

```
pmset -a disablesleep 1   # prevent sleep (via privileged helper)
pmset -a disablesleep 0   # restore normal
```

A small helper runs under launchd, listening on a Unix socket. It reaches
privilege only through two `sudoers.d` grants installed once, so the app never
prompts again. Native 2.0 replaced the Electron shell with AppKit + SwiftUI:
measured idle CPU is 0.0 % with no GPU helper process, and the dashboard is
resizable with every tab scrolling. See [docs/NATIVE-2.0.md](docs/NATIVE-2.0.md)
for the measurements and the helper protocol.

## Install

### Homebrew (recommended)

```bash
brew tap onezion12344/mac-closed-awake
brew install --cask mac-closed-awake
```

### DMG

Download the latest `.dmg` from [Releases](https://github.com/onezion12344/mac-closed-awake/releases).

### Build from source

Command Line Tools only; no Xcode install required.

```bash
git clone https://github.com/onezion12344/mac-closed-awake.git
cd mac-closed-awake
./scripts/test.sh        # Swift Testing
./scripts/build-app.sh   # release .app with bundled helper
./scripts/package-dmg.sh # build/MacClosedAwake-<version>.dmg
./scripts/install-dev.sh # ~/Applications/MacClosedAwake Dev.app
```

## System Requirements

- macOS 14+
- Apple Silicon or Intel (the prebuilt DMG is arm64 only)
- Admin password (required once to install helper)

## License

PolyForm Noncommercial 1.0.0 — source-available for noncommercial use.
Commercial use requires a separate written licence; see `COMMERCIAL.md` and
`NOTICE`.
