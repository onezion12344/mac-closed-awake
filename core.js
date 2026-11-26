// Per-app CPU core policy.
//
// macOS has no cpuset/taskset. The only lever is QoS: `taskpolicy -b` puts a
// process into background scheduling, which the Apple Silicon scheduler biases
// onto the efficiency cores. There is no way to force a process onto the
// performance cores — `taskpolicy -c` only clamps downward — so "Full" means
// the OS default, not a pin. Verified on macOS 26: 4P+6E, `-b` halved a
// single-thread burner's throughput and `ps -o pri` dropped 31 -> 4.
//
// `-b` is inherited by children, so applying it to an app's main pid covers
// anything it launches afterwards. Existing helpers are covered by applying to
// the app's whole pid group, which the Memory panel already groups correctly.
const fs = require('fs')
const path = require('path')
const { execFile, execFileSync } = require('child_process')
const { promisify } = require('util')

const execFileAsync = promisify(execFile)

const MODES = new Set(['full', 'eco', 'auto'])
const FREE_LIMIT = 5
const TASKPOLICY = fs.existsSync('/usr/sbin/taskpolicy') ? '/usr/sbin/taskpolicy' : 'taskpolicy'
const TICK_MS = 2000
// Focus changes are the one thing worth reacting to faster than a full tick:
// a user who clicks an Auto app and finds it still on E-cores for two seconds
// reads that as a bug. This poll only spawns `lsappinfo front` (~0.2 ms CPU).
const FOCUS_POLL_MS = 700

let DATA_DIR = null
let store = { version: 1, rules: {} }
let ticking = false
let controlled = new Map() // bundleId -> { pids: Set<number> } last tick's targets
let lastApplied = new Map() // pid -> 'eco' | 'full'
// Pids demoted outside the rule engine (the thermal guard). They hold no rule,
// so tick would drop them from lastApplied and restoreAll would never promote
// them on quit — leaving an app stuck on E-cores after this app exits.
const pinned = new Set()

function init(dir) {
  if (dir) DATA_DIR = dir
  load()
  // A previous run may have died without its quit handler: those pids are
  // still demoted, and this is the only chance to undo it before we start
  // re-applying rules. Synchronous on purpose — no tick or user action can
  // race it (init runs before the window exists, and the list is tiny).
  const n = restoreStale()
  if (n) console.error(`[MCA] core: restored ${n} pid(s) demoted by a previous run`)
}

function storePath() {
  return path.join(DATA_DIR || path.join(require('os').homedir(), 'Library', 'Application Support', 'mac-closed-awake'), 'core-rules.json')
}

// Only pids we actually demoted. A full/unknown pid is not our business, and
// restoring an unrelated process is harmless anyway (promotion is the safe
// direction). Guarded on DATA_DIR so tests that never init() cannot write
// into the real profile.
function appliedPath() {
  return path.join(DATA_DIR || path.join(require('os').homedir(), 'Library', 'Application Support', 'mac-closed-awake'), 'core-applied.json')
}

function saveApplied() {
  if (!DATA_DIR) return
  const map = {}
  for (const [pid, mode] of lastApplied) if (mode === 'eco') map[pid] = 'eco'
  try {
    fs.mkdirSync(path.dirname(appliedPath()), { recursive: true })
    fs.writeFileSync(appliedPath(), JSON.stringify(map))
  } catch (e) {
    console.error('[MCA] core applied-state write failed:', e.message)
  }
}

function restoreStale() {
  if (!DATA_DIR) return 0
  let map = {}
  try { map = JSON.parse(fs.readFileSync(appliedPath(), 'utf8')) } catch {}
  const pids = Object.keys(map || {}).map(Number)
    .filter(p => Number.isInteger(p) && p > 1 && p !== process.pid && p !== process.ppid)
  for (const pid of pids) {
    try { execFileSync(TASKPOLICY, ['-B', '-p', String(pid)], { timeout: 2000, stdio: 'ignore' }) } catch {}
  }
  try { fs.unlinkSync(appliedPath()) } catch {}
  return pids.length
}

function load() {
  try {
    const raw = JSON.parse(fs.readFileSync(storePath(), 'utf8'))
    if (raw && typeof raw === 'object') {
      store.version = 1
      store.rules = raw.rules && typeof raw.rules === 'object' ? raw.rules : {}
      // Drop anything an older/hand-edited file could carry.
      for (const [id, r] of Object.entries(store.rules)) {
        if (!r || !MODES.has(r.mode)) delete store.rules[id]
      }
    }
  } catch {
    store = { version: 1, rules: {} }
  }
  return store
}

function save() {
  try {
    fs.mkdirSync(path.dirname(storePath()), { recursive: true })
    fs.writeFileSync(storePath(), JSON.stringify(store, null, 2))
  } catch (e) {
    console.error('[MCA] core rules save failed:', e.message)
  }
}

// ── Pure logic (unit-tested) ────────────────────────────────────────────────

// `lsappinfo list` is one call that returns the front marker, bundle ids,
// bundle paths, pids and process type for every registered app. No permission
// prompt, no Accessibility grant.
//
// The `(in front)` marker is not trustworthy on its own: two apps can carry it
// at the same time (a UIElement panel and the real foreground app), and it has
// been observed missing entirely. The ASN is the stable identity, so we keep it
// and let the caller resolve the authoritative front app with `lsappinfo front`.
function parseLsappinfo(text) {
  const apps = []
  let cur = null
  let front = null

  const flush = () => {
    if (cur && cur.bundleId && cur.pid) apps.push(cur)
    cur = null
  }

  for (const line of String(text || '').split('\n')) {
    const head = line.match(/^\s*\d+\)\s+"(.*)"\s+ASN:([^:]+):(.*)$/)
    if (head) {
      flush()
      cur = {
        name: head[1],
        asn: head[2],
        bundleId: null,
        bundlePath: '',
        pid: null,
        type: null,
        front: /\(in front\)/.test(head[3]),
      }
      continue
    }
    if (!cur) continue
    const b = line.match(/^\s*bundleID="([^"]+)"/)
    if (b) { cur.bundleId = b[1]; continue }
    const bp = line.match(/^\s*bundle path="([^"]+)"/)
    if (bp) { cur.bundlePath = bp[1]; continue }
    const p = line.match(/^\s*pid\s*=\s*(\d+)/)
    if (p) {
      cur.pid = parseInt(p[1], 10)
      const t = line.match(/\btype="([^"]+)"/)
      if (t) cur.type = t[1]
      continue
    }
  }
  flush()

  for (const a of apps) if (a.front) front = a.bundleId
  return { apps, front }
}

function activeRules(rules) {
  return Object.entries(rules || {}).filter(([, r]) => r && r.mode !== 'full')
}

// `existingMode` is the rule before the change (null for a new rule). A free
// install cannot hold more than FREE_LIMIT active rules; changing one that is
// already active does not consume another slot.
function validateChange({ isPro, mode, existingMode, activeCount }) {
  if (!MODES.has(mode)) return { ok: false, reason: 'invalid' }
  if (mode === 'auto' && !isPro) return { ok: false, reason: 'pro' }
  const wasActive = existingMode && existingMode !== 'full'
  if (!isPro && mode !== 'full' && !wasActive && activeCount >= FREE_LIMIT) {
    return { ok: false, reason: 'limit', limit: FREE_LIMIT }
  }
  return { ok: true }
}

// The per-app rule is the whole policy. Eco and Full are fixed; Auto follows
// focus. There is deliberately no global "auto everything" switch: it made the
// list ambiguous (was a listed app also affected by the master?) and its effect
// overlapped App Nap's.
function desiredMode({ ruleMode, isFront }) {
  if (ruleMode === 'eco') return 'eco'
  if (ruleMode === 'full') return 'full'
  if (ruleMode === 'auto') return isFront ? 'full' : 'eco'
  return null
}

// Free configs can outlive their tier (a copied Application Support folder).
// Enforce the five oldest active rules; the rest are surfaced as locked and
// get promoted rather than silently staying demoted.
function allowedRuleIds(rules, isPro) {
  if (isPro) return new Set(Object.keys(rules || {}))
  const active = activeRules(rules)
    .sort(([, a], [, b]) => (a.addedAt || 0) - (b.addedAt || 0))
    .slice(0, FREE_LIMIT)
    .map(([id]) => id)
  return new Set(active)
}

// Pick the outermost bundle for a set of pids: the Memory panel groups by
// outermost `.app`, so its row must map to that same bundle, not a helper.
function bundleForPids(pids, apps) {
  const set = new Set(pids || [])
  const matches = (apps || []).filter(a => set.has(a.pid))
  if (!matches.length) return null
  matches.sort((a, b) => (a.bundlePath || '').split('/').length - (b.bundlePath || '').split('/').length)
  return matches[0].bundleId
}

// ── Runtime ─────────────────────────────────────────────────────────────────

// `lsappinfo front` returns the ASN of the app that actually holds keyboard
// focus. This is the authoritative answer; the `(in front)` markers inside
// `lsappinfo list` are not (see parseLsappinfo).
async function frontAsn() {
  try {
    const { stdout } = await execFileAsync('lsappinfo', ['front'], { timeout: 4000 })
    const m = String(stdout).match(/ASN:([^:\s]+):/)
    return m ? m[1] : null
  } catch {
    return null
  }
}

async function listApps() {
  const [{ stdout }, asn] = await Promise.all([
    execFileAsync('lsappinfo', ['list'], { maxBuffer: 32 * 1024 * 1024, timeout: 8000 }),
    frontAsn(),
  ])
  const parsed = parseLsappinfo(stdout)
  if (asn) {
    const hit = parsed.apps.find(a => a.asn === asn)
    if (hit) return { apps: parsed.apps, front: hit.bundleId, frontSource: 'asn' }
    // The front ASN was valid but matched no bundle-bearing app (a desktop
    // process, or a registration race). Fall through to the markers.
    return { apps: parsed.apps, front: parsed.front, frontSource: 'marker' }
  }
  return { apps: parsed.apps, front: parsed.front, frontSource: 'marker-only' }
}

async function taskpolicy(flag, pid) {
  if (!Number.isInteger(pid) || pid <= 1 || pid === process.pid) return false
  try {
    await execFileAsync(TASKPOLICY, [flag, '-p', String(pid)], { timeout: 5000 })
    return true
  } catch {
    return false
  }
}

async function applyPids(pids, mode, opts = {}) {
  const list = [...new Set((pids || []).filter(p =>
    Number.isInteger(p) && p > 1 && p !== process.pid && p !== process.ppid))]
  const flag = mode === 'eco' ? '-b' : '-B'
  for (const pid of list) {
    const ok = await taskpolicy(flag, pid)
    if (ok) {
      lastApplied.set(pid, mode)
      if (opts.keep) pinned.add(pid)
      else pinned.delete(pid)
    }
  }
  saveApplied()
  return list.length
}

// One ppid snapshot per tick, only when a bundle we have not seen before needs
// its existing children covered. Children spawned later inherit `-b` anyway.
async function descendantMap() {
  try {
    const { stdout } = await execFileAsync('ps', ['-Ao', 'pid=,ppid='], { maxBuffer: 16 * 1024 * 1024, timeout: 8000 })
    const children = new Map()
    for (const line of stdout.split('\n')) {
      const m = line.trim().match(/^(\d+)\s+(\d+)$/)
      if (!m) continue
      const pid = parseInt(m[1], 10)
      const ppid = parseInt(m[2], 10)
      if (!children.has(ppid)) children.set(ppid, [])
      children.get(ppid).push(pid)
    }
    return children
  } catch {
    return new Map()
  }
}

function withDescendants(root, children) {
  const out = new Set([root])
  const stack = [root]
  while (stack.length) {
    const pid = stack.pop()
    for (const c of children.get(pid) || []) {
      if (!out.has(c)) { out.add(c); stack.push(c) }
    }
  }
  return out
}

async function tick({ isPro } = {}) {
  if (ticking) return
  // Nothing to enforce and nothing left to restore: no process scan at all.
  if (activeRules(store.rules).length === 0 && controlled.size === 0) return
  ticking = true
  try {
    const { apps, front } = await listApps()
    const byBundle = new Map()
    for (const app of apps) {
      const prev = byBundle.get(app.bundleId)
      // Prefer the outermost bundle path when a bundle id appears twice.
      if (!prev || (app.bundlePath || '').length < (prev.bundlePath || '').length) byBundle.set(app.bundleId, app)
    }

    const allowed = allowedRuleIds(store.rules, isPro === true)
    const targets = new Map() // bundleId -> { mode, app }
    const nextControlled = new Map()

    for (const app of byBundle.values()) {
      const rule = store.rules[app.bundleId]
      let mode = null
      if (rule) {
        // A locked over-limit rule is promoted, not silently enforced.
        if (rule.mode !== 'full' && !allowed.has(app.bundleId)) mode = 'full'
        else mode = desiredMode({ ruleMode: rule.mode, isFront: app.bundleId === front })
      }
      if (mode) targets.set(app.bundleId, { mode, app })
    }

    // Bundles we controlled last tick but no longer target (rule removed,
    // master switched off) go back to the OS default.
    const promote = []
    for (const [bundleId, rec] of controlled) {
      if (!targets.has(bundleId)) promote.push(...rec.pids)
    }

    let children = null
    for (const [bundleId, { mode, app }] of targets) {
      const prev = controlled.get(bundleId)
      let pids
      // Rebuild the pid set when the mode flips: children spawned while the
      // app was promoted did not inherit the later demotion.
      if (prev && prev.root === app.pid && prev.mode === mode) {
        pids = prev.pids
      } else {
        if (!children) children = await descendantMap()
        pids = withDescendants(app.pid, children)
      }
      nextControlled.set(bundleId, { pids, root: app.pid, mode })
      for (const pid of pids) {
        if (lastApplied.get(pid) === mode) continue
        const ok = await taskpolicy(mode === 'eco' ? '-b' : '-B', pid)
        if (ok) lastApplied.set(pid, mode)
      }
    }

    for (const pid of promote) {
      if (lastApplied.get(pid) !== 'full') {
        const ok = await taskpolicy('-B', pid)
        if (ok) lastApplied.set(pid, 'full')
      }
    }

    // Forget pids that are no longer part of any controlled bundle. Keep the
    // map from growing across app relaunches.
    const live = new Set()
    for (const rec of nextControlled.values()) for (const pid of rec.pids) live.add(pid)
    for (const pid of [...lastApplied.keys()]) if (!live.has(pid) && !pinned.has(pid)) lastApplied.delete(pid)
    saveApplied()

    controlled = nextControlled
  } catch (e) {
    console.error('[MCA] core tick failed:', e.message)
  } finally {
    ticking = false
  }
}

async function setRule(bundleId, name, mode, { isPro, pids } = {}) {
  if (!bundleId || typeof bundleId !== 'string') return { ok: false, reason: 'invalid' }
  const existing = store.rules[bundleId]
  const check = validateChange({
    isPro: isPro === true,
    mode,
    existingMode: existing ? existing.mode : null,
    activeCount: activeRules(store.rules).length,
  })
  if (!check.ok) return check

  store.rules[bundleId] = {
    mode,
    name: String(name || bundleId),
    addedAt: existing && existing.addedAt ? existing.addedAt : Date.now(),
  }
  save()
  if (mode === 'full') await applyPids(pids, 'full')
  else await applyPids(pids, 'eco')
  return { ok: true, mode }
}

async function removeRule(bundleId, { pids } = {}) {
  if (!store.rules[bundleId]) return { ok: true }
  delete store.rules[bundleId]
  save()
  if (pids && pids.length) await applyPids(pids, 'full')
  // Leave `controlled` alone: the next tick promotes anything that is no
  // longer targeted, including pids the renderer did not know about.
  return { ok: true }
}

function getState({ isPro } = {}) {
  const allowed = allowedRuleIds(store.rules, isPro === true)
  const rules = Object.entries(store.rules).map(([bundleId, r]) => ({
    bundleId,
    name: r.name,
    mode: r.mode,
    addedAt: r.addedAt || 0,
    locked: r.mode !== 'full' && !allowed.has(bundleId),
  }))
  return {
    rules,
    limit: FREE_LIMIT,
    activeCount: activeRules(store.rules).length,
    isPro: isPro === true,
  }
}

// Called on quit before the process dies. A demoted process still works, just
// slower — but the user loses the only UI that could undo it, so we restore.
async function restoreAll() {
  const pids = new Set()
  for (const rec of controlled.values()) for (const pid of rec.pids) pids.add(pid)
  for (const pid of lastApplied.keys()) pids.add(pid)
  for (const pid of pinned) pids.add(pid)
  for (const pid of pids) await taskpolicy('-B', pid)
  controlled.clear()
  lastApplied.clear()
  pinned.clear()
  saveApplied()
}

function start(getIsPro) {
  const tickNow = () => tick({ isPro: getIsPro() }).catch(() => {})
  const timer = setInterval(tickNow, TICK_MS)
  if (timer.unref) timer.unref()

  // Focus poll. A full tick costs two process spawns plus a ppid walk; this one
  // costs a single `lsappinfo front` (~0.2 ms of CPU) and only fires a tick
  // when the front ASN actually changes. It runs only while an Auto rule
  // exists — with none, nothing depends on focus, so it costs nothing.
  let lastFront = null
  let polling = false
  const focusTimer = setInterval(async () => {
    if (polling) return
    const hasAuto = Object.values(store.rules).some(r => r && r.mode === 'auto')
    if (!hasAuto) { lastFront = null; return }
    polling = true
    try {
      const asn = await frontAsn()
      if (!asn) return
      const changed = lastFront !== null && asn !== lastFront
      lastFront = asn
      if (changed) tickNow()
    } finally {
      polling = false
    }
  }, FOCUS_POLL_MS)
  if (focusTimer.unref) focusTimer.unref()
  return timer
}

module.exports = {
  init,
  start,
  tick,
  restoreAll,
  applyPids,
  setRule,
  removeRule,
  getState,
  listApps,
  bundleForPids,
  parseLsappinfo,
  validateChange,
  desiredMode,
  allowedRuleIds,
  FREE_LIMIT,
  TICK_MS,
  FOCUS_POLL_MS,
}
