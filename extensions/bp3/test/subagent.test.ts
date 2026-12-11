import { describe, it } from "node:test";
import assert from "node:assert/strict";
import {
  buildPiSpawnArgs,
  computeBriefDigest,
  parsePiJsonLines,
  resolveTierModel,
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

  it("computes MD5 brief_digest matching OCaml Digest.string and rejects tampering", () => {
    const body = "Grade node n1 verbatim.\n";
    const digest = computeBriefDigest(body);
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
});
