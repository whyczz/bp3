#!/usr/bin/env bash
# Demo for 2026-11-29-grade-active-seconds:
# Runs in an isolated mktemp scratch repo (never touches this repo's state).
set -euo pipefail

repo_root=$(cd "$(dirname "$0")/../../../.." && pwd)
bin="$repo_root/_build/default/src/quest/main.exe"
[ -x "$bin" ] || { echo "missing binary: $bin (run make check first)" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-grade-active-demo.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

mkdir -p "$work/repo/bin" "$work/repo/plans" "$work/home" "$work/empty" "$work/agy"
cp "$repo_root/bin/bp3" "$work/repo/bin/"
cp "$repo_root"/plans/*.yaml "$work/repo/plans/"

cd "$work/repo"
git init -q -b master
git config user.email demo@example.com
git config user.name demo
printf '{"version":1,"repo":"demo","lifecycle":"alpha","warden":{"grade_wall_s":300}}\n' > backpack.json
mkdir -p docs/quests/2026-11-29-demo
printf '{"version":1,"quest":"2026-11-29-demo","status":"landed","title":"demo","tldr":"t","bump":"minor","chapters":{"nodes":[]}}\n' > docs/quests/2026-11-29-demo/quest.json
echo base > a.txt
git add . && git commit -qm base

export HOME="$work/home" BP3_DESKS_DIR="$work/desks" BP3_Q_BIN="$bin" BP3_HARNESS=agy BP3_MODEL=gemini-4-flash
bp() { ./bin/bp3 "$@"; }

stamp_ledger() { # $1 node $2 handoff_ts $3 grade_ts
  local lp="docs/quests/2026-11-29-demo/nodes/$1/ledger.jsonl"
  local br="refs/heads/bp3/node/2026-11-29-demo/$1"
  local t0 idx blob t1
  t0=$(git rev-parse "$br"); idx=$(mktemp)
  GIT_INDEX_FILE="$idx" git read-tree "$t0"
  blob=$(git show "$t0:$lp" | jq -c --arg h "$2" --arg g "$3" '
    if .edge == "create" then .ts = "2026-11-29T02:00:00Z"
    elif .edge == "handoff" then .ts = $h
    elif .edge == "grade" then .ts = $g
    else .ts = $g end' | git hash-object -w --stdin)
  GIT_INDEX_FILE="$idx" git update-index --add --cacheinfo "100644,$blob,$lp"
  t1=$(git commit-tree "$(GIT_INDEX_FILE="$idx" git write-tree)" -p "$t0" -m "demo: stamp $1")
  git update-ref "$br" "$t1" "$t0"; rm -f "$idx"
}

plant_metrics() { # $1 node $2 jsonl
  local br="refs/heads/bp3/node/2026-11-29-demo/$1"
  local t0 idx blob t1
  t0=$(git rev-parse "$br"); idx=$(mktemp)
  GIT_INDEX_FILE="$idx" git read-tree "$t0"
  blob=$(printf '%s\n' "$2" | git hash-object -w --stdin)
  GIT_INDEX_FILE="$idx" git update-index --add --cacheinfo "100644,$blob,docs/quests/2026-11-29-demo/nodes/$1/metrics.jsonl"
  t1=$(git commit-tree "$(GIT_INDEX_FILE="$idx" git write-tree)" -p "$t0" -m "demo: metrics $1")
  git update-ref "$br" "$t1" "$t0"; rm -f "$idx"
}

echo "=== 1. Create demo quest with 4 nodes: stalled, longtool, slowact, legacy ==="
bp q c 2026-11-29-demo --type default >/dev/null
sha_stalled=""
sha_longtool=""
for nd in stalled longtool slowact legacy; do
  bp q 2026-11-29-demo c "$nd" >/dev/null
  echo "$nd" >> a.txt && git add a.txt && git commit -qm "feat: $nd"
  sha=$(git rev-parse HEAD)
  bp q 2026-11-29-demo n "$nd" e handoff --commit "$sha" --reason "$nd" >/dev/null
  bp q 2026-11-29-demo n "$nd" e grade --verdict ship --reason "clean" >/dev/null
  case "$nd" in
    stalled) sha_stalled=$sha ;;
    longtool) sha_longtool=$sha ;;
  esac
done

stamp_ledger stalled  "2026-11-29T02:03:00Z" "2026-11-29T02:41:00Z"
stamp_ledger longtool "2026-11-29T03:00:00Z" "2026-11-29T03:05:00Z"

# Stalled transcript: 144s active work + 2048s sleep stall + 38s active work = 2230s wall, 182s active, 123s tool
mkdir -p "$work/agy/c-stalled/.system_generated/logs" "$work/agy/c-longtool/.system_generated/logs"
cat > "$work/agy/c-stalled/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-11-29T02:03:20Z","content":"Grade stalled at ${sha_stalled:0:7} in quest 2026-11-29-demo, cycle 1."}
{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-29T02:03:50Z","model":"gemini-4-flash","input_tokens":100,"cache_read_tokens":0,"output_tokens":10,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\\"make check-full\\""}}]}
{"step_index":2,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"2026-11-29T02:05:30Z","content":"ok"}
{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-29T02:05:44Z","model":"gemini-4-flash","input_tokens":100,"cache_read_tokens":0,"output_tokens":10,"tool_calls":[]}
{"step_index":4,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-29T02:39:52Z","model":"gemini-4-flash","input_tokens":100,"cache_read_tokens":0,"output_tokens":10,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\\"git status\\""}}]}
{"step_index":5,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"2026-11-29T02:40:15Z","content":"ok"}
{"step_index":6,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-29T02:40:30Z","model":"gemini-4-flash","input_tokens":100,"cache_read_tokens":0,"output_tokens":10,"tool_calls":[]}
EOF

# Long legitimate tool call (180s > 120s idle cap): preserved in full (active_s = 200, tool_s = 180)
cat > "$work/agy/c-longtool/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-11-29T03:00:10Z","content":"Grade longtool at ${sha_longtool:0:7} in quest 2026-11-29-demo, cycle 1."}
{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-29T03:00:20Z","model":"gemini-4-flash","input_tokens":100,"cache_read_tokens":0,"output_tokens":10,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\\"make check-full\\""}}]}
{"step_index":2,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"2026-11-29T03:03:20Z","content":"ok"}
{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-29T03:03:30Z","model":"gemini-4-flash","input_tokens":100,"cache_read_tokens":0,"output_tokens":10,"tool_calls":[]}
EOF

echo "=== 2. Scrape metrics & inspect grade.wall_s vs grade.active_s ==="
bp q 2026-11-29-demo metrics scrape --claude-dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$work/agy" >/dev/null
m=$(bp q 2026-11-29-demo metrics r)
echo "$m" | jq '{rollup: {grade_wall_s: .rollup.grade_wall_s, grade_active_s: .rollup.grade_active_s}, stalled: .nodes.stalled.cycles["1"].grade | {wall_s, active_s, tool_s}, longtool: .nodes.longtool.cycles["1"].grade | {wall_s, active_s, tool_s}}'
echo "$m" | jq -e '.nodes.stalled.cycles["1"].grade | .wall_s == 2230 and .active_s == 182 and .tool_s == 123' >/dev/null
echo "$m" | jq -e '.nodes.longtool.cycles["1"].grade | .wall_s == 200 and .active_s == 200 and .tool_s == 180' >/dev/null

# Seed author samples on stalled + longtool, plus slowact (340s active) and legacy (340s wall-only)
plant_metrics slowact '{"metric":"grade.wall_s","quest":"2026-11-29-demo","node":"slowact","cycle":1,"run":"agy:s","model":"gemini-4-flash","value":350.0,"at":"2026-11-29T04:00:00Z","source":"grade-transcripts"}
{"metric":"grade.active_s","quest":"2026-11-29-demo","node":"slowact","cycle":1,"run":"agy:s","model":"gemini-4-flash","value":340.0,"at":"2026-11-29T04:00:00Z","source":"grade-transcripts"}
{"metric":"author.wall_s","quest":"2026-11-29-demo","node":"slowact","cycle":1,"run":"agy:a","model":"gemini-4-pro","value":500.0,"at":"2026-11-29T03:50:00Z","source":"author-window"}
{"metric":"author.active_s","quest":"2026-11-29-demo","node":"slowact","cycle":1,"run":"agy:a","model":"gemini-4-pro","value":480.0,"at":"2026-11-29T03:50:00Z","source":"author-window"}'

plant_metrics legacy '{"metric":"grade.wall_s","quest":"2026-11-29-demo","node":"legacy","cycle":1,"run":"agy:l","model":"gemini-4-flash","value":340.0,"at":"2026-11-29T04:00:00Z","source":"grade-transcripts"}
{"metric":"author.wall_s","quest":"2026-11-29-demo","node":"legacy","cycle":1,"run":"agy:a","model":"gemini-4-pro","value":500.0,"at":"2026-11-29T03:50:00Z","source":"author-window"}'

echo "=== 3. Run bp3 warden: stalled & longtool clean; slowact flags 'grade active'; legacy flags 'grade wall' ==="
w=$(bp warden 2026-11-29-demo --no-sessions)
echo "$w" | jq '[.findings[] | select(.rule == "cycle_outlier" or .rule == "grade_inversion") | {node, rule, observed, threshold}]'
echo "$w" | jq -e 'all(.findings[]; .node != "stalled" or (.rule != "cycle_outlier" and .rule != "grade_inversion"))' >/dev/null
echo "$w" | jq -e 'all(.findings[]; .node != "longtool" or (.rule != "cycle_outlier" and .rule != "grade_inversion"))' >/dev/null
echo "$w" | jq -e 'any(.findings[]; .node == "slowact" and .rule == "cycle_outlier" and .observed == "340s grade active" and .threshold == "> 300s grade active")' >/dev/null
echo "$w" | jq -e 'any(.findings[]; .node == "legacy" and .rule == "cycle_outlier" and .observed == "340s grade wall" and .threshold == "> 300s grade wall")' >/dev/null

echo "demo: ok (stalled=2230s wall / 182s active -> 0 outlier; longtool=180s preserved; slowact=340s active flagged; legacy=340s wall fallback)"
