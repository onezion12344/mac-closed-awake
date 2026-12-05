# MacClosedAwake

<p align="center">
  <img src="icon.svg" width="128" height="128" alt="MacClosedAwake icon">
</p>

<h3 align="center">Close the lid. Stay awake.</h3>

<p align="center">The yellow sheep keeps your Mac running — lid closed, no external display, no sleep.</p>

<p align="center">
  <img src="landing/demo.gif" alt="MacClosedAwake Demo" width="400">
</p>

<p align="center">
  <a href="https://onezion12344.github.io/mac-closed-awake/#video"><b>▶ Watch the 48-second launch film — Core scheduling for Claude Code and Codex</b></a>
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
- 🔔 **Low-battery alerts** — choose 10%, 5% or 3% reminders; the 2% critical alert is always sent and its wording follows your protections. **One-minute grace** is indented under Force sleep and only exists when that is on.
- 🪟 **Resizable window** — drag it to any size, or use **Ctrl + −** / **Ctrl + =** to step it down or up; contents scroll instead of getting clipped
- 📌 **Centred Timer + pin** — the timer and session controls stay at the centre of the page when the window is resized, and the pin button keeps the dashboard above other apps so the core timer stays in front
- ☢️ **NUCLEAR (Shut Down / Restart)** — macOS doesn't auto-kill hung apps on reboot like Windows does. Nuclear gracefully quits every app, force-quits stragglers, then shuts down or reboots. 🎉 **Easter egg hidden next to it** — enable the "Countdown show" toggle and confirm: fullscreen 5→0 alarm + ticks before the machine goes dark.
- 🔄 **Auto-restore** — sleep re-enabled automatically when timer ends
- ❄️ **Memory & frozen apps (Pro)** — every app's real memory footprint (the number Activity Monitor shows), sorted. **Freeze** sends `SIGSTOP` to the app and its whole child tree — terminal sessions, shells and agent processes included — so CPU drops to 0 instantly, and a static ice layer is clipped to the part of the app that is actually visible — it follows the app into full-screen, stays on it in the background without ever frosting the app in front, and shows a **Frozen in MacClosedAwake** hint with an **Unfreeze** pill (click to melt it). Choose the look and behaviour in **Workload → Settings**: Frost, Edge or Glass; frontmost-only or always; and a Melt, Fade or None unfreeze animation. A frozen app cannot answer its own Dock icon, so **recovery lives on the MacClosedAwake Dock icon**: a count badge and a right-click menu listing every frozen app with **Unfreeze**, plus the same list in the menu bar popover. (Drawing directly on another app’s Dock icon would require Accessibility; the core app still asks for no such permission.) **Binary rows also name who started them** — `via zsh · Orca Agents`, or `via launchd` for a daemon. **Unfreeze** resumes the tree, and a record is kept until every process actually answers. **Kill** is the gentler force quit: SIGTERM first, SIGKILL only after two seconds. Honest about what freezing does *not* do — it doesn't hand its RAM back; macOS only compresses/swaps those pages later.
- ⚙️ **Core control** — steer each app's scheduler toward the efficiency cores. Background builds stay on E-cores (cooler, less battery) while the app you're using keeps the OS default for the P-cores. Eco is a scheduler bias, not a hard pin, and Full means the OS default — macOS has no way to force P-cores. Free covers 5 apps with manual Full/Eco; Pro adds Auto plus Memory, Focus, Disk and unlimited rules.
- 🛡️ **Focus Shield (Pro)** — pick the apps that derail you and choose **Block** (hidden whenever you open it — no session required) or **Vault** (bundle moved out of Launch Services, restorable later). Reopening one brings a math, wait, or typing challenge — not a password, and no Accessibility or Screen Recording permission. Vaulting is limited to user-installed apps; Apple/system apps are block-only, and bundles are never deleted.
- 🧹 **Disk cleanup (Pro)** — scans rebuildable caches from known apps and dev tools, shows their real size, and deletes only what the owning tool can rebuild — never chat history or models.
- 🪟 **Normal app + menu bar shortcut** — Dock icon and dashboard on launch; the tray icon opens a quick popover
- 🔐 **No password prompts** — install helper once, done forever

## Pricing

| Plan | Price | Includes |
| --- | --- | --- |
| **Free** | `$0` | Lid-close keep-awake, timers, Forever, 5 manual Eco/Full rules, battery and thermal protection |
| **Pro** | `$19.99` one-time (launch `$12.99`) | Everything in Free, Memory (freeze / kill / process trees), Focus Shield, Disk cleanup, Auto and agent-native rules, unlimited rules, 2 Macs, 12 months of updates |
| **Lifetime** | `$49.99` one-time (launch `$34.99`) | Everything in Pro, lifetime updates, 3 Macs, priority support, credits |

Checkout is Paddle (merchant of record). The app verifies the Ed25519 license offline. A license keeps working after its updates window; only new builds stop being included.

## Focus Shield

<p align="center">
  <img src="docs/images/focus-tab.png" width="640" alt="MacClosedAwake Focus tab — Block or Vault distracting apps, unlocked by a challenge">
</p>

Pick an app and choose **Hide**, **Block** or **Vault**:

- **Hide** sends it away whenever it opens, with **no challenge** — the light “just get it out of the way” mode. The Dock icon stays; switch the rule to Off to use it again.
- **Block** hides it and asks for a math, wait or typing challenge. The challenge is the unlock; pick Wait or Type in Challenge & grace if math isn’t for you.
- **Vault** quits it, moves **only the `.app` bundle** into a hidden vault and unregisters it from Launch Services. Your documents, settings and app data stay where they are; Restore moves the bundle back.

A session is only an optional timer; the rules apply without one. Passing a Block challenge grants a per-app grace window (default five minutes); “Give up” keeps it hidden.

Only user-installed apps under `/Applications` and `~/Applications` can be vaulted; Apple
and system apps are block-only. Bundles are never deleted. Blocking works while
MacClosedAwake is running; the block list survives a relaunch.

## Core control

<p align="center">
  <img src="docs/images/core-tab.png" width="640" alt="MacClosedAwake Workload tab — each app row carries its Full/Eco/Auto rule">
</p>

Agents don't run as one process. Claude Code spawns node, ripgrep and tsserver; Codex
spawns its own tree; a build adds workers. macOS schedules all of them with the same
priority, so the app you're looking at competes with the one thinking in the background.

The **Workload** tab assigns a core rule to the **app**, not a PID. The rule lives in a dedicated **Core** column beside the live kernel badge; a bare binary (for example `claude.exe`) cannot own a bundle rule, so its Core cell shows and edits the rule of the app that launched it — setting it there steers the whole terminal session. **Default** means no preference: it removes the rule and lets macOS schedule the app normally. Eco runs `taskpolicy -b` on the app
and every helper it spawns (background QoS, biased to the efficiency cores); Full runs
`taskpolicy -B` and restores the OS default. Auto (Pro) follows the front app: front →
Full, background → Eco. Manual rules are free for five apps.

macOS has no cpuset, so Eco is a scheduler bias, not a hard pin. Full means "not demoted",
not "pinned to P-cores".

### Agent-declared budgets

Workload also lists Claude Code, Codex and OpenCode sessions. A rule can target
one session, a project folder, or a whole harness — and an agent can declare its
own budget before it fans out:

```json
{"mode":"eco","project":"/path/to/repo","max_concurrent":2,"ttl_seconds":3600}
```

Use `mca_declare_workload` / `mca_clear_workload` / `mca_list_workloads` from
the MCP server. The declaration is written atomically to `agent-intents.json`
and read on the 2 s agent tick. A manual rule always wins; an expired declaration
restores its pids. `maxConcurrent` is advisory — macOS has no per-process CPU
quota — so the row shows what the agent promised but never kills a worker.
There is no beta label now that the agent side exists; Auto for agent sessions
is the remaining follow-up.

### Every control is an MCP tool

The app also serves a same-user Unix socket (`control.sock`, mode 0600). The MCP
server reads the app's capability catalogue, so the whole control surface is
callable by an agent, not just sleep and workload:

- `mca_app_status` — session, config, helper, power, thermal, rules, agents,
  focus, memory summary and frozen list.
- `mca_session_start` / `mca_session_stop`; `mca_config_get` / `mca_config_set`.
- `mca_rules_list` / `mca_rule_set` / `mca_rule_remove`.
- `mca_workload_snapshot`, `mca_freeze_app`, `mca_unfreeze_app`,
  `mca_unfreeze_all`, `mca_kill_app`.
- `mca_agent_sessions`, `mca_agent_rule_set`, `mca_agent_rule_clear`, plus the
  workload declaration tools.
- `mca_focus_status` / `mca_focus_apps` / `mca_focus_start` / `mca_focus_stop` /
  `mca_focus_set_challenge` / `mca_focus_set_grace` / `mca_focus_set_app_mode` /
  `mca_focus_restore`.
- `mca_disk_scan` / `mca_disk_delete` / `mca_disk_purge`.
- `mca_blockers_list` / `mca_blocker_stop`.
- `mca_licence_status` / `mca_licence_activate` / `mca_licence_deactivate`.
- `mca_helper_status` / `mca_helper_install`; `mca_nuclear`;
  `mca_open_tab`; `mca_quit`.
- `mca_capabilities` lists the catalogue; `mca_control` runs any command
  directly.

Destructive commands keep their UI guards: `mca_kill_app`, disk delete/purge,
blocker stop, Vault and quit need `confirm: true`; Nuclear needs the exact
`confirm: "shutdown"` or `"restart"`. Focus restore still presents the in-app
challenge. See `docs/MCP-CONTROL.md`.

## Liquid Glass

The app uses one translucent material across cards, buttons, toggles, the
sidebar and the segmented rule controls. The selection is a gold glass pill
that slides with a restrained spring; Reduce Transparency and Reduce Motion
fall back to a solid, immediate state. The dense process table stays flat on
purpose so numbers remain easy to scan. See `docs/LIQUID-GLASS.md`.

## Workload, explained

The Workload table is dense on purpose; here is what every control means.

| What you see | What it means |
|---|---|
| **Memory** | The same memory Activity Monitor reports (phys_footprint), not the smaller RSS figure. |
| **CPU** | A live delta between samples, so an app that burned a core an hour ago does not look busy forever. |
| **Procs** | How many processes belong to that row. |
| **live eco / full / partial** | What the kernel is doing right now. `partial` means the app's helpers have mixed priorities. |
| **Eco** | Bias the app and its helpers to the efficiency cores. Cooler, less battery. |
| **Full** | Restore the normal macOS scheduler. This is **not** a performance-core pin — macOS has no API for that. |
| **Auto** | Eco in the background, Full in front. Part of Pro. |
| **Default** | No preference: removes the rule and returns the app to the normal macOS scheduler. The live badge still shows what the kernel is doing. |
| **follows Orca** | A bare binary (for example `claude.exe`) has no app bundle, so it inherits the rule of the app that launched it. Set that app's rule from the same menu. |
| **Freeze / Unfreeze** | Pauses the app and every child process. CPU drops to zero; **memory stays**. Unfreeze resumes the whole tree. A frozen app cannot answer its own Dock icon — recover it from Workload, the MacClosedAwake Dock menu, or the menu bar. |
| **Unfreeze All** | Resumes every frozen app at once. |
| **Kill** | Asks the app to quit, then force-quits only what is left after two seconds. Unsaved work can be lost. This is the only destructive action. |
| **?** | Opens the same explanation inside the app, next to the table. |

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

## Monetization setup (owner)

Sandbox-first. Nothing in this section is a secret you commit: price IDs and the
Paddle client token are public; the signing key, webhook secret and API key live
only in Cloudflare Worker secrets.

The Worker source lives in [`worker/`](worker/) in this repo. No separate
`mca-license` repo is required.

### 1. Create the Paddle account and prices

1. Create a Paddle account and open **Sandbox** first.
2. **Catalog → Products**: create `MacClosedAwake Pro` and
   `MacClosedAwake Lifetime` as **one-time** prices in USD.
   - Pro: start at the launch price `$12.99` (regular `$19.99`)
   - Lifetime: start at the launch price `$34.99` (regular `$49.99`)
   - After launch, create the regular prices and swap the two IDs. The landing
     page keeps the regular price crossed out as the anchor.
3. Copy each price ID (starts with `pri_`).

### 2. Fill the public landing config

Edit [`landing/assets/pricing.js`](landing/assets/pricing.js) (added in the landing PR):

| Value | Where it comes from |
| --- | --- |
| `PADDLE_CLIENT_TOKEN` | Paddle → Developer Tools → Authentication → client-side token (`test_…` in sandbox, `live_…` live) |
| `PRICE_ID_PRO` | Pro price ID (`pri_…`) |
| `PRICE_ID_LIFETIME` | Lifetime price ID (`pri_…`) |
| `PADDLE_ENV` | Keep `sandbox` until a sandbox purchase works end to end |

The buttons stay disabled while any `REPLACE_WITH` placeholder remains. The
success and cancel pages are `landing/thanks.html` and `landing/cancel.html`.

### 3. Configure the Worker

Set the non-secret vars in [`worker/wrangler.jsonc`](worker/wrangler.jsonc):

| Var | Value |
| --- | --- |
| `PADDLE_ENV` | `sandbox` or `production` |
| `PRICE_ID_PRO` | same Pro price ID as the landing page |
| `PRICE_ID_LIFETIME` | same Lifetime price ID |
| `EMAIL_PROVIDER` | `resend`, `postmark` or `none` |
| `EMAIL_FROM` | verified sender, e.g. `MacClosedAwake <licenses@yourdomain>` |

Set the secrets with `wrangler secret put` (or `bash scripts/deploy-worker.sh`):

| Secret | Value |
| --- | --- |
| `MCA_PRIVATE_KEY` | Ed25519 PKCS8 private key PEM (never commit it) |
| `PADDLE_WEBHOOK_SECRET` | Paddle → Developer Tools → Notifications → notification secret |
| `PADDLE_API_KEY` | Paddle → Developer Tools → Authentication → API key (used to read the buyer email) |
| `ADMIN_TOKEN` | long random string for manual `/admin/mint` |
| `RESEND_API_KEY` | only when `EMAIL_PROVIDER=resend` |
| `POSTMARK_SERVER_TOKEN` | only when `EMAIL_PROVIDER=postmark` |

Optional: bind a KV namespace as `LICENSE_KV` so Paddle webhook retries reuse
the same license instead of minting a second one. Create it with
`wrangler kv namespace create LICENSE_KV` and uncomment the binding in
`wrangler.jsonc`.

### 4. Point Paddle at the Worker

Paddle → **Developer Tools → Notifications**: add a destination for
`transaction.completed` with URL:

```
https://<worker-domain>/webhooks/paddle
```

Then deploy (`bash scripts/deploy-worker.sh`) and check:

```bash
curl https://<worker-domain>/health
curl 'https://<worker-domain>/verify?key=MCA-...'
```

### 5. Sandbox test, then go live

1. Buy Pro in Paddle sandbox with a test card.
2. Confirm the Worker logs `transaction.completed`, mints a token and the email
   provider accepts it.
3. Paste the emailed `MCA-…` code into **Settings → Licence → Activate**.
4. Switch to live only after that passes: create live prices and a live client
   token, set `PADDLE_ENV=production`, replace the two price IDs in
   `pricing.js` and `wrangler.jsonc`, set the live `PADDLE_API_KEY` and live
   webhook secret, then redeploy both the landing page and the Worker.

### Key rotation

```bash
node scripts/generate-activation.js --init   # new Ed25519 key pair
# paste the public key into license.js, worker/src/license.js and Licence.swift
node scripts/sync-licence-key.js             # syncs license.js -> Licence.swift
# set the private key with: cd worker && npx wrangler secret put MCA_PRIVATE_KEY
```

Old keys keep verifying only while the old public key is embedded; rotate with
a release that trusts both keys if you need a migration window.

## License

PolyForm Noncommercial 1.0.0 — source-available for noncommercial use.
Commercial use requires a separate written licence; see `COMMERCIAL.md` and
`NOTICE`.
