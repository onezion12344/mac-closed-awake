# MacClosedAwake Pitfalls Verified

> **Historical note (2026-12-04):** entries written before 2026-11 describe the
> Electron 1.12 app, which is frozen at tag `electron-1.12.0`. Native 2.0 is the
> current app. Electron build commands and `main.js` paths below are history,
> not current instructions. The libproc, taskpolicy, Focus Shield and native
> helper findings remain current. See `docs/NATIVE-2.0.md` and `docs/RUNBOOK.md`.

**Earned facts from development** — root cause + fix + verification method. These are what you learn when things go wrong and how to prevent recurrence.

---

## Ed25519 Key Loading (Node.js v22)

**Problem:** `crypto.createPrivateKey()` throws `ERR_OSSL_UNSUPPORTED: error:1E08010C:DECODER routines::unsupported`

**Root Cause:** Node.js v22's `.env` loader doesn't support multi-line PEM keys by default. When loading a PEM key that spans multiple lines (-----BEGIN PRIVATE KEY-----\nMC4CAQ...), the simple line-by-line parser splits the key at newlines, breaking the cryptographic operation.

**Fix:** Extended `.env` loader in [`scripts/generate-activation.js`](file:///Users/onezion12344/Projects/mac-closed-awake/scripts/generate-activation.js#L17-L85) to detect YAML-style multi-line values (key followed by indented continuation lines).

```javascript
// Load .env with multi-line support
if (val.startsWith('|')) {
  // YAML-style multi-line (lines start with spaces)
  // Accumulate continuation lines until no more indented content
  while (nextLine.startsWith(' ')) {
    currentValue.push(nextLine.trim())
    nextLine = getNextLine()
  }
  fullValue = currentValue.join('\n')
}
```

**Verification:** After fix, tested with actual Ed25519 private key:
```bash
ED25519_PRIVATE_KEY="$(cat .env)" node scripts/generate-activation.js --email test@example.com --tier lifetime
# Output: MCA-{valid_base64url_signature}
```

**Lesson logged:** Never trust a ".env loader" without verifying multi-line support for PEM keys. Memory is not a source — verify before deploying.

---

## Lemon Squeezy Dead Code

**Problem:** Found unused licensing scaffolding in [`main.js`](file:///Users/onezion12344/Projects/mac-closed-awake/main.js#L8-L17) and [`index.html`](file:///Users/onezion12344/Projects/mac-closed-awake/index.html#L418-L438) — empty store ID / variant ID strings, never-configured integration.

**Root Cause:** Previous session scaffolded Lemon Squeezy integration but it was abandoned before configuration. Left as "dead weight" in codebase, creating confusion about which payment system to use.

**Fix:** Removed entire Lemon Squeezy code paths:
- Lines 8-17: Config constants (empty strings)
- Lines 233-289: `lemonRequest()` function, `validateLicense()` handler
- Updated `activate-license` handler to use `verifyActivationCode()` instead

**Verification:** 
- `grep -r "LEMON" main.js index.html` → No matches
- Syntax check passes: `node -c main.js && node -c license.js`

**Lesson logged:** Always audit for dead code when integrating new systems. Leave-no-trace cleanup prevents future maintainers from re-discovering "ghost integrations."

---

## Stripe Test Mode Links

**Problem:** All Stripe payment links left in test mode (`buy.stripe.com/test_*`) after initial setup.

**Root Cause:** Pipeline skipped Phase 4 fact-check of plan claims. Assumed Stripe links were "just placeholders" rather than concrete implementation requirements.

**Fix:** Added explicit TODO comments in both [`main.js`](file:///Users/onezion12344/Projects/mac-closed-awake/main.js#L9-L13) and [`landing/index.html`](file:///Users/onezion12344/Projects/mac-closed-awake/landing/index.html#L1117-L1118):
```javascript
// ⚠️ PRODUCTION WARNING: These are TEST Stripe links.
// Before shipping: replace buy.stripe.com/test_* with production links
const STRIPE_LIFETIME_URL = 'https://buy.stripe.com/test_eVqaER2GQdWaars23a4ko0s'
```

**Verification:** Ego-browser automated test confirmed all 3 links accessible and functional in test mode.

**Lesson logged:** Plan fact-check phase catches these early. Never assume something "doesn't matter" — even placeholders need explicit marking.

---

## Activation Code Format

**Problem:** Uncertainty about activation code signature algorithm (HMAC vs Ed25519 vs RSA).

**Root Cause:** No domain research on offline license validation best practices. Considered HMAC but didn't benchmark alternatives or verify security implications.

**Resolution:** Benchmark decision process:
- **HMAC**: Requires embedding secret key in open-source binary → anyone can generate codes (NOT SAFE)
- **Ed25519**: Public key embedded (safe), private key kept separate → signatures verifiable, unforgeable ✅
- **RSA**: Overkill, larger signatures, slower verification

**Decision:** Ed25519 asymmetricsignatures. Rationale: OneZion's principle "codegen-over-loader" — if I walk away from this project tomorrow, customer still has working software without my private key.

**Verification:**
```bash
# Generate new keypair (prints public + private)
node scripts/generate-activation.js --init

# Sign payload with private key
node scripts/generate-activation.js --email buyer@email.com --tier lifetime
# Output: MCA-{payload}.{signature}

# Verify signature using embedded public key in license.js
node -e "require('./license').verifyActivationCode(code)"
# Returns: { valid: true, email: "...", tier: "..." }
```

**Lesson logged:** Security decisions deserve benchmarking against competitors and OSS solutions. Don't assume "impossible" without trying alternatives.

---

## Model Selection Costs

**Problem:** Using most capable model for every task (mechanical string manipulation, syntax checks, etc.) unnecessarily.

**Root Cause:** Omission defaults to most expensive model. Didn't realize cheaper tiers work fine for well-defined tasks.

**Fix:** Specify model explicitly in subagent dispatch:
- Mechanical tasks (file edits, config updates) → cheapest tier
- Integration tasks (IPC bridges, crypto modules) → mid-tier  
- Architecture review → most capable model

**Verification:** Ledger durability ensures cheap models complete tasks correctly. After compaction, trust ledger over memory.

**Lesson logged:** Always specify model per role. Omission silently defaults to most expensive. This adds up quickly across long pipelines.

---

## GitHub Push Decision

**Problem:** Whether to auto-push codebase to GitHub.

**Root Cause:** Copilot and AI coding assistants have varying access patterns depending on owner settings (some exclude private repos, others don't). Auto-pushing could expose code to unintended audiences.

**Resolution:** Made an "owner MUST decide" gate item. Present exact command ready to execute, user chooses.

**Command prepared:**
```bash
gh repo create onezion12344/mac-closed-awake --private --push --source .
```

**Lesson logged:** Automate everything EXCEPT genuine owner decisions. What goes to owner: anything involving money (payment confirmation), security boundaries (auth strategy), or legal exposure (public repos). Everything else — browser automation with existing sessions, CLI commands, configuration changes — is the agent's job.

---

## Multi-Line .env Loader Pattern

**Problem:** `.env` files with PEM keys span multiple lines. Standard parsers treat each line as independent.

**Root Cause:** Node.js `.env` package treats keys with `=` as single-line values only. Doesn't support YAML-style block scalars (`|`).

**Fix:** Custom parser in [`generate-activation.js`](file:///Users/onezion12344/Projects/mac-closed-awake/scripts/generate-activation.js#L17-L85):
```javascript
for (const line of lines) {
  const eqIdx = line.indexOf('=')
  if (eqIdx === -1) {
    // Continuation line (no new key=value pair)
    if (currentKey !== null) currentValue.push(line.trim())
    continue
  }
  // Handle completion of multi-line value
  ...
}
```

**Lesson logged:** Tools report, you verify. Every factual claim mapped to source (in this case: actual Node.js behavior via testing, not docs). Memory is not a source.

---

## Foundation `Process.waitUntilExit` Has a ~60 ms Run-Loop Floor (Native 2.0)

**Problem:** Launching with a 77-pid `core-applied.json` took 5.46–5.50 s to show the dashboard. The same 77 `taskpolicy` spawns took 0.45 s from a shell.

**Root Cause:** `RulesStore.init` promoted stale pids synchronously with `Process.waitUntilExit()`. On this macOS, `waitUntilExit()` services the calling thread's run loop and cost **66.5 ms per sequential spawn** (20 spawns = 1.33 s wall, 0.02 s user + 0.03 s sys). A termination handler plus `DispatchSemaphore` observed the same exits in **1.0 ms each**; raw `posix_spawn` + `waitpid` took 0.8 ms.

**Fix:** `TaskpolicyRunner` waits on a termination handler. Stale promotion moved out of `RulesStore.init` into a background task; `tick()`/`applyPids()` await it so a late promotion cannot undo a fresh rule.

**Verification (2026-12-02):** launch with 77 stale pids fell from 5.46–5.50 s (3 runs) to 0.70–1.06 s (4 runs); the applied file is consumed ~1.8 s after launch while the window is already up. `./scripts/test.sh`: 100 passed.

**Lesson logged:** Wall-clock in a GUI app is not CPU. A blocking API that polls a run loop can add seconds at 60 ms a call while showing almost no CPU time.

---

## Fresh Install Opens a 1×32 Dashboard (Native 2.0)

**Problem:** With no saved `windowBounds`, the dashboard opened as a 1 px wide sliver.

**Root Cause:** `NSWindow(contentViewController:)` sizes itself to the hosting view's fitting size; SwiftUI reported 1×32 before layout. Setting `contentMinSize` afterwards only constrains user resizing, not the initial frame.

**Fix:** `presentDashboard` sets the content size to the 640×600 minimum when `applySavedFrame` reports no usable saved frame.

**Verification (2026-12-02):** a fresh-config smoke launch reports a 640×632 frame (640×600 content + titlebar), previously 1×32.

**Lesson logged:** A minimum size is not an initial size.

---

## Dashboard Open Scanned ~60 GB of Caches (Native 2.0)

**Problem:** Every launch spent seconds of disk I/O scanning WeChat, Edge, Notion, Homebrew, `~/Library/Caches` and more, even when the Disk tab was never opened. The Memory sampler and sleep-assertion reader also ran regardless of which tab was visible.

**Root Cause:** `setDashboardVisible(true)` eagerly called `refreshDiskIfNeeded`, `refreshMemory` and `refreshAssertions`.

**Fix:** Panel work follows the selected tab; the window's occlusion state pauses it. The Disk scan starts on first selection of the Disk tab. Measured scan cost: 12 existing paths, ~2.5–4 s wall at four-way `du` concurrency, ~60 GB traversed.

**Verification (2026-12-02):** no `du -sk` at launch; the Disk tab starts four `du` processes ~500 ms after selection. Idle CPU with an active session fell from 0.60 s/30 s (2.0%) to 0.18 s/30 s (0.6%).

**Lesson logged:** "Dashboard is visible" is not "the user is looking at this panel". Bind work to the selected tab, not to the window.

---

## Tab Gating Must Include the Consumers (Native 2.0)

**Problem:** After panel work was bound to the selected tab, Core's "Live core" badges showed "—" for every app and Disk's usage card showed "Waiting for the first system sample…" unless the user first opened Memory & Heat.

**Root Cause:** `refreshMemory()` was gated on `visibleTab == .memory`, but `CoreTab.coreState` and `DiskTab.disk`/`ramGB` render from the same `state.memory` snapshot. The tab that produces a datum is not necessarily the only tab that reads it.

**Fix:** The snapshot is allowed for `.memory`, `.core` and `.disk`; Core runs the 10 s sampler while selected; Disk takes one snapshot on selection and on rescan/delete.

**Verification (2026-12-02):** headless Core smoke screenshot shows live `full`/`eco` badges; Disk smoke shows **14 GB free of 460 GB, 97% used** and the RAM hibernation warning without visiting Memory & Heat.

**Lesson logged:** When gating work by screen, enumerate the consumers of its output, not just the panel it is named after.

---

## A Quit Path Must Await In-Flight Repair (Native 2.0)

**Problem:** Moving the startup stale-pid restore into a background task opened a race with quit and Nuclear: `restoreAll()` could clear `core-applied.json` while the promotion was half done, stranding the remaining pids in background QoS with no record.

**Root Cause:** `RulesStore.restoreAll()` promoted its own set and called `saveApplied()` without awaiting the restore task started by `restoreStaleInBackground()`.

**Fix:** `restoreAll()` begins with `await awaitStaleRestore()`. The regression test `Quit waits for the startup restore before promoting` holds the stale apply open; without the await it promotes only the live pid, with it the stale pid is promoted first.

**Lesson logged:** A background repair is not finished until every destructive path either waits for it or cannot overlap it.

---

## Vault Eligibility Must Require a Real .app Bundle (Native 2.0)

**Problem:** The first `AppVault.eligibility` accepted the application root
itself (`~/Applications`) and paths nested inside a bundle
(`/Applications/Foo.app/Contents/MacOS/Foo`). A bad caller could move the whole
Applications folder or rip an executable out of a live bundle.

**Root Cause:** Containment used a string prefix check that returned true when
`path == root`, and there was no requirement that the candidate be a directory
with an `.app` suffix or that no ancestor was itself a bundle.

**Fix:** Require a strict descendant of an allowed root, an existing directory
with an `.app` suffix, and no `.app` ancestor under the root. Resolve symlinks
before containment so a symlinked parent cannot escape the roots. Tests cover
the root, a plain file, a nested executable, a nested `.app`, and a symlinked
parent.

**Lesson logged:** A path check that only asks "is this under the folder?" is
not an app check. Ask what the path *is*, not only where it starts.

---

## A Vault Manifest Must Be Loaded Before It Is Overwritten (Native 2.0)

**Problem:** `AppVault.vault()` saved the in-memory `entries` wholesale. If the
existing manifest was corrupt or `load()` had not run, vaulting B wrote a
manifest containing only B; bundle A stayed hidden with no record.

**Root Cause:** `init` did not load, `load()` could throw, and `save()` did not
check whether the on-disk manifest had ever been read.

**Fix:** Track `manifestSynchronized`, set only by a successful `load()`
(including the missing-file case) or a successful `save()`. `vault()` and
`save()` throw `manifestNotLoaded` when the manifest exists but this instance
never loaded it. Tests cover the overwrite scenario.

**Lesson logged:** A manifest is state, not a cache. Never replace a file whose
current contents you have not successfully read.

---

## Quit Only After the Vault Preflight Passes (Native 2.0)

**Problem:** The controller terminated the target app, then called
`AppVault.vault()`, which discovered a missing manifest, an occupied
destination, or an unsafe bundle id. The user lost the running app and the
vault failed.

**Root Cause:** The destructive step (quit) ran before the checks that could
reject the operation; the warning said vault actions were disabled but nothing
enforced it.

**Fix:** Add `AppVault.preflightVault(...)` and call it before any
`terminate()`. Track a failed manifest load as `vaultUnavailable`; disable the
Vault segments and refuse the action before touching the app. Re-query running
instances after the quit poll so a relaunch aborts the move.

**Lesson logged:** Order every destructive flow as validate → destroy → commit.
A preflight that runs after the quit is a postmortem.

---

## Never Offer to Vault the App Itself (Native 2.0)

**Problem:** The Focus tab listed every installed app, including
`/Applications/MacClosedAwake.app`. Choosing Vault sent `terminate()` to the
running app; the process exited before the move, so the vault never happened.

**Root Cause:** The app list and the controller had no self-bundle guard; only
the activation observer ignored the app's own bundle id.

**Fix:** Filter `Bundle.main.bundleIdentifier` from the rows, and refuse the
self bundle in `setMode` and `vaultApp` before any preflight or terminate.

**Lesson logged:** An app that manages other apps must treat itself as a
special case in every action, not only in the observer.

---

## A 640 pt Table Must Not Wrap Its Mode Labels (Native 2.0)

**Problem:** At the 640 pt content minimum, the Focus tab's app table wrapped
“BLOCK ONLY” vertically and stretched rows; a redundant system tag beside the
app name had been compressed to zero width and produced a stray vertical
dashed line.

**Root Cause:** A duplicate “BLOCK ONLY” tag competed with the Mode column for
a narrow row; the table did not constrain the Mode column or row height.

**Fix:** Remove the duplicate tag; keep “Block only”/“Vault unavailable” on one
line (`lineLimit(1)`, `fixedSize(horizontal: true)`); give Mode a fixed 200 pt
column; use uniform `minHeight` rows and explicit 1 pt separators instead of
`Divider()`.

**Verification (2026-12-02):** headless Focus-tab smoke at 640×600 shows
single-height rows, one-line labels, and no vertical artifact
(`docs/images/focus-tab.png`).

**Lesson logged:** A minimum window size is a layout test, not just a resize
limit. Duplicate labels in a narrow column fail loudly.

---

## Summary of Verified Pitfalls

| Issue | Status | Fix Applied |
|-------|--------|-------------|
| Ed25519 multi-line loading | ✅ Fixed | Extended .env loader |
| Lemon Squeezy dead code | ✅ Fixed | Complete removal |
| Test Stripe links | ⏸ Pending | TODO comments added, must swap before launch |
| Activation code format | ✅ Resolved | Ed25519 selected & implemented |
| GitHub push decision | ⏸ Owner-gated | Command prepared, waiting for approval |
| `waitUntilExit` run-loop floor | ✅ Fixed | Termination handler wait; background stale restore |
| Fresh-install 1×32 window | ✅ Fixed | 640×600 default when no saved frame |
| Eager dashboard scan/sampling | ✅ Fixed | Tab-gated work + occlusion pause |
| Tab gating missed output consumers | ✅ Fixed | Core/Disk snapshot the memory data they render |
| Quit raced the background restore | ✅ Fixed | `restoreAll()` awaits the restore first |
| Vault accepted root/nested paths | ✅ Fixed | Strict `.app` descendant + symlink resolution |
| Vault manifest overwrite | ✅ Fixed | `manifestSynchronized` / `manifestNotLoaded` |
| Vault quit before preflight | ✅ Fixed | `preflightVault` before `terminate()` |
| App could vault itself | ✅ Fixed | Self-bundle filter + controller guards |
| Focus table wrapped labels | ✅ Fixed | Fixed Mode column, one-line labels, uniform rows |

---

*Last updated: 2026-12-02. Native 2.0 performance and Focus Shield pitfalls added.*
