// First-party Backpack 3 (bp3) Pi subagent extension.
// Spawns isolated `pi -p --mode json` child processes (leaf with --no-extensions
// by default, or depth-capped coordinator with extensions ON) with bounded
// concurrency, background start/wait/cancel handles, flash/pro + --thinking
// routing, pre-spawn brief_digest verification, sanitized child env, UTF-8
// streaming JSONL parsing, POSIX process-group cancellation, and session_shutdown cleanup.
import { isDeepStrictEqual } from "node:util";
import { execFileSync, spawn } from "node:child_process";
import { createHash, randomUUID } from "node:crypto";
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

type Writer = { quest: string; node: string; base: string; path: string };
type WriterTask = SubagentTask & { writer: Writer };
type Desk = { quest: string; node: string; path: string; ref: string; run_id: string;
  created_ts: number; detached: boolean; orphan: boolean; missing: boolean; dirty: boolean };
type LiveNode = { node: string; kind: string; state: string; cycle: number };
type ProveBy = string[] | { cmds?: string[]; checks?: string[] };
type NormalizedProveBy =
  | { kind: "legacy"; cmds: string[] }
  | { kind: "structured"; cmds: string[]; checks: string[] };
type Review = { id: string; kind: string; intent: string; output: string;
  acceptance: { objective: string; prove_by: ProveBy; done_when: string; trace: string[] } };
type ScopeFacts = {
  repo: string; host: string; cwd: string; head: string; branch: string; desks: Desk[];
  rollup: { quest: string; ready: string[]; rollup: string; nodes: LiveNode[] };
  map: string; inFlight: string[]; starts: string[]; ancestor: boolean;
  owners: { slug: string; owns: string[] }[]; bookQuest: string; nodes: Review[];
  reviewed: string; current: string; pin?: string; snapshot?: string;
  clean: boolean; temp?: string; tracked: string; regular: boolean; source: string;
  required: { acceptance: (Review["acceptance"] & {node: string})[]; checks: unknown[] };
};

const hash = (bytes: string | Buffer) => createHash("sha256").update(bytes).digest("hex");
const literal = (p: string) => typeof p === "string" &&
  p.split("/").every(part => /^[A-Za-z0-9_][A-Za-z0-9_.-]*$/.test(part));
const governance = /^(?:skills\/|scripts\/(?:receipt|red-first)$|(?:context|backpack)\.json$|(?:AGENTS|CLAUDE)\.md$|(?:plans|docs\/(?:maps|quests))\/)/;
function isStringArray(value: unknown): value is string[] {
  return Array.isArray(value) && value.every(item => typeof item === "string");
}
export function normalizeProveBy(value: unknown): NormalizedProveBy | null {
  if (Array.isArray(value)) {
    return isStringArray(value) && value.length > 0 ? { kind: "legacy", cmds: value } : null;
  }
  if (!value || typeof value !== "object") return null;
  const record = value as Record<string, unknown>;
  if (!Object.keys(record).every(k => k === "cmds" || k === "checks")) return null;
  const cmds = record.cmds ?? [];
  const checks = record.checks ?? [];
  if (!isStringArray(cmds) || !isStringArray(checks) || (cmds.length === 0 && checks.length === 0)) {
    return null;
  }
  return { kind: "structured", cmds, checks };
}
function scope(ok: unknown): asserts ok {
  if (!ok) throw new Error("writer_scope");
}
function only<T>(rows: T[]): T {
  scope(rows.length === 1);
  return rows[0];
}

// Match only against an already validated literal, following Quest_map.glob_matches.
// Each frontier holds the input offsets reachable after the current pattern token.
function matchesOwnership(pattern:string, target:string) {
  function matches(tokens:string[], input:string[], star:string, one:(p:string,s:string)=>boolean) {
    let offsets = new Set([0]);
    for (const p of tokens) {
      const next = new Set<number>();
      for (const i of offsets) {
        if (p === star) {
          for (let j=i; j<=input.length; j++) next.add(j);
        } else if (i<input.length && one(p,input[i])) next.add(i+1);
      }
      offsets = next;
    }
    return offsets.has(input.length);
  }
  const normalized = pattern.trim().replace(/^(?:\.\/)+/,"").replace(/\/$/,"/**");
  const parts = normalized.split("/").filter(s=>s && s!==".");
  return matches(parts,target.split("/"),"**",(p,s) =>
    matches([...p],[...s],"*",(a,b)=>a==="?" || a===b));
}

export function bindWriter(w: Writer, f: ScopeFacts, request_id: string) {
  const { quest, node, base, path } = w;
  const desk = only(f.desks.filter(d => d.node === "(quest)"));
  scope(desk.quest === quest && desk.ref === "quest/" + quest && desk.ref === f.branch &&
    desk.path === f.host && f.cwd === f.host && desk.detached === false &&
    desk.orphan === false && desk.missing === false && desk.dirty === !!f.temp &&
    desk.run_id && Number.isSafeInteger(desk.created_ts) && f.clean && base === f.head);
  const live = only(f.rollup.nodes.filter(n => n.node === node));
  scope(f.rollup.quest === quest && f.rollup.rollup === "active" && f.rollup.ready.includes(node) &&
    live.kind === "code" && live.state === "todo" && Number.isSafeInteger(live.cycle) && live.cycle > 0);
  const start = only(f.starts);
  scope(f.inFlight.includes(quest) && f.ancestor && f.current === f.reviewed &&
    f.bookQuest === quest && f.pin === f.snapshot);
  const review = only(f.nodes.filter(n => n.id === node));
  const paths = review.output.split(/ *, */);
  scope(review.kind === "code" && paths.every(literal) && new Set(paths).size === paths.length &&
    paths.includes(path) && f.tracked === path && !governance.test(path) && f.regular);
  const owner = only(f.owners.filter(o => o.slug === quest));
  scope(owner.owns.filter(p => p === path).length === 1 &&
    !f.owners.some(o => o !== owner && o.owns.some(pattern=>matchesOwnership(pattern,path))));
  const a = only(f.required.acceptance);
  const aProveBy = normalizeProveBy(a.prove_by);
  const rProveBy = normalizeProveBy(review.acceptance.prove_by);
  scope(a.node === node && a.objective === review.acceptance.objective &&
    a.done_when === review.acceptance.done_when && Array.isArray(f.required.checks) &&
    aProveBy !== null && rProveBy !== null && isDeepStrictEqual(aProveBy, rProveBy) &&
    JSON.stringify(a.trace) === JSON.stringify(review.acceptance.trace));
  return { ...w, repo: f.repo, desk: f.host, run_id: desk.run_id, created_ts: desk.created_ts,
    map: f.map, quest_started: start, cycle: live.cycle, request_id, before: hash(f.source),
    acceptance: hash(JSON.stringify([f.reviewed, f.pin, f.required])) };
}


type Binding = ReturnType<typeof bindWriter>;
export function revalidateWriter(binding: Binding, facts: ScopeFacts) {
  const {quest, node, base, path, request_id} = binding;
  const current = bindWriter({quest, node, base, path}, facts, request_id);
  scope(isDeepStrictEqual(current, binding));
}

const WRITER_LIMIT = 64 * 1024;
function validText(value: unknown): value is string {
  return typeof value === "string" && !value.includes("\0") && Buffer.from(value).toString() === value;
}
function exactKeys(value: unknown, keys: string[]): value is Record<string, unknown> {
  return !!value && typeof value === "object" && !Array.isArray(value) &&
    isDeepStrictEqual(Object.keys(value).sort(), [...keys].sort());
}

export function replaceOnce(source: string, request: string, reply: string, witnessHash?: string): string {
  const failed = new Error("writer_failed");
  if (!validText(source) || !validText(reply) || Buffer.byteLength(reply) > WRITER_LIMIT) throw failed;
  let change: unknown;
  try {
    change = JSON.parse(reply);
  } catch (err) {
    if (err instanceof SyntaxError) throw failed;
    throw err;
  }
  const keys = ["request_id", "old_text", "new_text"];
  if (witnessHash !== undefined) {
    keys.push("witness");
    const witness = (change as {witness?: unknown} | null)?.witness;
    if (!validText(witness) || hash(witness) !== witnessHash) throw new Error("writer_context");
  }
  if (!exactKeys(change, keys) || change.request_id !== request) throw failed;
  const {old_text, new_text} = change;
  if (!validText(old_text) || !old_text || !validText(new_text) || old_text === new_text) throw failed;
  const at = source.indexOf(old_text);
  if (at < 0 || source.indexOf(old_text, at + 1) !== -1) throw failed;
  return source.slice(0, at) + new_text + source.slice(at + old_text.length);
}

// The git directory belongs to the worktree, not the shared repository.
export async function withWriterClaim<T>(gitDir: string, work: (
  track: (closed: Promise<void>) => void, verify: () => void
) => Promise<T>): Promise<T> {
  const dir = path.join(fs.realpathSync(gitDir), "bp3-writer");
  const owner = path.join(dir, randomUUID());
  const busy = new Error("writer_busy");
  try {
    fs.mkdirSync(dir, {mode:0o700});
    fs.writeFileSync(owner, "", {flag:"wx", mode:0o600});
  } catch (err) {
    if (fsErrnoCode(err) === "EEXIST") throw busy;
    throw err;
  }
  const verify = () => {
    if (!fs.existsSync(owner)) throw busy;
  };
  let closed: Promise<void> | undefined;
  try {
    return await work(done => { closed = done; }, verify);
  } finally {
    if (closed) await closed;
    verify();
    fs.unlinkSync(owner);
    fs.rmdirSync(dir);
  }
}


const isolation = ["--no-tools","--no-mcp","--no-extensions","--no-skills",
  "--no-context-files","--no-prompt-templates","--no-approve"];
export function authorPacket(binding: Binding, facts: ScopeFacts, prompt: string, inherited = false) {
  const {intent} = only(facts.nodes.filter(n => n.id === binding.node));
  const packet = JSON.stringify({request_id:binding.request_id, path:binding.path,
    source:facts.source, intent, instruction:prompt, required:facts.required,
    constraints:`Return JSON only: {request_id,old_text,new_text${inherited ? ",witness" : ""}}. One unique literal replacement. No tools.`});
  if (!validText(prompt) || !prompt.trim() || !validText(facts.source) ||
      Buffer.byteLength(packet) > WRITER_LIMIT) throw new Error("invalid_args: invalid or oversized author packet");
  return packet;
}

function writerOutput(sessionId: string) {
  // Bound the entire event stream too, including duplicated streaming deltas.
  const chunks: Buffer[] = [];
  let bytes = 0;
  return {
    push(chunk: Buffer) {
      bytes += chunk.length;
      if (bytes <= 32 * WRITER_LIMIT) chunks.push(chunk);
    },
    finish() {
      if (bytes > 32 * WRITER_LIMIT) return "";
      const raw = Buffer.concat(chunks);
      const text = raw.toString();
      if (!raw.equals(Buffer.from(text)) || !text.endsWith("\n")) return "";
      let reply = "";
      let header = false, settled = false;
      for (const line of text.trimEnd().split("\n")) {
        let event;
        try { event = JSON.parse(line); }
        catch (err) {
          if (err instanceof SyntaxError) return "";
          throw err;
        }
        if (settled || typeof event?.type !== "string" || event.aborted || event.error || /tool|error/i.test(event.type) ||
            /tool|error/i.test(event.assistantMessageEvent?.type) ||
            event.message?.role === "toolResult" || event.message?.errorMessage) return "";
        if (!header) {
          if (event.type !== "session" || event.id !== sessionId) return "";
          header = true;
          continue;
        }
        if (event.type === "session") return "";
        if (event.type === "agent_settled") settled = event.aborted === false;
        if (event.type === "message_update" || event.type === "turn_start") reply = "";
        if (event.type === "message_start" || event.type === "message_end") {
          reply = "";
          if (event.message?.role !== "assistant" && event.message?.role !== "user") return "";
        }
        if (event.message?.role !== "assistant") continue;
        if (event.type !== "message_end") continue;
        const {content,stopReason} = event.message;
        if (stopReason !== "stop" || !Array.isArray(content) ||
            content.some(c => !c || c.type !== "thinking" && (c.type !== "text" || !validText(c.text)))) return "";
        reply = content.filter(c => c.type === "text").map(c => c.text).join("");
      }
      return settled && Buffer.byteLength(reply) <= WRITER_LIMIT ? reply : "";
    },
  };
}

export function writerEnv(parent: NodeJS.ProcessEnv) {
  const depth = parseSubagentDepth(parent);
  if (!depth.ok) throw new Error("invalid_args: invalid depth");
  const clean = buildChildEnv(parent, depth.depth + 1);
  const env: NodeJS.ProcessEnv = {};
  for (const key of ["PATH","HOME","TMPDIR","LANG","BP3_SUBAGENT_DEPTH"]) {
    if (clean[key] !== undefined) env[key] = clean[key];
  }
  return env;
}

export function launchWriter(spawnPi: SubagentSpawner, binding: Binding, packet: string,
  env: NodeJS.ProcessEnv, signal: AbortSignal, track: (closed: Promise<void>) => void, fork?: string) {
  const sid = randomUUID();
  if (signal.aborted) throw new Error("writer_failed");
  const args = ["-p","--mode","json",...isolation,"--session-id",sid,...(fork ? ["--fork",fork] : ["--no-session"]),packet];
  const child = spawnPi(args, binding.desk, sid, env, true);
  if (!child.closed) {
    track(Promise.reject(new Error("writer_busy")));
    throw new Error("writer_busy");
  }
  track(child.closed);
  const cancel = () => child.kill();
  signal.addEventListener("abort", cancel, {once:true});
  if (signal.aborted) cancel();
  return (async () => {
    try {
      const result = await child.promise;
      await child.closed;
      if (signal.aborted || result.exit_code !== 0 || !result.final_text || result.session_id !== sid)
        throw new Error("writer_failed");
      return result;
    } finally {
      signal.removeEventListener("abort", cancel);
    }
  })();
}

// Only the host can attest the origin of these bytes. Never deserialize this
// record from a task, the environment or a session chosen by a caller.
type Checkpoint = {
  role: "author"; scope: Omit<Binding,"request_id">; bytes: Buffer;
  digest: string; witnessHash: string;
};
type CheckpointAuthority = {
  snapshot(binding: Readonly<Binding>): Checkpoint | undefined;
  consume(witnessHash: string): boolean;
};

export async function proposeChange(binding: Binding, facts: ScopeFacts, prompt: string,
  spawner: SubagentSpawner, env: NodeJS.ProcessEnv, signal: AbortSignal,
  track: (closed: Promise<void>) => void, canFork: boolean, authority?: CheckpointAuthority) {
  const checkpoint = authority?.snapshot(Object.freeze({...binding}));
  const {request_id, ...bound} = binding;
  const context = new Error("writer_context");
  let snapshot: Buffer | undefined;
  if (checkpoint) {
    if (checkpoint.role !== "author" || !isDeepStrictEqual(checkpoint.scope,bound) ||
        !Buffer.isBuffer(checkpoint.bytes) || !checkpoint.bytes.length ||
        !/^[a-f0-9]{64}$/.test(checkpoint.witnessHash)) throw context;
    snapshot = Buffer.from(checkpoint.bytes);
    if (hash(snapshot) !== checkpoint.digest) throw context;
  }
  const inherited = canFork && !!checkpoint;
  const packet = authorPacket(binding,facts,prompt,inherited);
  let dir: string | undefined;
  let fork: string | undefined;
  try {
    if (canFork && checkpoint && snapshot) {
      if (!authority?.consume(checkpoint.witnessHash)) throw context;
      dir = fs.mkdtempSync(path.join(os.tmpdir(),"bp3-author-"));
      fork = path.join(dir,"snapshot.jsonl");
      fs.writeFileSync(fork,snapshot,{flag:"wx",mode:0o600});
    }
    const result = await launchWriter(spawner,binding,packet,env,signal,track,fork)
      .catch((err: unknown) => {
        if (fork && err instanceof Error && err.message === "writer_failed") throw context;
        throw err;
      });
    const next = replaceOnce(facts.source, request_id, result.final_text,
      inherited ? checkpoint?.witnessHash : undefined);
    const transfer = inherited ? {transfer:"inherited",checkpoint_digest:checkpoint?.digest}
      : {transfer:"packet",reason:checkpoint ? "fork_unsupported" : "no_verified_author_checkpoint"};
    return {next, result:{...result, ...transfer, binding, final_text:"replacement validated"}};
  } finally {
    if (dir) fs.rmSync(dir,{recursive:true,force:true});
  }
}

function hasWriter(tasks: readonly SubagentTask[]) {
  return Array.isArray(tasks) && tasks.some(t => t && typeof t === "object" && ("writer" in t || "checkpoint" in t));
}

export interface SubagentResult {
  readonly session_id: string;
  readonly after?: string;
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
  readonly closed?: Promise<void>;
  readonly promise: Promise<SubagentResult>;
}

export type SubagentSpawner = (
  args: readonly string[],
  cwd: string,
  sessionId: string,
  env?: NodeJS.ProcessEnv,
  writer?: boolean,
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
  return (args, cwd, sessionId, env, writer) => {
    const startMs = Date.now();
    const child = spawn(command, [...args], {
      cwd,
      ...(env !== undefined ? { env } : {}),
      detached: process.platform !== "win32",
      stdio: ["ignore", "pipe", "pipe"],
    });
    const parser = createPiJsonLineParser();
    let stderr = "";
    const strict = writer ? writerOutput(sessionId) : undefined;
    if (!strict) child.stdout.setEncoding("utf8");
    child.stderr.setEncoding("utf8");
    child.stdout.on("data", (chunk: string | Buffer) => {
      if (strict) strict.push(chunk as Buffer);
      else parser.push(chunk as string);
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
        const finalText = strict ? strict.finish() : parsed.finalText;
        const trimmedStderr = stderr.trim();
        resolve({
          session_id: sessionId,
          exit_code: code,
          final_text: finalText,
          missing_verdict: finalText.trim() === "",
          ...(!writer && trimmedStderr !== "" ? { stderr: trimmedStderr } : {}),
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

    const closed = new Promise<void>(resolve => child.once("close", () => resolve()));
    return { kill: terminator.kill, promise, closed };
  };
}

export const defaultPiSpawner: SubagentSpawner = createPiSpawner();

type WriterHost = {
  authority?: CheckpointAuthority;
  // Fixtures can supply a local transport and interleave a competing edit.
  capability?: () => {fork:boolean};
  beforeValidation?: () => void;
  beforeRename?: () => void;
};

function writerTask(params: unknown): WriterTask {
  const bad = new Error("invalid_args: expected run with one leaf writer, no checkpoint or options");
  if (!exactKeys(params,["action","tasks"]) || params.action !== "run" ||
      !Array.isArray(params.tasks) || params.tasks.length !== 1) throw bad;
  const task = params.tasks[0];
  if (!exactKeys(task,["prompt","cwd","mode","writer"]) || task.mode !== "leaf" ||
      !validText(task.cwd) || !path.isAbsolute(task.cwd) || !validText(task.prompt) ||
      !task.prompt.trim() || !exactKeys(task.writer,["quest","node","base","path"])) throw bad;
  const {quest,node,base,path:target} = task.writer;
  if (![quest,node].every(id => validText(id) && /^[a-z0-9][a-z0-9_-]*$/.test(id)) ||
      !validText(base) || !/^[0-9a-f]{40}$/.test(base) || !validText(target) || !literal(target)) throw bad;
  return task as unknown as WriterTask;
}

function expectedHostFailure(err: Error) {
  const code = fsErrnoCode(err);
  return (code && (EXPECTED_FS_ERRNOS.has(code) ||
    ["ENAMETOOLONG","EEXIST","ELOOP","EROFS","ENOSPC","EIO","ETIMEDOUT","ENOBUFS"].includes(code))) ||
    ("status" in err && "output" in err && "pid" in err);
}

function hostTools(cwd: string, parent: NodeJS.ProcessEnv) {
  const host = fs.realpathSync(cwd);
  const childEnv = writerEnv(parent);
  const env:NodeJS.ProcessEnv = {...childEnv,GIT_NO_REPLACE_OBJECTS:"1"};
  for (const key of ["BP3_DB","BP3_DESKS_DIR","BP3_GLOBAL_HOME","XDG_DATA_HOME"]) {
    if (parent[key]) env[key] = parent[key];
  }
  env.PATH = (env.PATH ?? "").split(path.delimiter).filter(p =>
    path.isAbsolute(p) && fs.existsSync(p) && !fs.realpathSync(p).startsWith(host+"/") &&
    fs.realpathSync(p) !== host).join(path.delimiter);
  if (!env.PATH) throw new Error("invalid_args: no trusted host PATH");
  const run = (cmd:string, args:string[], dir=host, vars=env) =>
    execFileSync(cmd,args,{cwd:dir,env:vars,stdio:["ignore","pipe","pipe"],timeout:60000,maxBuffer:8*1024*1024});
  const git = (...args:string[]) => run("git",args).toString().replace(/\n$/,"");
  const bp3 = (...args:string[]) => {
    const data = JSON.parse(run("bp3",args).toString());
    scope(data.ok === true);
    return data;
  };
  childEnv.PATH = env.PATH;
  function capability() {
    let help: string[];
    try {
      help = run("pi",["--help"],os.tmpdir(),childEnv).toString().split(/\s+/);
    } catch (err) {
      if (err instanceof Error && expectedHostFailure(err))
        throw new Error("invalid_args: cannot verify Pi isolation");
      throw err;
    }
    if (![...isolation,"--session-id","--no-session"].every(flag =>
        help.includes(flag) || help.includes(flag+","))) throw new Error("invalid_args: Pi isolation unavailable");
    return {fork:help.includes("--fork")};
  }
  return {host,childEnv,git,bp3,run,capability};
}

function readScope(tools:ReturnType<typeof hostTools>, task:WriterTask, temp?:string):ScopeFacts {
  const {host,git,bp3,run} = tools;
  const {quest,node,base,path:target} = task.writer;
  scope(git("rev-parse","--show-toplevel") === host && git("rev-parse","HEAD") === base);
  const mapState = bp3("map","r","--branch",base);
  const map = mapState.map.id;
  scope(literal(map) && !map.includes("/") && mapState.map.status === "active");
  const start = only<string>(mapState.map_events.filter((e:{edge:string;quest:string}) =>
    e.edge === "quest_started" && e.quest === quest).map((e:{commit_sha:string}) => e.commit_sha));
  scope(/^[0-9a-f]{40}$/.test(start));
  git("merge-base","--is-ancestor",start,base);
  function reviewed(file:string) {
    const entry = git("ls-tree",base,"--",file);
    scope(/^100(644|755) blob /.test(entry) && entry === git("ls-tree",start,"--",file));
    return run("git",["show",base+":"+file]);
  }
  const bookDir = "docs/quests/"+quest+"/";
  const m = reviewed("docs/maps/"+map+"/map.json"), q = reviewed(bookDir+"quest.json");
  const spec = JSON.parse(m.toString()), book = JSON.parse(q.toString());
  scope(spec.id === map && !(spec.overlap_files ?? []).some((p:string)=>matchesOwnership(p,target)));
  const pin = book.chapters.design?.blueprint?.pin;
  const snapshot = pin && hash(reviewed(bookDir+pin.path));
  const lookup = bp3("code","list","--quest",quest,"--node",node);
  const repo = JSON.parse(git("show",base+":backpack.json")).repo;
  scope(lookup.repo === repo && lookup.commit === base && lookup.scope.quest === quest && lookup.scope.node === node);
  const desks = bp3("harness","desk","list","--quest",quest).worktrees.map((d:Desk) =>
    d.node === "(quest)" ? {...d,path:fs.realpathSync(d.path)} : d);
  const rollup = bp3("q","r",quest,"--fast");
  const file = path.join(host,target);
  const entry = git("ls-tree",base,"--",target);
  scope(git("ls-files","-v","--",target) === "H "+target);
  scope(/^100(644|755) blob /.test(entry) && entry.endsWith("\t"+target) &&
    fs.realpathSync(file) === file && fs.lstatSync(file).isFile());
  const bytes = fs.readFileSync(file);
  const source = bytes.toString();
  scope(bytes.equals(Buffer.from(source)) && bytes.equals(run("git",["show",base+":"+target])));
  const digest = hash(hash(m)+hash(q));
  const status = git("status","--porcelain=v1","-z","--untracked-files=all");
  return {repo,host,cwd:fs.realpathSync(task.cwd),head:git("rev-parse","HEAD"),
    branch:git("symbolic-ref","--short","HEAD"),desks,rollup,map,inFlight:mapState.in_flight,
    starts:[start],ancestor:true,owners:spec.quests.map((q:{slug:string;owns?:string[]})=>({slug:q.slug,owns:q.owns ?? []})),bookQuest:book.quest,nodes:book.chapters.nodes,
    reviewed:digest,current:digest,pin:pin?.sha256,snapshot,temp,
    clean:status === (temp ? "?? "+temp+"\0" : ""),tracked:target,regular:true,source,required:lookup.required};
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
  private readonly parentEnv: NodeJS.ProcessEnv;
  private readonly jobs = new Map<string, TrackedJob>();
  private jobSeq = 0;

  constructor(
    spawner: SubagentSpawner = defaultPiSpawner,
    tierConfig: TierConfig = loadTierConfig(),
    parentEnv: NodeJS.ProcessEnv = process.env,
    host: WriterHost = {},
  ) {
    this.host = host;
    this.spawner = spawner;
    this.tierConfig = tierConfig;
    this.parentEnv = parentEnv;
  }

  private readonly host: WriterHost;
  private readonly writers = new Map<string,AbortController>();

  async write(params:unknown, cwd:string|undefined, signal?:AbortSignal):Promise<RegistryResponse> {
    const id = "bp3-sync-"+(++this.jobSeq);
    const controller = new AbortController();
    const cancel = () => controller.abort();
    const active = () => { if (controller.signal.aborted) throw new Error("writer_failed"); };
    let applied = false;
    try {
      const input = writerTask(params);
      const task = {...input,writer:{...input.writer}};
      if (!cwd) throw new Error("invalid_args: missing host desk");
      this.writers.set(id,controller);
      signal?.addEventListener("abort",cancel,{once:true});
      if (signal?.aborted) cancel();
      active();
      const tools = hostTools(cwd,this.parentEnv);
      const gitDir = tools.git("rev-parse","--absolute-git-dir");
      if (fs.existsSync(path.join(gitDir,"bp3-writer"))) throw new Error("writer_busy");
      const binding = bindWriter(task.writer,readScope(tools,task),randomUUID());
      const {fork} = (this.host.capability ?? tools.capability)();
      return await withWriterClaim<RegistryResponse>(gitDir,async (track,verify) => {
        const facts = readScope(tools,task);
        revalidateWriter(binding,facts);
        const {next,result} = await proposeChange(binding,facts,task.prompt,this.spawner,
          tools.childEnv,controller.signal,track,fork,this.host.authority);
        active();
        this.host.beforeValidation?.();
        const file = path.join(binding.desk,binding.path);
        const temp = path.join(path.dirname(binding.path),"bp3-"+randomUUID());
        const staged = path.join(binding.desk,temp);
        scope(fs.realpathSync(file) === file);
        const mode = fs.statSync(file).mode & 0o777;
        const fd = fs.openSync(staged,"wx",0o600);
        try {
          try {
            fs.writeFileSync(fd,next);
            fs.fchmodSync(fd,mode);
          } finally { fs.closeSync(fd); }
          revalidateWriter(binding,readScope(tools,task,temp));
          this.host.beforeRename?.();
          verify();
          scope(fs.realpathSync(staged) === staged && hash(fs.readFileSync(staged)) === hash(next) &&
            fs.realpathSync(file) === file && hash(fs.readFileSync(file)) === binding.before);
          active();
          fs.renameSync(staged,file);
          applied = true;
          const after = hash(fs.readFileSync(file));
          scope(after === hash(next) && tools.git("rev-parse","HEAD") === binding.base &&
            tools.git("status","--porcelain=v1","-z","--untracked-files=all") === " M "+binding.path+"\0");
          return {ok:true,results:[{...result,after,final_text:"unstaged replacement applied; inspect diff"}]};
        } finally {
          if (!applied && fs.existsSync(staged) && fs.realpathSync(staged) === staged &&
              hash(fs.readFileSync(staged)) === hash(next)) fs.unlinkSync(staged);
        }
      });
    } catch (err) {
      if (!(err instanceof Error)) throw err;
      const message = err.message;
      if (!/^writer_(busy|scope|context|failed)$|^invalid_args:/.test(message) &&
          !(err instanceof SyntaxError) && !expectedHostFailure(err)) {
        if (applied) throw new Error("change applied; inspect desk before continuing",{cause:err});
        throw err;
      }
      const error = /^writer_(busy|scope|context|failed)$/.test(message) ? message :
        message.startsWith("invalid_args:") ? "invalid_args" : "writer_scope";
      const detail = applied ? "change applied; inspect desk before continuing" :
        error === "invalid_args" ? message : "no apply; inspect desk before continuing";
      return {ok:false,error,detail};
    } finally {
      signal?.removeEventListener("abort",cancel);
      this.writers.delete(id);
    }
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
    if (hasWriter(tasks)) return {ok:false,error:"invalid_args",detail:"writer requires scoped dispatch"};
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
    const writer = this.writers.get(jobId);
    if (writer) {
      writer.abort();
      return {ok:true,job_id:jobId,killed:1};
    }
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
    let killed = this.writers.size;
    for (const writer of this.writers.values()) writer.abort();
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
          writer: {type:"object",additionalProperties:false,
            properties:{quest:{type:"string"},node:{type:"string"},base:{type:"string"},path:{type:"string"}},
            required:["quest","node","base","path"]},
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
      "Spawn isolated Pi subagent children (run | start | wait | cancel) in leaf (default, --no-extensions) or depth-capped coordinator mode (extensions ON, depth <= 1) with flash/pro + --thinking routing and pre-spawn brief_digest verification. Optional writer: one synchronous leaf run, no tools, coordinator inspects unstaged edit.",
    parameters: SubagentToolSchema as unknown as Parameters<ExtensionAPI["registerTool"]>[0]["parameters"],
    async execute(_toolCallId, rawParams, signal, _update, ctx) {
      const p = (rawParams ?? {}) as {
        action?: string;
        tasks?: SubagentTask[];
        job_id?: string;
        concurrency?: number;
      };
      let res: RegistryResponse;
      if (hasWriter(p.tasks ?? [])) {
        res = await registry.write(p,ctx?.cwd,signal);
      } else if (p.action === "run") {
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
