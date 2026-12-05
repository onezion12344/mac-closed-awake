---
name: mca
description: Keep Mac awake — even with lid closed. No sleep, ever. Uses privileged helper for password-free operation. Trigger: "不睡觉", "防睡眠", "合盖不睡", "keep awake", "prevent sleep", "never sleep", "mca".
version: "1.1.0"
---

# MacClosedAwake

**If this is your first time loading this skill**, the MCP server needs to be registered. Run:

```bash
claude mcp add sleep-control --transport stdio -- /opt/homebrew/bin/bun run ~/Projects/mac-closed-awake/mcp/server.ts
```

**Already configured?** Skip to usage.

## Usage

Ask Claude naturally:

- "不睡觉 30 分钟"
- "别睡，1 小时"
- "合盖不睡 2 小时"
- "恢复睡眠"
- "永远不睡"
- "把这个项目的 agent 放到 Eco，最多 2 个 worker，1 小时"

Claude will call the `mca_start` / `mca_stop` / `mca_status` MCP tools, or the
workload tools below.

## What it does

```
pmset -a disablesleep 1   # kernel-level sleep prevention — lid-close safe
pmset -a disablesleep 0   # restore normal
```

Runs via a privileged helper (Unix socket) — no password prompts after first install.

## MCP Tools

| Tool | Description |
|------|-------------|
| `mca_start(duration_seconds)` | Disable sleep. 0 = forever. Auto-restores. |
| `mca_stop()` | Immediately re-enable normal sleep |
| `mca_status()` | Check current state |
| `mca_declare_workload(mode, project?, harness?, root_pid?, max_concurrent?, ttl_seconds?)` | Declare an Eco/Full budget for matching agent sessions. `max_concurrent` is advisory. |
| `mca_clear_workload(id)` | Remove a declaration and restore its pids. |
| `mca_list_workloads()` | List active declarations and remaining time. |

Workload declarations are written to `agent-intents.json`; MacClosedAwake reads
them on its 2 s tick. A manual rule in Workload always wins over a declaration.
`mode` is a QoS bias, not a CPU quota; `maxConcurrent` is displayed but not
enforced on macOS.

## Requirements

- macOS 14+ (Apple Silicon or Intel)
- Bun (`/opt/homebrew/bin/bun`)
- Admin password (required once to install helper)
