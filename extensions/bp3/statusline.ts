// Pure Backpack 3 (bp3) TUI footer statusline and /bp3 report formatters.
import {
  isFsmIdle,
  isTerminalQuest,
  type FsmSnapshot,
  type QuestNodeProjection,
  type QuestProjection,
} from "./fsm.ts";

export interface QuestActivity {
  readonly emoji?: string;
  readonly focusNode?: QuestNodeProjection;
}

export interface StatuslineOptions {
  readonly busy?: boolean;
  readonly awaitingInput?: boolean;
  readonly maxWidth?: number;
}

const GRAPHEME_SEGMENTER = new Intl.Segmenter("en", { granularity: "grapheme" });
const WIDE_GRAPHEME_RE = /\p{Extended_Pictographic}|\p{Regional_Indicator}|\u20E3/u;

function graphemeWidth(segment: string): number {
  return WIDE_GRAPHEME_RE.test(segment) ? 2 : 1;
}

export function displayWidth(text: string): number {
  let width = 0;
  for (const { segment } of GRAPHEME_SEGMENTER.segment(text)) {
    width += graphemeWidth(segment);
  }
  return width;
}

export function truncateGraphemes(text: string, maxWidth: number): string {
  const budget = Math.floor(maxWidth);
  if (budget <= 0) return "";
  if (displayWidth(text) <= budget) return text;
  const limit = budget - 1;
  let out = "";
  let width = 0;
  for (const { segment } of GRAPHEME_SEGMENTER.segment(text)) {
    const w = graphemeWidth(segment);
    if (width + w > limit) break;
    out += segment;
    width += w;
  }
  return `${out}…`;
}

function defaultFocus(quest: QuestProjection): QuestNodeProjection | undefined {
  return (
    quest.activeNodes.find((n) => n.state === "handed_off") ??
    quest.activeNodes.find((n) => quest.readyNodes.includes(n.node)) ??
    quest.activeNodes[0]
  );
}

function isHumanKind(kind: string | undefined): boolean {
  return kind === "human-gate" || kind === "human-actor";
}

export function classifyQuestActivity(
  quest: QuestProjection,
  opts: StatuslineOptions = {},
): QuestActivity {
  if (isTerminalQuest(quest)) return {};
  if (quest.activeNodes.length === 0 && quest.rollup === "landed") {
    return { emoji: "✅" };
  }
  const blocked = quest.activeNodes.find((n) => n.state === "blocked");
  if (blocked) {
    return { emoji: "🛑", focusNode: blocked };
  }
  const readyHuman = quest.activeNodes.find(
    (n) => n.state === "todo" && quest.readyNodes.includes(n.node) && isHumanKind(n.kind),
  );
  if (opts.awaitingInput === true || readyHuman) {
    const focusNode = readyHuman ?? defaultFocus(quest);
    return focusNode ? { emoji: "🟡", focusNode } : { emoji: "🟡" };
  }
  const grading = quest.activeNodes.find((n) => n.state === "handed_off");
  if (grading) {
    return { emoji: "🔍", focusNode: grading };
  }
  const fixing = quest.activeNodes.find(
    (n) =>
      n.state === "todo" &&
      quest.readyNodes.includes(n.node) &&
      n.cycle !== undefined &&
      n.cycle > 1,
  );
  if (fixing) {
    return { emoji: "🔧", focusNode: fixing };
  }
  if (opts.busy === true) {
    const working = quest.activeNodes.find(
      (n) =>
        n.state === "approved" ||
        (n.state === "todo" && quest.readyNodes.includes(n.node) && !isHumanKind(n.kind)),
    );
    if (working) {
      return { emoji: "⏳", focusNode: working };
    }
  }
  const focusNode = defaultFocus(quest);
  return focusNode ? { focusNode } : {};
}

interface QuestDisplayParts {
  readonly emoji?: string;
  readonly slug: string;
  readonly tag: string;
  readonly more: string;
}

interface ExtraDisplayParts {
  readonly map?: string;
  readonly redInk?: string;
}

function stripDatePrefix(slug: string): string {
  return slug.replace(/^\d{4}-\d{2}-\d{2}-(?=.+)/, "");
}

function formatQuestPart(emoji: string | undefined, slug: string, tag?: string, more?: string): string {
  const head = emoji ? `${emoji} ${slug}` : slug;
  return `${head}${tag ? ` ${tag}` : ""}${more ?? ""}`;
}

function joinParts(prefix: string, parts: readonly string[]): string {
  return `${prefix} ${parts.join(" | ")}`;
}

function compactStatusline(
  prefix: string,
  quest: QuestDisplayParts | undefined,
  extras: ExtraDisplayParts,
  maxWidth: number,
): string {
  const shortPrefix = "bp3:";
  const allExtras = [extras.map, extras.redInk].filter((x): x is string => x !== undefined);
  const candidates: string[] = [];

  if (quest) {
    const shortSlug = stripDatePrefix(quest.slug);
    candidates.push(joinParts(prefix, [formatQuestPart(quest.emoji, quest.slug, quest.tag, quest.more), ...allExtras]));
    if (shortSlug !== quest.slug) {
      candidates.push(joinParts(prefix, [formatQuestPart(quest.emoji, shortSlug, quest.tag, quest.more), ...allExtras]));
    }
    if (extras.redInk && extras.map) {
      candidates.push(joinParts(prefix, [formatQuestPart(quest.emoji, shortSlug, quest.tag, quest.more), extras.map]));
    }
    if (allExtras.length > 0) {
      candidates.push(joinParts(prefix, [formatQuestPart(quest.emoji, shortSlug, quest.tag, quest.more)]));
    }
    if (quest.more) {
      candidates.push(joinParts(prefix, [formatQuestPart(quest.emoji, shortSlug, quest.tag)]));
    }
    candidates.push(joinParts(prefix, [formatQuestPart(quest.emoji, shortSlug)]));
    if (prefix !== shortPrefix) {
      candidates.push(joinParts(shortPrefix, [formatQuestPart(quest.emoji, shortSlug)]));
    }
  } else {
    candidates.push(joinParts(prefix, allExtras));
    if (extras.redInk && extras.map) {
      candidates.push(joinParts(prefix, [extras.map]));
    }
    if (prefix !== shortPrefix) {
      candidates.push(joinParts(shortPrefix, extras.map ? [extras.map] : allExtras));
    }
  }

  for (const candidate of candidates) {
    if (displayWidth(candidate) <= maxWidth) return candidate;
  }
  return truncateGraphemes(candidates[candidates.length - 1], maxWidth);
}

export function renderStatusline(
  snap: FsmSnapshot,
  repoName?: string,
  opts?: StatuslineOptions,
): string | undefined {
  const prefix = repoName ? `bp3(${repoName}):` : "bp3:";
  const maxWidth =
    opts?.maxWidth !== undefined && Number.isFinite(opts.maxWidth)
      ? Math.max(0, Math.floor(opts.maxWidth))
      : undefined;
  const activeQuest = snap.quest && !isTerminalQuest(snap.quest) ? snap.quest : undefined;

  if (!activeQuest && !snap.map && !snap.redInk) {
    if (!repoName) return undefined;
    const idleFull = `${prefix} idle`;
    if (maxWidth === undefined || displayWidth(idleFull) <= maxWidth) return idleFull;
    const idleShort = "bp3: idle";
    if (displayWidth(idleShort) <= maxWidth) return idleShort;
    return truncateGraphemes(idleShort, maxWidth);
  }

  let questParts: QuestDisplayParts | undefined;
  if (activeQuest) {
    const activity = classifyQuestActivity(activeQuest, opts);
    const tag = activity.focusNode ? `[${activity.focusNode.node}:${activity.focusNode.state}]` : "[fin]";
    const more =
      activeQuest.activeQuestCount !== undefined && activeQuest.activeQuestCount > 1
        ? ` (+${activeQuest.activeQuestCount - 1})`
        : "";
    questParts = {
      emoji: activity.emoji,
      slug: activeQuest.slug,
      tag,
      more,
    };
  }

  const extras: ExtraDisplayParts = {
    ...(snap.map
      ? { map: `map:${snap.map.slug}${snap.map.wave !== undefined ? ` w${snap.map.wave}` : ""}` }
      : {}),
    ...(snap.redInk ? { redInk: `red-ink:${snap.redInk.slice}(${snap.redInk.turns})` } : {}),
  };

  if (maxWidth !== undefined) {
    return compactStatusline(prefix, questParts, extras, maxWidth);
  }

  const parts: string[] = [];
  if (questParts) {
    parts.push(formatQuestPart(questParts.emoji, questParts.slug, questParts.tag, questParts.more));
  }
  if (extras.map) parts.push(extras.map);
  if (extras.redInk) parts.push(extras.redInk);
  return joinParts(prefix, parts);
}

export function formatBp3Report(snap: FsmSnapshot): string {
  if (isFsmIdle(snap)) {
    return "bp3: idle (no active quest desk, map, or red-ink session)";
  }
  const lines: string[] = ["bp3 live status:"];
  if (snap.quest) {
    const more =
      snap.quest.activeQuestCount !== undefined && snap.quest.activeQuestCount > 1
        ? ` (+${snap.quest.activeQuestCount - 1})`
        : "";
    lines.push(`  quest : ${snap.quest.slug}${more}`);
    lines.push(`  desk  : ${snap.quest.desk}`);
    lines.push(`  ready : ${snap.quest.readyNodes.length > 0 ? snap.quest.readyNodes.join(", ") : "(none)"}`);
    for (const n of snap.quest.activeNodes) {
      lines.push(`  node  : ${n.node} [${n.state}] -> ${n.legalEdges.join(", ") || "(terminal)"}`);
    }
  }
  if (snap.map) {
    const w = snap.map.wave !== undefined ? ` (wave ${snap.map.wave})` : "";
    lines.push(`  map   : ${snap.map.slug} [${snap.map.status}]${w}`);
  }
  if (snap.redInk) {
    lines.push(`  red-ink: ${snap.redInk.target} slice=${snap.redInk.slice} state=${snap.redInk.state} turns=${snap.redInk.turns}`);
  }
  return lines.join("\n");
}
