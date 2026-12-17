import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { once } from "node:events";
import * as fs from "node:fs";
import * as path from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { NvimFrames, ReviewSession } from "../review.ts";

const saved = Buffer.from("9302b36d617267696e2e7265766965775f73617665649181ad6174746163686d656e745f6964a570726f6265", "hex");

describe("bounded Neovim MessagePack stream", () => {
  it("decodes the real wire shape split at every byte and coalesced with a response", () => {
    const frames = new NvimFrames();
    const seen: unknown[] = [];
    for (const byte of saved) frames.push(Buffer.of(byte), frame => seen.push(frame));
    frames.push(Buffer.concat([saved, Buffer.from("940101c0c3", "hex")]), frame => seen.push(frame));
    const expected = [2, "margin.review_saved", [{ attachment_id: "probe" }]];
    assert.equal(JSON.stringify(seen), JSON.stringify([expected, expected, [1, 1, null, true]]));
  });

  it("refuses size bombs, duplicate fields, malformed UTF-8 and excess nesting before dispatch", () => {
    for (const hex of ["dbffffffff", "ddffffffff", "dfffffffef", "82a16101a16102", "a1ff", "91".repeat(16)]) {
      const frames = new NvimFrames();
      assert.throws(() => frames.push(Buffer.from(hex, "hex"), () => {}), /Invalid Neovim frame/);
    }
  });
});

async function until(ready: () => boolean) {
  for (let i = 0; i < 150; i++) {
    if (ready()) return;
    await delay(20);
  }
  assert.fail("Neovim fixture timed out");
}

// Resolve the installed tool, never the owner's config, process or data store.
function marginRoot() {
  for (const dir of (process.env.PATH ?? "").split(path.delimiter)) {
    const bin = path.join(dir, "margin");
    if (!path.isAbsolute(dir) || !fs.existsSync(bin)) continue;
    const root = path.dirname(path.dirname(fs.realpathSync(bin)));
    if (fs.existsSync(path.join(root, "plugin/margin.lua"))) return root;
  }
  throw new Error("Real Margin plugin required for editor integration");
}

async function editor(run: (socket: string, file: string, expr: (code: string) => string) => Promise<void>) {
  const tmp = fs.mkdtempSync("/tmp/bp3-review-");
  const socket = path.join(tmp, "nvim.sock");
  const file = path.join(tmp, "review.md");
  const env = { ...process.env, MARGIN_DATA_DIR: path.join(tmp, "data"),
    MARGIN_CONFIG: path.join(tmp, "config"), NVIM_LOG_FILE: path.join(tmp, "log") };
  fs.writeFileSync(file, "# Draft\n");
  const flags = ["--headless", "-u", "NONE", "-i", "NONE", "-n"];
  const proc = spawn("nvim", [...flags, "--listen", socket, "--cmd",
    "set rtp^=" + marginRoot().replace(/ /g, "\\ "), file, "-c", "runtime plugin/margin.lua",
    "-c", "set ft=markdown", "-c", "Margin open", "-c", "echo 'READY'"], { env });
  let output = "";
  proc.stderr.on("data", chunk => { output += chunk; });
  const stopped = once(proc, "close");
  function expr(code: string) {
    const result = execFileSync("nvim", [...flags, "--server", socket, "--remote-expr", code],
      { env, encoding: "utf8", timeout: 3000, stdio: ["ignore", "pipe", "pipe"] });
    return result.trim();
  }
  try {
    await until(() => output.includes("READY") || proc.exitCode !== null);
    assert.match(output, /READY/);
    await run(socket, file, expr);
  } finally {
    proc.kill("SIGKILL");
    await stopped;
    fs.rmSync(tmp, { recursive: true, force: true });
  }
}

describe("explicit review binding", () => {
  it("routes real Margin saves to one generation only and rejects a competing binding", async () => {
    await editor(async (socket, file, expr) => {
      const received: string[] = [];
      const a = new ReviewSession(() => received.push("A"));
      const b = new ReviewSession(() => received.push("B"));
      const target = { socket, members: [{ buffer: 1, file }] };
      try {
        const first = await a.bind(target);
        assert.ok(first.channel > 0);
        await assert.rejects(b.bind(target));
        await assert.rejects(a.bind(target));
        expr("execute('write')");
        await until(() => received.length === 1);
        assert.deepEqual(received, ["A"]);
        // Invalid events on the right channel must not tear down a valid route.
        expr(`rpcnotify(${first.channel}, 'margin.review_saved', {'attachment_id':'wrong'})`);
        expr(`rpcnotify(${first.channel}, 'margin.review_saved', {'attachment_id':'${first.id}', 'text':'extra'})`);
        expr(`rpcnotify(${first.channel}, 'margin.review_saved', {'attachment_id':'${first.id}'}, 2)`);
        expr(`rpcnotify(${first.channel}, 'margin.review_saved', {'attachment_id':1.5})`);
        expr(`rpcnotify(${first.channel}, 'other', {'attachment_id':'${first.id}'})`);
        expr("execute('write')");
        await until(() => received.length >= 2);
        assert.deepEqual(received, ["A", "A"]);
        await a.close();
        await a.close();
        await assert.rejects(a.bind(target));
        const second = await b.bind(target);
        assert.notEqual(first.id, second.id);
        expr(`rpcnotify(${second.channel}, 'margin.review_saved', {'attachment_id':'${first.id}'})`);
        expr("execute('write')");
        await until(() => received.length >= 3);
        assert.deepEqual(received, ["A", "A", "B"]);
      } finally {
        await Promise.all([a.close(), b.close()]);
      }
    });
  });

  it("drops pending callbacks at replacement, rejects a changed target and rolls back a partial selection", async () => {
    await editor(async (socket, file, expr) => {
      let calls = 0;
      const session = new ReviewSession(() => { calls++; });
      const member = { buffer: 1, file };
      try {
        await assert.rejects(session.bind({ socket, members: [{ buffer: 1, file: socket }] }));
        await assert.rejects(session.bind({ socket, members: [member, { buffer: 50, file }] }));
        const live = await session.bind({ socket, members: [member] });
        expr("execute('write')"); // synchronous subprocess; socket callback still pending
        await session.detach();
        assert.equal(live.current(), false);
        for (const reason of ["switch", "reload", "fork", "shutdown"]) {
          const next = new ReviewSession(() => { calls++; });
          const pending = next.bind({ socket, members: [member] });
          const rejected = assert.rejects(pending, undefined, reason);
          await next.close();
          await rejected;
        }
        assert.equal(calls, 0);
      } finally {
        await session.close();
      }
    });
  });
});
