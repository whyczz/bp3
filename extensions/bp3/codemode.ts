// Pure helpers, structured exposure="codemode" tools (bp3__run, bp3__read_json),
// and branch-safe codemode-store watermark auto-pruner for Backpack 3 (bp3).
// Imported by index.ts inside installBp3(pi) — keeps package.json#pi.extensions at 3 entrypoints.
import { execFile } from "node:child_process";
import * as fs from "node:fs";
import * as path from "node:path";
import type { ExtensionAPI, ExtensionContext, ToolNamespace } from "@earendil-works/pi-coding-agent";

export const CODEMODE_STORE_ENTRY_TYPE = "codemode-store";
export const HIGH_WATER_CHARS = 700_000;
export const TARGET_CHARS = 500_000;
export const BLOB_MIN_CHARS = 8_000;
export const MAX_READ_JSON_BYTES = 2 * 1024 * 1024;
export const DEFAULT_TIMEOUT_S = 120;
export const MIN_TIMEOUT_S = 1;
export const MAX_TIMEOUT_S = 600;
export const MAX_EXEC_BUFFER_BYTES = 4 * 1024 * 1024;

const EXPECTED_FS_ERRNOS = new Set(["ENOENT", "ENOTDIR", "EACCES", "EPERM", "ELOOP", "EISDIR", "ENAMETOOLONG"]);

export const BP3_NAMESPACE: ToolNamespace = {
  name: "bp3",
  aliases: ["bp3"],
  description: "Structured Backpack 3 (bp3) CLI runner and untruncated JSON book reader for codemode.",
};

export interface Bp3RunResult {
  readonly ok: boolean;
  readonly exit_code: number;
  readonly data: unknown | null;
  readonly stdout: string | null;
  readonly stderr: string | null;
}

export interface ReadJsonResult {
  readonly path: string;
  readonly bytes: number;
  readonly data: unknown;
}

export interface Bp3InvocationReport {
  readonly command: string;
  readonly cwd: string;
  readonly isError: boolean;
  readonly resultText: string;
}

export interface PrunePlan {
  readonly totalBefore: number;
  readonly totalAfter: number;
  readonly evicted: string[];
}

export interface PruneOptions {
  readonly highWater?: number;
  readonly target?: number;
  readonly blobMin?: number;
}

export interface Bp3ExecRequest {
  readonly args: readonly string[];
  readonly cwd: string;
  readonly env: NodeJS.ProcessEnv;
  readonly timeoutMs: number;
}

export type Bp3ExecOutcome =
  | { readonly kind: "exited"; readonly exitCode: number; readonly stdout: string; readonly stderr: string }
  | { readonly kind: "exec_error"; readonly detail: string };

export type Bp3ExecFn = (req: Bp3ExecRequest) => Promise<Bp3ExecOutcome>;

export const Bp3RunParamsSchema = {
  type: "object",
  properties: {
    args: {
      type: "array",
      description: "Non-empty argv array passed directly to bp3 (no shell quoting)",
      items: { type: "string" },
      minItems: 1,
    },
    cwd: {
      type: "string",
      description: "Optional working directory (resolved against session cwd; overrides inherited BP3_ROOT)",
    },
    timeout_s: {
      type: "number",
      description: "Optional timeout in seconds (1..600, default 120)",
    },
  },
  required: ["args"],
} as const;

export const Bp3RunOutputSchema = {
  type: "object",
  properties: {
    ok: { type: "boolean" },
    exit_code: { type: "number" },
    data: {},
    stdout: { type: ["string", "null"] },
    stderr: { type: ["string", "null"] },
  },
  required: ["ok", "exit_code", "data", "stdout", "stderr"],
} as const;

export const ReadJsonParamsSchema = {
  type: "object",
  properties: {
    path: {
      type: "string",
      description: "Path to a JSON file (absolute or relative to cwd)",
    },
    cwd: {
      type: "string",
      description: "Optional base directory for relative path resolution",
    },
  },
  required: ["path"],
} as const;

export const ReadJsonOutputSchema = {
  type: "object",
  properties: {
    path: { type: "string" },
    bytes: { type: "number" },
    data: {},
  },
  required: ["path", "bytes", "data"],
} as const;

function isPlainObject(v: unknown): v is Record<string, unknown> {
  return typeof v === "object" && v !== null && !Array.isArray(v);
}

function fsErrnoCode(err: unknown): string | undefined {
  if (err instanceof Error && "code" in err && typeof (err as NodeJS.ErrnoException).code === "string") {
    return (err as NodeJS.ErrnoException).code;
  }
  return undefined;
}

function toolErrorResult(code: string, detail: string) {
  const payload = { ok: false, error: { code, detail } };
  return {
    content: [{ type: "text" as const, text: JSON.stringify(payload) }],
    details: payload,
    isError: true,
  };
}

export function parseBp3Stdout(rawStdout: string): { readonly data: unknown | null; readonly stdout: string | null } {
  const trimmed = rawStdout.trim();
  if (trimmed.length === 0) return { data: null, stdout: null };
  try {
    return { data: JSON.parse(trimmed), stdout: null };
  } catch (err) {
    if (err instanceof SyntaxError) {
      return { data: null, stdout: rawStdout };
    }
    throw err;
  }
}

// Quote argv tokens compatibly with OCaml Hooks.split_shell_segments and
// Hooks.tokenize_segment (src/quest/hooks.ml:170-243), which strip matching
// outer single/double quotes without backslash unescaping.
export function formatSynthesizedBp3Command(args: readonly string[]): string {
  if (args.length === 0) return "bp3";
  const quoteArg = (raw: string): string => {
    const cleaned = raw.replace(/[\r\n]+/g, " ");
    if (cleaned.length === 0) return '""';
    if (/^[A-Za-z0-9._/:@%+=,-]+$/.test(cleaned)) return cleaned;
    if (!cleaned.includes("'")) return `'${cleaned}'`;
    if (!cleaned.includes('"')) return `"${cleaned}"`;
    return `"${cleaned.replace(/"/g, " ")}"`;
  };
  return `bp3 ${args.map(quoteArg).join(" ")}`;
}

export type ValidatedRunParams =
  | { readonly ok: true; readonly args: string[]; readonly cwd: string; readonly explicitCwd: boolean; readonly timeoutMs: number }
  | { readonly ok: false; readonly code: "E_USAGE"; readonly detail: string };

export function validateRunParams(raw: unknown, defaultCwd: string): ValidatedRunParams {
  if (!isPlainObject(raw)) {
    return { ok: false, code: "E_USAGE", detail: "bp3__run expects an object with non-empty string[] args" };
  }
  const rawArgs = raw.args;
  if (!Array.isArray(rawArgs) || rawArgs.length === 0 || !rawArgs.every((a): a is string => typeof a === "string")) {
    return { ok: false, code: "E_USAGE", detail: "args must be a non-empty array of strings" };
  }
  let cwd = defaultCwd;
  let explicitCwd = false;
  if (raw.cwd !== undefined) {
    if (typeof raw.cwd !== "string" || raw.cwd.trim().length === 0) {
      return { ok: false, code: "E_USAGE", detail: "cwd must be a non-empty string when provided" };
    }
    cwd = path.resolve(defaultCwd, raw.cwd);
    explicitCwd = true;
  }
  let timeoutS = DEFAULT_TIMEOUT_S;
  if (raw.timeout_s !== undefined) {
    if (
      typeof raw.timeout_s !== "number" ||
      !Number.isFinite(raw.timeout_s) ||
      raw.timeout_s < MIN_TIMEOUT_S ||
      raw.timeout_s > MAX_TIMEOUT_S
    ) {
      return {
        ok: false,
        code: "E_USAGE",
        detail: `timeout_s must be a finite number in [${MIN_TIMEOUT_S}, ${MAX_TIMEOUT_S}]`,
      };
    }
    timeoutS = raw.timeout_s;
  }
  return { ok: true, args: [...rawArgs], cwd, explicitCwd, timeoutMs: Math.round(timeoutS * 1000) };
}

export type ValidatedReadJsonParams =
  | { readonly ok: true; readonly resolvedPath: string }
  | { readonly ok: false; readonly code: "E_USAGE"; readonly detail: string };

export function validateReadJsonParams(raw: unknown, defaultCwd: string): ValidatedReadJsonParams {
  if (!isPlainObject(raw)) {
    return { ok: false, code: "E_USAGE", detail: "bp3__read_json expects an object with a non-empty path" };
  }
  if (typeof raw.path !== "string" || raw.path.trim().length === 0) {
    return { ok: false, code: "E_USAGE", detail: "path must be a non-empty string" };
  }
  let baseDir = defaultCwd;
  if (raw.cwd !== undefined) {
    if (typeof raw.cwd !== "string" || raw.cwd.trim().length === 0) {
      return { ok: false, code: "E_USAGE", detail: "cwd must be a non-empty string when provided" };
    }
    baseDir = path.resolve(defaultCwd, raw.cwd);
  }
  return { ok: true, resolvedPath: path.resolve(baseDir, raw.path) };
}

export type ReadJsonOutcome =
  | { readonly ok: true; readonly value: ReadJsonResult }
  | { readonly ok: false; readonly code: "E_NOT_FOUND" | "E_READ_TOO_LARGE" | "E_INVALID_JSON"; readonly detail: string };

export function readJsonFileBounded(filePath: string, maxBytes: number = MAX_READ_JSON_BYTES): ReadJsonOutcome {
  let stat: fs.Stats;
  try {
    stat = fs.statSync(filePath);
  } catch (err) {
    const code = fsErrnoCode(err);
    if (code && EXPECTED_FS_ERRNOS.has(code)) {
      return { ok: false, code: "E_NOT_FOUND", detail: `Cannot stat JSON file ${filePath} (${code})` };
    }
    throw err;
  }
  if (!stat.isFile()) {
    return { ok: false, code: "E_NOT_FOUND", detail: `Target is not a regular file: ${filePath}` };
  }
  if (stat.size > maxBytes) {
    return {
      ok: false,
      code: "E_READ_TOO_LARGE",
      detail: `File ${filePath} is ${stat.size} bytes, exceeding ${maxBytes}-byte limit`,
    };
  }
  let raw: string;
  try {
    raw = fs.readFileSync(filePath, "utf8");
  } catch (err) {
    const code = fsErrnoCode(err);
    if (code && EXPECTED_FS_ERRNOS.has(code)) {
      return { ok: false, code: "E_NOT_FOUND", detail: `Cannot read JSON file ${filePath} (${code})` };
    }
    throw err;
  }
  const bytes = Buffer.byteLength(raw, "utf8");
  if (bytes > maxBytes) {
    return {
      ok: false,
      code: "E_READ_TOO_LARGE",
      detail: `File ${filePath} is ${bytes} bytes, exceeding ${maxBytes}-byte limit`,
    };
  }
  let data: unknown;
  try {
    data = JSON.parse(raw);
  } catch (err) {
    if (err instanceof SyntaxError) {
      return { ok: false, code: "E_INVALID_JSON", detail: `Invalid JSON in ${filePath}: ${err.message}` };
    }
    throw err;
  }
  let canonical = filePath;
  try {
    canonical = fs.realpathSync(filePath);
  } catch (err) {
    const code = fsErrnoCode(err);
    if (!code || !EXPECTED_FS_ERRNOS.has(code)) throw err;
  }
  return { ok: true, value: { path: canonical, bytes, data } };
}

export interface StoreEntryData {
  readonly set?: Record<string, unknown>;
  readonly delete?: readonly string[];
}

export function isStoreEntryData(data: unknown): data is StoreEntryData {
  if (!isPlainObject(data)) return false;
  const hasSet = Object.prototype.hasOwnProperty.call(data, "set");
  const hasDelete = Object.prototype.hasOwnProperty.call(data, "delete");
  if (!hasSet && !hasDelete) return false;
  if (hasSet && !isPlainObject(data.set)) return false;
  if (hasDelete && (!Array.isArray(data.delete) || !data.delete.every((k): k is string => typeof k === "string"))) {
    return false;
  }
  return true;
}

export function replayStoreBranch(branch: readonly unknown[]): Map<string, number> {
  const live = new Map<string, number>();
  for (const rawEntry of branch) {
    if (!isPlainObject(rawEntry)) continue;
    if (rawEntry.type !== "custom" || rawEntry.customType !== CODEMODE_STORE_ENTRY_TYPE) continue;
    if (!isStoreEntryData(rawEntry.data)) continue;
    if (rawEntry.data.delete) {
      for (const key of rawEntry.data.delete) {
        live.delete(key);
      }
    }
    if (rawEntry.data.set) {
      for (const [key, value] of Object.entries(rawEntry.data.set)) {
        live.delete(key);
        const serialized = JSON.stringify(value) ?? "";
        live.set(key, serialized.length);
      }
    }
  }
  return live;
}

export function planStoreEvictions(branch: readonly unknown[], opts: PruneOptions = {}): PrunePlan {
  const highWater = opts.highWater ?? HIGH_WATER_CHARS;
  const target = opts.target ?? TARGET_CHARS;
  const blobMin = opts.blobMin ?? BLOB_MIN_CHARS;
  const live = replayStoreBranch(branch);
  let totalBefore = 0;
  for (const sz of live.values()) totalBefore += sz;
  if (totalBefore <= highWater) {
    return { totalBefore, totalAfter: totalBefore, evicted: [] };
  }
  let totalAfter = totalBefore;
  const evicted: string[] = [];
  const evictedSet = new Set<string>();
  for (const passMin of [blobMin, 0]) {
    for (const [key, sz] of live.entries()) {
      if (totalAfter <= target) break;
      if (sz >= passMin && !evictedSet.has(key)) {
        evictedSet.add(key);
        evicted.push(key);
        totalAfter -= sz;
      }
    }
  }
  return { totalBefore, totalAfter, evicted };
}

export function pruneCodemodeStore(
  pi: Partial<Pick<ExtensionAPI, "appendEntry">> | undefined,
  ctx: {
    hasUI?: boolean;
    ui?: { notify?: (msg: string, level?: "info" | "warning" | "error") => void };
    sessionManager?: { getBranch?: () => readonly unknown[] };
  } | undefined,
  opts: PruneOptions = {},
): PrunePlan | null {
  if (typeof pi?.appendEntry !== "function" || typeof ctx?.sessionManager?.getBranch !== "function") {
    return null;
  }
  const branch = ctx.sessionManager.getBranch();
  if (!Array.isArray(branch)) return null;
  const plan = planStoreEvictions(branch, opts);
  if (plan.evicted.length === 0) return plan;
  pi.appendEntry(CODEMODE_STORE_ENTRY_TYPE, { set: {}, delete: plan.evicted });
  if (ctx.hasUI && typeof ctx.ui?.notify === "function") {
    const beforeK = Math.round(plan.totalBefore / 1000);
    const afterK = Math.round(plan.totalAfter / 1000);
    ctx.ui.notify(
      `Pruned ${plan.evicted.length} codemode-store key(s) (${beforeK}K -> ${afterK}K chars)`,
      "info",
    );
  }
  return plan;
}

export function execBp3Default(req: Bp3ExecRequest): Promise<Bp3ExecOutcome> {
  return new Promise((resolve) => {
    execFile(
      "bp3",
      [...req.args],
      {
        cwd: req.cwd,
        env: req.env,
        timeout: req.timeoutMs,
        maxBuffer: MAX_EXEC_BUFFER_BYTES,
        encoding: "utf8",
      },
      (err, stdout, stderr) => {
        const outStr = typeof stdout === "string" ? stdout : "";
        const errStr = typeof stderr === "string" ? stderr : "";
        if (!err) {
          resolve({ kind: "exited", exitCode: 0, stdout: outStr, stderr: errStr });
          return;
        }
        const execErr = err as NodeJS.ErrnoException & { killed?: boolean; signal?: string | null };
        if (typeof execErr.code === "number" && !execErr.killed) {
          resolve({ kind: "exited", exitCode: execErr.code, stdout: outStr, stderr: errStr });
          return;
        }
        const reason = execErr.killed
          ? `bp3 timed out or was killed (${execErr.signal ?? "SIGTERM"})`
          : `bp3 exec failed (${String(execErr.code ?? "ERR")}): ${execErr.message}`;
        resolve({ kind: "exec_error", detail: reason });
      },
    );
  });
}

function resolveHookCwd(targetCwd: string, fallbackCwd: string): string {
  try {
    if (fs.statSync(targetCwd).isDirectory()) return targetCwd;
  } catch (err) {
    const code = fsErrnoCode(err);
    if (!code || !EXPECTED_FS_ERRNOS.has(code)) throw err;
  }
  return fallbackCwd;
}

export function registerCodemodeBridge(
  pi: ExtensionAPI,
  deps: {
    readonly sanitizeSessionId: (raw: unknown) => string | undefined;
    readonly onBp3Result: (ctx: ExtensionContext, report: Bp3InvocationReport) => Promise<void>;
    readonly execBp3?: Bp3ExecFn;
  },
): void {
  const execBp3 = deps.execBp3 ?? execBp3Default;

  pi.registerTool({
    name: "bp3__run",
    label: "bp3 run",
    description:
      "Run bp3 CLI with an argv array and optional cwd (no shell quoting). Returns structured { ok, exit_code, data, stdout, stderr } with JSON auto-parsed.",
    exposure: "codemode",
    namespace: BP3_NAMESPACE,
    parameters: Bp3RunParamsSchema as unknown as Parameters<ExtensionAPI["registerTool"]>[0]["parameters"],
    outputSchema: Bp3RunOutputSchema as unknown as Parameters<ExtensionAPI["registerTool"]>[0]["outputSchema"],
    async execute(_toolCallId, params, _signal, _onUpdate, ctx) {
      const validated = validateRunParams(params, ctx.cwd);
      if (!validated.ok) return toolErrorResult(validated.code, validated.detail);

      const childEnv: NodeJS.ProcessEnv = { ...process.env };
      if (validated.explicitCwd) {
        delete childEnv.BP3_ROOT;
      }
      const sid = deps.sanitizeSessionId(ctx.sessionManager?.getSessionId?.());
      if (sid) {
        childEnv.PI_SESSION_ID = sid;
      }

      const outcome = await execBp3({
        args: validated.args,
        cwd: validated.cwd,
        env: childEnv,
        timeoutMs: validated.timeoutMs,
      });
      if (outcome.kind === "exec_error") {
        return toolErrorResult("E_EXEC_ERROR", outcome.detail);
      }

      const { data, stdout } = parseBp3Stdout(outcome.stdout);
      const stderrTrimmed = outcome.stderr.trim();
      const stderr = stderrTrimmed.length > 0 ? stderrTrimmed : null;
      const ok = outcome.exitCode === 0 && !(isPlainObject(data) && data.ok === false);
      const structured: Bp3RunResult = {
        ok,
        exit_code: outcome.exitCode,
        data,
        stdout,
        stderr,
      };

      const hookCwd = resolveHookCwd(validated.cwd, ctx.cwd);
      await deps.onBp3Result(ctx, {
        command: formatSynthesizedBp3Command(validated.args),
        cwd: hookCwd,
        isError: !ok,
        resultText: outcome.stdout,
      });

      return {
        content: [{ type: "text", text: JSON.stringify(structured) }],
        details: structured,
        structuredContent: structured as unknown as Record<string, unknown>,
        isError: !ok,
      };
    },
  });

  pi.registerTool({
    name: "bp3__read_json",
    label: "bp3 read JSON",
    description:
      "Read and parse a JSON file (up to 2 MiB, e.g. quest.json, map.json, context.json) directly into a JS object without truncation.",
    exposure: "codemode",
    namespace: BP3_NAMESPACE,
    parameters: ReadJsonParamsSchema as unknown as Parameters<ExtensionAPI["registerTool"]>[0]["parameters"],
    outputSchema: ReadJsonOutputSchema as unknown as Parameters<ExtensionAPI["registerTool"]>[0]["outputSchema"],
    async execute(_toolCallId, params, _signal, _onUpdate, ctx) {
      const validated = validateReadJsonParams(params, ctx.cwd);
      if (!validated.ok) return toolErrorResult(validated.code, validated.detail);
      const readRes = readJsonFileBounded(validated.resolvedPath);
      if (!readRes.ok) return toolErrorResult(readRes.code, readRes.detail);
      return {
        content: [{ type: "text", text: JSON.stringify(readRes.value) }],
        details: readRes.value,
        structuredContent: readRes.value as unknown as Record<string, unknown>,
        isError: false,
      };
    },
  });
}
