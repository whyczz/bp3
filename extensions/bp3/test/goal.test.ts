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
  it("parses /goal /induct <slug> [--max N] and /induct-human-in-loop wrapper syntax", () => {
    const parsed = parseGoalArgs("/induct 2026-12-11-demo --max 6");
    assert.deepEqual(parsed, {
      action: "start",
      maxRounds: 6,
      spec: {
        kind: "bp3",
        target: "2026-12-11-demo",
        dispatchPrompt: "/induct 2026-12-11-demo",
      },
    });
    const hil = parseGoalArgs("/induct-human-in-loop 2026-12-11-demo");
    assert.deepEqual(hil, {
      action: "start",
      maxRounds: 10,
      spec: {
        kind: "bp3",
        target: "2026-12-11-demo",
        dispatchPrompt: "/induct-human-in-loop 2026-12-11-demo",
      },
    });
    assert.equal(parseGoalArgs("/induct-quest q1").action, "start");
    assert.equal(parseGoalArgs("/induct-map m1").action, "start");
    // Retired *-yolo commands are no longer recognized as bp3 wrappers under alpha lifecycle.
    assert.equal(parseGoalArgs("/induct-yolo q1").action, "error");
    assert.equal(parseGoalArgs("/induct-quest-yolo q1").action, "error");
    assert.equal(parseGoalArgs("/induct-map-yolo m1").action, "error");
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
    assert.equal(parseGoalArgs("/induct q1 --max 0").action, "error");
    assert.equal(parseGoalArgs("/induct q1 --max 1e3").action, "error");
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
      { active: true, round: 3, maxRounds: 3, spec: { kind: "bp3", target: "q1", dispatchPrompt: "/induct q1" } },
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
        spec: { kind: "bp3", target: "pi-native", dispatchPrompt: "/induct pi-native" },
      }),
      "goal 2/10: pi-native",
    );
  });
});

import bp3GoalExtension, { type GoalRuntimeDeps } from "../goal.ts";

describe("goal.ts Pi extension wiring", () => {
  it("dispatches wrapped /induct command and drives agent_before_settle until quest_fin", async () => {
    const handlers = new Map<string, (ev: unknown, ctx: unknown) => unknown>();
    let cmdHandler: ((args: string, ctx: unknown) => Promise<void>) | undefined;
    const sent: Array<{ msg: string; opts: unknown }> = [];
    const statuses: Array<string | undefined> = [];
    const notes: string[] = [];

    const fakePi = {
      on: (name: string, fn: (ev: unknown, ctx: unknown) => unknown) => { handlers.set(name, fn); },
      registerCommand: (name: string, def: { handler: (args: string, ctx: unknown) => Promise<void> }) => {
        if (name === "goal") cmdHandler = def.handler;
      },
      sendUserMessage: (msg: string, opts?: unknown) => { sent.push({ msg, opts }); },
    };

    let pollCount = 0;
    const deps: GoalRuntimeDeps = {
      runBp3Json: () => {
        pollCount++;
        return pollCount === 1
          ? { ok: true, quest: "q1", ready: ["n1"], nodes: [{ node: "n1", kind: "code", state: "todo" }] }
          : { ok: true, quest: "q1", quest_fin: true, nodes: [{ node: "n1", kind: "code", state: "landed" }] };
      },
      runShellCheck: () => ({ exitCode: 0, output: "ok" }),
    };

    const ctx = {
      cwd: "/tmp",
      hasUI: true,
      ui: {
        setStatus: (_k: string, v: string | undefined) => { statuses.push(v); },
        notify: (m: string) => { notes.push(m); },
      },
    };

    bp3GoalExtension(fakePi as unknown as Parameters<typeof bp3GoalExtension>[0], deps);
    assert.ok(cmdHandler);
    assert.ok(handlers.has("agent_before_settle"));
    assert.ok(handlers.has("agent_settled"));
    assert.ok(handlers.has("session_shutdown"));

    await cmdHandler!("/induct q1 --max 5", ctx);
    assert.equal(sent.length, 1);
    assert.equal(sent[0].msg, "/induct q1");
    assert.equal(statuses[statuses.length - 1], "goal 1/5: q1");

    const count = statuses.length;
    for (const aborted of [false, true]) {
      handlers.get("before_agent_start")!({ messageType: "custom", message: { customType: "bp3-review" } }, ctx);
      assert.equal(handlers.get("agent_before_settle")!({ entries: [] }, ctx), undefined);
      handlers.get("agent_settled")!({ aborted }, ctx);
      assert.equal(pollCount, 0);
      assert.equal(statuses.length, count);
    }
    handlers.get("before_agent_start")!({ messageType: "user" }, ctx);
    const cont = handlers.get("agent_before_settle")!({ entries: [] }, ctx) as { continue?: boolean };
    assert.equal(cont?.continue, true);
    assert.equal(statuses[statuses.length - 1], "goal 2/5: q1");

    const done = handlers.get("agent_before_settle")!({ entries: [] }, ctx);
    assert.equal(done, undefined);
    assert.equal(statuses[statuses.length - 1], undefined);
    assert.ok(notes.some((n) => n.includes("quest_fin")));
  });

  it("clears active goal on abort (agent_settled aborted=true) and /goal stop", async () => {
    const handlers = new Map<string, (ev: unknown, ctx: unknown) => unknown>();
    let cmdHandler: ((args: string, ctx: unknown) => Promise<void>) | undefined;
    const statuses: Array<string | undefined> = [];
    const fakePi = {
      on: (name: string, fn: (ev: unknown, ctx: unknown) => unknown) => { handlers.set(name, fn); },
      registerCommand: (_name: string, def: { handler: (args: string, ctx: unknown) => Promise<void> }) => { cmdHandler = def.handler; },
      sendUserMessage: () => {},
    };
    const deps: GoalRuntimeDeps = {
      runBp3Json: () => null,
      runShellCheck: () => ({ exitCode: 1, output: "fail" }),
    };
    const ctx = {
      cwd: "/tmp",
      hasUI: true,
      ui: {
        setStatus: (_k: string, v: string | undefined) => { statuses.push(v); },
        notify: () => {},
      },
    };
    bp3GoalExtension(fakePi as unknown as Parameters<typeof bp3GoalExtension>[0], deps);
    await cmdHandler!('"fix" --check "make check" --max 3', ctx);
    assert.equal(statuses[statuses.length - 1], "goal 1/3: make check");

    handlers.get("agent_settled")!({ aborted: true }, ctx);
    assert.equal(statuses[statuses.length - 1], undefined);
    assert.equal(handlers.get("agent_before_settle")!({ entries: [] }, ctx), undefined);
  });
});
