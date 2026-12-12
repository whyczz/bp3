#!/usr/bin/env bash
# Runnable demo for 2026-12-12-pi-coordinator-subagent:
# Proves coordinator spawn args/env, fail-closed depth cap (depth >= 1 / malformed),
# UTF-8 split-chunk JSONL streaming, and real POSIX process-group grandchild termination.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../../../.." && pwd)"
cd "$ROOT"

echo "== 1. Pure coordinator policy + depth guard + streaming JSONL + real POSIX pgroup tests =="
node --experimental-strip-types --test extensions/bp3/test/subagent.test.ts

echo ""
echo "== 2. Live smoke: depth=0 coordinator vs depth=1 refusal (depth_cap_exceeded) =="
node --experimental-strip-types -e '
import { SubagentRegistry } from "./extensions/bp3/subagent.ts";

const fakeSpawner = (args, cwd, sid, env) => ({
  kill: () => {},
  promise: Promise.resolve({
    session_id: sid,
    exit_code: 0,
    final_text: JSON.stringify({ hasNoExt: args.includes("--no-extensions"), depth: env?.BP3_SUBAGENT_DEPTH, hasBp3Root: Boolean(env?.BP3_ROOT), hasBp3Db: Boolean(env?.BP3_DB) }),
    tokens_in: 1,
    tokens_out: 1,
    wall_s: 0,
  }),
});

const reg0 = new SubagentRegistry(fakeSpawner, {}, { BP3_ROOT: "/parent", BP3_DECIDER: "human", BP3_DB: "/tmp/bp3.sqlite" });
console.log("depth=0 coordinator:", JSON.stringify(await reg0.run([{ mode: "coordinator", cwd: "/tmp/sibling", prompt: "/induct q1", session_id: "demo-coord-1" }])));

const reg1 = new SubagentRegistry(fakeSpawner, {}, { BP3_SUBAGENT_DEPTH: "1" });
console.log("depth=1 coordinator:", JSON.stringify(await reg1.run([{ mode: "coordinator", cwd: "/tmp/sibling", prompt: "/induct q2" }])));
'
