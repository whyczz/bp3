import { describe, it } from "node:test";
import assert from "node:assert/strict";
import {
  applyRoundLimit,
  evaluateBp3MapWaveVerdict,
  evaluateBp3QuestVerdict,
  evaluateShellCheck,
  formatGoalStatus,
  parseGoalArgs,
} from "../goal.ts";

describe("goal.ts pure parser", () => {
  it("parses /goal /induct-yolo <slug> [--max N] wrapper syntax", () => {
    const parsed = parseGoalArgs("/induct-yolo 2026-12-11-demo --max 6");
    assert.deepEqual(parsed, {
      action: "start",
      maxRounds: 6,
      spec: {
        kind: "bp3",
        target: "2026-12-11-demo",
        dispatchPrompt: "/induct-yolo 2026-12-11-demo",
      },
    });
  });

  it("parses generic --check syntax, stop, and status", () => {
    assert.deepEqual(parseGoalArgs(""), { action: "status" });
    assert.deepEqual(parseGoalArgs("stop"), { action: "stop" });
    const chk = parseGoalArgs('"fix tests" --check "make check" --max 4');
    assert.deepEqual(chk, {
      action: "start",
      maxRounds: 4,
      spec: {
        kind: "check",
        objective: "fix tests",
        command: "make check",
        dispatchPrompt: "fix tests",
      },
    });
    assert.equal(parseGoalArgs("no-check-flag").action, "error");
    assert.equal(parseGoalArgs("/induct-yolo q1 --max 0").action, "error");
    assert.equal(parseGoalArgs("/induct-yolo q1 --max 1e3").action, "error");
  });
});

describe("goal.ts deterministic settlement evaluators", () => {
  it("stops on quest_fin or when only blocked/human-actor nodes remain, continues on ready", () => {
    assert.equal(
      evaluateBp3QuestVerdict({ ok: true, quest: "q1", quest_fin: true, nodes: [] }).action,
      "stop",
    );
    assert.equal(
      evaluateBp3QuestVerdict({
        ok: true,
        quest: "q1",
        ready: ["h1"],
        nodes: [{ node: "h1", kind: "human-actor", state: "todo" }],
      }).action,
      "stop",
    );
    assert.equal(
      evaluateBp3QuestVerdict({
        ok: true,
        quest: "q1",
        ready: [],
        nodes: [{ node: "b1", kind: "code", state: "blocked" }],
      }).action,
      "stop",
    );
    const cont = evaluateBp3QuestVerdict({
      ok: true,
      quest: "q1",
      ready: ["n1"],
      nodes: [{ node: "n1", kind: "code", state: "todo", cycle: 2, legal_edges: ["handoff"] }],
    });
    assert.equal(cont.action, "continue");
    assert.ok(cont.action === "continue" && cont.prompt.includes("n1"));

    const capped = applyRoundLimit(
      { active: true, round: 3, maxRounds: 3, spec: { kind: "bp3", target: "q1", dispatchPrompt: "/induct-yolo q1" } },
      cont,
    );
    assert.equal(capped.action, "stop");
  });

  it("evaluates map wave and shell check verdicts cleanly", () => {
    assert.equal(
      evaluateBp3MapWaveVerdict({ ok: true, map: "m1", wave: 1, launchable: [], in_flight: [] }).action,
      "stop",
    );
    assert.equal(
      evaluateBp3MapWaveVerdict({ ok: true, map: "m1", wave: 1, launchable: [{ slug: "q1" }], in_flight: [] }).action,
      "continue",
    );
    assert.equal(evaluateShellCheck(0, "ok").action, "stop");
    const fail = evaluateShellCheck(1, "assertion failed");
    assert.equal(fail.action, "continue");
    assert.ok(fail.action === "continue" && fail.prompt.includes("assertion failed"));
  });

  it("formats compact footer status", () => {
    assert.equal(formatGoalStatus(null), undefined);
    assert.equal(
      formatGoalStatus({
        active: true,
        round: 2,
        maxRounds: 10,
        spec: { kind: "bp3", target: "pi-native", dispatchPrompt: "/induct-yolo pi-native" },
      }),
      "goal 2/10: pi-native",
    );
  });
});
