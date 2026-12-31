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
  parseStatuslineSnapshot,
  resolveActiveQuestDesk,
  resolveDeskForCwd,
  type DeskEntry,
  type FsmSnapshot,
} from "../fsm.ts";
import {
  classifyQuestActivity,
  displayWidth,
  formatBp3Report,
  renderStatusline,
  truncateGraphemes,
} from "../statusline.ts";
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

  it("parseStatuslineSnapshot projects single-call harness statusline JSON for Pi", () => {
    const res = parseStatuslineSnapshot(
      {
        ok: true,
        repo_root: "/Users/dev/bp3",
        repo_name: "bp3",
        has_backpack: true,
        desks: [{ run_id: "quest-q1", quest: "q1", path: "/tmp/desks/quests/q1", ref: "quest/q1", node: "(quest)" }],
        quest: { ok: true, quest: "q1", state: "active", ready: ["n1"], nodes: [{ node: "n1", state: "todo", legal_edges: ["handoff"] }] },
        map: { ok: true, map: { id: "m1", status: "active" }, wave: 2 },
        red_ink: { ok: true, target_slug: "q1", current_slice: "shape", turns_in_slice: 2, breaker_state: "clear", finished: false, canceled: false },
      },
      "/tmp/desks/quests/q1",
    );
    assert.equal(res.repoRoot, "/Users/dev/bp3");
    assert.equal(res.repoName, "bp3");
    assert.equal(res.snap.quest?.slug, "q1");
    assert.equal(res.snap.quest?.boundToCwd, true);
    assert.equal(res.snap.map?.slug, "m1");
    assert.equal(res.snap.map?.wave, 2);
    assert.equal(res.snap.redInk?.turns, 2);
    assert.equal(parseStatuslineSnapshot({ ok: true, repo_root: "/x", has_backpack: false }, "/x").repoRoot, null);
    assert.equal(parseStatuslineSnapshot(null, "/x").repoRoot, null);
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
import bp3Extension, {
  applyFsmSection,
  canonicalizePath,
  computeNextBlueprintContent,
  injectSessionIdCommand,
  installBp3,
  sanitizeSessionId,
} from "../index.ts";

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


// Use the isolated installer output under test/pi-e2e.sh and the same
// lifecycle against the source module under test/pi-ext.sh.
import { execFileSync, spawn } from "node:child_process";
import { once } from "node:events";
import { setTimeout as wait } from "node:timers/promises";
import { pathToFileURL } from "node:url";

function reviewFixture(extension: typeof bp3Extension, cwd: string) {
  const hooks = new Map<string, (event: unknown, ctx: unknown) => unknown>();
  let command: (args: string, ctx: unknown) => Promise<void>;
  const notifications: string[] = [];
  const answers: string[] = [];
  const ctx = {
    cwd, hasUI: true, isIdle: () => true, waitForIdle: async () => {}, hasPendingMessages: () => false,
    ui: {
      setStatus() {},
      select: async () => answers.shift(),
      input: async () => answers.shift(),
      editor: async () => answers.shift(),
      confirm: async () => answers.shift() === "yes",
      notify: (message: string) => notifications.push(message),
    },
  };
  extension({
    on(name: string, callback: (event: unknown, ctx: unknown) => unknown) {
      assert.equal(hooks.has(name), false);
      hooks.set(name, callback);
    },
    registerTool() {},
    registerCommand(name: string, def: { handler: typeof command }) {
      assert.equal(name, "bp3");
      command = def.handler;
    },
  } as unknown as Parameters<typeof bp3Extension>[0]);
  return {
    notifications,
    ctx,
    start: (reason = "startup") => hooks.get("session_start")!({ reason }, ctx),
    stop: (reason = "quit") => hooks.get("session_shutdown")!({ reason }, ctx),
    status: () => command("", ctx),
    async menu(...choices: string[]) {
      answers.push(...choices);
      await command("review", ctx);
      assert.deepEqual(answers, []);
    },
  };
}

describe("Pi review installation and lifecycle", () => {
  const installed = process.env.BP3_PI_EXT_VERIFY_DIR ?? path.resolve(import.meta.dirname, "..");
  const load = async (dir: string) => (await import(pathToFileURL(path.join(dir, "index.ts")).href)).default;

  it("fails to load without the allowlisted review module", async () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "missing-review-"));
    try {
      for (const name of fs.readdirSync(installed)) {
        if (name === "review.ts" || !(name.endsWith(".ts") || name === "package.json")) continue;
        fs.copyFileSync(path.join(installed, name), path.join(dir, name));
      }
      await assert.rejects(load(dir), /Cannot find module .*review\.ts/);
    } finally {
      fs.rmSync(dir, { force: true, recursive: true });
    }
  });

  it("reports an absent editor but propagates unrelated attachment faults", async () => {
    const root = fs.mkdtempSync("/tmp/pi-review-errors-");
    const ui = reviewFixture(await load(installed), root);
    const { ReviewSession } = await import(pathToFileURL(path.join(installed, "review.ts")).href);
    const original = ReviewSession.prototype.bind;
    const bind = () => ui.menu("Attach", path.join(root, "absent"), "1 /document.md", "yes");
    try {
      await ui.start();
      await bind();
      assert.match(ui.notifications.at(-1)!, /Cannot attach/);
      for (const fault of [new RangeError("unexpected"), Object.assign(new Error("broken disk"), { code: "EIO" })]) {
        ReviewSession.prototype.bind = async () => { throw fault; };
        await assert.rejects(bind, (error: unknown) => error === fault);
      }
    } finally {
      ReviewSession.prototype.bind = original;
      await ui.stop();
      fs.rmSync(root, { recursive: true, force: true });
    }
  });

  it("keeps bare status, cancellation and stale dialogs separate from review selection", async () => {
    const dir = fs.mkdtempSync("/tmp/pi-review-menu-");
    const ui = reviewFixture(await load(installed), dir);
    try {
      await ui.start();
      await ui.status();
      assert.equal(ui.notifications.length, 1);
      await ui.menu();
      await ui.menu("Attach");
      const turn = path.join(dir, "turn.excalidraw");
      fs.writeFileSync(turn, "{}");
      await ui.menu("Select private turn", turn, "no");
      assert.equal(ui.notifications.length, 1);
      await ui.menu("Select private turn", turn, "yes");
      await ui.menu("Hand back status");
      assert.ok(ui.notifications.at(-1)?.includes(turn));
      await ui.menu("Detach");
      const before = ui.notifications.length;
      ui.ctx.ui.confirm = async () => { await ui.stop("reload"); await ui.start("reload"); return true; };
      await ui.menu("Select private turn", turn);
      assert.equal(ui.notifications.length, before);
      await ui.menu("Hand back status");
      assert.equal(ui.notifications.at(-1), "No attached review");
    } finally {
      await ui.stop();
      fs.rmSync(dir, { force: true, recursive: true });
    }
  });

  it("attaches, displays and tears down outside a repo across real Pi hook invocations", async () => {
    const root = fs.mkdtempSync("/tmp/pi-review-live-");
    const socket = path.join(root, "nvim.sock");
    const file = path.join(root, "draft.md");
    const db = path.join(root, "no-db.sqlite");
    const prev = process.env.BP3_DB;
    const ext = await load(installed);
    const a = reviewFixture(ext, root);
    const b = reviewFixture(ext, root);
    const args = ["-u", "NONE", "-i", "NONE", "-n", "--headless"];
    const env = { ...process.env, MARGIN_DATA_DIR: path.join(root, "data"),
      MARGIN_CONFIG: path.join(root, "config"), NVIM_LOG_FILE: path.join(root, "log") };
    const bin = (process.env.PATH ?? "").split(path.delimiter).filter(dir => path.isAbsolute(dir))
      .map(dir => path.join(dir, "margin")).find(file => fs.existsSync(file));
    assert.ok(bin);
    const margin = path.dirname(path.dirname(fs.realpathSync(bin)));
    fs.writeFileSync(file, "# Edited\n");
    const proc = spawn("nvim", [...args, "--listen", socket, "--cmd", "set rtp^=" + margin.replace(/ /g, "\\ "),
      file, "-c", "runtime plugin/margin.lua", "-c", "set ft=markdown", "-c", "Margin open", "-c", "echo 'READY'"], { cwd: root, env });
    const closed = once(proc, "close");
    let log = "";
    proc.stderr.on("data", data => { log += data; });
    function write() {
      execFileSync("nvim", [...args, "--server", socket, "--remote-expr", "execute('write')"],
        { timeout: 30_000, cwd: root, env, stdio: "ignore" });
    }
    const attach = ["Attach", socket, "1 " + file, "yes"];
    try {
      process.env.BP3_DB = db;
      const readyDeadline = Date.now() + 60_000;
      while (!log.includes("READY") && proc.exitCode === null && Date.now() < readyDeadline) await wait(25);
      assert.match(log, /READY/);
      await a.start();
      await b.start();
      await a.menu("Attach", socket, "4294967296 " + file, "yes");
      assert.match(a.notifications.at(-1)!, /Cannot attach/);
      await a.menu("Hand back status");
      assert.equal(a.notifications.at(-1), "No attached review");
      await a.menu(...attach);
      assert.match(a.notifications.at(-1)!, /attached to this session/);
      await b.menu(...attach);
      assert.match(b.notifications.at(-1)!, /Cannot attach/);
      for (const reason of ["reload", "resume", "fork", "new", "quit"]) {
        a.notifications.length = 0;
        write();
        for (let i = 0; i < 100 && a.notifications.length === 0; i++) await wait(10);
        assert.deepEqual(a.notifications, ["Review saved"]);
        write(); // pending at shutdown, must not reach either generation
        await a.stop(reason);
        await a.stop(reason);
        assert.deepEqual(a.notifications, ["Review saved"]);
        if (reason === "quit") break;
        await a.start(reason);
        await a.menu(...attach);
        assert.match(a.notifications.at(-1)!, /attached to this session/);
      }
      assert.equal(b.notifications.length, 1);
      await b.menu(...attach);
      assert.match(b.notifications.at(-1)!, /attached to this session/);
      await b.menu("Detach");
      assert.equal(b.notifications.at(-1), "Review detached");
      assert.equal(fs.existsSync(db), false);
    } finally {
      await a.stop();
      await b.stop();
      if (prev === undefined) delete process.env.BP3_DB;
      else process.env.BP3_DB = prev;
      proc.kill("SIGKILL");
      await closed;
      fs.rmSync(root, { force: true, recursive: true });
    }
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

  it("registers ask_question tool, /bp3 command, and lifecycle hooks cleanly", () => {
    const events: string[] = [];
    const commands: string[] = [];
    const tools: string[] = [];
    const fakePi = {
      on: (name: string) => { events.push(name); },
      registerCommand: (name: string) => { commands.push(name); },
      registerTool: (def: { name: string }) => { tools.push(def.name); },
    };
    bp3Extension(fakePi as unknown as Parameters<typeof bp3Extension>[0]);
    assert.deepEqual(events, ["session_start", "session_shutdown", "before_agent_start", "message_end", "agent_settled", "tool_execution_start", "tool_call", "tool_execution_end"]);
    assert.deepEqual(commands, ["bp3"]);
    assert.deepEqual(tools, ["ask_question", "bp3__run", "bp3__read_json"]);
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

  it("injects sanitized PI_SESSION_ID per bash tool_call across concurrent instances without mutating process.env", () => {
    assert.equal(sanitizeSessionId("sess-123_a.b"), "sess-123_a.b");
    assert.equal(sanitizeSessionId("../escape"), undefined);
    assert.equal(sanitizeSessionId("has space"), undefined);
    assert.equal(sanitizeSessionId("bad';echo hi"), undefined);
    assert.equal(injectSessionIdCommand("bp3 q r", "sess-1"), "export PI_SESSION_ID='sess-1'\nbp3 q r");
    assert.equal(
      injectSessionIdCommand("export PI_SESSION_ID='sess-1'\nbp3 q r", "sess-1"),
      "export PI_SESSION_ID='sess-1'\nbp3 q r",
    );
    assert.equal(injectSessionIdCommand("bp3 q r", "../bad"), "bp3 q r");

    const prevEnv = process.env.PI_SESSION_ID;
    delete process.env.PI_SESSION_ID;
    try {
      const makeInst = () => {
        const hooks = new Map<string, (event: unknown, ctx: unknown) => unknown>();
        installBp3({
          on: (name: string, fn: (event: unknown, ctx: unknown) => unknown) => { hooks.set(name, fn); },
          registerCommand: () => {},
          registerTool: () => {},
        } as unknown as Parameters<typeof installBp3>[0]);
        return hooks;
      };
      const hooksA = makeInst();
      const hooksB = makeInst();
      const inputA: Record<string, unknown> = { command: "bp3 q q1 n n1 e handoff --commit abc" };
      const inputB: Record<string, unknown> = { command: "bp3 q q2 n n2 e handoff --commit def" };
      const badInput: Record<string, unknown> = { command: "echo hi" };

      hooksA.get("tool_call")!(
        { type: "tool_call", toolName: "bash", toolCallId: "tc-a", parentToolCallId: "cm-1", input: inputA },
        { cwd: "/tmp", sessionManager: { getSessionId: () => "pi-sess-A" } },
      );
      hooksB.get("tool_call")!(
        { type: "tool_call", toolName: "bash", toolCallId: "tc-b", input: inputB },
        { cwd: "/tmp", sessionManager: { getSessionId: () => "pi-sess-B" } },
      );
      hooksA.get("tool_call")!(
        { type: "tool_call", toolName: "bash", toolCallId: "tc-bad", input: badInput },
        { cwd: "/tmp", sessionManager: { getSessionId: () => "../bad id" } },
      );

      assert.equal(inputA.command, "export PI_SESSION_ID='pi-sess-A'\nbp3 q q1 n n1 e handoff --commit abc");
      assert.equal(inputB.command, "export PI_SESSION_ID='pi-sess-B'\nbp3 q q2 n n2 e handoff --commit def");
      assert.equal(badInput.command, "echo hi");
      assert.equal(process.env.PI_SESSION_ID, undefined);
    } finally {
      if (prevEnv !== undefined) process.env.PI_SESSION_ID = prevEnv;
      else delete process.env.PI_SESSION_ID;
    }
  });
});

function hasLoneSurrogate(text: string): boolean {
  for (let i = 0; i < text.length; i++) {
    const code = text.charCodeAt(i);
    if (code >= 0xd800 && code <= 0xdbff) {
      const next = text.charCodeAt(i + 1);
      if (!(next >= 0xdc00 && next <= 0xdfff)) return true;
      i++;
    } else if (code >= 0xdc00 && code <= 0xdfff) {
      return true;
    }
  }
  return false;
}

describe("statusline.ts verified activity emojis & narrow compaction", () => {
  const desk: DeskEntry = {
    runId: "quest-zellij",
    quest: "zellij-owns-tiling-and-tabs",
    path: "/tmp/desks/quests/zellij-owns-tiling-and-tabs",
    ref: "quest/zellij-owns-tiling-and-tabs",
    isDraft: false,
  };

  it("parses optional questState, rollup, kind, cycle and excludes deleted nodes from activeNodes", () => {
    const snap = parseFsmVerdicts(
      desk,
      {
        ok: true,
        quest: "zellij-owns-tiling-and-tabs",
        state: "proposed",
        rollup: "landed",
        ready: [],
        nodes: [
          { node: "n1", kind: "code", state: "landed", cycle: 1, legal_edges: [] },
          { node: "n2", kind: "code", state: "deleted", cycle: 1, legal_edges: [] },
        ],
      },
      null,
      null,
    );
    assert.ok(snap.quest);
    assert.equal(snap.quest.questState, "proposed");
    assert.equal(snap.quest.rollup, "landed");
    assert.deepEqual(snap.quest.activeNodes, []);
    assert.equal(renderStatusline(snap, "osx-layouts"), "bp3(osx-layouts): ✅ zellij-owns-tiling-and-tabs [fin]");
  });

  it("renders all 6 verified emojis and preserves (+N), map, red-ink, and /bp3 report", () => {
    const baseQuest = {
      slug: "zellij-owns-tiling-and-tabs",
      desk: desk.path,
      boundToCwd: false,
      activeQuestCount: 2,
      questState: "proposed",
      rollup: "active",
      readyNodes: ["node"],
    };

    // ⏳ working (requires busy === true on ready non-human todo or approved)
    const todoSnap: FsmSnapshot = {
      quest: {
        ...baseQuest,
        activeNodes: [{ node: "node", kind: "code", state: "todo", cycle: 1, legalEdges: ["handoff"] }],
      },
      map: { slug: "pi-native", wave: 1, status: "active" },
      redInk: { target: "pi-native", slice: "design", turns: 2, state: "ok" },
    };
    assert.equal(
      renderStatusline(todoSnap, "osx-layouts", { busy: true }),
      "bp3(osx-layouts): ⏳ zellij-owns-tiling-and-tabs [node:todo] (+1) | map:pi-native w1 | red-ink:design(2)",
    );

    // ⏳ working on approved node when busy === true, omitted when idle
    const approvedSnap: FsmSnapshot = {
      quest: {
        ...baseQuest,
        activeQuestCount: 1,
        readyNodes: [],
        activeNodes: [{ node: "node", kind: "code", state: "approved", cycle: 1, legalEdges: ["land"] }],
      },
    };
    assert.equal(
      renderStatusline(approvedSnap, "osx-layouts", { busy: true }),
      "bp3(osx-layouts): ⏳ zellij-owns-tiling-and-tabs [node:approved]",
    );
    assert.equal(
      renderStatusline(approvedSnap, "osx-layouts", { busy: false }),
      "bp3(osx-layouts): zellij-owns-tiling-and-tabs [node:approved]",
    );

    // 🔍 grading (handed_off)
    const gradingSnap: FsmSnapshot = {
      quest: {
        ...baseQuest,
        readyNodes: [],
        activeNodes: [{ node: "node", kind: "code", state: "handed_off", cycle: 1, legalEdges: ["grade"] }],
      },
    };
    assert.equal(
      renderStatusline(gradingSnap, "osx-layouts"),
      "bp3(osx-layouts): 🔍 zellij-owns-tiling-and-tabs [node:handed_off] (+1)",
    );

    // 🔧 fixing (ready todo with cycle > 1, even when idle)
    const fixingSnap: FsmSnapshot = {
      quest: {
        ...baseQuest,
        activeQuestCount: 1,
        activeNodes: [{ node: "node", kind: "code", state: "todo", cycle: 2, legalEdges: ["handoff"] }],
      },
    };
    assert.equal(
      renderStatusline(fixingSnap, "osx-layouts", { busy: false }),
      "bp3(osx-layouts): 🔧 zellij-owns-tiling-and-tabs [node:todo]",
    );

    // 🟡 awaiting human input (ready human-gate and ready human-actor)
    for (const kind of ["human-gate", "human-actor"]) {
      const humanSnap: FsmSnapshot = {
        quest: {
          ...baseQuest,
          activeQuestCount: 1,
          readyNodes: ["gate"],
          activeNodes: [{ node: "gate", kind, state: "todo", cycle: 1, legalEdges: ["approve"] }],
        },
      };
      assert.equal(
        renderStatusline(humanSnap, "osx-layouts"),
        "bp3(osx-layouts): 🟡 zellij-owns-tiling-and-tabs [gate:todo]",
      );
    }

    // 🛑 blocked
    const blockedSnap: FsmSnapshot = {
      quest: {
        ...baseQuest,
        activeQuestCount: 1,
        readyNodes: [],
        activeNodes: [{ node: "node", kind: "code", state: "blocked", cycle: 2, legalEdges: ["resume"] }],
      },
    };
    assert.equal(
      renderStatusline(blockedSnap, "osx-layouts"),
      "bp3(osx-layouts): 🛑 zellij-owns-tiling-and-tabs [node:blocked]",
    );

    // ✅ finished unlanded (activeNodes empty and rollup === "landed")
    const finishedSnap: FsmSnapshot = {
      quest: {
        ...baseQuest,
        activeQuestCount: 1,
        rollup: "landed",
        readyNodes: [],
        activeNodes: [],
      },
    };
    assert.equal(
      renderStatusline(finishedSnap, "osx-layouts"),
      "bp3(osx-layouts): ✅ zellij-owns-tiling-and-tabs [fin]",
    );

    // Detailed /bp3 report remains intact (no emoji decoration, full node details)
    const rep = formatBp3Report(todoSnap);
    assert.equal(
      rep,
      [
        "bp3 live status:",
        "  quest : zellij-owns-tiling-and-tabs (+1)",
        `  desk  : ${desk.path}`,
        "  ready : node",
        "  node  : node [todo] -> handoff",
        "  map   : pi-native [active] (wave 1)",
        "  red-ink: pi-native slice=design state=ok turns=2",
      ].join("\n"),
    );
  });

  it("enforces exact precedence: 🛑 > 🟡 > 🔍 > 🔧 > ⏳", () => {
    const nodes = [
      { node: "n_work", kind: "code", state: "todo", cycle: 1, legalEdges: ["handoff"] },
      { node: "n_fix", kind: "code", state: "todo", cycle: 3, legalEdges: ["handoff"] },
      { node: "n_grade", kind: "code", state: "handed_off", cycle: 1, legalEdges: ["grade"] },
      { node: "n_gate", kind: "human-gate", state: "todo", cycle: 1, legalEdges: ["approve"] },
      { node: "n_block", kind: "code", state: "blocked", cycle: 1, legalEdges: ["resume"] },
    ];
    const mk = (slice: typeof nodes) => ({
      slug: "q1",
      desk: "/tmp/d",
      boundToCwd: true,
      questState: "proposed",
      rollup: "active",
      readyNodes: ["n_work", "n_fix", "n_gate"],
      activeNodes: slice,
    });

    assert.equal(classifyQuestActivity(mk(nodes), { busy: true, awaitingInput: true }).emoji, "🛑");
    assert.equal(classifyQuestActivity(mk(nodes), { busy: true, awaitingInput: true }).focusNode?.node, "n_block");

    assert.equal(classifyQuestActivity(mk(nodes.slice(0, 4)), { busy: true }).emoji, "🟡");
    assert.equal(classifyQuestActivity(mk(nodes.slice(0, 4)), { busy: true }).focusNode?.node, "n_gate");

    assert.equal(classifyQuestActivity(mk(nodes.slice(0, 3)), { busy: true }).emoji, "🔍");
    assert.equal(classifyQuestActivity(mk(nodes.slice(0, 3)), { busy: true }).focusNode?.node, "n_grade");

    assert.equal(classifyQuestActivity(mk(nodes.slice(0, 2)), { busy: true }).emoji, "🔧");
    assert.equal(classifyQuestActivity(mk(nodes.slice(0, 2)), { busy: true }).focusNode?.node, "n_fix");

    assert.equal(classifyQuestActivity(mk(nodes.slice(0, 1)), { busy: true }).emoji, "⏳");
    assert.equal(classifyQuestActivity(mk(nodes.slice(0, 1)), { busy: true }).focusNode?.node, "n_work");
  });

  it("never guesses when evidence is missing and clears ✅ on confirmed landing/deletion/cancellation", () => {
    // 1. Untouched todo while idle -> NO ⏳
    const idleTodo = parseFsmVerdicts(
      desk,
      {
        ok: true,
        quest: "q1",
        state: "proposed",
        rollup: "active",
        ready: ["n1"],
        nodes: [{ node: "n1", kind: "code", state: "todo", cycle: 1, legal_edges: ["handoff"] }],
      },
      null,
      null,
    );
    assert.equal(renderStatusline(idleTodo, "bp3"), "bp3(bp3): q1 [n1:todo]");
    assert.equal(renderStatusline(idleTodo, "bp3", { busy: false }), "bp3(bp3): q1 [n1:todo]");

    // 2. Future dependency-blocked human-gate/human-actor (not in readyNodes) -> NO 🟡
    const futureHuman = parseFsmVerdicts(
      desk,
      {
        ok: true,
        quest: "q1",
        state: "proposed",
        rollup: "active",
        ready: ["n1"],
        nodes: [
          { node: "n1", kind: "code", state: "todo", cycle: 1, legal_edges: ["handoff"] },
          { node: "g1", kind: "human-gate", state: "todo", cycle: 1, legal_edges: ["approve"] },
          { node: "a1", kind: "human-actor", state: "todo", cycle: 1, legal_edges: ["approve"] },
        ],
      },
      null,
      null,
    );
    assert.equal(renderStatusline(futureHuman, "bp3"), "bp3(bp3): q1 [n1:todo]");
    assert.equal(renderStatusline(futureHuman, "bp3", { busy: true }), "bp3(bp3): ⏳ q1 [n1:todo]");

    // 3. Non-ready todo with cycle > 1 -> NO 🔧
    const nonReadyRework = parseFsmVerdicts(
      desk,
      {
        ok: true,
        quest: "q1",
        state: "proposed",
        rollup: "active",
        ready: [],
        nodes: [{ node: "n2", kind: "code", state: "todo", cycle: 3, legal_edges: [] }],
      },
      null,
      null,
    );
    assert.equal(renderStatusline(nonReadyRework, "bp3", { busy: true }), "bp3(bp3): q1 [n2:todo]");

    // 4. Partial node landing (1 landed + 1 todo) -> NO ✅
    const partialLand = parseFsmVerdicts(
      desk,
      {
        ok: true,
        quest: "q1",
        state: "proposed",
        rollup: "active",
        ready: ["n2"],
        nodes: [
          { node: "n1", kind: "code", state: "landed", cycle: 1, legal_edges: [] },
          { node: "n2", kind: "code", state: "todo", cycle: 1, legal_edges: ["handoff"] },
        ],
      },
      null,
      null,
    );
    assert.equal(renderStatusline(partialLand, "bp3"), "bp3(bp3): q1 [n2:todo]");

    // 5. Empty activeNodes without rollup === "landed" -> NO ✅
    const emptyNoRollup: FsmSnapshot = {
      quest: {
        slug: "q1",
        desk: desk.path,
        boundToCwd: true,
        questState: "proposed",
        rollup: "active",
        readyNodes: [],
        activeNodes: [],
      },
    };
    assert.equal(renderStatusline(emptyNoRollup, "bp3"), "bp3(bp3): q1 [fin]");

    // 6. ask_question (awaitingInput) on a code node keeps [n1:todo] with 🟡, never [fin]
    assert.equal(
      renderStatusline(idleTodo, "bp3", { busy: true, awaitingInput: true }),
      "bp3(bp3): 🟡 q1 [n1:todo]",
    );

    // 7. Confirmed landing / deletion / cancellation clears ✅ immediately to idle
    for (const terminal of [
      { state: "landed", rollup: "landed" },
      { state: "deleted", rollup: "deleted" },
      { state: "canceled", rollup: "active" },
      { state: "proposed", rollup: "deleted" },
    ]) {
      const parsed = parseFsmVerdicts(
        desk,
        { ok: true, quest: "q1", ...terminal, ready: [], nodes: [] },
        null,
        null,
      );
      assert.equal(parsed.quest, undefined);
      assert.equal(renderStatusline(parsed, "bp3"), "bp3(bp3): idle");
      assert.equal(renderStatusline(parsed), undefined);

      // Direct snapshot without parseFsmVerdicts also clears cleanly
      const direct: FsmSnapshot = {
        quest: {
          slug: "q1",
          desk: desk.path,
          boundToCwd: true,
          questState: terminal.state,
          rollup: terminal.rollup,
          readyNodes: [],
          activeNodes: [],
        },
      };
      assert.deepEqual(classifyQuestActivity(direct.quest!), {});
      assert.equal(renderStatusline(direct, "bp3"), "bp3(bp3): idle");
      assert.equal(renderStatusline(direct), undefined);
    }
  });

  it("compacts progressively on grapheme boundaries with displayWidth <= maxWidth unconditionally", () => {
    assert.equal(displayWidth("⏳🔍🔧🟡🛑✅"), 12);
    assert.equal(displayWidth("bp3: 🔍 abc…"), 12);
    assert.equal(truncateGraphemes("bp3: 🔍 slug", 8), "bp3: 🔍…");
    assert.equal(truncateGraphemes("bp3: 🔍 slug", 7), "bp3: …");
    assert.equal(truncateGraphemes("bp3: 🔍 slug", 1), "…");
    assert.equal(truncateGraphemes("bp3: 🔍 slug", 0), "");

    const snap: FsmSnapshot = {
      quest: {
        slug: "2026-12-18-zellij-owns-tiling-and-tabs",
        desk: desk.path,
        boundToCwd: false,
        activeQuestCount: 2,
        questState: "proposed",
        rollup: "active",
        readyNodes: [],
        activeNodes: [{ node: "node", kind: "code", state: "handed_off", cycle: 1, legalEdges: ["grade"] }],
      },
      map: { slug: "pi-native", wave: 1, status: "active" },
      redInk: { target: "pi-native", slice: "design", turns: 2, state: "ok" },
    };

    const full = renderStatusline(snap, "osx-layouts")!;
    assert.equal(
      full,
      "bp3(osx-layouts): 🔍 2026-12-18-zellij-owns-tiling-and-tabs [node:handed_off] (+1) | map:pi-native w1 | red-ink:design(2)",
    );

    // Date stripped first while preserving secondary segments
    const dateStripped = renderStatusline(snap, "osx-layouts", { maxWidth: displayWidth(full) - 2 })!;
    assert.equal(
      dateStripped,
      "bp3(osx-layouts): 🔍 zellij-owns-tiling-and-tabs [node:handed_off] (+1) | map:pi-native w1 | red-ink:design(2)",
    );

    // Drop red-ink, keep map
    const droppedRedInk = renderStatusline(snap, "osx-layouts", { maxWidth: displayWidth(dateStripped) - 2 })!;
    assert.equal(
      droppedRedInk,
      "bp3(osx-layouts): 🔍 zellij-owns-tiling-and-tabs [node:handed_off] (+1) | map:pi-native w1",
    );

    // Drop map, keep (+1)
    const droppedMap = renderStatusline(snap, "osx-layouts", { maxWidth: displayWidth(droppedRedInk) - 2 })!;
    assert.equal(
      droppedMap,
      "bp3(osx-layouts): 🔍 zellij-owns-tiling-and-tabs [node:handed_off] (+1)",
    );

    // Drop (+1), keep [node:handed_off]
    const droppedMore = renderStatusline(snap, "osx-layouts", { maxWidth: displayWidth(droppedMap) - 2 })!;
    assert.equal(
      droppedMore,
      "bp3(osx-layouts): 🔍 zellij-owns-tiling-and-tabs [node:handed_off]",
    );

    // Drop [node:handed_off], keep (repo)
    const droppedTag = renderStatusline(snap, "osx-layouts", { maxWidth: displayWidth(droppedMore) - 2 })!;
    assert.equal(droppedTag, "bp3(osx-layouts): 🔍 zellij-owns-tiling-and-tabs");

    // Drop (repo) to bp3:
    const droppedRepo = renderStatusline(snap, "osx-layouts", { maxWidth: 40 })!;
    assert.equal(droppedRepo, "bp3: 🔍 zellij-owns-tiling-and-tabs");

    // Sweep every ultra-narrow and narrow width 0..130: invariant holds unconditionally
    for (let w = 0; w <= 130; w++) {
      const rendered = renderStatusline(snap, "osx-layouts", { maxWidth: w })!;
      assert.ok(displayWidth(rendered) <= w, `width ${displayWidth(rendered)} exceeded ${w}: ${rendered}`);
      assert.equal(hasLoneSurrogate(rendered), false, `lone surrogate at width ${w}: ${rendered}`);
    }

    // Idle compaction also respects maxWidth unconditionally
    const idleSnap: FsmSnapshot = {};
    assert.equal(renderStatusline(idleSnap, "very-long-repo-name", { maxWidth: 10 }), "bp3: idle");
    assert.equal(renderStatusline(idleSnap, "very-long-repo-name", { maxWidth: 5 }), "bp3:…");
    assert.equal(renderStatusline(idleSnap, "very-long-repo-name", { maxWidth: 0 }), "");
  });
});

describe("index.ts live Pi hook wiring for activity emojis", () => {
  it("drives ⏳, 🟡, 🔍, ✅, idle, --format json, and stdout width across Pi hooks", async () => {
    const tmp = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "bp3-statusline-hooks-")));
    const binDir = path.join(tmp, "bin");
    const repoDir = path.join(tmp, "repo");
    const deskDir = path.join(tmp, "desk");
    const stateFile = path.join(tmp, "quest.json");
    const argsLog = path.join(tmp, "args.log");
    fs.mkdirSync(binDir, { recursive: true });
    fs.mkdirSync(repoDir, { recursive: true });
    fs.mkdirSync(deskDir, { recursive: true });
    execFileSync("git", ["init", "-q"], { cwd: repoDir });
    fs.writeFileSync(path.join(repoDir, "backpack.json"), JSON.stringify({ repo: "osx-layouts" }));

    const stubBp3 = path.join(binDir, "bp3");
    fs.writeFileSync(
      stubBp3,
      `#!/usr/bin/env bash
printf '%s\\n' "$*" >> ${JSON.stringify(argsLog)}
case "$1 $2" in
  "harness statusline")
    printf '{"ok":true,"repo_root":%s,"repo_name":"osx-layouts","has_backpack":true,"desks":[{"run_id":"quest-q1","quest":"2026-12-18-zellij-tabs","path":%s,"ref":"quest/2026-12-18-zellij-tabs","node":"(quest)"}],"quest":%s,"map":null,"red_ink":null}\n' \
      ${JSON.stringify(JSON.stringify(repoDir))} \
      ${JSON.stringify(JSON.stringify(deskDir))} \
      "$(cat ${JSON.stringify(stateFile)})"
    ;;
  *)
    printf '{"ok":true}\n'
    ;;
esac
`,
      { mode: 0o755 },
    );

    const writeQuest = (obj: Record<string, unknown>) => {
      fs.writeFileSync(stateFile, JSON.stringify(obj));
    };

    const prevPath = process.env.PATH;
    const prevColsDesc = Object.getOwnPropertyDescriptor(process.stdout, "columns");
    process.env.PATH = `${binDir}${path.delimiter}${prevPath ?? ""}`;

    try {
      const hooks = new Map<string, (event: unknown, ctx?: unknown) => unknown>();
      let askExec: ((id: string, params: unknown, signal: unknown, onUpdate: unknown, ctx: unknown) => Promise<unknown>) | undefined;
      installBp3({
        on: (name: string, fn: (event: unknown, ctx?: unknown) => unknown) => { hooks.set(name, fn); },
        registerCommand: () => {},
        registerTool: (def: { name: string; execute: typeof askExec }) => {
          if (def.name === "ask_question") askExec = def.execute;
        },
      } as unknown as Parameters<typeof installBp3>[0]);

      const statuses: Array<string | undefined> = [];
      let resolveSelect: ((value: string | undefined) => void) | undefined;
      let rejectSelect: ((err: Error) => void) | undefined;
      const ctx = {
        cwd: repoDir,
        hasUI: true,
        isIdle: () => true,
        waitForIdle: async () => {},
        hasPendingMessages: () => false,
        sessionManager: { getSessionId: () => "sess-status" },
        ui: {
          setStatus: (_k: string, v: string | undefined) => { statuses.push(v); },
          select: () => new Promise<string | undefined>((res, rej) => { resolveSelect = res; rejectSelect = rej; }),
          input: async () => undefined,
          notify: () => {},
        },
      };

      writeQuest({
        ok: true,
        quest: "2026-12-18-zellij-tabs",
        state: "proposed",
        rollup: "active",
        ready: ["n1"],
        nodes: [{ node: "n1", kind: "code", state: "todo", cycle: 1, legal_edges: ["handoff"] }],
      });

      // 1. session_start: untouched todo emits NO ⏳, makes 1 single harness statusline --format json call
      hooks.get("session_start")!({ reason: "startup" }, ctx);
      assert.equal(statuses.at(-1), "bp3(osx-layouts): 2026-12-18-zellij-tabs [n1:todo]");
      const logged = fs.readFileSync(argsLog, "utf8").trim().split("\n");
      assert.deepEqual(logged, ["harness statusline --format json"]);

      // 2. before_agent_start: sets busy -> ⏳
      hooks.get("before_agent_start")!({}, ctx);
      assert.equal(statuses.at(-1), "bp3(osx-layouts): ⏳ 2026-12-18-zellij-tabs [n1:todo]");

      // 3. ask_question execute: shows 🟡 with [n1:todo] while awaiting, restores ⏳ on resolve
      const askPromise = askExec!("tc-1", { prompt: "Pick?", options: [{ label: "A" }] }, undefined, undefined, ctx);
      assert.equal(statuses.at(-1), "bp3(osx-layouts): 🟡 2026-12-18-zellij-tabs [n1:todo]");
      resolveSelect!("A");
      await askPromise;
      assert.equal(statuses.at(-1), "bp3(osx-layouts): ⏳ 2026-12-18-zellij-tabs [n1:todo]");

      // 3b. ask_question rejection still clears awaitingInput in finally
      const failPromise = askExec!("tc-2", { prompt: "Pick?", options: [{ label: "A" }] }, undefined, undefined, ctx);
      assert.equal(statuses.at(-1), "bp3(osx-layouts): 🟡 2026-12-18-zellij-tabs [n1:todo]");
      rejectSelect!(new Error("ui closed"));
      await assert.rejects(failPromise, /ui closed/);
      assert.equal(statuses.at(-1), "bp3(osx-layouts): ⏳ 2026-12-18-zellij-tabs [n1:todo]");

      // 4. tool_execution_end after bp3 handoff -> 🔍
      writeQuest({
        ok: true,
        quest: "2026-12-18-zellij-tabs",
        state: "proposed",
        rollup: "active",
        ready: [],
        nodes: [{ node: "n1", kind: "code", state: "handed_off", cycle: 1, legal_edges: ["grade"] }],
      });
      hooks.get("tool_call")!({ toolName: "bash", toolCallId: "b1", input: { command: "bp3 q handoff" } }, ctx);
      await hooks.get("tool_execution_end")!({ toolName: "bash", toolCallId: "b1", isError: false, resultText: "" }, ctx);
      assert.equal(statuses.at(-1), "bp3(osx-layouts): 🔍 2026-12-18-zellij-tabs [n1:handed_off]");

      // 5. agent_settled clears busy; next refresh back to todo shows plain text (no ⏳)
      writeQuest({
        ok: true,
        quest: "2026-12-18-zellij-tabs",
        state: "proposed",
        rollup: "active",
        ready: ["n1"],
        nodes: [{ node: "n1", kind: "code", state: "todo", cycle: 1, legal_edges: ["handoff"] }],
      });
      hooks.get("agent_settled")!({ aborted: false }, ctx);
      hooks.get("tool_call")!({ toolName: "bash", toolCallId: "b2", input: { command: "bp3 q r" } }, ctx);
      await hooks.get("tool_execution_end")!({ toolName: "bash", toolCallId: "b2", isError: false, resultText: "" }, ctx);
      assert.equal(statuses.at(-1), "bp3(osx-layouts): 2026-12-18-zellij-tabs [n1:todo]");

      // 6. Finished unlanded -> ✅, then confirmed landed -> idle
      writeQuest({
        ok: true,
        quest: "2026-12-18-zellij-tabs",
        state: "proposed",
        rollup: "landed",
        ready: [],
        nodes: [{ node: "n1", kind: "code", state: "landed", cycle: 1, legal_edges: [] }],
      });
      hooks.get("tool_call")!({ toolName: "bash", toolCallId: "b3", input: { command: "bp3 q grade" } }, ctx);
      await hooks.get("tool_execution_end")!({ toolName: "bash", toolCallId: "b3", isError: false, resultText: "" }, ctx);
      assert.equal(statuses.at(-1), "bp3(osx-layouts): ✅ 2026-12-18-zellij-tabs [fin]");

      // 6b. Narrow process.stdout.columns triggers compaction in index.ts
      Object.defineProperty(process.stdout, "columns", { value: 24, configurable: true, writable: true });
      hooks.get("before_agent_start")!({}, ctx);
      assert.ok(displayWidth(statuses.at(-1)!) <= 24);
      assert.equal(hasLoneSurrogate(statuses.at(-1)!), false);

      writeQuest({
        ok: true,
        quest: "2026-12-18-zellij-tabs",
        state: "landed",
        rollup: "landed",
        ready: [],
        nodes: [{ node: "n1", kind: "code", state: "landed", cycle: 1, legal_edges: [] }],
      });
      hooks.get("tool_call")!({ toolName: "bash", toolCallId: "b4", input: { command: "bp3 release" } }, ctx);
      await hooks.get("tool_execution_end")!({ toolName: "bash", toolCallId: "b4", isError: false, resultText: "" }, ctx);
      assert.equal(statuses.at(-1), "bp3(osx-layouts): idle");

      // 7. Missing ctx on hooks and session_shutdown never throw
      assert.doesNotThrow(() => hooks.get("before_agent_start")!({}));
      assert.doesNotThrow(() => hooks.get("agent_settled")!({ aborted: true }));
      await hooks.get("session_shutdown")!({ reason: "quit" });
    } finally {
      process.env.PATH = prevPath;
      if (prevColsDesc) Object.defineProperty(process.stdout, "columns", prevColsDesc);
      else delete (process.stdout as { columns?: number }).columns;
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });

  it("defers node_fin compaction during codemode, anchors FSM refresh to ctx.cwd, resets on agent_settled, and prunes codemode-store", async () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "bp3-cm-wire-"));
    const repoDir = path.join(tmp, "repo");
    const otherDir = path.join(tmp, "other");
    const fakeBin = path.join(tmp, "bin");
    const cwdLog = path.join(tmp, "statusline-cwds.log");
    fs.mkdirSync(repoDir);
    fs.mkdirSync(otherDir);
    fs.mkdirSync(fakeBin);
    fs.writeFileSync(
      path.join(fakeBin, "bp3"),
      `#!/usr/bin/env bash
if [ "$1" = "harness" ] && [ "$2" = "statusline" ]; then
  pwd >> ${JSON.stringify(cwdLog)}
  printf '%s\\n' '{"repo_root":${JSON.stringify(fs.realpathSync(repoDir))},"repo_name":"demo","quest":{"ok":true,"quest":"q1","state":"proposed","rollup":"active","ready":["n1"],"nodes":[{"node":"n1","kind":"code","state":"todo","cycle":1,"legal_edges":["handoff"]}]}}'
  exit 0
fi
exit 0
`,
      { mode: 0o755 },
    );

    const prevPath = process.env.PATH;
    process.env.PATH = `${fakeBin}${path.delimiter}${prevPath ?? ""}`;
    try {
      const hooks = new Map<string, (event: unknown, ctx?: unknown) => unknown>();
      const tools = new Map<string, {
        name: string;
        exposure?: string;
        namespace?: { name: string };
        execute: (id: string, params: unknown, sig: unknown, upd: unknown, ctx: unknown) => Promise<Record<string, unknown>>;
      }>();
      const appended: Array<{ type: string; data: unknown }> = [];
      let nextStdout = '{"ok":true,"fin":"node_fin"}';

      installBp3(
        {
          on: (name: string, fn: (event: unknown, ctx?: unknown) => unknown) => { hooks.set(name, fn); },
          registerCommand: () => {},
          registerTool: (def: { name: string; exposure?: string; namespace?: { name: string }; execute: never }) => {
            tools.set(def.name, def);
          },
          appendEntry: (type: string, data: unknown) => { appended.push({ type, data }); },
        } as unknown as Parameters<typeof installBp3>[0],
        {
          execBp3: async () => ({ kind: "exited", exitCode: 0, stdout: nextStdout, stderr: "" }),
        },
      );

      assert.equal(tools.get("bp3__run")?.exposure, "codemode");
      assert.equal(tools.get("bp3__run")?.namespace?.name, "bp3");
      assert.equal(tools.get("bp3__read_json")?.exposure, "codemode");

      let compactCalls = 0;
      const bigBranch = [
        { type: "custom", customType: "codemode-store", data: { set: { helper: "small", blob1: "x".repeat(750_000) } } },
      ];
      const ctx = {
        cwd: repoDir,
        hasUI: true,
        compact: () => { compactCalls += 1; },
        sessionManager: {
          getSessionId: () => "sess-cm",
          getBranch: () => bigBranch,
        },
        ui: { setStatus: () => {}, notify: () => {} },
      };

      hooks.get("session_start")!({}, ctx);

      // 1. Inside codemode: bp3__run with cross-repo cwd does NOT compact mid-script and keeps refreshFsmFromCli anchored to repoDir
      hooks.get("tool_execution_start")!({ toolName: "codemode" }, ctx);
      await tools.get("bp3__run")!.execute("c1", { args: ["q", "q1", "n", "n1", "e", "grade"], cwd: otherDir }, undefined, undefined, ctx);
      assert.equal(compactCalls, 0);
      const refreshedCwds = fs.readFileSync(cwdLog, "utf8").trim().split("\n");
      assert.ok(refreshedCwds.every((p) => p === fs.realpathSync(repoDir)));

      // 2. Enclosing codemode tool_execution_end flushes deferred compact (even on isError) AND prunes codemode-store
      await hooks.get("tool_execution_end")!({ toolName: "codemode", isError: true }, ctx);
      assert.equal(compactCalls, 1);
      assert.equal(appended.length, 1);
      assert.deepEqual(appended[0], { type: "codemode-store", data: { set: {}, delete: ["blob1"] } });

      // 3. Aborted codemode turn reset by agent_settled does NOT compact or wedge inCodemode
      hooks.get("tool_execution_start")!({ toolName: "codemode" }, ctx);
      await tools.get("bp3__run")!.execute("c2", { args: ["q", "q1", "n", "n1", "e", "grade"] }, undefined, undefined, ctx);
      assert.equal(compactCalls, 1);
      hooks.get("agent_settled")!({ aborted: true }, ctx);
      assert.equal(compactCalls, 1);

      // 4. Subsequent non-codemode bash node_fin compacts immediately (proving inCodemode was reset to 0)
      hooks.get("tool_call")!({ toolName: "bash", toolCallId: "b-fin", input: { command: "bp3 q q1 n n1 e grade" } }, ctx);
      await hooks.get("tool_execution_end")!({ toolName: "bash", toolCallId: "b-fin", isError: false, resultText: '{"ok":true,"fin":"node_fin"}' }, ctx);
      assert.equal(compactCalls, 2);
      nextStdout = '{"ok":true}';
      await hooks.get("session_shutdown")!({ reason: "done" });
    } finally {
      process.env.PATH = prevPath;
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });
});
