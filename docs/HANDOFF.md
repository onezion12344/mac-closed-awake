# MacClosedAwake Handoff

**Product:** Native macOS agent-workstation utility. Keeps the Mac awake with
the lid closed, schedules apps against the P/E split, blocks distractions, and
freezes runaways.
**Current:** Native 2.0, version **2.19.0**, macOS 14+, 252 tests / 45 suites.
**Site:** https://onezion12344.github.io/mac-closed-awake/
**Status:** shipping; live Stripe links, the fixed Codex film, agent-declared
workload budgets, and the full MCP control plane are live. Remaining: a
real-card smoke test.

Electron 1.12 is frozen at tag `electron-1.12.0`. Its source remains at the repo
root for reference (`main.js`, `index.html`, `license.js`, `package.json`) and is
**not** the current app. See `docs/NATIVE-2.0.md` and `docs/RUNBOOK.md`.

---

## Architecture

```
┌──────────────────────────────────────────────┐
│ AppKit shell + SwiftUI tabs                  │
│ Timer · Workload · Focus · Disk · Settings   │
│ Sleep blockers                               │
└───────────────┬──────────────────────────────┘
                │ AppState (one observable façade)
┌───────────────▼──────────────────────────────┐
│ MCACore (no AppKit)                          │
│ Session · Rules · Sampler · Thermal · Disk   │
│ Config · AgentRules (core, UI pending)       │
└───────────────┬──────────────────────────────┘
                │ Unix socket /tmp/com.mca.helper.sock
┌───────────────▼──────────────────────────────┐
│ mca-helper v3 (Swift)                        │
│ pmset via two sudoers grants                 │
└──────────────────────────────────────────────┘

Other interfaces:
  MCP server   bun run mcp/server.ts   (agents)
  Skill        /sleep-control          (Claude Code)
  Landing      landing/ → GitHub Pages (static)
```

---

## Code map

| Path | Purpose |
|---|---|
| `Sources/MCACore/Session.swift` | timer engine, persistence, battery guard |
| `Sources/MCACore/Rules.swift` | per-bundle `taskpolicy` rules, 2 s tree re-walk |
| `Sources/MCACore/Sampler.swift` | libproc footprint/CPU, SIGSTOP freeze |
| `Sources/MCACore/ProcessModel.swift` | pid records, process labels, bundle identity |
| `Sources/MCACore/Config.swift` | `config.json` schema, unknown-key preservation, trial |
| `Sources/MCACore/Trial.swift` | three-calendar-month Pro trial math |
| `Sources/MCACore/AgentDiscovery.swift` | agent harness/session/cwd discovery (core) |
| `Sources/MCACore/AgentIntents.swift` | agent-declared budgets: schema, defensive load, TTL |
| `Sources/MCACore/AgentRules.swift` | session/project/harness rules + declaration matching |
| `mcp/server.ts` | sleep tools, workload declarations, dynamic app-control tools + `mca_control` |
| `Sources/MacClosedAwake/ControlServer.swift` | 0600 same-user Unix socket transport |
| `Sources/MacClosedAwake/LiquidGlass.swift` | glass material, segmented control, toggle style |
| `docs/LIQUID-GLASS.md` | visual language, motion and accessibility |
| `Sources/MacClosedAwake/ControlAPI.swift` | 37-command app control catalogue |
| `docs/MCP-CONTROL.md` | control-plane architecture, tool table, confirmations |
| `Sources/MacClosedAwake/AppState.swift` | observable façade, timers, quit restore |
| `Sources/MacClosedAwake/WorkloadTab.swift` | unified process + core-rule table (memory, CPU, Eco/Full/Auto, freeze/kill) |
| `Sources/MacClosedAwake/SettingsTab.swift` | licence, trial, helper, toggles |
| `Sources/mca-helper/` | socket daemon |
| `scripts/test.sh` | Swift Testing with the 2026 CLT workaround |
| `scripts/build-app.sh` | release `.app`, helper bundled, ad-hoc signed |
| `scripts/package-dmg.sh` | DMG + SHA-256 |
| `scripts/set-stripe-links.py` | atomic live-link swap, refuses test links |
| `landing/` | public site, 48 s film, poster, Core still |
| `worker/` | optional Cloudflare Worker for Stripe key fulfillment |
| `docs/NATIVE-2.0.md` | native rewrite rationale and limits |
| `docs/agent-native-rules.md` | agent-native design (core shipped, UI pending) |
| `docs/PITFALLS.md` | earned bugs/fixes; Electron-era entries marked historical |
| `docs/DECISIONS.md` | ADRs; ADR-003/004/006 are Electron-era, ADR-006's Stripe path remains |

---

## Run, test, build, package

```bash
./scripts/test.sh          # 252 tests / 45 suites
./scripts/build-app.sh     # build/MacClosedAwake.app
./scripts/package-dmg.sh   # build/MacClosedAwake-<version>.dmg
./scripts/install-dev.sh   # ~/Applications/MacClosedAwake Dev.app
```

The release build signs the helper then the app, never `--deep`; both are
ad-hoc (`flags=0x2(adhoc)`). The DMG is arm64 only.

CI: `.github/workflows/native-build.yml` tests/packages on `v2.*` tags and
manual dispatch and uploads the DMG artifact; it does **not** publish a GitHub
release. Pages: `.github/workflows/pages.yml` deploys `landing/` from `master`
with a 15 s artifact-settle delay.

---

## What is live

- Landing page, 48-second film, Core section, pricing/trial banner.
- **GitHub release `v2.19.0`** with the native DMG (full MCP control plane, Full/Eco/Auto/**Boost**/**Default** rules, agent rows in the Workload table, Backpack Mode marked experimental, Setup + zh-Hans localization); `releases/latest` resolves to it.
- Live Stripe Payment Links + `mca-license` worker (`health ok`, verified from the render host; the local network resets `workers.dev` TLS).
- Fixed 48-second film (`34ba43d0…`) with the Codex lid-scene card.
- Personal site MacClosedAwake project and `/cv/` entry (updated 2026-12-03).
- Three-month Pro trial: `trialStartedAt` in `config.json`; AppState treats an
  active trial as Pro for rules/Auto/the five-app limit; Settings shows days.
- Agent-native rules: `AgentDiscovery`/`AgentRules`/`AgentIntents`, a Settings
  toggle and the Workload “Agent sessions” section. Session/project/harness
  manual Eco/Full; project/harness persisted to `agent-rules.json`.
  Agents declare Eco/Full with `mca_declare_workload`; the intent file is
  `agent-intents.json`, TTL-bounded, and a manual rule wins. The live libproc
  path was verified against a real `claude`-named process: Eco showed priority
  4 and the UI showed DECLARED / max 2 workers; clearing restored priority 31.
  Auto for agent sessions and a hard `maxConcurrent` cap are follow-ups.
- **MCP control plane:** `AppControlServer` serves `control.sock` (0600, uid
  checked); `AppControlAPI` exposes 37 app capabilities. The MCP server
  advertises them dynamically, so `mca_app_status`, `mca_session_start`,
  `mca_freeze_app`, `mca_focus_*`, `mca_disk_*`, `mca_blockers_*`,
  `mca_helper_*`, `mca_nuclear`, `mca_open_tab`, `mca_quit` and the rest are
  callable. `mca_capabilities` is the catalogue; `mca_control` is the generic
  bridge. Destructive actions keep their `confirm` guards; Focus restore still
  presents the human challenge.
- Workload rules now offer **Default** (no preference): it removes the rule
  instead of storing a fourth mode, so macOS schedules the app normally. The
  same choice is available on agent sessions and through `mca_rule_set` /
  `mca_agent_rule_set` with `mode: "default"`.
- **Timer layout:** at ≥1000 pt the power settings sit beside the timer; below that the timer uses a compact hero band and the settings follow and are visible. The full-height spacer that pushed them under the fold is gone.
- **Low Motion in Low Power Mode:** a Timer-page toggle (on by default) makes
  this app drop native glass blur and spring animations while macOS Low Power
  Mode is on. It is exposed to MCP as `config.set` key
  `lowMotionInLowPower`, and the helper/ProcessInfo state decides when it
  applies.
- **Timer start animation:** starting a session sweeps the countdown ring from
  empty to full over 0.65 s, lifts it slightly and sends one soft gold halo
  outward; stopping drains it. The per-second countdown stays immediate, and
  Low Motion / Reduce Motion skip the effects.
- **Frost settings copy:** the Workload settings panel now explains that the
  overlay is only a visual for a paused app, labels the two secondary controls
  "Where the ice shows" and "When you unfreeze", and describes every option.
  It also states that a frozen app cannot be minimised or reopened until it is
  unfrozen, and points to the frozen list on the MacClosedAwake Dock icon.
  The ice now gets a one-shot specular sweep when it appears.
- **Window recovery:** if the dashboard is minimised, activating the app
  deminiaturizes it instead of leaving a running app with nothing on screen.
- **Workload 2.19:** sort by **RAM / CPU / Eco** (Auto → Eco → Full → Boost → Default inside By Eco); the Core-rule filter is gone. Agent sessions are rows in the same table, with Project and Source columns and the same Eco/Full/Boost/Auto/Default, Freeze and Kill controls. Auto follows the source app being frontmost.
- **Boost:** Full plus the highest `taskpolicy -t 0 -l 0` QoS tiers. It is a stronger scheduler hint, not a P-core pin or a CPU quota; Full-like for the free rule limit.
- **Backpack Mode (experimental):** Timer-page card and advanced sheet. Temperature from AppleSMC (M-series `flt ` keys, `sp78` fallback) or system workload; Hall-sensor lid gate (`AppleClamshellState`); Lenient/Moderate/Aggressive thresholds; bias, auto-pause and restore-sleep actions. Auto-pause is **off by default** because a long-stopped GUI app can take seconds to wake; when enabled it skips apps above 1 GB unless the owner opts in, and never touches input methods, menu-bar agents, terminals, IDEs, Orca, Magpie or agent harnesses. Agent harnesses, terminals, IDEs, input methods, menu-bar agents and Magpie/Orca are never auto-paused. A manual unfreeze starts a 5-minute cooldown; opening the lid releases everything the guard paused.
- **Setup and language:** first-run sheet (language, helper, tour, trial). `zh-Hans` Localizable.strings ships in the bundle; the Settings language choice writes `AppleLanguages` and applies on the next launch. Simple/Technical writing style is stored in config and changes the Workload guide, legend and help copy.
- **Freeze recovery:** the frozen list refreshes every 3 s even when Workload is not visible, so the Dock badge, Dock menu and a new menu-bar “Frozen apps” submenu work from anywhere. Thaw clears scheduler bias before SIGCONT and says a large app may take seconds to redraw.
- **Liquid Glass:** on macOS 26 the app calls native `glassEffect` for panels,
  capsules, buttons and the moving segmented selection; toggles are native
  `.switch`. Dense table row pills/actions use a cheap static gradient, and
  the Workload table is lazy. Glass backgrounds ignore hit testing, fixing the
  regression where decorative glass swallowed button clicks. macOS 14–15 keep
  a static fallback. See `docs/LIQUID-GLASS.md`.
- 252 tests / 45 suites pass; release app builds.

---

## P0 — before calling the launch complete

1. **Live Stripe checkout — wired, needs a real-card smoke test.** The three
   live links and the `mca-license` worker are in place; no live charge was run.
   Buy the lowest-value SKU with a real card, confirm the key, refund, and
   check the worker success page.
2. **Final film label — fixed and live.** The 41 s frame reads “Codex”; the
   live film is SHA `34ba43d0…` (13,526,914 bytes). The poster at 15.5 s is unchanged.
3. **Agent-native live path — verified 2026-12-06.** A real `claude`-named
   process in `/tmp/mca-agent-project` was discovered; an Eco declaration
   applied priority 4 and the Workload row showed DECLARED / max 2 workers /
   time left. Clearing it restored priority 31. The remaining P2 is Auto and a
   hard cap, not the live path.

## P1 — should follow

- Monitor the live Stripe links and worker; document the refund flow.
- Keep the `v2.4.1` release notes in sync when the film label fix or Stripe
  live links land.
- Add a Chinese-caption or 9:16 cut of the film.
- Update `docs/PITFALLS.md` with any new native-era failures.

## P2 — nice to have

- Agent-native Auto (frontmost session Full/background Eco).
- Per-subagent control; session-level CPU/memory display.
- Linux `agent-run` wrapper from `docs/LINUX-SCHEDULER.md`; `maxConcurrent` is
  hard there via cgroups/flock, advisory on macOS.
- Refund/revocation runbook for Stripe.

---

## Known limits

- **Eco is a QoS bias, not a core pin.** `taskpolicy -b` sets background QoS;
  macOS has no cpuset. Full restores the OS default.
- **Freeze does not free RAM.** SIGSTOP zeroes CPU; pages are reclaimed later.
- **Freezing large GUI apps is experimental.** A long-stopped app can take seconds to wake, and one holding a shared resource can wedge. Backpack auto-pause is off by default and never targets agent harnesses, terminals, IDEs, input methods or menu-bar agents. Manual Freeze remains available with an explicit warning.
- **Bundle rules are bundle-keyed.** Bare binaries (`claude.exe`, `node`,
  `python3.13`) have no bundle rule; they appear as agent sessions or inherit
  the rule of the app that launched them.
- **Agent declarations are advisory.** `mode` is enforced as a QoS bias;
  `maxConcurrent` is shown but not enforced on macOS.
- **Sleep assertions are read-only.** They belong to the process that took them.
- **The DMG is arm64 only.**
- **Nuclear was not exercised end to end**; its command construction/order are
  unit-tested.
- **Licence codes never expire**; `tier`/`ts` are not read by the app.
- Ad-hoc signing resets notification permission; the ≤2 % warning silently
  no-ops until it is re-granted.

---

## Data paths

```
~/Library/Application Support/mac-closed-awake/
├── config.json          # shared with 1.12; trialStartedAt added
├── core-rules.json
├── core-applied.json
├── frozen.json
├── focus-shield.json
├── vault/ + vault-manifest.json
├── agent-rules.json     # manual project/harness rules
└── agent-intents.json   # agent-declared budgets, TTL-bounded
```

`MCA_CONFIG_DIR` redirects all of them. The dev bundle shares the live data path
on purpose; use the override for smoke tests.

---

## Contact

**Owner:** OneZion ([@onezion12344](https://github.com/onezion12344))
**Email:** available via LinkedIn
**Repo:** https://github.com/onezion12344/mac-closed-awake

---

*Handoff written: 2026-12-04. Native 2.4.1.*
