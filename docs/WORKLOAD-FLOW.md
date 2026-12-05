# Agent workload — declared budgets, an honest flow view, and Linux reuse

2026-12-06. Updated when 2.14.0 shipped agent-declared budgets. The earlier
question was why Agent-native rules said **beta**; that label is gone because
the missing half — an agent declaring its own budget — now exists.

## 1. What the label meant, and what changed

The 2.13.0 feature was half of the idea: it discovered sessions and let a human
set Eco/Full, but an agent could not declare anything. Calling that “finished”
would have been the overclaim, so it said **beta**.

2.14.0 adds the declaration path. The section now shows:

| Part | 2.14.0 |
|---|---|
| Discover sessions | Claude Code, Codex, OpenCode; root pid, project, pids |
| Manual rule | Session / project / harness, Eco or Full |
| Agent-declared budget | **Yes** — `mca_declare_workload`, `mca_clear_workload`, `mca_list_workloads` |
| Expiry | Yes — `ttlSeconds`; the app promotes the pids when it expires |
| Manual override | A manual rule always wins over a declaration |
| Auto | Still not implemented for agent sessions |

The UI no longer says beta. It says the row is **DECLARED**, who declared what,
the advisory worker count, and the remaining time. The section header says
**LIVE** because discovery is live, not because the data is a benchmark.

## 2. The declaration contract (shipped)

The MCP server writes one small file atomically; the app reads it on the
existing 2 s agent tick. There is no new socket, no helper change, and no
background daemon.

```
~/Library/Application Support/mac-closed-awake/agent-intents.json
```

```json
{
  "version": 1,
  "intents": [
    {
      "id": "mca-mxapdgtx-ad7a53d1",
      "harness": "claude",
      "project": "/Users/onezion12344/Projects/mac-closed-awake",
      "rootPid": 48211,
      "mode": "eco",
      "maxConcurrent": 2,
      "ttlSeconds": 3600,
      "reason": "background refactor",
      "createdAt": 1796492707
    }
  ]
}
```

- **Targets:** at least one of `rootPid`, `project`, `harness`.
- **Matching:** exact root pid > longest matching project > harness. A later
  declaration wins a tie.
- **Mode:** `eco` or `full`. The app calls the same `taskpolicy -b/-B` path as a
  manual rule.
- **`maxConcurrent`:** **advisory**. The app displays “max 2 workers”; macOS has
  no per-process CPU quota, so it cannot enforce the number without
  freeze/kill. The harness must self-limit.
- **`ttlSeconds`:** 60–604800. The app drops expired intents and promotes their
  pids on the next tick.
- **Manual rule wins:** the row still shows the declaration, plus “your rule
  wins”, so the owner can see the conflict.
- **Pro:** declarations are ignored for Free users; the section is Pro-gated.

### What it can and cannot enforce

| Declaration | Can do | Cannot do |
|---|---|---|
| `mode: eco` | `taskpolicy -b` on the session tree; background QoS bias | Pin to E-cores; cap CPU percentage |
| `mode: full` | `taskpolicy -B`; restore OS default | Force P-cores |
| `maxConcurrent` | Display declared vs. actual; warn in the row | Kill/pause extra workers automatically |
| `ttlSeconds` | Expire and restore the prior state | — |

A hard cap would mean automatically freezing or killing the agent's children.
That is a different product decision; it is not the default. A worker that is
silently stopped is harder to debug than one that is merely slow.

### MCP tools

- `mca_declare_workload` — `mode`, optional `project`, `harness`, `root_pid`,
  `max_concurrent`, `ttl_seconds` (default 3600), `reason`, `id`.
- `mca_clear_workload` — remove by id.
- `mca_list_workloads` — active declarations, targets and remaining time.

The tool refuses a declaration with no target, an unknown harness, a relative
project path, a TTL outside the range, or a `max_concurrent` outside 1–64.

## 3. What the visualization should be

The data can support a **Scheduler Flow**, not a proxy graph:

- Per-app CPU is a delta of cumulative CPU time, already sampled by `Sampler`;
  memory is `phys_footprint`.
- Per-core utilization can be read with `host_processor_info`; P/E core counts
  come from `sysctl`. This is aggregate per core.
- macOS does **not** expose “this thread ran on P3” or a per-app core map to a
  normal app. It also does not expose a per-app run queue.
- The app sets a **QoS bias**; the kernel chooses the core. No cpuset, no CPU
  quota, no router.

```
Running work            macOS scheduler              Core groups
Claude  ███ 12%  ─────►  Efficiency lane  ─────►   E1 E2 E3 E4
Xcode   ███ 41%  ─────►  Performance lane ─────►   P1 … P8
Chrome  ██   9%  ─────►  (kernel, not this app)
                          runnable / blocked / sleeping
```

- Put the **macOS scheduler** in the middle, never this app. The app is a
  control plane, not a node in the data path.
- Width = CPU share, not requests. No fake packets or fake queues.
- Right side: per-core tiles for P and E clusters, with aggregate load.
- Left side: app/agent rows with CPU, rule and **DECLARED** chip.
- Caption: “QoS bias, not a core pin. macOS chooses the core.”

The visual mockup is at `docs/workload-flow-mockup.html` (sample data, not a
shipped screen). The alternative — a Magpie-style proxy in the middle — would
claim to route requests the app never sees. The kernel belongs in the middle;
the metaphor stays honest.

## 4. Linux: what the fleet already has

The A1 Ops bot confirmed there is **no scheduler or queue to reuse** today. The
only enforced budget is one cgroup memory cap for all agents; CPU quota is
configured but not actually delegated on A1. Heavy work is kept off A1 by
policy, not by the scheduler. The reusable parts, the proposed shared contract
and the smallest Linux v1 are in `docs/LINUX-SCHEDULER.md`.

The short version:

- Reuse the **schema**, not the enforcement: `mode`, `maxConcurrent`, `ttl`,
  `project`, `harness`, `heavy`, `priority`, optional `memoryMax` / `cpuQuota`.
- On Linux, the natural implementation is a `systemd-run --scope` per job with
  `MemoryMax` and a TTL, plus a `flock` slot counter for `maxConcurrent`.
- On macOS, only `mode` is enforceable. Mark hard fields Linux-only and say so
  in the UI; do not promise a quota macOS cannot honour.

## 5. Open decisions

1. **Hard cap:** keep `maxConcurrent` advisory (shipped), or add an opt-in
   “enforce” flag that freezes/kills over-budget children?
2. **Visualization:** ship Scheduler Flow, or Workload River as the main view?
3. **Linux v1:** approve the `agent-budget.json` + `agent-run` wrapper in
   `docs/LINUX-SCHEDULER.md` before building it on A1.
