# MacClosedAwake Runbook

**Current architecture:** Native 2.0 — AppKit + SwiftUI, SwiftPM, helper v3.
App version **2.17.0**, minimum macOS **14.0**. Electron 1.12 is frozen at tag
`electron-1.12.0`; its source remains at the repo root for reference but is not
built or shipped. See `docs/NATIVE-2.0.md` for the rewrite rationale.

---

## Quick start (development)

```bash
cd ~/Projects/mac-closed-awake

./scripts/test.sh          # Swift Testing; 2026 CLT workaround included
./scripts/build-app.sh     # release .app + bundled helper, ad-hoc signed
open build/MacClosedAwake.app

# or install a dev copy:
./scripts/install-dev.sh   # ~/Applications/MacClosedAwake Dev.app
```

No `npm install` and no Electron are required for the current app. Xcode is not
required; the Command Line Tools are enough.

---

## Components

### Native app

- `Sources/MCACore/` — logic and system probes, no AppKit: session engine,
  helper client, rules, sampler, thermal, disk cleanup, config.
- `Sources/MacClosedAwake/` — AppKit shell and SwiftUI tabs: Timer,
  Workload (unified processes + core rules), Focus, Disk, Sleep blockers, Settings.
Workload rules are **Full / Eco / Auto / Default**; Default removes the rule
rather than storing a preference, and the MCP rule tools accept
`mode: "default"` to do the same. The interface uses the shared liquid-glass
material in `LiquidGlass.swift`; see `docs/LIQUID-GLASS.md`.
- `Sources/mca-helper/` — compiled Swift socket daemon.

The app is a normal foreground app (`LSUIElement = false`): launching opens the
dashboard; closing the window keeps it running; the Dock icon reopens it. The
dashboard is resizable (Ctrl + − / Ctrl + = for 10 % steps).

### Helper v3

- Socket: `/tmp/com.mca.helper.sock` (0600)
- Commands: `ENABLE`, `DISABLE`, `STATUS`, `LOWPOWER_ON`, `LOWPOWER_OFF`,
  `LOWPOWER_STATUS`, `SLEEPNOW`
- Binary: `~/.mca/mca-helper`
- LaunchAgent: `com.mca.helper.v3`
- Legacy: v2 = `com.mca.helper.v2` + `~/.mca/helper.js`; v1 = `com.mca.helper`.
  v2/v1 are retired only after v3 bootstraps; a failed v3 restores v2.

Privilege is limited to two sudoers grants:

```
/etc/sudoers.d/mac-closed-awake-native-pmset   <user> ALL=(ALL) NOPASSWD: /usr/bin/pmset
/etc/sudoers.d/mac-closed-awake-shutdown       <user> ALL=(ALL) NOPASSWD: /sbin/shutdown
```

Settings → **Install / Repair** re-runs the install sequence and polls
`STATUS` for up to five seconds before reporting success. An admin prompt
appears only when a grant is missing.

### Landing page and film

- `landing/index.html` — public site, deployed by `.github/workflows/pages.yml`
  to https://onezion12344.github.io/mac-closed-awake/ on a push to `master`
  that touches `landing/**`.
- `landing/product-video.mp4` — 48-second launch film, 1920×1080 / 30 fps /
  H.264 + AAC, −14.3 LUFS.
- `landing/assets/promo-poster.jpg` — hero poster; `landing/assets/core-tab.png`
  — the Core rules view still used in the Core section.
- The workflow uploads `landing/`, waits 15 s for the Pages artifact index,
  then deploys. A 0-artifact or duplicate-artifact error at deploy time is the
  index race this delay exists to prevent.

The film source is an internal OpenMotion/HyperFrames project; it is **not**
part of the public landing bundle. Rebuild it only when the render host is
reachable, then replace `landing/product-video.mp4` and the poster.

### MCP server and skill

- `bun run mcp/server.ts` exposes `mca_start`, `mca_stop`, `mca_status`, the
  workload tools `mca_declare_workload` / `mca_clear_workload` /
  `mca_list_workloads`, plus `mca_capabilities` and `mca_control`.
- When the app is running, the server reads its capability catalogue over
  `control.sock` and advertises named tools for the whole app: status, session,
  config, app rules, freeze/thaw/kill, agent rules, Focus, disk cleanup, sleep
  blockers, licence, helper, Nuclear, open tab and quit. See
  `docs/MCP-CONTROL.md`.
- The socket is `srw-------` in the app-support directory; `AppControlServer`
  checks `getpeereid` against the app uid. The app, not the MCP server, owns
  every state change.
- Workload declarations are written atomically to `agent-intents.json`; the app
  reads it on the 2 s agent tick. `mode` is enforced as a QoS bias;
  `maxConcurrent` and `ttlSeconds` are advisory in the sense that the app never
  kills a worker — it only expires the declaration.
- Destructive controls keep their UI guards (`confirm: true`, and Nuclear needs
  `confirm: "shutdown"` / `"restart"`). Focus restore opens the in-app
  challenge; there is no bypass tool.
- `/sleep-control` is the Claude Code skill wrapper.

---

## Build, test, package

```bash
./scripts/test.sh          # Swift Testing; 221 tests / 39 suites as of 2026-12-06
./scripts/build-app.sh     # build/MacClosedAwake.app
./scripts/package-dmg.sh   # build/MacClosedAwake-<version>.dmg + sha256
./scripts/install-dev.sh   # ~/Applications/MacClosedAwake Dev.app
```

The release build signs the helper first, then the app, and deliberately does
not use `codesign --deep`. Both signatures are ad-hoc (`flags=0x2(adhoc)`);
the DMG is arm64 only. CI (`.github/workflows/native-build.yml`) runs tests and
uploads the DMG artifact on `v2.*` tags or manual dispatch; it does not publish
a GitHub release.

`swift test` directly needs the `scripts/test.sh` workaround: the 2026 CLT
ships `Testing.framework` outside the default search path and with a broken
Foundation cross-import descriptor. Run integration tests at normal QoS:
`taskpolicy -B -p $$ ./scripts/test.sh`.

---

## Data and configuration

Everything lives under:

```
~/Library/Application Support/mac-closed-awake/
├── config.json          # shared with 1.12; now also trialStartedAt
├── core-rules.json      # per-bundle Core rules
├── core-applied.json    # crash-safety record of demoted pids
├── frozen.json          # SIGSTOP bookkeeping
├── focus-shield.json    # Focus Shield block list
├── vault/               # Focus Shield vaulted .app bundles
├── vault-manifest.json
├── agent-rules.json     # manual project/harness rules
├── agent-intents.json   # agent-declared budgets, TTL-bounded
└── control.sock         # 0600 MCP control socket (app running)
```

`MCA_CONFIG_DIR=/tmp/...` redirects all of them for a throwaway copy. The dev
bundle id `com.onezion.mac-closed-awake.dev` shares the live data path on
purpose; use `MCA_CONFIG_DIR` for smoke tests.

### Three-month Pro trial

`AppConfig.trialStartedAt` stores the first launch of this build as epoch
milliseconds. `Trial` grants Pro for three calendar months; `AppState.isPro`
is true for a licence **or** an active trial. Settings shows the remaining
days. The trial is local and offline; deleting `config.json` resets it, which
is acceptable for this product (it is not a security boundary).

### Agent-native rules

Settings → **Agent-native rules** (Pro) adds an **Agent sessions** section to
Workload. A rule targets one session (memory only), a project folder, or a whole
harness; project/harness rules persist to `agent-rules.json`. Eco/Full are the
only manual modes; Auto for agent sessions is a follow-up.

An agent can declare its own budget with `mca_declare_workload`:

```json
{"mode":"eco","project":"/path/to/repo","max_concurrent":2,"ttl_seconds":3600}
```

The MCP server writes `agent-intents.json` atomically (0600); the app reads it
on the 2 s tick, matches by root pid > project > harness, and applies the same
`taskpolicy -b/-B` path. A manual rule always wins. Expired declarations are
dropped and their pids promoted. `maxConcurrent` is advisory: the row shows the
declared number, but macOS has no per-process CPU quota and the app never kills
a worker. Use `mca_clear_workload` / `mca_list_workloads` to manage the file.

The live path was verified on 2026-12-06 against a real `claude`-named process:
Eco applied priority 4, the UI showed DECLARED / max 2 workers, and clearing
restored priority 31.

---

## Paddle and licensing

- Activation codes are offline Ed25519 signatures; the Worker signs, the app
  verifies with the public key embedded in `Sources/MCACore/Licence.swift`. The
  private key lives only in the Worker secret `MCA_PRIVATE_KEY` — never commit it.
- The landing page has two checkout buttons tagged `data-plan="pro|lifetime"`.
  `landing/assets/pricing.js` holds the sandbox placeholders
  (`PADDLE_ENV`, `PADDLE_CLIENT_TOKEN`, `PRICE_ID_PRO`, `PRICE_ID_LIFETIME`).
  The buttons stay disabled until those are filled.
- Worker source is `worker/`. Routes: `GET /health`, `GET|POST /verify`,
  `POST /webhooks/paddle`, `POST /admin/mint`, `GET /success`.
- Paddle sends `transaction.completed`; the Worker verifies
  `Paddle-Signature`, maps the price ID to `pro` or `lifetime`, mints
  `MCA-<payload>.<sig>` with `email`, `plan`, `issued_at`, `updates_until`
  (12 months for Pro, null for Lifetime), then emails it.
- Email is pluggable: `EMAIL_PROVIDER=resend|postmark|none`. `none` mints but
  does not send; use it only for local tests.
- Manual mint (if a webhook is missed):

```bash
curl -X POST https://<worker-domain>/admin/mint \
  -H "Authorization: Bearer $ADMIN_TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"email":"buyer@example.com","plan":"lifetime"}'
```

- No sandbox purchase has been run yet: the Paddle account does not exist. The
  first real test is a sandbox card → email → paste code → Activate.

The full owner setup (account → products → secrets → sandbox → live) is in
[`README.md`](../README.md#monetization-setup-owner).

---

## Troubleshooting

| Symptom | Check |
|---|---|
| Helper not connected | `launchctl list \| grep mca.helper`; Settings → Install / Repair |
| `pmset` command fails | `sudo -n /usr/bin/pmset -g`; inspect both sudoers files |
| App builds but Gatekeeper rejects it | `codesign -dv /Applications/MacClosedAwake.app`; ad-hoc signature must be `flags=0x2(adhoc)` |
| Core rule does not apply | Is the app frontmost? Is the rule within the five-app free limit? Is `taskpolicy` allowed for the target pid? |
| `claude.exe` visible in Memory but absent from Core | Expected in 2.2: Core rules are bundle-keyed; bare binaries have no bundle id. The agent-native core is the future fix. |
| Tests fail under a demoted shell | Run `taskpolicy -B -p $$ ./scripts/test.sh` |
| Pages deploy reports 0 artifacts | The 15 s settle step should prevent it; rerun the workflow once |
| Landing video stale | Check the `product-video.mp4` SHA and the Pages deployment timestamp |

Historical pitfalls (Electron-era and current libproc/taskpolicy findings) are
in `docs/PITFALLS.md`.

---

## Deployment checklist

- [ ] `./scripts/test.sh` and `./scripts/build-app.sh` pass.
- [ ] `Resources/Info.plist` version bumped (patch for a fix, minor for a feature).
- [ ] `landing/assets/pricing.js` has real Paddle price IDs and the intended
      `PADDLE_ENV`; no `REPLACE_WITH` placeholders remain.
- [ ] Worker secrets and `wrangler.jsonc` price IDs match the landing page.
- [ ] The live film SHA matches the local 48-second render.
- [ ] Push `native-2.0` and fast-forward `master`; watch the Pages workflow.
- [ ] Verify `https://onezion12344.github.io/mac-closed-awake/` and the video
      `content-length`/SHA.
- [ ] Tag `vX.Y.Z` only when the DMG is intended for release.

---

## History

Electron 1.12 was the shipped app until Native 2.0. Its source remains at the
repo root and tag `electron-1.12.0`; `package.json`, `main.js`, `index.html`,
`license.js` and the Electron helper describe that frozen version. Do not use
them as the current build instructions.

*Last updated: 2026-12-04. Native 2.4.1.*
