// Pure helpers for bp3_subagent: tier/thinking resolution, MD5 brief_digest
// verification (matching OCaml Brief.digest_of), Pi spawn arg construction,
// and Pi --mode json output parsing. Zero filesystem or process I/O.
import { createHash } from "node:crypto";

export type Tier = "flash" | "pro";
export type Thinking = "low" | "medium" | "high";
export type ToolPreset = "read,bash" | "all";
export type SubagentMode = "leaf" | "coordinator";

export interface SubagentTask {
  readonly prompt: string;
  readonly cwd: string;
  readonly mode?: SubagentMode;
  readonly tier?: Tier;
  readonly thinking?: Thinking;
  readonly tools?: ToolPreset;
  readonly brief_path?: string;
  readonly brief_digest?: string;
  readonly session_id?: string;
}

export type DepthParseResult =
  | { readonly ok: true; readonly depth: number }
  | { readonly ok: false; readonly detail: string };

export const STRIPPED_CHILD_ENV_KEYS = [
  "BP3_ROOT",
  "BP3_DECIDER",
  "PI_SESSION_ID",
  "PI_SESSION_FILE",
  "PI_PROVIDER",
  "PI_MODEL",
  "PI_REASONING_LEVEL",
] as const;

export interface PiJsonLineParser {
  push(chunk: string): void;
  finish(): ParsedPiOutput;
}

export interface TierConfig {
  readonly flash?: string;
  readonly pro?: string;
}

export interface ParsedPiOutput {
  readonly finalText: string;
  readonly tokensIn: number;
  readonly tokensOut: number;
}

export function resolveTierModel(
  tier: Tier | undefined,
  config: TierConfig = {},
): string | undefined {
  if (!tier) return undefined;
  const configured = tier === "flash" ? config.flash : config.pro;
  return typeof configured === "string" && configured.trim() !== ""
    ? configured.trim()
    : undefined;
}

export function computeBriefDigest(content: string): string {
  // Match OCaml Brief.digest_of: Digest.to_hex (Digest.string (trim_trailing_nl s))
  return createHash("md5").update(content.replace(/(?:\r?\n)+$/, ""), "utf8").digest("hex");
}

export function verifyBriefDigest(
  content: string,
  expectedDigest: string,
): { readonly ok: true } | { readonly ok: false; readonly actual: string; readonly expected: string } {
  const actual = computeBriefDigest(content);
  const expected = expectedDigest.trim().toLowerCase();
  if (actual === expected) return { ok: true };
  return { ok: false, actual, expected };
}

export function parseSubagentDepth(env: NodeJS.ProcessEnv): DepthParseResult {
  const raw = env.BP3_SUBAGENT_DEPTH;
  if (raw === undefined || raw.trim() === "") {
    return { ok: true, depth: 0 };
  }
  const trimmed = raw.trim();
  if (!/^[0-9]+$/.test(trimmed)) {
    return {
      ok: false,
      detail: `Invalid BP3_SUBAGENT_DEPTH="${raw}": expected a non-negative integer`,
    };
  }
  const depth = Number(trimmed);
  if (!Number.isSafeInteger(depth)) {
    return {
      ok: false,
      detail: `Invalid BP3_SUBAGENT_DEPTH="${raw}": integer out of safe range`,
    };
  }
  return { ok: true, depth };
}

export function buildChildEnv(
  parentEnv: NodeJS.ProcessEnv,
  nextDepth: number,
): NodeJS.ProcessEnv {
  const childEnv: NodeJS.ProcessEnv = { ...parentEnv };
  for (const key of STRIPPED_CHILD_ENV_KEYS) {
    delete childEnv[key];
  }
  childEnv.BP3_SUBAGENT_DEPTH = String(nextDepth);
  return childEnv;
}

export function buildPiSpawnArgs(
  task: SubagentTask,
  resolvedModel: string | undefined,
  sessionId: string,
): string[] {
  const args = ["-p", "--mode", "json"];
  if (task.mode !== "coordinator") {
    args.push("--no-extensions");
  }
  if (resolvedModel) {
    args.push("--model", resolvedModel);
  }
  const thinking = task.thinking ?? (task.tier === "flash" ? "low" : undefined);
  if (thinking) {
    args.push("--thinking", thinking);
  }
  if (task.tools === "read,bash") {
    args.push("--tools", "read,bash");
  }
  if (sessionId.trim() !== "") {
    args.push("--session-id", sessionId.trim());
  }
  args.push(task.prompt);
  return args;
}

function extractTextFromContent(content: unknown): string {
  if (typeof content === "string") return content;
  if (!Array.isArray(content)) return "";
  const parts: string[] = [];
  for (const block of content) {
    if (
      block !== null &&
      typeof block === "object" &&
      (block as Record<string, unknown>).type === "text" &&
      typeof (block as Record<string, unknown>).text === "string"
    ) {
      parts.push((block as Record<string, unknown>).text as string);
    }
  }
  return parts.join("");
}

export function createPiJsonLineParser(): PiJsonLineParser {
  let buffer = "";
  let finalText = "";
  let tokensIn = 0;
  let tokensOut = 0;

  const processLine = (rawLine: string) => {
    const line = rawLine.trim();
    if (!line) return;
    let obj: unknown;
    try {
      obj = JSON.parse(line);
    } catch (err) {
      if (err instanceof SyntaxError) return;
      throw err;
    }
    if (obj === null || typeof obj !== "object" || Array.isArray(obj)) return;
    const rec = obj as Record<string, unknown>;
    if (rec.type !== "message_end") return;
    const msg =
      rec.message !== null && typeof rec.message === "object" && !Array.isArray(rec.message)
        ? (rec.message as Record<string, unknown>)
        : null;

    if (msg && msg.role === "assistant") {
      const txt = extractTextFromContent(msg.content).trim();
      if (txt) finalText = txt;
      const usage =
        msg.usage !== null && typeof msg.usage === "object" && !Array.isArray(msg.usage)
          ? (msg.usage as Record<string, unknown>)
          : null;
      if (usage) {
        if (typeof usage.input === "number") tokensIn += usage.input;
        if (typeof usage.output === "number") tokensOut += usage.output;
      }
    }
  };

  return {
    push(chunk: string) {
      if (!chunk) return;
      buffer += chunk;
      let start = 0;
      let nl = buffer.indexOf("\n", start);
      while (nl !== -1) {
        processLine(buffer.slice(start, nl));
        start = nl + 1;
        nl = buffer.indexOf("\n", start);
      }
      buffer = start === 0 ? buffer : buffer.slice(start);
    },
    finish(): ParsedPiOutput {
      if (buffer.length > 0) {
        processLine(buffer);
        buffer = "";
      }
      return { finalText, tokensIn, tokensOut };
    },
  };
}

export function parsePiJsonLines(stdout: string): ParsedPiOutput {
  const parser = createPiJsonLineParser();
  parser.push(stdout);
  return parser.finish();
}
