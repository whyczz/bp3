// Pure parser & deterministic settlement evaluators for the Pi /goal extension.
// Supports /goal /induct <slug>, /goal /induct-quest <slug>, /goal /induct-map <slug>,
// /goal /induct-human-in-loop <slug>, /goal "<obj>" --check "<cmd>", and /goal stop.
import { execFileSync } from "node:child_process";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

export type GoalSpec =
  | { readonly kind: "bp3"; readonly target: string; readonly dispatchPrompt: string }
  | { readonly kind: "check"; readonly objective: string; readonly command: string; readonly dispatchPrompt: string };

export interface GoalState {
  readonly spec: GoalSpec;
  readonly round: number;
  readonly maxRounds: number;
  readonly active: boolean;
}

export type ParsedGoalCommand =
  | { readonly action: "status" }
  | { readonly action: "stop" }
  | { readonly action: "start"; readonly spec: GoalSpec; readonly maxRounds: number }
  | { readonly action: "error"; readonly message: string };

export type SettleDecision =
  | { readonly action: "stop"; readonly reason: string }
  | { readonly action: "continue"; readonly prompt: string };

const DEFAULT_MAX_ROUNDS = 10;

function tokenizeArgs(raw: string): string[] {
  const tokens: string[] = [];
  let cur = "";
  let quote: "'" | '"' | null = null;
  for (let i = 0; i < raw.length; i++) {
    const ch = raw[i];
    if (quote) {
      if (ch === quote) {
        quote = null;
      } else {
        cur += ch;
      }
    } else if (ch === "'" || ch === '"') {
      quote = ch;
    } else if (/\s/.test(ch)) {
      if (cur.length > 0) {
        tokens.push(cur);
        cur = "";
      }
    } else {
      cur += ch;
    }
  }
  if (cur.length > 0) tokens.push(cur);
  return tokens;
}

export function parseGoalArgs(rawArgs: string): ParsedGoalCommand {
  const trimmed = rawArgs.trim();
  if (trimmed === "") return { action: "status" };
  const tokens = tokenizeArgs(trimmed);
  if (tokens.length === 1 && tokens[0] === "stop") {
    return { action: "stop" };
  }

  let maxRounds = DEFAULT_MAX_ROUNDS;
  let checkCmd: string | undefined;
  const positional: string[] = [];

  for (let i = 0; i < tokens.length; i++) {
    const tok = tokens[i];
    if (tok === "--max") {
      const next = tokens[i + 1];
      if (next === undefined || !/^[1-9]\d*$/.test(next)) {
        return { action: "error", message: "--max requires a positive integer" };
      }
      const parsed = Number(next);
      if (!Number.isSafeInteger(parsed) || parsed < 1) {
        return { action: "error", message: "--max requires a positive integer" };
      }
      maxRounds = parsed;
      i++;
    } else if (tok === "--check") {
      const next = tokens[i + 1];
      if (!next || next.trim() === "") {
        return { action: "error", message: "--check requires a shell command" };
      }
      checkCmd = next.trim();
      i++;
    } else {
      positional.push(tok);
    }
  }

  if (positional.length === 0) {
    return { action: "error", message: 'Usage: /goal /induct <slug> [--max N] | /goal "<objective>" --check "<cmd>" [--max N] | /goal stop' };
  }

  const head = positional[0];
  if (head === "/induct" || head === "/induct-quest" || head === "/induct-map" || head === "/induct-human-in-loop") {
    const target = positional[1];
    if (!target) {
      return { action: "error", message: `${head} requires a quest or map slug` };
    }
    return {
      action: "start",
      maxRounds,
      spec: {
        kind: "bp3",
        target,
        dispatchPrompt: positional.join(" "),
      },
    };
  }

  if (!checkCmd) {
    return { action: "error", message: 'Generic /goal requires --check "<cmd>" (or wrap /induct <slug>)' };
  }

  const objective = positional.join(" ");
  return {
    action: "start",
    maxRounds,
    spec: {
      kind: "check",
      objective,
      command: checkCmd,
      dispatchPrompt: objective,
    },
  };
}

function asObj(v: unknown): Record<string, unknown> | null {
  return v !== null && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : null;
}

export function evaluateBp3QuestVerdict(qJson: unknown): SettleDecision {
  const obj = asObj(qJson);
  if (!obj || obj.ok !== true) {
    return { action: "stop", reason: "bp3 q r verdict unavailable" };
  }
  const nodes = Array.isArray(obj.nodes) ? obj.nodes.map(asObj).filter((n): n is Record<string, unknown> => n !== null) : [];
  const allLanded = nodes.length > 0 && nodes.every((n) => n.state === "landed");
  if (obj.quest_fin === true || allLanded) {
    return { action: "stop", reason: "quest_fin" };
  }

  const actionable = nodes.filter(
    (n) =>
      n.state !== "landed" &&
      n.state !== "blocked" &&
      n.kind !== "human-actor",
  );
  if (actionable.length === 0) {
    return { action: "stop", reason: "only blocked or human-actor nodes remain" };
  }

  const ready = Array.isArray(obj.ready)
    ? obj.ready.filter((x): x is string => typeof x === "string")
    : [];
  const actionableReady = ready.filter((id) =>
    actionable.some((n) => n.node === id),
  );
  const handedOff = actionable.filter((n) => n.state === "handed_off").map((n) => String(n.node));
  if (actionableReady.length === 0 && handedOff.length === 0) {
    return { action: "stop", reason: "no actionable ready or handed_off nodes" };
  }
  const focus = actionableReady.length > 0 ? `ready=[${actionableReady.join(", ")}]` : `handed_off=[${handedOff.join(", ")}]`;
  return {
    action: "continue",
    prompt: `Continue quest ${String(obj.quest ?? "")}: ${focus}. Advance to the next legal edge.`,
  };
}

export function evaluateBp3MapWaveVerdict(mJson: unknown): SettleDecision {
  const obj = asObj(mJson);
  if (!obj || obj.ok !== true) {
    return { action: "stop", reason: "bp3 map wave verdict unavailable" };
  }
  const launchable = Array.isArray(obj.launchable) ? obj.launchable : [];
  const inFlight = Array.isArray(obj.in_flight) ? obj.in_flight : [];
  if (launchable.length === 0 && inFlight.length === 0) {
    return { action: "stop", reason: "map wave has no launchable or in_flight quests" };
  }
  return {
    action: "continue",
    prompt: `Continue map ${String(obj.map ?? "")} wave ${String(obj.wave ?? "")}: ${launchable.length} launchable, ${inFlight.length} in_flight.`,
  };
}

export function evaluateShellCheck(exitCode: number, outputTail: string): SettleDecision {
  if (exitCode === 0) {
    return { action: "stop", reason: "check passed (exit 0)" };
  }
  const clipped = outputTail.trim().slice(-600);
  return {
    action: "continue",
    prompt: `Goal check failed (exit ${exitCode}). Fix the failure and re-verify:\n${clipped}`,
  };
}

export function applyRoundLimit(state: GoalState, decision: SettleDecision): SettleDecision {
  if (!state.active) return { action: "stop", reason: "goal inactive" };
  if (decision.action === "stop") return decision;
  if (state.round >= state.maxRounds) {
    return { action: "stop", reason: `reached max rounds (${state.maxRounds})` };
  }
  return decision;
}

export function formatGoalStatus(state: GoalState | null): string | undefined {
  if (!state || !state.active) return undefined;
  const label = state.spec.kind === "bp3" ? state.spec.target : state.spec.command;
  return `goal ${state.round}/${state.maxRounds}: ${label}`;
}

// ---------- Thin Pi extension shell for /goal ----------

export interface GoalRuntimeDeps {
  readonly runBp3Json: (args: string[], cwd: string) => unknown;
  readonly runShellCheck: (command: string, cwd: string) => { readonly exitCode: number; readonly output: string };
}

function defaultRunBp3Json(args: string[], cwd: string): unknown {
  let out: string;
  try {
    out = execFileSync("bp3", args, {
      cwd,
      encoding: "utf8",
      timeout: 5000,
      stdio: ["ignore", "pipe", "ignore"],
    });
  } catch (err) {
    if (err instanceof Error) return null;
    throw err;
  }
  try {
    return JSON.parse(out);
  } catch (err) {
    if (err instanceof SyntaxError) return null;
    throw err;
  }
}

function defaultRunShellCheck(command: string, cwd: string): { readonly exitCode: number; readonly output: string } {
  try {
    const out = execFileSync("sh", ["-c", command], {
      cwd,
      encoding: "utf8",
      timeout: 60000,
      stdio: ["ignore", "pipe", "pipe"],
    });
    return { exitCode: 0, output: out };
  } catch (err) {
    if (err instanceof Error) {
      const e = err as Error & { status?: number; stdout?: string; stderr?: string };
      const code = typeof e.status === "number" ? e.status : 1;
      const output = [e.stdout ?? "", e.stderr ?? "", e.message].filter(Boolean).join("\n");
      return { exitCode: code, output };
    }
    throw err;
  }
}

export const defaultGoalDeps: GoalRuntimeDeps = {
  runBp3Json: defaultRunBp3Json,
  runShellCheck: defaultRunShellCheck,
};

export function evaluateActiveGoal(state: GoalState, cwd: string, deps: GoalRuntimeDeps): SettleDecision {
  if (state.spec.kind === "check") {
    const res = deps.runShellCheck(state.spec.command, cwd);
    return applyRoundLimit(state, evaluateShellCheck(res.exitCode, res.output));
  }
  const qJson = deps.runBp3Json(["q", "r", state.spec.target, "--format", "json"], cwd);
  const qObj = asObj(qJson);
  if (qObj && qObj.ok === true) {
    return applyRoundLimit(state, evaluateBp3QuestVerdict(qJson));
  }
  const mJson = deps.runBp3Json(["map", "wave", state.spec.target, "--format", "json"], cwd);
  return applyRoundLimit(state, evaluateBp3MapWaveVerdict(mJson));
}

import { REVIEW_TYPE } from "./review.ts";

export default function bp3GoalExtension(
  pi: ExtensionAPI,
  deps: GoalRuntimeDeps = defaultGoalDeps,
): void {
  let state: GoalState | null = null;
  let reviewRun = false;
  pi.on("before_agent_start", event => {
    reviewRun = event.messageType === "custom" && event.message.customType === REVIEW_TYPE;
  });

  const syncFooter = (ctx: { hasUI: boolean; ui: { setStatus(k: string, v: string | undefined): void } }) => {
    if (ctx.hasUI) {
      ctx.ui.setStatus("goal", formatGoalStatus(state));
    }
  };

  pi.registerCommand("goal", {
    description: 'Wrap /induct <slug> or --check "<cmd>" in a deterministic agent_before_settle continuation loop',
    handler: async (args, ctx) => {
      const parsed = parseGoalArgs(typeof args === "string" ? args : "");
      if (parsed.action === "status") {
        const msg = formatGoalStatus(state) ?? "goal: idle";
        if (ctx.hasUI) ctx.ui.notify(msg, "info");
        return;
      }
      if (parsed.action === "stop") {
        state = null;
        syncFooter(ctx);
        if (ctx.hasUI) ctx.ui.notify("goal: stopped", "info");
        return;
      }
      if (parsed.action === "error") {
        if (ctx.hasUI) ctx.ui.notify(parsed.message, "warning");
        return;
      }
      state = {
        spec: parsed.spec,
        round: 1,
        maxRounds: parsed.maxRounds,
        active: true,
      };
      syncFooter(ctx);
      pi.sendUserMessage(parsed.spec.dispatchPrompt, { expandPromptTemplates: true });
    },
  });

  pi.on("agent_before_settle", (event, ctx) => {
    if (reviewRun || !state || !state.active) return;
    const decision = evaluateActiveGoal(state, ctx.cwd, deps);
    if (decision.action === "stop") {
      state = null;
      syncFooter(ctx);
      if (ctx.hasUI) ctx.ui.notify(`goal settled: ${decision.reason}`, "info");
      return;
    }
    state = { ...state, round: state.round + 1 };
    syncFooter(ctx);
    const prevEntries = Array.isArray((event as { entries?: unknown[] }).entries)
      ? ((event as { entries: unknown[] }).entries)
      : [];
    return {
      entries: [
        ...prevEntries,
        {
          type: "custom_message",
          customType: "bp3-goal-continue",
          content: decision.prompt,
          display: true,
        },
      ],
      continue: true,
    };
  });

  pi.on("agent_settled", (event, ctx) => {
    if (reviewRun) {
      reviewRun = false;
      return;
    }
    if ((event as { aborted?: boolean }).aborted && state?.active) {
      state = null;
      syncFooter(ctx);
    }
  });

  pi.on("session_shutdown", () => {
    reviewRun = false;
    state = null;
  });
}
