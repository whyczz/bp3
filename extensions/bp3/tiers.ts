// Pure helpers for bp3_subagent: tier/thinking resolution, MD5 brief_digest
// verification (matching OCaml Brief.digest_of), Pi spawn arg construction,
// and Pi --mode json output parsing. Zero filesystem or process I/O.
import { createHash } from "node:crypto";

export type Tier = "flash" | "pro";
export type Thinking = "low" | "medium" | "high";
export type ToolPreset = "read,bash" | "all";

export interface SubagentTask {
  readonly prompt: string;
  readonly cwd: string;
  readonly tier?: Tier;
  readonly thinking?: Thinking;
  readonly tools?: ToolPreset;
  readonly brief_path?: string;
  readonly brief_digest?: string;
  readonly session_id?: string;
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

export function buildPiSpawnArgs(
  task: SubagentTask,
  resolvedModel: string | undefined,
  sessionId: string,
): string[] {
  const args = ["-p", "--mode", "json", "--no-extensions"];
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

export function parsePiJsonLines(stdout: string): ParsedPiOutput {
  let finalText = "";
  let tokensIn = 0;
  let tokensOut = 0;

  for (const rawLine of stdout.split("\n")) {
    const line = rawLine.trim();
    if (!line) continue;
    let obj: unknown;
    try {
      obj = JSON.parse(line);
    } catch (err) {
      if (err instanceof SyntaxError) continue;
      throw err;
    }
    if (obj === null || typeof obj !== "object" || Array.isArray(obj)) continue;
    const rec = obj as Record<string, unknown>;
    if (rec.type !== "message_end") continue;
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
  }

  return { finalText, tokensIn, tokensOut };
}
