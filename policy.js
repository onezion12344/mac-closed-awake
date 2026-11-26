// Pure decisions that the main process applies. Kept apart from main.js so
// they can be tested without Electron.

// Animation policy for this window.
//   strict  — animate only while the window has keyboard focus
//   visible — animate whenever it is on screen; a Stage Manager thumbnail
//             counts as on screen, hidden or minimised does not
//   always  — never pause
const POLICIES = new Set(['strict', 'visible', 'always'])

function animPolicy(cfg) {
  const p = cfg && cfg.animationPolicy
  return POLICIES.has(p) ? p : 'strict'
}

function shouldPauseAnimations(policy, focused, visible) {
  if (policy === 'always') return false
  if (policy === 'visible') return !visible
  return !focused || !visible
}

module.exports = { animPolicy, shouldPauseAnimations }
