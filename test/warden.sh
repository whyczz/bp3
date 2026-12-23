#!/usr/bin/env bash
# warden-v0 (cli.1): top-level bp3 warden fixture covering all 12 plugs
# (8 Layer-1 git/repo + 4 Layer-2 session traces), FEEDBACK.md reviewed skip,
# --last N, --all, --no-sessions, empty transcript dirs, --format table,
# E_USAGE/E_NOT_FOUND rc 2, -h rc 0, and read-only git invariants.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=/dev/null
source "$root/test/grade-evidence.sh"
# Each group uses its own DB, repo and clock. Run all groups and join every
# child so a failed assertion cannot be masked by another group's success.
# Bash 3.2 can skip EXIT traps on successful background functions.
# The parent owns the common temporary root until all workers finish.
scratch=$(mktemp -d "${TMPDIR:-/tmp}/bp3-warden.XXXXXX")
trap 'if [ -n "${scratch:-}" ] && [ -d "$scratch" ]; then find "$scratch" -delete; fi' EXIT
warden_setup() {
work=$(mktemp -d "$scratch/group.XXXXXX")

mkdir -p "$work/repo/bin" "$work/repo/plans" "$work/home" "$work/empty" "$work/agy"
export BP3_DESKS_DIR="$work/desks"
cp "$root/bin/bp3" "$work/repo/bin/"
cp "$root/_build/default/src/quest/main.exe" "$work/repo/g-bin"
cp "$root"/plans/*.yaml "$work/repo/plans/"

cd "$work/repo"
git init -q -b master
git config user.email t@t.t
git config user.name t
fixture_policy warden-fx
echo base > a.txt
printf '.bp3/\ng-bin\n' > .gitignore
git add .
git commit -qm base

export BP3_HARNESS=agy BP3_MODEL=gemini-3-pro HOME="$work/home"
export BP3_Q_BIN="$work/repo/g-bin"
unset PI_SESSION_ID
export BP3_DB="$work/bp3.sqlite"
bp() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 "$@"; }
fixture_q() { bp q "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
checks=0
assert() { "$@" || fail "$*"; checks=$((checks + 1)); }
expect_eq() {
  checks=$((checks + 1))
  [ "$2" = "$3" ] || fail "$1: want '$2', got '$3'"
}
iso_of() { date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ; }
}

audit_sessions() {
warden_setup
# Create two active quests so multi_active_quest fires.
mkdir -p docs/quests/2026-11-23-q1 docs/quests/2026-11-23-q2
printf '{"version":1,"quest":"2026-11-23-q1","status":"active","title":"q1","tldr":"t","bump":"patch","chapters":{"nodes":[]}}\n' > docs/quests/2026-11-23-q1/quest.json
printf '{"version":1,"quest":"2026-11-23-q2","status":"active","title":"q2","tldr":"t","bump":"patch","chapters":{"nodes":[]}}\n' > docs/quests/2026-11-23-q2/quest.json
bp q c 2026-11-23-q1 --type default >/dev/null
git add docs/quests
git commit -qm "docs: seed active quests"

# The intentionally empty audit book is not a declarative node contract.
bp q 2026-11-23-q1 c na >/dev/null
bp q 2026-11-23-q1 c nb >/dev/null
bp q c 2026-11-23-q2 --type default >/dev/null

# A misleading minor-only reason triggers the audit; the proof contains a major blocker.
echo c1 >> a.txt && git add a.txt && git commit -qm "na c1"
sha1=$(git rev-parse HEAD)
bp q 2026-11-23-q1 n na e handoff --commit "$sha1" --reason "c1" >/dev/null
fixture_grade fixture_q 2026-11-23-q1 n na e grade --verdict needs_fix --reason "[minor] rename local variable" >/dev/null
fixture_q 2026-11-23-q1 n na r | jq -e '
  .grades[0].reason=="[minor] rename local variable" and
  any(.evidence[0].proof.results[].answer.findings[]; .severity=="major")' >/dev/null

# Cycle 2 of na: bounce on vacuous test -> vacuous_test_bounce
echo c2 >> a.txt && git add a.txt && git commit -qm "na c2"
sha2=$(git rev-parse HEAD)
bp q 2026-11-23-q1 n na e handoff --commit "$sha2" --reason "c2" >/dev/null
fixture_grade fixture_q 2026-11-23-q1 n na e grade --verdict needs_fix --reason "[major] test stays green under mutation" >/dev/null

# Cycle 3 of na: author window with planted Layer-2 anomalies (tool_retry_loop,
# full_gate_in_author, context_bloat >500k agy, mid-node human_steer).
sleep 1
t_prev=$(date -u +%Y-%m-%dT%H:%M:%S)
echo c3 >> a.txt && git add a.txt && git commit -qm "na c3"
sha3=$(git rev-parse HEAD)
short3=${sha3:0:7}
bp q 2026-11-23-q1 n na e handoff --commit "$sha3" --reason "c3" >/dev/null

# Build fake agy author transcript stamped inside c3's author window [grade_c2 .. handoff_c3].
auth_dir="$work/agy/conv-author/.system_generated/logs"
mkdir -p "$auth_dir"
{
  # Kickoff prompt before c3 window (index 0, dropped by assign)
  printf '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-20T00:00:00Z","content":"kickoff quest"}\n'
  # 3 consecutive failing tool calls -> tool_retry_loop
  printf '{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%s.100Z","model":"gemini-3-pro","tool_calls":[{"name":"run_command","args":{"CommandLine":"\\"dune build\\""}}],"input_tokens":10000,"output_tokens":50,"cache_read_tokens":1000}\n' "$t_prev"
  printf '{"step_index":2,"source":"TOOL","type":"GENERIC","status":"ERROR","created_at":"%s.150Z","content":"err1"}\n' "$t_prev"
  printf '{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%s.200Z","model":"gemini-3-pro","tool_calls":[{"name":"run_command","args":{"CommandLine":"\\"dune build\\""}}],"input_tokens":10000,"output_tokens":50,"cache_read_tokens":1000}\n' "$t_prev"
  printf '{"step_index":4,"source":"TOOL","type":"GENERIC","status":"ERROR","created_at":"%s.250Z","content":"err2"}\n' "$t_prev"
  printf '{"step_index":5,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%s.300Z","model":"gemini-3-pro","tool_calls":[{"name":"run_command","args":{"CommandLine":"\\"dune build\\""}}],"input_tokens":10000,"output_tokens":50,"cache_read_tokens":1000}\n' "$t_prev"
  printf '{"step_index":6,"source":"TOOL","type":"GENERIC","status":"ERROR","created_at":"%s.350Z","content":"err3"}\n' "$t_prev"
  # 2x make check-full -> full_gate_in_author
  printf '{"step_index":7,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%s.400Z","model":"gemini-3-pro","tool_calls":[{"name":"run_command","args":{"CommandLine":"\\"make check-full\\""}}],"input_tokens":20000,"output_tokens":50,"cache_read_tokens":1000}\n' "$t_prev"
  printf '{"step_index":8,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"%s.450Z","content":"ok"}\n' "$t_prev"
  printf '{"step_index":9,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%s.500Z","model":"gemini-3-pro","tool_calls":[{"name":"run_command","args":{"CommandLine":"\\"make check-full\\""}}],"input_tokens":30000,"output_tokens":50,"cache_read_tokens":1000}\n' "$t_prev"
  printf '{"step_index":10,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"%s.550Z","content":"ok"}\n' "$t_prev"
  # Mid-node human steer -> human_steer
  printf '{"step_index":11,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"%s.600Z","content":"mid-node steer fix"}\n' "$t_prev"
  # Handoff cast with context_end > 500k -> context_bloat (agy limit)
  printf '{"step_index":12,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%s.700Z","model":"gemini-3-pro","tool_calls":[{"name":"run_command","args":{"CommandLine":"\\"./bin/bp3 q 2026-11-23-q1 n na e handoff --commit %s --reason c3\\""}}],"input_tokens":510000,"output_tokens":100,"cache_read_tokens":10000}\n' "$t_prev" "$short3"
  printf '{"step_index":13,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"%s.750Z","content":"{\\"ok\\":true,\\"state\\":\\"handed_off\\"}"}\n' "$t_prev"
} > "$auth_dir/transcript.jsonl"

# Grade transcript for na c3: wall_s = 0.8s (within 1s window) and grade.tokens_out = 30000 (>25k floor) > author.tokens_out = 350 -> grade_inversion
t_grade=$(date -u +%Y-%m-%dT%H:%M:%S)
grade_dir="$work/agy/conv-grade/.system_generated/logs"
mkdir -p "$grade_dir"
{
  printf '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"%s.100Z","content":"Grade na at %s in quest 2026-11-23-q1, cycle 3."}\n' "$t_grade" "$short3"
  printf '{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%s.800Z","model":"gemini-3-pro","tool_calls":[],"input_tokens":10000,"output_tokens":30000,"cache_read_tokens":1000}\n' "$t_grade"
} > "$grade_dir/transcript.jsonl"

# Leave a grade-* desk open on na after landing -> desk_leak
bp harness desk prepare 2026-11-23-q1 na --run grade-na-c3-a9 --commit "$sha3" >/dev/null
fixture_grade fixture_q 2026-11-23-q1 n na e grade --verdict ship --reason "clean" >/dev/null

# Node nb: landed with zero metrics -> coverage_gap
echo nb1 >> a.txt && git add a.txt && git commit -qm "nb c1"
sha_nb=$(git rev-parse HEAD)
bp q 2026-11-23-q1 n nb e handoff --commit "$sha_nb" --reason "nb" >/dev/null
fixture_grade fixture_q 2026-11-23-q1 n nb e grade --verdict ship --reason "clean" >/dev/null

# Scrape metrics so na has grade + author samples (grade_inversion) and nb has 0 (coverage_gap).
bp q 2026-11-23-q1 metrics scrape --claude-dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$work/agy" >/dev/null

# Plant a status-only demo/ commit after final node_fin -> must NOT fire post_land_bugfix
mkdir -p docs/quests/2026-11-23-q1/demo
printf '#!/usr/bin/env bash\necho demo\n' > docs/quests/2026-11-23-q1/demo/demo.sh
git add docs/quests/2026-11-23-q1/demo/demo.sh && git commit -qm "docs(warden): add landing demo"
out_demo_only=$(bp warden 2026-11-23-q1 --no-sessions)
assert jq -e 'all(.findings[]; .rule != "post_land_bugfix")' <<< "$out_demo_only" >/dev/null

# Plant a non-status post-land bugfix commit after final node_fin -> post_land_bugfix
echo hotfix >> a.txt && git add a.txt && git commit -qm "fix: post-land bugfix"

mv backpack.json "$work/approved-manifest"
# Snapshot git refs & status to assert 100% read-only execution.
refs_before=$(git show-ref)
status_before=$(git status --porcelain)

# 1. Full two-layer quest audit: all 12 rules + missing_repo_config + W_NO_REPO_CONFIG fire!
out=$(bp warden 2026-11-23-q1 --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$work/agy")
assert jq -e '.ok == true and .scope == "quest"' <<< "$out" >/dev/null
assert jq -e '.warnings[0].code == "W_NO_REPO_CONFIG"' <<< "$out" >/dev/null
assert jq -e 'any(.findings[]; .rule == "missing_repo_config" and .severity == "minor" and .evidence_ref == "repo:backpack.json")' <<< "$out" >/dev/null
assert jq -e '.sessions_scanned >= 2' <<< "$out" >/dev/null
for rule in multi_active_quest cycle_outlier minor_only_bounce vacuous_test_bounce \
            grade_inversion coverage_gap desk_leak post_land_bugfix \
            tool_retry_loop full_gate_in_author context_bloat human_steer; do
  # shellcheck disable=SC2016  # $r is a jq --arg variable, not a shell expansion
  assert jq -e --arg r "$rule" 'any(.findings[]; .rule == $r and (.observed | length > 0) and (.threshold | length > 0) and (.evidence_ref | length > 0) and (.summary | length > 0))' <<< "$out" >/dev/null
done
assert jq -e '.counts.total == (.findings | length) and .counts.by_layer.git > 0 and .counts.by_layer.session > 0' <<< "$out" >/dev/null

# Read-only guarantee: refs & status untouched.
expect_eq "git refs unchanged" "$refs_before" "$(git show-ref)"
expect_eq "git status unchanged" "$status_before" "$(git status --porcelain)"

# 2. --no-sessions runs Layer 1 only with sessions_scanned = 0
out_nos=$(bp warden 2026-11-23-q1 --no-sessions)
assert jq -e '.ok == true and .sessions_scanned == 0 and .counts.by_layer.session == 0 and .counts.by_layer.git >= 8' <<< "$out_nos" >/dev/null

# 3. Empty transcript dirs degrade cleanly to sessions_scanned = 0, exit 0
out_empty=$(bp warden 2026-11-23-q1 --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$work/empty")
assert jq -e '.ok == true and .sessions_scanned == 0 and .counts.by_layer.session == 0' <<< "$out_empty" >/dev/null

# 4. --format table prints readable table, exit 0
tbl=$(bp warden 2026-11-23-q1 --no-sessions --format table)
assert grep -qF "RULE" <<< "$tbl"
assert grep -qF "OBSERVED" <<< "$tbl"
assert grep -qF "cycle_outlier" <<< "$tbl"

# 5. feedback.json skip on bare bp3 warden vs --all vs explicit <quest> vs --last N
printf '{"version":1,"quest":"2026-11-23-q1","date":"2026-11-23"}\n' > docs/quests/2026-11-23-q1/feedback.json
mkdir -p docs/quests/2026-11-23-q3
printf '{"version":1,"quest":"2026-11-23-q3","status":"landed","title":"q3","tldr":"t","bump":"patch","chapters":{"nodes":[]}}\n' > docs/quests/2026-11-23-q3/quest.json
bp q c 2026-11-23-q3 --type default >/dev/null

out_bare=$(bp warden --no-sessions)
assert jq -e '.ok == true and .scope == "repo"' <<< "$out_bare" >/dev/null
assert jq -e '(.quests | index("2026-11-23-q1")) == null and (.quests | index("2026-11-23-q2")) != null and (.quests | index("2026-11-23-q3")) != null' <<< "$out_bare" >/dev/null

out_all=$(bp warden --all --no-sessions)
assert jq -e '(.quests | index("2026-11-23-q1")) != null and (.quests | index("2026-11-23-q2")) != null and (.quests | index("2026-11-23-q3")) != null' <<< "$out_all" >/dev/null

out_explicit=$(bp warden 2026-11-23-q1 --no-sessions)
assert jq -e '.scope == "quest" and .quests == ["2026-11-23-q1"]' <<< "$out_explicit" >/dev/null

out_last1=$(bp warden --last 1 --no-sessions)
assert jq -e '.quests == ["2026-11-23-q3"]' <<< "$out_last1" >/dev/null

# 6. Refusal paths: exit 2 with E_USAGE / E_NOT_FOUND
rc=0
err_flag=$(bp warden --bad-flag 2>&1) || rc=$?
expect_eq "bad flag rc" "2" "$rc"
assert jq -e '.ok == false and .error.code == "E_USAGE"' <<< "$err_flag" >/dev/null

rc=0
err_unk=$(bp warden no-such-quest 2>&1) || rc=$?
expect_eq "unknown quest rc" "2" "$rc"
assert jq -e '.ok == false and .error.code == "E_NOT_FOUND"' <<< "$err_unk" >/dev/null

rc=0
err_both=$(bp warden 2026-11-23-q1 --all 2>&1) || rc=$?
expect_eq "quest + --all rc" "2" "$rc"
assert jq -e '.ok == false and .error.code == "E_USAGE"' <<< "$err_both" >/dev/null

# 7. -h prints docstring on stdout, exit 0
help_out=$(bp warden -h)
assert grep -qF "bp3 warden" <<< "$help_out"
assert grep -qF -- "--no-sessions" <<< "$help_out"

# 8. manifest.2: adding backpack.json clears missing_repo_config & W_NO_REPO_CONFIG and honors warden.grade_wall_s
mv "$work/approved-manifest" backpack.json
git add docs/quests && git commit -qm "docs: frame q3 and q1 feedback"
bp q 2026-11-23-q3 c nslow >/dev/null
echo slow1 >> a.txt && git add a.txt && git commit -qm "nslow c1"
sha_ns=$(git rev-parse HEAD)
bp q 2026-11-23-q3 n nslow e handoff --commit "$sha_ns" --reason "nslow" >/dev/null
fixture_grade fixture_q 2026-11-23-q3 n nslow e grade --verdict ship --reason "clean" >/dev/null
# Plant a 450s grade.wall_s sample on nslow in SQLite so we test the threshold without sleeping 450s
sqlite3 "$BP3_DB" "
  INSERT INTO metrics(repo_id,quest,node,ts,metric,value_json,unit,cycle,run_id,harness,model)
  SELECT repo_id,'2026-11-23-q3','nslow','2026-11-25T10:07:30Z','grade.wall_s','450.0','s',1,'agy:c1','grade-transcripts','gemini-3-pro'
  FROM nodes WHERE quest='2026-11-23-q3' AND node='nslow';
"
mv backpack.json "$work/approved-manifest"
# Without backpack.json (default 300s): 450s grade wall fires cycle_outlier
out_def=$(bp warden 2026-11-23-q3 --no-sessions)
assert jq -e 'any(.findings[]; .rule == "cycle_outlier" and .node == "nslow")' <<< "$out_def" >/dev/null
# With backpack.json grade_wall_s = 600: clears missing_repo_config, W_NO_REPO_CONFIG, and 450s cycle_outlier
printf '{"version":1,"repo":"warden-fx","lifecycle":"alpha","execution":{"gate":"./fixture-gate"},"warden":{"grade_wall_s":600}}\n' > backpack.json
out_cfg=$(bp warden 2026-11-23-q3 --no-sessions)
assert jq -e '(has("warnings") | not) and all(.findings[]; .rule != "missing_repo_config" and .rule != "cycle_outlier")' <<< "$out_cfg" >/dev/null
# With grade_wall_s = 400: 450s grade wall fires cycle_outlier with > 400s threshold
printf '{"version":1,"repo":"warden-fx","lifecycle":"alpha","execution":{"gate":"./fixture-gate"},"warden":{"grade_wall_s":400}}\n' > backpack.json
out_400=$(bp warden 2026-11-23-q3 --no-sessions)
assert jq -e 'any(.findings[]; .rule == "cycle_outlier" and .node == "nslow" and .threshold == "> 400s grade wall")' <<< "$out_400" >/dev/null

# 9. dag-contracts kinds.1 + warden-planned-gates gate.1: human-gate approval does NOT trip human_steer and surfaces in planned_gates[]
bp q 2026-11-23-q3 c ngate --kind human-gate >/dev/null
BP3_DECIDER=human bp q 2026-11-23-q3 n ngate e approve --reason "go with option B" >/dev/null
out_gate=$(bp warden 2026-11-23-q3 --no-sessions)
assert jq -e 'all(.findings[]; .rule != "human_steer")' <<< "$out_gate" >/dev/null
assert jq -e 'any(.planned_gates[]; .quest == "2026-11-23-q3" and .node == "ngate" and .kind == "human-gate" and .cycle == 1 and .reason == "go with option B")' <<< "$out_gate" >/dev/null

# Clean quest with only an approved human-gate -> 0 findings and table shows "(1 planned gate)"
mkdir -p docs/quests/2026-11-26-qgate
printf '{"version":1,"quest":"2026-11-26-qgate","status":"proposed","title":"qgate","tldr":"t","bump":"patch","chapters":{"nodes":[]}}\n' > docs/quests/2026-11-26-qgate/quest.json
bp q c 2026-11-26-qgate --type default >/dev/null
bp q 2026-11-26-qgate c av-gate --kind human-gate >/dev/null
BP3_DECIDER=human bp q 2026-11-26-qgate n av-gate e approve --reason "AV approved" >/dev/null
printf '{"version":1,"quest":"2026-11-23-q1","status":"landed","title":"q1","tldr":"t","bump":"patch","chapters":{"nodes":[]}}\n' > docs/quests/2026-11-23-q1/quest.json
printf '{"version":1,"quest":"2026-11-23-q2","status":"landed","title":"q2","tldr":"t","bump":"patch","chapters":{"nodes":[]}}\n' > docs/quests/2026-11-23-q2/quest.json
sqlite3 "$BP3_DB" "UPDATE quests SET status='landed' WHERE slug IN ('2026-11-23-q1','2026-11-23-q2','2026-11-23-q3');"
out_qgate=$(bp warden 2026-11-26-qgate --no-sessions)
assert jq -e '.ok == true and (.findings | length) == 0 and (.planned_gates | length) == 1 and .planned_gates[0].node == "av-gate" and .planned_gates[0].reason == "AV approved"' <<< "$out_qgate" >/dev/null
tbl_qgate=$(bp warden 2026-11-26-qgate --no-sessions --format table)
assert grep -qF "(1 planned gate)" <<< "$tbl_qgate"

# 10. gate.1: proposed quest with quest.json only (no bp3 q c yet) succeeds cleanly
mkdir -p docs/quests/2026-11-26-qproposed
printf '{"version":1,"quest":"2026-11-26-qproposed","status":"proposed","title":"qproposed","tldr":"t","bump":"patch","chapters":{"nodes":[]}}\n' > docs/quests/2026-11-26-qproposed/quest.json
out_prop=$(bp warden 2026-11-26-qproposed --no-sessions)
assert jq -e '.ok == true and .scope == "quest" and .quests == ["2026-11-26-qproposed"] and (.findings | length) == 0 and (.planned_gates | length) == 0 and .human_turns_count == 0' <<< "$out_prop" >/dev/null

# 11. session.2: bp3 warden human-log (<quest> via durable log & retroactive scan, --session latest, --phase, --limit) + query + --session audit
hl_agy="$work/hl-agy"
mkdir -p "$hl_agy/conv-redink/.system_generated/logs" "$hl_agy/conv-retro/.system_generated/logs"
cat > "$hl_agy/conv-redink/.system_generated/logs/transcript.jsonl" <<'EOF'
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-27T10:00:05Z","content":"let's red-ink qproposed"}
{"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-27T10:00:10Z","model":"gemini-3-pro","tool_calls":[{"name":"ask_question","args":{"questions":"[{\"question\":\"Kill --planned?\"}]"}}],"input_tokens":500,"output_tokens":50,"cache_read_tokens":100}
{"step_index":3,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-11-27T10:00:20Z","content":"Created At: 2026-11-27\nCompleted At: 2026-11-27\nA1: Yes kill --planned"}
{"step_index":4,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-27T10:05:00Z","content":"now start inducting"}
EOF
# Retroactive session (not in quest-sessions log, mentions docs/quests/2026-11-26-qproposed/)
sleep 1
cat > "$hl_agy/conv-retro/.system_generated/logs/transcript.jsonl" <<'EOF'
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-27T11:00:00Z","content":"please inspect docs/quests/2026-11-26-qproposed/QUEST.md"}
{"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-27T11:00:05Z","model":"gemini-3-pro","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"dune build\""}}],"input_tokens":500,"output_tokens":20,"cache_read_tokens":0}
{"step_index":3,"source":"TOOL","type":"GENERIC","status":"ERROR","created_at":"2026-11-27T11:00:06Z","content":"err1"}
{"step_index":4,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-27T11:00:07Z","model":"gemini-3-pro","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"dune build\""}}],"input_tokens":500,"output_tokens":20,"cache_read_tokens":0}
{"step_index":5,"source":"TOOL","type":"GENERIC","status":"ERROR","created_at":"2026-11-27T11:00:08Z","content":"err2"}
{"step_index":6,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-27T11:00:09Z","model":"gemini-3-pro","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"dune build\""}}],"input_tokens":500,"output_tokens":20,"cache_read_tokens":0}
{"step_index":7,"source":"TOOL","type":"GENERIC","status":"ERROR","created_at":"2026-11-27T11:00:10Z","content":"err3"}
EOF

# Seed durable SQLite quest_sessions row ONLY for conv-redink (red-ink at 10:00:00Z, induct at 10:04:00Z)
t_ri=$(date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "2026-11-27T10:00:00Z" "+%s" 2>/dev/null || date -u -d "2026-11-27T10:00:00Z" "+%s")
t_in=$(date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "2026-11-27T10:04:00Z" "+%s" 2>/dev/null || date -u -d "2026-11-27T10:04:00Z" "+%s")
repo_id=$(sqlite3 "$BP3_DB" "SELECT repo_id FROM repos LIMIT 1;")
sqlite3 "$BP3_DB" "INSERT INTO quest_sessions (repo_id, quest, session_id, harness, first_seen_at, last_seen_at, phases_json) VALUES ($repo_id, '2026-11-26-qproposed', 'conv-redink', 'agy', '2026-11-27T10:00:00Z', '2026-11-27T10:04:00Z', '[{\"phase\":\"red-ink\",\"ts\":$t_ri},{\"phase\":\"induct\",\"ts\":$t_in}]');"

# Default bp3 warden counts human_turns_count from O(1) durable log ONLY (3 turns in conv-redink, not retro)
out_w_fast=$(bp warden 2026-11-26-qproposed --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$hl_agy")
assert jq -e '.ok == true and .human_turns_count == 3' <<< "$out_w_fast" >/dev/null

# human-log <quest> unions durable log + retroactive scan (4 turns across 2 sessions)
out_hl=$(bp warden human-log 2026-11-26-qproposed --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$hl_agy")
assert jq -e '.ok == true and .scope == "quest" and .quest == "2026-11-26-qproposed" and (.sessions | length) == 2 and (.interactions | length) == 4 and .truncated == false' <<< "$out_hl" >/dev/null
assert jq -e 'any(.interactions[]; .source == "ask_question" and .phase == "red-ink" and (.human_said | contains("Yes kill --planned")))' <<< "$out_hl" >/dev/null
assert jq -e 'any(.interactions[]; .phase == "induct" and .human_said == "now start inducting")' <<< "$out_hl" >/dev/null

# --phase red-ink filters strictly to red-ink turns (2 turns)
out_hl_ri=$(bp warden human-log 2026-11-26-qproposed --phase red-ink --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$hl_agy")
assert jq -e '(.interactions | length) == 2 and all(.interactions[]; .phase == "red-ink")' <<< "$out_hl_ri" >/dev/null

# --limit 1 sets truncated = true + --format table renders cleanly
out_hl_lim=$(bp warden human-log 2026-11-26-qproposed --limit 1 --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$hl_agy")
assert jq -e '(.interactions | length) == 1 and .truncated == true' <<< "$out_hl_lim" >/dev/null
tbl_hl=$(bp warden human-log 2026-11-26-qproposed --limit 1 --format table --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$hl_agy")
assert grep -qF "HUMAN SAID" <<< "$tbl_hl"
assert grep -qF "truncated" <<< "$tbl_hl"

# Standalone --session latest picks conv-retro (newer mtime) for human-log, query, and bp3 warden --session
out_hl_lat=$(bp warden human-log --session latest --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$hl_agy")
assert jq -e '.ok == true and .scope == "session" and .session_id == "conv-retro" and (.interactions | length) == 1' <<< "$out_hl_lat" >/dev/null

out_ws=$(bp warden --session latest --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$hl_agy")
assert jq -e '.ok == true and .scope == "session" and (.quests | length) == 0 and .human_turns_count == 1 and any(.findings[]; .rule == "tool_retry_loop") and all(.findings[]; .rule != "human_steer")' <<< "$out_ws" >/dev/null

out_q=$(bp warden query conv-redink --around 3 --window 1 --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$hl_agy")
assert jq -e '.ok == true and .session_id == "conv-redink" and .around == 3 and .window == 1 and (.steps | length) == 3 and any(.steps[]; .step == 3 and (.text | contains("Yes kill --planned")))' <<< "$out_q" >/dev/null
tbl_q=$(bp warden query latest --around 1 --window 1 --format table --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$hl_agy")
assert grep -qF "conv-retro" <<< "$tbl_q"
assert grep -qF "#1 [user]" <<< "$tbl_q"

# Refusal paths for human-log and query
rc=0
err_q_no_ar=$(bp warden query latest 2>&1) || rc=$?
expect_eq "query missing --around rc" "2" "$rc"
assert jq -e '.ok == false and .error.code == "E_USAGE"' <<< "$err_q_no_ar" >/dev/null

rc=0
err_hl_both=$(bp warden human-log 2026-11-26-qproposed --session latest 2>&1) || rc=$?
expect_eq "human-log quest+--session rc" "2" "$rc"
assert jq -e '.ok == false and .error.code == "E_USAGE"' <<< "$err_hl_both" >/dev/null

rc=0
err_hl_ph=$(bp warden human-log 2026-11-26-qproposed --phase bogus 2>&1) || rc=$?
expect_eq "human-log bad phase rc" "2" "$rc"
assert jq -e '.ok == false and .error.code == "E_USAGE"' <<< "$err_hl_ph" >/dev/null

rc=0
err_q_nf=$(bp warden query no-such-session --around 1 --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$hl_agy" 2>&1) || rc=$?
expect_eq "query unknown session rc" "2" "$rc"
assert jq -e '.ok == false and .error.code == "E_NOT_FOUND"' <<< "$err_q_nf" >/dev/null

# 12. Multi-quest session bounding: pre-quest chatter hours earlier is excluded from quest human-log
mq_agy="$work/mq-agy"
mkdir -p "$mq_agy/conv-multi/.system_generated/logs"
cat > "$mq_agy/conv-multi/.system_generated/logs/transcript.jsonl" <<'EOF'
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-27T08:00:00Z","content":"<USER_REQUEST>\nearlier unrelated quest\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\ntime\n</ADDITIONAL_METADATA>"}
{"step_index":2,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-27T11:00:00Z","content":"<USER_REQUEST>\n/compact\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\ntime\n</ADDITIONAL_METADATA>"}
{"step_index":3,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-27T11:01:00Z","content":"<USER_REQUEST>\ninspect docs/quests/2026-11-26-qproposed/QUEST.md\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\ntime\n</ADDITIONAL_METADATA>"}
EOF
out_mq=$(bp warden human-log 2026-11-26-qproposed --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$mq_agy")
assert jq -e '(.interactions | length) == 1 and .interactions[0].human_said == "inspect docs/quests/2026-11-26-qproposed/QUEST.md"' <<< "$out_mq" >/dev/null

# 13. Shared multi-quest session cap starvation + ledger window + --after-step pagination (Ticket #14)
mkdir -p docs/quests/2026-11-29-qmulti
printf '{"version":1,"quest":"2026-11-29-qmulti","status":"landed","date":"2026-11-29","title":"qmulti","tldr":"t","bump":"patch","chapters":{"nodes":[]}}\n' > docs/quests/2026-11-29-qmulti/quest.json
bp q c 2026-11-29-qmulti --type default >/dev/null
git add -A && git commit -qm "qmulti quest frame"
# Register the imperative quest before committing its audit-only book.
bp q 2026-11-29-qmulti c nm --target "nm" >/dev/null
echo nm1 >> a.txt && git add a.txt && git commit -qm "qmulti nm"
sha_nm=$(git rev-parse HEAD)
bp q 2026-11-29-qmulti n nm e handoff --commit "$sha_nm" --reason "nm" >/dev/null
fixture_grade fixture_q 2026-11-29-qmulti n nm e grade --verdict ship --reason "clean" >/dev/null
sqlite3 "$BP3_DB" "UPDATE quests SET status='landed' WHERE slug='2026-11-29-qmulti';"
now_iso=$(date -u +%Y-%m-%dT%H:%M:%SZ)
now_epoch=$(date -u +%s)
cap_agy="$work/cap-agy"
mkdir -p "$cap_agy/conv-cap/.system_generated/logs"
{
  # 205 turns from earlier quests (hours earlier); step 5 mentions qmulti early!
  for idx in $(seq 1 205); do
    min=$(( (idx - 1) / 60 ))
    sec=$(( (idx - 1) % 60 ))
    if [ "$idx" -eq 5 ]; then
      msg="plan docs/quests/2026-11-29-qmulti/QUEST.md later"
    else
      msg="earlier quest turn $idx"
    fi
    printf '{"step_index":%d,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-20T01:%02d:%02dZ","content":"<USER_REQUEST>\\n%s\\n</USER_REQUEST>"}\n' "$idx" "$min" "$sec" "$msg"
  done
  # 3 turns inside qmulti's real ledger window
  printf '{"step_index":4100,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"%s","content":"<USER_REQUEST>\\nqmulti turn one\\n</USER_REQUEST>"}\n' "$now_iso"
  printf '{"step_index":4120,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"%s","content":"<USER_REQUEST>\\nqmulti turn two\\n</USER_REQUEST>"}\n' "$now_iso"
  printf '{"step_index":4150,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"%s","content":"<USER_REQUEST>\\nqmulti turn three\\n</USER_REQUEST>"}\n' "$now_iso"
  # 2 turns far in the future (later quest 5) -> excluded by terminal ceiling
  printf '{"step_index":5001,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2030-01-01T00:00:00Z","content":"<USER_REQUEST>\\nlater quest 5 turn 1\\n</USER_REQUEST>"}\n'
  printf '{"step_index":5002,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2030-01-01T00:01:00Z","content":"<USER_REQUEST>\\nlater quest 5 turn 2\\n</USER_REQUEST>"}\n'
} > "$cap_agy/conv-cap/.system_generated/logs/transcript.jsonl"
sqlite3 "$BP3_DB" "INSERT INTO quest_sessions (repo_id, quest, session_id, harness, first_seen_at, last_seen_at, phases_json) VALUES ($repo_id, '2026-11-29-qmulti', 'conv-cap', 'agy', '$now_iso', '$now_iso', '[{\"phase\":\"induct\",\"ts\":$now_epoch}]');"

out_cap=$(bp warden human-log 2026-11-29-qmulti --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$cap_agy")
assert jq -e '.ok == true and .truncated == false and ([.interactions[].step] == [4100, 4120, 4150])' <<< "$out_cap" >/dev/null
out_cap_w=$(bp warden 2026-11-29-qmulti --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$cap_agy")
assert jq -e '.ok == true and .human_turns_count == 3' <<< "$out_cap_w" >/dev/null

# --after-step pagination on quest and standalone session
out_page=$(bp warden human-log 2026-11-29-qmulti --after-step 4100 --limit 1 --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$cap_agy")
assert jq -e '.ok == true and .truncated == true and ([.interactions[].step] == [4120])' <<< "$out_page" >/dev/null
tbl_page=$(bp warden human-log 2026-11-29-qmulti --after-step 4100 --limit 1 --format table --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$cap_agy")
assert grep -qF -- "--after-step 4120" <<< "$tbl_page"
out_spage=$(bp warden human-log --session conv-cap --after-step 204 --limit 10 --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$cap_agy")
assert jq -e '.ok == true and .truncated == false and ([.interactions[].step] == [205, 4100, 4120, 4150, 5001, 5002])' <<< "$out_spage" >/dev/null

rc=0
err_hl_as=$(bp warden human-log 2026-11-29-qmulti --after-step -1 2>&1) || rc=$?
expect_eq "human-log negative --after-step rc" "2" "$rc"
assert jq -e '.ok == false and .error.code == "E_USAGE"' <<< "$err_hl_as" >/dev/null

# 14. warden proposal 2: parallel session reading another quest's QUEST.md or printing its slug in tool stdout does NOT bleed into human-log
mkdir -p "$cap_agy/conv-parallel-bystander/.system_generated/logs"
cat > "$cap_agy/conv-parallel-bystander/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$now_iso","content":"<USER_REQUEST>\nwork on unrelated fast-statusline quest\n</USER_REQUEST>"}
{"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"$now_iso","tool_calls":[{"name":"read_file","args":{"Path":"\"docs/quests/2026-11-29-qmulti/QUEST.md\""}}]}
{"step_index":3,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"$now_iso","content":"git log: docs/quests/2026-11-29-qmulti/QUEST.md bp3 q 2026-11-29-qmulti r"}
EOF
out_no_bleed=$(bp warden human-log 2026-11-29-qmulti --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$cap_agy")
assert jq -e '.ok == true and (.sessions | index("conv-parallel-bystander") == null) and ([.interactions[].step] == [4100, 4120, 4150])' <<< "$out_no_bleed" >/dev/null

# 15. quest-scratchpad warden.1: unresolved scratchpad gotchas surface read-only without inflating findings
gcommon=$(git rev-parse --git-common-dir)
assert test ! -e "$gcommon/bp3/scratchpad/2026-11-26-qgate.jsonl"
assert test ! -e "$gcommon/bp3/scratchpad/2026-11-26-qgate.jsonl.lock"
bp q 2026-11-26-qgate scratchpad add --node av-gate --kind gotcha --key mac-sym --refs src/quest/hooks.ml --body "use canon_path_deep" >/dev/null
bp q 2026-11-26-qgate scratchpad add --kind gotcha --key old-g --body "fixed gotcha" >/dev/null
bp q 2026-11-26-qgate scratchpad resolve --key old-g --reason "fixed" >/dev/null
bp q 2026-11-26-qgate scratchpad add --kind fact --body "informational fact" >/dev/null
out_sp_w=$(bp warden 2026-11-26-qgate --no-sessions)
assert jq -e '.ok == true and .counts.total == 0 and (.scratchpad_gotchas | length) == 1 and .scratchpad_gotchas[0].quest == "2026-11-26-qgate" and .scratchpad_gotchas[0].key == "mac-sym" and .scratchpad_gotchas[0].body == "use canon_path_deep"' <<< "$out_sp_w" >/dev/null
out_sp_last=$(bp warden --last 10 --no-sessions)
assert jq -e '.ok == true and ([.scratchpad_gotchas[] | select(.quest == "2026-11-26-qgate" and .key == "mac-sym")] | length) == 1' <<< "$out_sp_last" >/dev/null
tbl_sp_w=$(bp warden 2026-11-26-qgate --no-sessions --format table)
assert grep -qF "(1 open gotcha)" <<< "$tbl_sp_w"
bp q 2026-11-26-qgate scratchpad resolve --key mac-sym --reason "settled" >/dev/null
out_sp_w2=$(bp warden 2026-11-26-qgate --no-sessions)
assert jq -e '.ok == true and .counts.total == 0 and (.scratchpad_gotchas | length) == 0' <<< "$out_sp_w2" >/dev/null

# 16. warden.1: JSON-only discovery, active-quest detection, feedback.json/log.json/quest.red-ink.json,
# status-only quest.json diff filter, design_followup_unlanded, open_questions_survived, and rollups
mkdir -p docs/quests/2026-12-02-jprop docs/quests/2026-12-02-jact1 docs/quests/2026-12-02-jact2
printf '{"version":1,"quest":"2026-12-02-jprop","status":"proposed","title":"JP","tldr":"t","bump":"patch","chapters":{"nodes":[]}}\n' > docs/quests/2026-12-02-jprop/quest.json
git add docs/quests/2026-12-02-jprop/quest.json && git commit -qm "docs: frame jprop"
# JSON-only proposed quest (no QUEST.md, no ledger) passes bp3 warden & human-log cleanly
out_jp=$(bp warden 2026-12-02-jprop --no-sessions)
assert jq -e '.ok == true and .scope == "quest" and .quests == ["2026-12-02-jprop"]' <<< "$out_jp" >/dev/null
jri_agy="$work/jri-agy"
mkdir -p "$jri_agy/conv-jri/.system_generated/logs" "$jri_agy/conv-j2b/.system_generated/logs" "$jri_agy/conv-jfin/.system_generated/logs"
cat > "$jri_agy/conv-jri/.system_generated/logs/transcript.jsonl" <<'EOF'
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-02T10:00:00Z","content":"review docs/quests/2026-12-02-jprop/quest.red-ink.json"}
EOF
cat > "$jri_agy/conv-j2b/.system_generated/logs/transcript.jsonl" <<'EOF'
{"step_index":2,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-02T10:01:00Z","content":"diff docs/quests/2026-12-02-jprop/quest.2b-reviewed.json"}
EOF
cat > "$jri_agy/conv-jfin/.system_generated/logs/transcript.jsonl" <<'EOF'
{"step_index":3,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-02T10:02:00Z","content":"inspect docs/quests/2026-12-02-jprop/feedback.json"}
EOF
out_jhl=$(bp warden human-log 2026-12-02-jprop --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$jri_agy")
assert jq -e '.ok == true and (.interactions | length) == 3 and ([.interactions[].phase] == ["red-ink", "red-ink", "fin"])' <<< "$out_jhl" >/dev/null

# Status-immutable quest (quest.json stays "proposed") canceled via bp3 q d sets lw_terminal=true (future turns excluded from human-log)
mkdir -p docs/quests/2026-12-02-jcancel
printf '{"version":1,"quest":"2026-12-02-jcancel","status":"proposed","title":"JC","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"node-jc1","title":"JC1","kind":"code","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}\n' > docs/quests/2026-12-02-jcancel/quest.json
git add docs/quests/2026-12-02-jcancel/quest.json && git commit -qm "docs: frame proposed json quest for sqlite cancel"
bp q c 2026-12-02-jcancel --file docs/quests/2026-12-02-jcancel/quest.json >/dev/null
bp q d 2026-12-02-jcancel --reason "canceled" >/dev/null
jcan_agy="$work/jcan-agy"
mkdir -p "$jcan_agy/conv-jcan/.system_generated/logs"
cat > "$jcan_agy/conv-jcan/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":10,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$now_iso","content":"cancel docs/quests/2026-12-02-jcancel/quest.json"}
{"step_index":11,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2030-01-01T00:00:00Z","content":"unrelated future turn after cancel"}
EOF
sqlite3 "$BP3_DB" "INSERT INTO quest_sessions (repo_id, quest, session_id, harness, first_seen_at, last_seen_at, phases_json) VALUES ($repo_id, '2026-12-02-jcancel', 'conv-jcan', 'agy', '$now_iso', '$now_iso', '[{\"phase\":\"induct\",\"ts\":$now_epoch}]');"
out_jcan=$(bp warden human-log 2026-12-02-jcancel --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$jcan_agy")
assert jq -e '.ok == true and ([.interactions[].step] == [10])' <<< "$out_jcan" >/dev/null

# Two active quests in SQLite trigger multi_active_quest with evidence_ref repo:docs/quests
printf '{"version":1,"quest":"2026-12-02-jact1","status":"proposed","title":"JA1","tldr":"t","bump":"patch","chapters":{"nodes":[]}}\n' > docs/quests/2026-12-02-jact1/quest.json
printf '{"version":1,"quest":"2026-12-02-jact2","status":"proposed","title":"JA2","tldr":"t","bump":"patch","chapters":{"nodes":[]}}\n' > docs/quests/2026-12-02-jact2/quest.json
bp q c 2026-12-02-jact1 --type default >/dev/null
bp q c 2026-12-02-jact2 --type default >/dev/null
out_jma=$(bp warden 2026-12-02-jprop --no-sessions)
assert jq -e 'any(.findings[]; .rule == "multi_active_quest" and .evidence_ref == "repo:docs/quests")' <<< "$out_jma" >/dev/null
bp q d 2026-12-02-jact1 --reason "done" >/dev/null
bp q d 2026-12-02-jact2 --reason "done" >/dev/null
rm -rf docs/quests/2026-12-02-jact1 docs/quests/2026-12-02-jact2

# JSON-only quest with unlanded red_chair followup_node, surviving open_questions, grade --rule-ids,
# status-only quest.json + log.json + feedback.json post-land commits (0 post_land_bugfix),
# and post-land node edit in quest.json (FLAGS post_land_bugfix!)
mkdir -p docs/quests/2026-12-02-jfollow
cat > docs/quests/2026-12-02-jfollow/quest.json <<'EOF'
{
  "version": 1,
  "quest": "2026-12-02-jfollow",
  "status": "active",
  "title": "Followup Demo",
  "tldr": "Tests warden chapters and status-only quest.json diff.",
  "bump": "patch",
  "lifecycle": "alpha",
  "chapters": {
    "red_chair": {
      "findings": [
        {"id": "RC-9", "rule_id": "r1", "layer": "llm", "severity": "major", "claim": "Need followup", "evidence": "src/a.ml", "disposition": "followup_node", "resolution": "node-missing"}
      ],
      "open_questions": [{"question": "Left open?", "owner": "owner"}]
    },
    "nodes": [
      {"id": "node-j1", "title": "J1", "kind": "code", "intent": "i", "output": "a.txt", "acceptance": {"objective": "o", "prove_by": ["./fixture-gate"], "done_when": "d"}}
    ]
  }
}
EOF
git add docs/quests/2026-12-02-jfollow/quest.json && git commit -qm "docs: frame jfollow"
bp q c 2026-12-02-jfollow --file docs/quests/2026-12-02-jfollow/quest.json >/dev/null
echo j1 >> a.txt && git add a.txt && git commit -qm "feat: j1"
sha_j1=$(git rev-parse HEAD)
bp q 2026-12-02-jfollow n node-j1 e handoff --commit "$sha_j1" --reason "j1" >/dev/null
fixture_grade fixture_q 2026-12-02-jfollow n node-j1 e grade --verdict ship --rule-ids constraints-signoff --reason "ok" >/dev/null
# Post-land log.json + feedback.json + status-only quest.json flip -> 0 post_land_bugfix!
printf '{"entries":[]}\n' > docs/quests/2026-12-02-jfollow/log.json
printf '{"rule_ids":["constraints-signoff"],"findings":[{"rule_id":"cycle_outlier"}]}\n' > docs/quests/2026-12-02-jfollow/feedback.json
git add docs/quests/2026-12-02-jfollow/log.json docs/quests/2026-12-02-jfollow/feedback.json && git commit -qm "docs: jfollow log and feedback"
jq '.status = "landed"' docs/quests/2026-12-02-jfollow/quest.json > "$work/jf.tmp" && mv "$work/jf.tmp" docs/quests/2026-12-02-jfollow/quest.json
git add docs/quests/2026-12-02-jfollow/quest.json && git commit -qm "chore(promote): jfollow"
out_jf=$(bp warden 2026-12-02-jfollow --no-sessions)
assert jq -e 'all(.findings[]; .rule != "post_land_bugfix")' <<< "$out_jf" >/dev/null
assert jq -e 'any(.findings[]; .rule == "design_followup_unlanded") and any(.findings[]; .rule == "open_questions_survived")' <<< "$out_jf" >/dev/null
assert jq -e '.grade_rule_ids["constraints-signoff"] == 1 and any(.feedback_rollup[]; .rule_id == "cycle_outlier" and .count >= 1)' <<< "$out_jf" >/dev/null
# feedback.json marks 2026-12-02-jfollow reviewed in bare bp3 warden!
out_bare=$(bp warden --no-sessions)
assert jq -e '(.quests | index("2026-12-02-jfollow")) == null' <<< "$out_bare" >/dev/null
# Post-land node edit in quest.json on quest/<q> branch DOES flag post_land_bugfix!
git checkout -qb quest/2026-12-02-jfollow
jq '.chapters.nodes[0].intent = "rewritten after land"' docs/quests/2026-12-02-jfollow/quest.json > "$work/jf.tmp" && mv "$work/jf.tmp" docs/quests/2026-12-02-jfollow/quest.json
git add docs/quests/2026-12-02-jfollow/quest.json && git commit -qm "chore: rewrite jfollow node after land"
out_jf_mut=$(bp warden 2026-12-02-jfollow --no-sessions)
assert jq -e 'any(.findings[]; .rule == "post_land_bugfix")' <<< "$out_jf_mut" >/dev/null
git checkout -q master

# 17. grade-active-seconds (warden.1): stalled grade.wall_s with healthy grade.active_s produces 0 outlier/inversion findings;
# genuinely slow grade.active_s fires cycle_outlier with "grade active" wording.
mkdir -p docs/quests/2026-11-29-qact
printf '{"version":1,"quest":"2026-11-29-qact","status":"landed","title":"qact","tldr":"t","bump":"minor","chapters":{"nodes":[]}}\n' > docs/quests/2026-11-29-qact/quest.json
bp q c 2026-11-29-qact --type default >/dev/null
git add docs/quests/2026-11-29-qact/quest.json && git commit -qm "docs: frame qact"
# Register the imperative quest before committing its audit-only book.
bp q 2026-11-29-qact c nstall >/dev/null
bp q 2026-11-29-qact c nslowact >/dev/null
echo qa1 >> a.txt && git add a.txt && git commit -qm "qact work"
sha_qa=$(git rev-parse HEAD)
for nd in nstall nslowact; do
  bp q 2026-11-29-qact n "$nd" e handoff --commit "$sha_qa" --reason "$nd" >/dev/null
  fixture_grade fixture_q 2026-11-29-qact n "$nd" e grade --verdict ship --reason "clean" >/dev/null
done
plant_metric() { # $1 node $2 metric $3 val $4 run $5 model $6 ts $7 source
  sqlite3 "$BP3_DB" "
    INSERT INTO metrics(repo_id,quest,node,ts,metric,value_json,unit,cycle,run_id,harness,model)
    SELECT repo_id,'2026-11-29-qact','$1','$6','$2','$3','s',1,'$4','$7','$5'
    FROM nodes WHERE quest='2026-11-29-qact' AND node='$1';
  "
}
plant_metric nstall  grade.wall_s    1312.0 agy:c1 gemini-4-flash 2026-11-29T10:00:00Z grade-transcripts
plant_metric nstall  grade.active_s    95.0 agy:c1 gemini-4-flash 2026-11-29T10:00:00Z grade-transcripts
plant_metric nstall  author.wall_s    623.0 agy:a1 gemini-4-pro   2026-11-29T09:50:00Z author-window
plant_metric nstall  author.active_s  540.0 agy:a1 gemini-4-pro   2026-11-29T09:50:00Z author-window
plant_metric nslowact grade.wall_s    450.0 agy:c2 gemini-4-flash 2026-11-29T10:00:00Z grade-transcripts
plant_metric nslowact grade.active_s  420.0 agy:c2 gemini-4-flash 2026-11-29T10:00:00Z grade-transcripts
plant_metric nslowact author.wall_s   500.0 agy:a2 gemini-4-pro   2026-11-29T09:50:00Z author-window
plant_metric nslowact author.active_s 480.0 agy:a2 gemini-4-pro   2026-11-29T09:50:00Z author-window
out_qact=$(bp warden 2026-11-29-qact --no-sessions)
assert jq -e 'all(.findings[]; .node != "nstall")' <<< "$out_qact" >/dev/null
assert jq -e 'any(.findings[]; .rule == "cycle_outlier" and .node == "nslowact" and .observed == "420s grade active" and .threshold == "> 400s grade active")' <<< "$out_qact" >/dev/null

printf 'warden group: ok (%s assertions)\n' "$checks"
}

audit_planning() {
warden_setup
# 18. Ticket #36: AGY TOOL_RESULT / draft-desk human-log --phase red-ink + Layer 1 & Layer 2 red-ink detectors
mkdir -p docs/quests/2026-12-06-qri
cat > docs/quests/2026-12-06-qri/quest.json <<'EOF'
{
  "version": 1,
  "quest": "2026-12-06-qri",
  "status": "proposed",
  "date": "2026-12-06",
  "title": "Red-ink Warden Fixture",
  "tldr": "Exercise red-ink telemetry and Layer 1/2 detectors.",
  "bump": "patch",
  "lifecycle": "alpha",
  "chapters": {
    "shape": {
      "problem": "baseline problem one",
      "goal": "baseline goal one",
      "success_picture": ["baseline sp1", "baseline sp2"]
    },
    "scope": {
      "in": ["baseline in1", "baseline in2"],
      "out": ["baseline out1"]
    },
    "nodes": [
      {"id": "node-ri-1", "title": "RI1", "tldr": "Exercise red-ink fixture checks.", "kind": "code", "lane": "micro", "intent": "i", "output": "a.txt", "acceptance": {"objective": "o", "prove_by": ["p"], "done_when": "d"}}
    ]
  }
}
EOF
git add docs/quests/2026-12-06-qri/quest.json && git commit -qm "docs: frame qri proposed quest"

ri_agy="$work/ri-agy"
mkdir -p "$ri_agy/conv-ri-draft/.system_generated/logs"
BP3_SESSION_ID=conv-ri-draft bp red-ink start --quest 2026-12-06-qri >/dev/null
# Tick once and advance shape using quote from ask_question TOOL_RESULT; then advance output with forged quote + 0 ticks after 4 turns
BP3_SESSION_ID=conv-ri-draft bp red-ink tick 2026-12-06-qri >/dev/null
t_ri_now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
BP3_SESSION_ID=conv-ri-draft bp red-ink advance 2026-12-06-qri --owner-quote "yes shape approved" >/dev/null
BP3_SESSION_ID=conv-ri-draft bp red-ink advance 2026-12-06-qri --owner-quote "fabricated lgtm quote" >/dev/null
BP3_SESSION_ID=conv-ri-draft bp red-ink back 2026-12-06-qri --to shape --reason "reframe after thrash" >/dev/null
# Rewrite >50% of shape+scope in quest.red-ink.json
cat > docs/quests/2026-12-06-qri/quest.red-ink.json <<'EOF'
{
  "version": 1,
  "quest": "2026-12-06-qri",
  "status": "proposed",
  "date": "2026-12-06",
  "title": "Red-ink Warden Fixture",
  "tldr": "Exercise red-ink telemetry and Layer 1/2 detectors.",
  "bump": "patch",
  "lifecycle": "alpha",
  "chapters": {
    "shape": {
      "problem": "completely rewritten problem",
      "goal": "completely rewritten goal",
      "success_picture": ["rewritten sp1", "rewritten sp2"]
    },
    "scope": {
      "in": ["rewritten in1", "rewritten in2"],
      "out": ["baseline out1"]
    },
    "nodes": [
      {"id": "node-ri-1", "title": "RI1", "tldr": "Exercise red-ink fixture checks.", "kind": "code", "lane": "micro", "intent": "i", "output": "a.txt", "acceptance": {"objective": "o", "prove_by": ["p"], "done_when": "d"}}
    ]
  }
}
EOF
cat > "$ri_agy/conv-ri-draft/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$t_ri_now","content":"<USER_REQUEST>\n/red-ink 2026-12-06-qri on /tmp/bp3-desks/bp3-abc/drafts/red-ink-2026-12-06-qri\n</USER_REQUEST>"}
{"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"$t_ri_now","model":"gemini-3-pro","tool_calls":[{"name":"AskUserQuestion","args":{"questions":[{"question":"Approve shape?"}]}}],"input_tokens":400,"output_tokens":30,"cache_read_tokens":0}
{"step_index":3,"source":"TOOL","type":"TOOL_RESULT","status":"DONE","created_at":"$t_ri_now","content":"Created At: 2026-12-06\nCompleted At: 2026-12-06\nA1: Yes shape approved!"}
{"step_index":4,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$t_ri_now","content":"output question 1"}
{"step_index":5,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$t_ri_now","content":"output question 2"}
{"step_index":6,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$t_ri_now","content":"output question 3"}
{"step_index":7,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$t_ri_now","content":"output question 4"}
EOF

# 18a. human-log --session <agy-draft-fixture> --phase red-ink returns USER_INPUT + AskUserQuestion TOOL_RESULT with exact steps
out_ri_hl=$(bp warden human-log --session conv-ri-draft --phase red-ink --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$ri_agy")
assert jq -e '.ok == true and .scope == "session" and .session_id == "conv-ri-draft" and (.interactions | length) == 6' <<< "$out_ri_hl" >/dev/null
assert jq -e 'any(.interactions[]; .step == 3 and .source == "ask_question" and .phase == "red-ink" and (.human_said | contains("Yes shape approved")))' <<< "$out_ri_hl" >/dev/null
assert jq -e 'all(.interactions[]; .phase == "red-ink")' <<< "$out_ri_hl" >/dev/null

# 18b. Proposed quest Layer 1 (--no-sessions): fires red_ink_slice_thrash & red_ink_baseline_rewrite (both Major)
out_ri_l1=$(bp warden 2026-12-06-qri --no-sessions)
assert jq -e 'any(.findings[]; .rule == "red_ink_slice_thrash" and .severity == "major" and .evidence_ref == "red-ink:2026-12-06-qri#shape")' <<< "$out_ri_l1" >/dev/null
assert jq -e 'any(.findings[]; .rule == "red_ink_baseline_rewrite" and .severity == "major" and .evidence_ref == "red-ink:2026-12-06-qri#post-shape" and (.observed | contains("[post-shape-lgtm]")) and (.summary | contains("dropped:") and contains("added:")))' <<< "$out_ri_l1" >/dev/null
assert jq -e 'all(.findings[]; .rule != "red_ink_lgtm_unverified")' <<< "$out_ri_l1" >/dev/null

# 18c. Proposed quest Layer 2 (with AGY transcript): shape ask_question LGTM passes, forged output LGTM caught as Major
out_ri_l2=$(bp warden 2026-12-06-qri --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$ri_agy")
assert jq -e '([.findings[] | select(.rule == "red_ink_lgtm_unverified")] | length) == 1' <<< "$out_ri_l2" >/dev/null
assert jq -e 'any(.findings[]; .rule == "red_ink_lgtm_unverified" and .severity == "major" and .evidence_ref == "red-ink:2026-12-06-qri#output")' <<< "$out_ri_l2" >/dev/null

# 19. Ticket #37(1): shared multi-quest session (Q1 induct -> Q2 red-ink -> Q1 /warden fin)
# must NOT bleed Q2 turns into Q1 human-log or human_turns_count, while preserving Q1's own
# pre-induct red-ink turns and attributing untagged transition prompts to Q2.
rm -f docs/quests/2026-12-06-qri/quest.red-ink.json
mkdir -p docs/quests/2026-12-04-qalpha docs/quests/2026-12-05-qbeta
cat > docs/quests/2026-12-04-qalpha/quest.json <<'EOF'
{"version":1,"quest":"2026-12-04-qalpha","status":"proposed","date":"2026-12-04","title":"Alpha","tldr":"Alpha quest.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","success_picture":["s"]},"scope":{"in":["i"],"out":["o"]},"nodes":[{"id":"node-a-1","title":"A1","tldr":"Land alpha code change cleanly.","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["./fixture-gate"],"done_when":"d"}}]}}
EOF
cat > docs/quests/2026-12-05-qbeta/quest.json <<'EOF'
{"version":1,"quest":"2026-12-05-qbeta","status":"proposed","date":"2026-12-05","title":"Beta","tldr":"Beta quest.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","success_picture":["s"]},"scope":{"in":["i"],"out":["o"]},"nodes":[{"id":"node-b-1","title":"B1","tldr":"Land beta code change cleanly.","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
git add docs/quests/2026-12-04-qalpha/quest.json docs/quests/2026-12-05-qbeta/quest.json && git commit -qm "docs: frame qalpha and qbeta"
bleed_agy="$work/bleed-agy"
mkdir -p "$bleed_agy/conv-c48968f5/.system_generated/logs"
t_base=$(date -u +%s)
t_q1_ri=$((t_base - 600))
t_q1_ind=$((t_base))
t_q2_ri=$((t_base + 300))
t_q1_fin=$((t_base + 600))

# Start red-ink on qalpha earlier, then induct & land qalpha
BP3_SESSION_ID=conv-c48968f5 bp red-ink start --quest 2026-12-04-qalpha >/dev/null
BP3_SESSION_ID=conv-c48968f5 bp red-ink tick 2026-12-04-qalpha >/dev/null
BP3_SESSION_ID=conv-c48968f5 bp red-ink advance 2026-12-04-qalpha --owner-quote "alpha shape ok" >/dev/null
BP3_SESSION_ID=conv-c48968f5 bp red-ink finish 2026-12-04-qalpha --cancel >/dev/null
# Backdate qalpha red_ink_events to t_q1_ri so they precede induct by 10m
sqlite3 "$BP3_DB" "UPDATE red_ink_events SET ts='$(iso_of $t_q1_ri)' WHERE target_slug='2026-12-04-qalpha' AND kind='start';
  UPDATE red_ink_events SET ts='$(iso_of $((t_q1_ri + 10)))' WHERE target_slug='2026-12-04-qalpha' AND kind='tick';
  UPDATE red_ink_events SET ts='$(iso_of $((t_q1_ri + 20)))' WHERE target_slug='2026-12-04-qalpha' AND kind='advance';
  UPDATE red_ink_events SET ts='$(iso_of $((t_q1_ri + 30)))' WHERE target_slug='2026-12-04-qalpha' AND kind='cancel';"
bp q c 2026-12-04-qalpha --file docs/quests/2026-12-04-qalpha/quest.json >/dev/null
echo qalpha >> a.txt && git add a.txt && git commit -qm "feat: qalpha"
sha_qa2=$(git rev-parse HEAD)
bp q 2026-12-04-qalpha n node-a-1 e handoff --commit "$sha_qa2" --reason "a1" >/dev/null
fixture_grade fixture_q 2026-12-04-qalpha n node-a-1 e grade --verdict ship --reason "clean" >/dev/null
# Record quest_sessions for qalpha spanning induct AND later fin (after qbeta red-ink!)
repo_id=$(sqlite3 "$BP3_DB" "SELECT repo_id FROM repos LIMIT 1;")
sqlite3 "$BP3_DB" "INSERT INTO quest_sessions (repo_id, quest, session_id, harness, first_seen_at, last_seen_at, phases_json) VALUES
  ($repo_id, '2026-12-04-qalpha', 'conv-c48968f5', 'agy', '$(iso_of $t_q1_ind)', '$(iso_of $t_q1_fin)', '[{\"phase\":\"induct\",\"ts\":$t_q1_ind},{\"phase\":\"fin\",\"ts\":$t_q1_fin}]'),
  ($repo_id, '2026-12-05-qbeta', 'conv-c48968f5', 'agy', '$(iso_of $t_q2_ri)', '$(iso_of $((t_q2_ri + 60)))', '[{\"phase\":\"red-ink\",\"ts\":$t_q2_ri}]');"
cat > "$bleed_agy/conv-c48968f5/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $t_q1_ri)","content":"<USER_REQUEST>\n/red-ink 2026-12-04-qalpha\n</USER_REQUEST>"}
{"step_index":2,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_q1_ri + 15)))","content":"<USER_REQUEST>\nalpha shape ok\n</USER_REQUEST>"}
{"step_index":10,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $t_q1_ind)","content":"<USER_REQUEST>\n/induct 2026-12-04-qalpha\n</USER_REQUEST>"}
{"step_index":11,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"$(iso_of $((t_q1_ind + 5)))","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bp3 q 2026-12-04-qalpha r\""}}]}
{"step_index":20,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_q1_ind + 30)))","content":"<USER_REQUEST>\nalpha induct looks good\n</USER_REQUEST>"}
{"step_index":764,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $t_q2_ri)","content":"<USER_REQUEST>\nlet's red-ink beta now\n</USER_REQUEST>"}
{"step_index":765,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"$(iso_of $((t_q2_ri + 5)))","truncated_fields":["tool_calls"],"tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bp3 red-ink ...\""}}]}
{"step_index":770,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_q2_ri + 20)))","content":"<USER_REQUEST>\nbeta turn 2\n</USER_REQUEST>"}
{"step_index":852,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_q2_ri + 40)))","content":"<USER_REQUEST>\nbeta turn 3\n</USER_REQUEST>"}
{"step_index":860,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $t_q1_fin)","content":"<USER_REQUEST>\n/warden 2026-12-04-qalpha\n</USER_REQUEST>"}
EOF
cat > "$bleed_agy/conv-c48968f5/.system_generated/logs/transcript_full.jsonl" <<EOF
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $t_q1_ri)","content":"<USER_REQUEST>\n/red-ink 2026-12-04-qalpha\n</USER_REQUEST>"}
{"step_index":2,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_q1_ri + 15)))","content":"<USER_REQUEST>\nalpha shape ok\n</USER_REQUEST>"}
{"step_index":10,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $t_q1_ind)","content":"<USER_REQUEST>\n/induct 2026-12-04-qalpha\n</USER_REQUEST>"}
{"step_index":11,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"$(iso_of $((t_q1_ind + 5)))","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bp3 q 2026-12-04-qalpha r\""}}]}
{"step_index":20,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_q1_ind + 30)))","content":"<USER_REQUEST>\nalpha induct looks good\n</USER_REQUEST>"}
{"step_index":764,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $t_q2_ri)","content":"<USER_REQUEST>\nlet's red-ink beta now\n</USER_REQUEST>"}
{"step_index":765,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"$(iso_of $((t_q2_ri + 5)))","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bp3 red-ink start --quest 2026-12-05-qbeta\""}}]}
{"step_index":770,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_q2_ri + 20)))","content":"<USER_REQUEST>\nbeta turn 2\n</USER_REQUEST>"}
{"step_index":852,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_q2_ri + 40)))","content":"<USER_REQUEST>\nbeta turn 3\n</USER_REQUEST>"}
{"step_index":860,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $t_q1_fin)","content":"<USER_REQUEST>\n/warden 2026-12-04-qalpha\n</USER_REQUEST>"}
EOF

out_qa_hl=$(bp warden human-log 2026-12-04-qalpha --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$bleed_agy")
assert jq -e '.ok == true and ([.interactions[].step] == [1, 2, 10, 20, 860]) and ([.interactions[].phase] == ["red-ink", "red-ink", "induct", "induct", "fin"])' <<< "$out_qa_hl" >/dev/null
out_qa_w=$(bp warden 2026-12-04-qalpha --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$bleed_agy")
assert jq -e '.ok == true and .human_turns_count == 3 and all(.findings[]; .rule != "red_ink_lgtm_unverified")' <<< "$out_qa_w" >/dev/null
out_qb_hl=$(bp warden human-log 2026-12-05-qbeta --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$bleed_agy")
assert jq -e '.ok == true and ([.interactions[].step] == [764, 770, 852])' <<< "$out_qb_hl" >/dev/null

# 20. Ticket #37(2): commits during open human-gate before goal_fin emit human_gate_fix (Minor),
# while commits strictly after goal_fin emit post_land_bugfix (Major) — including tab-bearing subjects.
mkdir -p docs/quests/2026-12-07-qgatefix
cat > docs/quests/2026-12-07-qgatefix/quest.json <<'EOF'
{"version":1,"quest":"2026-12-07-qgatefix","status":"proposed","date":"2026-12-07","title":"GateFix","tldr":"Human gate dogfood fix split.","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"node-gf-1","title":"GF1","tldr":"Land primary implementation node.","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["./fixture-gate"],"done_when":"d"}},{"id":"node-gf-2","title":"GF2","tldr":"Owner live dogfood approval gate.","kind":"human-gate","lane":"micro","depends_on":["node-gf-1"],"intent":"i","output":"approval","acceptance":{"objective":"o","prove_by":["./fixture-gate"],"done_when":"d"}}]}}
EOF
git add docs/quests/2026-12-07-qgatefix/quest.json && git commit -qm "docs: frame qgatefix"
bp q c 2026-12-07-qgatefix --file docs/quests/2026-12-07-qgatefix/quest.json >/dev/null
git checkout -qb quest/2026-12-07-qgatefix
echo gf1 >> a.txt && git add a.txt && git commit -qm "feat: gf1 code"
sha_gf1=$(git rev-parse HEAD)
bp q 2026-12-07-qgatefix n node-gf-1 e handoff --commit "$sha_gf1" --reason "gf1" >/dev/null
fixture_grade fixture_q 2026-12-07-qgatefix n node-gf-1 e grade --verdict ship --reason "clean" >/dev/null
# Live dogfood commit (with tab in subject!) authored while node-gf-2 human-gate is still open
echo gf_dogfood >> a.txt && git add a.txt && git commit -qm "$(printf 'fix: dogfood\ttweak during acct.7')"
BP3_DECIDER=human bp q 2026-12-07-qgatefix n node-gf-2 e approve --reason "live dogfood ok" >/dev/null
out_gf1=$(bp warden 2026-12-07-qgatefix --no-sessions)
assert jq -e 'any(.findings[]; .rule == "human_gate_fix" and .severity == "minor" and .observed == "1 commits") and all(.findings[]; .rule != "post_land_bugfix")' <<< "$out_gf1" >/dev/null
# Post-goal_fin commit strictly after gate approve -> BOTH human_gate_fix (Minor) AND post_land_bugfix (Major)
t_after_gate=$(( $(date -u +%s) + 60 ))
echo gf_post >> a.txt && git add a.txt && GIT_COMMITTER_DATE="@$t_after_gate +0000" git commit -qm "fix: post-goal_fin hotfix"
out_gf2=$(bp warden 2026-12-07-qgatefix --no-sessions)
assert jq -e 'any(.findings[]; .rule == "human_gate_fix" and .severity == "minor" and .observed == "1 commits") and any(.findings[]; .rule == "post_land_bugfix" and .severity == "major" and .observed == "1 commits")' <<< "$out_gf2" >/dev/null
git checkout -q master

# 21. Ticket #43: unreadable transcript dir (chmod 000) emits W_TRANSCRIPT_UNREADABLE across
# bp3 warden (JSON + table + proposed quests), --session latest E_NOT_FOUND facts, and human-log,
# while missing dirs (ENOENT) and --no-sessions emit zero warnings.
mkdir -p docs/quests/2026-12-10-qproposed
cat > docs/quests/2026-12-10-qproposed/quest.json <<'EOF'
{"version":1,"quest":"2026-12-10-qproposed","status":"proposed","date":"2026-12-10","title":"Proposed","tldr":"Proposed quest with no SQLite ledger.","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"node-p-1","title":"P1","tldr":"Land proposed node cleanly.","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
unreadable_agy="$work/unreadable-agy"
mkdir -p "$unreadable_agy"
chmod 000 "$unreadable_agy"
out_u_json=$(bp warden 2026-12-04-qalpha --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$unreadable_agy")
out_u_tbl=$(bp warden 2026-12-04-qalpha --format table --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$unreadable_agy")
out_u_prop=$(bp warden 2026-12-10-qproposed --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$unreadable_agy")
out_u_hl=$(bp warden human-log 2026-12-04-qalpha --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$unreadable_agy")
rc_u_ses=0; out_u_ses=$(bp warden --session latest --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$unreadable_agy") || rc_u_ses=$?
rc_u_hls=0; out_u_hls=$(bp warden human-log --session latest --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$unreadable_agy") || rc_u_hls=$?
out_u_noses=$(bp warden 2026-12-04-qalpha --no-sessions --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$unreadable_agy")
chmod 700 "$unreadable_agy"

assert_warn_unreadable() {
  local json="$1" mode="${2:-ok}"
  if [ "$mode" = "ok" ]; then
    # shellcheck disable=SC2016  # $d is a jq --arg variable, not a shell expansion
    assert jq -e --arg d "$unreadable_agy" '.ok == true and any(.warnings[]?; .code == "W_TRANSCRIPT_UNREADABLE" and .dir == $d and (.errno == "EACCES" or .errno == "EPERM"))' <<< "$json" >/dev/null
  else
    # shellcheck disable=SC2016  # $d is a jq --arg variable, not a shell expansion
    assert jq -e --arg d "$unreadable_agy" '.ok == false and .error.code == "E_NOT_FOUND" and any(.error.facts.warnings[]?; .code == "W_TRANSCRIPT_UNREADABLE" and .dir == $d and (.errno == "EACCES" or .errno == "EPERM"))' <<< "$json" >/dev/null
  fi
}
assert_warn_unreadable "$out_u_json" ok
assert grep -q "warning: W_TRANSCRIPT_UNREADABLE" <<< "$out_u_tbl"
assert_warn_unreadable "$out_u_prop" ok
assert_warn_unreadable "$out_u_hl" ok
assert test "$rc_u_ses" -eq 2
assert_warn_unreadable "$out_u_ses" not_found
assert test "$rc_u_hls" -eq 2
assert_warn_unreadable "$out_u_hls" not_found
assert jq -e '.ok == true and (has("warnings") | not)' <<< "$out_u_noses" >/dev/null
out_u_enoent=$(bp warden 2026-12-04-qalpha --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$work/does-not-exist-agy")
assert jq -e '.ok == true and (has("warnings") | not)' <<< "$out_u_enoent" >/dev/null

# 22. Tickets #40 & #38: 3-role grade.roles scrape + --no-sessions Layer-1 parity + 500k agy cap
# Remove explicit warden.grade_wall_s so role-scaled default (450s for 3 roles) applies.
printf '{"version":1,"repo":"warden-fx","lifecycle":"alpha","execution":{"gate":"./fixture-gate"}}\n' > backpack.json
mkdir -p docs/quests/2026-12-10-qolap
cat > docs/quests/2026-12-10-qolap/quest.json <<'EOF'
{"version":1,"quest":"2026-12-10-qolap","status":"proposed","date":"2026-12-10","title":"Olap3Role","tldr":"Verify 3-role Pro panel threshold scaling and 500k agy cap.","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"node-olap-5","title":"Olap5","tldr":"Three-role grade node clearing 360s active and 3.43x tokens.","kind":"code","lane":"standard","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["./fixture-gate"],"done_when":"d"}}]}}
EOF
git add backpack.json docs/quests/2026-12-10-qproposed/quest.json docs/quests/2026-12-10-qolap/quest.json && git commit -qm "docs: frame qolap"
bp q c 2026-12-10-qolap --file docs/quests/2026-12-10-qolap/quest.json >/dev/null
echo olap5 >> a.txt && git add a.txt && git commit -qm "feat: node-olap-5"
sha_o5=$(git rev-parse HEAD)
short_o5=${sha_o5:0:7}
bp q 2026-12-10-qolap n node-olap-5 e handoff --commit "$sha_o5" --reason "olap5" >/dev/null
fixture_grade fixture_q 2026-12-10-qolap n node-olap-5 e grade --verdict ship --reason "clean" >/dev/null
sqlite3 "$BP3_DB" "
  UPDATE ledger_events SET ts='2026-12-10T10:00:00Z' WHERE quest='2026-12-10-qolap' AND node='node-olap-5' AND edge='create';
  UPDATE ledger_events SET ts='2026-12-10T10:05:00Z' WHERE quest='2026-12-10-qolap' AND node='node-olap-5' AND edge='handoff';
  UPDATE ledger_events SET ts='2026-12-10T10:12:00Z' WHERE quest='2026-12-10-qolap' AND node='node-olap-5' AND edge='grade';
"
olap_agy="$work/olap-agy"
mkdir -p \
  "$olap_agy/c-auth/.system_generated/logs" \
  "$olap_agy/c-corr/.system_generated/logs" \
  "$olap_agy/c-craft/.system_generated/logs" \
  "$olap_agy/c-rc/.system_generated/logs"
# Author window: ~285s active (260s tool + 25s handoff), 35,914 tok_out, 317k context_end (clears 320k advisory / 400k gemini-3-pro ceiling)
cat > "$olap_agy/c-auth/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-10T09:59:00Z","content":"kickoff"}
{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-10T10:00:10Z","model":"gemini-3-pro","input_tokens":10000,"output_tokens":15000,"cache_read_tokens":0,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\"make check\""}}]}
{"step_index":2,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"2026-12-10T10:04:30Z","content":"ok"}
{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-10T10:04:40Z","model":"gemini-3-pro","input_tokens":290000,"output_tokens":20914,"cache_read_tokens":6086,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bp3 q 2026-12-10-qolap n node-olap-5 e handoff --commit $short_o5 --reason olap5\""}}]}
{"step_index":4,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"2026-12-10T10:04:55Z","content":"{\"ok\":true,\"state\":\"handed_off\"}"}
EOF
# 3-role grade panel: max active_s = 360s (10:05:10..10:11:10 via 240s tool + steps), total tokens_out = 123,085 (3.43x)
cat > "$olap_agy/c-corr/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-12-10T10:05:10Z","content":"Grade node-olap-5 [correctness] at $short_o5 in quest 2026-12-10-qolap, cycle 1."}
{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-10T10:06:10Z","model":"gemini-3-pro","input_tokens":1000,"output_tokens":20000,"cache_read_tokens":0,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\"make check-full\""}}]}
{"step_index":2,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"2026-12-10T10:10:10Z","content":"ok"}
{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-10T10:11:10Z","model":"gemini-3-pro","input_tokens":1000,"output_tokens":23085,"cache_read_tokens":0,"tool_calls":[]}
EOF
cat > "$olap_agy/c-craft/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-12-10T10:05:10Z","content":"Grade node-olap-5 [craft] at $short_o5 in quest 2026-12-10-qolap, cycle 1."}
{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-10T10:06:00Z","model":"gemini-3-pro","input_tokens":1000,"output_tokens":40000,"cache_read_tokens":0,"tool_calls":[]}
EOF
cat > "$olap_agy/c-rc/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-12-10T10:05:10Z","content":"Grade node-olap-5 [red-chair] at $short_o5 in quest 2026-12-10-qolap, cycle 1."}
{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-10T10:06:00Z","model":"gemini-3-pro","input_tokens":1000,"output_tokens":40000,"cache_read_tokens":0,"tool_calls":[]}
EOF
out_o5_sc=$(bp q 2026-12-10-qolap metrics scrape --claude-dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$olap_agy")
assert jq -e '.ok == true and .nodes["node-olap-5"].self_checked == 1 and .nodes["node-olap-5"].authored == 1 and .nodes["node-olap-5"].written == 25' <<< "$out_o5_sc" >/dev/null
out_o5_mr=$(bp q 2026-12-10-qolap metrics r)
assert jq -e '.nodes["node-olap-5"].cycles["1"].grade.roles == 3 and .nodes["node-olap-5"].cycles["1"].grade.active_s == 360 and .nodes["node-olap-5"].cycles["1"].grade.tokens_out == 123085' <<< "$out_o5_mr" >/dev/null
out_o5_w=$(bp warden 2026-12-10-qolap --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$olap_agy")
out_o5_w_noses=$(bp warden 2026-12-10-qolap --no-sessions)
assert jq -e '.ok == true and all(.findings[]; .rule != "grade_inversion" and .rule != "cycle_outlier" and .rule != "context_bloat")' <<< "$out_o5_w" >/dev/null
assert jq -e '.ok == true and all(.findings[]; .rule != "grade_inversion" and .rule != "cycle_outlier")' <<< "$out_o5_w_noses" >/dev/null
assert test "$(jq -c '[.findings[] | select(.layer == "git")]' <<< "$out_o5_w")" = "$(jq -c '[.findings[] | select(.layer == "git")]' <<< "$out_o5_w_noses")"

# 23. Tickets #44 & #45: map-wave multi_active_quest exemption
# Mark prior active fixture quests terminal so only our map wave quests are active.
sqlite3 "$BP3_DB" "UPDATE quests SET status='landed' WHERE status='active';"
mkdir -p docs/maps/wave-ok docs/maps/wave-bad docs/quests/2026-12-10-w1a docs/quests/2026-12-10-w1b
printf '{"version":1,"quest":"2026-12-10-w1a","status":"proposed","date":"2026-12-10","title":"W1A","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"code","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}\n' > docs/quests/2026-12-10-w1a/quest.json
printf '{"version":1,"quest":"2026-12-10-w1b","status":"proposed","date":"2026-12-10","title":"W1B","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"code","intent":"i","output":"b.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}\n' > docs/quests/2026-12-10-w1b/quest.json
cat > docs/maps/wave-ok/map.json <<'EOF'
{
  "version": 1,
  "id": "wave-ok",
  "title": "Disjoint Wave Map",
  "tldr": "Two disjoint Wave 1 quests sharing an allowlisted overlap file.",
  "context": "Warden multi_active_quest exemption fixture.",
  "status": "proposed",
  "overlap_files": ["dune"],
  "tracks": [
    {"id": "t1", "title": "Track 1"},
    {"id": "t2", "title": "Track 2"}
  ],
  "quests": [
    {"slug": "2026-12-10-w1a", "track": "t1", "summary": "A", "owns": ["src/a/**", "dune"]},
    {"slug": "2026-12-10-w1b", "track": "t2", "summary": "B", "owns": ["src/b/**", "dune"]}
  ]
}
EOF
cat > docs/maps/wave-bad/map.json <<'EOF'
{
  "version": 1,
  "id": "wave-bad",
  "title": "Overlapping Wave Map",
  "tldr": "Two overlapping Wave 1 quests.",
  "context": "Warden negative fixture.",
  "status": "proposed",
  "tracks": [
    {"id": "t1", "title": "Track 1"},
    {"id": "t2", "title": "Track 2"}
  ],
  "quests": [
    {"slug": "2026-12-10-w1a", "track": "t1", "summary": "A", "owns": ["src/shared/**"]},
    {"slug": "2026-12-10-w1b", "track": "t2", "summary": "B", "owns": ["src/shared/core.ml"]}
  ]
}
EOF
git add docs/maps/wave-ok/map.json docs/maps/wave-bad/map.json docs/quests/2026-12-10-w1a/quest.json docs/quests/2026-12-10-w1b/quest.json && git commit -qm "docs: add wave-ok and wave-bad map fixtures"
bp map start wave-ok >/dev/null
bp q c 2026-12-10-w1a --file docs/quests/2026-12-10-w1a/quest.json >/dev/null
bp q c 2026-12-10-w1b --file docs/quests/2026-12-10-w1b/quest.json >/dev/null
# Disjoint active map Wave 1 clears multi_active_quest!
out_mw_ok=$(bp warden 2026-12-10-w1a --no-sessions)
assert jq -e '.ok == true and all(.findings[]; .rule != "multi_active_quest")' <<< "$out_mw_ok" >/dev/null
# Adding an unrelated rogue active quest fires multi_active_quest (3 active quests, 2 independent units)
bp q c 2026-12-10-wrogue --type default >/dev/null
out_mw_rogue=$(bp warden 2026-12-10-w1a --no-sessions)
assert jq -e 'any(.findings[]; .rule == "multi_active_quest" and .severity == "major" and .observed == "3 active quests (2 independent units)")' <<< "$out_mw_rogue" >/dev/null
bp q d 2026-12-10-wrogue --reason "cleanup rogue" >/dev/null
# Switching to an overlapping active map fires multi_active_quest!
bp map cancel wave-ok --reason "switch to overlap fixture" >/dev/null
bp map start wave-bad >/dev/null
out_mw_bad=$(bp warden 2026-12-10-w1a --no-sessions)
assert jq -e 'any(.findings[]; .rule == "multi_active_quest" and .severity == "major" and .observed == "2 active quests")' <<< "$out_mw_bad" >/dev/null
bp map cancel wave-bad --reason "cleanup" >/dev/null
bp q d 2026-12-10-w1a --reason "cleanup" >/dev/null
bp q d 2026-12-10-w1b --reason "cleanup" >/dev/null

# 23. Tickets #47 + #48: shrinking Simplifier cut downgrades red_ink_baseline_rewrite & 1st-back
# red_ink_slice_thrash to Minor [simplification-cut], and mid-walk owner /auto-red-ink delegation
# passes across remaining slices + /compact (even when quest_sessions only recorded post-/compact induct).
mkdir -p docs/quests/2026-12-11-qsimp
cat > docs/quests/2026-12-11-qsimp/quest.json <<'EOF'
{
  "version": 1,
  "quest": "2026-12-11-qsimp",
  "status": "proposed",
  "date": "2026-12-11",
  "title": "Simplifier Cut Fixture",
  "tldr": "Exercise shrinking Simplifier cut and mid-walk auto-red-ink across compact.",
  "bump": "minor",
  "lifecycle": "alpha",
  "chapters": {
    "shape": {
      "problem": "Build 6-dim DuckDB statistical factory with parquet export",
      "goal": "Analyze trades with DuckDB, Parquet, and --emit-desk",
      "success_picture": ["DuckDB rollup table", "Parquet archive export"]
    },
    "scope": {
      "in": ["duckdb ingest", "parquet export", "emit desk flag"],
      "out": ["gui"]
    },
    "contract": {
      "inputs": ["--emit-desk", "--out", "--db"],
      "outputs": ["parquet table", "rollup json"],
      "error_codes": ["E_DUCKDB", "E_PARQUET", "E_EMIT", "E_BAD_SQL"]
    },
    "nodes": [
      {"id": "node-s-1", "title": "S1", "tldr": "Implement trade viewer core cleanly.", "kind": "code", "lane": "micro", "intent": "i", "output": "a.txt", "acceptance": {"objective": "o", "prove_by": ["p"], "done_when": "d"}}
    ]
  }
}
EOF
git add docs/quests/2026-12-11-qsimp/quest.json && git commit -qm "docs: frame qsimp"
simp_agy="$work/simp-agy"
mkdir -p "$simp_agy/conv-simp-compact/.system_generated/logs"
t_s0=$((t_base - 900))
BP3_SESSION_ID=conv-simp-compact bp red-ink start --quest 2026-12-11-qsimp >/dev/null
BP3_SESSION_ID=conv-simp-compact bp red-ink advance 2026-12-11-qsimp --owner-quote "shape ok initially" >/dev/null
BP3_SESSION_ID=conv-simp-compact bp red-ink back 2026-12-11-qsimp --to shape --reason "cut duckdb and parquet" >/dev/null
# Shrink active shape + scope.in + contract while appending scope.out + decisions
cat > docs/quests/2026-12-11-qsimp/quest.red-ink.json <<'EOF'
{
  "version": 1,
  "quest": "2026-12-11-qsimp",
  "status": "proposed",
  "date": "2026-12-11",
  "title": "Simplifier Cut Fixture",
  "tldr": "Exercise shrinking Simplifier cut and mid-walk auto-red-ink across compact.",
  "bump": "minor",
  "lifecycle": "alpha",
  "chapters": {
    "shape": {
      "problem": "Read-only SQLite trade viewer",
      "goal": "Inspect trades directly from SQLite",
      "success_picture": ["SQLite rollup view"]
    },
    "scope": {
      "in": ["sqlite rollup"],
      "out": ["gui", "duckdb", "parquet", "--emit-desk", "--out"]
    },
    "contract": {
      "inputs": ["--db"],
      "outputs": ["rollup json"],
      "error_codes": ["E_BAD_SQL"]
    },
    "decisions": [
      {"topic": "simplifier", "before": "duckdb", "after": "sqlite", "owner_words": "cut it", "date": "2026-12-11"}
    ],
    "nodes": [
      {"id": "node-s-1", "title": "S1", "tldr": "Implement trade viewer core cleanly.", "kind": "code", "lane": "micro", "intent": "i", "output": "a.txt", "acceptance": {"objective": "o", "prove_by": ["p"], "done_when": "d"}}
    ]
  }
}
EOF
BP3_SESSION_ID=conv-simp-compact bp red-ink advance 2026-12-11-qsimp --owner-quote "lgtm shrunk shape" >/dev/null
BP3_SESSION_ID=conv-simp-compact bp red-ink advance 2026-12-11-qsimp --owner-quote "lgtm output" >/dev/null
deleg_quote="can we auto red ink the rest? this should be straightforward"
for _i in 1 2 3 4 5 6 7 8; do
  BP3_SESSION_ID=conv-simp-compact bp red-ink advance 2026-12-11-qsimp --owner-quote "$deleg_quote" >/dev/null
done
# Backdate red_ink_events sequentially starting at t_s0 (15m before post-/compact induct!)
for seq_idx in $(seq 1 13); do
  ts_i=$(iso_of $((t_s0 + seq_idx * 10)))
  sqlite3 "$BP3_DB" "UPDATE red_ink_events SET ts='$ts_i' WHERE target_slug='2026-12-11-qsimp' AND seq=$seq_idx;"
done
# Record quest_sessions ONLY at post-/compact induct (t_base) so pre-/compact red-ink relies on Start.ev_ts floor!
sqlite3 "$BP3_DB" "INSERT INTO quest_sessions (repo_id, quest, session_id, harness, first_seen_at, last_seen_at, phases_json) VALUES
  ($repo_id, '2026-12-11-qsimp', 'conv-simp-compact', 'agy', '$(iso_of "$t_base")', '$(iso_of $((t_base + 30)))', '[{\"phase\":\"induct\",\"ts\":$t_base}]');"
cat > "$simp_agy/conv-simp-compact/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_s0 + 15)))","content":"<USER_REQUEST>\nshape ok initially\n</USER_REQUEST>"}
{"step_index":2,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_s0 + 35)))","content":"<USER_REQUEST>\nlgtm shrunk shape\n</USER_REQUEST>"}
{"step_index":3,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_s0 + 45)))","content":"<USER_REQUEST>\nlgtm output\n</USER_REQUEST>"}
{"step_index":4,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_s0 + 55)))","content":"<USER_REQUEST>\n$deleg_quote\n</USER_REQUEST>"}
{"step_index":5,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_base - 60)))","content":"<USER_REQUEST>\n/compact\n</USER_REQUEST>"}
{"step_index":6,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of "$t_base")","content":"<USER_REQUEST>\n/induct-yolo 2026-12-11-qsimp\n</USER_REQUEST>"}
EOF
out_simp=$(bp warden 2026-12-11-qsimp --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$simp_agy")
assert jq -e 'any(.findings[]; .rule == "red_ink_baseline_rewrite" and .severity == "minor" and (.observed | contains("[simplification-cut]")))' <<< "$out_simp" >/dev/null
assert jq -e 'any(.findings[]; .rule == "red_ink_slice_thrash" and .severity == "minor" and (.observed | contains("[simplification-cut]")))' <<< "$out_simp" >/dev/null
assert jq -e 'all(.findings[]; .rule != "red_ink_lgtm_unverified")' <<< "$out_simp" >/dev/null
rm -f docs/quests/2026-12-11-qsimp/quest.red-ink.json

# 20. Ticket #49: bp3 warden human-log redacts Discord webhooks & tokens in JSON and table output
sec_agy="$work/sec-agy"
mkdir -p "$sec_agy/conv-sec-49/.system_generated/logs"
cat > "$sec_agy/conv-sec-49/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of "$t_base")","content":"<USER_REQUEST>\nUse https://discord.com/api/v10/webhooks/123456789/SecretTokenValue999 and ghp_1234567890abcdefghij123456\n</USER_REQUEST>"}
EOF
out_sec_json=$(bp warden human-log --session conv-sec-49 --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$sec_agy")
assert jq -e '.ok == true and (.interactions | length) == 1' <<< "$out_sec_json" >/dev/null
assert jq -e '(.interactions[0].human_said | contains("https://discord.com/api/webhooks/[REDACTED]")) and (.interactions[0].human_said | contains("SecretTokenValue999") | not) and (.interactions[0].human_said | contains("ghp_1234567890abcdefghij123456") | not)' <<< "$out_sec_json" >/dev/null
out_sec_tbl=$(bp warden human-log --session conv-sec-49 --format table --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$sec_agy")
assert grep -Fq 'discord.com/api/webhooks/[REDACTED]' <<< "$out_sec_tbl"
if grep -q 'SecretTokenValue999' <<< "$out_sec_tbl"; then fail "table leaked discord webhook token"; fi

# 21. Ticket #74: feedback.json proposals[].disposition 'applied <sha> (wave-auto)' exempts
# post_land_bugfix both on the quest branch and from master (refs/heads/quest/<q> fallback),
# while unrecorded post-land commits still emit Major post_land_bugfix.
mkdir -p docs/quests/2026-12-12-qwaveauto
cat > docs/quests/2026-12-12-qwaveauto/quest.json <<'EOF'
{"version":1,"quest":"2026-12-12-qwaveauto","status":"proposed","date":"2026-12-12","title":"WaveAuto","tldr":"Verify feedback.json wave-auto SHA exemption.","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"node-wa-1","title":"WA1","tldr":"Land primary node for wave-auto test.","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["./fixture-gate"],"done_when":"d"}}]}}
EOF
git add docs/quests/2026-12-12-qwaveauto/quest.json && git commit -qm "docs: frame qwaveauto"
bp q c 2026-12-12-qwaveauto --file docs/quests/2026-12-12-qwaveauto/quest.json >/dev/null
git checkout -qb quest/2026-12-12-qwaveauto
echo wa1 >> a.txt && git add a.txt && git commit -qm "feat: wa1 node"
sha_wa1=$(git rev-parse HEAD)
bp q 2026-12-12-qwaveauto n node-wa-1 e handoff --commit "$sha_wa1" --reason "wa1" >/dev/null
fixture_grade fixture_q 2026-12-12-qwaveauto n node-wa-1 e grade --verdict ship --reason "clean" >/dev/null
echo wa_fix >> a.txt && git add a.txt && git commit -qm "fix(warden): bounded wave-auto minor"
sha_wa_fix=$(git rev-parse --short=7 HEAD)
cat > docs/quests/2026-12-12-qwaveauto/feedback.json <<EOF
{"version":1,"quest":"2026-12-12-qwaveauto","proposals":[{"id":"p1","disposition":"applied $sha_wa_fix (wave-auto)"}]}
EOF
git add docs/quests/2026-12-12-qwaveauto/feedback.json && git commit -qm "docs(warden): record feedback.json"
# On quest branch (feedback.json on disk): 0 post_land_bugfix
out_wa_branch=$(bp warden 2026-12-12-qwaveauto --no-sessions)
assert jq -e 'all(.findings[]; .rule != "post_land_bugfix")' <<< "$out_wa_branch" >/dev/null
# From master (feedback.json ONLY on refs/heads/quest/2026-12-12-qwaveauto): 0 post_land_bugfix
git checkout -q master
[ ! -f docs/quests/2026-12-12-qwaveauto/feedback.json ] || fail "feedback.json unexpectedly on master"
out_wa_master=$(bp warden 2026-12-12-qwaveauto --no-sessions)
assert jq -e 'all(.findings[]; .rule != "post_land_bugfix")' <<< "$out_wa_master" >/dev/null
# Adding an unrecorded post-land commit on quest branch still triggers Major post_land_bugfix
git checkout -q quest/2026-12-12-qwaveauto
echo wa_unrec >> a.txt && git add a.txt && git commit -qm "fix: unrecorded post-land commit"
git checkout -q master
out_wa_unrec=$(bp warden 2026-12-12-qwaveauto --no-sessions)
assert jq -e 'any(.findings[]; .rule == "post_land_bugfix" and .severity == "major" and .observed == "1 commits")' <<< "$out_wa_unrec" >/dev/null

# 22. Ticket #79: cold Pi grader/pass subagent sessions are excluded from human-log,
# sessions[], --session latest, and human_turns_count while real human sessions remain.
pi_sub="$work/pi-subagent-filter"
mkdir -p "$pi_sub"
t_sub=$(date -u +%s)
cat > "$pi_sub/2026-12-12T10-00-00Z_human-sess-1.jsonl" <<EOF
{"type":"session","version":3,"id":"human-sess-1","timestamp":"$(iso_of "$((t_sub - 10))")","cwd":"/tmp"}
{"type":"message","id":"m1","timestamp":"$(iso_of "$((t_sub - 8))")","message":{"role":"user","content":[{"type":"text","text":"/induct 2026-12-12-qwaveauto"}]}}
{"type":"message","id":"m2","timestamp":"$(iso_of "$((t_sub - 6))")","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"text","text":"ok"}],"usage":{"input":10,"output":5,"cacheRead":0,"cacheWrite":0,"totalTokens":15}}}
EOF
cat > "$pi_sub/2026-12-12T10-05-00Z_cold-grade-1.jsonl" <<EOF
{"type":"session","version":3,"id":"cold-grade-1","timestamp":"$(iso_of "$((t_sub - 5))")","cwd":"/tmp"}
{"type":"message","id":"m1","timestamp":"$(iso_of "$((t_sub - 4))")","message":{"role":"user","content":[{"type":"text","text":"Grade node-wa-1 [correctness] at abc1234 (full SHA abc1234567890) in quest 2026-12-12-qwaveauto, cycle 1.\\nBrief file: /tmp/brief.md"}]}}
{"type":"message","id":"m2","timestamp":"$(iso_of "$((t_sub - 3))")","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"text","text":"VERDICT: ship"}],"usage":{"input":10,"output":5,"cacheRead":0,"cacheWrite":0,"totalTokens":15}}}
EOF
cat > "$pi_sub/2026-12-12T10-06-00Z_cold-pass-1.jsonl" <<EOF
{"type":"session","version":3,"id":"cold-pass-1","timestamp":"$(iso_of "$((t_sub - 2))")","cwd":"/tmp"}
{"type":"message","id":"m1","timestamp":"$(iso_of "$((t_sub - 1))")","message":{"role":"user","content":[{"type":"text","text":"Pass quest/exit [red-chair] (quest 2026-12-12-qwaveauto)\\nRead brief."}]}}
{"type":"message","id":"m2","timestamp":"$(iso_of "$t_sub")","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"text","text":"ok"}],"usage":{"input":10,"output":5,"cacheRead":0,"cacheWrite":0,"totalTokens":15}}}
EOF
touch -t 202612121000 "$pi_sub/2026-12-12T10-00-00Z_human-sess-1.jsonl"
touch -t 202612121005 "$pi_sub/2026-12-12T10-05-00Z_cold-grade-1.jsonl"
touch -t 202612121006 "$pi_sub/2026-12-12T10-06-00Z_cold-pass-1.jsonl"
out_hl_q=$(bp warden human-log 2026-12-12-qwaveauto --dir "$work/empty" --pi-dir "$pi_sub" --agy-dir "$work/empty")
assert jq -e '.ok == true and .sessions == ["human-sess-1"] and (.interactions | length) == 1 and .interactions[0].session_id == "human-sess-1"' <<< "$out_hl_q" >/dev/null
out_hl_latest=$(bp warden human-log --session latest --dir "$work/empty" --pi-dir "$pi_sub" --agy-dir "$work/empty")
assert jq -e '.ok == true and .scope == "session" and .session_id == "human-sess-1" and .sessions == ["human-sess-1"] and (.interactions | length) == 1' <<< "$out_hl_latest" >/dev/null
out_hl_cold=$(bp warden human-log --session cold-grade-1 --dir "$work/empty" --pi-dir "$pi_sub" --agy-dir "$work/empty")
assert jq -e '.ok == true and .sessions == [] and (.interactions | length) == 0' <<< "$out_hl_cold" >/dev/null
out_w_cold=$(bp warden --session cold-grade-1 --dir "$work/empty" --pi-dir "$pi_sub" --agy-dir "$work/empty")
assert jq -e '.ok == true and .human_turns_count == 0' <<< "$out_w_cold" >/dev/null

printf 'warden group: ok (%s assertions)\n' "$checks"
}

audit_commits() {
warden_setup
# 23. Ticket #90: strictly additive post-land test-only commit reports Minor post_land_test_coverage
# (0 post_land_bugfix), while weakened test line (d > 0) or mixed prod+test reports Major post_land_bugfix.
git checkout -q -b quest/2026-12-13-qtestcov
mkdir -p docs/quests/2026-12-13-qtestcov test
cat > docs/quests/2026-12-13-qtestcov/quest.json <<'EOF'
{"version":1,"quest":"2026-12-13-qtestcov","status":"proposed","date":"2026-12-13","title":"TestCov","tldr":"Test coverage split.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","success_picture":["s"]},"scope":{"in":["i"],"out":["o"]},"nodes":[{"id":"node-tc-1","title":"TC1","tldr":"Land base code.","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["./fixture-gate"],"done_when":"d"}}]}}
EOF
git add docs/quests/2026-12-13-qtestcov/quest.json && git commit -qm "docs: frame qtestcov"
bp q c 2026-12-13-qtestcov --file docs/quests/2026-12-13-qtestcov/quest.json >/dev/null
echo tc_base >> a.txt && git add a.txt && git commit -qm "feat: tc base"
sha_tc1=$(git rev-parse HEAD)
bp q 2026-12-13-qtestcov n node-tc-1 e handoff --commit "$sha_tc1" --reason "tc1" >/dev/null
fixture_grade fixture_q 2026-12-13-qtestcov n node-tc-1 e grade --verdict ship --reason "clean" >/dev/null
# 23a. Strictly additive test-only commit (+3 -0 across test/ + *.test.mjs) -> Minor post_land_test_coverage, 0 post_land_bugfix
printf 'line1\nline2\n' > test/test_materials.ml
printf 'export const ok = true;\n' > extension.test.mjs
git add test/test_materials.ml extension.test.mjs && git commit -qm "test: add grader-requested coverage"
out_tc_add=$(bp warden 2026-12-13-qtestcov --no-sessions)
assert jq -e 'any(.findings[]; .rule == "post_land_test_coverage" and .severity == "minor" and .observed == "1 commits")' <<< "$out_tc_add" >/dev/null
assert jq -e 'all(.findings[]; .rule != "post_land_bugfix")' <<< "$out_tc_add" >/dev/null
# 23b. Deleting/modifying an existing test line (+1 -1) -> Major post_land_bugfix
printf 'line1\nline2_changed\n' > test/test_materials.ml
git add test/test_materials.ml && git commit -qm "test: weaken existing line"
out_tc_weak=$(bp warden 2026-12-13-qtestcov --no-sessions)
assert jq -e 'any(.findings[]; .rule == "post_land_test_coverage" and .severity == "minor" and .observed == "1 commits")' <<< "$out_tc_weak" >/dev/null
assert jq -e 'any(.findings[]; .rule == "post_land_bugfix" and .severity == "major" and .observed == "1 commits")' <<< "$out_tc_weak" >/dev/null
# 23c. Mixed prod + additive test commit -> Major post_land_bugfix (2 commits)
echo tc_prod >> a.txt
printf 'line3\n' >> test/test_materials.ml
git add a.txt test/test_materials.ml && git commit -qm "fix: prod plus test"
out_tc_mix=$(bp warden 2026-12-13-qtestcov --no-sessions)
assert jq -e 'any(.findings[]; .rule == "post_land_test_coverage" and .severity == "minor" and .observed == "1 commits")' <<< "$out_tc_mix" >/dev/null
assert jq -e 'any(.findings[]; .rule == "post_land_bugfix" and .severity == "major" and .observed == "2 commits")' <<< "$out_tc_mix" >/dev/null
git checkout -q master

# 23d. Ticket #101: hunk-verified 4+/1- and multi-file 10+/1- assertion strengthening -> Minor post_land_test_coverage,
# while assertion-deletion weakening and mixed prod+test remain Major post_land_bugfix.
git checkout -q -b quest/2026-12-13-qtest101
mkdir -p docs/quests/2026-12-13-qtest101 test
cat > docs/quests/2026-12-13-qtest101/quest.json <<'EOF'
{"version":1,"quest":"2026-12-13-qtest101","status":"proposed","date":"2026-12-13","title":"TestStrengthen101","tldr":"Assertion strengthening split.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","success_picture":["s"]},"scope":{"in":["i"],"out":["o"]},"nodes":[{"id":"node-t101-1","title":"T101","tldr":"Land base code.","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["./fixture-gate"],"done_when":"d"}}]}}
EOF
printf 'let check () =\n  let expected = [\n    "--topic";\n  ] in\n  assert_equal 2 (List.length expected)\n' > test/test_101.ml
printf 'test("base", () => { assert.equal(1, 1); });\n' > extension_101.test.mjs
git add docs/quests/2026-12-13-qtest101/quest.json test/test_101.ml extension_101.test.mjs && git commit -qm "docs: frame qtest101"
bp q c 2026-12-13-qtest101 --file docs/quests/2026-12-13-qtest101/quest.json >/dev/null
echo t101_base >> a.txt && git add a.txt && git commit -qm "feat: t101 base"
sha_t101=$(git rev-parse HEAD)
bp q 2026-12-13-qtest101 n node-t101-1 e handoff --commit "$sha_t101" --reason "t101" >/dev/null
fixture_grade fixture_q 2026-12-13-qtest101 n node-t101-1 e grade --verdict ship --reason "clean" >/dev/null
# Commit 1: +4/-1 literal expectation expansion (book-eater 46ef5a2 shape) -> Minor post_land_test_coverage
printf 'let check () =\n  let expected = [\n    (if true then\n       "be --json sessions search Jacobian --topic ml/karpathy"\n     else\n       "be --json quiz due --topic ml/karpathy");\n  ] in\n  assert_equal 2 (List.length expected)\n' > test/test_101.ml
git add test/test_101.ml && git commit -qm "test(skills): require exact read examples"
# Commit 2: multi-file +10/-1 assertion replacement + +1/-0 addition (book-eater 3df64ce shape) -> Minor post_land_test_coverage (2 commits)
printf 'let check () =\n  let expected = [\n    (if true then\n       "be --json sessions search Jacobian --topic ml/karpathy"\n     else\n       "be --json quiz due --topic ml/karpathy");\n  ] in\n  let focus () = "child" in\n  assert_equal "child" (focus ());\n  let topics = List.sort String.compare expected in\n  assert_equal 1 (List.length topics);\n  assert_equal "child" (focus ())\n' > test/test_101.ml
printf 'test("base", () => { assert.equal(1, 1); });\ntest("extra", () => { assert.deepEqual([1], [1]); });\n' > extension_101.test.mjs
git add test/test_101.ml extension_101.test.mjs && git commit -qm "test(study): strengthen assertions"
out_101_ok=$(bp warden 2026-12-13-qtest101 --no-sessions)
assert jq -e 'any(.findings[]; .rule == "post_land_test_coverage" and .severity == "minor" and .observed == "2 commits")' <<< "$out_101_ok" >/dev/null
assert jq -e 'all(.findings[]; .rule != "post_land_bugfix")' <<< "$out_101_ok" >/dev/null
# Commit 3: assertion-deletion weakening padded with non-assertion lines -> Major post_land_bugfix (1 commit)
printf 'let check () =\n  let expected = [\n    (if true then\n       "be --json sessions search Jacobian --topic ml/karpathy"\n     else\n       "be --json quiz due --topic ml/karpathy");\n  ] in\n  let focus () = "child" in\n  let _ = focus () in\n  let _ = expected in\n  let topics = List.sort String.compare expected in\n  assert_equal 1 (List.length topics);\n  assert_equal "child" (focus ())\n' > test/test_101.ml
git add test/test_101.ml && git commit -qm "test: drop focus assertion"
out_101_weak=$(bp warden 2026-12-13-qtest101 --no-sessions)
assert jq -e 'any(.findings[]; .rule == "post_land_test_coverage" and .severity == "minor" and .observed == "2 commits")' <<< "$out_101_weak" >/dev/null
assert jq -e 'any(.findings[]; .rule == "post_land_bugfix" and .severity == "major" and .observed == "1 commits")' <<< "$out_101_weak" >/dev/null
git checkout -q master

# 24. Ticket #92: pre- vs post-Shape-LGTM red_ink_baseline_rewrite phase split with concrete changed items
mkdir -p docs/quests/2026-12-13-qphase
cat > docs/quests/2026-12-13-qphase/quest.json <<'EOF'
{"version":1,"quest":"2026-12-13-qphase","status":"proposed","date":"2026-12-13","title":"PhaseSplit","tldr":"Phase-split baseline churn fixture.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"orig problem","goal":"orig goal","success_picture":["orig sp1","orig sp2"]},"scope":{"in":["orig in1","orig in2"],"out":["shared out"]},"nodes":[{"id":"node-ph-1","title":"PH1","tldr":"Land phase fixture.","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
git add docs/quests/2026-12-13-qphase/quest.json && git commit -qm "docs: frame qphase"
bp red-ink start --quest 2026-12-13-qphase >/dev/null
# 24a. Exploratory >50% rewrite BEFORE Shape LGTM -> ONLY Minor [pre-shape-lgtm] (#shape) with concrete items, 0 Major
cat > docs/quests/2026-12-13-qphase/quest.red-ink.json <<'EOF'
{"version":1,"quest":"2026-12-13-qphase","status":"proposed","date":"2026-12-13","title":"PhaseSplit","tldr":"Phase-split baseline churn fixture.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"shaped problem","goal":"shaped goal","success_picture":["shaped sp1","shaped sp2"]},"scope":{"in":["shaped in1","shaped in2"],"out":["shared out"]},"nodes":[{"id":"node-ph-1","title":"PH1","tldr":"Land phase fixture.","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
bp red-ink advance 2026-12-13-qphase --owner-quote "shape lgtm" >/dev/null
out_ph_pre=$(bp warden 2026-12-13-qphase --no-sessions)
assert jq -e 'any(.findings[]; .rule == "red_ink_baseline_rewrite" and .severity == "minor" and .evidence_ref == "red-ink:2026-12-13-qphase#shape" and (.observed | contains("[pre-shape-lgtm]")) and (.summary | contains("orig problem") and contains("shaped problem")))' <<< "$out_ph_pre" >/dev/null
assert jq -e 'all(.findings[]; (.rule != "red_ink_baseline_rewrite") or (.severity == "minor"))' <<< "$out_ph_pre" >/dev/null
# 24b. Late >50% rework AFTER Shape LGTM -> Major [post-shape-lgtm] (#post-shape) with concrete items alongside pre-shape Minor
cat > docs/quests/2026-12-13-qphase/quest.red-ink.json <<'EOF'
{"version":1,"quest":"2026-12-13-qphase","status":"proposed","date":"2026-12-13","title":"PhaseSplit","tldr":"Phase-split baseline churn fixture.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"late problem","goal":"late goal","success_picture":["late sp1","late sp2"]},"scope":{"in":["late in1","late in2"],"out":["shared out"]},"nodes":[{"id":"node-ph-1","title":"PH1","tldr":"Land phase fixture.","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
out_ph_post=$(bp warden 2026-12-13-qphase --no-sessions)
assert jq -e 'any(.findings[]; .rule == "red_ink_baseline_rewrite" and .severity == "minor" and .evidence_ref == "red-ink:2026-12-13-qphase#shape")' <<< "$out_ph_post" >/dev/null
assert jq -e 'any(.findings[]; .rule == "red_ink_baseline_rewrite" and .severity == "major" and .evidence_ref == "red-ink:2026-12-13-qphase#post-shape" and (.observed | contains("[post-shape-lgtm]")) and (.summary | contains("shaped problem") and contains("late problem")))' <<< "$out_ph_post" >/dev/null
rm -f docs/quests/2026-12-13-qphase/quest.red-ink.json

# 25. Ticket #94: vacuous_test_bounce scans FINDINGS sections, ignoring passing mutant receipts in CHECKED
mkdir -p docs/quests/2026-12-13-qvacuous
cat > docs/quests/2026-12-13-qvacuous/quest.json <<'EOF'
{"version":1,"quest":"2026-12-13-qvacuous","status":"proposed","date":"2026-12-13","title":"VacuousScope","tldr":"Findings-scoped vacuous bounce fixture.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","success_picture":["s"]},"scope":{"in":["i"],"out":["o"]},"nodes":[{"id":"node-v-fp","title":"VFP","tldr":"False-positive CHECKED mutant receipt.","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["./fixture-gate"],"done_when":"d"}},{"id":"node-v-tp","title":"VTP","tldr":"True-positive FINDINGS vacuous test.","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["./fixture-gate"],"done_when":"d"}}]}}
EOF
git add docs/quests/2026-12-13-qvacuous/quest.json && git commit -qm "docs: frame qvacuous"
bp q c 2026-12-13-qvacuous --file docs/quests/2026-12-13-qvacuous/quest.json >/dev/null
echo vfp1 >> a.txt && git add a.txt && git commit -qm "vfp c1"
sha_vfp=$(git rev-parse HEAD)
bp q 2026-12-13-qvacuous n node-v-fp e handoff --commit "$sha_vfp" --reason "vfp c1" >/dev/null
fixture_grade fixture_q 2026-12-13-qvacuous n node-v-fp e grade --verdict needs_fix --reason "$(printf 'VERDICT: needs_fix\nFINDINGS:\n1. [major] stale desk fingerprints\n2. [major] inventory cardinality assertion\nCHECKED: All five Parquet mutant families passed.')" >/dev/null
echo vfp2 >> a.txt && git add a.txt && git commit -qm "vfp c2"
sha_vfp2=$(git rev-parse HEAD)
bp q 2026-12-13-qvacuous n node-v-fp e handoff --commit "$sha_vfp2" --reason "vfp c2" >/dev/null
fixture_grade fixture_q 2026-12-13-qvacuous n node-v-fp e grade --verdict ship --reason "clean" >/dev/null
echo vtp1 >> a.txt && git add a.txt && git commit -qm "vtp c1"
sha_vtp=$(git rev-parse HEAD)
bp q 2026-12-13-qvacuous n node-v-tp e handoff --commit "$sha_vtp" --reason "vtp c1" >/dev/null
fixture_grade fixture_q 2026-12-13-qvacuous n node-v-tp e grade --verdict needs_fix --reason "$(printf 'VERDICT: needs_fix\nFINDINGS:\n1. [major] terminal-cli test stays green under mutant deletion\nCHECKED: build ok')" >/dev/null
echo vtp2 >> a.txt && git add a.txt && git commit -qm "vtp c2"
sha_vtp2=$(git rev-parse HEAD)
bp q 2026-12-13-qvacuous n node-v-tp e handoff --commit "$sha_vtp2" --reason "vtp c2" >/dev/null
fixture_grade fixture_q 2026-12-13-qvacuous n node-v-tp e grade --verdict ship --reason "clean" >/dev/null
out_vac=$(bp warden 2026-12-13-qvacuous --no-sessions)
assert jq -e 'all(.findings[]; (.rule != "vacuous_test_bounce") or (.node != "node-v-fp"))' <<< "$out_vac" >/dev/null
assert jq -e 'any(.findings[]; .rule == "vacuous_test_bounce" and .severity == "major" and .node == "node-v-tp" and .evidence_ref == "ledger:node-v-tp:c1")' <<< "$out_vac" >/dev/null

# 25b. Ticket #98: fixture-blocked mutant suite must NOT fire vacuous_test_bounce; survived mutant MUST fire
mkdir -p docs/quests/2026-12-13-qmutant98
cat > docs/quests/2026-12-13-qmutant98/quest.json <<'EOF'
{"version":1,"quest":"2026-12-13-qmutant98","status":"proposed","date":"2026-12-13","title":"MutantBlockedVsSurvived","tldr":"Paired fixture-blocked vs survived mutant fixture.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","success_picture":["s"]},"scope":{"in":["i"],"out":["o"]},"nodes":[{"id":"node-m-blocked","title":"MBlocked","tldr":"Mutant suite blocked by stale fixture.","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["./fixture-gate"],"done_when":"d"}},{"id":"node-m-survived","title":"MSurvived","tldr":"Mutant survived weak assertion.","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["./fixture-gate"],"done_when":"d"}}]}}
EOF
git add docs/quests/2026-12-13-qmutant98/quest.json && git commit -qm "docs: frame qmutant98"
bp q c 2026-12-13-qmutant98 --file docs/quests/2026-12-13-qmutant98/quest.json >/dev/null
echo mb1 >> a.txt && git add a.txt && git commit -qm "mb c1"
sha_mb1=$(git rev-parse HEAD)
bp q 2026-12-13-qmutant98 n node-m-blocked e handoff --commit "$sha_mb1" --reason "mb c1" >/dev/null
fixture_grade fixture_q 2026-12-13-qmutant98 n node-m-blocked e grade --verdict needs_fix --reason "$(printf 'VERDICT: needs_fix\nFINDINGS:\n1. [major] old fixtures preventing the existing frontier mutant tests from running; mutant suite could not start.\nCHECKED: lint ok')" >/dev/null
echo mb2 >> a.txt && git add a.txt && git commit -qm "mb c2"
sha_mb2=$(git rev-parse HEAD)
bp q 2026-12-13-qmutant98 n node-m-blocked e handoff --commit "$sha_mb2" --reason "mb c2" >/dev/null
fixture_grade fixture_q 2026-12-13-qmutant98 n node-m-blocked e grade --verdict ship --reason "clean" >/dev/null
echo ms1 >> a.txt && git add a.txt && git commit -qm "ms c1"
sha_ms1=$(git rev-parse HEAD)
bp q 2026-12-13-qmutant98 n node-m-survived e handoff --commit "$sha_ms1" --reason "ms c1" >/dev/null
fixture_grade fixture_q 2026-12-13-qmutant98 n node-m-survived e grade --verdict needs_fix --reason "$(printf 'VERDICT: needs_fix\nFINDINGS:\n1. [major] frontier mutant survived because test did not assert output values.\nCHECKED: build ok')" >/dev/null
echo ms2 >> a.txt && git add a.txt && git commit -qm "ms c2"
sha_ms2=$(git rev-parse HEAD)
bp q 2026-12-13-qmutant98 n node-m-survived e handoff --commit "$sha_ms2" --reason "ms c2" >/dev/null
fixture_grade fixture_q 2026-12-13-qmutant98 n node-m-survived e grade --verdict ship --reason "clean" >/dev/null
out_m98=$(bp warden 2026-12-13-qmutant98 --no-sessions)
assert jq -e 'all(.findings[]; (.rule != "vacuous_test_bounce") or (.node != "node-m-blocked"))' <<< "$out_m98" >/dev/null
assert jq -e 'any(.findings[]; .rule == "vacuous_test_bounce" and .severity == "major" and .node == "node-m-survived" and .evidence_ref == "ledger:node-m-survived:c1")' <<< "$out_m98" >/dev/null

printf 'warden commits: ok (%s assertions)\n' "$checks"
}

# Keep the session timing cases and their sleeps off the commit audit's
# timeline. No earlier quest or transcript belongs to these map probes.
audit_maps() {
warden_setup
# 26. Ticket #96: bp3 warden <map-slug> and human-log <map-slug> with recursive child-quest scope, statusline discovery, and E_CONFLICT
mkdir -p docs/maps/pred-term docs/quests/child-q1 "$work/pi_map"
cat > docs/quests/child-q1/quest.json <<'EOF'
{"version":1,"quest":"child-q1","status":"proposed","date":"2026-12-13","title":"Child Q1","tldr":"Child quest.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","success_picture":["s"]},"scope":{"in":["i"],"out":["o"]},"nodes":[{"id":"node-c-1","title":"C1","tldr":"Child node.","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
cat > docs/maps/pred-term/map.json <<'EOF'
{"version":1,"id":"pred-term","title":"Predictor Terminal","tldr":"Map target fixture.","context":"ctx","status":"proposed","tracks":[{"id":"core","title":"Core"}],"quests":[{"slug":"child-q1","track":"core","summary":"Child 1","depends_on":[],"owns":["src/c1/**"]}]}
EOF
git add docs/quests/child-q1/quest.json docs/maps/pred-term/map.json && git commit -qm "docs: frame pred-term map"

BP3_SESSION_ID=map-s1 bp red-ink start --map pred-term >/dev/null
now_iso=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
cat > "$work/pi_map/map-s1.jsonl" <<EOF
{"type":"session","id":"map-s1","timestamp":"$now_iso"}
{"type":"message","timestamp":"$now_iso","message":{"role":"user","content":[{"type":"text","text":"bp3 red-ink start --map pred-term shape lgtm"}]}}
{"type":"message","timestamp":"$now_iso","message":{"role":"assistant","content":[{"type":"toolCall","name":"edit_file","arguments":{"Path":"docs/quests/child-q1/quest.red-ink.json"}}]}}
{"type":"message","timestamp":"$now_iso","message":{"role":"user","content":[{"type":"text","text":"child q1 plan lgtm"}]}}
EOF
BP3_SESSION_ID=map-s1 bp red-ink advance pred-term --owner-quote "shape lgtm" >/dev/null
BP3_SESSION_ID=map-s1 bp red-ink advance pred-term --owner-quote "child q1 plan lgtm" >/dev/null
BP3_SESSION_ID=map-s1 bp red-ink back pred-term --to shape --reason "rethink tracks" >/dev/null

out_w_map=$(bp warden pred-term --dir "$work/empty" --pi-dir "$work/pi_map" --agy-dir "$work/empty")
assert jq -e '.ok == true and .scope == "map" and .map == "pred-term" and .quests == [] and .sessions_scanned >= 1 and .human_turns_count >= 2' <<< "$out_w_map" >/dev/null
assert jq -e 'any(.findings[]; .rule == "red_ink_slice_thrash")' <<< "$out_w_map" >/dev/null
assert jq -e 'all(.findings[]; .rule != "red_ink_lgtm_unverified")' <<< "$out_w_map" >/dev/null

out_hl_map=$(bp warden human-log pred-term --phase red-ink --dir "$work/empty" --pi-dir "$work/pi_map" --agy-dir "$work/empty")
assert jq -e '.ok == true and .scope == "map" and .map == "pred-term" and (.sessions | index("map-s1") != null) and any(.interactions[]; .human_said | contains("child q1 plan lgtm"))' <<< "$out_hl_map" >/dev/null

# 26b. Statusline-only discovery for a map session without s_session_id or transcript slug mention
mkdir -p docs/maps/pred-sts .git/bp3/session-to-statusline
cat > docs/maps/pred-sts/map.json <<'EOF'
{"version":1,"id":"pred-sts","title":"Statusline Map","tldr":"Statusline map discovery.","context":"ctx","status":"proposed","tracks":[{"id":"core","title":"Core"}],"quests":[]}
EOF
cat > .git/bp3/session-to-statusline/sts-map-s2.json <<'EOF'
{"session_id":"sts-map-s2","target_kind":"map","quest":null,"map":"pred-sts","mode":"red-ink","desk":null,"red_ink_path":"docs/maps/pred-sts/map.red-ink.json","updated_ts":1797156999}
EOF
cat > "$work/pi_map/sts-map-s2.jsonl" <<EOF
{"type":"session","id":"sts-map-s2","timestamp":"$now_iso"}
{"type":"message","timestamp":"$now_iso","message":{"role":"user","content":[{"type":"text","text":"statusline map looks great"}]}}
EOF
out_hl_sts=$(bp warden human-log pred-sts --phase red-ink --dir "$work/empty" --pi-dir "$work/pi_map" --agy-dir "$work/empty")
assert jq -e '.ok == true and .scope == "map" and .map == "pred-sts" and (.sessions | index("sts-map-s2") != null) and any(.interactions[]; .human_said | contains("statusline map looks great"))' <<< "$out_hl_sts" >/dev/null

# 26c. Colliding quest + map slug fails closed with E_CONFLICT (exit 1); unknown target fails E_NOT_FOUND (exit 2)
mkdir -p docs/quests/collide-slug docs/maps/collide-slug
cat > docs/quests/collide-slug/quest.json <<'EOF'
{"version":1,"quest":"collide-slug","status":"proposed","date":"2026-12-13","title":"Collide Q","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"code","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
cat > docs/maps/collide-slug/map.json <<'EOF'
{"version":1,"id":"collide-slug","title":"Collide M","tldr":"t","context":"c","status":"proposed","tracks":[{"id":"c","title":"C"}],"quests":[]}
EOF
rc_c1=0; out_c1=$(bp warden collide-slug --no-sessions 2>&1) || rc_c1=$?
assert [ "$rc_c1" -eq 1 ]
assert jq -e '.error.code == "E_CONFLICT"' <<< "$out_c1" >/dev/null
rc_c2=0; out_c2=$(bp warden human-log collide-slug --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$work/empty" 2>&1) || rc_c2=$?
assert [ "$rc_c2" -eq 1 ]
assert jq -e '.error.code == "E_CONFLICT"' <<< "$out_c2" >/dev/null
rc_nf=0; out_nf=$(bp warden no-such-target-xyz --no-sessions 2>&1) || rc_nf=$?
assert [ "$rc_nf" -eq 2 ]
assert jq -e '.error.code == "E_NOT_FOUND"' <<< "$out_nf" >/dev/null
rm -rf docs/maps/pred-sts docs/maps/collide-slug docs/quests/collide-slug docs/maps/pred-term/map.red-ink.json docs/quests/child-q1/quest.red-ink.json .git/bp3/session-to-statusline/sts-map-s2.json

# 27. Ticket #100: Pi session with registration -> /auto-red-ink -> foreign /quest -> /induct -> true mid-author steer -> handoff
#     emits ONLY the true mid-author steer (0 false planning/foreign steers), and emits 0 steers when no mid-author steer occurs.
pi_t100="$work/pi_t100"
mkdir -p "$pi_t100"
bp q c 2026-12-13-q-t100 --type default >/dev/null
bp q 2026-12-13-q-t100 c n1 --kind code >/dev/null
t100_reg=$(date -u +%Y-%m-%dT%H:%M:%S)
sleep 1
t100_plan=$(date -u +%Y-%m-%dT%H:%M:%S)
sleep 1
t100_induct=$(date -u +%Y-%m-%dT%H:%M:%S)
sleep 1
echo t100 > t100.txt && git add t100.txt && git commit -qm "t100 n1"
sha_t100=$(git rev-parse HEAD)
t100_ho=$(date -u +%Y-%m-%dT%H:%M:%S)
t100_receipt=$(bp q 2026-12-13-q-t100 n n1 e handoff --commit "$sha_t100" --reason "t100")
fixture_grade fixture_q 2026-12-13-q-t100 n n1 e grade --verdict ship --reason "ok" >/dev/null
t100_receipt_esc=$(jq -Rs . <<< "$t100_receipt")
# Plant noisy registration-time "induct" phase BEFORE "red-ink" in quest_sessions
reg_epoch=$(date -u +%s)
sqlite3 "$BP3_DB" "
  INSERT INTO quest_sessions(repo_id, quest, session_id, harness, first_seen_at, last_seen_at, phases_json)
  SELECT repo_id, '2026-12-13-q-t100', 'pi-t100-steer', 'pi', '$t100_reg.000Z', '$t100_ho.900Z',
         '[{\"phase\":\"init\",\"ts\":$((reg_epoch - 20))},{\"phase\":\"induct\",\"ts\":$((reg_epoch - 19))},{\"phase\":\"red-ink\",\"ts\":$((reg_epoch - 10))}]'
  FROM repos LIMIT 1;
"
cat > "$pi_t100/2026-12-13T10-00-00-000Z_pi-t100-steer.jsonl" <<EOF
{"type":"session","id":"pi-t100-steer","timestamp":"${t100_reg}.000Z","cwd":"$work/repo"}
{"type":"message","id":"u1","timestamp":"${t100_reg}.100Z","message":{"role":"user","content":"start session"}}
{"type":"message","id":"a1","timestamp":"${t100_reg}.200Z","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"c0","name":"codemode","arguments":{"code":"await tools.bash({ command: 'bp3 q c 2026-12-13-q-t100' });"}}],"usage":{"input":50,"output":10,"cacheRead":0,"cacheWrite":0,"totalTokens":60}}}
{"type":"message","id":"r0","timestamp":"${t100_reg}.250Z","message":{"role":"toolResult","toolCallId":"c0","toolName":"codemode","content":[{"type":"text","text":"{\\"ok\\":true}"}],"isError":false}}
{"type":"message","id":"u2","timestamp":"${t100_plan}.100Z","message":{"role":"user","content":"/auto-red-ink 2026-12-13-q-t100"}}
{"type":"message","id":"u3","timestamp":"${t100_plan}.200Z","message":{"role":"user","content":"tighten slice 2"}}
{"type":"message","id":"u4","timestamp":"${t100_plan}.300Z","message":{"role":"user","content":"/quest 2026-12-13-foreign-design"}}
{"type":"message","id":"u5","timestamp":"${t100_plan}.400Z","message":{"role":"user","content":"keep foreign quest alpha"}}
{"type":"message","id":"u6","timestamp":"${t100_induct}.100Z","message":{"role":"user","content":"/induct 2026-12-13-q-t100"}}
{"type":"message","id":"u7","timestamp":"${t100_induct}.500Z","message":{"role":"user","content":"stop and handle empty branch"}}
{"type":"message","id":"a2","timestamp":"${t100_ho}.100Z","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"c1","name":"codemode","arguments":{"code":"await tools.bash({ command: 'bp3 q 2026-12-13-q-t100 n n1 e handoff --commit $sha_t100' });"}}],"usage":{"input":120,"output":25,"cacheRead":0,"cacheWrite":0,"totalTokens":145}}}
{"type":"message","id":"r2","timestamp":"${t100_ho}.200Z","message":{"role":"toolResult","toolCallId":"c1","toolName":"codemode","content":[{"type":"text","text":$t100_receipt_esc}],"isError":false}}
{"type":"message","id":"u8","timestamp":"${t100_ho}.900Z","message":{"role":"user","content":"/quest 2026-12-13-later-foreign"}}
EOF
out_t100=$(bp warden 2026-12-13-q-t100 --dir "$work/empty" --pi-dir "$pi_t100" --agy-dir "$work/empty")
assert jq -e '.ok == true and ([.findings[] | select(.rule == "human_steer")] | length) == 1' <<< "$out_t100" >/dev/null
assert jq -e '([.findings[] | select(.rule == "human_steer")][0].evidence_ref | endswith("#step:10"))' <<< "$out_t100" >/dev/null

# Companion clean quest: same pre-induct /auto-red-ink + foreign quest + /induct, NO mid-author steer -> 0 human_steer findings
pi_t100_clean="$work/pi_t100_clean"
mkdir -p "$pi_t100_clean"
bp q c 2026-12-13-q-t100-clean --type default >/dev/null
bp q 2026-12-13-q-t100-clean c n1 --kind code >/dev/null
t100c_plan=$(date -u +%Y-%m-%dT%H:%M:%S)
sleep 1
t100c_induct=$(date -u +%Y-%m-%dT%H:%M:%S)
sleep 1
echo t100c > t100c.txt && git add t100c.txt && git commit -qm "t100c n1"
sha_t100c=$(git rev-parse HEAD)
t100c_ho=$(date -u +%Y-%m-%dT%H:%M:%S)
t100c_receipt=$(bp q 2026-12-13-q-t100-clean n n1 e handoff --commit "$sha_t100c" --reason "t100c")
fixture_grade fixture_q 2026-12-13-q-t100-clean n n1 e grade --verdict ship --reason "ok" >/dev/null
t100c_receipt_esc=$(jq -Rs . <<< "$t100c_receipt")
cat > "$pi_t100_clean/2026-12-13T11-00-00-000Z_pi-t100-clean.jsonl" <<EOF
{"type":"session","id":"pi-t100-clean","timestamp":"${t100c_plan}.000Z","cwd":"$work/repo"}
{"type":"message","id":"u1","timestamp":"${t100c_plan}.100Z","message":{"role":"user","content":"start session"}}
{"type":"message","id":"a0","timestamp":"${t100c_plan}.120Z","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"c0","name":"codemode","arguments":{"code":"await tools.bash({ command: 'bp3 q c 2026-12-13-q-t100-clean' });"}}],"usage":{"input":50,"output":10,"cacheRead":0,"cacheWrite":0,"totalTokens":60}}}
{"type":"message","id":"r0","timestamp":"${t100c_plan}.150Z","message":{"role":"toolResult","toolCallId":"c0","toolName":"codemode","content":[{"type":"text","text":"{\\"ok\\":true}"}],"isError":false}}
{"type":"message","id":"u2","timestamp":"${t100c_plan}.200Z","message":{"role":"user","content":"/auto-red-ink 2026-12-13-q-t100-clean"}}
{"type":"message","id":"u3","timestamp":"${t100c_plan}.300Z","message":{"role":"user","content":"/quest 2026-12-13-foreign-design"}}
{"type":"message","id":"u4","timestamp":"${t100c_induct}.100Z","message":{"role":"user","content":"/induct 2026-12-13-q-t100-clean"}}
{"type":"message","id":"a1","timestamp":"${t100c_ho}.100Z","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"c1","name":"codemode","arguments":{"code":"await tools.bash({ command: 'bp3 q 2026-12-13-q-t100-clean n n1 e handoff --commit $sha_t100c' });"}}],"usage":{"input":120,"output":25,"cacheRead":0,"cacheWrite":0,"totalTokens":145}}}
{"type":"message","id":"r1","timestamp":"${t100c_ho}.200Z","message":{"role":"toolResult","toolCallId":"c1","toolName":"codemode","content":[{"type":"text","text":$t100c_receipt_esc}],"isError":false}}
EOF
out_t100c=$(bp warden 2026-12-13-q-t100-clean --dir "$work/empty" --pi-dir "$pi_t100_clean" --agy-dir "$work/empty")
assert jq -e '.ok == true and ([.findings[] | select(.rule == "human_steer")] | length) == 0' <<< "$out_t100c" >/dev/null

# 28. Ticket #118: Warden multi_active_quest folds/exempts active goal_fin stacked ancestors (active successor OR merged into target_branch)
st_repo="$work/stacked-warden-repo"
st_desks="$work/stacked-warden-desks"
st_db="$work/stacked-warden.sqlite"
mkdir -p "$st_repo/bin" "$st_repo/plans" "$st_repo/docs/quests/q-3-1" "$st_repo/docs/quests/q-3-2" "$st_repo/docs/quests/q-4-1" "$st_repo/docs/quests/q-4-2" "$st_desks"
cp "$root/bin/bp3" "$st_repo/bin/"
cp "$root"/plans/*.yaml "$st_repo/plans/"
printf '{"version":1,"repo":"st-warden-fx","lifecycle":"alpha","release":{"target":"master"}}\n' > "$st_repo/backpack.json"
printf '0.0.0\n' > "$st_repo/VERSION"
cat > "$st_repo/docs/quests/q-3-1/quest.json" <<'EOF'
{"version":1,"quest":"q-3-1","status":"proposed","date":"2026-12-18","title":"Q 3.1","tldr":"Base stacked quest.","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}
EOF
cat > "$st_repo/docs/quests/q-3-2/quest.json" <<'EOF'
{"version":1,"quest":"q-3-2","status":"proposed","date":"2026-12-18","title":"Q 3.2","tldr":"Stacked successor.","bump":"patch","depends_on":["q-3-1"],"chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"b.txt","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}
EOF
cat > "$st_repo/docs/quests/q-4-1/quest.json" <<'EOF'
{"version":1,"quest":"q-4-1","status":"proposed","date":"2026-12-18","title":"Q 4.1","tldr":"Next quest.","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"c.txt","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}
EOF
cat > "$st_repo/docs/quests/q-4-2/quest.json" <<'EOF'
{"version":1,"quest":"q-4-2","status":"proposed","date":"2026-12-18","title":"Q 4.2","tldr":"Unrelated active quest.","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"d.txt","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}
EOF
git -C "$st_repo" init -q -b master
git -C "$st_repo" config user.email t@t.t
git -C "$st_repo" config user.name t
git -C "$st_repo" add -A && git -C "$st_repo" commit -qm "init stacked warden repo"

stbp() {
  (cd "$st_repo" && env -u BP3_ROOT BP3_DB="$st_db" BP3_DESKS_DIR="$st_desks" BP3_Q_BIN="$work/repo/g-bin" "$st_repo/bin/bp3" "$@")
}

# Create q-3-1 (unfinished) + q-3-2 -> unfinished ancestor still fires multi_active_quest
stbp q c q-3-1 --file docs/quests/q-3-1/quest.json >/dev/null
stbp q c q-3-2 --file docs/quests/q-3-2/quest.json >/dev/null
out_st_wip=$(stbp warden q-3-2 --no-sessions)
assert jq -e 'any(.findings[]; .rule == "multi_active_quest")' <<< "$out_st_wip" >/dev/null

# Finish q-3-1 on quest/q-3-1 and stack q-3-2 desk off quest/q-3-1 -> 0 multi_active_quest!
st_d31=$(stbp harness desk prepare --quest q-3-1 --base master | jq -r .path)
echo a31 > "$st_d31/a.txt" && git -C "$st_d31" add a.txt && git -C "$st_d31" commit -qm "q-3-1 work"
st_sha31=$(git -C "$st_d31" rev-parse HEAD)
(cd "$st_d31" && env -u BP3_ROOT BP3_DB="$st_db" BP3_DESKS_DIR="$st_desks" BP3_Q_BIN="$work/repo/g-bin" "$st_repo/bin/bp3" q q-3-1 n n1 e handoff --commit "$st_sha31" --reason "done 3.1" >/dev/null)
st_d32=$(stbp harness desk prepare --quest q-3-2 --base quest/q-3-1 | jq -r .path)
echo b32 > "$st_d32/b.txt" && git -C "$st_d32" add b.txt && git -C "$st_d32" commit -qm "q-3-2 work"
st_sha32=$(git -C "$st_d32" rev-parse HEAD)
out_st_active=$(stbp warden q-3-2 --no-sessions)
assert jq -e 'all(.findings[]; .rule != "multi_active_quest")' <<< "$out_st_active" >/dev/null

# Complete and release q-3-2 onto master (leaving active goal_fin q-3-1 behind), start active q-4-1 -> 0 multi_active_quest!
(cd "$st_d32" && env -u BP3_ROOT BP3_DB="$st_db" BP3_DESKS_DIR="$st_desks" BP3_Q_BIN="$work/repo/g-bin" "$st_repo/bin/bp3" q q-3-2 n n1 e handoff --commit "$st_sha32" --reason "done 3.2" >/dev/null)
BP3_DECIDER=human stbp release q-3-2 --no-gh >/dev/null
stbp q c q-4-1 --file docs/quests/q-4-1/quest.json >/dev/null
out_st_released=$(stbp warden q-4-1 --no-sessions)
assert jq -e 'all(.findings[]; .rule != "multi_active_quest")' <<< "$out_st_released" >/dev/null

# Add a second unrelated active quest q-4-2 -> multi_active_quest STILL fires!
stbp q c q-4-2 --file docs/quests/q-4-2/quest.json >/dev/null
out_st_two=$(stbp warden q-4-1 --no-sessions)
assert jq -e 'any(.findings[]; .rule == "multi_active_quest")' <<< "$out_st_two" >/dev/null
stbp harness desk release --quest q-3-1 >/dev/null

printf 'warden group: ok (%s assertions)\n' "$checks"
}

audit_cycles() {
warden_setup
# 28. Ticket #105: Model-aware context_bloat / compact_advisory thresholds
mkdir -p docs/quests/2026-12-18-qmctx
cat > docs/quests/2026-12-18-qmctx/quest.json <<'EOF'
{"version":1,"quest":"2026-12-18-qmctx","status":"proposed","date":"2026-12-18","title":"ModelCtx","tldr":"Verify model-aware context limits.","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"n1","title":"N1","tldr":"t","kind":"code","lane":"standard","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["./fixture-gate"],"done_when":"d"}}]}}
EOF
git add docs/quests/2026-12-18-qmctx/quest.json && git commit -qm "docs: frame qmctx"
bp q c 2026-12-18-qmctx --file docs/quests/2026-12-18-qmctx/quest.json >/dev/null
echo mctx >> a.txt && git add a.txt && git commit -qm "feat: qmctx n1"
sha_mc=$(git rev-parse HEAD)
short_mc=${sha_mc:0:7}
bp q 2026-12-18-qmctx n n1 e handoff --commit "$sha_mc" --reason "mctx" >/dev/null
fixture_grade fixture_q 2026-12-18-qmctx n n1 e grade --verdict ship --reason "clean" >/dev/null
sqlite3 "$BP3_DB" "
  UPDATE ledger_events SET ts='2026-12-18T10:00:00Z' WHERE quest='2026-12-18-qmctx' AND node='n1' AND edge='create';
  UPDATE ledger_events SET ts='2026-12-18T10:05:00Z' WHERE quest='2026-12-18-qmctx' AND node='n1' AND edge='handoff';
  UPDATE ledger_events SET ts='2026-12-18T10:06:00Z' WHERE quest='2026-12-18-qmctx' AND node='n1' AND edge='grade';
"
run_mctx_case() {
  local label="$1" model="$2" in_tok="$3"
  local pdir="$work/mctx-$label"
  mkdir -p "$pdir"
  cat > "$pdir/2026-12-18_$label.jsonl" <<EOF
{"type":"session","version":3,"id":"$label","timestamp":"2026-12-18T09:59:00.000Z","cwd":"$work/repo"}
{"type":"message","id":"u1","parentId":null,"timestamp":"2026-12-18T09:59:05.000Z","message":{"role":"user","content":"work"}}
{"type":"message","id":"a1","parentId":"u1","timestamp":"2026-12-18T10:04:40.000Z","message":{"role":"assistant","model":"$model","provider":"test","content":[{"type":"toolCall","id":"c1","name":"bash","arguments":{"command":"bp3 q 2026-12-18-qmctx n n1 e handoff --commit $short_mc --reason mctx"}}],"usage":{"input":$in_tok,"output":500,"cacheRead":0,"cacheWrite":0,"totalTokens":$((in_tok + 500))}}}
{"type":"message","id":"r1","parentId":"a1","timestamp":"2026-12-18T10:04:50.000Z","message":{"role":"toolResult","toolCallId":"c1","toolName":"bash","content":[{"type":"text","text":"{\"ok\":true,\"state\":\"handed_off\",\"commit\":\"$sha_mc\"}"}],"isError":false}}
EOF
  bp warden 2026-12-18-qmctx --dir "$work/empty" --pi-dir "$pdir" --agy-dir "$work/empty"
}
out_mc_neon140=$(run_mctx_case neon140 gemini-4-neon 139500)
assert jq -e 'all(.findings[]; .rule != "compact_advisory" and .rule != "context_bloat")' <<< "$out_mc_neon140" >/dev/null
out_mc_carbon140=$(run_mctx_case carbon140 carbon 139500)
assert jq -e 'all(.findings[]; .rule != "compact_advisory" and .rule != "context_bloat")' <<< "$out_mc_carbon140" >/dev/null
out_mc_neon330=$(run_mctx_case neon330 gemini-4-neon 329500)
assert jq -e 'any(.findings[]; .rule == "compact_advisory" and (.threshold | contains("320k")) and (.threshold | contains("gemini-4-neon"))) and all(.findings[]; .rule != "context_bloat")' <<< "$out_mc_neon330" >/dev/null
out_mc_neon410=$(run_mctx_case neon410 gemini-4-neon 409500)
assert jq -e 'any(.findings[]; .rule == "context_bloat" and (.threshold | contains("400k")) and (.threshold | contains("gemini-4-neon"))) and all(.findings[]; .rule != "compact_advisory")' <<< "$out_mc_neon410" >/dev/null
out_mc_astra165=$(run_mctx_case astra165 astra 164500)
assert jq -e 'any(.findings[]; .rule == "compact_advisory" and (.threshold | contains("160k")) and (.threshold | contains("astra"))) and all(.findings[]; .rule != "context_bloat")' <<< "$out_mc_astra165" >/dev/null
out_mc_sonnet165=$(run_mctx_case sonnet165 claude-sonnet-4-6 164500)
assert jq -e 'any(.findings[]; .rule == "compact_advisory" and (.threshold | contains("160k")) and (.threshold | contains("claude-sonnet-4-6"))) and all(.findings[]; .rule != "context_bloat")' <<< "$out_mc_sonnet165" >/dev/null

# 29. Tickets #117 & #133: paired grade_inversion + blocked-only cycle separation & timing.blocked_s
mkdir -p docs/quests/2026-12-18-qcycles
cat > docs/quests/2026-12-18-qcycles/quest.json <<'EOF'
{"version":1,"quest":"2026-12-18-qcycles","status":"proposed","date":"2026-12-18","title":"CyclesCal","tldr":"Verify paired grade_inversion and blocked-cycle separation.","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"nblk","title":"BlockedNode","tldr":"t","kind":"code","lane":"standard","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["./fixture-gate"],"done_when":"d"}},{"id":"ninv","title":"PartialInv","tldr":"t","kind":"code","lane":"standard","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["./fixture-gate"],"done_when":"d"}}]}}
EOF
git add docs/quests/2026-12-18-qcycles/quest.json && git commit -qm "docs: frame qcycles"
bp q c 2026-12-18-qcycles --file docs/quests/2026-12-18-qcycles/quest.json >/dev/null
echo blk1 >> a.txt && git add a.txt && git commit -qm "feat: nblk c1"
sha_b1=$(git rev-parse HEAD)
bp q 2026-12-18-qcycles n nblk e handoff --commit "$sha_b1" --reason "c1" >/dev/null
fixture_grade fixture_q 2026-12-18-qcycles n nblk e grade --verdict needs_fix --reason "[major] fix edge" >/dev/null
bp q 2026-12-18-qcycles n nblk e block --reason "owner pause" >/dev/null
BP3_DECIDER=human bp q 2026-12-18-qcycles n nblk e resume --reason "owner resumed" >/dev/null
# Simulate cycle bump on resume (as when blocked while bound) and exact 11884s blocked dwell
echo blk2 >> a.txt && git add a.txt && git commit -qm "feat: nblk c2"
sha_b2=$(git rev-parse HEAD)
bp q 2026-12-18-qcycles n nblk e handoff --commit "$sha_b2" --reason "c2" >/dev/null
fixture_grade fixture_q 2026-12-18-qcycles n nblk e grade --verdict ship --reason "clean" >/dev/null
sqlite3 "$BP3_DB" "
  UPDATE ledger_events SET ts='2026-12-18T10:00:00Z' WHERE quest='2026-12-18-qcycles' AND node='nblk' AND edge='create';
  UPDATE ledger_events SET ts='2026-12-18T10:05:00Z' WHERE quest='2026-12-18-qcycles' AND node='nblk' AND edge='handoff' AND commit_sha='$sha_b1';
  UPDATE ledger_events SET ts='2026-12-18T10:06:00Z' WHERE quest='2026-12-18-qcycles' AND node='nblk' AND edge='grade' AND verdict='needs_fix';
  UPDATE ledger_events SET ts='2026-12-18T10:08:00Z' WHERE quest='2026-12-18-qcycles' AND node='nblk' AND edge='block';
  UPDATE ledger_events SET ts='2026-12-18T13:26:04Z', cycle=3 WHERE quest='2026-12-18-qcycles' AND node='nblk' AND edge='resume';
  UPDATE ledger_events SET ts='2026-12-18T13:30:04Z', cycle=3 WHERE quest='2026-12-18-qcycles' AND node='nblk' AND edge='handoff' AND commit_sha='$sha_b2';
  UPDATE ledger_events SET ts='2026-12-18T13:32:04Z', cycle=3 WHERE quest='2026-12-18-qcycles' AND node='nblk' AND edge='grade' AND verdict='ship';
"
# Node ninv: 3 grade cycles, only 1 author cycle measured -> must NOT fabricate grade_inversion
echo inv1 >> a.txt && git add a.txt && git commit -qm "feat: ninv c1"
sha_i1=$(git rev-parse HEAD)
bp q 2026-12-18-qcycles n ninv e handoff --commit "$sha_i1" --reason "i1" >/dev/null
fixture_grade fixture_q 2026-12-18-qcycles n ninv e grade --verdict ship --reason "ok" >/dev/null
repo_id_qc=$(sqlite3 "$BP3_DB" "SELECT repo_id FROM repos LIMIT 1;")
sqlite3 "$BP3_DB" "
  INSERT INTO metrics (repo_id, quest, node, ts, metric, value_json, unit, cycle, run_id, harness, model) VALUES
    ($repo_id_qc, '2026-12-18-qcycles', 'ninv', '2026-12-18T11:00:00Z', 'grade.active_s', '100', 's', 1, 'pi:g1', 'grade-transcripts', 'gemini-4-neon'),
    ($repo_id_qc, '2026-12-18-qcycles', 'ninv', '2026-12-18T11:00:00Z', 'author.active_s', '150', 's', 1, 'pi:a1', 'author-window', 'gemini-4-neon'),
    ($repo_id_qc, '2026-12-18-qcycles', 'ninv', '2026-12-18T11:05:00Z', 'grade.active_s', '120', 's', 2, 'pi:g2', 'grade-transcripts', 'gemini-4-neon'),
    ($repo_id_qc, '2026-12-18-qcycles', 'ninv', '2026-12-18T11:10:00Z', 'grade.active_s', '140', 's', 3, 'pi:g3', 'grade-transcripts', 'gemini-4-neon'),
    ($repo_id_qc, '2026-12-18-qcycles', 'ninv', '2026-12-18T11:00:00Z', 'grade.tokens_out', '12000', 'tokens', 1, 'pi:g1', 'grade-transcripts', 'gemini-4-neon'),
    ($repo_id_qc, '2026-12-18-qcycles', 'ninv', '2026-12-18T11:00:00Z', 'author.tokens_out', '15000', 'tokens', 1, 'pi:a1', 'author-window', 'gemini-4-neon'),
    ($repo_id_qc, '2026-12-18-qcycles', 'ninv', '2026-12-18T11:05:00Z', 'grade.tokens_out', '15000', 'tokens', 2, 'pi:g2', 'grade-transcripts', 'gemini-4-neon'),
    ($repo_id_qc, '2026-12-18-qcycles', 'ninv', '2026-12-18T11:10:00Z', 'grade.tokens_out', '18000', 'tokens', 3, 'pi:g3', 'grade-transcripts', 'gemini-4-neon');
"
out_qc_m=$(bp q 2026-12-18-qcycles metrics r)
assert jq -e '.nodes.nblk.cycles["2"].timing.blocked_s == 11884' <<< "$out_qc_m" >/dev/null
out_qc_w=$(bp warden 2026-12-18-qcycles --no-sessions)
assert jq -e 'any(.findings[]; .rule == "human_steer" and .node == "nblk") and all(.findings[]; .rule != "cycle_outlier" and .rule != "grade_inversion")' <<< "$out_qc_w" >/dev/null

# 30. Tickets #111 & #112: comment-only OCaml prod + tests and OCaml fixture replacements
mkdir -p docs/quests/2026-12-18-qdiff src test
cat > docs/quests/2026-12-18-qdiff/quest.json <<'EOF'
{"version":1,"quest":"2026-12-18-qdiff","status":"proposed","date":"2026-12-18","title":"DiffCal","tldr":"Verify OCaml comment and fixture coverage classification.","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"n1","title":"N1","tldr":"t","kind":"code","lane":"standard","intent":"i","output":"src/evidence.ml","acceptance":{"objective":"o","prove_by":["./fixture-gate"],"done_when":"d"}}]}}
EOF
cat > src/evidence.ml <<'EOF'
let fold (f : 'a -> 'b -> 'a) acc xs = List.fold_left f acc xs (* old *)
let banner = "(* old comment *)"
EOF
cat > test/test_progress.ml <<'EOF'
let mk_fixture name =
  (name, 1)
let check_base () =
  assert_equal 1 (snd (mk_fixture "a"))
EOF
git add docs/quests/2026-12-18-qdiff/quest.json src/evidence.ml test/test_progress.ml && git commit -qm "docs: frame qdiff"
bp q c 2026-12-18-qdiff --file docs/quests/2026-12-18-qdiff/quest.json >/dev/null
git checkout -q -b quest/2026-12-18-qdiff
echo "let v = 1" >> src/evidence.ml
git add src/evidence.ml && git commit -qm "feat: qdiff n1"
sha_d1=$(git rev-parse HEAD)
bp q 2026-12-18-qdiff n n1 e handoff --commit "$sha_d1" --reason "d1" >/dev/null
fixture_grade fixture_q 2026-12-18-qdiff n n1 e grade --verdict ship --reason "clean" >/dev/null

# Commit 1 (#111): comment-only edit in src/evidence.ml (with 'a signature) + new probe in test/test_tree_cli.ml -> Minor post_land_test_coverage
cat > src/evidence.ml <<'EOF'
(* Clarified polymorphic signature (don't mutate acc) *)
let fold (f : 'a -> 'b -> 'a) acc xs = List.fold_left f acc xs (* new *)
let banner = "(* old comment *)"
let v = 1
EOF
cat > test/test_tree_cli.ml <<'EOF'
let case_tree_probe _ =
  assert_equal 1 1
EOF
git add src/evidence.ml test/test_tree_cli.ml && git commit -qm "test(tree): add probes + clarify comment"
out_d_111=$(bp warden 2026-12-18-qdiff --no-sessions)
assert jq -e 'any(.findings[]; .rule == "post_land_test_coverage" and .severity == "minor" and .observed == "1 commits") and all(.findings[]; .rule != "post_land_bugfix")' <<< "$out_d_111" >/dev/null

# Commit 2 (#112): existing test/test_progress.ml with +16/-2 non-assertion fixture replacement -> Minor post_land_test_coverage (2 commits total)
cat > test/test_progress.ml <<'EOF'
let mk_fixture ?(score = 1) name =
  (name, score)
let check_base () =
  assert_equal 1 (snd (mk_fixture "a"))
let case_p1 _ =
  let x = mk_fixture ~score:2 "b" in
  assert_equal 2 (snd x);
  assert_equal "b" (fst x)
let case_p2 _ =
  let x = mk_fixture ~score:3 "c" in
  assert_equal 3 (snd x);
  assert_equal "c" (fst x)
let case_p3 _ =
  let x = mk_fixture ~score:4 "d" in
  assert_equal 4 (snd x);
  assert_equal "d" (fst x)
let case_p4 _ =
  let x = mk_fixture ~score:5 "e" in
  assert_equal 5 (snd x);
  assert_equal "e" (fst x)
EOF
git add test/test_progress.ml && git commit -qm "test(progress): extend fixture and add 4 cases"
out_d_112=$(bp warden 2026-12-18-qdiff --no-sessions)
assert jq -e 'any(.findings[]; .rule == "post_land_test_coverage" and .severity == "minor" and .observed == "2 commits") and all(.findings[]; .rule != "post_land_bugfix")' <<< "$out_d_112" >/dev/null

# Commit 3 (#111 negative): string-literal edit containing (* comment *) -> Major post_land_bugfix
cat > src/evidence.ml <<'EOF'
(* Clarified polymorphic signature (don't mutate acc) *)
let fold (f : 'a -> 'b -> 'a) acc xs = List.fold_left f acc xs (* new *)
let banner = "(* new comment *)"
let v = 1
EOF
echo 'let case_tree_probe2 _ = assert_equal 2 2' >> test/test_tree_cli.ml
git add src/evidence.ml test/test_tree_cli.ml && git commit -qm "fix: change string literal"
out_d_neg=$(bp warden 2026-12-18-qdiff --no-sessions)
assert jq -e 'any(.findings[]; .rule == "post_land_bugfix" and .severity == "major" and .observed == "1 commits") and any(.findings[]; .rule == "post_land_test_coverage" and .observed == "2 commits")' <<< "$out_d_neg" >/dev/null
git checkout -q master

# 31. Ticket #115: Red Ink session joins across released draft desk + compaction (plus negative unrelated-session LGTM)
mkdir -p docs/quests/2026-12-18-qri-compact docs/quests/2026-12-18-qri-unrel
cat > docs/quests/2026-12-18-qri-compact/quest.json <<'EOF'
{"version":1,"quest":"2026-12-18-qri-compact","status":"proposed","date":"2026-12-18","title":"RedInkCompact","tldr":"Verify Red Ink session join across compaction and draft release.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","demo":["$ bp3 q r","-> ok:true"],"success_picture":["s"],"preflight_research":{"mode":"full","summary":"s","files_read":["a.txt"],"sota_refs":[{"source":"https://example.com","takeaway":"t"}]}},"scope":{"in":["i"],"out":["o"]},"design":{"layout":["a.txt"],"names":["ri.1"],"concepts":["c"],"alternatives_considered":[{"option":"x","why_rejected":"y"}]},"nodes":[{"id":"node-ri-1-compact","node":"ri.1","title":"compact-red-ink-join","tldr":"Land compact red-ink node cleanly.","kind":"code","lane":"standard","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["./fixture-gate"],"done_when":"d"}}]}}
EOF
cat > docs/quests/2026-12-18-qri-unrel/quest.json <<'EOF'
{"version":1,"quest":"2026-12-18-qri-unrel","status":"proposed","date":"2026-12-18","title":"RedInkUnrel","tldr":"Verify unrelated session LGTM stays unverified.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","demo":["$ bp3 q r","-> ok:true"],"success_picture":["s"],"preflight_research":{"mode":"full","summary":"s","files_read":["a.txt"],"sota_refs":[{"source":"https://example.com","takeaway":"t"}]}},"scope":{"in":["i"],"out":["o"]},"design":{"layout":["a.txt"],"names":["ri.1"],"concepts":["c"],"alternatives_considered":[{"option":"x","why_rejected":"y"}]},"nodes":[{"id":"node-ri-1-unrel","node":"ri.1","title":"unrel-red-ink-check","tldr":"Land unrel red-ink node cleanly.","kind":"code","lane":"standard","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
git add docs/quests/2026-12-18-qri-compact/quest.json docs/quests/2026-12-18-qri-unrel/quest.json && git commit -qm "docs: frame qri-compact and qri-unrel"

# Run Red Ink on an isolated draft desk across two compacted sessions (s1 via BP3_SESSION_ID, s2 via PI_SESSION_ID), then release the draft desk
d_ri=$(bp harness desk prepare --draft red-ink-2026-12-18-qri-compact | jq -r .path)
(cd "$d_ri" && env -u PI_SESSION_ID BP3_SESSION_ID=conv-ri-s1 BP3_DB="$BP3_DB" BP3_Q_BIN="$work/repo/g-bin" "$work/repo/bin/bp3" red-ink start --quest 2026-12-18-qri-compact >/dev/null)
(cd "$d_ri" && env -u PI_SESSION_ID BP3_SESSION_ID=conv-ri-s1 BP3_DB="$BP3_DB" BP3_Q_BIN="$work/repo/g-bin" "$work/repo/bin/bp3" red-ink tick 2026-12-18-qri-compact >/dev/null)
(cd "$d_ri" && env -u PI_SESSION_ID BP3_SESSION_ID=conv-ri-s1 BP3_DB="$BP3_DB" BP3_Q_BIN="$work/repo/g-bin" "$work/repo/bin/bp3" red-ink advance 2026-12-18-qri-compact --owner-quote "shape lgtm from s1" >/dev/null)
(cd "$d_ri" && env -u BP3_SESSION_ID PI_SESSION_ID=pi-ri-s2 BP3_DB="$BP3_DB" BP3_Q_BIN="$work/repo/g-bin" "$work/repo/bin/bp3" red-ink tick 2026-12-18-qri-compact >/dev/null)
(cd "$d_ri" && env -u BP3_SESSION_ID PI_SESSION_ID=pi-ri-s2 BP3_DB="$BP3_DB" BP3_Q_BIN="$work/repo/g-bin" "$work/repo/bin/bp3" red-ink advance 2026-12-18-qri-compact --owner-quote "output lgtm from compacted s2" >/dev/null)
(cd "$d_ri" && env -u BP3_SESSION_ID PI_SESSION_ID=pi-ri-s2 BP3_DB="$BP3_DB" BP3_Q_BIN="$work/repo/g-bin" "$work/repo/bin/bp3" red-ink finish 2026-12-18-qri-compact >/dev/null)
bp harness desk release --draft red-ink-2026-12-18-qri-compact >/dev/null

# Backdate Red Ink events to 2 hours before induct so ledger window would exclude them without red_ink_floor
t_rc_now=$(date -u +%s)
t_rc_ri=$((t_rc_now - 7200))
sqlite3 "$BP3_DB" "
  UPDATE red_ink_events SET ts='$(iso_of "$t_rc_ri")' WHERE target_slug='2026-12-18-qri-compact' AND seq=1;
  UPDATE red_ink_events SET ts='$(iso_of $((t_rc_ri + 10)))' WHERE target_slug='2026-12-18-qri-compact' AND seq=2;
  UPDATE red_ink_events SET ts='$(iso_of $((t_rc_ri + 20)))' WHERE target_slug='2026-12-18-qri-compact' AND seq=3;
  UPDATE red_ink_events SET ts='$(iso_of $((t_rc_ri + 40)))' WHERE target_slug='2026-12-18-qri-compact' AND seq=4;
  UPDATE red_ink_events SET ts='$(iso_of $((t_rc_ri + 60)))' WHERE target_slug='2026-12-18-qri-compact' AND seq=5;
  UPDATE red_ink_events SET ts='$(iso_of $((t_rc_ri + 70)))' WHERE target_slug='2026-12-18-qri-compact' AND seq=6;
"

# Induct & land qri-compact later in a third session conv-induct-s3
bp q c 2026-12-18-qri-compact --file docs/quests/2026-12-18-qri-compact/quest.json >/dev/null
echo qrc >> a.txt && git add a.txt && git commit -qm "feat: qri-compact n1"
sha_rc1=$(git rev-parse HEAD)
bp q 2026-12-18-qri-compact n node-ri-1-compact e handoff --commit "$sha_rc1" --reason "rc1" >/dev/null
fixture_grade fixture_q 2026-12-18-qri-compact n node-ri-1-compact e grade --verdict ship --reason "clean" >/dev/null
repo_id=$(sqlite3 "$BP3_DB" "SELECT repo_id FROM repos LIMIT 1;")
sqlite3 "$BP3_DB" "INSERT INTO quest_sessions (repo_id, quest, session_id, harness, first_seen_at, last_seen_at, phases_json) VALUES ($repo_id, '2026-12-18-qri-compact', 'conv-induct-s3', 'agy', '$(iso_of "$t_rc_now")', '$(iso_of "$t_rc_now")', '[{\"phase\":\"induct\",\"ts\":$t_rc_now}]');"

rc_agy="$work/rc-agy"
rc_pi="$work/rc-pi"
mkdir -p "$rc_agy/conv-ri-s1/.system_generated/logs" "$rc_agy/conv-induct-s3/.system_generated/logs" "$rc_pi"
cat > "$rc_agy/conv-ri-s1/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_rc_ri + 15)))","content":"<USER_REQUEST>\nshape lgtm from s1\n</USER_REQUEST>"}
EOF
cat > "$rc_pi/2026-12-18_pi-ri-s2.jsonl" <<EOF
{"type":"session","version":3,"id":"pi-ri-s2","timestamp":"$(iso_of $((t_rc_ri + 35)))","cwd":"$work/repo"}
{"type":"message","id":"u1","parentId":null,"timestamp":"$(iso_of $((t_rc_ri + 50)))","message":{"role":"user","content":"output lgtm from compacted s2"}}
EOF
cat > "$rc_agy/conv-induct-s3/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":10,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of "$t_rc_now")","content":"<USER_REQUEST>\n/induct 2026-12-18-qri-compact\n</USER_REQUEST>"}
EOF

out_rc_w=$(bp warden 2026-12-18-qri-compact --dir "$work/empty" --pi-dir "$rc_pi" --agy-dir "$rc_agy")
assert jq -e '.ok == true and all(.findings[]; .rule != "red_ink_lgtm_unverified")' <<< "$out_rc_w" >/dev/null
out_rc_hl=$(bp warden human-log 2026-12-18-qri-compact --dir "$work/empty" --pi-dir "$rc_pi" --agy-dir "$rc_agy")
assert jq -e '.ok == true and any(.interactions[]; .session_id == "conv-ri-s1" and .phase == "red-ink" and (.human_said | contains("shape lgtm from s1"))) and any(.interactions[]; .session_id == "pi-ri-s2" and .phase == "red-ink" and (.human_said | contains("output lgtm from compacted s2"))) and any(.interactions[]; .session_id == "conv-induct-s3" and .phase == "induct")' <<< "$out_rc_hl" >/dev/null

# Negative regression: unrelated session containing "lgtm" at matching timestamp MUST still fire red_ink_lgtm_unverified
env -u PI_SESSION_ID BP3_SESSION_ID=conv-ri-real BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 red-ink start --quest 2026-12-18-qri-unrel >/dev/null
env -u PI_SESSION_ID BP3_SESSION_ID=conv-ri-real BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 red-ink advance 2026-12-18-qri-unrel --owner-quote "lgtm" >/dev/null
env -u PI_SESSION_ID BP3_SESSION_ID=conv-ri-real BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 red-ink finish 2026-12-18-qri-unrel --cancel >/dev/null
unrel_agy="$work/unrel-agy"
mkdir -p "$unrel_agy/conv-ri-real/.system_generated/logs" "$unrel_agy/conv-bystander-lgtm/.system_generated/logs"
t_unrel_iso=$(date -u +%Y-%m-%dT%H:%M:%SZ)
cat > "$unrel_agy/conv-ri-real/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$t_unrel_iso","content":"<USER_REQUEST>\n/red-ink 2026-12-18-qri-unrel\n</USER_REQUEST>"}
EOF
cat > "$unrel_agy/conv-bystander-lgtm/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$t_unrel_iso","content":"<USER_REQUEST>\nlgtm\n</USER_REQUEST>"}
EOF
out_unrel_w=$(bp warden 2026-12-18-qri-unrel --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$unrel_agy")
assert jq -e 'any(.findings[]; .rule == "red_ink_lgtm_unverified" and .severity == "major" and .evidence_ref == "red-ink:2026-12-18-qri-unrel#shape")' <<< "$out_unrel_w" >/dev/null

# Negative regression 2: induct-only session (ds_red_ink_associated = false) starting within pad_s=120s
# with an earlier un-markered "lgtm" turn MUST NOT leak into load_red_ink_human_turns or suppress red_ink_lgtm_unverified
t_ind_later=$((t_rc_now + 60))
sqlite3 "$BP3_DB" "INSERT INTO quest_sessions (repo_id, quest, session_id, harness, first_seen_at, last_seen_at, phases_json) VALUES ($repo_id, '2026-12-18-qri-unrel', 'conv-induct-only-unrel', 'agy', '$(iso_of "$t_ind_later")', '$(iso_of "$t_ind_later")', '[{\"phase\":\"induct\",\"ts\":$t_ind_later}]');"
mkdir -p "$unrel_agy/conv-induct-only-unrel/.system_generated/logs"
cat > "$unrel_agy/conv-induct-only-unrel/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$t_unrel_iso","content":"<USER_REQUEST>\nlgtm\n</USER_REQUEST>"}
{"step_index":2,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of "$t_ind_later")","content":"<USER_REQUEST>\n/induct 2026-12-18-qri-unrel\n</USER_REQUEST>"}
EOF
out_unrel_ind=$(bp warden 2026-12-18-qri-unrel --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$unrel_agy")
assert jq -e 'any(.findings[]; .rule == "red_ink_lgtm_unverified" and .severity == "major" and .evidence_ref == "red-ink:2026-12-18-qri-unrel#shape")' <<< "$out_unrel_ind" >/dev/null

# 32. Tickets #108 & #113: Warden flags partial 1/2 coverage_gap naming craft; 0 findings on mechanical_delta c2 and legacy grade.*-only
mkdir -p docs/quests/2026-12-18-qcov
cat > docs/quests/2026-12-18-qcov/quest.json <<'EOF'
{"version":1,"quest":"2026-12-18-qcov","status":"proposed","date":"2026-12-18","title":"CovRoles","tldr":"Verify partial coverage_gap and mechanical_delta c2.","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"npart","title":"Part","tldr":"Partial 1/2 cycle.","kind":"code","lane":"standard","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["./fixture-gate"],"done_when":"d"}},{"id":"nmech","title":"Mech","tldr":"Mechanical c2 cycle.","kind":"code","lane":"standard","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["./fixture-gate"],"done_when":"d"}},{"id":"nleg","title":"Leg","tldr":"Legacy 2-role grade.*-only cycle.","kind":"code","lane":"standard","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["./fixture-gate"],"done_when":"d"}}]}}
EOF
git add docs/quests/2026-12-18-qcov/quest.json && git commit -qm "docs: frame qcov"
bp q c 2026-12-18-qcov --file docs/quests/2026-12-18-qcov/quest.json >/dev/null
echo cov1 >> a.txt && git add a.txt && git commit -qm "feat: qcov npart"
sha_cp=$(git rev-parse HEAD)
bp q 2026-12-18-qcov n npart e handoff --commit "$sha_cp" --reason "c1" >/dev/null
fixture_grade fixture_q 2026-12-18-qcov n npart e grade --verdict ship --reason "ok" >/dev/null
echo cov2 >> a.txt && git add a.txt && git commit -qm "feat: qcov nmech c1"
sha_cm1=$(git rev-parse HEAD)
bp q 2026-12-18-qcov n nmech e handoff --commit "$sha_cm1" --reason "c1" >/dev/null
fixture_grade fixture_q 2026-12-18-qcov n nmech e grade --verdict needs_fix --mechanical --reason "mech fix" >/dev/null
echo cov3 >> a.txt && git add a.txt && git commit -qm "feat: qcov nmech c2"
sha_cm2=$(git rev-parse HEAD)
bp q 2026-12-18-qcov n nmech e handoff --commit "$sha_cm2" --reason "c2" >/dev/null
fixture_grade fixture_q 2026-12-18-qcov n nmech e grade --verdict ship --reason "ok" >/dev/null
echo cov4 >> a.txt && git add a.txt && git commit -qm "feat: qcov nleg"
sha_cl=$(git rev-parse HEAD)
bp q 2026-12-18-qcov n nleg e handoff --commit "$sha_cl" --reason "c1" >/dev/null
fixture_grade fixture_q 2026-12-18-qcov n nleg e grade --verdict ship --reason "ok" >/dev/null
repo_id_cov=$(sqlite3 "$BP3_DB" "SELECT repo_id FROM repos LIMIT 1;")
sqlite3 "$BP3_DB" "
  INSERT INTO metrics (repo_id, quest, node, ts, metric, value_json, unit, cycle, run_id, harness, model) VALUES
    ($repo_id_cov, '2026-12-18-qcov', 'npart', '2026-12-18T12:00:00Z', 'grade.wall_s', '40', 's', 1, 'pi:p1', 'grade-transcripts', 'gemini-4-flash'),
    ($repo_id_cov, '2026-12-18-qcov', 'npart', '2026-12-18T12:00:00Z', 'grade.roles', '1', 'count', 1, 'pi:p1', 'grade-transcripts', 'gemini-4-flash'),
    ($repo_id_cov, '2026-12-18-qcov', 'npart', '2026-12-18T12:00:00Z', 'grade.role.correctness', '1', 'count', 1, 'pi:p1', 'grade-transcripts', 'gemini-4-flash'),
    ($repo_id_cov, '2026-12-18-qcov', 'npart', '2026-12-18T12:00:00Z', 'author.wall_s', '100', 's', 1, 'pi:pa1', 'author-window', 'gemini-4-flash'),
    ($repo_id_cov, '2026-12-18-qcov', 'nmech', '2026-12-18T12:01:00Z', 'grade.wall_s', '40', 's', 1, 'pi:m1', 'grade-transcripts', 'gemini-4-flash'),
    ($repo_id_cov, '2026-12-18-qcov', 'nmech', '2026-12-18T12:01:00Z', 'grade.roles', '2', 'count', 1, 'pi:m1', 'grade-transcripts', 'gemini-4-flash'),
    ($repo_id_cov, '2026-12-18-qcov', 'nmech', '2026-12-18T12:01:00Z', 'grade.role.correctness', '1', 'count', 1, 'pi:m1', 'grade-transcripts', 'gemini-4-flash'),
    ($repo_id_cov, '2026-12-18-qcov', 'nmech', '2026-12-18T12:01:00Z', 'grade.role.craft', '1', 'count', 1, 'pi:m1', 'grade-transcripts', 'gemini-4-flash'),
    ($repo_id_cov, '2026-12-18-qcov', 'nmech', '2026-12-18T12:02:00Z', 'grade.wall_s', '20', 's', 2, 'pi:m2', 'grade-transcripts', 'gemini-4-flash'),
    ($repo_id_cov, '2026-12-18-qcov', 'nmech', '2026-12-18T12:02:00Z', 'grade.roles', '1', 'count', 2, 'pi:m2', 'grade-transcripts', 'gemini-4-flash'),
    ($repo_id_cov, '2026-12-18-qcov', 'nmech', '2026-12-18T12:02:00Z', 'grade.role.correctness', '1', 'count', 2, 'pi:m2', 'grade-transcripts', 'gemini-4-flash'),
    ($repo_id_cov, '2026-12-18-qcov', 'nmech', '2026-12-18T12:01:00Z', 'author.wall_s', '100', 's', 1, 'pi:ma1', 'author-window', 'gemini-4-flash'),
    ($repo_id_cov, '2026-12-18-qcov', 'nleg', '2026-12-18T12:03:00Z', 'grade.wall_s', '50', 's', 1, 'pi:l1', 'grade-transcripts', 'gemini-4-flash'),
    ($repo_id_cov, '2026-12-18-qcov', 'nleg', '2026-12-18T12:03:00Z', 'grade.roles', '2', 'count', 1, 'pi:l1', 'grade-transcripts', 'gemini-4-flash'),
    ($repo_id_cov, '2026-12-18-qcov', 'nleg', '2026-12-18T12:03:00Z', 'author.wall_s', '100', 's', 1, 'pi:la1', 'author-window', 'gemini-4-flash');
"
out_qcov_w=$(bp warden 2026-12-18-qcov --no-sessions)
assert jq -e 'any(.findings[]; .rule == "coverage_gap" and .node == "npart" and .cycle == 1 and (.observed | contains("craft"))) and all(.findings[]; .rule != "coverage_gap" or .node == "npart")' <<< "$out_qcov_w" >/dev/null

# 33. cli-output-standard doors.1: warden / human-log / query --format=val, dup & --format list refusal (E_USAGE exit 2)
out_w_eq=$(bp warden 2026-12-18-qcov --no-sessions --format=table)
assert grep -q "coverage_gap" <<< "$out_w_eq"
for bad_w in \
  "warden 2026-12-18-qcov --no-sessions --format=json --format table" \
  "warden 2026-12-18-qcov --no-sessions --format list" \
  "warden human-log 2026-12-04-qalpha --format=json --format table" \
  "warden human-log 2026-12-04-qalpha --format=list" \
  "warden query conv-c48968f5 --around 1 --format=json --format table" \
  "warden query conv-c48968f5 --around 1 --format list"; do
  rc_bw=0
  # shellcheck disable=SC2086
  out_bw=$(bp $bad_w 2>&1) || rc_bw=$?
  assert test "$rc_bw" -eq 2
  assert jq -e '.error.code == "E_USAGE"' <<< "$out_bw" >/dev/null
done

printf 'warden tests: ok (%s assertions)\n' "$checks"
}

audit_sessions & audit_sessions_pid=$!
audit_planning & audit_planning_pid=$!
audit_commits & audit_commits_pid=$!
audit_maps & audit_maps_pid=$!
audit_cycles & audit_cycles_pid=$!
status=0
wait "$audit_sessions_pid" || status=1
wait "$audit_planning_pid" || status=1
wait "$audit_commits_pid" || status=1
wait "$audit_maps_pid" || status=1
wait "$audit_cycles_pid" || status=1
exit "$status"
