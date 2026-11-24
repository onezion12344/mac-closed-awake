const test = require('node:test')
const assert = require('node:assert')
const {
  FREE_LIMIT,
  parseLsappinfo,
  validateChange,
  desiredMode,
  allowedRuleIds,
} = require('../core')

const FIXTURE = `
 1) "loginwindow" ASN:0x0-0x3003:
    bundleID="com.apple.loginwindow"
    bundle path="/System/Library/CoreServices/loginwindow.app"
    pid = 415 token=[sess=100022 pid=415 uid:0,0,4294967295 g:0,0 pV:948] type="UIElement" flavor=3
 2) "Renderer" ASN:0x0-0x9009:
    bundleID="com.example.SomeApp.helper"
    bundle path="/Applications/SomeApp.app/Contents/Frameworks/SomeApp Helper.app"
    pid = 900 token=[sess=100022 pid=900 uid:501,501,501] type="UIElement" flavor=3
 3) "SomeApp" ASN:0x0-0x8008: (in front)
    bundleID="com.example.someapp"
    bundle path="/Applications/SomeApp.app"
    pid = 800 token=[sess=100022 pid=800 uid:501,501,501] type="Foreground" flavor=3
 4) "nomad" ASN:0x0-0x7007:
    bundleID=[ NULL ]
    pid = 700 token=[sess=100022 pid=700 uid:501,501,501] type="BackgroundOnly" flavor=3
`

test('parseLsappinfo: front bundle, pids, nested helpers, null bundle ids', () => {
  const { apps, front } = parseLsappinfo(FIXTURE)
  assert.equal(front, 'com.example.someapp')
  assert.equal(apps.length, 3) // the [ NULL ] bundleID entry is not an app
  const main = apps.find(a => a.bundleId === 'com.example.someapp')
  assert.equal(main.pid, 800)
  assert.equal(main.name, 'SomeApp')
  assert.equal(main.bundlePath, '/Applications/SomeApp.app')
  assert.equal(main.type, 'Foreground')
  const helper = apps.find(a => a.pid === 900)
  assert.equal(helper.type, 'UIElement')
})

test('parseLsappinfo: empty input is safe', () => {
  assert.deepEqual(parseLsappinfo(''), { apps: [], front: null })
})

test('validateChange: free limit counts only active rules', () => {
  const base = { isPro: false, mode: 'eco' }
  assert.equal(validateChange({ ...base, existingMode: null, activeCount: 4 }).ok, true)
  assert.equal(validateChange({ ...base, existingMode: null, activeCount: 5 }).ok, false)
  assert.equal(validateChange({ ...base, existingMode: null, activeCount: 5 }).reason, 'limit')
  // changing an already-active rule does not consume another slot
  assert.equal(validateChange({ ...base, existingMode: 'eco', activeCount: 5 }).ok, true)
  // switching a full rule into an active one does
  assert.equal(validateChange({ ...base, existingMode: 'full', activeCount: 5 }).ok, false)
  // full itself is always allowed and never counts
  assert.equal(validateChange({ ...base, mode: 'full', existingMode: null, activeCount: 9 }).ok, true)
})

test('validateChange: pro is unlimited, auto is pro-only', () => {
  assert.equal(validateChange({ isPro: true, mode: 'eco', existingMode: null, activeCount: 50 }).ok, true)
  assert.equal(validateChange({ isPro: true, mode: 'auto', existingMode: null, activeCount: 50 }).ok, true)
  assert.equal(validateChange({ isPro: false, mode: 'auto', existingMode: null, activeCount: 0 }).reason, 'pro')
  assert.equal(validateChange({ isPro: false, mode: 'nonsense', existingMode: null, activeCount: 0 }).reason, 'invalid')
  assert.equal(FREE_LIMIT, 5)
})

test('desiredMode: eco is sticky, full is full, auto follows focus', () => {
  assert.equal(desiredMode({ ruleMode: 'eco', masterAuto: false, isFront: true }), 'eco')
  assert.equal(desiredMode({ ruleMode: 'eco', masterAuto: true, isFront: true }), 'eco')
  assert.equal(desiredMode({ ruleMode: 'full', masterAuto: true, isFront: false }), 'full')
  assert.equal(desiredMode({ ruleMode: 'auto', masterAuto: false, isFront: true }), 'full')
  assert.equal(desiredMode({ ruleMode: 'auto', masterAuto: false, isFront: false }), 'eco')
  assert.equal(desiredMode({ ruleMode: null, masterAuto: true, isFront: true }), 'full')
  assert.equal(desiredMode({ ruleMode: null, masterAuto: true, isFront: false }), 'eco')
  assert.equal(desiredMode({ ruleMode: null, masterAuto: false, isFront: false }), null)
})

test('allowedRuleIds: free enforces the first five active rules by age', () => {
  const rules = {
    a: { mode: 'eco', addedAt: 5 },
    b: { mode: 'auto', addedAt: 1 },
    c: { mode: 'eco', addedAt: 4 },
    d: { mode: 'full', addedAt: 0 },
    e: { mode: 'eco', addedAt: 3 },
    f: { mode: 'auto', addedAt: 2 },
    g: { mode: 'eco', addedAt: 6 },
  }
  const free = allowedRuleIds(rules, false)
  // five oldest active: b, f, e, c, a. d is full (free anyway). g is locked.
  assert.deepEqual([...free].sort(), ['a', 'b', 'c', 'e', 'f'])
  const pro = allowedRuleIds(rules, true)
  assert.equal(pro.size, 7)
  assert.ok(pro.has('g'))
})
