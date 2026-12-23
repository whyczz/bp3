// Pure Backpack 3 (bp3) FSM projection, header formatting, and tool_call guard.
// Zero filesystem or process I/O; never writes SQLite or duplicates transition rules.

export interface DeskEntry {
  readonly runId: string;
  readonly quest: string;
  readonly path: string;
  readonly ref: string;
  readonly isDraft: boolean;
}

export interface QuestNodeProjection {
  readonly node: string;
  readonly state: string;
  readonly legalEdges: readonly string[];
  readonly kind?: string;
  readonly cycle?: number;
}

export interface QuestProjection {
  readonly slug: string;
  readonly desk: string;
  readonly boundToCwd: boolean;
  readonly activeQuestCount?: number;
  readonly questState?: string;
  readonly rollup?: string;
  readonly readyNodes: readonly string[];
  readonly activeNodes: readonly QuestNodeProjection[];
}

export interface ResolvedQuestDesk {
  readonly desk: DeskEntry;
  readonly boundToCwd: boolean;
  readonly activeQuestCount?: number;
}

export interface MapProjection {
  readonly slug: string;
  readonly wave?: number;
  readonly status: string;
}

export interface RedInkProjection {
  readonly target: string;
  readonly slice: string;
  readonly turns: number;
  readonly state: string;
}

export interface FsmSnapshot {
  readonly quest?: QuestProjection;
  readonly map?: MapProjection;
  readonly redInk?: RedInkProjection;
}

export interface GuardInput {
  readonly toolName: string;
  readonly canonicalTarget: string;
  readonly canonicalRepoRoot: string;
  readonly prevContent?: string;
  readonly nextContent?: string;
}

export interface GuardBlock {
  readonly block: true;
  readonly reason: string;
}

type JsonObj = Record<string, unknown>;

function asObj(v: unknown): JsonObj | null {
  return v !== null && typeof v === "object" && !Array.isArray(v) ? (v as JsonObj) : null;
}

function asStr(v: unknown): string | undefined {
  return typeof v === "string" && v.length > 0 ? v : undefined;
}

function asNum(v: unknown): number | undefined {
  return typeof v === "number" && Number.isFinite(v) ? v : undefined;
}

function asStrList(v: unknown): string[] {
  return Array.isArray(v) ? v.filter((x): x is string => typeof x === "string") : [];
}

function stripTrailingSlash(p: string): string {
  if (p.length <= 1) return p;
  return p.endsWith("/") ? p.slice(0, -1) : p;
}

function isInsideDir(target: string, dir: string): boolean {
  const t = stripTrailingSlash(target);
  const d = stripTrailingSlash(dir);
  return t === d || t.startsWith(d + "/");
}

export function parseDeskList(raw: unknown): DeskEntry[] {
  const obj = asObj(raw);
  if (!obj || obj.ok !== true) return [];
  const list = Array.isArray(obj.worktrees) ? obj.worktrees : Array.isArray(obj.desks) ? obj.desks : null;
  if (!list) return [];
  const out: DeskEntry[] = [];
  for (const item of list) {
    const d = asObj(item);
    if (!d) continue;
    const runId = asStr(d.run_id) ?? "";
    const quest = asStr(d.quest) ?? "";
    const p = asStr(d.path);
    const ref = asStr(d.ref) ?? "";
    if (!p || !quest) continue;
    const isDraft =
      runId.startsWith("draft-") ||
      ref.startsWith("draft/") ||
      d.node === "(draft)";
    out.push({ runId, quest, path: stripTrailingSlash(p), ref, isDraft });
  }
  return out;
}

export function resolveDeskForCwd(
  canonicalCwd: string,
  desks: readonly DeskEntry[],
): DeskEntry | null {
  const cwd = stripTrailingSlash(canonicalCwd);
  let best: DeskEntry | null = null;
  for (const desk of desks) {
    if (isInsideDir(cwd, desk.path)) {
      if (!best || desk.path.length > best.path.length) {
        best = desk;
      }
    }
  }
  return best;
}

export function resolveActiveQuestDesk(
  canonicalCwd: string,
  canonicalRepoRoot: string,
  desks: readonly DeskEntry[],
): ResolvedQuestDesk | null {
  const exact = resolveDeskForCwd(canonicalCwd, desks);
  if (exact) {
    if (exact.isDraft) return null;
    return { desk: exact, boundToCwd: true };
  }
  if (!isInsideDir(canonicalCwd, canonicalRepoRoot)) return null;
  const nonDraftDesks = desks.filter((d) => !d.isDraft);
  if (nonDraftDesks.length === 0) return null;
  const uniqueQuests = new Set(nonDraftDesks.map((d) => d.quest)).size;
  return {
    desk: nonDraftDesks[0],
    boundToCwd: false,
    activeQuestCount: uniqueQuests,
  };
}

function isResolvedQuestDesk(v: DeskEntry | ResolvedQuestDesk): v is ResolvedQuestDesk {
  return "desk" in v && "boundToCwd" in v;
}

const TERMINAL_QUEST_STATES = new Set(["landed", "deleted", "canceled"]);

export function isTerminalQuest(quest: Pick<QuestProjection, "questState" | "rollup">): boolean {
  return (
    (quest.questState !== undefined && TERMINAL_QUEST_STATES.has(quest.questState)) ||
    quest.rollup === "deleted"
  );
}

function parseQuestProjection(
  matched: DeskEntry | ResolvedQuestDesk | null,
  questJson: unknown,
): QuestProjection | undefined {
  if (!matched) return undefined;
  const matchedDesk = isResolvedQuestDesk(matched) ? matched.desk : matched;
  const boundToCwd = isResolvedQuestDesk(matched) ? matched.boundToCwd : true;
  const activeQuestCount = isResolvedQuestDesk(matched) ? matched.activeQuestCount : undefined;
  if (matchedDesk.isDraft) return undefined;
  const obj = asObj(questJson);
  if (!obj || obj.ok !== true) return undefined;
  const questState = asStr(obj.state);
  const rollup = asStr(obj.rollup);
  if (isTerminalQuest({ questState, rollup })) return undefined;
  const slug = asStr(obj.quest) ?? matchedDesk.quest;
  const readyNodes = asStrList(obj.ready);
  const activeNodes: QuestNodeProjection[] = [];
  if (Array.isArray(obj.nodes)) {
    for (const rawNode of obj.nodes) {
      const n = asObj(rawNode);
      if (!n) continue;
      const node = asStr(n.node);
      const state = asStr(n.state);
      if (!node || !state) continue;
      if (state !== "landed" && state !== "deleted") {
        const kind = asStr(n.kind);
        const cycle = asNum(n.cycle);
        activeNodes.push({
          node,
          state,
          legalEdges: asStrList(n.legal_edges),
          ...(kind !== undefined ? { kind } : {}),
          ...(cycle !== undefined ? { cycle } : {}),
        });
      }
    }
  }
  return {
    slug,
    desk: matchedDesk.path,
    boundToCwd,
    ...(activeQuestCount !== undefined ? { activeQuestCount } : {}),
    ...(questState !== undefined ? { questState } : {}),
    ...(rollup !== undefined ? { rollup } : {}),
    readyNodes,
    activeNodes,
  };
}

function parseMapProjection(mapJson: unknown): MapProjection | undefined {
  const obj = asObj(mapJson);
  if (!obj || obj.ok !== true) return undefined;
  const mapObj = asObj(obj.map);
  const slug = asStr(mapObj?.id) ?? asStr(obj.map);
  const status = asStr(mapObj?.status) ?? asStr(obj.status) ?? "active";
  if (!slug || status === "landed" || status === "canceled") return undefined;
  const wave = asNum(obj.wave) ?? asNum(mapObj?.wave);
  return wave !== undefined ? { slug, wave, status } : { slug, status };
}

function parseRedInkProjection(redInkJson: unknown): RedInkProjection | undefined {
  const obj = asObj(redInkJson);
  if (!obj || obj.ok !== true) return undefined;
  if (obj.finished === true || obj.canceled === true) return undefined;
  const target = asStr(obj.target_slug);
  const slice = asStr(obj.current_slice);
  const state = asStr(obj.breaker_state);
  if (!target || !slice || !state) return undefined;
  const turns = asNum(obj.turns_in_slice) ?? 0;
  return { target, slice, turns, state };
}

export function parseFsmVerdicts(
  matchedDesk: DeskEntry | ResolvedQuestDesk | null,
  questJson: unknown,
  mapJson: unknown,
  redInkJson: unknown,
): FsmSnapshot {
  const quest = parseQuestProjection(matchedDesk, questJson);
  const map = parseMapProjection(mapJson);
  const redInk = parseRedInkProjection(redInkJson);
  return {
    ...(quest ? { quest } : {}),
    ...(map ? { map } : {}),
    ...(redInk ? { redInk } : {}),
  };
}

export function parseStatuslineSnapshot(
  raw: unknown,
  canonicalCwd: string,
): { repoRoot: string | null; repoName?: string; snap: FsmSnapshot } {
  const obj = asObj(raw);
  if (!obj || obj.ok !== true || obj.has_backpack === false) {
    return { repoRoot: null, snap: {} };
  }
  const repoRoot = asStr(obj.repo_root);
  if (!repoRoot) return { repoRoot: null, snap: {} };
  const repoName = asStr(obj.repo_name);
  const desks = parseDeskList(obj);
  const resolvedDesk = resolveActiveQuestDesk(canonicalCwd, repoRoot, desks);
  const questJson = resolvedDesk && !resolvedDesk.desk.isDraft ? (obj.quest ?? null) : null;
  const mapJson = obj.map ?? null;
  const redInkJson = obj.red_ink ?? null;
  return {
    repoRoot,
    ...(repoName ? { repoName } : {}),
    snap: parseFsmVerdicts(resolvedDesk, questJson, mapJson, redInkJson),
  };
}

export function isFsmIdle(snap: FsmSnapshot): boolean {
  return !snap.quest && !snap.map && !snap.redInk;
}

export function formatFsmHeader(snap: FsmSnapshot): string | null {
  if (isFsmIdle(snap)) return null;
  const lines: string[] = ["[bp3 live FSM — read-only projection from bp3 CLI]"];
  if (snap.quest) {
    const ready = snap.quest.readyNodes.length > 0 ? snap.quest.readyNodes.join(", ") : "none";
    const edges = snap.quest.activeNodes
      .slice(0, 3)
      .map((n) => `${n.node}(${n.state}: ${n.legalEdges.join("|")})`)
      .join("; ");
    lines.push(`- quest: ${snap.quest.slug} | desk: ${snap.quest.desk} | ready: ${ready}`);
    if (edges) lines.push(`- nodes: ${edges}`);
  }
  if (snap.map) {
    const wavePart = snap.map.wave !== undefined ? ` wave ${snap.map.wave}` : "";
    lines.push(`- map: ${snap.map.slug} (${snap.map.status}${wavePart})`);
  }
  if (snap.redInk) {
    lines.push(`- red-ink: ${snap.redInk.target} slice=${snap.redInk.slice} state=${snap.redInk.state} turns=${snap.redInk.turns}`);
  }
  return lines.join("\n");
}

export interface RetryTracker {
  readonly cmdHead: string;
  readonly count: number;
}

export function cmdHeadOf(command: string): string {
  const trimmed = command.trim();
  if (!trimmed) return "";
  const parts = trimmed.split(/\s+/);
  return parts.slice(0, 2).join(" ");
}

export function updateRetryTracker(
  prev: RetryTracker | null,
  command: string,
  isError: boolean,
): RetryTracker | null {
  if (!isError) return null;
  const head = cmdHeadOf(command);
  if (!head) return null;
  if (prev && prev.cmdHead === head) {
    return { cmdHead: head, count: prev.count + 1 };
  }
  return { cmdHead: head, count: 1 };
}

export function formatRetryNudge(tracker: RetryTracker | null, threshold = 3): string | null {
  if (!tracker || tracker.count < threshold) return null;
  return `[bp3 mini-warden] retry_loop: "${tracker.cmdHead}" failed ${tracker.count}x in a row — stop retrying blindly and inspect the root cause.`;
}

export function isNodeFinOutput(resultText: string): boolean {
  return resultText.includes('"fin":"node_fin"') || resultText.includes('"fin": "node_fin"');
}

export function isBlueprintPath(canonicalTarget: string): boolean {
  return /(?:^|\/)docs\/(?:quests|maps)\/[^/]+\/(?:quest|map)\.json$/.test(canonicalTarget);
}

function extractBlueprintStatus(
  raw: string,
): { ok: true; status: unknown } | { ok: false; error: string } {
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch (err) {
    if (err instanceof SyntaxError) return { ok: false, error: err.message };
    throw err;
  }
  const obj = asObj(parsed);
  if (!obj) return { ok: false, error: "root value must be a JSON object" };
  return { ok: true, status: Object.prototype.hasOwnProperty.call(obj, "status") ? obj.status : undefined };
}

export function checkToolCallGuard(snap: FsmSnapshot, input: GuardInput): GuardBlock | null {
  if (input.toolName !== "edit" && input.toolName !== "write") return null;

  if (snap.quest?.desk && snap.quest.boundToCwd) {
    const inDesk = isInsideDir(input.canonicalTarget, snap.quest.desk);
    const inRepo = isInsideDir(input.canonicalTarget, input.canonicalRepoRoot);
    if (!inDesk && inRepo) {
      return {
        block: true,
        reason: `Active quest desk is ${snap.quest.desk}; refusing ${input.toolName} on main checkout path ${input.canonicalTarget}.`,
      };
    }
    if (!inDesk) {
      return {
        block: true,
        reason: `Active quest desk is ${snap.quest.desk}; refusing ${input.toolName} outside desk at ${input.canonicalTarget}.`,
      };
    }
  }

  if (isBlueprintPath(input.canonicalTarget) && input.prevContent !== undefined && input.nextContent !== undefined) {
    const prev = extractBlueprintStatus(input.prevContent);
    const next = extractBlueprintStatus(input.nextContent);
    if (prev.ok) {
      if (!next.ok) {
        return {
          block: true,
          reason: `Blueprint ${input.canonicalTarget} incoming content is not valid JSON (${next.error}); fix JSON syntax before writing.`,
        };
      }
      const initialProposed = prev.status === undefined && next.status === "proposed";
      if (!initialProposed && prev.status !== next.status) {
        return {
          block: true,
          reason: `Blueprint ${input.canonicalTarget} status is immutable during execution (${String(prev.status)} -> ${String(next.status)}; only bp3 release stamps landed).`,
        };
      }
    }
  }

  return null;
}
