// First-party Backpack 3 (bp3) Pi subagent extension.
// Spawns isolated `pi -p --mode json` child processes (leaf with --no-extensions
// by default, or depth-capped coordinator with extensions ON) with bounded
// concurrency, background start/wait/cancel handles, flash/pro + --thinking
// routing, pre-spawn brief_digest verification, sanitized child env, UTF-8
// streaming JSONL parsing, POSIX process-group cancellation, and session_shutdown cleanup.
import { spawn } from "node:child_process";
import { randomUUID } from "node:crypto";
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import {
  buildChildEnv,
  buildPiSpawnArgs,
  createPiJsonLineParser,
  parseSubagentDepth,
  resolveTierModel,
  verifyBriefDigest,
  type SubagentTask,
  type TierConfig,
} from "./tiers.ts";

export interface SubagentResult {
  readonly session_id: string;
  readonly exit_code: number;
  readonly final_text: string;
  readonly missing_verdict: boolean;
  readonly stderr?: string;
  readonly tokens_in: number;
  readonly tokens_out: number;
  readonly wall_s: number;
}

export interface SpawnHandle {
  readonly kill: () => void;
  readonly promise: Promise<SubagentResult>;
}

export type SubagentSpawner = (
  args: readonly string[],
  cwd: string,
  sessionId: string,
  env?: NodeJS.ProcessEnv,
) => SpawnHandle;

export type RegistryResponse =
  | { readonly ok: true; readonly results: readonly SubagentResult[] }
  | { readonly ok: true; readonly job_id: string; readonly session_ids: readonly string[] }
  | { readonly ok: true; readonly job_id: string; readonly results: readonly SubagentResult[] }
  | { readonly ok: true; readonly job_id: string; readonly killed: number }
  | { readonly ok: false; readonly error: string; readonly detail: string };

const DEFAULT_CONCURRENCY = 4;
const MAX_STDERR_BYTES = 32 * 1024;
const DEFAULT_KILL_GRACE_MS = 2000;
const VALID_MODES = new Set<string>(["leaf", "coordinator"]);
const EXPECTED_FS_ERRNOS = new Set(["ENOENT", "ENOTDIR", "EACCES", "EPERM", "EISDIR"]);

function fsErrnoCode(err: unknown): string | undefined {
  if (err instanceof Error && "code" in err && typeof (err as NodeJS.ErrnoException).code === "string") {
    return (err as NodeJS.ErrnoException).code;
  }
  return undefined;
}

export function loadTierConfig(homeDir: string = os.homedir()): TierConfig {
  const settingsPath = path.join(homeDir, ".pi", "agent", "settings.json");
  let raw: string;
  try {
    raw = fs.readFileSync(settingsPath, "utf8");
  } catch (err) {
    const code = fsErrnoCode(err);
    if (code && EXPECTED_FS_ERRNOS.has(code)) return {};
    throw err;
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch (err) {
    if (err instanceof SyntaxError) return {};
    throw err;
  }
  if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) return {};
  const bp3 = (parsed as Record<string, unknown>).bp3;
  if (bp3 === null || typeof bp3 !== "object" || Array.isArray(bp3)) return {};
  const tiers = (bp3 as Record<string, unknown>).tiers;
  if (tiers === null || typeof tiers !== "object" || Array.isArray(tiers)) return {};
  const rec = tiers as Record<string, unknown>;
  return {
    ...(typeof rec.flash === "string" ? { flash: rec.flash } : {}),
    ...(typeof rec.pro === "string" ? { pro: rec.pro } : {}),
  };
}

export function verifyTaskBrief(
  task: SubagentTask,
): { readonly ok: true } | { readonly ok: false; readonly detail: string } {
  if (!task.brief_path || !task.brief_digest) return { ok: true };
  let content: string;
  try {
    content = fs.readFileSync(task.brief_path, "utf8");
  } catch (err) {
    const code = fsErrnoCode(err);
    if (code && EXPECTED_FS_ERRNOS.has(code)) {
      return { ok: false, detail: `Cannot read brief_path ${task.brief_path} (${code})` };
    }
    throw err;
  }
  const check = verifyBriefDigest(content, task.brief_digest);
  if (!check.ok) {
    return {
      ok: false,
      detail: `brief_digest mismatch for ${task.brief_path}: expected ${check.expected}, got ${check.actual}`,
    };
  }
  return { ok: true };
}

export function appendTail(current: string, chunk: string, maxBytes: number): string {
  if (!chunk || maxBytes <= 0) return maxBytes <= 0 ? "" : current;
  const combined = current + chunk;
  return combined.length <= maxBytes ? combined : combined.slice(combined.length - maxBytes);
}

function signalProcessTree(pid: number, signal: NodeJS.Signals): void {
  const target = process.platform !== "win32" ? -pid : pid;
  try {
    process.kill(target, signal);
  } catch (err) {
    if (fsErrnoCode(err) !== "ESRCH") throw err;
  }
}

export function killProcessTree(
  pid: number | undefined,
  killGraceMs: number = DEFAULT_KILL_GRACE_MS,
): { readonly kill: () => void; readonly clearTimer: () => void } {
  let timer: ReturnType<typeof setTimeout> | undefined;
  let exited = false;
  let killed = false;

  const clearTimer = () => {
    exited = true;
    if (timer !== undefined) {
      clearTimeout(timer);
      timer = undefined;
    }
  };

  const kill = () => {
    if (exited || killed || typeof pid !== "number" || pid <= 0) return;
    killed = true;
    signalProcessTree(pid, "SIGTERM");
    timer = setTimeout(() => {
      timer = undefined;
      if (!exited) {
        signalProcessTree(pid, "SIGKILL");
      }
    }, killGraceMs);
    timer.unref();
  };

  return { kill, clearTimer };
}

export function createPiSpawner(
  command: string = "pi",
  killGraceMs: number = DEFAULT_KILL_GRACE_MS,
): SubagentSpawner {
  return (args, cwd, sessionId, env) => {
    const startMs = Date.now();
    const child = spawn(command, [...args], {
      cwd,
      ...(env !== undefined ? { env } : {}),
      detached: process.platform !== "win32",
      stdio: ["ignore", "pipe", "pipe"],
    });
    const parser = createPiJsonLineParser();
    let stderr = "";
    child.stdout.setEncoding("utf8");
    child.stderr.setEncoding("utf8");
    child.stdout.on("data", (chunk: string) => {
      parser.push(chunk);
    });
    child.stderr.on("data", (chunk: string) => {
      stderr = appendTail(stderr, chunk, MAX_STDERR_BYTES);
    });

    const terminator = killProcessTree(child.pid, killGraceMs);

    const promise = new Promise<SubagentResult>((resolve) => {
      let settled = false;
      const finish = (code: number) => {
        if (settled) return;
        settled = true;
        terminator.clearTimer();
        const parsed = parser.finish();
        const wallS = Math.round(((Date.now() - startMs) / 1000) * 1000) / 1000;
        const finalText = parsed.finalText;
        const trimmedStderr = stderr.trim();
        resolve({
          session_id: sessionId,
          exit_code: code,
          final_text: finalText,
          missing_verdict: finalText.trim() === "",
          ...(trimmedStderr !== "" ? { stderr: trimmedStderr } : {}),
          tokens_in: parsed.tokensIn,
          tokens_out: parsed.tokensOut,
          wall_s: wallS,
        });
      };
      child.on("error", (err) => {
        stderr = appendTail(stderr, err.message, MAX_STDERR_BYTES);
        finish(1);
      });
      child.on("close", (code) => {
        finish(typeof code === "number" ? code : 1);
      });
    });

    return { kill: terminator.kill, promise };
  };
}

export const defaultPiSpawner: SubagentSpawner = createPiSpawner();

interface TrackedJob {
  readonly id: string;
  readonly handles: Set<SpawnHandle>;
  canceled: boolean;
  promise: Promise<SubagentResult[]>;
}

export class SubagentRegistry {
  private readonly spawner: SubagentSpawner;
  private readonly tierConfig: TierConfig;
  private readonly parentEnv: NodeJS.ProcessEnv;
  private readonly jobs = new Map<string, TrackedJob>();
  private jobSeq = 0;

  constructor(
    spawner: SubagentSpawner = defaultPiSpawner,
    tierConfig: TierConfig = loadTierConfig(),
    parentEnv: NodeJS.ProcessEnv = process.env,
  ) {
    this.spawner = spawner;
    this.tierConfig = tierConfig;
    this.parentEnv = parentEnv;
  }

  private launchBatch(
    tasks: readonly SubagentTask[],
    sessionIds: readonly string[],
    concurrency: number,
    job: TrackedJob,
  ): Promise<SubagentResult[]> {
    const limit = Math.max(1, Math.min(concurrency, tasks.length || 1));
    const results: SubagentResult[] = new Array(tasks.length);
    const depthRes = parseSubagentDepth(this.parentEnv);
    const nextDepth = depthRes.ok ? depthRes.depth + 1 : 1;
    const childEnv = buildChildEnv(this.parentEnv, nextDepth);
    let cursor = 0;

    const worker = async () => {
      while (!job.canceled) {
        const idx = cursor++;
        if (idx >= tasks.length) return;
        const task = tasks[idx];
        const sid = sessionIds[idx];
        const model = resolveTierModel(task.tier, this.tierConfig);
        const args = buildPiSpawnArgs(task, model, sid);
        const handle = this.spawner(args, task.cwd, sid, childEnv);
        job.handles.add(handle);
        try {
          results[idx] = await handle.promise;
        } finally {
          job.handles.delete(handle);
        }
      }
    };

    const workers = Array.from({ length: limit }, () => worker());
    return Promise.all(workers).then(() =>
      Array.from({ length: tasks.length }, (_, idx) =>
        results[idx] ?? {
          session_id: sessionIds[idx],
          exit_code: 130,
          final_text: "canceled",
          missing_verdict: true,
          tokens_in: 0,
          tokens_out: 0,
          wall_s: 0,
        },
      ),
    );
  }

  private validateBatch(tasks: readonly SubagentTask[]): { readonly ok: false; readonly error: string; readonly detail: string } | null {
    if (!Array.isArray(tasks) || tasks.length === 0) {
      return { ok: false, error: "invalid_args", detail: "tasks must be a non-empty array" };
    }
    const depthRes = parseSubagentDepth(this.parentEnv);
    const seenSessionIds = new Set<string>();
    for (const task of tasks) {
      if (typeof task.prompt !== "string" || task.prompt.trim() === "") {
        return { ok: false, error: "invalid_args", detail: "task.prompt must be a non-empty string" };
      }
      if (typeof task.cwd !== "string" || task.cwd.trim() === "") {
        return { ok: false, error: "invalid_args", detail: "task.cwd must be a non-empty string" };
      }
      if (task.mode !== undefined && !VALID_MODES.has(task.mode)) {
        return {
          ok: false,
          error: "invalid_args",
          detail: `Invalid task.mode="${String(task.mode)}": expected "leaf" or "coordinator"`,
        };
      }
      if (task.mode === "coordinator") {
        if (!depthRes.ok) {
          return {
            ok: false,
            error: "depth_cap_exceeded",
            detail: `Coordinator spawn refused (fail closed): ${depthRes.detail}`,
          };
        }
        if (depthRes.depth >= 1) {
          return {
            ok: false,
            error: "depth_cap_exceeded",
            detail: `Coordinator spawn refused at BP3_SUBAGENT_DEPTH=${depthRes.depth} (max coordinator depth is 1)`,
          };
        }
      }
      const explicitSid = typeof task.session_id === "string" ? task.session_id.trim() : "";
      if (explicitSid !== "") {
        if (seenSessionIds.has(explicitSid)) {
          return {
            ok: false,
            error: "invalid_args",
            detail: `Duplicate session_id in batch: ${explicitSid}`,
          };
        }
        seenSessionIds.add(explicitSid);
      }
      const check = verifyTaskBrief(task);
      if (!check.ok) {
        return { ok: false, error: "brief_digest_mismatch", detail: check.detail };
      }
    }
    return null;
  }

  async run(tasks: readonly SubagentTask[], concurrency = DEFAULT_CONCURRENCY): Promise<RegistryResponse> {
    const err = this.validateBatch(tasks);
    if (err) return err;
    const jobId = `bp3-sync-${++this.jobSeq}`;
    const sessionIds = tasks.map((t) => (t.session_id && t.session_id.trim() !== "" ? t.session_id.trim() : randomUUID()));
    const job: TrackedJob = { id: jobId, handles: new Set(), canceled: false, promise: Promise.resolve([]) };
    this.jobs.set(jobId, job);
    try {
      job.promise = this.launchBatch(tasks, sessionIds, concurrency, job);
      const results = await job.promise;
      return { ok: true, results };
    } finally {
      this.jobs.delete(jobId);
    }
  }

  start(tasks: readonly SubagentTask[], concurrency = DEFAULT_CONCURRENCY): RegistryResponse {
    const err = this.validateBatch(tasks);
    if (err) return err;
    const jobId = `bp3-job-${++this.jobSeq}`;
    const sessionIds = tasks.map((t) => (t.session_id && t.session_id.trim() !== "" ? t.session_id.trim() : randomUUID()));
    const job: TrackedJob = { id: jobId, handles: new Set(), canceled: false, promise: Promise.resolve([]) };
    this.jobs.set(jobId, job);
    job.promise = this.launchBatch(tasks, sessionIds, concurrency, job);
    return { ok: true, job_id: jobId, session_ids: sessionIds };
  }

  async wait(jobId: string): Promise<RegistryResponse> {
    const job = this.jobs.get(jobId);
    if (!job) {
      return { ok: false, error: "unknown_job", detail: `Unknown job_id: ${jobId}` };
    }
    const results = await job.promise;
    this.jobs.delete(jobId);
    return { ok: true, job_id: jobId, results };
  }

  cancel(jobId: string): RegistryResponse {
    const job = this.jobs.get(jobId);
    if (!job) {
      return { ok: false, error: "unknown_job", detail: `Unknown job_id: ${jobId}` };
    }
    job.canceled = true;
    let killed = 0;
    for (const h of job.handles) {
      h.kill();
      killed++;
    }
    job.handles.clear();
    this.jobs.delete(jobId);
    return { ok: true, job_id: jobId, killed };
  }

  shutdownAll(): number {
    let killed = 0;
    for (const job of this.jobs.values()) {
      job.canceled = true;
      for (const h of job.handles) {
        h.kill();
        killed++;
      }
      job.handles.clear();
    }
    this.jobs.clear();
    return killed;
  }
}

const SubagentToolSchema = {
  type: "object",
  properties: {
    action: { type: "string", enum: ["run", "start", "wait", "cancel"] },
    job_id: { type: "string", description: "Job handle returned by action=start" },
    concurrency: { type: "number", description: "Max parallel child processes (default 4)" },
    tasks: {
      type: "array",
      items: {
        type: "object",
        properties: {
          prompt: { type: "string" },
          cwd: { type: "string" },
          mode: {
            type: "string",
            enum: ["leaf", "coordinator"],
            description:
              "leaf (default): --no-extensions worker for cold graders/passes; coordinator (depth <= 1): extensions ON with sanitized env for cross-repo /induct dispatch",
          },
          tier: { type: "string", enum: ["flash", "pro"] },
          thinking: { type: "string", enum: ["low", "medium", "high"] },
          tools: { type: "string", enum: ["read,bash", "all"] },
          brief_path: { type: "string" },
          brief_digest: { type: "string" },
          session_id: { type: "string" },
        },
        required: ["prompt", "cwd"],
      },
    },
  },
  required: ["action"],
} as const;

export default function bp3SubagentExtension(
  pi: ExtensionAPI,
  registry: SubagentRegistry = new SubagentRegistry(),
): void {
  pi.on("session_shutdown", () => {
    registry.shutdownAll();
  });

  pi.registerTool({
    name: "bp3_subagent",
    label: "bp3 Subagent",
    description:
      "Spawn isolated Pi subagent children (run | start | wait | cancel) in leaf (default, --no-extensions) or depth-capped coordinator mode (extensions ON, depth <= 1) with flash/pro + --thinking routing and pre-spawn brief_digest verification.",
    parameters: SubagentToolSchema as unknown as Parameters<ExtensionAPI["registerTool"]>[0]["parameters"],
    async execute(_toolCallId, rawParams) {
      const p = (rawParams ?? {}) as {
        action?: string;
        tasks?: SubagentTask[];
        job_id?: string;
        concurrency?: number;
      };
      let res: RegistryResponse;
      if (p.action === "run") {
        res = await registry.run(p.tasks ?? [], p.concurrency ?? DEFAULT_CONCURRENCY);
      } else if (p.action === "start") {
        res = registry.start(p.tasks ?? [], p.concurrency ?? DEFAULT_CONCURRENCY);
      } else if (p.action === "wait") {
        res = p.job_id
          ? await registry.wait(p.job_id)
          : { ok: false, error: "invalid_args", detail: "wait requires job_id" };
      } else if (p.action === "cancel") {
        res = p.job_id
          ? registry.cancel(p.job_id)
          : { ok: false, error: "invalid_args", detail: "cancel requires job_id" };
      } else {
        res = { ok: false, error: "invalid_args", detail: `Unknown action: ${String(p.action)}` };
      }
      return {
        content: [{ type: "text", text: JSON.stringify(res) }],
        details: res,
      };
    },
  });
}
