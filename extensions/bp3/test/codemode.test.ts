import { describe, it } from "node:test";
import assert from "node:assert/strict";
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import {
  BP3_NAMESPACE,
  CODEMODE_STORE_ENTRY_TYPE,
  MAX_READ_JSON_BYTES,
  formatSynthesizedBp3Command,
  isStoreEntryData,
  parseBp3Stdout,
  planStoreEvictions,
  pruneCodemodeStore,
  readJsonFileBounded,
  registerCodemodeBridge,
  replayStoreBranch,
  validateReadJsonParams,
  validateRunParams,
  type Bp3ExecRequest,
  type Bp3InvocationReport,
} from "../codemode.ts";
import { sanitizeSessionId } from "../index.ts";

describe("bp3 codemode pure helpers", () => {
  it("parseBp3Stdout parses JSON (including bp3 error JSON) and falls back to raw stdout on non-JSON", () => {
    assert.deepEqual(parseBp3Stdout('{"ok":true,"quest":"q1"}\n'), {
      data: { ok: true, quest: "q1" },
      stdout: null,
    });
    assert.deepEqual(parseBp3Stdout('{"ok":false,"error":{"code":"E_DIRTY_TREE"}}'), {
      data: { ok: false, error: { code: "E_DIRTY_TREE" } },
      stdout: null,
    });
    assert.deepEqual(parseBp3Stdout("   \n"), { data: null, stdout: null });
    assert.deepEqual(parseBp3Stdout("bp3 v0.75.0\n"), { data: null, stdout: "bp3 v0.75.0\n" });
  });

  it("formatSynthesizedBp3Command quotes spaces, shell separators, newlines, and mixed quotes for Hooks.tokenize_segment", () => {
    assert.equal(formatSynthesizedBp3Command([]), "bp3");
    assert.equal(formatSynthesizedBp3Command(["q", "r", "my-quest"]), "bp3 q r my-quest");
    assert.equal(
      formatSynthesizedBp3Command(["q", "my-quest", "n", "n1", "e", "handoff", "--reason", "fix spaces & ; | ok"]),
      "bp3 q my-quest n n1 e handoff --reason 'fix spaces & ; | ok'",
    );
    assert.equal(
      formatSynthesizedBp3Command(["q", "r", "--reason", "it's working"]),
      'bp3 q r --reason "it\'s working"',
    );
    assert.equal(
      formatSynthesizedBp3Command(["q", "r", "--reason", `it's a "quoted"\nline`]),
      'bp3 q r --reason "it\'s a  quoted  line"',
    );
    assert.equal(formatSynthesizedBp3Command(["q", "r", ""]), 'bp3 q r ""');
  });

  it("validateRunParams enforces non-empty string[] args, non-empty cwd, and fail-loud timeout_s in [1, 600]", () => {
    const ok = validateRunParams({ args: ["q", "r"], cwd: "sub/desk", timeout_s: 30 }, "/repo");
    assert.equal(ok.ok, true);
    if (ok.ok) {
      assert.deepEqual(ok.args, ["q", "r"]);
      assert.equal(ok.cwd, path.resolve("/repo", "sub/desk"));
      assert.equal(ok.explicitCwd, true);
      assert.equal(ok.timeoutMs, 30_000);
    }

    const def = validateRunParams({ args: ["config"] }, "/repo");
    assert.equal(def.ok, true);
    if (def.ok) {
      assert.equal(def.explicitCwd, false);
      assert.equal(def.timeoutMs, 120_000);
    }

    for (const bad of [
      null,
      {},
      { args: [] },
      { args: ["q", 123] },
      { args: ["q"], cwd: "" },
      { args: ["q"], cwd: 42 },
      { args: ["q"], timeout_s: 0 },
      { args: ["q"], timeout_s: 0.5 },
      { args: ["q"], timeout_s: 601 },
      { args: ["q"], timeout_s: Number.NaN },
      { args: ["q"], timeout_s: "10" },
    ]) {
      const res = validateRunParams(bad, "/repo");
      assert.equal(res.ok, false);
      if (!res.ok) assert.equal(res.code, "E_USAGE");
    }
  });

  it("validateReadJsonParams validates non-empty path and optional cwd", () => {
    const ok = validateReadJsonParams({ path: "quest.json", cwd: "docs/quests/q1" }, "/repo");
    assert.equal(ok.ok, true);
    if (ok.ok) assert.equal(ok.resolvedPath, path.resolve("/repo/docs/quests/q1", "quest.json"));

    for (const bad of [null, {}, { path: "" }, { path: "   " }, { path: "a.json", cwd: "" }]) {
      const res = validateReadJsonParams(bad, "/repo");
      assert.equal(res.ok, false);
      if (!res.ok) assert.equal(res.code, "E_USAGE");
    }
  });
});

describe("bp3 codemode readJsonFileBounded", () => {
  it("reads valid JSON, rejects missing/dir targets (E_NOT_FOUND), oversize >2MiB (E_READ_TOO_LARGE), and bad JSON (E_INVALID_JSON)", () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "bp3-cm-json-"));
    try {
      const okPath = path.join(tmp, "quest.json");
      fs.writeFileSync(okPath, JSON.stringify({ version: 1, quest: "demo" }), "utf8");
      const okRes = readJsonFileBounded(okPath);
      assert.equal(okRes.ok, true);
      if (okRes.ok) {
        assert.equal(okRes.value.path, fs.realpathSync(okPath));
        assert.ok(okRes.value.bytes > 0);
        assert.deepEqual(okRes.value.data, { version: 1, quest: "demo" });
      }

      const missing = readJsonFileBounded(path.join(tmp, "nope.json"));
      assert.equal(missing.ok, false);
      if (!missing.ok) assert.equal(missing.code, "E_NOT_FOUND");

      const dirTarget = readJsonFileBounded(tmp);
      assert.equal(dirTarget.ok, false);
      if (!dirTarget.ok) assert.equal(dirTarget.code, "E_NOT_FOUND");

      const badJson = path.join(tmp, "bad.json");
      fs.writeFileSync(badJson, "{not-valid-json", "utf8");
      const badRes = readJsonFileBounded(badJson);
      assert.equal(badRes.ok, false);
      if (!badRes.ok) assert.equal(badRes.code, "E_INVALID_JSON");

      const bigPath = path.join(tmp, "big.json");
      fs.writeFileSync(bigPath, `"${"x".repeat(MAX_READ_JSON_BYTES + 10)}"`, "utf8");
      const bigRes = readJsonFileBounded(bigPath);
      assert.equal(bigRes.ok, false);
      if (!bigRes.ok) assert.equal(bigRes.code, "E_READ_TOO_LARGE");
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });
});

describe("bp3 codemode-store branch replay and auto-pruner", () => {
  const mkEntry = (data: unknown) => ({ type: "custom", customType: CODEMODE_STORE_ENTRY_TYPE, data });

  it("isStoreEntryData accepts set-only, delete-only, and both; rejects malformed shapes", () => {
    assert.equal(isStoreEntryData({ set: { a: 1 }, delete: [] }), true);
    assert.equal(isStoreEntryData({ set: { a: 1 } }), true);
    assert.equal(isStoreEntryData({ delete: ["a"] }), true);
    assert.equal(isStoreEntryData({}), false);
    assert.equal(isStoreEntryData(null), false);
    assert.equal(isStoreEntryData({ set: [] }), false);
    assert.equal(isStoreEntryData({ delete: [123] }), false);
  });

  it("replayStoreBranch uses Map (immune to prototype keys) and honors deletes + overwrite recency", () => {
    const branch = [
      mkEntry({ set: { toString: "a", constructor: "b", k1: "12345" } }),
      mkEntry({ delete: ["constructor"] }),
      mkEntry({ set: { toString: "updated" } }),
      { type: "custom", customType: "other", data: { set: { ignored: "x" } } },
      mkEntry("malformed"),
    ];
    const map = replayStoreBranch(branch);
    assert.deepEqual([...map.keys()], ["k1", "toString"]);
    assert.equal(map.get("k1"), JSON.stringify("12345").length);
    assert.equal(map.get("toString"), JSON.stringify("updated").length);
  });

  it("planStoreEvictions is a no-op under watermark, evicts oldest >=8K blobs first sparing <8K helpers, and falls back to Pass 2 on tiny-key floods", () => {
    const under = planStoreEvictions([mkEntry({ set: { small: "abc", blob: "x".repeat(20_000) } })]);
    assert.deepEqual(under.evicted, []);

    const overBranch = [
      mkEntry({ set: { helper1: "() => 1", pbook1: "a".repeat(250_000) } }),
      mkEntry({ set: { helper2: "() => 2", pbook2: "b".repeat(250_000) } }),
      mkEntry({ set: { pbook3: "c".repeat(250_000) } }),
    ];
    const plan = planStoreEvictions(overBranch);
    assert.ok(plan.totalBefore > 700_000);
    assert.ok(plan.totalAfter <= 500_000);
    assert.deepEqual(plan.evicted, ["pbook1", "pbook2"]);
    assert.equal(plan.evicted.includes("helper1"), false);
    assert.equal(plan.evicted.includes("helper2"), false);

    // Pass 2 safety net: flood of tiny keys exceeding highWater still reduces to <= target
    const tinySet: Record<string, string> = {};
    for (let i = 0; i < 800; i++) tinySet[`k${i}`] = "z".repeat(1000);
    const flood = planStoreEvictions([mkEntry({ set: tinySet })]);
    assert.ok(flood.totalBefore > 700_000);
    assert.ok(flood.totalAfter <= 500_000);
    assert.ok(flood.evicted.length > 0);
  });

  it("pruneCodemodeStore fails open when appendEntry/getBranch missing and appends delete entry + notifies when over watermark", () => {
    assert.equal(pruneCodemodeStore({}, {} as never), null);

    const appended: Array<{ type: string; data: unknown }> = [];
    const notices: string[] = [];
    const pi = {
      appendEntry: (type: string, data: unknown) => { appended.push({ type, data }); },
    };
    const branch = [
      mkEntry({ set: { helper: "tiny", big1: "a".repeat(400_000), big2: "b".repeat(350_000) } }),
    ];
    const ctx = {
      hasUI: true,
      ui: { notify: (msg: string) => { notices.push(msg); } },
      sessionManager: { getBranch: () => branch },
    };
    const plan = pruneCodemodeStore(pi, ctx);
    assert.ok(plan && plan.evicted.length === 1 && plan.evicted[0] === "big1");
    assert.deepEqual(appended, [{ type: CODEMODE_STORE_ENTRY_TYPE, data: { set: {}, delete: ["big1"] } }]);
    assert.equal(notices.length, 1);
    assert.ok(notices[0].includes("Pruned 1"));
  });
});

describe("bp3 codemode registerCodemodeBridge tool execution", () => {
  it("registers bp3__run and bp3__read_json at exposure='codemode' under namespace 'bp3' and handles success/error/env semantics", async () => {
    type RegisteredTool = {
      name: string;
      exposure?: string;
      namespace?: typeof BP3_NAMESPACE;
      outputSchema?: unknown;
      execute: (id: string, params: unknown, sig: unknown, upd: unknown, ctx: ExtensionContext) => Promise<Record<string, unknown>>;
    };
    const tools = new Map<string, RegisteredTool>();
    const execCalls: Bp3ExecRequest[] = [];
    const hookReports: Bp3InvocationReport[] = [];

    let nextOutcome:
      | { kind: "exited"; exitCode: number; stdout: string; stderr: string }
      | { kind: "exec_error"; detail: string } = {
      kind: "exited",
      exitCode: 0,
      stdout: '{"ok":true,"quest":"q1"}\n',
      stderr: "",
    };

    const fakePi = {
      registerTool: (def: RegisteredTool) => { tools.set(def.name, def); },
    } as unknown as ExtensionAPI;

    registerCodemodeBridge(fakePi, {
      sanitizeSessionId,
      onBp3Result: async (_ctx, report) => { hookReports.push(report); },
      execBp3: async (req) => {
        execCalls.push(req);
        return nextOutcome;
      },
    });

    const runTool = tools.get("bp3__run")!;
    const readTool = tools.get("bp3__read_json")!;
    assert.ok(runTool && readTool);
    assert.equal(runTool.exposure, "codemode");
    assert.equal(readTool.exposure, "codemode");
    assert.equal(runTool.namespace?.name, "bp3");
    assert.equal(readTool.namespace?.name, "bp3");
    assert.ok(runTool.outputSchema && readTool.outputSchema);

    const prevRoot = process.env.BP3_ROOT;
    const prevSid = process.env.PI_SESSION_ID;
    process.env.BP3_ROOT = "/ambient-wrong-root";
    delete process.env.PI_SESSION_ID;
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "bp3-cm-tool-"));
    try {
      const ctx = {
        cwd: tmp,
        sessionManager: { getSessionId: () => "pi-sess-42" },
      } as unknown as ExtensionContext;

      // 1. Success JSON + explicit cwd strips BP3_ROOT + injects PI_SESSION_ID without mutating process.env
      const deskDir = path.join(tmp, "desk");
      fs.mkdirSync(deskDir);
      const r1 = await runTool.execute("t1", { args: ["q", "r", "q1"], cwd: deskDir }, undefined, undefined, ctx);
      assert.equal(r1.isError, false);
      assert.deepEqual(r1.structuredContent, {
        ok: true,
        exit_code: 0,
        data: { ok: true, quest: "q1" },
        stdout: null,
        stderr: null,
      });
      assert.equal(execCalls[0].env.PI_SESSION_ID, "pi-sess-42");
      assert.equal(execCalls[0].env.BP3_ROOT, undefined);
      assert.equal(process.env.BP3_ROOT, "/ambient-wrong-root");
      assert.equal(process.env.PI_SESSION_ID, undefined);
      assert.equal(hookReports[0].cwd, deskDir);
      assert.equal(hookReports[0].command, "bp3 q r q1");

      // 2. Non-zero bp3 JSON error keeps structuredContent AND sets isError: true (red TUI row, resolves in QuickJS)
      nextOutcome = {
        kind: "exited",
        exitCode: 1,
        stdout: '{"ok":false,"error":{"code":"E_DIRTY_TREE"}}\n',
        stderr: "dirty\n",
      };
      const r2 = await runTool.execute("t2", { args: ["q", "q1", "n", "n1", "e", "handoff"] }, undefined, undefined, ctx);
      assert.equal(r2.isError, true);
      assert.deepEqual(r2.structuredContent, {
        ok: false,
        exit_code: 1,
        data: { ok: false, error: { code: "E_DIRTY_TREE" } },
        stdout: null,
        stderr: "dirty",
      });
      // Implicit cwd preserves inherited BP3_ROOT
      assert.equal(execCalls[1].env.BP3_ROOT, "/ambient-wrong-root");

      // 3. Non-JSON raw stdout fallback
      nextOutcome = { kind: "exited", exitCode: 0, stdout: "0.75.0\n", stderr: "" };
      const r3 = await runTool.execute("t3", { args: ["--version"] }, undefined, undefined, ctx);
      assert.equal(r3.isError, false);
      assert.deepEqual(r3.structuredContent, {
        ok: true,
        exit_code: 0,
        data: null,
        stdout: "0.75.0\n",
        stderr: null,
      });

      // 4. Usage error & exec_error omit structuredContent so Pi toScriptValue throws in QuickJS
      const rBadArgs = await runTool.execute("t4", { args: [] }, undefined, undefined, ctx);
      assert.equal(rBadArgs.isError, true);
      assert.equal(rBadArgs.structuredContent, undefined);

      nextOutcome = { kind: "exec_error", detail: "spawn bp3 ENOENT" };
      const rSpawn = await runTool.execute("t5", { args: ["config"] }, undefined, undefined, ctx);
      assert.equal(rSpawn.isError, true);
      assert.equal(rSpawn.structuredContent, undefined);

      // 5. bp3__read_json reads file cleanly and omits structuredContent on error
      const jsonFile = path.join(deskDir, "quest.json");
      fs.writeFileSync(jsonFile, '{"quest":"demo"}', "utf8");
      const jOk = await readTool.execute("t6", { path: "quest.json", cwd: deskDir }, undefined, undefined, ctx);
      assert.equal(jOk.isError, false);
      assert.deepEqual((jOk.structuredContent as { data: unknown }).data, { quest: "demo" });

      const jMiss = await readTool.execute("t7", { path: "missing.json", cwd: deskDir }, undefined, undefined, ctx);
      assert.equal(jMiss.isError, true);
      assert.equal(jMiss.structuredContent, undefined);
    } finally {
      if (prevRoot !== undefined) process.env.BP3_ROOT = prevRoot;
      else delete process.env.BP3_ROOT;
      if (prevSid !== undefined) process.env.PI_SESSION_ID = prevSid;
      else delete process.env.PI_SESSION_ID;
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });
});
