# Agent-native rules — why `claude.exe` is visible but not schedulable, and the optional fix

> **Shipped in 2.14.0.** Session/project/harness rules and agent-declared
> Eco/Full budgets are live. A manual rule wins over a declaration; Auto for
> agent sessions is still a follow-up. The implementation contract is in
> `docs/WORKLOAD-FLOW.md`; the Linux reuse plan is in
> `docs/LINUX-SCHEDULER.md`.

## The symptom

Memory & Heat shows `claude.exe` as a binary row with 19 processes, 11.4 GB and
121.5% CPU. The Core tab has no row for it, so there is no way to set Eco/Full
for that group.

## Why

The two tabs answer different questions and use different identities.

- **Memory & Heat** samples every pid with libproc and groups processes by their
  executable label. `ProcessFilter.label(forPath:)` returns the last path
  component for anything that is not inside an `.app`
  (`Sources/MCACore/ProcessModel.swift:186`). That is why a bare `claude`,
  `node`, `python3.13` or `opencode-cli` can appear as a `bin` row. The row
  carries the pids, so Freeze can signal the whole group.
- **Core** is keyed by `CFBundleIdentifier`. `AppRule`/`RulesDocument` store
  rules in a `[bundleId: AppRule]` dictionary
  (`Sources/MCACore/Rules.swift:10-30`), `WorkspaceAppListing` only returns
  `NSWorkspace.shared.runningApplications` entries with a bundle identifier
  (`Sources/MCACore/Rules.swift:88-123`), and `WorkloadTab.rows` is built from
  configured rules plus `runningApps` (`Sources/MacClosedAwake/CoreTab.swift:31`).
  A bare executable has no bundle id, so it never enters that list.

The OS is not the limitation. `TaskpolicyRunner.apply` accepts any pid
(`Sources/MCACore/Rules.swift:129`), and `LibprocProcessTree.descendants(of:)`
already walks a full parent map (`Sources/MCACore/Rules.swift:183`). The rule
**model** is bundle-only; the enforcement layer is not.

The `full`/`eco` badge on the binary row is the aggregate kernel priority of its
processes, not proof that a Core rule exists.

## What the optional mode should be

A toggle, **off by default**, that adds an "Agent sessions" section to Core. It
treats an agent session — not an app bundle — as the unit.

### Targets

| Scope | Key | Lifetime | Use |
|---|---|---|---|
| **Session** | root pid + start time | until the session exits | "This Claude run is hogging the machine" |
| **Project** | canonical cwd | persistent | "Every agent working in this repo is Eco" |
| **Harness** | executable signature (`claude`, `codex`, `opencode`, …) | persistent | "All Codex work is background" |

A session is a root agent process plus every descendant. The root is the
harness process, not the terminal or the IDE that launched it. The project is
the root's cwd (read with `proc_pidinfo(PROC_PIDVNODEPATHINFO)`); the harness is
the root's executable basename plus a small allowlist. Discovery runs on the
existing 2 s tick.

### Modes

- **Eco**: `taskpolicy -b` on the root and every descendant.
- **Full**: `taskpolicy -B` on the same set.
- **Auto**: the session whose root is under the frontmost app (or whose project
  matches the front window) gets Full; the others get Eco. This is the
  agent-native version of the existing per-app Auto.

Rules are re-applied on every tick, because harnesses spawn helpers
(node, rg, tsserver, MCP servers) after the rule is set. Restore on removal,
on quit, and on session exit.

### Persistence

A separate `agent-rules.json` beside `core-rules.json`:

```json
{
  "version": 1,
  "rules": [
    { "target": "project", "value": "/Users/…/mac-closed-awake", "mode": "eco" },
    { "target": "harness", "value": "claude", "mode": "auto" }
  ]
}
```

Session rules are in memory only; a session id is not stable across a resume.

### UI

- Settings → **Agent-native rules** toggle.
- When on, Workload shows an "Agent sessions" section below the app table:
  harness icon, project name, short session id, pid count, live core, mode
  picker, and a scope menu (Session / Project / Harness).
- When off, the Core tab is exactly what it is today.
- Pro: the section is Pro-gated like Auto; free users see the rows but the mode
  pickers are locked. The existing five-app limit is unchanged.

### MCP

The shipped tools are:

```
mca_declare_workload { mode: "eco" | "full", project?, harness?, root_pid?,
                       max_concurrent?, ttl_seconds?, reason?, id? }
mca_clear_workload   { id }
mca_list_workloads
```

They write `agent-intents.json` atomically; the app reads it on the 2 s tick.
Matching is root pid > project > harness, and a manual rule always wins. This
is what makes the feature genuinely agent-native: a harness can declare "this
project is background work" before it starts, instead of a human clicking a
row.

`maxConcurrent` is advisory. It is displayed, not enforced; macOS has no
per-process CPU quota. A hard cap would be a separate opt-in that freezes or
kills over-budget children.

## Non-goals

- Not a security boundary; it is a scheduler bias.
- No root, no cgroups, no hard P-core pin — macOS has no cpuset.
- No per-thread or per-subagent control in v1; the session tree is the unit.
- Does not replace the bundle rules; app-level rules stay the default.

## Recommended first slice

1. Project + harness rules, persisted; session rules in memory.
2. Discovery for `claude` and `codex` only; the allowlist is easy to extend.
3. Manual Eco/Full; Auto after the manual path is stable.
4. UI behind the toggle; Pro-gated.
5. Tests: discovery with a fake process table, rule matching by project/harness,
   tree application, restore on exit, and the frontmost-Auto decision.

The binary rows in Memory are the proof that the pids are already there. The
missing work is a second rule dimension, not a new sampling path.
