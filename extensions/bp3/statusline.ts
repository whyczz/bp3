// Pure Backpack 3 (bp3) TUI footer statusline and /bp3 report formatters.
import { isFsmIdle, type FsmSnapshot } from "./fsm.ts";

export function renderStatusline(snap: FsmSnapshot, repoName?: string): string | undefined {
  const prefix = repoName ? `bp3(${repoName}):` : "bp3:";
  if (isFsmIdle(snap)) return repoName ? `${prefix} idle` : undefined;
  const parts: string[] = [];
  if (snap.quest) {
    const focus =
      snap.quest.activeNodes.find((n) => n.state === "handed_off") ??
      snap.quest.activeNodes.find((n) => snap.quest!.readyNodes.includes(n.node)) ??
      snap.quest.activeNodes[0];
    const tag = focus ? `[${focus.node}:${focus.state}]` : "[fin]";
    const more =
      snap.quest.activeQuestCount !== undefined && snap.quest.activeQuestCount > 1
        ? ` (+${snap.quest.activeQuestCount - 1})`
        : "";
    parts.push(`${snap.quest.slug} ${tag}${more}`);
  }
  if (snap.map) {
    const w = snap.map.wave !== undefined ? ` w${snap.map.wave}` : "";
    parts.push(`map:${snap.map.slug}${w}`);
  }
  if (snap.redInk) {
    parts.push(`red-ink:${snap.redInk.slice}(${snap.redInk.turns})`);
  }
  return `${prefix} ${parts.join(" | ")}`;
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
