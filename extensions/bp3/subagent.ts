// First-party Backpack 3 (bp3) Pi subagent extension.
// Spawns isolated `pi -p --mode json --no-extensions` child processes with
// bounded concurrency, background start/wait/cancel handles, flash/pro + --thinking
// routing, pre-spawn brief_digest verification, and session_shutdown cleanup.
import { spawn } from "node:child_process";
import { randomUUID } from "node:crypto";
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import {
  buildPiSpawnArgs,
  parsePiJsonLines,
  resolveTierModel,
  verifyBriefDigest,
  type SubagentTask,
  type TierConfig,
} from "./tiers.ts";

export interface SubagentResult {
  readonly session_id: string;
  readonly exit_code: number;
  readonly final_text: string;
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
) => SpawnHandle;

export type RegistryResponse =
  | { readonly ok: true; readonly results: readonly SubagentResult[] }
  | { readonly ok: true; readonly job_id: string; readonly session_ids: readonly string[] }
  | { readonly ok: true; readonly job_id: string; readonly results: readonly SubagentResult[] }
  | { readonly ok: true; readonly job_id: string; readonly killed: number }
  | { readonly ok: false; readonly error: string; readonly detail: string };

const DEFAULT_CONCURRENCY = 4;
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

export function defaultPiSpawner(
  args: readonly string[],
  cwd: string,
  sessionId: string,
): SpawnHandle {
  const startMs = Date.now();
  const child = spawn("pi", [...args], {
    cwd,
    stdio: ["ignore", "pipe", "pipe"],
  });
  let stdout = "";
  let stderr = "";
  child.stdout.on("data", (chunk: Buffer) => { stdout += chunk.toString("utf8"); });
  child.stderr.on("data", (chunk: Buffer) => { stderr += chunk.toString("utf8"); });

  const kill = () => {
    try {
      child.kill("SIGTERM");
    } catch (err) {
      if (fsErrnoCode(err) !== "ESRCH") throw err;
    }
  };

  const promise = new Promise<SubagentResult>((resolve) => {
    const finish = (code: number) => {
      const parsed = parsePiJsonLines(stdout);
      const wallS = Math.round(((Date.now() - startMs) / 1000) * 1000) / 1000;
      const finalText = parsed.finalText || stderr.trim();
      resolve({
        session_id: sessionId,
        exit_code: code,
        final_text: finalText,
        tokens_in: parsed.tokensIn,
        tokens_out: parsed.tokensOut,
        wall_s: wallS,
      });
    };
    child.on("error", (err) => {
      stderr = err.message;
      finish(1);
    });
    child.on("close", (code) => {
      finish(typeof code === "number" ? code : 1);
    });
  });

  return { kill, promise };
}

interface TrackedJob {
  readonly id: string;
  readonly handles: Set<SpawnHandle>;
  canceled: boolean;
  promise: Promise<SubagentResult[]>;
}

export class SubagentRegistry {
  private readonly spawner: SubagentSpawner;
  private readonly tierConfig: TierConfig;
  private readonly jobs = new Map<string, TrackedJob>();
  private jobSeq = 0;

  constructor(spawner: SubagentSpawner = defaultPiSpawner, tierConfig: TierConfig = loadTierConfig()) {
    this.spawner = spawner;
    this.tierConfig = tierConfig;
  }

  private launchBatch(
    tasks: readonly SubagentTask[],
    sessionIds: readonly string[],
    concurrency: number,
    job: TrackedJob,
  ): Promise<SubagentResult[]> {
    const limit = Math.max(1, Math.min(concurrency, tasks.length || 1));
    const results: SubagentResult[] = new Array(tasks.length);
    let cursor = 0;

    const worker = async () => {
      while (!job.canceled) {
        const idx = cursor++;
        if (idx >= tasks.length) return;
        const task = tasks[idx];
        const sid = sessionIds[idx];
        const model = resolveTierModel(task.tier, this.tierConfig);
        const args = buildPiSpawnArgs(task, model, sid);
        const handle = this.spawner(args, task.cwd, sid);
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
    for (const task of tasks) {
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
      "Spawn isolated Pi subagent children (run | start | wait | cancel) with flash/pro + --thinking routing and pre-spawn brief_digest verification.",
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
