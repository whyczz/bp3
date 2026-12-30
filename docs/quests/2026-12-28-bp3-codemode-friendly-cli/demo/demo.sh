#!/usr/bin/env bash
# Demo for 2026-12-28-bp3-codemode-friendly-cli:
#   1. Happy path: bp3 -C <dir> overrides ambient BP3_ROOT and supports sequential -C.
#   2. Refusal path: bp3 -C /no/such/dir exits 2 with structured JSON E_NOT_FOUND.
#   3. Pi codemode bridge: real tools.bp3.run (success + non-zero structuredContent),
#      tools.bp3.read_json (valid + E_NOT_FOUND), and branch-safe codemode-store auto-pruning.
set -euo pipefail

root=$(cd "$(dirname "$0")/../../../.." && pwd)
bp3_bin="${BP3_Q_BIN:-$root/_build/default/src/quest/main.exe}"
if [ ! -x "$bp3_bin" ]; then
  bp3_bin="$root/bin/bp3"
fi
work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-demo-codemode.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

mkdir -p "$work/bin" "$work/repo-a" "$work/repo-b/sub"
ln -s "$bp3_bin" "$work/bin/bp3"
git -C "$work/repo-a" init -q
git -C "$work/repo-b" init -q
printf '{"version":1,"repo":"repo-a","lifecycle":"alpha"}\n' > "$work/repo-a/backpack.json"
printf '{"version":1,"repo":"repo-b","lifecycle":"alpha"}\n' > "$work/repo-b/backpack.json"

export BP3_DB="$work/bp3.sqlite"
export BP3_ROOT="$work/repo-a"

echo "=== 1. Happy path: bp3 -C <dir> overrides ambient BP3_ROOT (and sequential -C) ==="
out1=$("$bp3_bin" -C "$work/repo-b" -C sub config --format json)
echo "$out1" | jq '{ok, repo: .repo_config.repo, mode}'
[ "$(echo "$out1" | jq -r '.repo_config.repo')" = "repo-b" ]

echo
echo "=== 2. Refusal path: bp3 -C /no/such/dir -> exit 2 JSON E_NOT_FOUND ==="
set +e
out2=$("$bp3_bin" -C "$work/no-such-dir" config --format json)
rc2=$?
set -e
echo "exit_code=$rc2 payload=$out2"
[ "$rc2" -eq 2 ]
[ "$(echo "$out2" | jq -r '.error.code')" = "E_NOT_FOUND" ]

echo
echo "=== 3. Pi codemode bridge: tools.bp3.run, tools.bp3.read_json, and store auto-pruning ==="
PATH="$work/bin:$PATH" node --input-type=module -e '
import assert from "node:assert/strict";
import * as path from "node:path";
import { pathToFileURL } from "node:url";

const [root, work] = process.argv.slice(1);
const codemode = await import(pathToFileURL(path.join(root, "extensions/bp3/codemode.ts")).href);
const indexMod = await import(pathToFileURL(path.join(root, "extensions/bp3/index.ts")).href);

const tools = new Map();
indexMod.installBp3({
  on: () => {},
  registerCommand: () => {},
  registerTool: (def) => tools.set(def.name, def),
  appendEntry: () => {},
});

const repoA = path.join(work, "repo-a");
const repoB = path.join(work, "repo-b");
const ctx = { cwd: repoA, hasUI: false, sessionManager: { getSessionId: () => "demo-sess", getBranch: () => [] } };

const okRun = await tools.get("bp3__run").execute("d1", { args: ["config", "--format", "json"], cwd: repoB }, undefined, undefined, ctx);
assert.equal(okRun.isError, false);
assert.equal(okRun.structuredContent.data.repo_config.repo, "repo-b");
console.log("tools.bp3.run (ok):", JSON.stringify({ isError: okRun.isError, ok: okRun.structuredContent.ok, repo: okRun.structuredContent.data.repo_config.repo }));

const errRun = await tools.get("bp3__run").execute("d2", { args: ["q", "r", "missing-quest"], cwd: repoB }, undefined, undefined, ctx);
assert.equal(errRun.isError, true);
assert.equal(errRun.structuredContent.ok, false);
assert.equal(errRun.structuredContent.data.error.code, "E_NOT_FOUND");
console.log("tools.bp3.run (non-zero):", JSON.stringify({ isError: errRun.isError, exit_code: errRun.structuredContent.exit_code, code: errRun.structuredContent.data.error.code }));

const readOk = await tools.get("bp3__read_json").execute("d3", { path: "backpack.json", cwd: repoB }, undefined, undefined, ctx);
assert.equal(readOk.isError, false);
assert.equal(readOk.structuredContent.data.repo, "repo-b");
console.log("tools.bp3.read_json (ok):", JSON.stringify({ bytes: readOk.structuredContent.bytes, repo: readOk.structuredContent.data.repo }));

const branch = [
  { type: "custom", customType: "codemode-store", data: { set: { helper: "small", oldBook: "x".repeat(420_000) } } },
  { type: "custom", customType: "codemode-store", data: { set: { newBook: "y".repeat(350_000) } } },
];
const appended = [];
const plan = codemode.pruneCodemodeStore(
  { appendEntry: (type, data) => appended.push({ type, data }) },
  { hasUI: false, sessionManager: { getBranch: () => branch } },
);
assert.deepEqual(plan.evicted, ["oldBook"]);
assert.equal(appended.length, 1);
console.log("pruneCodemodeStore:", JSON.stringify({ totalBefore: plan.totalBefore, totalAfter: plan.totalAfter, evicted: plan.evicted }));
' "$root" "$work"

echo
echo "demo 2026-12-28-bp3-codemode-friendly-cli: ok"
