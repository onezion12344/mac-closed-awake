# Linux agent scheduler — what A1 has, what to reuse, and the smallest useful v1

2026-12-06. Written from the A1 Ops bot's answer after the owner asked whether
the macOS workload scheduler could be extended to the Linux fleet. This is a
design note, not a deployed service.

## 1. What actually governs CPU, memory and concurrency on A1

- **Orca has no compute budget.** `orca orchestration worker-start` starts a
  supervised worker; `--timeout-ms` is a wait timeout, not a process TTL.
  `worker-stop` fences a dispatch and closes its terminal. There is no
  `maxConcurrent`, per-agent memory/CPU limit, or queue.
- **systemd runs every bot/agent under one user unit**, `orca-runtime.service`.
  Its drop-in (`~/.config/systemd/user/orca-runtime.service.d/memory.conf`)
  sets `MemoryHigh=7G`, `MemoryMax=8G`. `systemctl --user show` reports
  `CPUQuotaPerSecUSec=infinity`, `CPUWeight` and `IOWeight` unset,
  `MemorySwapMax=infinity`, `TasksMax=14228`. **All agents share that one
  cgroup.**
- **cgroups:** memory is enforced (`memory.max` / `memory.high` exist). CPU and
  IO are **not** delegated into the user service tree:
  `user@1001.service/app.slice/cgroup.controllers` contains only
  `memory pids`, and there is no `cpu.max` under `orca-runtime.service`. A test
  `systemd-run --user --scope -p CPUQuota=50%` reported
  `CPUQuotaPerSecUSec=500ms` but created no `cpu.max`; the CPU quota is
  **advisory only** until the controllers are delegated. MemoryMax on a
  transient scope does apply.
- **nice / ionice / timeout / flock / systemd-run / systemd-cgtop** are
  installed but unused by Orca.
- **Magpie** is the model gateway; it routes models and tracks token/quota
  usage, not CPU/memory. **Orca automations** are time/event triggers, not a
  work queue. There is no admission control.
- **A1 is 2 OCPU / 12 GB**, already at roughly 97% of the Oracle Always Free
  compute allowance. An 8 GB swapfile and the 8 GB runtime cap were added after
  a host OOM.

## 2. What can be reused

| Piece | What it gives us |
|---|---|
| `orca-runtime.service` + `memory.conf` | The only enforced budget today: a global memory cap. Keep it as the outer guard. |
| `ops-resources` private repo, `RESOURCES.md` | Shared inventory and statuses (`a1-orca`, `mac-owner`, `instabox-box1`, `codespaces-ops-test`). |
| `~/.orca/bots/coo/bin/coo-temp` | Temp workspace lifecycle (`new`, `list`, `hide-old`, `close`, `open`). |
| Orca CLI | `worker-start` / `worker-stop`, `agent list`, `worktree ps`, `terminal close`, `bot work list`, `orca status`. |
| Telemetry | `systemd-cgtop`; `systemctl --user show orca-runtime -p MemoryCurrent -p MemoryPeak -p MemoryEvents`; `/sys/fs/cgroup/.../memory.current|peak|events`; `/proc/pressure/{cpu,memory,io}`; `vmstat`, `ps`. |
| `bin/mac_exec.py` | Reaches the Mac; **not** a Linux scheduler. |

There is **no scheduler code, queue repo, or per-agent budget** to lift. The
schema and lifecycle have to be new; the telemetry and the global memory cap
are reusable.

## 3. Agent-declared budget on Linux

Nothing today accepts `mode`, `maxConcurrent`, `ttl`, `project` or `harness`
and enforces it. Worker specs contain textual budgets/stop conditions, not
machine-enforced limits. The natural Linux shape is:

- A JSON declaration, matching the macOS contract where possible.
- A wrapper that starts a job in a **transient systemd scope** named after the
  dispatch/session, so the budget has a real cgroup.
- A `flock`-protected slot counter for `maxConcurrent`; systemd does not provide
  an admission queue.
- A heartbeat/expiry record, or `timeout <ttl>` around the job.

A useful optional channel is `AGENT_BUDGET_FILE` in the environment, or a
wrapper that carries the Orca dispatch/session id into the unit name and the
JSONL record.

## 4. Cross-platform contract

Share the **schema and lifecycle**, keep enforcement platform-specific:

| Field | macOS | Linux |
|---|---|---|
| `mode: eco\|full` | `taskpolicy -b/-B` QoS bias | `nice` / cgroup weight; CPU quota only after delegation |
| `maxConcurrent` | Advisory only | Enforced by a `flock` slot counter in the wrapper |
| `ttl` | Advisory expiry; app restores on tick | `timeout` + wrapper cleanup |
| `project`, `harness` | Matched in the app | Matched by the launcher/wrapper |
| `heavy` | Display / route | Route to box1 or Codespaces, not A1 |
| `priority` | Maps to QoS | Maps to nice/weight |
| `memoryMax` | Not enforceable | `MemoryMax` on a transient scope |
| `cpuQuota` | Not enforceable | Only after `cpu` is delegated; until then mark advisory |

Do not share per-thread or per-core maps. macOS cannot honour them, and Linux
would need a different identity (thread id / cgroup) that the app does not have.

Lifecycle: **declare before dispatch → acquire a slot → start the scope →
heartbeat or TTL → release the slot → append a JSONL record**. The same
lifecycle can be driven by the MCP server on macOS and by `agent-run` on Linux.

## 5. Smallest useful Linux v1

`agent-budget.json` + an `agent-run` wrapper, no daemon:

```json
{
  "mode": "eco",
  "maxConcurrent": 2,
  "ttlSeconds": 900,
  "project": "/home/ubuntu/projects/example",
  "harness": "claude",
  "heavy": false,
  "priority": "background",
  "memoryMax": "1G"
}
```

`agent-run --budget file -- <cmd>`:

1. Acquire a slot with a `flock`-protected counter in
   `/run/user/1000/agent-slots`, keyed by project + mode.
2. `systemd-run --user --scope --collect --unit agent-<id>
   -p MemoryMax=<...> -- <cmd>`; wrap with `timeout <ttl>`.
3. Release the slot and append a JSONL record: start, end, peak memory, CPU
   time, exit, OOM.

For Orca workers, v1 wraps **heavy commands/scripts**, not the whole agent.
Later, add an env/`worker-start` wrapper that puts each agent in its own scope.
Memory caps work today; leave `cpuQuota` advisory until `cpu` (and `io`) are
delegated into the user service tree, e.g. `Delegate=cpu io memory pids` on
`user@.service` or a system-level helper.

## 6. Metrics that prove it works

- `maxConcurrent` respected; queue wait p50/p95.
- Per-job `memory.peak` ≤ budget; `memory.events.oom_kill=0`.
- TTL kills; A1 PSI/load.
- Orca runtime `MemoryCurrent` < 8 GB.
- Heavy jobs on box1/Codespaces, not A1.
- Worker failure rate.

V1 success: 10 heavy jobs with budgets, no host OOM, declared concurrency never
exceeded, all peak memory under cap, queue wait bounded.

## 7. Caveats

- All current agents share `orca-runtime.service`; per-agent cgroups need a
  launcher change.
- `CPUQuota` is not enforced on A1 until `cpu` (and `io`) are delegated into the
  user service tree.
- The global 8 GB cap stays; a per-job scope is an inner budget, not a
  replacement for the outer guard.
- Linux can enforce more than macOS. The UI must mark which fields are hard on
  which platform; do not show a macOS “max 2 workers” as if it were a cgroup
  limit.

## 8. Next step

Build the wrapper as a standalone script on A1, with a test job that allocates
memory and a second job that tries to exceed `maxConcurrent`. If the 10-job
test passes, decide whether to move the whole agent or only heavy commands into
scopes.
