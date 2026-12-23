#!/usr/bin/env bash
# Runnable demo for 2026-12-23-warden-fp-precision (#156, #157, #161, #162).
set -euo pipefail
root=$(cd "$(dirname "$0")/../../../.." && pwd)
bin="$root/_build/default/src/quest/main.exe"
[ -x "$bin" ] || { echo "build bp3 first: dune build src/quest/main.exe" >&2; exit 2; }
work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-warden-fp-demo.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
repo="$work/repo"
empty="$work/empty"
agy="$work/agy"
mkdir -p "$repo/plans" "$repo/src" "$repo/docs/quests/2026-12-23-demo" "$empty" "$agy"
cp "$root"/plans/*.yaml "$repo/plans/"
printf '{"version":1,"repo":"warden-demo","lifecycle":"alpha"}\n' > "$repo/backpack.json"
cat > "$repo/docs/quests/2026-12-23-demo/quest.json" <<'JSON'
{"version":1,"quest":"2026-12-23-demo","status":"proposed","title":"Demo","tldr":"Verify Warden precision.","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"n1","title":"n1","kind":"code","intent":"i","output":"src/a.ml","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}
JSON
cd "$repo"
git init -q -b master && git config user.email t@t.t && git config user.name t
echo 'let x = 1' > src/a.ml && git add . && git commit -qm base
export BP3_DB="$work/bp3.sqlite" BP3_ROOT="$repo" BP3_HARNESS=agy BP3_MODEL=gemini-4-neon-high
"$bin" q c 2026-12-23-demo --file docs/quests/2026-12-23-demo/quest.json >/dev/null
git checkout -qb quest/2026-12-23-demo

echo "=== 1. Tickets #156 & #161: production vacuous predicate & FIX mutant advice ==="
echo 'let x = 2' > src/a.ml && git add src/a.ml && git commit -qm c1
"$bin" q 2026-12-23-demo n n1 e handoff --commit "$(git rev-parse HEAD)" --reason "c1" >/dev/null
"$bin" q 2026-12-23-demo n n1 e grade --verdict needs_fix --reason "$(printf 'FINDINGS:\n1. [major] decoder every check succeeds vacuously on an empty array.\n2. [major] rehashed manifest escapes typed boundary. FIX: add a mutant test.')" >/dev/null
echo 'let x = 3' > src/a.ml && git add src/a.ml && git commit -qm c2
"$bin" q 2026-12-23-demo n n1 e handoff --commit "$(git rev-parse HEAD)" --reason "c2" >/dev/null
"$bin" q 2026-12-23-demo n n1 e grade --verdict ship --reason "clean" >/dev/null

echo "=== 2. Ticket #162: additive 100644 Stage A receipts ==="
mkdir -p receipts/batches/demo-grade
printf '{"version":2}\n' > receipts/demo.cast
printf 'pass\n' > receipts/batches/demo-grade/qualification.txt
printf '\x1f\x8b\x08\x00' > receipts/batches/demo-grade/series-hard.jsonl.gz
printf 'deadbeef\n' > receipts/batches/demo-grade/series-hard.sha256
git add receipts && git commit -qm "chore: stage A receipts"
out_clean=$("$bin" warden 2026-12-23-demo --no-sessions --format json)
echo "$out_clean" | jq -e 'all(.findings[]; .rule != "vacuous_test_bounce" and .rule != "post_land_bugfix")' >/dev/null
echo "clean quest findings count: $(echo "$out_clean" | jq '.counts.total') (0 vacuous_test_bounce, 0 post_land_bugfix)"

echo "=== 3. Ticket #162 fail-closed: overwritten receipt fires Major post_land_bugfix ==="
echo 'mutated' >> receipts/demo.cast && git add receipts/demo.cast && git commit -qm "chore: modify receipt"
out_mod=$("$bin" warden 2026-12-23-demo --no-sessions --format json)
echo "$out_mod" | jq -e 'any(.findings[]; .rule == "post_land_bugfix" and .severity == "major")' >/dev/null
echo "modified receipt caught: $(echo "$out_mod" | jq -r '.findings[] | select(.rule=="post_land_bugfix") | .summary')"

echo "=== 4. Ticket #157: 3 distinct red probes (0 findings) vs 3 identical failures (caught) ==="
mkdir -p "$agy/conv-probes/.system_generated/logs" "$agy/conv-stuck/.system_generated/logs"
cat > "$agy/conv-probes/.system_generated/logs/transcript.jsonl" <<'JSONL'
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-23T10:00:00Z","content":"grade probes"}
{"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-23T10:00:01Z","model":"gemini-4-flash","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bash -c 'run probe'\""}}],"input_tokens":100,"output_tokens":10,"cache_read_tokens":0}
{"step_index":3,"source":"TOOL","type":"TOOL_RESULT","status":"ERROR","created_at":"2026-12-23T10:00:02Z","output":"FAIL: test_missing_parent"}
{"step_index":4,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-23T10:00:03Z","model":"gemini-4-flash","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bash -c 'run probe'\""}}],"input_tokens":100,"output_tokens":10,"cache_read_tokens":0}
{"step_index":5,"source":"TOOL","type":"TOOL_RESULT","status":"ERROR","created_at":"2026-12-23T10:00:04Z","output":"FAIL: test_stale_cursor"}
{"step_index":6,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-23T10:00:05Z","model":"gemini-4-flash","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bash -c 'run probe'\""}}],"input_tokens":100,"output_tokens":10,"cache_read_tokens":0}
{"step_index":7,"source":"TOOL","type":"TOOL_RESULT","status":"ERROR","created_at":"2026-12-23T10:00:06Z","output":"FAIL: test_empty_memo"}
JSONL
cat > "$agy/conv-stuck/.system_generated/logs/transcript.jsonl" <<'JSONL'
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-23T10:01:00Z","content":"stuck loop"}
{"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-23T10:01:01Z","model":"gemini-4-flash","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"dune build\""}}],"input_tokens":100,"output_tokens":10,"cache_read_tokens":0}
{"step_index":3,"source":"TOOL","type":"TOOL_RESULT","status":"ERROR","created_at":"2026-12-23T10:01:02Z","output":"Error: Unbound value foo (pid=1001)"}
{"step_index":4,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-23T10:01:03Z","model":"gemini-4-flash","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"dune build\""}}],"input_tokens":100,"output_tokens":10,"cache_read_tokens":0}
{"step_index":5,"source":"TOOL","type":"TOOL_RESULT","status":"ERROR","created_at":"2026-12-23T10:01:04Z","output":"Error: Unbound value foo (pid=2002)"}
{"step_index":6,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-23T10:01:05Z","model":"gemini-4-flash","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"dune build\""}}],"input_tokens":100,"output_tokens":10,"cache_read_tokens":0}
{"step_index":7,"source":"TOOL","type":"TOOL_RESULT","status":"ERROR","created_at":"2026-12-23T10:01:06Z","output":"Error: Unbound value foo (pid=3003)"}
JSONL
out_probes=$("$bin" warden --session conv-probes --dir "$empty" --pi-dir "$empty" --agy-dir "$agy" --format json)
out_stuck=$("$bin" warden --session conv-stuck --dir "$empty" --pi-dir "$empty" --agy-dir "$agy" --format json)
echo "$out_probes" | jq -e 'all(.findings[]; .rule != "tool_retry_loop")' >/dev/null
echo "$out_stuck" | jq -e 'any(.findings[]; .rule == "tool_retry_loop" and .severity == "major")' >/dev/null
echo "distinct red probes: 0 tool_retry_loop; stuck loop caught: $(echo "$out_stuck" | jq -r '.findings[] | select(.rule=="tool_retry_loop") | .summary')"
echo "demo: ok"
