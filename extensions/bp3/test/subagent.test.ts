import { describe, it } from "node:test";
import assert from "node:assert/strict";
import {
  buildChildEnv,
  buildPiSpawnArgs,
  computeBriefDigest,
  createPiJsonLineParser,
  parsePiJsonLines,
  parseSubagentDepth,
  resolveTierModel,
  STRIPPED_CHILD_ENV_KEYS,
  verifyBriefDigest,
} from "../tiers.ts";

describe("tiers.ts pure subagent helpers", () => {
  it("resolves flash and pro tier models from config", () => {
    const cfg = { flash: "gemini-2.5-flash", pro: "claude-opus-4-6" };
    assert.equal(resolveTierModel("flash", cfg), "gemini-2.5-flash");
    assert.equal(resolveTierModel("pro", cfg), "claude-opus-4-6");
    assert.equal(resolveTierModel("flash", {}), undefined);
    assert.equal(resolveTierModel(undefined, cfg), undefined);
  });

  it("computes MD5 brief_digest matching OCaml Brief.digest_of (trim_trailing_nl) and rejects tampering", () => {
    const body = "Grade node n1 verbatim.\n";
    const digest = computeBriefDigest("Grade node n1 verbatim.");
    assert.equal(digest.length, 32);
    assert.deepEqual(verifyBriefDigest(body, digest), { ok: true });
    const bad = verifyBriefDigest(body + "extra", digest);
    assert.equal(bad.ok, false);
  });

  it("builds isolated pi -p --mode json --no-extensions spawn args", () => {
    const args = buildPiSpawnArgs(
      { prompt: "run brief", cwd: "/tmp/desk", tier: "flash", tools: "read,bash" },
      "gemini-2.5-flash",
      "sess-123",
    );
    assert.deepEqual(args, [
      "-p",
      "--mode",
      "json",
      "--no-extensions",
      "--model",
      "gemini-2.5-flash",
      "--thinking",
      "low",
      "--tools",
      "read,bash",
      "--session-id",
      "sess-123",
      "run brief",
    ]);

    const proArgs = buildPiSpawnArgs(
      { prompt: "deep audit", cwd: "/tmp/desk", tier: "pro", thinking: "high", tools: "all" },
      undefined,
      "sess-456",
    );
    assert.deepEqual(proArgs, [
      "-p",
      "--mode",
      "json",
      "--no-extensions",
      "--thinking",
      "high",
      "--session-id",
      "sess-456",
      "deep audit",
    ]);
  });

  it("parses Pi JSON event lines into finalText and token sums while skipping non-JSON", () => {
    const stdout = [
      "not json noise",
      JSON.stringify({
        type: "message_start",
        message: {
          role: "assistant",
          content: [{ type: "text", text: "first draft" }],
          usage: { input: 100, output: 20 },
        },
      }),
      JSON.stringify({
        type: "message_end",
        message: {
          role: "assistant",
          content: [{ type: "text", text: "first draft" }],
          usage: { input: 100, output: 20 },
        },
      }),
      JSON.stringify({
        type: "message_end",
        message: {
          role: "assistant",
          content: [{ type: "text", text: "VERDICT: ship" }],
          usage: { input: 50, output: 10 },
        },
      }),
    ].join("\n");
    assert.deepEqual(parsePiJsonLines(stdout), {
      finalText: "VERDICT: ship",
      tokensIn: 150,
      tokensOut: 30,
    });
  });

  it("omits --no-extensions iff mode is coordinator while preserving --session-id", () => {
    const leafArgs = buildPiSpawnArgs(
      { prompt: "grade", cwd: "/tmp/desk", mode: "leaf", tier: "flash" },
      "gemini-2.5-flash",
      "sess-leaf",
    );
    assert.equal(leafArgs.includes("--no-extensions"), true);
    assert.deepEqual(leafArgs.slice(-3), ["--session-id", "sess-leaf", "grade"]);

    const coordArgs = buildPiSpawnArgs(
      { prompt: "/induct q1", cwd: "/tmp/repo", mode: "coordinator" },
      undefined,
      "sess-coord",
    );
    assert.equal(coordArgs.includes("--no-extensions"), false);
    assert.deepEqual(coordArgs, ["-p", "--mode", "json", "--session-id", "sess-coord", "/induct q1"]);
  });

  it("parses BP3_SUBAGENT_DEPTH fail-closed on negative, float, non-numeric, or unsafe values", () => {
    assert.deepEqual(parseSubagentDepth({}), { ok: true, depth: 0 });
    assert.deepEqual(parseSubagentDepth({ BP3_SUBAGENT_DEPTH: "" }), { ok: true, depth: 0 });
    assert.deepEqual(parseSubagentDepth({ BP3_SUBAGENT_DEPTH: "   " }), { ok: true, depth: 0 });
    assert.deepEqual(parseSubagentDepth({ BP3_SUBAGENT_DEPTH: "0" }), { ok: true, depth: 0 });
    assert.deepEqual(parseSubagentDepth({ BP3_SUBAGENT_DEPTH: "1" }), { ok: true, depth: 1 });
    assert.deepEqual(parseSubagentDepth({ BP3_SUBAGENT_DEPTH: " 2 " }), { ok: true, depth: 2 });

    for (const bad of ["-1", "1.5", "abc", "+1", "1e2", "9999999999999999999999"]) {
      const res = parseSubagentDepth({ BP3_SUBAGENT_DEPTH: bad });
      assert.equal(res.ok, false, `expected ${bad} to fail`);
    }
  });

  it("buildChildEnv strips parent session/repo/decider vars, preserves BP3_DB/BP3_DESKS_DIR/BP3_GLOBAL_HOME, and sets depth", () => {
    const parent: NodeJS.ProcessEnv = {
      PATH: "/usr/bin:/bin",
      HOME: "/Users/test",
      BP3_DB: "/tmp/custom.sqlite",
      BP3_DESKS_DIR: "/tmp/custom-desks",
      BP3_GLOBAL_HOME: "/tmp/custom-home",
      BP3_ROOT: "/Users/test/m/bp3",
      BP3_DECIDER: "human",
      PI_SESSION_ID: "parent-sid",
      PI_SESSION_FILE: "/tmp/parent.jsonl",
      PI_PROVIDER: "google-ai-ultra",
      PI_MODEL: "gemini-4-neon",
      PI_REASONING_LEVEL: "medium",
      BP3_SUBAGENT_DEPTH: "0",
    };
    const child = buildChildEnv(parent, 1);
    for (const key of STRIPPED_CHILD_ENV_KEYS) {
      assert.equal(child[key], undefined, `expected ${key} to be stripped`);
      assert.notEqual(parent[key], undefined, `expected parentEnv not to be mutated (${key})`);
    }
    assert.equal(child.BP3_DB, "/tmp/custom.sqlite");
    assert.equal(child.BP3_DESKS_DIR, "/tmp/custom-desks");
    assert.equal(child.BP3_GLOBAL_HOME, "/tmp/custom-home");
    assert.equal(child.PATH, "/usr/bin:/bin");
    assert.equal(child.HOME, "/Users/test");
    assert.equal(child.BP3_SUBAGENT_DEPTH, "1");
  });

  it("createPiJsonLineParser matches parsePiJsonLines across arbitrary chunk splits and CRLF", () => {
    const lines = [
      "noise before json",
      JSON.stringify({
        type: "message_end",
        message: { role: "assistant", content: "step 1", usage: { input: 42, output: 8 } },
      }),
      JSON.stringify({
        type: "message_end",
        message: {
          role: "assistant",
          content: [{ type: "text", text: "final 🚀 ok" }],
          usage: { input: 100, output: 25 },
        },
      }),
    ];
    const full = lines.join("\r\n"); // trailing line has no newline
    const expected = parsePiJsonLines(full);
    assert.deepEqual(expected, { finalText: "final 🚀 ok", tokensIn: 142, tokensOut: 33 });

    for (const step of [1, 3, 7, 19, 64]) {
      const parser = createPiJsonLineParser();
      for (let i = 0; i < full.length; i += step) {
        parser.push(full.slice(i, i + step));
      }
      assert.deepEqual(parser.finish(), expected, `mismatch at chunk step=${step}`);
    }
  });
});

import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import bp3SubagentExtension, {
  SubagentRegistry,
  type SpawnHandle,
  type SubagentResult,
  type SubagentSpawner,
} from "../subagent.ts";

describe("subagent.ts SubagentRegistry & Pi extension", () => {
  it("enforces bounded concurrency on sync run and preserves order", async () => {
    let active = 0;
    let peak = 0;
    const spawner: SubagentSpawner = (_args, _cwd, sid) => ({
      kill: () => {},
      promise: new Promise<SubagentResult>((resolve) => {
        active++;
        if (active > peak) peak = active;
        setTimeout(() => {
          active--;
          resolve({ session_id: sid, exit_code: 0, final_text: "ok-" + sid, tokens_in: 10, tokens_out: 5, wall_s: 0.01 });
        }, 15);
      }),
    });
    const reg = new SubagentRegistry(spawner, {});
    const tasks = ["s1", "s2", "s3", "s4", "s5"].map((sid) => ({ prompt: "hi", cwd: "/tmp", session_id: sid }));
    const res = await reg.run(tasks, 2);
    assert.equal(res.ok, true);
    assert.equal(peak, 2);
    if (res.ok && "results" in res) {
      assert.deepEqual(res.results.map((r) => r.session_id), ["s1", "s2", "s3", "s4", "s5"]);
    }
  });

  it("rejects mismatched brief_digest pre-spawn without spawning any child", async () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "bp3-sub-"));
    try {
      const briefPath = path.join(tmp, "brief.md");
      fs.writeFileSync(briefPath, "verbatim brief", "utf8");
      let spawned = 0;
      const spawner: SubagentSpawner = (_args, _cwd, sid) => {
        spawned++;
        return {
          kill: () => {},
          promise: Promise.resolve({ session_id: sid, exit_code: 0, final_text: "ok", tokens_in: 1, tokens_out: 1, wall_s: 0 }),
        };
      };
      const reg = new SubagentRegistry(spawner, {});
      const bad = await reg.run([{ prompt: "p", cwd: tmp, brief_path: briefPath, brief_digest: "00000000000000000000000000000000" }]);
      assert.equal(bad.ok, false);
      assert.equal(spawned, 0);

      const good = await reg.run([{ prompt: "p", cwd: tmp, brief_path: briefPath, brief_digest: computeBriefDigest("verbatim brief") }]);
      assert.equal(good.ok, true);
      assert.equal(spawned, 1);
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });

  it("supports background start/wait, cancel, and session_shutdown kill", async () => {
    let kills = 0;
    const resolvers: Array<() => void> = [];
    const spawner: SubagentSpawner = (_args, _cwd, sid): SpawnHandle => {
      let done!: (r: SubagentResult) => void;
      const promise = new Promise<SubagentResult>((resolve) => {
        done = resolve;
        resolvers.push(() => resolve({ session_id: sid, exit_code: 0, final_text: "done", tokens_in: 1, tokens_out: 1, wall_s: 0 }));
      });
      return {
        kill: () => {
          kills++;
          done({ session_id: sid, exit_code: 130, final_text: "killed", tokens_in: 0, tokens_out: 0, wall_s: 0 });
        },
        promise,
      };
    };
    const reg = new SubagentRegistry(spawner, {});
    const started = reg.start([{ prompt: "bg1", cwd: "/tmp", session_id: "bg-1" }]);
    assert.equal(started.ok, true);
    if (!started.ok || !("job_id" in started)) throw new Error("expected job_id");
    resolvers.shift()?.();
    const waited = await reg.wait(started.job_id);
    assert.equal(waited.ok, true);

    const started2 = reg.start([{ prompt: "bg2", cwd: "/tmp", session_id: "bg-2" }]);
    if (!started2.ok || !("job_id" in started2)) throw new Error("expected job_id");
    const canceled = reg.cancel(started2.job_id);
    assert.equal(canceled.ok, true);
    assert.equal(kills, 1);

    reg.start([{ prompt: "bg3", cwd: "/tmp", session_id: "bg-3" }]);
    const events: string[] = [];
    const toolsReg: string[] = [];
    let shutdownFn: (() => void) | undefined;
    const fakePi = {
      on: (name: string, fn: () => void) => { events.push(name); if (name === "session_shutdown") shutdownFn = fn; },
      registerTool: (def: { name: string }) => { toolsReg.push(def.name); },
    };
    bp3SubagentExtension(fakePi as unknown as Parameters<typeof bp3SubagentExtension>[0], reg);
    assert.deepEqual(events, ["session_shutdown"]);
    assert.deepEqual(toolsReg, ["bp3_subagent"]);
    shutdownFn?.();
    assert.equal(kills, 2);
  });

  it("stops queued tasks on cancel and kills active sync run() jobs on shutdownAll", async () => {
    let spawned = 0;
    const spawner: SubagentSpawner = (_args, _cwd, sid): SpawnHandle => {
      spawned++;
      let done!: (r: SubagentResult) => void;
      const promise = new Promise<SubagentResult>((resolve) => { done = resolve; });
      return {
        kill: () => done({ session_id: sid, exit_code: 130, final_text: "killed", tokens_in: 0, tokens_out: 0, wall_s: 0 }),
        promise,
      };
    };
    const reg = new SubagentRegistry(spawner, {});
    const started = reg.start(
      [
        { prompt: "t1", cwd: "/tmp", session_id: "q1" },
        { prompt: "t2", cwd: "/tmp", session_id: "q2" },
        { prompt: "t3", cwd: "/tmp", session_id: "q3" },
      ],
      1,
    );
    if (!started.ok || !("job_id" in started)) throw new Error("expected job_id");
    assert.equal(spawned, 1);
    reg.cancel(started.job_id);
    await new Promise((r) => setTimeout(r, 10));
    assert.equal(spawned, 1);

    // Sync run() with queued tasks tracked by shutdownAll() returns dense exit-130 results
    const pendingSync = reg.run(
      [
        { prompt: "sync1", cwd: "/tmp", session_id: "sy1" },
        { prompt: "sync2", cwd: "/tmp", session_id: "sy2" },
        { prompt: "sync3", cwd: "/tmp", session_id: "sy3" },
      ],
      1,
    );
    const killedOnShutdown = reg.shutdownAll();
    assert.equal(killedOnShutdown, 1);
    const syncRes = await pendingSync;
    assert.equal(syncRes.ok, true);
    if (syncRes.ok && "results" in syncRes) {
      assert.deepEqual(syncRes.results.map((r) => r.session_id), ["sy1", "sy2", "sy3"]);
      assert.deepEqual(syncRes.results.map((r) => r.exit_code), [130, 130, 130]);
    }
  });
});
