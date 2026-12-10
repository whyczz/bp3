#!/usr/bin/env bash
set -euo pipefail

# Runnable scratch demo for 2026-12-10-warden-thresholds-and-unreadable-warn
# (Tickets #38, #40, #43). Runs 100% in a fresh mktemp -d sandbox; never touches
# this repo or ~/.local/share/bp3/bp3.sqlite.

ROOT="$(cd "$(dirname "$0")/../../../.." && pwd)"
BP3_BIN="$ROOT/_build/default/src/quest/main.exe"
[ -x "$BP3_BIN" ] || { echo "Build bp3 first: dune build src/quest/main.exe" >&2; exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/bp3-demo-warden-thresh.XXXXXX")"
cleanup() {
  chmod -R u+rwx "$WORK" 2>/dev/null || true
  rm -rf -- "$WORK"
}
trap cleanup EXIT

export BP3_DB="$WORK/bp3.sqlite"
export BP3_DESKS_DIR="$WORK/desks"
export BP3_Q_BIN="$BP3_BIN"
export HOME="$WORK/home"

REPO="$WORK/repo"
mkdir -p "$REPO/bin" "$REPO/plans" "$REPO/docs/quests" "$WORK/home" "$WORK/empty"
cp "$ROOT/bin/bp3" "$REPO/bin/bp3"
cp "$ROOT/plans/default.yaml" "$REPO/plans/default.yaml"

git -C "$REPO" init -q -b master
git -C "$REPO" config user.email "demo@bp3.local"
git -C "$REPO" config user.name "bp3-demo"
echo "init" > "$REPO/app.txt"
git -C "$REPO" add . && git -C "$REPO" commit -qm "chore: init demo repo"

bp() { (cd "$REPO" && BP3_ROOT="$REPO" ./bin/bp3 "$@"); }

echo "=== 1. bp3 init-repo inherits role-scaled defaults (warden_grade_wall_s = None) ==="
bp init-repo --lifecycle alpha --lifecycle-note "demo alpha" >/dev/null
cat "$REPO/backpack.json"
jq -e 'has("warden") | not' "$REPO/backpack.json" >/dev/null
git -C "$REPO" add . && git -C "$REPO" commit -qm "chore: bp3 init-repo"

echo ""
echo "=== 2. Ticket #43: W_TRANSCRIPT_UNREADABLE on EACCES (refusal) + recovery ==="
mkdir -p "$REPO/docs/quests/2026-12-10-olap"
cat > "$REPO/docs/quests/2026-12-10-olap/quest.json" <<'EOF'
{"version":1,"quest":"2026-12-10-olap","status":"proposed","date":"2026-12-10","title":"OlapDemo","tldr":"Demo 3-role scaling, 500k agy cap, and unreadable dir warnings.","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"node-olap-5","title":"Olap5","tldr":"Three-role grade node clearing 360s active and 3.43x tokens.","kind":"code","lane":"standard","intent":"i","output":"app.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
git -C "$REPO" add docs/quests/2026-12-10-olap/quest.json && git -C "$REPO" commit -qm "docs: frame olap demo"
bp q c 2026-12-10-olap --file docs/quests/2026-12-10-olap/quest.json >/dev/null

BLOCKED="$WORK/blocked-agy"
mkdir -p "$BLOCKED"
chmod 000 "$BLOCKED"
SCRAPE_WARN="$(bp q 2026-12-10-olap metrics scrape --claude-dir "$WORK/empty" --pi-dir "$WORK/empty" --agy-dir "$BLOCKED")"
WARDEN_TBL="$(bp warden 2026-12-10-olap --format table --dir "$WORK/empty" --pi-dir "$WORK/empty" --agy-dir "$BLOCKED")"
RC_SES=0; SES_ERR="$(bp warden --session latest --dir "$WORK/empty" --pi-dir "$WORK/empty" --agy-dir "$BLOCKED")" || RC_SES=$?
NOSES_OUT="$(bp warden 2026-12-10-olap --no-sessions --dir "$WORK/empty" --pi-dir "$WORK/empty" --agy-dir "$BLOCKED")"
chmod 700 "$BLOCKED"

echo "scrape under chmod 000: $(jq -c '{ok, warnings}' <<< "$SCRAPE_WARN")"
echo "warden table:"
printf '%s\n' "$WARDEN_TBL"
echo "warden --session latest (rc=$RC_SES): $(jq -c '{ok, code: .error.code, warnings: .error.facts.warnings}' <<< "$SES_ERR")"
echo "warden --no-sessions has warnings: $(jq -r 'has("warnings")' <<< "$NOSES_OUT")"
jq -e '.ok == true and .warnings[0].code == "W_TRANSCRIPT_UNREADABLE"' <<< "$SCRAPE_WARN" >/dev/null
grep -q "warning: W_TRANSCRIPT_UNREADABLE" <<< "$WARDEN_TBL"
[ "$RC_SES" -eq 2 ]
jq -e '.error.code == "E_NOT_FOUND" and .error.facts.warnings[0].code == "W_TRANSCRIPT_UNREADABLE"' <<< "$SES_ERR" >/dev/null
jq -e 'has("warnings") | not' <<< "$NOSES_OUT" >/dev/null

SCRAPE_OK="$(bp q 2026-12-10-olap metrics scrape --claude-dir "$WORK/empty" --pi-dir "$WORK/empty" --agy-dir "$BLOCKED")"
echo "recovery after chmod 700 has warnings: $(jq -r 'has("warnings")' <<< "$SCRAPE_OK")"
jq -e '.ok == true and (has("warnings") | not)' <<< "$SCRAPE_OK" >/dev/null

echo ""
echo "=== 3. Tickets #40 & #38: grade.roles=3, 360s/3.43x clear, 497k agy clear, explicit 600s verbatim ==="
echo "olap5" >> "$REPO/app.txt"
git -C "$REPO" add app.txt && git -C "$REPO" commit -qm "feat: node-olap-5"
SHA="$(git -C "$REPO" rev-parse HEAD)"
SHORT="${SHA:0:7}"
bp q 2026-12-10-olap n node-olap-5 e handoff --commit "$SHA" --reason "olap5" >/dev/null
bp q 2026-12-10-olap n node-olap-5 e grade --verdict ship --reason "clean" >/dev/null
sqlite3 "$BP3_DB" "
  UPDATE ledger_events SET ts='2026-12-10T10:00:00Z' WHERE quest='2026-12-10-olap' AND node='node-olap-5' AND edge='create';
  UPDATE ledger_events SET ts='2026-12-10T10:05:00Z' WHERE quest='2026-12-10-olap' AND node='node-olap-5' AND edge='handoff';
  UPDATE ledger_events SET ts='2026-12-10T10:12:00Z' WHERE quest='2026-12-10-olap' AND node='node-olap-5' AND edge='grade';
"

AGY="$WORK/olap-agy"
mkdir -p "$AGY/c-auth/.system_generated/logs" "$AGY/c-corr/.system_generated/logs" "$AGY/c-craft/.system_generated/logs" "$AGY/c-rc/.system_generated/logs"
cat > "$AGY/c-auth/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-10T09:59:00Z","content":"kickoff"}
{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-10T10:00:10Z","model":"gemini-3-pro","input_tokens":10000,"output_tokens":15000,"cache_read_tokens":0,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\"make check\""}}]}
{"step_index":2,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"2026-12-10T10:04:30Z","content":"ok"}
{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-10T10:04:40Z","model":"gemini-3-pro","input_tokens":470000,"output_tokens":20914,"cache_read_tokens":6086,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bp3 q 2026-12-10-olap n node-olap-5 e handoff --commit $SHORT --reason olap5\""}}]}
{"step_index":4,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"2026-12-10T10:04:55Z","content":"{\"ok\":true,\"state\":\"handed_off\"}"}
EOF
cat > "$AGY/c-corr/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-12-10T10:05:10Z","content":"Grade node-olap-5 [correctness] at $SHORT in quest 2026-12-10-olap, cycle 1."}
{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-10T10:06:10Z","model":"gemini-3-pro","input_tokens":1000,"output_tokens":20000,"cache_read_tokens":0,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\"make check-full\""}}]}
{"step_index":2,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"2026-12-10T10:10:10Z","content":"ok"}
{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-10T10:11:10Z","model":"gemini-3-pro","input_tokens":1000,"output_tokens":23085,"cache_read_tokens":0,"tool_calls":[]}
EOF
cat > "$AGY/c-craft/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-12-10T10:05:10Z","content":"Grade node-olap-5 [craft] at $SHORT in quest 2026-12-10-olap, cycle 1."}
{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-10T10:06:00Z","model":"gemini-3-pro","input_tokens":1000,"output_tokens":40000,"cache_read_tokens":0,"tool_calls":[]}
EOF
cat > "$AGY/c-rc/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-12-10T10:05:10Z","content":"Grade node-olap-5 [red-chair] at $SHORT in quest 2026-12-10-olap, cycle 1."}
{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-10T10:06:00Z","model":"gemini-3-pro","input_tokens":1000,"output_tokens":40000,"cache_read_tokens":0,"tool_calls":[]}
EOF

bp q 2026-12-10-olap metrics scrape --claude-dir "$WORK/empty" --pi-dir "$WORK/empty" --agy-dir "$AGY" >/dev/null
MR="$(bp q 2026-12-10-olap metrics r)"
echo "scraped grade metrics: $(jq -c '.nodes["node-olap-5"].cycles["1"].grade | {roles, active_s, tokens_out}' <<< "$MR")"
jq -e '.nodes["node-olap-5"].cycles["1"].grade | .roles == 3 and .active_s == 360 and .tokens_out == 123085' <<< "$MR" >/dev/null

W_OK="$(bp warden 2026-12-10-olap --dir "$WORK/empty" --pi-dir "$WORK/empty" --agy-dir "$AGY")"
echo "warden (3-role default 450s, 497k agy): $(jq -c '{sessions_scanned, counts}' <<< "$W_OK")"
jq -e '.counts.total == 0' <<< "$W_OK" >/dev/null

# Raise context_end to 520k -> context_bloat (> 500k tok (agy)) fires
sed -i '' 's/"input_tokens":470000/"input_tokens":493000/' "$AGY/c-auth/.system_generated/logs/transcript.jsonl"
W_BLOAT="$(bp warden 2026-12-10-olap --dir "$WORK/empty" --pi-dir "$WORK/empty" --agy-dir "$AGY")"
echo "warden (520k agy): $(jq -c '[.findings[] | {rule, observed, threshold}]' <<< "$W_BLOAT")"
jq -e 'any(.findings[]; .rule == "context_bloat" and .threshold == "> 500k tok (agy)")' <<< "$W_BLOAT" >/dev/null

echo ""
echo "demo: ok"
