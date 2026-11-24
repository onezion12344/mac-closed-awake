// Integration: real `taskpolicy` against real processes. Run with `npm test`.
const test = require('node:test')
const assert = require('node:assert')
const os = require('node:os')
const fs = require('node:fs')
const path = require('node:path')
const { execFileSync, spawn } = require('node:child_process')
const core = require('../core')

const sleep = (ms) => new Promise(r => setTimeout(r, ms))

function pri(pid) {
  const out = execFileSync('ps', ['-o', 'pri=', '-p', String(pid)], { encoding: 'utf8' }).trim()
  return parseInt(out, 10)
}

// `ps pri` is a live thread priority: 4-5 under background scheduling, but it
// can drift lower for a busy loop. Anything above 5 is not background.
const isBackground = (pid) => pri(pid) <= 5

test('applyPids demotes and restores a live process', async () => {
  const child = spawn('sh', ['-c', 'while :; do :; done'], { stdio: 'ignore' })
  await sleep(300)
  try {
    assert.ok(!isBackground(child.pid), 'baseline should not be background')
    await core.applyPids([child.pid], 'eco')
    await sleep(200)
    assert.ok(isBackground(child.pid), 'eco should put the process in background scheduling')
    await core.applyPids([child.pid], 'full')
    await sleep(200)
    // `ps pri` is a live thread priority and drifts a few points; what matters
    // is that it is no longer the background value.
    assert.ok(!isBackground(child.pid), 'full should leave background scheduling')
  } finally {
    child.kill('SIGKILL')
  }
})

test('applyPids refuses pid 1 and itself', async () => {
  assert.equal(await core.applyPids([1], 'eco'), 0)
  assert.equal(await core.applyPids([process.pid], 'eco'), 0)
  assert.equal(pri(process.pid) >= 20, true)
})

test('listApps parses the real system list', async () => {
  const { apps, front } = await core.listApps()
  assert.ok(apps.length > 5, `expected apps, got ${apps.length}`)
  for (const a of apps) {
    assert.ok(a.bundleId, 'every app has a bundle id')
    assert.ok(Number.isInteger(a.pid) && a.pid > 1)
  }
  assert.ok(front, 'frontmost app is reported')
})

test('rules persist, enforce the free limit, and restore on removal', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mca-core-test-'))
  try {
    core.init(dir)
    const child = spawn('sh', ['-c', 'while :; do :; done'], { stdio: 'ignore' })
    await sleep(300)
    try {
      assert.ok(!isBackground(child.pid))
      // A fake bundle for a real pid, so we can exercise setRule end to end.
      const fake = 'test.fake.bundle'
      const r = await core.setRule(fake, 'FakeApp', 'eco', { isPro: true, pids: [child.pid] })
      assert.equal(r.ok, true)
      assert.ok(isBackground(child.pid))

      // Free tier: auto is refused.
      const auto = await core.setRule(fake, 'FakeApp', 'auto', { isPro: false, pids: [child.pid] })
      assert.equal(auto.reason, 'pro')

      // Fill the free limit, then the sixth is refused.
      for (let i = 0; i < 4; i++) {
        const rr = await core.setRule(`test.fill.${i}`, `Fill${i}`, 'eco', { isPro: false })
        assert.equal(rr.ok, true)
      }
      const sixth = await core.setRule('test.overflow', 'Overflow', 'eco', { isPro: false })
      assert.equal(sixth.reason, 'limit')

      const state = core.getState({ isPro: false })
      assert.equal(state.activeCount, 5)
      assert.equal(state.limit, 5)

      // Persisted: a fresh init reads the same rules back.
      core.init(dir)
      assert.equal(core.getState({ isPro: false }).rules.length, 5)

      // Removing a rule frees a slot and promotes the pid.
      await core.removeRule(fake, { pids: [child.pid] })
      assert.ok(!isBackground(child.pid))
      assert.equal(core.getState({ isPro: false }).activeCount, 4)
    } finally {
      child.kill('SIGKILL')
    }
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
})

test('a demoted pid left behind by a crashed run is restored on next init', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mca-core-test-'))
  try {
    core.init(dir)
    const child = spawn('sh', ['-c', 'while :; do :; done'], { stdio: 'ignore' })
    await sleep(300)
    try {
      await core.applyPids([child.pid], 'eco')
      assert.ok(isBackground(child.pid))
      const saved = JSON.parse(fs.readFileSync(path.join(dir, 'core-applied.json'), 'utf8'))
      assert.equal(saved[child.pid], 'eco', 'demoted pid is recorded for crash safety')

      // Next launch after a crash: init must promote before rules re-apply.
      core.init(dir)
      assert.ok(!isBackground(child.pid), 'init restores pids a previous run left demoted')
      assert.equal(fs.existsSync(path.join(dir, 'core-applied.json')), false)
    } finally {
      child.kill('SIGKILL')
    }
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
})

test('restoreAll promotes everything it touched', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mca-core-test-'))
  try {
    core.init(dir)
    const a = spawn('sh', ['-c', 'while :; do :; done'], { stdio: 'ignore' })
    const b = spawn('sh', ['-c', 'while :; do :; done'], { stdio: 'ignore' })
    await sleep(300)
    try {
      await core.applyPids([a.pid, b.pid], 'eco')
      assert.ok(isBackground(a.pid))
      await core.restoreAll()
      assert.ok(!isBackground(a.pid))
      assert.ok(!isBackground(b.pid))
    } finally {
      a.kill('SIGKILL'); b.kill('SIGKILL')
    }
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
})
