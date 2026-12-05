# MacClosedAwake Handoff

**Product:** Native macOS agent-workstation utility. Keeps the Mac awake with
the lid closed, schedules apps against the P/E split, blocks distractions, and
freezes runaways.
**Current:** Native 2.0, version **2.5.0**, macOS 14+, 207 tests / 37 suites.
**Site:** https://onezion12344.github.io/mac-closed-awake/
**Status:** shipping; live Stripe links and the fixed Codex film are live. Remaining: a real-card smoke test and agent-native live-path verification.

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
| `Sources/MCACore/AgentRules.swift` | session/project/harness rules (core) |
| `Sources/MacClosedAwake/AppState.swift` | observable façade, timers, quit restore |
| `Sources/MacClosedAwake/WorkloadTab.swift` | merged Processes + Core rules tab |
| `Sources/MacClosedAwake/CoreTab.swift` | app-level Core rules table |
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
./scripts/test.sh          # 189 tests / 36 suites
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
- **GitHub release `v2.5.0`** with the native DMG (Workload merge, richer frost, immediate Block); `releases/latest` now resolves to it.
- Live Stripe Payment Links + `mca-license` worker (`health ok`, verified from the render host; the local network resets `workers.dev` TLS).
- Fixed 48-second film (`34ba43d0…`) with the Codex lid-scene card.
- Personal site MacClosedAwake project and `/cv/` entry (updated 2026-12-03).
- Three-month Pro trial: `trialStartedAt` in `config.json`; AppState treats an
  active trial as Pro for rules/Auto/the five-app limit; Settings shows days.
- Agent-native rules (beta): `AgentDiscovery`/`AgentRules` plus a Settings
  toggle and Core “Agent sessions” section. Session/project/harness, manual
  Eco/Full; project/harness persisted to `agent-rules.json`. 11 unit tests.
  Auto/MCP are follow-ups; the live libproc cwd/process-table path is not yet
  exercised against a real harness session.
- 189 tests / 36 suites pass; release app builds.

---

## P0 — before calling the launch complete

1. **Live Stripe checkout — wired, needs a real-card smoke test.** The three
   live links and the `mca-license` worker are in place; no live charge was run.
   Buy the lowest-value SKU with a real card, confirm the key, refund, and
   check the worker success page.
2. **Final film label — fixed and live.** The 41 s frame reads “Codex”; the
   live film is SHA `34ba43d0…` (13,526,914 bytes). The poster at 15.5 s is unchanged.
3. **Verify agent-native live path.** The UI is wired and builds, but the
   libproc cwd/process-table reader has only been unit-tested with fakes.
   Exercise it against real `claude`/`codex` sessions, then remove the beta tag.

## P1 — should follow

- Monitor the live Stripe links and worker; document the refund flow.
- Keep the `v2.4.1` release notes in sync when the film label fix or Stripe
  live links land.
- Add a Chinese-caption or 9:16 cut of the film.
- Update `docs/PITFALLS.md` with any new native-era failures.

## P2 — nice to have

- Agent-native Auto (frontmost session Full/background Eco), MCP `mca_agent_rule`.
- Per-subagent control; session-level CPU/memory display.
- Refund/revocation runbook for Stripe.

---

## Known limits

- **Eco is a QoS bias, not a core pin.** `taskpolicy -b` sets background QoS;
  macOS has no cpuset. Full restores the OS default.
- **Freeze does not free RAM.** SIGSTOP zeroes CPU; pages are reclaimed later.
- **Core is bundle-keyed.** Bare binaries (`claude.exe`, `node`, `python3.13`)
  appear in Workload → Processes but not in Core rules until the agent-native UI lands.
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
└── agent-rules.json     # when the agent-native UI ships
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
