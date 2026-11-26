const test = require('node:test')
const assert = require('node:assert')
const { animPolicy, shouldPauseAnimations } = require('../policy')

test('animPolicy: defaults to strict and rejects nonsense', () => {
  assert.equal(animPolicy({}), 'strict')
  assert.equal(animPolicy(null), 'strict')
  assert.equal(animPolicy({ animationPolicy: 'sometimes' }), 'strict')
  assert.equal(animPolicy({ animationPolicy: 'visible' }), 'visible')
  assert.equal(animPolicy({ animationPolicy: 'always' }), 'always')
})

test('shouldPauseAnimations: strict needs focus AND visibility', () => {
  assert.equal(shouldPauseAnimations('strict', true, true), false)
  assert.equal(shouldPauseAnimations('strict', false, true), true)
  assert.equal(shouldPauseAnimations('strict', true, false), true)
  assert.equal(shouldPauseAnimations('strict', false, false), true)
})

test('shouldPauseAnimations: visible ignores focus, pauses only when hidden', () => {
  // A Stage Manager thumbnail is visible but not focused; animation continues.
  assert.equal(shouldPauseAnimations('visible', false, true), false)
  assert.equal(shouldPauseAnimations('visible', true, true), false)
  assert.equal(shouldPauseAnimations('visible', false, false), true)
})

test('shouldPauseAnimations: always never pauses', () => {
  assert.equal(shouldPauseAnimations('always', false, false), false)
})
