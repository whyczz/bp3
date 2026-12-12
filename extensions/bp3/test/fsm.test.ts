import { describe, it } from "node:test";
import assert from "node:assert/strict";
import * as fs from "node:fs";
import * as path from "node:path";
import {
  checkToolCallGuard,
  formatFsmHeader,
  formatRetryNudge,
  isNodeFinOutput,
  updateRetryTracker,
  isFsmIdle,
  parseDeskList,
  parseFsmVerdicts,
  resolveActiveQuestDesk,
  resolveDeskForCwd,
  type DeskEntry,
  type FsmSnapshot,
} from "../fsm.ts";
import { formatBp3Report, renderStatusline } from "../statusline.ts";
import { emitHookEvent, type PiHookPayload } from "../hooks.ts";

const pkgPath = path.resolve(import.meta.dirname, "..", "package.json");

describe("extensions/bp3 package manifest", () => {
  it("declares pi.extensions entrypoint and zero runtime npm dependencies", () => {
    const pkg = JSON.parse(fs.readFileSync(pkgPath, "utf8"));
    assert.deepEqual(pkg.pi?.extensions, ["./index.ts", "./subagent.ts", "./goal.ts"]);
    assert.equal(pkg.dependencies, undefined);
    assert.equal(pkg.devDependencies, undefined);
  });
});

describe("fsm.ts cwd-to-desk resolution", () => {
  const desks: DeskEntry[] = parseDeskList({
    ok: true,
    worktrees: [
      { run_id: "quest-q1", quest: "q1", path: "/tmp/desks/quests/q1", ref: "quest/q1", node: "(quest)" },
      { run_id: "quest-q2", quest: "q2", path: "/tmp/desks/quests/q2", ref: "quest/q2", node: "(quest)" },
      { run_id: "draft-d1", quest: "d1", path: "/tmp/desks/drafts/d1", ref: "draft/d1", node: "(draft)" },
    ],
  });

  it("matches exact quest desk and nested subpaths", () => {
    assert.equal(resolveDeskForCwd("/tmp/desks/quests/q1", desks)?.quest, "q1");
    assert.equal(resolveDeskForCwd("/tmp/desks/quests/q2/src/quest", desks)?.quest, "q2");
  });

  it("identifies draft desks without treating them as quest desks", () => {
    const d = resolveDeskForCwd("/tmp/desks/drafts/d1", desks);
    assert.equal(d?.isDraft, true);
    const snap = parseFsmVerdicts(d, { ok: true, quest: "q1", ready: ["n1"], nodes: [] }, null, null);
    assert.equal(snap.quest, undefined);
  });

  it("returns null on unmatched main checkout even when multiple quests are active", () => {
    assert.equal(resolveDeskForCwd("/Users/dev/bp3", desks), null);
    const snap = parseFsmVerdicts(null, { ok: true, quest: "q1", ready: ["n1"], nodes: [] }, null, null);
    assert.equal(isFsmIdle(snap), true);
  });

  it("resolveActiveQuestDesk falls back to active non-draft quest on main checkout and renders statusline", () => {
    const singleQuestDesks = desks.filter((d) => d.quest === "q1" || d.isDraft);
    const resolved = resolveActiveQuestDesk("/Users/dev/bp3/src", "/Users/dev/bp3", singleQuestDesks);
    assert.ok(resolved);
    assert.equal(resolved.desk.quest, "q1");
    assert.equal(resolved.boundToCwd, false);
    assert.equal(resolved.activeQuestCount, 1);

    const snap = parseFsmVerdicts(
      resolved,
      {
        ok: true,
        quest: "q1",
        ready: ["n1"],
        nodes: [{ node: "n1", state: "todo", legal_edges: ["handoff"] }],
      },
      null,
      null,
    );
    assert.equal(snap.quest?.boundToCwd, false);
    assert.equal(snap.quest?.activeQuestCount, 1);
    assert.equal(renderStatusline(snap, "bp3"), "bp3(bp3): q1 [n1:todo]");
  });

  it("resolveActiveQuestDesk appends (+N) suffix when multiple non-draft quests are active", () => {
    const resolved = resolveActiveQuestDesk("/Users/dev/bp3", "/Users/dev/bp3", desks);
    assert.ok(resolved);
    assert.equal(resolved.desk.quest, "q1");
    assert.equal(resolved.boundToCwd, false);
    assert.equal(resolved.activeQuestCount, 2);

    const snap = parseFsmVerdicts(
      resolved,
      {
        ok: true,
        quest: "q1",
        ready: ["n1"],
        nodes: [{ node: "n1", state: "todo", legal_edges: ["handoff"] }],
      },
      null,
      null,
    );
    assert.equal(renderStatusline(snap, "bp3"), "bp3(bp3): q1 [n1:todo] (+1)");
    assert.ok(formatBp3Report(snap).includes("q1 (+1)"));

    // Exact desk match binds to cwd and omits (+N)
    const bound = resolveActiveQuestDesk("/tmp/desks/quests/q2/src", "/Users/dev/bp3", desks);
    assert.ok(bound);
    assert.equal(bound.desk.quest, "q2");
    assert.equal(bound.boundToCwd, true);
    assert.equal(bound.activeQuestCount, undefined);
  });

  it("resolveActiveQuestDesk stays idle on draft-only desks, inside a draft desk, or outside repo root", () => {
    const draftOnly = desks.filter((d) => d.isDraft);
    assert.equal(resolveActiveQuestDesk("/Users/dev/bp3", "/Users/dev/bp3", draftOnly), null);
    assert.equal(resolveActiveQuestDesk("/tmp/desks/drafts/d1", "/Users/dev/bp3", desks), null);
    assert.equal(resolveActiveQuestDesk("/Users/dev/other-repo", "/Users/dev/bp3", desks), null);

    const idleSnap = parseFsmVerdicts(null, null, null, null);
    assert.equal(renderStatusline(idleSnap, "bp3"), "bp3(bp3): idle");
  });
});

describe("fsm.ts orthogonal projections & header", () => {
  const desk: DeskEntry = {
    runId: "quest-q1",
    quest: "2026-12-11-demo",
    path: "/tmp/desks/quests/2026-12-11-demo",
    ref: "quest/2026-12-11-demo",
    isDraft: false,
  };

  it("projects quest + map + redInk simultaneously without exclusive mode conflation", () => {
    const snap = parseFsmVerdicts(
      desk,
      {
        ok: true,
        quest: "2026-12-11-demo",
        ready: ["n1"],
        nodes: [{ node: "n1", state: "todo", legal_edges: ["handoff", "block"] }],
      },
      { ok: true, map: { id: "pi-native", status: "active" }, wave: 1 },
      {
        ok: true,
        target_kind: "map",
        target_slug: "pi-native",
        current_slice: "design",
        turns_in_slice: 2,
        breaker_state: "ok",
        finished: false,
        canceled: false,
      },
    );
    assert.equal(isFsmIdle(snap), false);
    assert.equal(snap.quest?.slug, "2026-12-11-demo");
    assert.equal(snap.map?.slug, "pi-native");
    assert.equal(snap.map?.wave, 1);
    assert.equal(snap.redInk?.target, "pi-native");
    assert.equal(snap.redInk?.slice, "design");
    assert.equal(snap.redInk?.turns, 2);
    assert.equal(snap.redInk?.state, "ok");

    const hdr = formatFsmHeader(snap);
    assert.ok(hdr && hdr.includes("2026-12-11-demo") && hdr.includes("pi-native") && hdr.includes("slice=design"));
  });

  it("derives idle when verdicts are absent, finished, or canceled", () => {
    const finishedSnap = parseFsmVerdicts(
      null,
      null,
      { ok: true, map: { id: "m1", status: "landed" } },
      {
        ok: true,
        target_slug: "m1",
        current_slice: "plan",
        turns_in_slice: 1,
        breaker_state: "ok",
        finished: true,
        canceled: false,
      },
    );
    assert.equal(isFsmIdle(finishedSnap), true);
    assert.equal(formatFsmHeader(finishedSnap), null);
    assert.equal(renderStatusline(finishedSnap), undefined);
    assert.equal(renderStatusline(finishedSnap, "bp3"), "bp3(bp3): idle");
    assert.ok(formatBp3Report(finishedSnap).includes("idle"));

    const canceledSnap = parseFsmVerdicts(
      null,
      null,
      null,
      {
        ok: true,
        target_slug: "m1",
        current_slice: "shape",
        turns_in_slice: 3,
        breaker_state: "paused",
        finished: false,
        canceled: true,
      },
    );
    assert.equal(isFsmIdle(canceledSnap), true);
  });
});

describe("fsm.ts checkToolCallGuard", () => {
  const snap: FsmSnapshot = {
    quest: {
      slug: "q1",
      desk: "/tmp/desks/quests/q1",
      boundToCwd: true,
      readyNodes: ["n1"],
      activeNodes: [{ node: "n1", state: "todo", legalEdges: ["handoff"] }],
    },
  };

  it("allows edit/write inside active quest desk and allows read/bash anywhere", () => {
    assert.equal(
      checkToolCallGuard(snap, {
        toolName: "edit",
        canonicalTarget: "/tmp/desks/quests/q1/src/a.ml",
        canonicalRepoRoot: "/Users/dev/bp3",
      }),
      null,
    );
    assert.equal(
      checkToolCallGuard(snap, {
        toolName: "read",
        canonicalTarget: "/Users/dev/bp3/src/a.ml",
        canonicalRepoRoot: "/Users/dev/bp3",
      }),
      null,
    );
  });

  it("blocks edits targeting main checkout or escaping desk (traversal/symlink resolved by shell)", () => {
    const mainBlock = checkToolCallGuard(snap, {
      toolName: "write",
      canonicalTarget: "/Users/dev/bp3/src/a.ml",
      canonicalRepoRoot: "/Users/dev/bp3",
    });
    assert.equal(mainBlock?.block, true);
    assert.ok(mainBlock?.reason.includes("/tmp/desks/quests/q1"));

    const escapeBlock = checkToolCallGuard(snap, {
      toolName: "edit",
      canonicalTarget: "/tmp/desks/quests/other/src/a.ml",
      canonicalRepoRoot: "/Users/dev/bp3",
    });
    assert.equal(escapeBlock?.block, true);
  });

  it("allows main-checkout writes when boundToCwd is false (display-only fallback) while keeping blueprint status guard", () => {
    const unboundSnap: FsmSnapshot = {
      quest: {
        slug: "q1",
        desk: "/tmp/desks/quests/q1",
        boundToCwd: false,
        activeQuestCount: 1,
        readyNodes: ["n1"],
        activeNodes: [{ node: "n1", state: "todo", legalEdges: ["handoff"] }],
      },
    };
    assert.equal(
      checkToolCallGuard(unboundSnap, {
        toolName: "write",
        canonicalTarget: "/Users/dev/bp3/src/a.ml",
        canonicalRepoRoot: "/Users/dev/bp3",
      }),
      null,
    );
    assert.equal(
      checkToolCallGuard(unboundSnap, {
        toolName: "edit",
        canonicalTarget: "/Users/dev/bp3/docs/quests/q1/quest.json",
        canonicalRepoRoot: "/Users/dev/bp3",
        prevContent: JSON.stringify({ version: 1, quest: "q1", status: "proposed" }),
        nextContent: JSON.stringify({ version: 1, quest: "q1", status: "active" }),
      })?.block,
      true,
    );
  });

  it("blocks quest.json/map.json status mutation, deletion, or whole-file replacement", () => {
    const qPath = "/tmp/desks/quests/q1/docs/quests/q1/quest.json";
    const prev = JSON.stringify({ version: 1, quest: "q1", status: "proposed" });

    // Unchanged status -> allowed
    assert.equal(
      checkToolCallGuard(snap, {
        toolName: "edit",
        canonicalTarget: qPath,
        canonicalRepoRoot: "/Users/dev/bp3",
        prevContent: prev,
        nextContent: JSON.stringify({ version: 1, quest: "q1", status: "proposed", tldr: "updated" }),
      }),
      null,
    );

    // Status changed proposed -> active -> blocked
    const mutated = checkToolCallGuard(snap, {
      toolName: "edit",
      canonicalTarget: qPath,
      canonicalRepoRoot: "/Users/dev/bp3",
      prevContent: prev,
      nextContent: JSON.stringify({ version: 1, quest: "q1", status: "active" }),
    });
    assert.equal(mutated?.block, true);

    // Full-file write keeping status: "proposed" -> allowed (Ticket #56)
    assert.equal(
      checkToolCallGuard(snap, {
        toolName: "write",
        canonicalTarget: qPath,
        canonicalRepoRoot: "/Users/dev/bp3",
        prevContent: prev,
        nextContent: JSON.stringify({ version: 1, quest: "q1", status: "proposed", chapters: {} }),
      }),
      null,
    );

    // Full-file write adding initial status: "proposed" when previously absent -> allowed (Ticket #56)
    assert.equal(
      checkToolCallGuard(snap, {
        toolName: "write",
        canonicalTarget: qPath,
        canonicalRepoRoot: "/Users/dev/bp3",
        prevContent: JSON.stringify({ version: 1, quest: "q1" }),
        nextContent: JSON.stringify({ version: 1, quest: "q1", status: "proposed" }),
      }),
      null,
    );

    // Malformed JSON write -> blocked with honest JSON syntax error (not false status-immutability error)
    const badJson = checkToolCallGuard(snap, {
      toolName: "write",
      canonicalTarget: qPath,
      canonicalRepoRoot: "/Users/dev/bp3",
      prevContent: prev,
      nextContent: "{ invalid json",
    });
    assert.equal(badJson?.block, true);
    assert.ok(badJson?.reason.includes("not valid JSON"));

    // Status deleted -> blocked
    const deleted = checkToolCallGuard(snap, {
      toolName: "write",
      canonicalTarget: qPath,
      canonicalRepoRoot: "/Users/dev/bp3",
      prevContent: prev,
      nextContent: JSON.stringify({ version: 1, quest: "q1" }),
    });
    assert.equal(deleted?.block, true);
    assert.ok(deleted?.reason.includes("status is immutable"));
  });
});

describe("statusline.ts & hooks.ts", () => {
  it("renders compact footer and detailed /bp3 report", () => {
    const snap: FsmSnapshot = {
      quest: {
        slug: "q1",
        desk: "/tmp/desks/quests/q1",
        boundToCwd: true,
        readyNodes: ["n1"],
        activeNodes: [{ node: "n1", state: "todo", legalEdges: ["handoff"] }],
      },
      map: { slug: "pi-native", wave: 1, status: "active" },
    };
    assert.equal(renderStatusline(snap), "bp3: q1 [n1:todo] | map:pi-native w1");
    assert.equal(renderStatusline(snap, "predictor"), "bp3(predictor): q1 [n1:todo] | map:pi-native w1");
    const rep = formatBp3Report(snap);
    assert.ok(rep.includes("/tmp/desks/quests/q1") && rep.includes("handoff"));
  });

  it("emitHookEvent sends JSON payload and swallows executor errors (fail-open)", async () => {
    let seen = "";
    const payload: PiHookPayload = {
      harness: "pi",
      event: "tool_execution_end",
      session_id: "s1",
      cwd: "/tmp",
      tool_name: "bash",
      tool_input: { command: "git status" },
      tool_error: false,
    };
    await emitHookEvent(payload, async (json) => { seen = json; });
    assert.equal(JSON.parse(seen).harness, "pi");
    assert.equal(JSON.parse(seen).tool_error, false);

    // Throwing executor must never reject
    await assert.doesNotReject(() =>
      emitHookEvent(payload, async () => { throw new Error("bp3 missing"); }),
    );
  });
});

import * as os from "node:os";
import { runAskQuestion, type AskUi } from "../ask.ts";
import bp3Extension, { applyFsmSection, canonicalizePath, computeNextBlueprintContent } from "../index.ts";

describe("ask.ts runAskQuestion", () => {
  const noopUi: AskUi = {
    select: async () => undefined,
    input: async () => undefined,
  };

  it("returns headless immediately when hasUI is false without invoking UI", async () => {
    let called = false;
    const ui: AskUi = {
      select: async () => { called = true; return "A"; },
      input: async () => { called = true; return "x"; },
    };
    const res = await runAskQuestion({ prompt: "Pick one", options: [{ label: "A" }] }, ui, false);
    assert.deepEqual(res, { answered: false, reason: "headless" });
    assert.equal(called, false);
  });

  it("maps displayed option with description back to its clean label", async () => {
    const ui: AskUi = {
      select: async (_title, choices) => choices[1],
      input: async () => undefined,
    };
    const res = await runAskQuestion(
      {
        prompt: "Lane?",
        options: [
          { label: "micro", description: "tiny" },
          { label: "standard", description: "normal" },
        ],
      },
      ui,
      true,
    );
    assert.deepEqual(res, { answered: true, selection: "standard" });
  });

  it("supports freeform Other selection and canceled picker cleanly", async () => {
    const freeUi: AskUi = {
      select: async (_t, choices) => choices[choices.length - 1],
      input: async () => "  custom answer  ",
    };
    assert.deepEqual(
      await runAskQuestion({ prompt: "Next?", options: [{ label: "A" }] }, freeUi, true),
      { answered: true, selection: "custom answer", freeform: "custom answer" },
    );
    assert.deepEqual(
      await runAskQuestion({ prompt: "Next?", options: [{ label: "A" }] }, noopUi, true),
      { answered: false, reason: "canceled" },
    );
  });
});

describe("index.ts path canonicalization & blueprint edit projection", () => {
  it("resolves .. traversal and symlink escapes against real filesystem paths", () => {
    const tmp = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "bp3-ext-")));
    try {
      const deskDir = path.join(tmp, "desk");
      const outsideDir = path.join(tmp, "outside");
      fs.mkdirSync(deskDir, { recursive: true });
      fs.mkdirSync(outsideDir, { recursive: true });
      fs.symlinkSync(outsideDir, path.join(deskDir, "escape"));

      const viaTraversal = canonicalizePath("../outside/file.ts", deskDir);
      assert.equal(viaTraversal, path.join(outsideDir, "file.ts"));

      const viaSymlink = canonicalizePath("escape/new.ts", deskDir);
      assert.equal(viaSymlink, path.join(outsideDir, "new.ts"));

      const snap: FsmSnapshot = {
        quest: { slug: "q1", desk: deskDir, boundToCwd: true, readyNodes: [], activeNodes: [] },
      };
      assert.equal(
        checkToolCallGuard(snap, {
          toolName: "write",
          canonicalTarget: viaSymlink,
          canonicalRepoRoot: outsideDir,
        })?.block,
        true,
      );
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });

  it("computes next blueprint content for both write and edit tools", () => {
    const prev = '{"status":"proposed","tldr":"old"}';
    assert.equal(
      computeNextBlueprintContent("edit", { edits: [{ oldText: '"proposed"', newText: '"active"' }] }, prev),
      '{"status":"active","tldr":"old"}',
    );
    assert.equal(
      computeNextBlueprintContent("write", { content: '{"tldr":"no-status"}' }, prev),
      '{"tldr":"no-status"}',
    );
  });

  it("registers ask_question tool, /bp3 command, and 4 lifecycle hooks cleanly", () => {
    const events: string[] = [];
    const commands: string[] = [];
    const tools: string[] = [];
    const fakePi = {
      on: (name: string) => { events.push(name); },
      registerCommand: (name: string) => { commands.push(name); },
      registerTool: (def: { name: string }) => { tools.push(def.name); },
    };
    bp3Extension(fakePi as unknown as Parameters<typeof bp3Extension>[0]);
    assert.deepEqual(events, ["session_start", "before_agent_start", "tool_call", "tool_execution_end"]);
    assert.deepEqual(commands, ["bp3"]);
    assert.deepEqual(tools, ["ask_question"]);
  });

  it("injects bp3-fsm into Pi Record<string, string> sections while preserving other keys", () => {
    const sections: Record<string, string> = { existing: "keep-me" };
    applyFsmSection({ map: { slug: "pi-native", wave: 1, status: "active" } }, sections);
    assert.equal(sections.existing, "keep-me");
    assert.ok(sections["bp3-fsm"]?.includes("pi-native"));

    applyFsmSection({}, sections);
    assert.equal(sections.existing, "keep-me");
    assert.equal(sections["bp3-fsm"], undefined);
  });

  it("emits Live Mini-Warden retry_loop nudge after 3 consecutive failures and detects node_fin", () => {
    let t = updateRetryTracker(null, "dune test", true);
    t = updateRetryTracker(t, "dune test", true);
    assert.equal(formatRetryNudge(t), null);
    t = updateRetryTracker(t, "dune test", true);
    const nudge = formatRetryNudge(t);
    assert.ok(nudge && nudge.includes("retry_loop") && nudge.includes("dune test"));

    const sections: Record<string, string> = {};
    applyFsmSection({}, sections, t);
    assert.ok(sections["bp3-fsm"]?.includes("mini-warden"));

    assert.equal(updateRetryTracker(t, "dune test", false), null);
    assert.equal(isNodeFinOutput('{"ok":true,"fin":"node_fin"}'), true);
    assert.equal(isNodeFinOutput('{"ok":true,"state":"handed_off"}'), false);
  });
});
