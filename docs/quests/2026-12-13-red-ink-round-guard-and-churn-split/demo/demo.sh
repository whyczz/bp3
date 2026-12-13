#!/usr/bin/env bash
# Runnable sandbox demo for 2026-12-13-red-ink-round-guard-and-churn-split (#91, #92).
# Uses an isolated temp directory, scratch HOME, and scratch BP3_DB; never mutates the repo or global DB.
set -euo pipefail

root=$(cd "$(dirname "$0")/../../../.." && pwd)
bp3_bin="$root/_build/default/src/quest/main.exe"
if [ ! -x "$bp3_bin" ]; then
  bp3_bin="$root/bin/bp3"
fi
[ -x "$bp3_bin" ] || { echo "FAIL: bp3 binary not found" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME="$work/home"
export BP3_DB="$work/bp3.sqlite"
export BP3_GLOBAL_HOME="$work/home"
export BP3_DESKS_DIR="$work/desks"
mkdir -p "$work/home/.gemini/antigravity-cli/brain" "$work/desks"

repo="$work/demo-repo"
mkdir -p "$repo/plans" "$repo/docs/quests/2026-12-13-qdemo"
cp "$root"/plans/*.yaml "$repo/plans/"
git -C "$repo" init -q -b master
git -C "$repo" config user.email demo@bp3.local
git -C "$repo" config user.name demo
printf '{"version":1,"repo":"demo-repo","lifecycle":"alpha"}\n' > "$repo/backpack.json"
cat > "$repo/docs/quests/2026-12-13-qdemo/quest.json" <<'EOF'
{"version":1,"quest":"2026-12-13-qdemo","status":"proposed","date":"2026-12-13","title":"Demo","tldr":"Demo quest for #91 and #92.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"orig problem","goal":"orig goal","success_picture":["orig sp1","orig sp2"]},"scope":{"in":["orig in1","orig in2"],"out":["shared out"]},"nodes":[{"id":"node-1","title":"Base","tldr":"Land base code.","kind":"code","lane":"micro","intent":"i","output":"app.ml","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
git -C "$repo" add . && git -C "$repo" commit -qm "init"

iso_of() { date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ; }

echo "== 1. Ticket #91: Live non-blocking W_UNRECORDED_ROUNDS warning (0 synthetic ticks) =="
(
  cd "$repo"
  brain="$HOME/.gemini/antigravity-cli/brain"
  mkdir -p "$brain/conv-live/.system_generated/logs" "$brain/conv-cold/.system_generated/logs"

  BP3_SESSION_ID=conv-live "$bp3_bin" red-ink start --quest 2026-12-13-qdemo >/dev/null
  t_now=$(date -u +%s)
  cat > "$brain/conv-live/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_now + 5)))","content":"<USER_REQUEST>\nturn 1\n</USER_REQUEST>"}
{"step_index":2,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_now + 10)))","content":"<USER_REQUEST>\nturn 2\n</USER_REQUEST>"}
{"step_index":3,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_now + 15)))","content":"<USER_REQUEST>\nturn 3\n</USER_REQUEST>"}
{"step_index":4,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_now + 20)))","content":"<USER_REQUEST>\nturn 4\n</USER_REQUEST>"}
EOF

  echo "-- 1a. bp3 red-ink status surfaces W_UNRECORDED_ROUNDS with slice + step_refs --"
  st_json=$(env -u BP3_SESSION_ID "$bp3_bin" red-ink status 2026-12-13-qdemo)
  echo "$st_json" | jq '{current_slice, warnings}'
  jq -e '.ok == true and .warnings[0].code == "W_UNRECORDED_ROUNDS" and .warnings[0].slice == "shape" and .warnings[0].count == 4 and .warnings[0].step_refs == [1,2,3,4]' <<< "$st_json" >/dev/null

  echo "-- 1b. Cold grader transcript never triggers W_UNRECORDED_ROUNDS --"
  cat > "$brain/conv-cold/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_now + 5)))","content":"<USER_REQUEST>\nGrade node-1 [correctness] at abc1234 (full SHA abc1234567890) in quest 2026-12-13-qdemo, cycle 1.\n</USER_REQUEST>"}
{"step_index":2,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_now + 10)))","content":"<USER_REQUEST>\nextra 1\n</USER_REQUEST>"}
{"step_index":3,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_now + 15)))","content":"<USER_REQUEST>\nextra 2\n</USER_REQUEST>"}
{"step_index":4,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_now + 20)))","content":"<USER_REQUEST>\nextra 3\n</USER_REQUEST>"}
EOF
  cold_json=$(BP3_SESSION_ID=conv-cold "$bp3_bin" red-ink status 2026-12-13-qdemo)
  echo "$cold_json" | jq '{current_slice, has_warnings: has("warnings")}'
  jq -e '.ok == true and (has("warnings") | not)' <<< "$cold_json" >/dev/null

  echo "-- 1c. Exploratory pre-Shape-LGTM edit + advance succeeds (exit 0) with 0 synthetic ticks --"
  cat > docs/quests/2026-12-13-qdemo/quest.red-ink.json <<'EOF'
{"version":1,"quest":"2026-12-13-qdemo","status":"proposed","date":"2026-12-13","title":"Demo","tldr":"Demo quest for #91 and #92.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"shaped problem","goal":"shaped goal","success_picture":["shaped sp1","shaped sp2"]},"scope":{"in":["shaped in1","shaped in2"],"out":["shared out"]},"nodes":[{"id":"node-1","title":"Base","tldr":"Land base code.","kind":"code","lane":"micro","intent":"i","output":"app.ml","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
  ticks_before=$(sqlite3 "$BP3_DB" "SELECT COUNT(*) FROM red_ink_events WHERE target_slug='2026-12-13-qdemo' AND kind='tick';")
  adv_json=$(env -u BP3_SESSION_ID "$bp3_bin" red-ink advance 2026-12-13-qdemo --owner-quote "lgtm shape")
  ticks_after=$(sqlite3 "$BP3_DB" "SELECT COUNT(*) FROM red_ink_events WHERE target_slug='2026-12-13-qdemo' AND kind='tick';")
  echo "$adv_json" | jq --argjson tb "$ticks_before" --argjson ta "$ticks_after" '{current_slice, ticks_before: $tb, ticks_after: $ta, warning_code: .warnings[0].code}'
  jq -e '.ok == true and .current_slice == "output" and .warnings[0].code == "W_UNRECORDED_ROUNDS"' <<< "$adv_json" >/dev/null
  [ "$ticks_before" = "$ticks_after" ] || { echo "FAIL: fabricated ticks" >&2; exit 1; }

  echo ""
  echo "== 2. Ticket #92: Pre- vs post-Shape-LGTM baseline churn split with concrete items =="
  echo "-- 2a. Pre-Shape-LGTM exploratory rewrite -> ONLY Minor [pre-shape-lgtm] (#shape), 0 Major --"
  w_pre=$("$bp3_bin" warden 2026-12-13-qdemo --no-sessions)
  echo "$w_pre" | jq '[.findings[] | select(.rule == "red_ink_baseline_rewrite") | {severity, evidence_ref, observed, summary}]'
  jq -e 'any(.findings[]; .rule == "red_ink_baseline_rewrite" and .severity == "minor" and .evidence_ref == "red-ink:2026-12-13-qdemo#shape" and (.observed | contains("[pre-shape-lgtm]"))) and all(.findings[]; (.rule != "red_ink_baseline_rewrite") or (.severity == "minor"))' <<< "$w_pre" >/dev/null

  echo "-- 2b. Late rework AFTER first Shape LGTM -> Major [post-shape-lgtm] (#post-shape) with concrete items --"
  cat > docs/quests/2026-12-13-qdemo/quest.red-ink.json <<'EOF'
{"version":1,"quest":"2026-12-13-qdemo","status":"proposed","date":"2026-12-13","title":"Demo","tldr":"Demo quest for #91 and #92.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"late problem","goal":"late goal","success_picture":["late sp1","late sp2"]},"scope":{"in":["late in1","late in2"],"out":["shared out"]},"nodes":[{"id":"node-1","title":"Base","tldr":"Land base code.","kind":"code","lane":"micro","intent":"i","output":"app.ml","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
  w_post=$("$bp3_bin" warden 2026-12-13-qdemo --no-sessions)
  echo "$w_post" | jq '[.findings[] | select(.rule == "red_ink_baseline_rewrite") | {severity, evidence_ref, observed, summary}]'
  jq -e 'any(.findings[]; .rule == "red_ink_baseline_rewrite" and .severity == "minor" and .evidence_ref == "red-ink:2026-12-13-qdemo#shape") and any(.findings[]; .rule == "red_ink_baseline_rewrite" and .severity == "major" and .evidence_ref == "red-ink:2026-12-13-qdemo#post-shape" and (.observed | contains("[post-shape-lgtm]")) and (.summary | contains("shaped problem") and contains("late problem")))' <<< "$w_post" >/dev/null
)

echo ""
echo "demo: ok"
