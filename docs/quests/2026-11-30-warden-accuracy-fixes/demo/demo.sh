#!/usr/bin/env bash
# Sandboxed runnable demo for 2026-11-30-warden-accuracy-fixes (Tickets #11 part 2 & #14).
# Exercises:
#   1. Parallel 4x tool errors in one turn (0 tool_retry_loop) vs 3-turn loop (caught)
#   2. Multi-quest session with early mention & >200 prior turns scoped to ledger window
#   3. --after-step pagination refusal (exit 2 E_USAGE) and recovery paging
set -euo pipefail

repo=$(cd "$(dirname "$0")/../../../.." && pwd)
bin="${BP3_Q_BIN:-$repo/_build/default/src/quest/main.exe}"
if [ ! -x "$bin" ]; then
  echo "missing binary: $bin (run: dune build src/quest/main.exe)" >&2
  exit 1
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-demo-warden-accuracy.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

scratch="$work/repo"
mkdir -p "$scratch" "$work/empty"
git -C "$scratch" init -q -b master
git -C "$scratch" config user.email demo@example.com
git -C "$scratch" config user.name demo
cat > "$scratch/backpack.toml" <<'EOF'
version = 1
repo = "demo"
EOF
mkdir -p "$scratch/plans"
cp "$repo/plans/default.yaml" "$scratch/plans/default.yaml"
printf 'hello\n' > "$scratch/README.md"
git -C "$scratch" add -A && git -C "$scratch" commit -qm "init"

bp() { (cd "$scratch" && BP3_ROOT="$scratch" "$bin" "$@"); }
say() { printf '\n==> %s\n' "$1"; }

say "Scenario 1: 4 parallel errors in 1 turn => 0 tool_retry_loop; 3-turn streak => caught"
agy_dir="$work/agy"
mkdir -p "$agy_dir/conv-par/.system_generated/logs" "$agy_dir/conv-loop/.system_generated/logs"

cat > "$scratch/file1.txt" <<'EOF'
v1
EOF
mkdir -p "$scratch/docs/quests/2026-11-30-qpar" "$scratch/docs/quests/2026-11-30-qloop"
printf -- '---\nstatus: landed\nhome_repo: demo\ndate: 2026-11-30\nbump: patch\n---\n# qpar\n' > "$scratch/docs/quests/2026-11-30-qpar/QUEST.md"
printf -- '---\nstatus: landed\nhome_repo: demo\ndate: 2026-11-30\nbump: patch\n---\n# qloop\n' > "$scratch/docs/quests/2026-11-30-qloop/QUEST.md"
git -C "$scratch" add -A && git -C "$scratch" commit -qm "frame qpar and qloop"

# Parallel 4x ERROR in one PLANNER_RESPONSE turn
bp q c 2026-11-30-qpar --type default >/dev/null
bp q 2026-11-30-qpar c n1 --target "n1" >/dev/null
echo a >> "$scratch/file1.txt" && git -C "$scratch" add file1.txt && git -C "$scratch" commit -qm "qpar n1"
sha_par=$(git -C "$scratch" rev-parse HEAD)
bp q 2026-11-30-qpar n n1 e handoff --commit "$sha_par" --reason "n1" >/dev/null
bp q 2026-11-30-qpar n n1 e grade --verdict ship --reason "ok" >/dev/null
now_iso=$(date -u +%Y-%m-%dT%H:%M:%SZ)

cat > "$agy_dir/conv-par/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$now_iso","content":"Grade n1 at ${sha_par:0:7} in quest 2026-11-30-qpar, cycle 1."}
{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"$now_iso","model":"gemini-4-neon-xhigh","input_tokens":500,"output_tokens":50,"cache_read_tokens":0,"tool_calls":[{"name":"edit_file","args":{}},{"name":"edit_file","args":{}},{"name":"edit_file","args":{}},{"name":"edit_file","args":{}}]}
{"step_index":2,"source":"TOOL","type":"GENERIC","status":"ERROR","created_at":"$now_iso","content":"err1"}
{"step_index":3,"source":"TOOL","type":"GENERIC","status":"ERROR","created_at":"$now_iso","content":"err2"}
{"step_index":4,"source":"TOOL","type":"GENERIC","status":"ERROR","created_at":"$now_iso","content":"err3"}
{"step_index":5,"source":"TOOL","type":"GENERIC","status":"ERROR","created_at":"$now_iso","content":"err4"}
{"step_index":6,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"$now_iso","model":"gemini-4-neon-xhigh","input_tokens":600,"output_tokens":40,"cache_read_tokens":0,"tool_calls":[]}
EOF

# Genuine 3-turn sequential error streak
bp q c 2026-11-30-qloop --type default >/dev/null
bp q 2026-11-30-qloop c n1 --target "n1" >/dev/null
echo b >> "$scratch/file1.txt" && git -C "$scratch" add file1.txt && git -C "$scratch" commit -qm "qloop n1"
sha_loop=$(git -C "$scratch" rev-parse HEAD)
bp q 2026-11-30-qloop n n1 e handoff --commit "$sha_loop" --reason "n1" >/dev/null
bp q 2026-11-30-qloop n n1 e grade --verdict ship --reason "ok" >/dev/null

cat > "$agy_dir/conv-loop/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$now_iso","content":"Grade n1 at ${sha_loop:0:7} in quest 2026-11-30-qloop, cycle 1."}
{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"$now_iso","model":"gemini-4-neon-xhigh","input_tokens":500,"output_tokens":50,"cache_read_tokens":0,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\"dune build\""}}]}
{"step_index":2,"source":"TOOL","type":"GENERIC","status":"ERROR","created_at":"$now_iso","content":"err1"}
{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"$now_iso","model":"gemini-4-neon-xhigh","input_tokens":500,"output_tokens":50,"cache_read_tokens":0,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\"dune build\""}}]}
{"step_index":4,"source":"TOOL","type":"GENERIC","status":"ERROR","created_at":"$now_iso","content":"err2"}
{"step_index":5,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"$now_iso","model":"gemini-4-neon-xhigh","input_tokens":500,"output_tokens":50,"cache_read_tokens":0,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\"dune build\""}}]}
{"step_index":6,"source":"TOOL","type":"GENERIC","status":"ERROR","created_at":"$now_iso","content":"err3"}
{"step_index":7,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"$now_iso","model":"gemini-4-neon-xhigh","input_tokens":600,"output_tokens":40,"cache_read_tokens":0,"tool_calls":[]}
EOF

out_par=$(bp warden 2026-11-30-qpar --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$agy_dir")
echo "$out_par" | jq -c '{quest: .quests[0], sessions_scanned, retry_findings: [.findings[] | select(.rule=="tool_retry_loop")]}'
jq -e '([.findings[] | select(.rule=="tool_retry_loop")] | length) == 0' <<< "$out_par" >/dev/null

out_loop=$(bp warden 2026-11-30-qloop --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$agy_dir")
echo "$out_loop" | jq -c '{quest: .quests[0], sessions_scanned, retry_findings: [.findings[] | select(.rule=="tool_retry_loop") | {rule, severity, observed}]}'
jq -e '([.findings[] | select(.rule=="tool_retry_loop")] | length) == 1' <<< "$out_loop" >/dev/null

say "Scenario 2: Shared multi-quest session (>200 prior turns + early mention) scoped to ledger window"
mkdir -p "$scratch/docs/quests/2026-11-30-qmulti"
printf -- '---\nstatus: landed\nhome_repo: demo\ndate: 2026-11-30\nbump: patch\n---\n# qmulti\n' > "$scratch/docs/quests/2026-11-30-qmulti/QUEST.md"
git -C "$scratch" add -A && git -C "$scratch" commit -qm "frame qmulti"
bp q c 2026-11-30-qmulti --type default >/dev/null
bp q 2026-11-30-qmulti c nm --target "nm" >/dev/null
echo c >> "$scratch/file1.txt" && git -C "$scratch" add file1.txt && git -C "$scratch" commit -qm "qmulti nm"
sha_nm=$(git -C "$scratch" rev-parse HEAD)
bp q 2026-11-30-qmulti n nm e handoff --commit "$sha_nm" --reason "nm" >/dev/null
bp q 2026-11-30-qmulti n nm e grade --verdict ship --reason "clean" >/dev/null

now_iso=$(date -u +%Y-%m-%dT%H:%M:%SZ)
now_epoch=$(date -u +%s)
cap_agy="$work/cap-agy"
mkdir -p "$cap_agy/conv-shared/.system_generated/logs"
{
  for idx in $(seq 1 205); do
    min=$(( (idx - 1) / 60 ))
    sec=$(( (idx - 1) % 60 ))
    if [ "$idx" -eq 5 ]; then
      msg="mention docs/quests/2026-11-30-qmulti/QUEST.md early"
    else
      msg="earlier quest turn $idx"
    fi
    printf '{"step_index":%d,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-20T01:%02d:%02dZ","content":"<USER_REQUEST>\\n%s\\n</USER_REQUEST>"}\n' "$idx" "$min" "$sec" "$msg"
  done
  printf '{"step_index":4100,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"%s","content":"<USER_REQUEST>\\nqmulti turn one\\n</USER_REQUEST>"}\n' "$now_iso"
  printf '{"step_index":4120,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"%s","content":"<USER_REQUEST>\\nqmulti turn two\\n</USER_REQUEST>"}\n' "$now_iso"
  printf '{"step_index":4150,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"%s","content":"<USER_REQUEST>\\nqmulti turn three\\n</USER_REQUEST>"}\n' "$now_iso"
} > "$cap_agy/conv-shared/.system_generated/logs/transcript.jsonl"
qs_dir="$(cd "$scratch" && cd "$(git rev-parse --git-common-dir)" && pwd -P)/bp3/quest-sessions"
mkdir -p "$qs_dir"
printf '{"sid":"conv-shared","harness":"agy","phase":"induct","ts":%s}\n' "$now_epoch" > "$qs_dir/2026-11-30-qmulti.jsonl"

out_hl=$(bp warden human-log 2026-11-30-qmulti --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$cap_agy")
echo "$out_hl" | jq -c '{quest, truncated, steps: [.interactions[].step]}'
jq -e '.truncated == false and ([.interactions[].step] == [4100, 4120, 4150])' <<< "$out_hl" >/dev/null

out_cnt=$(bp warden 2026-11-30-qmulti --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$cap_agy")
echo "$out_cnt" | jq -c '{quest: .quests[0], human_turns_count}'
jq -e '.human_turns_count == 3' <<< "$out_cnt" >/dev/null

say "Scenario 3: --after-step refusal (exit 2 E_USAGE) and recovery pagination"
rc=0
err_bad=$(bp warden human-log 2026-11-30-qmulti --after-step -1 2>&1) || rc=$?
echo "refusal rc=$rc output=$err_bad"
[ "$rc" -eq 2 ]
jq -e '.ok == false and .error.code == "E_USAGE"' <<< "$err_bad" >/dev/null

page1=$(bp warden human-log 2026-11-30-qmulti --after-step 4100 --limit 1 --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$cap_agy")
echo "page1: $(echo "$page1" | jq -c '{truncated, steps: [.interactions[].step]}')"
jq -e '.truncated == true and ([.interactions[].step] == [4120])' <<< "$page1" >/dev/null

page2=$(bp warden human-log 2026-11-30-qmulti --after-step 4120 --limit 1 --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$cap_agy")
echo "page2: $(echo "$page2" | jq -c '{truncated, steps: [.interactions[].step]}')"
jq -e '.truncated == false and ([.interactions[].step] == [4150])' <<< "$page2" >/dev/null

printf '\nDEMO OK: all 3 warden-accuracy-fixes scenarios passed.\n'
