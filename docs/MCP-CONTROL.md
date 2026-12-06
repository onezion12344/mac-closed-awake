# MCP control plane — every app capability as a tool

2026-12-06. The MCP server is no longer only sleep + workload declarations.
The running app now serves a same-user control socket, and the MCP server
advertises the app's own capability catalogue. Adding a capability to the app
is enough for it to appear as a named MCP tool; there is no second switch to
forget.

## Architecture

```
Claude Code / agent
        │ stdio MCP
        ▼
mcp/server.ts
        │ JSON line, one request per connection
        ▼
~/Library/Application Support/mac-closed-awake/control.sock  (0600)
        │
        ▼
AppControlServer (AppKit target)
        │
        ▼
AppControlAPI — the same AppState the UI uses
```

- The socket is **0600**, and every accepted client is checked with
  `getpeereid` against the app's uid. It is not a network service.
- The app is the single owner of state. The MCP server never writes config,
  drives `taskpolicy`, or moves a bundle itself.
- `mca_capabilities` returns the catalogue: tool name, command, description,
  argument schema, destructive flag.
- `mca_control` is the escape hatch: pass `command` + `args`. Named tools
  (`mca_freeze_app`, `mca_focus_set_app_mode`, …) are advertised from the same
  catalogue when the app is running.
- The existing sleep tools (`mca_start` / `mca_stop` / `mca_status`) still use
  the helper socket, so they keep working even when the dashboard is closed.
  The workload declaration tools still use `agent-intents.json`.

## Capability catalogue

| Group | MCP tools | What they do |
|---|---|---|
| Status | `mca_app_status` | Session, sanitised config, helper, power, thermal, rules, agents, focus, memory summary, frozen list. |
| Timer | `mca_session_start`, `mca_session_stop` | Start a timed/forever keep-awake session or restore sleep. |
| Config | `mca_config_get`, `mca_config_set` | Read/write allowlisted settings: keep display, battery/force/grace, notifications, low motion in Low Power Mode, thermal, pin, frost effect/visibility/animation, agent-native toggle, language, writing style, Setup completion, and the full `backpack` object or `backpackEnabled`. |
| App rules | `mca_rules_list`, `mca_rule_set`, `mca_rule_remove` | Per-bundle Full/Eco/Auto, with the same Pro/free limits as the UI. |
| Workload | `mca_workload_snapshot`, `mca_freeze_app`, `mca_unfreeze_app`, `mca_unfreeze_all`, `mca_kill_app` | Force a sample; SIGSTOP/SIGCONT the whole tree; the two-stage Kill. |
| Agents | `mca_agent_sessions`, `mca_agent_rule_set`, `mca_agent_rule_clear`, plus `mca_declare_workload` / `mca_clear_workload` / `mca_list_workloads` | Manual session/project/harness rules and TTL-bounded agent declarations. |
| Focus | `mca_focus_status`, `mca_focus_apps`, `mca_focus_start`, `mca_focus_stop`, `mca_focus_set_challenge`, `mca_focus_set_grace`, `mca_focus_set_app_mode`, `mca_focus_restore` | Off/Hide/Block/Vault, sessions, challenge choice, grace, installed-app scan, restore (restore still presents the in-app challenge). |
| Disk | `mca_disk_scan`, `mca_disk_delete`, `mca_disk_purge` | The same whitelist-only cleanup as the Disk tab; buffer-cache purge. |
| Blockers | `mca_blockers_list`, `mca_blocker_stop` | Read assertions; stop caffeinate / quit a regular app. System assertions remain read-only. |
| Licence | `mca_licence_status`, `mca_licence_activate`, `mca_licence_deactivate` | Offline Ed25519 licence state and activation. |
| Helper | `mca_helper_status`, `mca_helper_install` | Health, Low Power Mode, install/repair (may show an admin prompt). |
| System | `mca_nuclear`, `mca_open_tab`, `mca_quit` | Nuclear restore + shutdown/restart, open a dashboard tab, quit the app. |

Any command can also be called as:

```json
{"name":"mca_control","arguments":{"command":"workload.snapshot","args":{}}}
```

## Confirmation rules

The UI's destructive actions keep their guards in the control API too:

| Tool | Required argument |
|---|---|
| `mca_kill_app` | `confirm: true` |
| `mca_disk_delete` | `confirm: true` |
| `mca_disk_purge` | `confirm: true` |
| `mca_blocker_stop` | `confirm: true` |
| `mca_focus_set_app_mode` with `Vault` | `confirm: true` |
| `mca_nuclear` | `confirm: "shutdown"` or `"restart"` |
| `mca_quit` | `confirm: true` |

`mca_focus_restore` does not bypass the challenge: it opens the same in-app
challenge. An agent can trigger the restore, but the human still has to solve
it.

## Examples

```text
mca_app_status
mca_workload_snapshot
mca_freeze_app {"name":"Xcode"}
mca_unfreeze_all
mca_rule_set {"bundle_id":"com.apple.dt.Xcode","name":"Xcode","mode":"eco"}
mca_rule_set {"bundle_id":"com.apple.dt.Xcode","name":"Xcode","mode":"default"}
mca_agent_rule_set {"scope":"project","value":"/repo","mode":"eco"}
mca_focus_set_app_mode {"bundle_id":"com.example.app","mode":"Vault","confirm":true}
mca_open_tab {"tab":"Workload"}
```

## Limits and failure modes

- The app must be running for the control tools. If it is closed, the MCP
  server still lists the sleep tools and `mca_control`, but calls return
  `MacClosedAwake is not running`.
- `maxConcurrent` remains advisory on macOS; `mca_declare_workload` never kills
  a worker.
- `mca_focus_restore` requires the human challenge. There is no bypass tool.
- Nuclear and quit terminate the app; the response is sent before the process
  exits, but a caller must not assume the socket survives.
- A stale `control.sock` is unlinked at app launch; the app is the only owner.
- Windows/paths are not a remote API. The socket is local and same-user only.

## Verification

- Live: `status`, `capabilities`, `config.get`, `workload.snapshot`,
  `focus.apps`, `focus.status`, and `mca_app_status` through both the repo MCP
  server and the registered `~/.workbuddy/sleep-control-mcp/server.ts`.
- 45 MCP tools advertised (8 local + 37 app capabilities).
- The socket is `srw-------`; the app refuses a client whose uid differs.
- Swift tests: 221 / 39 suites (the control transport is exercised live, not
  through AppKit tests).
