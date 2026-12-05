#!/usr/bin/env bun
import { createInterface } from "node:readline/promises";
import { spawn } from "node:child_process";
import net from "node:net";
import { chmodSync, mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import path from "node:path";
import { randomUUID } from "node:crypto";

const SOCKET = "/tmp/com.mca.helper.sock";
const SUPPORT_DIR = process.env.MCA_CONFIG_DIR?.trim()
  || path.join(homedir(), "Library", "Application Support", "mac-closed-awake");
const INTENTS_FILE = path.join(SUPPORT_DIR, "agent-intents.json");
const CONTROL_SOCKET = path.join(SUPPORT_DIR, "control.sock");

const TOOLS = [
  {
    name: "mca_start",
    description: "Disable system sleep — Mac stays awake even with lid closed. Pass duration_seconds. Auto-restores via timer. Use 0 for forever mode.",
    inputSchema: { type: "object", properties: { duration_seconds: { type: "number", description: "Seconds. 1800=30min, 3600=1h, 7200=2h, 0=forever." } }, required: ["duration_seconds"] },
  },
  {
    name: "mca_stop",
    description: "Immediately re-enable normal sleep. Kills any pending auto-restore timers.",
    inputSchema: { type: "object", properties: {} },
  },
  {
    name: "mca_status",
    description: "Check current disablesleep state and any running background restore timers.",
    inputSchema: { type: "object", properties: {} },
  },
  {
    name: "mca_declare_workload",
    description: "Declare an advisory resource budget for an agent session tree. MacClosedAwake applies Eco or Full via taskpolicy on its next tick. Target at least one of project, harness or root_pid. max_concurrent is advisory: macOS has no per-process CPU quota. The declaration expires after ttl_seconds.",
    inputSchema: {
      type: "object",
      properties: {
        mode: { type: "string", enum: ["eco", "full"], description: "eco = background QoS bias; full = normal QoS." },
        project: { type: "string", description: "Absolute project path. Matches that folder and its subfolders." },
        harness: { type: "string", enum: ["claude", "codex", "opencode"], description: "Match every session of this harness." },
        root_pid: { type: "number", description: "Match one exact agent root process. Most specific target." },
        max_concurrent: { type: "number", description: "Advisory worker count, 1-64. The harness must self-limit; the app only displays it." },
        ttl_seconds: { type: "number", description: "Lifetime in seconds, 60-604800. Default 3600." },
        reason: { type: "string", description: "Short human-readable reason." },
        id: { type: "string", description: "Stable declaration id. Omit to generate one." },
      },
      required: ["mode"],
    },
  },
  {
    name: "mca_clear_workload",
    description: "Remove an agent workload declaration by id. The app restores any pids it was holding on its next tick.",
    inputSchema: {
      type: "object",
      properties: { id: { type: "string", description: "Declaration id returned by mca_declare_workload." } },
      required: ["id"],
    },
  },
  {
    name: "mca_list_workloads",
    description: "List active agent workload declarations, their targets, modes and remaining lifetimes.",
    inputSchema: { type: "object", properties: {} },
  },
  {
    name: "mca_capabilities",
    description: "List every capability the running MacClosedAwake app exposes as an MCP tool, with its command name, arguments and whether it is destructive. Call this before mca_control.",
    inputSchema: { type: "object", properties: {} },
  },
  {
    name: "mca_control",
    description: "Universal bridge to the running MacClosedAwake app. Pass a command from mca_capabilities and its args object. Destructive commands require their own confirm argument. Named tools such as mca_app_status and mca_freeze_app appear in tools/list when the app is running.",
    inputSchema: {
      type: "object",
      properties: {
        command: { type: "string", description: "Command name, e.g. workload.snapshot or focus.status." },
        args: { type: "object", description: "Command arguments." },
      },
      required: ["command"],
    },
  },
];

type Intent = {
  id: string;
  harness?: string;
  project?: string;
  rootPid?: number;
  mode: "eco" | "full";
  maxConcurrent?: number;
  ttlSeconds: number;
  reason?: string;
  createdAt: number;
};

function epoch(value: unknown): number | null {
  if (typeof value === "number" && Number.isFinite(value) && value > 0) {
    return Math.floor(value > 10_000_000_000 ? value / 1000 : value);
  }
  if (typeof value === "string") {
    if (/^\d+$/.test(value)) return epoch(Number(value));
    const parsed = Date.parse(value);
    return Number.isFinite(parsed) ? Math.floor(parsed / 1000) : null;
  }
  return null;
}

function readIntents(now = Math.floor(Date.now() / 1000)): Intent[] {
  try {
    const parsed = JSON.parse(readFileSync(INTENTS_FILE, "utf8"));
    const raw = Array.isArray(parsed)
      ? parsed
      : Array.isArray(parsed?.intents)
        ? parsed.intents
        : [];
    const byId = new Map<string, Intent>();
    for (const item of raw) {
      if (!item || typeof item !== "object") continue;
      const id = typeof item.id === "string" ? item.id.trim().slice(0, 80) : "";
      if (!id) continue;
      if (item.mode !== "eco" && item.mode !== "full") continue;
      const ttl = Number(item.ttlSeconds);
      if (!Number.isFinite(ttl) || ttl < 60 || ttl > 604_800) continue;
      const createdAt = epoch(item.createdAt);
      if (createdAt === null || createdAt + ttl <= now) continue;

      const intent: Intent = {
        id,
        mode: item.mode,
        ttlSeconds: Math.floor(ttl),
        createdAt,
      };
      if (typeof item.harness === "string") {
        const harness = item.harness.toLowerCase();
        if (["claude", "codex", "opencode"].includes(harness)) intent.harness = harness;
      }
      if (typeof item.project === "string" && item.project.trim()) {
        intent.project = item.project.trim();
      }
      if (Number.isInteger(item.rootPid) && item.rootPid > 1) {
        intent.rootPid = item.rootPid;
      }
      if (!intent.harness && !intent.project && intent.rootPid === undefined) continue;
      if (Number.isInteger(item.maxConcurrent) && item.maxConcurrent > 0) {
        intent.maxConcurrent = Math.min(item.maxConcurrent, 64);
      }
      if (typeof item.reason === "string") intent.reason = item.reason.slice(0, 200);
      byId.set(id, intent);
    }
    return [...byId.values()].sort((a, b) => a.createdAt - b.createdAt);
  } catch {
    return [];
  }
}

function writeIntents(intents: Intent[]): void {
  mkdirSync(SUPPORT_DIR, { recursive: true, mode: 0o700 });
  const payload = JSON.stringify({ version: 1, intents }, null, 2) + "\n";
  const temporary = `${INTENTS_FILE}.${process.pid}.${Date.now()}.tmp`;
  writeFileSync(temporary, payload, { mode: 0o600 });
  renameSync(temporary, INTENTS_FILE);
  chmodSync(INTENTS_FILE, 0o600);
}

function targetText(intent: Intent): string {
  const parts: string[] = [];
  if (intent.project) parts.push(`project ${intent.project}`);
  if (intent.harness) parts.push(`harness ${intent.harness}`);
  if (intent.rootPid !== undefined) parts.push(`pid ${intent.rootPid}`);
  return parts.join(" · ");
}

function declareWorkload(args: Record<string, unknown>): string {
  const mode = args.mode;
  if (mode !== "eco" && mode !== "full") {
    throw new Error("mode must be eco or full");
  }

  const project = typeof args.project === "string" ? args.project.trim() : "";
  if (project && !project.startsWith("/")) {
    throw new Error("project must be an absolute path");
  }

  let harness: string | undefined;
  if (typeof args.harness === "string" && args.harness.trim()) {
    harness = args.harness.trim().toLowerCase();
    if (!["claude", "codex", "opencode"].includes(harness)) {
      throw new Error("harness must be claude, codex or opencode");
    }
  }

  let rootPid: number | undefined;
  if (args.root_pid !== undefined) {
    if (!Number.isInteger(args.root_pid) || (args.root_pid as number) <= 1) {
      throw new Error("root_pid must be an integer greater than 1");
    }
    rootPid = args.root_pid as number;
  }

  if (!project && !harness && rootPid === undefined) {
    throw new Error("declare at least one target: project, harness or root_pid");
  }

  const ttl = args.ttl_seconds === undefined ? 3600 : Number(args.ttl_seconds);
  if (!Number.isFinite(ttl) || ttl < 60 || ttl > 604_800) {
    throw new Error("ttl_seconds must be between 60 and 604800");
  }

  let maxConcurrent: number | undefined;
  if (args.max_concurrent !== undefined) {
    const value = Number(args.max_concurrent);
    if (!Number.isInteger(value) || value < 1 || value > 64) {
      throw new Error("max_concurrent must be an integer between 1 and 64");
    }
    maxConcurrent = value;
  }

  let id = typeof args.id === "string" ? args.id.trim() : "";
  if (id) {
    if (!/^[A-Za-z0-9._:-]{1,80}$/.test(id)) {
      throw new Error("id may contain letters, digits, dot, underscore, colon and hyphen");
    }
  } else {
    id = `mca-${Date.now().toString(36)}-${randomUUID().slice(0, 8)}`;
  }

  const reason = typeof args.reason === "string"
    ? args.reason.trim().slice(0, 200)
    : undefined;

  const intent: Intent = {
    id,
    mode,
    ttlSeconds: Math.floor(ttl),
    createdAt: Math.floor(Date.now() / 1000),
  };
  if (project) intent.project = project;
  if (harness) intent.harness = harness;
  if (rootPid !== undefined) intent.rootPid = rootPid;
  if (maxConcurrent !== undefined) intent.maxConcurrent = maxConcurrent;
  if (reason) intent.reason = reason;

  const intents = readIntents().filter((existing) => existing.id !== id);
  intents.push(intent);
  writeIntents(intents);

  return `✅ Declared ${id}: ${mode} for ${targetText(intent)} for ${Math.round(intent.ttlSeconds / 60)} min.\n`
    + "The app applies it to matching agent sessions on its next tick. "
    + "maxConcurrent is advisory; macOS has no per-process CPU quota.";
}

function clearWorkload(args: Record<string, unknown>): string {
  const id = typeof args.id === "string" ? args.id.trim() : "";
  if (!id) throw new Error("id is required");
  const intents = readIntents();
  const next = intents.filter((intent) => intent.id !== id);
  if (next.length === intents.length) {
    return `No active workload declaration with id ${id}.`;
  }
  writeIntents(next);
  return `✅ Cleared ${id}. The app restores matching pids on its next tick.`;
}

function listWorkloads(): string {
  const intents = readIntents();
  if (intents.length === 0) return "No active workload declarations.";
  const now = Math.floor(Date.now() / 1000);
  return intents.map((intent) => {
    const remaining = Math.max(0, intent.createdAt + intent.ttlSeconds - now);
    const advisory = intent.maxConcurrent === undefined
      ? ""
      : ` · max ${intent.maxConcurrent} workers (advisory)`;
    return `${intent.id} · ${intent.mode} · ${targetText(intent)} · ${Math.ceil(remaining / 60)} min left${advisory}`;
  }).join("\n");
}


type ControlCapability = {
  name: string;
  command: string;
  description: string;
  inputSchema: Record<string, unknown>;
  destructive?: boolean;
};

function controlSend(
  command: string,
  args: Record<string, unknown> = {},
  timeoutMs = 60_000,
): Promise<unknown> {
  return new Promise((resolve, reject) => {
    const id = `mca-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 8)}`;
    const socket = net.createConnection({ path: CONTROL_SOCKET });
    let buffer = "";
    let settled = false;
    const finish = (error: Error | null, value?: unknown) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      socket.destroy();
      if (error) reject(error);
      else resolve(value);
    };
    const timer = setTimeout(() => {
      finish(new Error("MacClosedAwake control timed out. Is the app busy?"));
    }, timeoutMs);

    socket.on("connect", () => {
      socket.write(JSON.stringify({ id, command, args }) + "\n");
    });
    socket.on("data", (chunk) => {
      buffer += chunk.toString();
    });
    socket.on("end", () => {
      const line = buffer.trim();
      if (!line) {
        finish(new Error("MacClosedAwake closed the control socket without a reply."));
        return;
      }
      try {
        const response = JSON.parse(line);
        if (!response.ok) {
          const message = response?.error?.message ?? "MacClosedAwake rejected the command.";
          finish(new Error(message));
        } else {
          finish(null, response.result);
        }
      } catch (error) {
        finish(new Error(`Invalid reply from MacClosedAwake: ${error}`));
      }
    });
    socket.on("error", (error: NodeJS.ErrnoException) => {
      if (error.code === "ENOENT") {
        finish(new Error("MacClosedAwake is not running. Open the app, then retry."));
      } else {
        finish(new Error(`MacClosedAwake control error: ${error.message}`));
      }
    });
  });
}

async function fetchCapabilities(): Promise<ControlCapability[]> {
  try {
    const result = await controlSend("capabilities", {}, 5_000);
    if (!Array.isArray(result)) return [];
    return result.filter((item): item is ControlCapability =>
      !!item && typeof item === "object" &&
      typeof item.name === "string" &&
      typeof item.command === "string"
    );
  } catch {
    return [];
  }
}

function capabilityTool(capability: ControlCapability): Record<string, unknown> {
  return {
    name: capability.name,
    description: `${capability.description} (command: ${capability.command}${capability.destructive ? "; destructive" : ""})`,
    inputSchema: capability.inputSchema ?? { type: "object", properties: {} },
  };
}

async function allTools(): Promise<Record<string, unknown>[]> {
  const capabilities = await fetchCapabilities();
  const known = new Set(TOOLS.map((tool) => tool.name));
  const dynamic = capabilities
    .filter((capability) => !known.has(capability.name))
    .map(capabilityTool);
  return [...TOOLS, ...dynamic];
}

function controlText(value: unknown): string {
  if (typeof value === "string") return value;
  return JSON.stringify(value, null, 2);
}

async function callControlTool(name: string, args: Record<string, unknown>): Promise<string> {
  if (name === "mca_capabilities") {
    const capabilities = await fetchCapabilities();
    if (capabilities.length === 0) {
      return "MacClosedAwake is not running, or it has no control capabilities. Open the app and retry.";
    }
    return capabilities.map((capability) => {
      const destructive = capability.destructive ? " · destructive" : "";
      return `${capability.name} · ${capability.command}${destructive}\n  ${capability.description}`;
    }).join("\n\n");
  }

  if (name === "mca_control") {
    const command = typeof args.command === "string" ? args.command : "";
    if (!command) throw new Error("mca_control needs command.");
    const inner = args.args;
    if (inner !== undefined && (typeof inner !== "object" || inner === null || Array.isArray(inner))) {
      throw new Error("mca_control args must be an object.");
    }
    return controlText(await controlSend(command, (inner as Record<string, unknown>) ?? {}));
  }

  const capabilities = await fetchCapabilities();
  const capability = capabilities.find((item) => item.name === name);
  if (!capability) throw new Error(`Unknown tool: ${name}`);
  return controlText(await controlSend(capability.command, args));
}

function helperSend(cmd: string): Promise<string> {
  return new Promise((resolve, reject) => {
    const sock = new net.Socket({ allowHalfOpen: true });
    let buffer = "";
    let settled = false;
    sock.setTimeout(5000);
    sock.connect(SOCKET, () => {
      sock.write(cmd);
      sock.end();
    });
    sock.on("data", (d) => { buffer += d.toString(); });
    sock.on("end", () => {
      if (settled) return;
      settled = true;
      sock.destroy();
      resolve(buffer.trim());
    });
    sock.on("error", () => { sock.destroy(); reject(new Error("Helper not running. Run `mca` app and install helper.")); });
    sock.on("timeout", () => { sock.destroy(); reject(new Error("Helper timeout")); });
  });
}

function exec(cmd: string, args: string[]): Promise<{ stdout: string; stderr: string; code: number }> {
  return new Promise((resolve) => {
    const c = spawn(cmd, args, { stdio: ["ignore", "pipe", "pipe"] });
    let o = "", e = "";
    c.stdout.on("data", (d: Buffer) => (o += d.toString()));
    c.stderr.on("data", (d: Buffer) => (e += d.toString()));
    c.on("close", (code) => resolve({ stdout: o.trim(), stderr: e.trim(), code: code ?? 0 }));
  });
}

async function mcaStart(secs: number): Promise<string> {
  await helperSend("DISABLE");
  if (secs > 0) {
    spawn("sh", ["-c", `sleep ${secs} && ${process.argv[0]} -e "const net = require('net'); const s = new net.Socket({ allowHalfOpen: true }); s.connect('${SOCKET}', () => { s.write('ENABLE'); s.end(); }); s.on('data', () => s.destroy());"`], { detached: true, stdio: "ignore" }).unref();
    return secs >= 60
      ? `✅ Sleep disabled for ${Math.round(secs / 60)} min. Auto-restore in ${secs}s.`
      : `✅ Sleep disabled for ${secs}s.`;
  }
  return `✅ Sleep disabled forever. Use mca_stop to restore.`;
}

async function mcaStop(): Promise<string> {
  await helperSend("ENABLE");
  return "✅ Sleep re-enabled.";
}

async function mcaStatus(): Promise<string> {
  try {
    const status = await helperSend("STATUS");
    const isOn = status === "1";
    return isOn ? "🟢 Sleep disabled (Mac will stay awake)" : "⚪ Sleep normal (Mac will sleep on lid close)";
  } catch (e) {
    return `⚠️ Helper not running. Start the MacClosedAwake app to install it.\nError: ${e}`;
  }
}

async function handle(req: { id: number | string; method: string; params?: Record<string, unknown> }): Promise<object | null> {
  const { id, method, params } = req;
  switch (method) {
    case "initialize":
      return { protocolVersion: "2024-11-05", capabilities: { tools: {} }, serverInfo: { name: "mca", version: "1.2.0" } };
    case "tools/list":
      return { tools: await allTools() };
    case "tools/call": {
      const p = params as { name: string; arguments?: Record<string, unknown> };
      const args = p.arguments ?? {};
      try {
        let text: string;
        switch (p.name) {
          case "mca_start": text = await mcaStart(args.duration_seconds as number); break;
          case "mca_stop": text = await mcaStop(); break;
          case "mca_status": text = await mcaStatus(); break;
          case "mca_declare_workload": text = declareWorkload(args); break;
          case "mca_clear_workload": text = clearWorkload(args); break;
          case "mca_list_workloads": text = listWorkloads(); break;
          case "mca_capabilities":
          case "mca_control":
            text = await callControlTool(p.name, args);
            break;
          default:
            text = await callControlTool(p.name, args);
            break;
        }
        return { content: [{ type: "text", text }] };
      } catch (e: unknown) { return { content: [{ type: "text", text: `Error: ${e}` }], isError: true }; }
    }
    case "notifications/initialized": return null;
    default: return {};
  }
}

async function main() {
  const rl = createInterface({ input: process.stdin });
  process.stderr.write("[mca] started\n");
  for await (const line of rl) {
    if (!line.trim()) continue;
    try {
      const req = JSON.parse(line);
      const result = await handle(req);
      if (result !== null) process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: req.id, result }) + "\n");
    } catch { process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: 0, error: { code: -32700, message: "Parse error" } }) + "\n"); }
  }
}
main();
