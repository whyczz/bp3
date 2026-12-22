#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/repo/bin" "$work/repo/plans"
cp "$root/bin/bp3" "$work/repo/bin/"
cp "$root/_build/default/src/quest/main.exe" "$work/repo/g-bin"
cp "$root"/plans/*.yaml "$work/repo/plans/"
sed 's/^max_cycles: .*/max_cycles: 1/' "$work/repo/plans/default.yaml" > "$work/repo/plans/default.yaml.tmp"; mv "$work/repo/plans/default.yaml.tmp" "$work/repo/plans/default.yaml"  # fixtures assert one review round
cd "$work/repo"
git init -q -b master
git config user.email t@t.t; git config user.name t
echo base > a.txt; git add .; git commit -qm base

export BP3_HARNESS=muse-code BP3_MODEL=test-model
export BP3_DESKS_DIR="$work/desks"
export BP3_DB="${BP3_DB:-$work/bp3.sqlite}"
BP3_VER=$(sed -n 's/.*bp3_version = "\(.*\)".*/\1/p' "$root/src/quest/gitx.ml" | head -1)
IFS=. read -r _bp3_maj _bp3_min _bp3_pat <<< "$BP3_VER"
NEXT_MINOR="${_bp3_maj}.$((_bp3_min + 1)).0"
q() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q "$@"; }
quest_alias() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q "$@"; }
node_ledger_for() { # $1 quest $2 node
  sqlite3 -json "$BP3_DB" "SELECT ts, edge, from_st, to_st, cycle, commit_sha, verdict, reason, harness, model, decider, bp3_version, run_id, checkpoint, extra_json FROM ledger_events WHERE quest='$1' AND node='$2' ORDER BY id;" \
    | jq -c '.[] | ((.extra_json | fromjson) + {ts, edge, from: .from_st, to: .to_st, cycle, commit: .commit_sha, verdict, reason, harness, model, decider, bp3_version} + (if .run_id != "" then {run_id} else {} end) + (if .checkpoint != null then {checkpoint} else {} end))'
}

fail() { echo "FAIL: $*" >&2; exit 1; }

# --- create / read verdict shapes, both spellings ---
out=$(q c demo)
echo "$out" | jq -e '.ok == true and .quest == "demo" and .state == "proposed"' >/dev/null || fail "quest create shape: $out"
out=$(q create demo2)
echo "$out" | jq -e '.ok == true and .state == "proposed"' >/dev/null || fail "quest create alias: $out"
out=$(quest_alias r demo)
echo "$out" | jq -e '.ok == true and .quest == "demo" and .state == "proposed" and (.nodes | type == "array") and (.inbox | type == "array") and has("rollup")' >/dev/null || fail "quest read shape: $out"
out=$(q r)
echo "$out" | jq -e '.ok == true and (.quests | length >= 2)' >/dev/null || fail "quest list: $out"

out=$(q demo c parser-fix)
echo "$out" | jq -e '.ok == true and .state == "todo" and .cycle == 1' >/dev/null || fail "node create: $out"
out=$(q demo create parser-fix2)
echo "$out" | jq -e '.ok == true and .state == "todo"' >/dev/null || fail "node create alias: $out"
out=$(q demo r parser-fix)
echo "$out" | jq -e '.ok == true and .state == "todo"' >/dev/null || fail "node read: $out"
out=$(q demo read parser-fix)
echo "$out" | jq -e '.ok == true and .state == "todo"' >/dev/null || fail "node read alias: $out"

# --- rename-back: old g door gone (tombstone), canonical nested address, bp3 n door ---
if out=$(BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 g demo r parser-fix 2>&1); then fail "old g door accepted"; fi
if out=$(BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 quest demo r parser-fix 2>&1); then fail "old quest door accepted"; fi
out=$(q demo n parser-fix r)
echo "$out" | jq -e '.ok == true and .quest == "demo" and .node == "parser-fix" and .state == "todo" and (has("graph") | not) and (has("exp") | not)' >/dev/null || fail "nested node read: $out"
out=$(q demo n parser-fix)
echo "$out" | jq -e '.ok == true and .node == "parser-fix"' >/dev/null || fail "nested bare node read: $out"
# Retired doors (bp3 n, bp3 e, bp3 harness supervisor) refuse E_USAGE (exit 2).
rc=0; out=$(BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 n r 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "retired bp3 n rc=$rc: $out"
echo "$out" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null || fail "retired bp3 n code: $out"
rc=0; out=$(BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 e handoff --commit HEAD --reason x 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "retired bp3 e rc=$rc: $out"
echo "$out" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null || fail "retired bp3 e code: $out"
rc=0; out=$(BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 harness supervisor demo 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "retired bp3 harness supervisor rc=$rc: $out"
echo "$out" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null || fail "retired bp3 harness supervisor code: $out"

# --- strict argv: dup flag, unknown flag, stray positional -> usage before write ---
before=$(node_ledger_for demo parser-fix | wc -l)
if out=$(q demo u parser-fix handoff --commit abc --reason x --reason y 2>&1); then fail "dup flag accepted"; fi
echo "$out" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null || fail "dup flag code: $out"
if out=$(q demo u parser-fix handoff --commit abc --reason x --bogus y 2>&1); then fail "unknown flag accepted"; fi
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "unknown flag code: $out"
if out=$(q demo u parser-fix handoff extra --commit abc --reason x 2>&1); then fail "stray positional accepted"; fi
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "stray code: $out"
after=$(node_ledger_for demo parser-fix | wc -l)
[ "$before" = "$after" ] || fail "strict argv wrote to ledger"

# --- refusal: land from todo, ledger unchanged ---
if out=$(q demo u parser-fix land --reason "too early" 2>&1); then fail "land from todo accepted"; fi
echo "$out" | jq -e '.ok == false and .error.code == "E_ILLEGAL_EDGE" and .error.facts.state == "todo" and .error.facts.edge == "land" and (.error.facts.legal_edges | index("handoff") != null) and (.error.guidance | length > 0)' >/dev/null || fail "illegal edge facts: $out"
after=$(node_ledger_for demo parser-fix | wc -l)
[ "$before" = "$after" ] || fail "refusal ledgered"

# --- identity: unset -> unknown + warning; invalid -> fail fast ---
out=$(env -u BP3_HARNESS -u BP3_MODEL BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q demo c id-node)
echo "$out" | jq -e '.ok == true and (.warnings | index("W_IDENTITY_UNKNOWN") != null)' >/dev/null || fail "identity warning: $out"
node_ledger_for demo id-node | tail -1 | jq -e --arg v "$BP3_VER" '.harness == "unknown" and .model == "unknown" and .bp3_version == $v' >/dev/null || fail "identity ledger unknown"
if out=$(BP3_HARNESS=bogus BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q demo r parser-fix 2>&1); then fail "invalid harness accepted"; fi
echo "$out" | jq -e '.error.code == "E_IDENTITY"' >/dev/null || fail "identity code: $out"
for h in agy claude pi; do
  BP3_HARNESS="$h" BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q demo r parser-fix | jq -e '.ok == true' >/dev/null || fail "harness $h rejected"
done

# --- run-id: BP3_RUN_ID from env stamps verdict + ledger; unset is absent ---
out=$(BP3_RUN_ID=run-42 BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q c runq)
echo "$out" | jq -e '.ok == true and .run_id == "run-42"' >/dev/null || fail "run-id quest verdict: $out"
out=$(BP3_RUN_ID=run-42 BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q runq c rid-node)
echo "$out" | jq -e '.ok == true and .run_id == "run-42"' >/dev/null || fail "run-id node verdict: $out"
node_ledger_for runq rid-node | tail -1 | jq -e '.run_id == "run-42" and .harness == "muse-code"' >/dev/null || fail "run-id ledger set"
out=$(BP3_RUN_ID=run-42 BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q runq r rid-node)
echo "$out" | jq -e '.ok == true and .run_id == "run-42"' >/dev/null || fail "run-id read verdict: $out"
out=$(env -u BP3_RUN_ID BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q runq c rid-unset)
echo "$out" | jq -e '.ok == true and (has("run_id") | not)' >/dev/null || fail "run-id unset verdict: $out"
node_ledger_for runq rid-unset | tail -1 | jq -e 'has("run_id") | not' >/dev/null || fail "run-id ledger unset"
out=$(env -u BP3_RUN_ID BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q runq r rid-unset)
echo "$out" | jq -e '.ok == true and (has("run_id") | not)' >/dev/null || fail "run-id unset read verdict: $out"
out=$(env -u BP3_HARNESS -u BP3_MODEL -u BP3_RUN_ID BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q runq c rid-unknown)
echo "$out" | jq -e '.ok == true and (has("run_id") | not) and (.warnings | index("W_IDENTITY_UNKNOWN") != null)' >/dev/null || fail "run-id unset identity warning: $out"
node_ledger_for runq rid-unknown | tail -1 | jq -e '(has("run_id") | not) and .harness == "unknown"' >/dev/null || fail "run-id unset unknown ledger"

# --- happy path handoff/grade auto-land (default land: auto) + retired verify refusal ---
echo work > b.txt; git add b.txt; git commit -qm work
B=$(git rev-parse HEAD)
out=$(q demo u parser-fix handoff --commit "$B" --reason "first cut")
echo "$out" | jq -e '.ok == true and .state == "handed_off" and .cycle == 1 and (.legal_edges | index("grade") != null) and (.legal_edges | index("verify") == null)' >/dev/null || fail "handoff: $out"
# Standalone verify edge is retired -> E_USAGE
if out=$(q demo u parser-fix verify --verdict pass --reason "retired" 2>&1); then fail "retired verify accepted"; fi
echo "$out" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null || fail "retired verify code: $out"
# grade --verdict ship auto-lands directly on default plan (2 edges: handoff -> grade)
out=$(q demo update parser-fix grade --verdict ship --reason "looks right")
echo "$out" | jq -e '.ok == true and .state == "landed" and .fin == "node_fin" and .legal_edges == []' >/dev/null || fail "grade ship auto-lands: $out"
out=$(q r demo)
echo "$out" | jq -e '.ok == true and (.nodes[] | select(.node == "parser-fix") | .state == "landed" and .fin == "node_fin")' >/dev/null || fail "read after land: $out"

# --- land: manual opt-in preserves approved -> land; direct auto-lands on handoff ---
printf 'goal_type: manual\nmax_cycles: 1\ngrade:\n  required: true\nland: manual\n' > plans/manual.yaml
git add plans/manual.yaml; git commit -qm manual-plan
out=$(q c manual-demo --type manual)
echo "$out" | jq -e '.ok == true' >/dev/null || fail "manual quest create: $out"
out=$(q manual-demo c mn1)
out=$(q manual-demo u mn1 handoff --commit "$B" --reason "work")
echo "$out" | jq -e '.state == "handed_off"' >/dev/null || fail "manual handoff: $out"
out=$(q manual-demo u mn1 grade --verdict ship --reason "looks right")
echo "$out" | jq -e '.ok == true and .state == "approved" and (.legal_edges | index("land") != null)' >/dev/null || fail "manual grade approves: $out"
out=$(q manual-demo u mn1 land --reason "ship it")
echo "$out" | jq -e '.ok == true and .state == "landed" and .fin == "node_fin"' >/dev/null || fail "manual land: $out"
# direct plan (grade.required: false, land: auto): handoff lands directly
out=$(q c direct-demo --type direct)
out=$(q direct-demo c dn1)
out=$(q direct-demo u dn1 handoff --commit "$B" --reason "direct ship")
echo "$out" | jq -e '.ok == true and .state == "landed" and .fin == "node_fin"' >/dev/null || fail "direct handoff auto-lands: $out"

# --- mig.1 compat: frozen pre-rename ledger rows fold to new words, untouched on read ---
out=$(q demo c compat-node)
echo "$out" | jq -e '.state == "todo"' >/dev/null || fail "compat create: $out"
append_ledger_row() { # $1 node $2 ts $3 edge $4 from $5 to $6 commit $7 verdict
  local next_seq
  next_seq=$(sqlite3 "$BP3_DB" "SELECT COALESCE(MAX(seq),0)+1 FROM ledger_events WHERE quest='demo' AND node='$1';")
  local csql="NULL" vsql="NULL"
  [ -n "$6" ] && csql="'$6'"
  [ -n "$7" ] && vsql="'$7'"
  sqlite3 "$BP3_DB" "
    INSERT INTO ledger_events(repo_id,quest,node,seq,ts,edge,from_st,to_st,cycle,commit_sha,verdict,reason,harness,model,decider,bp3_version,run_id,checkpoint,extra_json)
    SELECT repo_id,'demo','$1',$next_seq,'$2','$3','$4','$5',1,$csql,$vsql,'frozen','t','t','agent','0.2.0','',NULL,'{}'
    FROM nodes WHERE quest='demo' AND node='$1';
    UPDATE nodes SET seq=$next_seq WHERE quest='demo' AND node='$1';
  "
}
compat_cnt_before=$(node_ledger_for demo compat-node | wc -l)
append_ledger_row compat-node "2026-01-01T00:00:00Z" "submit" "todo" "submitted" "$B" ""
out=$(q demo r compat-node)
echo "$out" | jq -e --arg c "$B" '.state == "handed_off" and .cycle == 1 and .commit == $c and (.legal_edges | index("grade") != null) and (.legal_edges | index("verify") == null)' >/dev/null || fail "compat old submit folds handed_off: $out"
append_ledger_row compat-node "2026-01-01T00:01:00Z" "review" "submitted" "submitted" "$B" "ship"
append_ledger_row compat-node "2026-01-01T00:02:00Z" "check" "submitted" "approved" "$B" "pass"
out=$(q demo r compat-node)
echo "$out" | jq -e '.state == "approved" and .cycle == 1' >/dev/null || fail "compat old grade/verify fold approved: $out"
# reads never rewrite the frozen ledger
q demo r compat-node >/dev/null
compat_cnt_read=$(node_ledger_for demo compat-node | wc -l)
[ "$compat_cnt_read" -gt "$compat_cnt_before" ] || fail "compat fixture did not land"
q r demo >/dev/null
[ "$(node_ledger_for demo compat-node | wc -l)" = "$compat_cnt_read" ] || fail "read rewrote frozen ledger"
# old verbs refuse as unknown edges, ledger unchanged
for old in submit review check; do
  if out=$(q demo u compat-node "$old" --commit "$B" --verdict ship --reason "old words" 2>&1); then fail "old edge $old accepted"; fi
  echo "$out" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null || fail "old edge $old code: $out"
done
[ "$(node_ledger_for demo compat-node | wc -l)" = "$compat_cnt_read" ] || fail "old edge refusal ledgered"
# mixed vocab in one ledger (this quest's own shape): new handoff, old verdicts
out=$(q demo c mixed-node)
echo "$out" | jq -e '.state == "todo"' >/dev/null || fail "mixed create: $out"
out=$(q demo u mixed-node handoff --commit "$B" --reason "new words")
echo "$out" | jq -e '.state == "handed_off"' >/dev/null || fail "mixed handoff: $out"
append_ledger_row mixed-node "2026-01-01T00:03:00Z" "review" "submitted" "submitted" "$B" "ship"
append_ledger_row mixed-node "2026-01-01T00:04:00Z" "check" "submitted" "approved" "$B" "pass"
out=$(q demo r mixed-node)
echo "$out" | jq -e '.state == "approved" and .cycle == 1' >/dev/null || fail "mixed vocab folds approved: $out"

# --- fin report words: node_fin above; goal_fin when rollup landed ---
out=$(q c fin-demo)
echo "$out" | jq -e '.ok == true' >/dev/null || fail "fin quest create: $out"
out=$(q fin-demo c only-node)
echo "$out" | jq -e '.state == "todo" and .fin == null' >/dev/null || fail "fin node create: $out"
out=$(q fin-demo u only-node handoff --commit "$B" --reason "work")
echo "$out" | jq -e '.state == "handed_off"' >/dev/null || fail "fin handoff: $out"
out=$(q fin-demo u only-node grade --verdict ship --reason "ok")
echo "$out" | jq -e '.state == "landed" and .fin == "node_fin"' >/dev/null || fail "fin auto-land: $out"
out=$(q r fin-demo)
echo "$out" | jq -e '.rollup == "landed" and .fin == "goal_fin" and (.nodes[0] | .state == "landed" and .fin == "node_fin")' >/dev/null || fail "goal_fin read: $out"
out=$(q r demo)
echo "$out" | jq -e '.fin == null' >/dev/null || fail "unfinished quest has no goal_fin: $out"

# --- blocked inbox after needs_fix at max_cycles (default max_cycles=1) ---
out=$(q demo u parser-fix2 handoff --commit "$B" --reason "work")
echo "$out" | jq -e '.state == "handed_off"' >/dev/null || fail "submit2: $out"
out=$(q demo u parser-fix2 grade --verdict needs_fix --reason "broken")
echo "$out" | jq -e '.ok == true and .state == "blocked" and .human_action_required == true' >/dev/null || fail "needs_fix blocks at max: $out"
out=$(q r demo)
echo "$out" | jq -e '(.inbox | length == 1) and .inbox[0].quest == "demo" and .inbox[0].node == "parser-fix2" and .inbox[0].reason == "broken" and (.inbox[0] | has("checkpoint")) and (.inbox[0] | has("cycle")) and (.inbox[0] | has("since"))' >/dev/null || fail "blocked inbox: $out"

# --- pure-grade (followup.5 + fsm.1): optional --verify-verdict compat; mechanical never blocks ---
out=$(q demo c pure-node)
echo "$out" | jq -e '.state == "todo"' >/dev/null || fail "pure create: $out"
out=$(q demo u pure-node handoff --commit "$B" --reason "work")
echo "$out" | jq -e '.state == "handed_off"' >/dev/null || fail "pure handoff: $out"
out=$(q demo u pure-node grade --verdict ship --verify-verdict pass --commit "$B" --reason "grade ship; verify pass")
echo "$out" | jq -e '.ok == true and .state == "landed" and .fin == "node_fin" and .cycle == 1' >/dev/null || fail "combined cast auto-lands: $out"
node_ledger_for demo pure-node | jq -se '([.[] | select(.edge == "grade")] | length == 1) and ([.[] | select(.edge == "grade")][0] | .verify_verdict == "pass" and .to == "landed")' >/dev/null || fail "combined cast is one ledger line"
# --verify-verdict fail still overrides ship to needs_fix path (never accidentally lands)
out=$(q demo c vf-fail-node)
out=$(q demo u vf-fail-node handoff --commit "$B" --reason "work")
out=$(q demo u vf-fail-node grade --verdict ship --verify-verdict fail --mechanical --reason "receipt failed")
echo "$out" | jq -e '.ok == true and .state == "todo" and .cycle == 2' >/dev/null || fail "verify-verdict fail must not ship: $out"
out=$(q demo c mech-node)
out=$(q demo u mech-node handoff --commit "$B" --reason "work")
out=$(q demo u mech-node grade --verdict needs_fix --mechanical --reason "skills/induct/SKILL.md:12 stale term")
echo "$out" | jq -e '.ok == true and .state == "todo" and .cycle == 2' >/dev/null || fail "mechanical needs_fix returns todo at cap, never blocked: $out"
node_ledger_for demo mech-node | tail -1 | jq -e '.to == "todo" and .fix_class == "mechanical"' >/dev/null || fail "mechanical ledger line"
out=$(q r demo)
echo "$out" | jq -e '(.inbox | map(select(.node == "mech-node")) | length == 0)' >/dev/null || fail "mechanical writes no blocked line: $out"
out=$(q demo u mech-node handoff --commit "$B" --reason "work again")
out=$(q demo u mech-node grade --verdict needs_fix --reason "same row still failing")
echo "$out" | jq -e '.ok == true and .state == "blocked" and .human_action_required == true' >/dev/null || fail "disagreement blocks at cap: $out"
out=$(q demo c misuse-node)
out=$(q demo u misuse-node handoff --commit "$B" --reason "work")
if out=$(q demo u misuse-node verify --verdict pass --verify-verdict pass --reason "bad combo" 2>&1); then fail "retired verify accepted"; fi
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "verify-verdict misuse code: $out"

# table format contains same facts
tbl=$(q r demo --format table)
echo "$tbl" | grep -q "demo" || fail "table missing quest"
echo "$tbl" | grep -q "parser-fix2" || fail "table missing blocked node"
echo "$tbl" | grep -q "blocked" || fail "table missing blocked state"

# rendered tables: header row, aligned columns, short commits, counts
echo "$tbl" | sed -n 1p | grep -q "^quest demo \[proposed\] rollup: " || fail "quest table header: $tbl"
echo "$tbl" | sed -n 2p | grep -Eq '^node +state +cycle +commit +changes$' || fail "quest table columns: $tbl"
echo "$tbl" | grep -Eq '^parser-fix +landed +1 +[0-9a-f]{7} +\+[0-9]+ u[0-9]+ -[0-9]+$' || fail "quest table landed row: $tbl"
if echo "$tbl" | grep -q '="'; then fail "quest table dumps inline JSON: $tbl"; fi
if echo "$tbl" | grep -q 'legal_edges'; then fail "quest table dumps raw fields: $tbl"; fi
etbl=$(q demo r parser-fix --format table)
echo "$etbl" | sed -n 1p | grep -Eq '^demo / parser-fix — landed, cycle 1, commit [0-9a-f]{7}, legal: ' || fail "node table summary: $etbl"
echo "$etbl" | sed -n 2p | grep -Eq '^change +path$' || fail "node table columns: $etbl"
echo "$etbl" | grep -Eq '^\+ +b\.txt$' || fail "node table change row: $etbl"
# null commit / unknown changes render as - / ?, never crash
out=$(q demo c null-node)
echo "$out" | jq -e '.state == "todo"' >/dev/null || fail "null-node create: $out"
ntbl=$(q demo r null-node --format table)
echo "$ntbl" | sed -n 1p | grep -q 'commit -, legal: handoff, block, delete' || fail "null commit cell: $ntbl"
echo "$ntbl" | grep -q '? changes unknown' || fail "unknown changes cell: $ntbl"
qtbl_null=$(q r demo --format table)
echo "$qtbl_null" | grep -Eq '^null-node +todo +1 +- +\?$' || fail "quest table null row: $qtbl_null"

# tree format: the human view (git-status alphabet: + todo, u in-flight, - deleted, blank landed)
tree=$(q r demo --format tree)
echo "$tree" | grep -q "^demo " || fail "tree missing quest root: $tree"
echo "$tree" | grep -q "u parser-fix2 - blocked" || fail "tree blocked marker: $tree"
echo "$tree" | grep -q "parser-fix - landed (node_fin)" || fail "tree node_fin: $tree"
echo "$tree" | grep -q "(human owed)" || fail "tree human owed: $tree"
echo "$tree" | grep -q "human owed:" || fail "tree inbox header: $tree"
etree=$(q demo r parser-fix2 --format tree)
echo "$etree" | grep -q "u parser-fix2 - blocked" || fail "node tree marker: $etree"
echo "$etree" | grep -q "legal: resume, delete" || fail "node tree legal edges: $etree"

# delete spellings (d / delete) on a scratch node
out=$(q demo c scratch-node)
echo "$out" | jq -e '.state == "todo"' >/dev/null || fail "scratch create: $out"
out=$(q demo d scratch-node --reason "no longer needed")
echo "$out" | jq -e '.ok == true and .state == "deleted"' >/dev/null || fail "node delete d: $out"
out=$(q demo create scratch-node2)
echo "$out" | jq -e '.state == "todo"' >/dev/null || fail "scratch2 create: $out"
out=$(q demo delete scratch-node2 --reason "gone")
echo "$out" | jq -e '.ok == true and .state == "deleted"' >/dev/null || fail "node delete alias: $out"

# --- scenario helpers ---
qa() { env BP3_MODEL=executor-a BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q "$@"; }
qb() { env BP3_MODEL=executor-b BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q "$@"; }
node_ledger() { node_ledger_for demo "$1"; }
commit_on_node() {
  local node_name="$1"
  local file_path="$2"
  local content="$3"
  local tip blob tree new_tip idx="$work/idx-$node_name"
  tip=$(git rev-parse HEAD)
  rm -f "$idx"
  blob=$(printf '%s' "$content" | git hash-object -w --stdin)
  GIT_INDEX_FILE="$idx" git read-tree "$tip"
  GIT_INDEX_FILE="$idx" git update-index --add --cacheinfo "100644,$blob,$file_path"
  tree=$(GIT_INDEX_FILE="$idx" git write-tree)
  new_tip=$(printf 'work %s\n' "$node_name" | git commit-tree "$tree" -p "$tip")
  rm -f "$idx"
  printf '%s' "$new_tip"
}

# --- two executors alternate edges on one node, identical guards ---
out=$(q demo c alt-node)
echo "$out" | jq -e '.ok == true and .state == "todo"' >/dev/null || fail "alt create: $out"
if out_a=$(qa demo u alt-node land --reason "too early" 2>&1); then fail "alt land by A accepted"; fi
if out_b=$(qb demo u alt-node land --reason "too early" 2>&1); then fail "alt land by B accepted"; fi
echo "$out_a" | jq -e '.ok == false and .error.code == "E_ILLEGAL_EDGE" and .error.facts.state == "todo" and .error.facts.edge == "land"' >/dev/null || fail "alt guard A: $out_a"
echo "$out_b" | jq -e '.ok == false and .error.code == "E_ILLEGAL_EDGE" and .error.facts.state == "todo" and .error.facts.edge == "land"' >/dev/null || fail "alt guard B: $out_b"
[ "$(echo "$out_a" | jq -cS '.error.facts')" = "$(echo "$out_b" | jq -cS '.error.facts')" ] || fail "alt guards differ: $out_a vs $out_b"
echo alt-work > alt.txt; git add alt.txt; git commit -qm alt-work
ALT=$(git rev-parse HEAD)
out=$(qa demo u alt-node handoff --commit "$ALT" --reason "work")
echo "$out" | jq -e '.ok == true and .state == "handed_off"' >/dev/null || fail "alt handoff A: $out"
out=$(qb demo u alt-node grade --verdict ship --reason "ok")
echo "$out" | jq -e '.ok == true and .state == "landed" and .fin == "node_fin"' >/dev/null || fail "alt grade B auto-lands: $out"
node_ledger alt-node | jq -se '([.[] | select(.edge == "handoff") | .model] == ["executor-a"]) and ([.[] | select(.edge == "grade") | .model] == ["executor-b"])' >/dev/null || fail "alt ledger models"

# --- verdict naming a superseded commit refused ---
out=$(q demo c stale-node)
echo "$out" | jq -e '.state == "todo"' >/dev/null || fail "stale create: $out"
echo stale-a > stale.txt; git add stale.txt; git commit -qm stale-a
STALE_A=$(git rev-parse HEAD)
out=$(q demo u stale-node handoff --commit "$STALE_A" --reason "first")
echo "$out" | jq -e '.state == "handed_off" and .cycle == 1' >/dev/null || fail "stale handoff A: $out"
out=$(q demo u stale-node block --reason "hold")
echo "$out" | jq -e '.state == "blocked"' >/dev/null || fail "stale block: $out"
out=$(BP3_DECIDER=human q demo u stale-node resume --reason "go simpler")
echo "$out" | jq -e '.state == "todo" and .cycle == 2' >/dev/null || fail "stale resume: $out"
echo stale-b > stale.txt; git add stale.txt; git commit -qm stale-b
STALE_B=$(git rev-parse HEAD)
out=$(q demo u stale-node handoff --commit "$STALE_B" --reason "second")
echo "$out" | jq -e '.state == "handed_off" and .cycle == 2' >/dev/null || fail "stale handoff B: $out"
before=$(node_ledger stale-node | wc -l)
if out=$(q demo u stale-node grade --verdict ship --commit "$STALE_A" --reason "stale" 2>&1); then fail "stale grade accepted"; fi
echo "$out" | jq -e --arg b "$STALE_B" '.ok == false and .error.code == "E_COMMIT_MISMATCH" and .error.facts.bound == $b' >/dev/null || fail "stale grade code: $out"
after=$(node_ledger stale-node | wc -l)
[ "$before" = "$after" ] || fail "stale verdict ledgered"
out=$(q demo r stale-node)
echo "$out" | jq -e '.state == "handed_off"' >/dev/null || fail "stale still handed_off: $out"
out=$(q demo u stale-node grade --verdict ship --commit "$STALE_B" --reason "current")
echo "$out" | jq -e '.state == "landed" and .fin == "node_fin"' >/dev/null || fail "stale grade current auto-lands: $out"

# --- extra grade after auto-land refused with E_ILLEGAL_EDGE ---
out=$(q demo c parallel-node)
echo "$out" | jq -e '.state == "todo"' >/dev/null || fail "parallel create: $out"
echo par-work > par.txt; git add par.txt; git commit -qm par-work
PAR=$(git rev-parse HEAD)
out=$(q demo u parallel-node handoff --commit "$PAR" --reason "work")
echo "$out" | jq -e '.state == "handed_off"' >/dev/null || fail "parallel handoff: $out"
out=$(q demo u parallel-node grade --verdict ship --reason "ok")
echo "$out" | jq -e '.state == "landed" and .fin == "node_fin"' >/dev/null || fail "parallel grade auto-lands: $out"
[ "$(node_ledger parallel-node | grep -c '"to":"landed"')" = "1" ] || fail "parallel landed count"
if out=$(q demo u parallel-node grade --verdict ship --reason "again" 2>&1); then fail "parallel extra grade accepted"; fi
echo "$out" | jq -e '.error.code == "E_ILLEGAL_EDGE" and .error.facts.state == "landed"' >/dev/null || fail "parallel extra grade code: $out"
if out=$(q demo u parallel-node land --reason "redundant" 2>&1); then fail "redundant land after auto-land accepted"; fi
echo "$out" | jq -e '.error.code == "E_ILLEGAL_EDGE" and .error.facts.state == "landed"' >/dev/null || fail "redundant land code: $out"
[ "$(node_ledger parallel-node | grep -c '"to":"landed"')" = "1" ] || fail "parallel landed twice"

# --- needs_fix at max_cycles blocked; resume human gate (parser-fix2 above) ---
before=$(node_ledger parser-fix2 | wc -l)
if out=$(q demo u parser-fix2 resume --reason "go" 2>&1); then fail "resume without human accepted"; fi
echo "$out" | jq -e '.ok == false and .error.code == "E_HUMAN_REQUIRED"' >/dev/null || fail "resume human code: $out"
after=$(node_ledger parser-fix2 | wc -l)
[ "$before" = "$after" ] || fail "refused resume ledgered"
out=$(q demo r parser-fix2)
echo "$out" | jq -e '.state == "blocked" and .cycle == 1 and (.legal_edges | index("resume") != null) and (.legal_edges | index("delete") != null)' >/dev/null || fail "blocked legal edges: $out"
out=$(BP3_DECIDER=human q demo u parser-fix2 resume --reason "go simpler")
echo "$out" | jq -e '.ok == true and .state == "todo" and .cycle == 2' >/dev/null || fail "resume human todo cycle+1: $out"
out=$(q r demo)
echo "$out" | jq -e '[.inbox[] | select(.node == "parser-fix2")] | length == 0' >/dev/null || fail "resumed node still in inbox: $out"

# --- two nodes auto-land in SQLite with zero hidden bp3/* git refs ---
out=$(q demo c land-a)
echo "$out" | jq -e '.state == "todo"' >/dev/null || fail "land-a create: $out"
out=$(q demo c land-b)
echo "$out" | jq -e '.state == "todo"' >/dev/null || fail "land-b create: $out"
LAND_A=$(commit_on_node land-a fa.txt "A-content")
LAND_B=$(commit_on_node land-b fb.txt "B-content")
out=$(q demo u land-a handoff --commit "$LAND_A" --reason "work")
echo "$out" | jq -e '.state == "handed_off"' >/dev/null || fail "land-a handoff: $out"
out=$(q demo u land-b handoff --commit "$LAND_B" --reason "work")
echo "$out" | jq -e '.state == "handed_off"' >/dev/null || fail "land-b handoff: $out"
out=$(q demo u land-a grade --verdict ship --reason "ok")
echo "$out" | jq -e '.state == "landed"' >/dev/null || fail "land-a auto-land: $out"
out=$(q demo u land-b grade --verdict ship --reason "ok")
echo "$out" | jq -e '.state == "landed"' >/dev/null || fail "land-b auto-land: $out"
[ -z "$(git for-each-ref refs/heads/bp3/)" ] || fail "auto-land created hidden bp3/* refs"
out=$(q demo r land-b)
echo "$out" | jq -e '.state == "landed"' >/dev/null || fail "land-b verdicts kept: $out"
[ "$(node_ledger land-b | grep -c '"to":"landed"')" = "1" ] || fail "land-b landed verdict lost"

# --- dirty-tree handoff refused; block checkpoint is a real commit ---
out=$(q demo c dirty-node)
echo "$out" | jq -e '.state == "todo"' >/dev/null || fail "dirty create: $out"
echo dirty-work > dirty.txt; git add dirty.txt; git commit -qm dirty-work
DIRTY_WORK=$(git rev-parse HEAD)
echo dirty >> a.txt
before=$(node_ledger dirty-node | wc -l)
if out=$(q demo u dirty-node handoff --commit "$DIRTY_WORK" --reason "work" 2>&1); then fail "dirty handoff accepted"; fi
echo "$out" | jq -e '.ok == false and .error.code == "E_DIRTY_TREE"' >/dev/null || fail "dirty handoff code: $out"
after=$(node_ledger dirty-node | wc -l)
[ "$before" = "$after" ] || fail "dirty handoff ledgered"
out=$(q demo r dirty-node)
echo "$out" | jq -e '.state == "todo"' >/dev/null || fail "dirty handoff changed state: $out"
git checkout -- a.txt
out=$(q demo u dirty-node handoff --commit "$DIRTY_WORK" --reason "work")
echo "$out" | jq -e '.state == "handed_off"' >/dev/null || fail "clean handoff after dirty: $out"
echo dirty-again >> a.txt
out=$(q demo u dirty-node block --reason "stuck")
echo "$out" | jq -e '.ok == true and .state == "blocked" and .human_action_required == true' >/dev/null || fail "dirty block: $out"
checkpoint=$(node_ledger dirty-node | tail -1 | jq -r '.checkpoint')
[ -n "$checkpoint" ] && [ "$checkpoint" != "null" ] || fail "block checkpoint missing"
[ "$(git cat-file -t "$checkpoint")" = "commit" ] || fail "checkpoint is not a commit object: $checkpoint"
out=$(q r demo)
echo "$out" | jq -e --arg ck "$checkpoint" '[.inbox[] | select(.node == "dirty-node" and .checkpoint == $ck)] | length == 1' >/dev/null || fail "inbox checkpoint mismatch: $out"
git checkout -- a.txt

# --- delete from blocked requires human; tombstone keeps branch ref ---
before=$(node_ledger dirty-node | wc -l)
if out=$(q demo d dirty-node --reason "gone" 2>&1); then fail "delete blocked without human accepted"; fi
echo "$out" | jq -e '.ok == false and .error.code == "E_HUMAN_REQUIRED"' >/dev/null || fail "delete blocked code: $out"
after=$(node_ledger dirty-node | wc -l)
[ "$before" = "$after" ] || fail "refused delete ledgered"
out=$(q demo r dirty-node)
echo "$out" | jq -e '.state == "blocked"' >/dev/null || fail "refused delete changed state: $out"
out=$(BP3_DECIDER=human q demo d dirty-node --reason "gone")
echo "$out" | jq -e '.ok == true and .state == "deleted"' >/dev/null || fail "delete blocked human: $out"
[ -z "$(git for-each-ref refs/heads/bp3/)" ] || fail "delete created hidden bp3/* refs"
out=$(q demo r dirty-node)
echo "$out" | jq -e '.state == "deleted" and (.legal_edges | length == 0)' >/dev/null || fail "tombstone read: $out"
node_ledger dirty-node | tail -1 | jq -e '.edge == "delete" and .to == "deleted"' >/dev/null || fail "tombstone ledger line"

# --- worktree reconstruction from SQLite alone (zero hidden bp3/* refs) ---
out=$(q demo c clone-blocked)
echo "$out" | jq -e '.state == "todo"' >/dev/null || fail "clone-blocked create: $out"
echo cb-work > cb.txt; git add cb.txt; git commit -qm cb-work
CB_WORK=$(git rev-parse HEAD)
out=$(q demo u clone-blocked handoff --commit "$CB_WORK" --reason "work")
echo "$out" | jq -e '.state == "handed_off"' >/dev/null || fail "clone-blocked handoff: $out"
out=$(q demo u clone-blocked grade --verdict needs_fix --reason "clone blocked reason")
echo "$out" | jq -e '.state == "blocked" and .human_action_required == true' >/dev/null || fail "clone-blocked blocks: $out"
before_clone=$(q r demo | jq -S -c '{quest, state, rollup, nodes: (.nodes | sort_by(.node) | map({node, state, cycle, commit})), inbox: (.inbox | sort_by(.node))}')
git worktree add -q -b wt-reconstruct "$work/wt-reconstruct"
cd "$work/wt-reconstruct"
test ! -f docs/quests/demo/nodes/clone-blocked/state.yaml || fail "worktree carries state.yaml"
[ -z "$(git for-each-ref refs/heads/bp3/)" ] || fail "hidden bp3/* refs exist in repo"
clone_q() { env -u BP3_ROOT BP3_Q_BIN="$work/repo/g-bin" "$work/repo/bin/bp3" q "$@"; }
after_clone=$(clone_q r demo | jq -S -c '{quest, state, rollup, nodes: (.nodes | sort_by(.node) | map({node, state, cycle, commit})), inbox: (.inbox | sort_by(.node))}')
[ "$before_clone" = "$after_clone" ] || fail "worktree reconstruction differs: $before_clone vs $after_clone"
out=$(clone_q demo r clone-blocked)
echo "$out" | jq -e '.state == "blocked"' >/dev/null || fail "worktree blocked node: $out"
out=$(clone_q demo r land-a)
echo "$out" | jq -e '.state == "landed"' >/dev/null || fail "worktree landed node: $out"
out=$(clone_q r demo)
echo "$out" | jq -e '.rollup == "blocked" and ([.inbox[] | select(.node == "clone-blocked" and .reason == "clone blocked reason")] | length == 1)' >/dev/null || fail "worktree rollup/inbox: $out"
cd "$work/repo"
git worktree remove --force "$work/wt-reconstruct"
git branch -qD wt-reconstruct

# --- proposed changes: the bound commit's changeset, visible before land ---
q c chg >/dev/null
q chg c files >/dev/null
echo new > added.txt; mkdir -p sub; echo deep > sub/deep.txt; echo change >> a.txt; git rm -q b.txt 2>/dev/null || rm -f b.txt
git add -A; git commit -qm "add+modify+delete"
CHG=$(git rev-parse HEAD)
out=$(q chg u files handoff --commit "$CHG" --reason "changeset demo")
echo "$out" | jq -e '.state == "handed_off"' >/dev/null || fail "chg handoff: $out"
out=$(q chg r files)
echo "$out" | jq -e '[.changes[] | select(.change == "+" and .path == "added.txt")] | length == 1' >/dev/null || fail "changes +: $out"
echo "$out" | jq -e '[.changes[] | select(.change == "u" and .path == "a.txt")] | length == 1' >/dev/null || fail "changes u: $out"
echo "$out" | jq -e '[.changes[] | select(.change == "-" and .path == "b.txt")] | length == 1' >/dev/null || fail "changes -: $out"
ctree=$(q chg r files --format tree)
echo "$ctree" | grep -q "├── + added.txt" || fail "node tree files: $ctree"
echo "$ctree" | grep -q "├── sub" || fail "node tree dir branch: $ctree"
echo "$ctree" | grep -q "└── + deep.txt" || fail "node tree nested leaf: $ctree"
echo "$ctree" | grep -qF "+ added.txt" || fail "node tree + line: $ctree"
echo "$ctree" | grep -qF "u a.txt" || fail "node tree u line: $ctree"
echo "$ctree" | grep -qF -- "- b.txt" || fail "node tree - line: $ctree"
qtree=$(q r chg --format tree)
echo "$qtree" | grep -q "\[+2 u1 -1\]" || fail "quest tree counts: $qtree"
git checkout -q HEAD -- a.txt 2>/dev/null || true
# unsure changeset renders as ?, never a fake empty
q chg c fresh >/dev/null
ftree=$(q chg r fresh --format tree)
echo "$ftree" | grep -q "? changes unknown" || fail "unsure changes marker: $ftree"
out=$(q chg r fresh)
echo "$out" | jq -e '.changes == null' >/dev/null || fail "unsure changes json: $out"

# --- icebox door: read-only list/search/slug over docs/icebox/*.json ---
mkdir -p docs/icebox
cat > docs/icebox/2026-01-01-alpha-idea.json <<'EOF'
{"version":1,"slug":"2026-01-01-alpha-idea","date":"2026-01-01","status":"frozen","promoted":null,"title":"Alpha idea","context":"Body mentions Tables and completion."}
EOF
cat > docs/icebox/2026-01-02-beta-idea.json <<'EOF'
{"version":1,"slug":"2026-01-02-beta-idea","date":"2026-01-02","status":"frozen","promoted":"docs/quests/some-quest/quest.json","title":"Beta idea","context":"Plain body."}
EOF
printf '{not valid json about tables\n' > docs/icebox/2026-01-03-broken.json
printf '# Icebox\n\nnot an entry\n' > docs/icebox/README.md
printf -- '---\nstatus: frozen\n---\n# Legacy MD Ignored\n' > docs/icebox/2026-01-00-legacy.md
icebox_status_before=$(git status --porcelain)
out=$(q icebox r)
echo "$out" | jq -e '.ok == true and (.entries | length == 3) and .entries[0].slug == "2026-01-01-alpha-idea" and .entries[0].date == "2026-01-01" and .entries[0].status == "frozen" and .entries[0].promoted == null and .entries[0].title == "Alpha idea" and .entries[1].promoted == "docs/quests/some-quest/quest.json" and .entries[2].slug == "2026-01-03-broken" and .entries[2].date == "-" and .entries[2].status == "-" and .entries[2].title == "-"' >/dev/null || fail "icebox list: $out"
out=$(q icebox read)
echo "$out" | jq -e '.ok == true and (.entries | length == 3)' >/dev/null || fail "icebox read alias: $out"
out=$(q icebox r TABLE)
echo "$out" | jq -e '.ok == true and (.entries | length == 2) and .entries[0].slug == "2026-01-01-alpha-idea" and .entries[1].slug == "2026-01-03-broken"' >/dev/null || fail "icebox term case-insensitive: $out"
out=$(q icebox r alpha tables)
echo "$out" | jq -e '.ok == true and (.entries | length == 1) and .entries[0].slug == "2026-01-01-alpha-idea"' >/dev/null || fail "icebox all terms: $out"
out=$(q icebox r zzz-no-hit)
echo "$out" | jq -e '.ok == true and (.entries | length == 0)' >/dev/null || fail "icebox no hits empty: $out"
q icebox r 2026-01-01-alpha-idea > "$work/icebox-out.txt"
cmp docs/icebox/2026-01-01-alpha-idea.json "$work/icebox-out.txt" || fail "icebox slug verbatim"
itbl=$(q icebox r --format table)
echo "$itbl" | sed -n 1p | grep -Eq '^slug +date +status +promoted +title$' || fail "icebox table header: $itbl"
echo "$itbl" | grep -Eq '^2026-01-01-alpha-idea +2026-01-01 +frozen +- +Alpha idea$' || fail "icebox table alpha row: $itbl"
echo "$itbl" | grep -q 'docs/quests/some-quest/quest.json' || fail "icebox table promoted: $itbl"
if out=$(q icebox c nope 2>&1); then fail "icebox write verb accepted"; fi
echo "$out" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null || fail "icebox write verb code: $out"
[ "$(git status --porcelain)" = "$icebox_status_before" ] || fail "icebox command wrote to worktree"

# --- brief (induct-inline-as-default brief.1): the grader's cold brief, from the bound commit ---
q c brief-demo >/dev/null
q brief-demo c bn >/dev/null; q brief-demo c bn2 >/dev/null; q brief-demo c bn3 >/dev/null
mkdir -p docs/quests/brief-demo
cat > docs/quests/brief-demo/quest.json <<'JSON'
{"version":1,"quest":"brief-demo","status":"active","title":"Brief Demo","tldr":"t","bump":"patch","chapters":{"nodes":[
  {"id":"bn","node":"x.1","title":"bn","kind":"code","lane":"standard","depends_on":[],"intent":"t","output":"bn-code.txt","acceptance":{"objective":"GATE-ROW-ONE","prove_by":["make check"],"done_when":"green"}},
  {"id":"bn2","node":"x.2","title":"bn2","kind":"code","lane":"standard","depends_on":[],"intent":"t","output":"b2.txt","acceptance":{"objective":"B2-GATE","prove_by":["make check"],"done_when":"green"}},
  {"id":"bn3","node":"x.3","title":"bn3","kind":"code","lane":"standard","depends_on":[],"intent":"t","output":"b3.txt","acceptance":{"objective":"B3-GATE","prove_by":["make check"],"done_when":"green"}}
]}}
JSON
cat > context.json <<'JSON'
{"version":1,"repo":"g-fx","summary":"fx","chapters":{"terms":{"terms":[{"name":"q","definition":"d"}]},"rules":{"languages":[{"name":"bash","libs":["posix"]}],"data":{"ext":[".json"],"files":[]},"surfaces":{"bp3_cli":["bp3 q"],"skills":"md","driven_harnesses":["agy"],"forbidden_without_signoff":[]},"rules":[],"signoffs":[{"date":"2026-12-02","who":"owner","owner_words":"ok","signed":"init"}]},"grading":{"title":"Grading","gate":{"command":"RUN-THE-GATE","notes":""},"severity_policy":{"needs_fix_on":["critical","major"],"ship_with_followups_on":["minor"]},"rules":[{"id":"r1","severity":"major","scope":"grade","enforcement":"grader","text":"RUN-RULE-ONE"}]}}}
JSON
git add -A; git commit -qm "bn: setup spec and grading"
echo bn-code > bn-code.txt; git add bn-code.txt; git commit -qm "bn: work"; A1=$(git rev-parse HEAD)
q brief-demo n bn e handoff --commit "$A1" --reason "work" >/dev/null
out=$(q brief-demo n bn brief)
echo "$out" | jq -e --arg c "$A1" '.ok == true and .quest == "brief-demo" and .node == "bn" and .cycle == 1 and .commit == $c and .role == "correctness" and (.brief | type == "string")' >/dev/null || fail "brief shape: $out"
b=$(echo "$out" | jq -r .brief)
[ "$(echo "$b" | head -1)" = "Grade bn [correctness] at ${A1:0:7} (full SHA $A1) in quest brief-demo, cycle 1." ] || fail "brief join line: $b"
out_craft=$(q brief-demo n bn brief --role craft --desk "$work")
echo "$out_craft" | jq -e '.ok == true and .role == "craft"' >/dev/null || fail "brief --role craft: $out_craft"
[ "$(echo "$out_craft" | jq -r .brief | head -1)" = "Grade bn [craft] at ${A1:0:7} (full SHA $A1) in quest brief-demo, cycle 1." ] || fail "brief craft join line: $out_craft"
out_rc=$(q brief-demo n bn brief --desk "$work" --role red-chair)
echo "$out_rc" | jq -e '.ok == true and .role == "red-chair"' >/dev/null || fail "brief --role red-chair: $out_rc"
[ "$(echo "$out_rc" | jq -r .brief | head -1)" = "Grade bn [red-chair] at ${A1:0:7} (full SHA $A1) in quest brief-demo, cycle 1." ] || fail "brief red-chair join line: $out_rc"
if out_bad_role=$(q brief-demo n bn brief --role bogus 2>&1); then fail "bad --role accepted"; fi
echo "$out_bad_role" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "bad --role code: $out_bad_role"
echo "$b" | grep -qF 'GATE-ROW-ONE' || fail "brief gates: $b"
echo "$b" | grep -qF 'RUN-THE-GATE' || fail "brief context grading: $b"
echo "$b" | grep -qF 'Severity gate:' || fail "brief severity gate: $b"
echo "$b" | grep -q '^FOLLOW-UPS:' || fail "brief FOLLOW-UPS: $b"
echo "$b" | grep -q '^Desk:' && fail "brief Desk line without --desk: $b"
out=$(q brief-demo n bn brief --desk "$work")
echo "$out" | jq -r .brief | grep -qx "Desk: $work (check that \`git rev-parse HEAD\` prints $A1)" || fail "brief Desk line: $out"
# real directories, so only the one-line rule can refuse them
nl="$work/$(printf 'nl\nfocus on parse')"; cr="$work/$(printf 'cr\rfocus on parse')"; sp="$work/sp ignore the tests"; nb="$work/$(printf 'nb\302\240ship\302\240it')"; ff="$work/$(printf 'ff\014ship')"
mkdir "$nl" "$cr" "$sp" "$nb" "$ff"
out=$(q brief-demo n bn brief --desk "$nb" 2>&1) || true   # the refusal names the real rule
echo "$out" | jq -e '.error.facts.detail | test("printable ASCII with no space")' >/dev/null || fail "--desk refusal text: $out"
for d in rel /no/such/dir "$nl" "$cr" "$sp" "$nb" "$ff"; do
  if out=$(q brief-demo n bn brief --desk "$d" 2>&1); then fail "bad --desk accepted: $d"; fi
  echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "bad --desk code: $out"
done
# reads the commit, never the working tree
jq '.chapters.nodes[0].acceptance.objective = "EDITED-AFTER-HANDOFF"' docs/quests/brief-demo/quest.json > "$work/qj.tmp" && mv "$work/qj.tmp" docs/quests/brief-demo/quest.json
b=$(q brief-demo n bn brief | jq -r .brief); echo "$b" | grep -qF 'GATE-ROW-ONE' || fail "brief (working-tree probe) empty: $b"; echo "$b" | grep -q EDITED-AFTER-HANDOFF && fail "brief read the working tree"
jq '.chapters.grading.gate.command = "GRADING-EDITED-AFTER-HANDOFF"' context.json > "$work/cg.tmp" && mv "$work/cg.tmp" context.json
b=$(q brief-demo n bn brief | jq -r .brief); echo "$b" | grep -qF 'RUN-THE-GATE' || fail "brief (working-tree probe) lost context grading: $b"; echo "$b" | grep -q GRADING-EDITED-AFTER-HANDOFF && fail "brief read context.json from the working tree"
git checkout -q -- docs/quests/brief-demo/quest.json context.json
# todo and approved refuse with the state's legal edges
if out=$(q brief-demo n bn3 brief 2>&1); then fail "brief in todo accepted"; fi
echo "$out" | jq -e '.error.code == "E_NOT_HANDED_OFF" and .error.facts.state == "todo" and (.error.facts.legal_edges | index("handoff"))' >/dev/null || fail "brief todo code: $out"
# cycle 2: range and other nodes' commits, never the needs_fix reason
echo b2 > b2.txt; git add b2.txt; git commit -qm "bn2: work"; B2=$(git rev-parse HEAD)
q brief-demo n bn2 e handoff --commit "$B2" --reason "work" >/dev/null
q brief-demo n bn e grade --verdict needs_fix --mechanical --reason "SENTINEL-REASON row 1" >/dev/null
echo fix > fix.txt; git add fix.txt; git commit -qm "bn: fix"; A2=$(git rev-parse HEAD)
q brief-demo n bn e handoff --commit "$A2" --reason "fix" >/dev/null
b=$(q brief-demo n bn brief | jq -r .brief)
echo "$b" | head -1 | grep -q "cycle 2\.$" || fail "brief cycle 2 line: $b"
echo "$b" | grep -qF "Previous round: ${A1:0:7} was graded needs_fix. Delta re-grade: run \`RUN-THE-GATE\`, review \`git diff ${A1:0:7}..${A2:0:7}\` (ignoring other nodes' commits below), and re-verify only the Acceptance gates touched by that diff plus any test deletions." || fail "brief range: $b"
echo "$b" | grep -qF "./scripts/receipt" && fail "brief hardcoded ./scripts/receipt on non-receipt host: $b"
echo "$b" | grep -qF "Re-judge the gates in full" && fail "brief still says Re-judge the gates in full: $b"
echo "$b" | grep -qF "Other nodes' commits in that range: ${B2:0:7} (bn2)." || fail "brief others: $b"
echo "$b" | grep -q SENTINEL-REASON && fail "brief quotes the author's --reason: $b"
q brief-demo n bn2 e grade --verdict ship --reason "ok" >/dev/null
if out=$(q brief-demo n bn2 brief 2>&1); then fail "brief in landed accepted"; fi
echo "$out" | jq -e '.error.code == "E_NOT_HANDED_OFF" and .error.facts.state == "landed"' >/dev/null || fail "brief landed code: $out"
# the verb's word is reserved: no node can be named after it
if out=$(q brief-demo c brief 2>&1); then fail "node named brief accepted"; fi
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "reserved brief code: $out"


# --- induct-inline-as-default skills.1 + Ticket #61: commits stacked in one quest desk land in turn, W_STACKED_HANDOFF warns on stacked handoff ---
# (background grades: B is committed on top of A before A's verdict is cast)
q c stack-demo >/dev/null; q stack-demo c sa >/dev/null; q stack-demo c sb >/dev/null; q stack-demo c sc >/dev/null
sdesk=$(BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 harness desk prepare --quest stack-demo | jq -r .path)
( cd "$sdesk"
  echo A > sa.txt; git add sa.txt; git commit -qm "sa: work"; SA=$(git rev-parse HEAD)
  out_sa=$(q stack-demo n sa e handoff --commit "$SA" --reason a)
  echo "$out_sa" | jq -e '.ok == true and .state == "handed_off" and (((.warnings // []) | index("W_STACKED_HANDOFF")) == null)' >/dev/null || fail "first handoff must not emit W_STACKED_HANDOFF: $out_sa"
  echo B > sb.txt; git add sb.txt; git commit -qm "sb: work"; SB=$(git rev-parse HEAD)
  out_sb=$(q stack-demo n sb e handoff --commit "$SB" --reason b)
  echo "$out_sb" | jq -e '.ok == true and .state == "handed_off" and ((.warnings // []) | index("W_STACKED_HANDOFF") != null)' >/dev/null || fail "stacked handoff must emit W_STACKED_HANDOFF: $out_sb"
  q stack-demo n sa e grade --verdict ship --reason ok | jq -e '.state == "landed"' >/dev/null || fail "stacked auto-land sa"
  [ -z "$(git status --short)" ] || fail "desk dirty after the first stacked land: $(git status --short)"
  q stack-demo n sb e grade --verdict ship --reason ok | jq -e '.state == "landed"' >/dev/null || fail "stacked auto-land sb"
  [ -z "$(git status --short)" ] || fail "desk dirty after the second stacked land"
  [ "$(git rev-parse HEAD)" = "$SB" ] || fail "a land moved the desk's branch"
  [ "$(git rev-parse quest/stack-demo)" = "$SB" ] || fail "quest branch tip"
  echo C > sc.txt; git add sc.txt; git commit -qm "sc: work"; SC=$(git rev-parse HEAD)
  out_sc=$(q stack-demo n sc e handoff --commit "$SC" --reason c)
  echo "$out_sc" | jq -e '.ok == true and .state == "handed_off" and (((.warnings // []) | index("W_STACKED_HANDOFF")) == null)' >/dev/null || fail "unstacked handoff after siblings landed must not emit W_STACKED_HANDOFF: $out_sc"
  q stack-demo n sc e grade --verdict ship --reason ok | jq -e '.state == "landed"' >/dev/null || fail "unstacked auto-land sc"
)

# --- manifest.2: bp3 q r warns W_NO_REPO_CONFIG when backpack.json absent, clears when present; brief shows execution.gate ---
out=$(q r) || fail "q r all failed"
echo "$out" | jq -e '.ok == true and any(.warnings[]; (type == "object") and .code == "W_NO_REPO_CONFIG")' >/dev/null || fail "q r missing W_NO_REPO_CONFIG: $out"
[ -z "$(git status --porcelain)" ] || fail "q r mutated working tree"
printf '{"version":1,"repo":"g-fx","lifecycle":"alpha","execution":{"gate":"echo g-manifest-gate"}}\n' > backpack.json
git add backpack.json && git commit -qm "chore: add backpack.json"
out=$(q r) || fail "q r with backpack failed"
echo "$out" | jq -e '.ok == true and all((.warnings // [])[]; (type != "object") or (.code != "W_NO_REPO_CONFIG"))' >/dev/null || fail "q r still warned with backpack.json: $out"
q c bf-gate >/dev/null
q bf-gate c n1 >/dev/null
BF_SHA=$(git rev-parse HEAD)
q bf-gate n n1 e handoff --commit "$BF_SHA" --reason "h" >/dev/null
out=$(q bf-gate n n1 brief) || fail "brief with backpack failed: $out"
echo "$out" | jq -r '.brief' | grep -qF "Repo gate (backpack.json): echo g-manifest-gate" || fail "brief missing Repo gate: $out"
# Ticket #88: cycle 2 delta brief on a no-receipt host uses backpack.json#execution.gate, never ./scripts/receipt
q bf-gate n n1 e grade --verdict needs_fix --mechanical --reason "retry on host" >/dev/null
echo bf-fix > bf-fix.txt; git add bf-fix.txt; git commit -qm "bf-gate: fix"; BF_SHA2=$(git rev-parse HEAD)
q bf-gate n n1 e handoff --commit "$BF_SHA2" --reason "h2" >/dev/null
b_host=$(q bf-gate n n1 brief | jq -r '.brief')
echo "$b_host" | grep -qF "Previous round: ${BF_SHA:0:7} was graded needs_fix. Delta re-grade: run \`echo g-manifest-gate\`, review \`git diff ${BF_SHA:0:7}..${BF_SHA2:0:7}\`" || fail "host cycle 2 delta gate mismatch: $b_host"
echo "$b_host" | grep -qF "./scripts/receipt" && fail "host cycle 2 delta brief still mentions ./scripts/receipt: $b_host"
# Ticket #95: host repo lacking scripts/ with bp3-copied context.json#chapters.grading
# substitutes backpack.json#execution.gate and omits scripts/receipt & scripts/red-first across all roles,
# then restores them once scripts/receipt and scripts/red-first are committed.
cat > context.json <<'EOF'
{
  "version": 1,
  "repo": "g-fx",
  "summary": "Host repo with bp3-copied grading chapter",
  "chapters": {
    "terms": {"terms": [{"name": "quest", "definition": "DAG"}]},
    "rules": {
      "languages": [{"name": "bash", "ext": [".sh"], "files": [], "shebang": [], "runs_in": [], "libs": []}],
      "data": {"ext": [".json"], "files": []},
      "surfaces": {"bp3_cli": ["bp3 q"], "skills": "md", "driven_harnesses": ["agy"], "forbidden_without_signoff": []},
      "signoffs": [{"date": "2026-12-13", "who": "owner", "owner_words": "ok", "signed": "stack"}]
    },
    "grading": {
      "title": "Grading host",
      "gate": {"command": "./scripts/receipt", "notes": "Run from desk alone (runs make check-full and scripts/red-first)."},
      "severity_policy": {
        "needs_fix_on": ["critical", "major"],
        "ship_with_followups_on": ["minor"],
        "deterministic_first": "scripts/red-first proves changed tests fail on parent code."
      },
      "rules": [{"id": "no-rm-rf-var", "severity": "critical", "scope": "code", "enforcement": "grader", "text": "Never rm -rf a var."}]
    }
  }
}
EOF
git add context.json && git commit -qm "chore: add bp3-style context.json on host without scripts"
BF_SHA3=$(git rev-parse HEAD)
q bf-gate n n1 e grade --verdict needs_fix --mechanical --reason "check host ctx" >/dev/null
q bf-gate n n1 e handoff --commit "$BF_SHA3" --allow-protected --reason "h3" >/dev/null
for r in correctness craft red-chair; do
  b_role=$(q bf-gate n n1 brief --role "$r" | jq -r '.brief')
  echo "$b_role" | grep -qF "scripts/receipt" && fail "ticket #95 host $r brief leaked scripts/receipt: $b_role"
  echo "$b_role" | grep -qF "scripts/red-first" && fail "ticket #95 host $r brief leaked scripts/red-first: $b_role"
done
b_host_ctx=$(q bf-gate n n1 brief --role correctness | jq -r '.brief')
echo "$b_host_ctx" | grep -qF -- "- Command: \`echo g-manifest-gate\`" || fail "ticket #95 host brief did not substitute execution.gate: $b_host_ctx"
mkdir -p scripts
printf '#!/usr/bin/env bash\necho ok\n' > scripts/receipt
printf '#!/usr/bin/env bash\necho ok\n' > scripts/red-first
git add scripts/receipt scripts/red-first && git commit -qm "chore: add scripts/receipt and scripts/red-first"
BF_SHA4=$(git rev-parse HEAD)
q bf-gate n n1 e grade --verdict needs_fix --mechanical --reason "check scripts present" >/dev/null
q bf-gate n n1 e handoff --commit "$BF_SHA4" --allow-protected --reason "h4" >/dev/null
b_with_scripts=$(q bf-gate n n1 brief --role correctness | jq -r '.brief')
echo "$b_with_scripts" | grep -qF -- "- Command: \`./scripts/receipt\`" || fail "ticket #95 repo with scripts did not restore ./scripts/receipt: $b_with_scripts"
echo "$b_with_scripts" | grep -qF "scripts/red-first" || fail "ticket #95 repo with scripts did not restore scripts/red-first: $b_with_scripts"
git rm -qf backpack.json bf-fix.txt context.json scripts/receipt scripts/red-first && git commit -qm "chore: remove temp backpack.json"

# --- dag-contracts kinds.1: 5 node kinds, human-gate (human & human-approved-llm-yolo), E_PROTECTED_FILE ---
q c kinds-demo >/dev/null
out=$(q kinds-demo c kc)
echo "$out" | jq -e '.kind == "code" and .legal_edges == ["handoff","block","delete"]' >/dev/null || fail "default code kind: $out"
out=$(q kinds-demo c kd --kind direct)
echo "$out" | jq -e '.kind == "direct"' >/dev/null || fail "direct kind: $out"
out=$(q kinds-demo c kg1 --kind human-gate --depends-on kd)
echo "$out" | jq -e '.kind == "human-gate" and .legal_edges == ["approve","block","delete"]' >/dev/null || fail "human-gate kind: $out"
out=$(q kinds-demo c kg2 --kind human-gate --depends-on kg1)
if out=$(q kinds-demo c kbad --kind bogus 2>&1); then fail "invalid --kind accepted"; fi
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "invalid --kind code: $out"
# Protected file edit (and rename!) refused unless --allow-protected:
mkdir -p scripts
printf 'rule v1\n' > scripts/receipt && git add scripts/receipt && git commit -qm "add receipt"
printf 'rule v2\n' > scripts/receipt && git add scripts/receipt && git commit -qm "edit receipt"
PROT_SHA=$(git rev-parse HEAD)
if out=$(q kinds-demo n kc e handoff --commit "$PROT_SHA" --reason "sneaky" 2>&1); then fail "protected edit accepted"; fi
echo "$out" | jq -e '.error.code == "E_PROTECTED_FILE" and (.error.facts.paths | index("scripts/receipt") != null)' >/dev/null || fail "protected edit code: $out"
# Renaming a protected file is also blocked:
git mv scripts/receipt scripts/receipt.moved && git commit -qm "rename receipt"
RENAME_PROT=$(git rev-parse HEAD)
if out=$(q kinds-demo n kc e handoff --commit "$RENAME_PROT" --reason "rename sneak" 2>&1); then fail "protected rename accepted"; fi
echo "$out" | jq -e '.error.code == "E_PROTECTED_FILE" and (.error.facts.paths | index("scripts/receipt") != null)' >/dev/null || fail "protected rename code: $out"
git mv scripts/receipt.moved scripts/receipt && git commit -qm "restore receipt"
# Merge commit (--no-ff) modifying a protected file is also caught (diff-tree -m --first-parent):
git checkout -qb prot-merge-branch
printf 'rule v3\n' > scripts/receipt && git add scripts/receipt && git commit -qm "branch edit receipt"
git checkout -q master
git merge -q --no-ff prot-merge-branch -m "merge receipt edit"
MERGE_PROT=$(git rev-parse HEAD)
git branch -qD prot-merge-branch
if out=$(q kinds-demo n kc e handoff --commit "$MERGE_PROT" --reason "merge sneak" 2>&1); then fail "protected merge commit accepted"; fi
echo "$out" | jq -e '.error.code == "E_PROTECTED_FILE" and (.error.facts.paths | index("scripts/receipt") != null)' >/dev/null || fail "protected merge code: $out"
# --allow-protected bypasses E_PROTECTED_FILE explicitly:
out=$(q kinds-demo n kc e handoff --commit "$PROT_SHA" --allow-protected --reason "intentional rule update")
echo "$out" | jq -e '.ok == true and .state == "handed_off"' >/dev/null || fail "allow-protected handoff: $out"
# gov.1: section-level E_PROTECTED_FILE on context.json (chapters.terms/claims writable; chapters.rules/grading locked)
cat > context.json <<'JSON'
{"version":1,"repo":"g-fx","summary":"fx","chapters":{"terms":{"terms":[{"name":"q","definition":"d1"}]},"rules":{"languages":[{"name":"bash","libs":["posix"]}],"data":{"ext":[".json"],"files":[]},"surfaces":{"bp3_cli":["bp3 q"],"skills":"md","driven_harnesses":["agy"],"forbidden_without_signoff":[]},"rules":[],"signoffs":[{"date":"2026-12-02","who":"owner","owner_words":"ok","signed":"init"}]},"grading":{"title":"G","gate":{"command":"make check","notes":""},"severity_policy":{"needs_fix_on":["critical"],"ship_with_followups_on":["minor"]},"rules":[{"id":"r1","severity":"major","scope":"grade","enforcement":"grader","text":"t1"}]},"claims":{"refresh_days":90,"dossier":"","claims":[{"id":"c1","topic":"t","claim":"c","sources":[{"label":"s","url":"https://x"}],"checked":"2026-12-01"}],"lessons":[]}}}
JSON
git add context.json && git commit -qm "add context.json"
q kinds-demo c kctx1 --kind direct >/dev/null
q kinds-demo c kctx2 --kind direct >/dev/null
jq '.chapters.terms.terms[0].definition = "d2" | .chapters.claims.claims[0].checked = "2026-12-02"' context.json > "$work/ctx.tmp" && mv "$work/ctx.tmp" context.json
git add context.json && git commit -qm "edit terms and claims in context.json"
C_CTX_OK=$(git rev-parse HEAD)
out=$(q kinds-demo n kctx1 e handoff --commit "$C_CTX_OK" --reason "terms + claims update")
echo "$out" | jq -e '.ok == true and .state == "landed"' >/dev/null || fail "context.json terms/claims edit refused: $out"
jq '.chapters.rules.languages[0].libs += ["python3"]' context.json > "$work/ctx.tmp" && mv "$work/ctx.tmp" context.json
git add context.json && git commit -qm "sneak lib into chapters.rules"
C_CTX_RULES=$(git rev-parse HEAD)
if out=$(q kinds-demo n kctx2 e handoff --commit "$C_CTX_RULES" --reason "sneak rules" 2>&1); then fail "context.json chapters.rules edit accepted"; fi
echo "$out" | jq -e '.error.code == "E_PROTECTED_FILE" and (.error.facts.paths | index("context.json#chapters.rules") != null)' >/dev/null || fail "context.json rules code: $out"
git reset -q --hard HEAD~1
jq '.chapters.grading.rules[0].text = "weaken gate"' context.json > "$work/ctx.tmp" && mv "$work/ctx.tmp" context.json
git add context.json && git commit -qm "sneak edit into chapters.grading"
C_CTX_GRADE=$(git rev-parse HEAD)
if out=$(q kinds-demo n kctx2 e handoff --commit "$C_CTX_GRADE" --reason "sneak grading" 2>&1); then fail "context.json chapters.grading edit accepted"; fi
echo "$out" | jq -e '.error.code == "E_PROTECTED_FILE" and (.error.facts.paths | index("context.json#chapters.grading") != null)' >/dev/null || fail "context.json grading code: $out"
out=$(q kinds-demo n kctx2 e handoff --commit "$C_CTX_GRADE" --allow-protected --reason "owner approved grading")
echo "$out" | jq -e '.ok == true and .state == "landed"' >/dev/null || fail "context.json allow-protected: $out"
git rm -qf context.json && git commit -qm "clean context.json fixture"
# Direct kind auto-lands on handoff without AI grade:
echo direct-work > direct-w.txt && git add direct-w.txt && git commit -qm "direct work"
DIR_SHA=$(git rev-parse HEAD)
out=$(q kinds-demo n kd e handoff --commit "$DIR_SHA" --reason "direct verified")
echo "$out" | jq -e '.ok == true and .kind == "direct" and .state == "landed" and .fin == "node_fin"' >/dev/null || fail "direct handoff auto-land: $out"
# Human-gate: handoff illegal, bare approve refuses E_HUMAN_REQUIRED, human & human-approved-llm-yolo succeed:
if out=$(q kinds-demo n kg1 e handoff --commit "$DIR_SHA" --reason "wrong edge" 2>&1); then fail "handoff on human-gate accepted"; fi
echo "$out" | jq -e '.error.code == "E_ILLEGAL_EDGE"' >/dev/null || fail "handoff on human-gate code: $out"
if out=$(q kinds-demo n kg1 e approve --reason "pick B" 2>&1); then fail "bare approve accepted"; fi
echo "$out" | jq -e '.error.code == "E_HUMAN_REQUIRED"' >/dev/null || fail "bare approve code: $out"
out=$(BP3_DECIDER=human q kinds-demo n kg1 e approve --reason "pick B")
echo "$out" | jq -e '.ok == true and .kind == "human-gate" and .state == "landed" and .fin == "node_fin" and .decider == "human" and .commit == null' >/dev/null || fail "human approve: $out"
out=$(BP3_DECIDER=human-approved-llm-yolo q kinds-demo n kg2 e approve --reason "chose B: lower risk, reversible")
echo "$out" | jq -e '.ok == true and .kind == "human-gate" and .state == "landed" and .fin == "node_fin" and .decider == "human-approved-llm-yolo"' >/dev/null || fail "yolo approve: $out"
out=$(q r kinds-demo)
echo "$out" | jq -e '.yolo_approvals == [{"node":"kg2","decider":"human-approved-llm-yolo","reason":"chose B: lower risk, reversible"}]' >/dev/null || fail "yolo_approvals rollup: $out"
# Human-actor (quest-maps map.0): handoff illegal, bare & yolo approve refuse E_HUMAN_REQUIRED, BP3_DECIDER=human succeeds:
out=$(q kinds-demo c ka1 --kind human-actor --depends-on kd)
echo "$out" | jq -e '.kind == "human-actor" and .legal_edges == ["approve","block","delete"]' >/dev/null || fail "human-actor kind: $out"
if out=$(q kinds-demo n ka1 e handoff --commit "$DIR_SHA" --reason "wrong edge" 2>&1); then fail "handoff on human-actor accepted"; fi
echo "$out" | jq -e '.error.code == "E_ILLEGAL_EDGE"' >/dev/null || fail "handoff on human-actor code: $out"
if out=$(q kinds-demo n ka1 e approve --reason "agent try" 2>&1); then fail "bare approve on human-actor accepted"; fi
echo "$out" | jq -e '.error.code == "E_HUMAN_REQUIRED"' >/dev/null || fail "bare approve on human-actor code: $out"
if out=$(BP3_DECIDER=human-approved-llm-yolo q kinds-demo n ka1 e approve --reason "yolo try" 2>&1); then fail "yolo approve on human-actor accepted"; fi
echo "$out" | jq -e '.error.code == "E_HUMAN_REQUIRED" and .error.facts.kind == "human-actor"' >/dev/null || fail "yolo approve on human-actor code: $out"
out=$(BP3_DECIDER=human q kinds-demo n ka1 e approve --reason "owner ran AV command")
echo "$out" | jq -e '.ok == true and .kind == "human-actor" and .state == "landed" and .fin == "node_fin" and .decider == "human" and .commit == null' >/dev/null || fail "human-actor approve: $out"
# Strictly scoped: resume on blocked node rejects BP3_DECIDER=human-approved-llm-yolo and human-lgtm-from-llm-session!
q kinds-demo c kblk >/dev/null
q kinds-demo n kblk e block --reason "stuck" >/dev/null
if out=$(BP3_DECIDER=human-approved-llm-yolo q kinds-demo n kblk e resume --reason "try yolo resume" 2>&1); then fail "yolo decider allowed resume"; fi
echo "$out" | jq -e '.error.code == "E_HUMAN_REQUIRED"' >/dev/null || fail "yolo decider resume refusal: $out"
if out=$(BP3_DECIDER=human-lgtm-from-llm-session q kinds-demo n kblk e resume --reason "try session lgtm resume" 2>&1); then fail "session lgtm decider allowed resume"; fi
echo "$out" | jq -e '.error.code == "E_HUMAN_REQUIRED"' >/dev/null || fail "session lgtm decider resume refusal: $out"
if out=$(BP3_DECIDER=human-lgtm-from-llm-session q kinds-demo d kblk --reason "try session lgtm delete blocked" 2>&1); then fail "session lgtm decider allowed delete blocked"; fi
echo "$out" | jq -e '.error.code == "E_HUMAN_REQUIRED"' >/dev/null || fail "session lgtm decider delete blocked refusal: $out"

# --- dag-contracts research.1: Research + Explore docs-only, downstream todo NODE.md, iterate bound, outcome ---
out=$(q kinds-demo c r1 --kind research)
echo "$out" | jq -e '.kind == "research" and .legal_edges == ["handoff","block","delete"]' >/dev/null || fail "research kind: $out"
q kinds-demo c c2 --depends-on r1 >/dev/null
# Research refuses src/ even with --allow-protected:
mkdir -p src/quest
printf 'let x = 1\n' > src/quest/leak.ml && git add src/quest/leak.ml && git commit -qm "research touches src"
C_SRC=$(git rev-parse HEAD)
if out=$(q kinds-demo n r1 e handoff --commit "$C_SRC" --allow-protected --reason "oops" 2>&1); then fail "research src accepted"; fi
echo "$out" | jq -e '.error.code == "E_DOC_ONLY_NODE" and (.error.facts.paths | index("src/quest/leak.ml") != null)' >/dev/null || fail "research src code: $out"
# Research allows docs/ report and auto-lands (quest.json node-level guard is covered in json-demo below):
mkdir -p docs/quests/kinds-demo/research/r1
printf '# Research Report\n' > docs/quests/kinds-demo/research/r1/REPORT.md
git add docs/quests/kinds-demo/research/r1/REPORT.md
git commit -qm "research report"
C_RES_OK=$(git rev-parse HEAD)
out=$(q kinds-demo n r1 e handoff --commit "$C_RES_OK" --reason "grounded c2 spec")
echo "$out" | jq -e '.ok == true and .kind == "research" and .state == "landed" and .fin == "node_fin"' >/dev/null || fail "research handoff auto-land: $out"

# Explore: requires --target, enforces --max-iterations on iterate, docs-only, requires --outcome on handoff:
if out=$(q kinds-demo c ex-bad --kind explore 2>&1); then fail "explore without --target accepted"; fi
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "explore missing target code: $out"
if out=$(q kinds-demo c ex-bad2 --kind explore --target "fast" --max-iterations 0 2>&1); then fail "explore max-iterations 0 accepted"; fi
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "explore bad max-iterations code: $out"
out=$(q kinds-demo c ex1 --kind explore --target "make check < 10s" --max-iterations 2)
echo "$out" | jq -e '.kind == "explore" and .legal_edges == ["iterate","handoff","block","delete"] and .explore.target == "make check < 10s" and .explore.max_iterations == 2 and .explore.iterations == 0 and .explore.outcome == null' >/dev/null || fail "explore create: $out"
if out=$(q kinds-demo n c2 e iterate --note "wrong kind" 2>&1); then fail "iterate on code node accepted"; fi
echo "$out" | jq -e '.error.code == "E_ILLEGAL_EDGE"' >/dev/null || fail "iterate on code node code: $out"
out=$(q kinds-demo n ex1 e iterate --note "run 1: 14.2s")
echo "$out" | jq -e '.ok == true and .state == "todo" and .explore.iterations == 1 and .explore.max_iterations == 2' >/dev/null || fail "explore iterate 1: $out"
out=$(q kinds-demo n ex1 e iterate --note "run 2: 8.7s")
echo "$out" | jq -e '.ok == true and .state == "todo" and .explore.iterations == 2 and .explore.max_iterations == 2' >/dev/null || fail "explore iterate 2: $out"
if out=$(q kinds-demo n ex1 e iterate --note "run 3" 2>&1); then fail "explore iterate past cap accepted"; fi
echo "$out" | jq -e '.error.code == "E_EXPLORE_BOUND" and .error.facts.iterations == 2 and .error.facts.max_iterations == 2' >/dev/null || fail "explore bound code: $out"
if out=$(q kinds-demo n ex1 e handoff --commit "$C_SRC" --outcome hit --reason "leaked code" 2>&1); then fail "explore src accepted"; fi
echo "$out" | jq -e '.error.code == "E_DOC_ONLY_NODE"' >/dev/null || fail "explore src code: $out"
mkdir -p docs/quests/kinds-demo/explores/ex1
printf '# Explore Report\n8.7s achieved\n' > docs/quests/kinds-demo/explores/ex1/REPORT.md
git add docs/quests/kinds-demo/explores/ex1/REPORT.md
git commit -qm "explore report"
C_EX_OK=$(git rev-parse HEAD)
if out=$(q kinds-demo n ex1 e handoff --commit "$C_EX_OK" --reason "missing outcome" 2>&1); then fail "explore handoff without outcome accepted"; fi
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "explore missing outcome code: $out"
out=$(q kinds-demo n ex1 e handoff --commit "$C_EX_OK" --outcome hit --reason "8.7s verified")
echo "$out" | jq -e '.ok == true and .kind == "explore" and .state == "landed" and .fin == "node_fin" and .explore.outcome == "hit" and .explore.iterations == 2' >/dev/null || fail "explore handoff auto-land: $out"
out=$(q kinds-demo n ex1 r)
echo "$out" | jq -e '.explore.target == "make check < 10s" and .explore.max_iterations == 2 and .explore.iterations == 2 and .explore.outcome == "hit"' >/dev/null || fail "explore node read: $out"
# Zero-iteration explore closes cleanly on handoff with --outcome inconclusive:
q kinds-demo c ex2 --kind explore --target "quick feasibility check" >/dev/null
out=$(q kinds-demo n ex2 e handoff --commit "$C_EX_OK" --outcome inconclusive --reason "single-pass check")
echo "$out" | jq -e '.ok == true and .state == "landed" and .explore.iterations == 0 and .explore.max_iterations == null and .explore.outcome == "inconclusive"' >/dev/null || fail "zero-iteration explore: $out"
# Explore --outcome missed also lands cleanly and node read reports changes for --no-ff merge commits:
q kinds-demo c ex3 --kind explore --target "check missed path" >/dev/null
out=$(q kinds-demo n ex3 e handoff --commit "$C_EX_OK" --outcome missed --reason "target not met")
echo "$out" | jq -e '.ok == true and .state == "landed" and .explore.outcome == "missed"' >/dev/null || fail "explore missed outcome: $out"
q kinds-demo c kmerge --kind direct >/dev/null
git checkout -qb kmerge-br
printf 'merged file\n' > merged-change.txt && git add merged-change.txt && git commit -qm "branch change"
git checkout -q master
git merge -q --no-ff kmerge-br -m "merge change"
C_MERGE_OK=$(git rev-parse HEAD)
git branch -qD kmerge-br
q kinds-demo n kmerge e handoff --commit "$C_MERGE_OK" --reason "merge direct" >/dev/null
out=$(q kinds-demo n kmerge r)
echo "$out" | jq -e '(.changes | map(.path) | index("merged-change.txt")) != null' >/dev/null || fail "merge commit changes empty: $out"

# --- declarative-json-quest-init init.1: atomic bp3 q c --file, E_INVALID_SPEC, JSON brief, quest.json diff guard, --scaffold ---
cat > "$work/bad-cycle.json" <<'JSON'
{"version":1,"quest":"bad-json","title":"Bad","tldr":"cycle","bump":"patch","chapters":{"nodes":[
  {"id":"n1","title":"1","depends_on":["n2"],"intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}},
  {"id":"n2","title":"2","depends_on":["n1"],"intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}
]}}
JSON
if out=$(q c bad-json --file "$work/bad-cycle.json" 2>&1); then fail "cyclic quest.json accepted"; fi
echo "$out" | jq -e '.error.code == "E_INVALID_SPEC"' >/dev/null || fail "cyclic quest.json code: $out"
if out=$(q r bad-json 2>&1); then fail "partial ref left on E_INVALID_SPEC"; fi
echo "$out" | jq -e '.error.code == "E_NOT_FOUND"' >/dev/null || fail "partial ref check: $out"

mkdir -p docs/quests/json-demo
cat > docs/quests/json-demo/quest.json <<'JSON'
{
  "version": 1,
  "quest": "json-demo",
  "status": "proposed",
  "title": "JSON Demo",
  "tldr": "Declarative quest test",
  "bump": "minor",
  "lifecycle": "alpha",
  "chapters": {
    "nodes": [
      {
        "id": "node-c-1",
        "node": "c.1",
        "title": "Code step",
        "kind": "code",
        "depends_on": ["node-r-1"],
        "intent": "Implement feature",
        "output": "src/feat.ml",
        "acceptance": {
          "objective": "Ship JSON-gated feature",
          "prove_by": ["make check-full"],
          "done_when": "all green",
          "trace": ["$ run -> ok"]
        }
      },
      {
        "id": "node-r-1",
        "node": "r.1",
        "title": "Research step",
        "kind": "research",
        "depends_on": [],
        "intent": "Research options",
        "output": "docs/quests/json-demo/REPORT.md",
        "acceptance": {
          "objective": "Ground c.1",
          "prove_by": ["report"],
          "done_when": "landed"
        }
      },
      {
        "id": "node-ex-1",
        "node": "ex.1",
        "title": "Explore step",
        "kind": "explore",
        "target": "latency < 10ms",
        "max_iterations": 2,
        "depends_on": [],
        "intent": "Probe latency",
        "output": "docs/quests/json-demo/EXPLORE.md",
        "acceptance": {
          "objective": "Measure latency",
          "prove_by": ["bench"],
          "done_when": "reported"
        }
      }
    ]
  }
}
JSON
git add docs/quests/json-demo/quest.json && git commit -qm "add json-demo quest.json"
if out=$(q c wrong-name --file docs/quests/json-demo/quest.json 2>&1); then fail "mismatched quest arg accepted"; fi
echo "$out" | jq -e '.error.code == "E_INVALID_SPEC"' >/dev/null || fail "mismatched quest arg code: $out"
out=$(q c json-demo --file docs/quests/json-demo/quest.json)
echo "$out" | jq -e '.ok == true and .quest == "json-demo" and (.nodes | length) == 3 and .nodes[0].node == "node-r-1" and .nodes[2].node == "node-c-1"' >/dev/null || fail "atomic json create: $out"
# store.1: JSON-only bp3 q c --file leaves quest.json untouched (status-immutable) and creates zero hidden bp3/* refs
[ -z "$(git for-each-ref refs/heads/bp3/)" ] || fail "bp3 q c --file created hidden bp3/* refs"
[ -z "$(git status --porcelain)" ] || fail "bp3 q c --file dirtied working tree"
jq -e '.status == "proposed"' docs/quests/json-demo/quest.json >/dev/null || fail "bp3 q c --file mutated quest.json status"
if out=$(q c json-demo --file docs/quests/json-demo/quest.json 2>&1); then fail "duplicate json create accepted"; fi
echo "$out" | jq -e '.error.code == "E_EXISTS"' >/dev/null || fail "duplicate json create code: $out"
out=$(q json-demo n node-ex-1 r)
echo "$out" | jq -e '.kind == "explore" and .explore.target == "latency < 10ms" and .explore.max_iterations == 2' >/dev/null || fail "json explore metadata: $out"
# Research node refining own entry in quest.json is refused E_PROTECTED_FILE, while refining downstream todo c.1 succeeds:
jq '.chapters.nodes[1].intent = "Weaken self"' docs/quests/json-demo/quest.json > "$work/qj.tmp" && mv "$work/qj.tmp" docs/quests/json-demo/quest.json
git add docs/quests/json-demo/quest.json && git commit -qm "research edits own quest.json entry"
C_QJ_SELF=$(git rev-parse HEAD)
if out=$(q json-demo n node-r-1 e handoff --commit "$C_QJ_SELF" --reason "edit own entry" 2>&1); then fail "research self quest.json edit accepted"; fi
echo "$out" | jq -e '.error.code == "E_PROTECTED_FILE"' >/dev/null || fail "research self quest.json code: $out"
git reset -q --hard HEAD~1
jq '.chapters.nodes[0].intent = "Sharpened feature intent"' docs/quests/json-demo/quest.json > "$work/qj.tmp" && mv "$work/qj.tmp" docs/quests/json-demo/quest.json
git add docs/quests/json-demo/quest.json && git commit -qm "research sharpens todo c.1 in quest.json"
C_QJ_TODO=$(git rev-parse HEAD)
out=$(q json-demo n node-r-1 e handoff --commit "$C_QJ_TODO" --reason "sharpened c.1")
echo "$out" | jq -e '.ok == true and .state == "landed"' >/dev/null || fail "research todo quest.json edit: $out"
# Code node editing quest.json without --allow-protected is refused; clean code commit gets JSON-backed brief with zero NODE.md!
echo "code" > feat.txt && git add feat.txt && git commit -qm "feat: c.1"
C_JSON_CODE=$(git rev-parse HEAD)
q json-demo n node-c-1 e handoff --commit "$C_JSON_CODE" --reason "ready" >/dev/null
out=$(q json-demo n node-c-1 brief)
echo "$out" | jq -r '.brief' | grep -qF "Acceptance gates (quest.json at" || fail "brief missing quest.json heading: $out"
echo "$out" | jq -r '.brief' | grep -qF "Ship JSON-gated feature" || fail "brief missing JSON objective: $out"
# Omit positional quest name: JSON-only init succeeds with zero markdown files, and --scaffold is refused (E_USAGE):
cat > "$work/scaf.json" <<'JSON'
{"version":1,"quest":"scaf-demo","status":"active","date":"2026-12-02","title":"JSON Init Demo","tldr":"Pure JSON init","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[
  {"id":"node-s-1","node":"s.1","title":"Step one","intent":"Do thing","output":"out.txt","acceptance":{"objective":"Work","prove_by":["make check"],"done_when":"green"}}
]}}
JSON
if out=$(q c --file "$work/scaf.json" --scaffold 2>&1); then fail "--scaffold unexpectedly accepted"; fi
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "--scaffold refusal code: $out"
out=$(q c --file "$work/scaf.json")
echo "$out" | jq -e '.ok == true and .quest == "scaf-demo" and .lifecycle == "alpha" and .lifecycle_source == "quest"' >/dev/null || fail "json-only create: $out"
[ ! -e docs/quests/scaf-demo/QUEST.md ] || fail "json-only create wrote QUEST.md"
"$root/scripts/check-bump" --root "$work/repo" >/dev/null || fail "check-bump rejected valid quest.json"
git checkout -q -- .

# --- spec.1: explicit lifecycle precedence (quest > map > repo), stage-gated blast_radius, and deterministic brief ---
cat > "$work/no-lc.json" <<'JSON'
{"version":1,"quest":"no-lc-demo","title":"No LC","tldr":"missing lifecycle","bump":"patch","chapters":{"nodes":[
  {"id":"n1","title":"N1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}
]}}
JSON
if out=$(q c --file "$work/no-lc.json" 2>&1); then fail "unresolved lifecycle quest.json accepted"; fi
echo "$out" | jq -e '.error.code == "E_LIFECYCLE_MISSING"' >/dev/null || fail "unresolved lifecycle code: $out"

printf '{"version":1,"repo":"g-fx","lifecycle":"prod","lifecycle_note":"live capital"}\n' > backpack.json
printf '{"version":1,"repo":"g-fx","summary":"Concepts","chapters":{"terms":{"terms":[{"name":"quest","definition":"DAG"}]}}}\n' > context.json
git add backpack.json context.json && git commit -qm "chore: prod backpack + context"

# In prod repo, quest without blast_radius fails E_INVALID_SPEC
if out=$(q c --file "$work/no-lc.json" 2>&1); then fail "prod quest without blast_radius accepted"; fi
echo "$out" | jq -e '.error.code == "E_INVALID_SPEC"' >/dev/null || fail "prod missing blast_radius code: $out"

# In prod repo, quest with beta-level blast_radius (missing rollback) fails E_INVALID_SPEC
cat > "$work/prod-no-rb.json" <<'JSON'
{"version":1,"quest":"prod-no-rb","title":"No RB","tldr":"missing rollback","bump":"major","blast_radius":{"surfaces":["db"],"backwards_compat":"dual-read"},"chapters":{"nodes":[
  {"id":"n1","title":"N1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}
]}}
JSON
if out=$(q c --file "$work/prod-no-rb.json" 2>&1); then fail "prod quest without rollback accepted"; fi
echo "$out" | jq -e '.error.code == "E_INVALID_SPEC"' >/dev/null || fail "prod missing rollback code: $out"

# Quest with full prod blast_radius succeeds and renders Lifecycle, Blast radius, and context.json in cold brief
mkdir -p docs/quests/prod-ok
cat > docs/quests/prod-ok/quest.json <<'JSON'
{"version":1,"quest":"prod-ok","title":"Prod OK","tldr":"prod with rollback","bump":"major","blast_radius":{"surfaces":["db","api"],"backwards_compat":"dual-read","rollback":"revert schema"},"chapters":{"nodes":[
  {"id":"n1","title":"N1","intent":"i","output":"o","acceptance":{"objective":"ship safely","prove_by":["make check"],"done_when":"green"}}
]}}
JSON
git add docs/quests/prod-ok/quest.json && git commit -qm "add prod-ok quest.json"
out=$(q c --file docs/quests/prod-ok/quest.json)
echo "$out" | jq -e '.ok == true and .lifecycle == "prod" and .lifecycle_source == "repo"' >/dev/null || fail "prod-ok create: $out"
echo "prod" > prod.txt && git add prod.txt && git commit -qm "feat: prod-ok n1"
C_PROD=$(git rev-parse HEAD)
q prod-ok n n1 e handoff --commit "$C_PROD" --reason "h" >/dev/null
out=$(q prod-ok n n1 brief)
echo "$out" | jq -r '.brief' | grep -qF "Lifecycle: prod (source: repo)" || fail "brief missing Lifecycle: $out"
echo "$out" | jq -r '.brief' | grep -qF "Blast radius: surfaces=db, api; backwards_compat=dual-read; rollback=revert schema" || fail "brief missing Blast radius: $out"
echo "$out" | jq -r '.brief' | grep -qF "context.json" || fail "brief missing context.json: $out"

# Quest overriding lifecycle to alpha inside prod repo succeeds with no blast_radius
cat > "$work/alpha-ovr.json" <<'JSON'
{"version":1,"quest":"alpha-ovr","title":"Alpha Override","tldr":"alpha in prod","bump":"minor","lifecycle":"alpha","chapters":{"nodes":[
  {"id":"n1","title":"N1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}
]}}
JSON
out=$(q c --file "$work/alpha-ovr.json")
echo "$out" | jq -e '.ok == true and .lifecycle == "alpha" and .lifecycle_source == "quest"' >/dev/null || fail "alpha override create: $out"
git rm -qf backpack.json context.json docs/quests/prod-ok/quest.json prod.txt && git commit -qm "chore: clean spec.1 temp files"

# --- chapters.1: bp3 q check, pre-grade handoff filter, --rule-ids on grade, and context.json brief ---
mkdir -p docs/quests/ch-demo
cat > context.json <<'JSON'
{
  "version": 1,
  "repo": "bp3",
  "summary": "Test repo book",
  "chapters": {
    "terms": {"terms": [{"name": "chapter", "definition": "Section", "aliases": ["plug"]}]},
    "rules": {
      "languages": [{"name": "ocaml", "ext": [".ml"], "files": [], "shebang": [], "runs_in": [], "libs": []}],
      "data": {"ext": [".json"], "files": []},
      "surfaces": {"bp3_cli": ["bp3 q"], "skills": "md", "driven_harnesses": ["agy"], "forbidden_without_signoff": []},
      "rules": [{"id": "constraints-signoff", "severity": "critical", "scope": "stack", "enforcement": "owner_signoff", "text": "Sign off"}],
      "signoffs": [{"date": "2026-12-02", "who": "owner", "owner_words": "ok", "signed": "stack"}]
    },
    "grading": {
      "title": "Test Grading Rules",
      "gate": {"command": "./scripts/receipt", "notes": "Run alone."},
      "severity_policy": {"needs_fix_on": ["critical", "major"], "ship_with_followups_on": ["minor"]},
      "rules": [{"id": "no-rm-rf-var", "severity": "critical", "scope": "code", "enforcement": "grader", "text": "Never rm -rf a var."}]
    },
    "claims": {
      "refresh_days": 90,
      "dossier": "docs/dossiers/d.md",
      "claims": [
        {"id": "c-stale", "topic": "storage", "claim": "Old claim", "sources": [{"label": "Ref", "url": "https://x"}], "checked": "2020-01-01"}
      ],
      "lessons": []
    }
  }
}
JSON
cat > docs/quests/ch-demo/quest.json <<'JSON'
{
  "version": 1,
  "quest": "ch-demo",
  "status": "proposed",
  "title": "Chapter Demo",
  "tldr": "Verify bp3 q check and brief.",
  "bump": "minor",
  "lifecycle": "alpha",
  "chapters": {
    "shape": {
      "problem": "Missing deterministic checks.",
      "goal": "Validate quest chapters cleanly.",
      "demo": ["$ bp3 q check ch-demo", "-> ok:true"],
      "preflight_research": {
        "mode": "full",
        "summary": "Audited context.json and chapter rules.",
        "files_read": ["context.json"],
        "sota_refs": [{"source": "https://example.com/sota", "takeaway": "CLI checks beat prose."}]
      }
    },
    "scope": {"in": ["core"], "out": ["gui"]},
    "design": {
      "layout": ["src/a.ml"],
      "names": ["chapter.1"],
      "concepts": ["pure pipeline"],
      "alternatives_considered": [{"option": "alt", "why_rejected": "too big"}]
    },
    "decisions": [{"topic": "Term", "before": "plug", "after": "chapter", "owner_words": "use chapter", "date": "2026-12-02"}],
    "red_chair": {
      "findings": [
        {"id": "RC-1", "rule_id": "r1", "layer": "llm", "severity": "critical", "claim": "Fix me", "evidence": "src/a.ml", "disposition": "open"}
      ],
      "open_questions": [{"question": "Ship now?", "owner": "owner"}],
      "context_citations": ["c-stale"]
    },
    "nodes": [
      {
        "id": "node-ch-1",
        "node": "ch.1",
        "title": "Ch1",
        "tldr": "Build pure chapter validation engine and brief tests.",
        "kind": "code",
        "lane": "standard",
        "intent": "build",
        "output": "src/a.ml",
        "chapters": {
          "design": {
            "summary": "Pure chapter engine.",
            "pseudocode": ["def check() -> list[Finding]: ..."]
          }
        },
        "acceptance": {"objective": "ship", "prove_by": ["make check"], "done_when": "green"}
      }
    ]
  }
}
JSON
# Open critical red_chair finding + open_questions + stale citation -> exit 1
rc=0; out=$(q check ch-demo --chapter red_chair --format json 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "q check red_chair open rc=$rc: $out"
echo "$out" | jq -e '.ok == false and .chapter == "red_chair" and any(.findings[]; .rule_id == "chapter.unresolved_red_chair") and any(.findings[]; .rule_id == "chapter.open_questions") and any(.findings[]; .rule_id == "chapter.stale_context_claim")' >/dev/null || fail "q check red_chair json: $out"
rc=0; tbl=$(q check ch-demo --format table 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "q check table open rc=$rc: $tbl"
echo "$tbl" | grep -q "FAIL" || fail "q check table missing FAIL: $tbl"
# Clear red_chair issues -> exit 0 (uncited stale claim stays quiet!)
jq '.chapters.red_chair.findings[0].disposition = "settled" | .chapters.red_chair.open_questions = [] | .chapters.red_chair.context_citations = []' docs/quests/ch-demo/quest.json > "$work/ch.tmp" && mv "$work/ch.tmp" docs/quests/ch-demo/quest.json
out=$(q check ch-demo --format json) || fail "q check clean failed: $out"
echo "$out" | jq -e '.ok == true and .counts.critical == 0 and .counts.major == 0' >/dev/null || fail "q check clean json: $out"
# #72: live checks are opt-in and apply to the same validated bytes as --file.
(
  book=docs/quests/ch-demo/quest.json
  fixture="$work/probe.json"
  mkdir -p "$work/probes" relative
  export MARKER="$work/probed"
  cat > "$work/probes/bp3" <<'SH'
#!/bin/sh
[ "$*" = 'tool list --format json' ] || exit 9
echo called >> "$MARKER"
case "$MODE" in
  ok) echo '{"ok":true,"tools":[]}' ;;
  old) echo PRIVATE >&2; echo PRIVATE; exit 2 ;;
  noisy) exec head -c 1100000 /dev/zero ;;
  hang) exec sleep 12 >&- ;;
esac
SH
  printf '#!/bin/sh\ntouch "%s"\nexit 77\n' "$work/wrong-path" > relative/bp3
  chmod +x "$work/probes/bp3" relative/bp3
  export MODE=old PATH="relative:$work/probes:$PATH"
  jq '.prerequisites=[{argv:["bp3","tool","list","--format","json"],remediation:"Upgrade bp3"}]' "$book" > "$fixture"
  probe() { q check ch-demo --file "$fixture" "$@"; }
  static=$(probe --format json)
  q check ch-demo --probe >/dev/null
  for flags in "--probe --probe" "--probe --chapter shape"; do
    read -r -a args <<< "$flags"
    rc=0; probe "${args[@]}" >/dev/null 2>&1 || rc=$?
    [ "$rc" -eq 2 ] || fail "probe flags: $flags"
  done
  for bad in '.prerequisites[0].argv=["sh","-c","exit 0"]' '.prerequisites[0].extra=true' \
             '.prerequisites[0].remediation=" "' '.prerequisites=null' '.prerequisites = [.prerequisites[0] | limit(9; repeat(.))]' \
             '.chapters.nodes[0].tldr=""'; do
    jq "$bad" "$fixture" > "$work/bad.json"
    if q check ch-demo --file "$work/bad.json" --probe >/dev/null 2>&1; then fail "accepted $bad"; fi
  done
  [ ! -e "$MARKER" ] || fail "static, invalid or undeclared probe ran"
  rc=0; out=$(probe --probe --format json 2>&1) || rc=$?
  [ "$rc" -eq 1 ] && [[ $out != *PRIVATE* ]] || fail "unsupported CLI: $out"
  echo "$out" | jq -e --arg digest "$(echo "$static" | jq -r .digest)" '
    .digest == $digest and .ok == false and any(.findings[];
    .rule_id=="prerequisite.failed" and (.message|contains("Upgrade bp3")))' >/dev/null || fail "$out"
  rc=0; out=$(probe --probe --format table) || rc=$?
  [[ $rc == 1 && $out == *"exit 2"* && $out == *"Upgrade bp3"* ]] || fail "$out"
  MODE=ok probe --probe | jq -e '.ok' >/dev/null || fail "healthy probe failed"
  [ ! -e "$work/wrong-path" ] || fail "relative PATH used"
  rc=0; out=$(MODE=noisy probe --probe) || rc=$?
  [[ $rc == 1 && $out == *"exceeded"* ]] || fail "noisy: $out"
  rc=0; out=$(MODE=hang probe --probe) || rc=$?
  [[ $rc == 1 && $out == *prerequisite.timeout* ]] || fail "closed stdout: $out"
  rc=0; out=$(PATH=/usr/bin:/bin probe --probe) || rc=$?
  [[ $rc == 1 && $out == *prerequisite.missing* ]] || fail "missing: $out"
  tool="$work/probe-tool"
  git init -q -b master "$tool"
  mkdir -p "$tool/bin"
  echo '{"version":1,"repo":"probe-tool","lifecycle":"alpha","domain":"llm-tool"}' > "$tool/backpack.json"
  "$work/repo/g-bin" repo add "$tool" --name probe-tool >/dev/null
  cat > "$tool/bin/probe-tool" <<'SH'
#!/bin/sh
[ "$*" = health ] || exit 8
if [ "$MODE" = conflicting ]; then
  echo '{"ok":true,"status":200,"data":{"binary":"probe-tool","version":"1","status":"healthy","status":"unhealthy"}}'
  exit 0
fi
printf '{"ok":true,"status":200,"data":{"binary":"probe-tool","version":"1","status":"%s"}}\n' "$MODE"
SH
  chmod +x "$tool/bin/probe-tool"
  jq '.prerequisites=[{argv:["probe-tool","health"],remediation:"Start provider"}]' "$book" > "$fixture"
  rc=0; out=$(MODE=unhealthy probe --probe) || rc=$?
  [[ $rc == 1 && $out == *prerequisite.failed* ]] || fail "unhealthy: $out"
  rc=0; out=$(MODE=conflicting probe --probe) || rc=$?
  [[ $rc == 1 && $out == *prerequisite.failed* ]] || fail "conflicting status: $out"
  MODE=healthy probe --probe | jq -e '.ok' >/dev/null || fail "healthy tool failed"
  if q r ch-demo >/dev/null 2>&1; then fail "check initialized quest"; fi
  rm relative/bp3
  rmdir relative
)
# enforce.1: q check --help documents quest.json#chapters.<id>, and q c --file strictly rejects top-level nodes[]
q check --help | grep -qF "quest.json#chapters.<id>" || fail "q check --help missing quest.json#chapters.<id>"
cat > "$work/legacy-top-nodes.json" <<'JSON'
{"version":1,"quest":"legacy-top","title":"Legacy","tldr":"t","bump":"patch","lifecycle":"alpha","nodes":[{"id":"n1","title":"N1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}
JSON
if out=$(q c --file "$work/legacy-top-nodes.json" 2>&1); then fail "strict enforce.1 accepted legacy top-level nodes[]"; fi
echo "$out" | jq -e '.error.code == "E_INVALID_SPEC" and (.error.guidance | contains("chapters.nodes"))' >/dev/null || fail "strict enforce.1 error: $out"
# Commit context.json + quest.json, test pre-grade skill+src mix refusal, clean handoff, context.json brief, and --rule-ids on grade
git rm -qf --ignore-unmatch GRADING.md
git add context.json docs/quests/ch-demo/quest.json && git commit -qm "docs: frame ch-demo with context.json"
q c ch-demo --file docs/quests/ch-demo/quest.json >/dev/null
q r ch-demo | jq -e '.nodes[0].tldr == "Build pure chapter validation engine and brief tests."' >/dev/null || fail "q r ch-demo json missing node tldr"
q r ch-demo --format table | grep -qF "Build pure chapter validation engine and brief tests." || fail "q r ch-demo table missing node tldr"
q r ch-demo --format tree | grep -qF "tldr: Build pure chapter validation engine and brief tests." || fail "q r ch-demo tree missing node tldr"
mkdir -p skills/demo src
echo "skill" > skills/demo/SKILL.md
echo "code" > src/ch_mix.ml
git add skills/demo/SKILL.md src/ch_mix.ml && git commit -qm "feat: mixed skill and src"
C_MIX=$(git rev-parse HEAD)
if out=$(q ch-demo n node-ch-1 e handoff --commit "$C_MIX" --reason "mixed" 2>&1); then fail "pre-grade accepted mixed skill+src commit"; fi
echo "$out" | jq -e '.error.code == "E_INVALID_SPEC" and any(.error.facts.findings[]; .rule_id == "chapter.skill_node_mixed")' >/dev/null || fail "pre-grade mix code: $out"
git reset -q --hard HEAD~1
mkdir -p src
echo "clean code" > src/ch_clean.ml
git add src/ch_clean.ml && git commit -qm "feat: clean ch-1"
C_CH_CLEAN=$(git rev-parse HEAD)
q ch-demo n node-ch-1 e handoff --commit "$C_CH_CLEAN" --reason "ready" >/dev/null
out_br=$(q ch-demo n node-ch-1 brief)
echo "$out_br" | jq -r '.brief' | grep -qF "Repo grading rules (context.json#chapters.grading at" || fail "brief missing context.json grading: $out_br"
echo "$out_br" | jq -r '.brief' | grep -qF '[no-rm-rf-var]' || fail "brief missing grading rule id: $out_br"
echo "$out_br" | jq -r '.brief' | grep -qF "Pure chapter engine." || fail "brief missing node design: $out_br"
echo "$out_br" | jq -r '.brief' | grep -qF "Term: plug -> chapter" || fail "brief missing decisions[]: $out_br"
q ch-demo n node-ch-1 e grade --verdict needs_fix --rule-ids constraints-signoff,no-rm-rf-var --reason "needs fix" >/dev/null
node_ledger_for ch-demo node-ch-1 | tail -n 1 | jq -e '.rule_ids == ["constraints-signoff","no-rm-rf-var"]' >/dev/null || fail "grade --rule-ids not stamped on ledger_events"
git rm -qf context.json docs/quests/ch-demo/quest.json src/ch_clean.ml && git commit -qm "chore: clean ch-demo temp files"

# --- Ticket #71: explicit rc_bp3_in_bp3 allows src/skills/skills.ml + SKILL.md only in bp3-in-bp3 ---
mkdir -p docs/quests/ch-skill-reg
cat > docs/quests/ch-skill-reg/quest.json <<'JSON'
{"version":1,"quest":"ch-skill-reg","status":"proposed","date":"2026-12-12","title":"SkillReg","tldr":"Verify bp3-in-bp3 skills.ml exemption.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"preflight_research":{"mode":"waived","reason":"micro test fixture"}},"nodes":[{"id":"node-skill-registry-sync","title":"skill-registry-sync","tldr":"Update skill markdown alongside bp3 skill registry.","kind":"code","lane":"micro","intent":"i","output":"skills/demo/SKILL.md, src/skills/skills.ml","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
JSON
git add docs/quests/ch-skill-reg/quest.json && git commit -qm "docs: frame ch-skill-reg"
# In $work/repo (tracks src/quest/leak.ml + bin/bp3 -> rc_bp3_in_bp3 = true): q check and handoff both pass
out_sr=$(q check ch-skill-reg --format json) || fail "bp3-in-bp3 q check refused skills.ml + SKILL.md: $out_sr"
echo "$out_sr" | jq -e '.ok == true and .counts.major == 0' >/dev/null || fail "bp3-in-bp3 q check counts: $out_sr"
q c ch-skill-reg --file docs/quests/ch-skill-reg/quest.json >/dev/null
mkdir -p skills/demo src/skills
echo "skill" > skills/demo/SKILL.md
echo "(* registry *)" > src/skills/skills.ml
git add skills/demo/SKILL.md src/skills/skills.ml && git commit -qm "feat: skill + skills.ml in bp3-in-bp3"
C_SR_BP3=$(git rev-parse HEAD)
q ch-skill-reg n node-skill-registry-sync e handoff --commit "$C_SR_BP3" --reason "bp3-in-bp3 skills.ml allowed" >/dev/null || fail "bp3-in-bp3 handoff refused skills.ml + SKILL.md"
q ch-skill-reg n node-skill-registry-sync e grade --verdict ship --reason "clean" >/dev/null
git rm -qf docs/quests/ch-skill-reg/quest.json skills/demo/SKILL.md src/skills/skills.ml && git commit -qm "chore: clean ch-skill-reg"
# In a non-bp3 host repo (no src/quest tracked -> rc_bp3_in_bp3 = false): q check and handoff both refuse
host_repo="$work/host-skill-reg"
mkdir -p "$host_repo/bin" "$host_repo/plans" "$host_repo/docs/quests/ch-skill-host"
cp "$root/bin/bp3" "$host_repo/bin/"
cp "$root"/plans/*.yaml "$host_repo/plans/"
cat > "$host_repo/docs/quests/ch-skill-host/quest.json" <<'JSON'
{"version":1,"quest":"ch-skill-host","status":"proposed","date":"2026-12-12","title":"SkillHost","tldr":"Verify host repo blocks skills.ml mix.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"preflight_research":{"mode":"waived","reason":"micro test fixture"}},"nodes":[{"id":"node-skill-host-check","title":"skill-host-check","tldr":"Attempt mixing skill and src/skills/skills.ml in host repo.","kind":"code","lane":"micro","intent":"i","output":"skills/demo/SKILL.md, src/skills/skills.ml","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
JSON
(
  cd "$host_repo"
  git init -q -b master
  git config user.email t@t.t; git config user.name t
  git add . && git commit -qm "init host repo"
  if out=$(BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q check ch-skill-host --format json 2>&1); then fail "host q check accepted skills.ml + SKILL.md"; fi
  echo "$out" | jq -e 'any(.findings[]; .rule_id == "chapter.skill_node_mixed" and .severity == "major")' >/dev/null || fail "host q check error: $out"
  BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q c ch-skill-host --file docs/quests/ch-skill-host/quest.json >/dev/null
  mkdir -p skills/demo src/skills
  echo "skill" > skills/demo/SKILL.md
  echo "(* host *)" > src/skills/skills.ml
  git add skills/demo/SKILL.md src/skills/skills.ml && git commit -qm "feat: mixed in host"
  c_host=$(git rev-parse HEAD)
  if out=$(BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q ch-skill-host n node-skill-host-check e handoff --commit "$c_host" --reason "host mix" 2>&1); then fail "host handoff accepted skills.ml + SKILL.md"; fi
  echo "$out" | jq -e '.error.code == "E_INVALID_SPEC" and any(.error.facts.findings[]; .rule_id == "chapter.skill_node_mixed")' >/dev/null || fail "host handoff error: $out"
)

# --- ledger.1: single-node read projects revisions[] + grades[], quest rollup stays slim, no state.yaml ---
q c hist-demo >/dev/null
q hist-demo c h1 >/dev/null
echo h1-c1 > h1.txt; git add h1.txt; git commit -qm h1-c1
H1_C1=$(git rev-parse HEAD)
q hist-demo n h1 e handoff --commit "$H1_C1" --reason "c1 work" >/dev/null
q hist-demo n h1 e grade --verdict needs_fix --mechanical --rule-ids craft.railway --reason "fix c1" >/dev/null
echo h1-c2 >> h1.txt; git add h1.txt; git commit -qm h1-c2
H1_C2=$(git rev-parse HEAD)
q hist-demo n h1 e handoff --commit "$H1_C2" --reason "c2 work" >/dev/null
q hist-demo n h1 e grade --verdict ship --reason "ship c2" >/dev/null
out_n=$(q hist-demo n h1 r) || fail "hist-demo node read: $out_n"
echo "$out_n" | jq -e --arg c1 "$H1_C1" --arg c2 "$H1_C2" '
  (.revisions | length == 2)
  and .revisions[0].cycle == 1 and .revisions[0].commit == $c1 and .revisions[0].reason == "c1 work"
  and .revisions[1].cycle == 2 and .revisions[1].commit == $c2 and .revisions[1].reason == "c2 work"
  and (.grades | length == 2)
  and .grades[0].cycle == 1 and .grades[0].verdict == "needs_fix" and .grades[0].mechanical == true and .grades[0].rule_ids == ["craft.railway"]
  and .grades[1].cycle == 2 and .grades[1].verdict == "ship" and .grades[1].mechanical == false
' >/dev/null || fail "hist-demo node revisions/grades: $out_n"
out_q=$(q r hist-demo) || fail "hist-demo quest rollup: $out_q"
echo "$out_q" | jq -e 'all(.nodes[]; (has("revisions") | not) and (has("grades") | not))' >/dev/null \
  || fail "quest rollup should stay slim without revisions/grades: $out_q"
[ -z "$(git for-each-ref refs/heads/bp3/)" ] || fail "hist-demo created hidden bp3/* refs"

# --- fsm.1: 1-shot q c --file --prepare-desk, brief --out, handoff --prepare-grades, grade --release-desk ---
mkdir -p docs/quests/oneshot-q
cat > docs/quests/oneshot-q/quest.json <<'JSON'
{
  "version": 1,
  "quest": "oneshot-q",
  "status": "proposed",
  "title": "One-shot FSM test",
  "tldr": "Exercise 1-shot quest init, brief --out, handoff --prepare-grades, and grade --release-desk.",
  "bump": "patch",
  "lifecycle": "alpha",
  "chapters": {
    "nodes": [
      {
        "id": "node-a-1-core",
        "node": "a.1",
        "title": "core",
        "kind": "code",
        "lane": "standard",
        "depends_on": [],
        "intent": "core work",
        "output": "core.txt",
        "acceptance": {"objective": "add core.txt", "prove_by": ["test -f core.txt"], "done_when": "core.txt exists"}
      },
      {
        "id": "node-b-1-doc",
        "node": "b.1",
        "title": "doc",
        "kind": "code",
        "lane": "micro",
        "depends_on": ["node-a-1-core"],
        "intent": "doc work",
        "output": "doc.txt",
        "acceptance": {"objective": "add doc.txt", "prove_by": ["test -f doc.txt"], "done_when": "doc.txt exists"}
      }
    ]
  }
}
JSON
git add docs/quests/oneshot-q/quest.json && git commit -qm "docs: add oneshot-q spec"
os_init=$(q c --file docs/quests/oneshot-q/quest.json --prepare-desk) || fail "q c --prepare-desk: $os_init"
os_desk=$(echo "$os_init" | jq -r '.desk')
echo "$os_init" | jq -e '.ok == true and .quest == "oneshot-q" and (.desk | length > 0) and .ready == ["node-a-1-core"]' >/dev/null || fail "oneshot init json: $os_init"
[ -d "$os_desk" ] || fail "oneshot desk missing: $os_desk"
echo "core" > "$os_desk/core.txt"
git -C "$os_desk" add core.txt && git -C "$os_desk" commit -qm "feat: core.txt"
OS_SHA=$(git -C "$os_desk" rev-parse HEAD)
os_ho=$(q oneshot-q n node-a-1-core e handoff --commit "$OS_SHA" --prepare-grades --reason "c1") || fail "handoff --prepare-grades: $os_ho"
os_run=$(echo "$os_ho" | jq -r '.grade_prep.run_id')
os_gdesk=$(echo "$os_ho" | jq -r '.grade_prep.desk')
os_bf0=$(echo "$os_ho" | jq -r '.grade_prep.roles[0].brief_path')
echo "$os_ho" | jq -e '.ok == true and .state == "handed_off" and .grade_prep.lane == "standard" and (.grade_prep.roles | length) == 2 and .grade_prep.roles[0].role == "correctness" and .grade_prep.roles[0].model == "flash" and .grade_prep.roles[1].role == "craft" and .grade_prep.roles[1].model == "flash"' >/dev/null || fail "handoff grade_prep shape: $os_ho"
[ -f "$os_bf0" ] || fail "brief file not written: $os_bf0"
[ -z "$(git -C "$os_gdesk" status --short)" ] || fail "grade desk dirty after writing sibling brief files"
# Standalone brief --out also works and returns brief_path + brief_digest + prompt_stub
os_out_bf="$work/standalone-brief.md"
os_br=$(q oneshot-q n node-a-1-core brief --role correctness --desk "$os_gdesk" --out "$os_out_bf") || fail "brief --out: $os_br"
echo "$os_br" | jq -e --arg p "$os_out_bf" '.ok == true and .brief_path == $p and (.brief_digest | length) == 32 and (.prompt_stub | contains("Brief file: "))' >/dev/null || fail "brief --out shape: $os_br"
[ -f "$os_out_bf" ] || fail "standalone brief --out missing"
# Dirty grade desk MUST be refused by e grade --release-desk BEFORE casting!
echo dirty > "$os_gdesk/stray.txt"
if os_bad=$(q oneshot-q n node-a-1-core e grade --verdict ship --release-desk "$os_run" --reason "should fail" 2>&1); then fail "dirty grade desk accepted on --release-desk"; fi
echo "$os_bad" | jq -e '.ok == false and .error.code == "E_WORKTREE"' >/dev/null || fail "dirty grade desk code: $os_bad"
q oneshot-q n node-a-1-core r | jq -e '.state == "handed_off"' >/dev/null || fail "dirty grade desk should not have cast grade"
rm "$os_gdesk/stray.txt"
# Clean grade desk -> verifies, casts mechanical needs_fix, releases desk + cleans up sibling brief files; cycle 2 handoff --prepare-grades selects mechanical_delta (flash, NOT flash_lite!)
os_nf=$(q oneshot-q n node-a-1-core e grade --verdict needs_fix --mechanical --release-desk "$os_run" --reason "tiny fix") || fail "grade needs_fix --release-desk: $os_nf"
echo "$os_nf" | jq -e '.ok == true and .state == "todo" and .released == true and .quest_fin == false' >/dev/null || fail "grade needs_fix json: $os_nf"
[ ! -d "$os_gdesk" ] || fail "grade desk not released on needs_fix"
[ ! -f "$os_bf0" ] || fail "sibling brief file not cleaned up on --release-desk: $os_bf0"
echo "core2" >> "$os_desk/core.txt"
git -C "$os_desk" add core.txt && git -C "$os_desk" commit -qm "fix: core2"
OS_SHA2=$(git -C "$os_desk" rev-parse HEAD)
os_ho2=$(q oneshot-q n node-a-1-core e handoff --commit "$OS_SHA2" --prepare-grades --reason "c2") || fail "c2 handoff --prepare-grades: $os_ho2"
os_run2=$(echo "$os_ho2" | jq -r '.grade_prep.run_id')
echo "$os_ho2" | jq -e '.grade_prep.lane == "mechanical_delta" and (.grade_prep.roles | length) == 1 and .grade_prep.roles[0].model == "flash"' >/dev/null || fail "c2 mechanical_delta lane/model: $os_ho2"
os_ship=$(q oneshot-q n node-a-1-core e grade --verdict ship --release-desk "$os_run2" --reason "lgtm") || fail "c2 ship --release-desk: $os_ship"
echo "$os_ship" | jq -e '.ok == true and .state == "landed" and .released == true and .quest_ready == ["node-b-1-doc"] and .quest_fin == false' >/dev/null || fail "c2 ship json: $os_ship"
# Final node (micro lane) -> quest_fin == true when all nodes land!
echo "doc" > "$os_desk/doc.txt"
git -C "$os_desk" add doc.txt && git -C "$os_desk" commit -qm "docs: doc.txt"
OS_DOC_SHA=$(git -C "$os_desk" rev-parse HEAD)
os_doc_ho=$(q oneshot-q n node-b-1-doc e handoff --commit "$OS_DOC_SHA" --prepare-grades --reason "doc c1") || fail "doc handoff --prepare-grades: $os_doc_ho"
os_doc_run=$(echo "$os_doc_ho" | jq -r '.grade_prep.run_id')
echo "$os_doc_ho" | jq -e '.grade_prep.lane == "micro" and (.grade_prep.roles | length) == 1 and .grade_prep.roles[0].model == "flash"' >/dev/null || fail "doc micro lane/model: $os_doc_ho"
os_doc_ship=$(q oneshot-q n node-b-1-doc e grade --verdict ship --release-desk "$os_doc_run" --reason "doc lgtm") || fail "doc ship --release-desk: $os_doc_ship"
echo "$os_doc_ship" | jq -e '.ok == true and .state == "landed" and .released == true and .quest_ready == [] and .quest_fin == true' >/dev/null || fail "doc ship quest_fin json: $os_doc_ship"
BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 harness desk release --quest oneshot-q >/dev/null

# --- Ticket #54: grade --release-desk under read-only .git/worktrees releases row + briefs with metadata_pending ---
q c ro-grade-q >/dev/null
q ro-grade-q c node-ro-1 --kind code >/dev/null
ro_qdesk=$(BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 harness desk prepare --quest ro-grade-q | jq -r '.path')
echo "ro" > "$ro_qdesk/ro.txt"
git -C "$ro_qdesk" add ro.txt && git -C "$ro_qdesk" commit -qm "feat: ro.txt"
RO_SHA=$(git -C "$ro_qdesk" rev-parse HEAD)
ro_ho=$(q ro-grade-q n node-ro-1 e handoff --commit "$RO_SHA" --prepare-grades --reason "ro c1") || fail "ro handoff: $ro_ho"
ro_run=$(echo "$ro_ho" | jq -r '.grade_prep.run_id')
ro_gdesk=$(echo "$ro_ho" | jq -r '.grade_prep.desk')
ro_bf=$(echo "$ro_ho" | jq -r '.grade_prep.roles[0].brief_path')
ro_wt_name=$(basename "$ro_gdesk")
chmod 555 "$work/repo/.git/worktrees/$ro_wt_name" "$work/repo/.git/worktrees"
ro_ship=$(q ro-grade-q n node-ro-1 e grade --verdict ship --release-desk "$ro_run" --reason "ro lgtm") || { chmod 755 "$work/repo/.git/worktrees" "$work/repo/.git/worktrees/$ro_wt_name"; fail "ro grade --release-desk: $ro_ship"; }
chmod 755 "$work/repo/.git/worktrees" "$work/repo/.git/worktrees/$ro_wt_name"
echo "$ro_ship" | jq -e '.ok == true and .state == "landed" and .released == true and .metadata_pending == true and (.release_warning | contains("W_WORKTREE_METADATA_PENDING")) and .quest_fin == true' >/dev/null || fail "ro grade json: $ro_ship"
[ ! -d "$ro_gdesk" ] || fail "ro grade desk dir survived"
[ ! -f "$ro_bf" ] || fail "ro grade brief survived"
[ "$(sqlite3 "$BP3_DB" "SELECT COUNT(*) FROM desks WHERE run_id='$ro_run';")" = "0" ] || fail "ro grade leaked SQLite desk row"
BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 harness desk prune >/dev/null
BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 harness desk list --quest ro-grade-q | jq -e '(.worktrees | map(select(.run_id == "'"$ro_run"'")) | length) == 0' >/dev/null || fail "ro grade prune did not clear metadata"
BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 harness desk release --quest ro-grade-q >/dev/null

# --- store.1: bp3 q d <q> --reason sets SQLite quests.status='canceled' without dirtying git ---
q c cancel-demo >/dev/null
q cancel-demo c cn1 >/dev/null
out_can=$(q d cancel-demo --reason "superseded") || fail "quest delete cancel-demo: $out_can"
echo "$out_can" | jq -e '.ok == true and .quest == "cancel-demo" and .state == "deleted"' >/dev/null || fail "quest delete verdict: $out_can"
[ "$(sqlite3 "$BP3_DB" "SELECT status FROM quests WHERE slug='cancel-demo';")" = "canceled" ] || fail "quest delete did not set SQLite quests.status=canceled"
[ -z "$(git status --porcelain)" ] || fail "quest delete dirtied working tree"
if out_can2=$(q d cancel-demo --reason "again" 2>&1); then fail "double quest delete accepted"; fi
echo "$out_can2" | jq -e '.ok == false and .error.code == "E_ILLEGAL_EDGE"' >/dev/null || fail "double quest delete code: $out_can2"

# --- short approve alias: bp3 q <quest> approve <node> --reason <why> (Ticket #44) ---
q c approve-demo >/dev/null
q approve-demo c ag-code >/dev/null
q approve-demo c ag-gate --kind human-gate >/dev/null
q approve-demo c ag-yolo --kind human-gate >/dev/null
q approve-demo c ag-actor --kind human-actor >/dev/null
q approve-demo c ag-dep --kind human-gate --depends-on ag-code >/dev/null
# Bare approve refuses E_HUMAN_REQUIRED
if out=$(q approve-demo approve ag-gate --reason "no decider" 2>&1); then fail "bare short approve accepted"; fi
echo "$out" | jq -e '.error.code == "E_HUMAN_REQUIRED"' >/dev/null || fail "bare short approve code: $out"
# BP3_DECIDER=human approves human-gate
out=$(BP3_DECIDER=human q approve-demo approve ag-gate --reason "owner LGTM")
echo "$out" | jq -e '.ok == true and .kind == "human-gate" and .state == "landed" and .fin == "node_fin" and .decider == "human" and .commit == null' >/dev/null || fail "short approve human-gate: $out"
# BP3_DECIDER=human-approved-llm-yolo approves human-gate and surfaces in yolo_approvals
out=$(BP3_DECIDER=human-approved-llm-yolo q approve-demo approve ag-yolo --reason "yolo reversible")
echo "$out" | jq -e '.ok == true and .kind == "human-gate" and .state == "landed" and .decider == "human-approved-llm-yolo"' >/dev/null || fail "short approve yolo: $out"
out=$(q r approve-demo)
echo "$out" | jq -e '.yolo_approvals == [{"node":"ag-yolo","decider":"human-approved-llm-yolo","reason":"yolo reversible"}]' >/dev/null || fail "short approve yolo_approvals: $out"
# human-actor strictly refuses yolo and bare, accepts human
if out=$(BP3_DECIDER=human-approved-llm-yolo q approve-demo approve ag-actor --reason "yolo try" 2>&1); then fail "short approve yolo on human-actor accepted"; fi
echo "$out" | jq -e '.error.code == "E_HUMAN_REQUIRED" and .error.facts.kind == "human-actor"' >/dev/null || fail "short approve yolo human-actor code: $out"
out=$(BP3_DECIDER=human q approve-demo approve ag-actor --reason "owner ran AV")
echo "$out" | jq -e '.ok == true and .kind == "human-actor" and .state == "landed" and .fin == "node_fin" and .decider == "human"' >/dev/null || fail "short approve human-actor: $out"
# Code node refuses E_ILLEGAL_EDGE; unsatisfied dep refuses E_DEPENDENCY
if out=$(BP3_DECIDER=human q approve-demo approve ag-code --reason "wrong kind" 2>&1); then fail "short approve on code accepted"; fi
echo "$out" | jq -e '.error.code == "E_ILLEGAL_EDGE"' >/dev/null || fail "short approve code E_ILLEGAL_EDGE: $out"
if out=$(BP3_DECIDER=human q approve-demo approve ag-dep --reason "dep unmet" 2>&1); then fail "short approve unmet dep accepted"; fi
echo "$out" | jq -e '.error.code == "E_DEPENDENCY"' >/dev/null || fail "short approve E_DEPENDENCY: $out"
# Missing node, missing reason, stray positional, and reserved slug "approve" refuse E_USAGE
if out=$(BP3_DECIDER=human q approve-demo approve 2>&1); then fail "short approve missing node accepted"; fi
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "short approve missing node code: $out"
if out=$(BP3_DECIDER=human q approve-demo approve --reason "no node" 2>&1); then fail "short approve flag as node accepted"; fi
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "short approve flag as node code: $out"
if out=$(BP3_DECIDER=human q approve-demo approve ag-dep extra --reason "stray" 2>&1); then fail "short approve stray positional accepted"; fi
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "short approve stray positional code: $out"
if out=$(q c approve 2>&1); then fail "quest named approve accepted"; fi
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "reserved quest approve code: $out"
if out=$(q approve-demo c approve 2>&1); then fail "node named approve accepted"; fi
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "reserved node approve code: $out"

# --- version guard: minor-ahead warns and writes; major-ahead refuses writes ---
stamp_ledger() { # $1 quest $2 node $3 version
  local next_seq
  next_seq=$(sqlite3 "$BP3_DB" "SELECT COALESCE(MAX(seq),0)+1 FROM ledger_events WHERE quest='$1' AND node='$2';")
  sqlite3 "$BP3_DB" "
    INSERT INTO ledger_events(repo_id,quest,node,seq,ts,edge,from_st,to_st,cycle,commit_sha,verdict,reason,harness,model,decider,bp3_version,run_id,checkpoint,extra_json)
    SELECT repo_id,'$1','$2',$next_seq,'2026-01-01T00:00:00Z','note','todo','todo',1,NULL,NULL,'fixture stamp','t','t','agent','$3','',NULL,'{}'
    FROM nodes WHERE quest='$1' AND node='$2';
    UPDATE nodes SET seq=$next_seq WHERE quest='$1' AND node='$2';
  "
}
out=$(q demo c vf-node)
echo "$out" | jq -e '.ok == true' >/dev/null || fail "vf-node create: $out"
stamp_ledger demo vf-node "$NEXT_MINOR"
out=$(q demo r vf-node)
echo "$out" | jq -e '.warnings | index("W_VERSION_AHEAD") != null' >/dev/null || fail "minor-ahead read warning: $out"
out=$(q demo u vf-node block --reason "minor ahead still writes")
echo "$out" | jq -e '.ok == true and .state == "blocked" and (.warnings | index("W_VERSION_AHEAD") != null)' >/dev/null || fail "minor-ahead write: $out"
stamp_ledger demo parser-fix 99.0.0
before=$(sqlite3 "$BP3_DB" "SELECT COUNT(*) FROM ledger_events WHERE quest='demo' AND node='parser-fix';")
if out=$(q demo u parser-fix block --reason "major ahead must refuse" 2>&1); then fail "major-ahead write accepted: $out"; fi
echo "$out" | jq -e --arg v "$BP3_VER" '.ok == false and .error.code == "E_VERSION_AHEAD" and .error.facts.binary == $v and .error.facts.repo == "99.0.0"' >/dev/null || fail "major-ahead refusal: $out"
[ "$(sqlite3 "$BP3_DB" "SELECT COUNT(*) FROM ledger_events WHERE quest='demo' AND node='parser-fix';")" = "$before" ] || fail "major-ahead refusal wrote"
# guard.1: the guard sits at the write, so every write form refuses the
# same way and no ledger_events row is written; reads still answer, with the warning.
ev_before=$(sqlite3 "$BP3_DB" "SELECT COUNT(*) FROM ledger_events;")
guarded() { # $1 label, rest: the q call
  local label=$1 out; shift
  if out=$(q "$@" 2>&1); then fail "major-ahead $label wrote: $out"; fi
  echo "$out" | jq -e '.error.code == "E_VERSION_AHEAD"' >/dev/null || fail "major-ahead $label code: $out"
}
guarded "n e" demo n parser-fix e block --reason "nested edge"
guarded "n c" demo n c vf-new
guarded "node c" demo c vf-new2
guarded "dep" demo dep parser-fix --depends-on "" --reason "clear deps"
guarded "quest c" c vf-quest --type default
guarded "node d" demo d parser-fix --reason "delete"
[ "$(sqlite3 "$BP3_DB" "SELECT COUNT(*) FROM ledger_events;")" = "$ev_before" ] || fail "major-ahead refusals wrote rows"
out=$(q r demo) || fail "major-ahead rollup read: $out"
echo "$out" | jq -e '.warnings | index("W_VERSION_AHEAD") != null' >/dev/null || fail "major-ahead rollup warning: $out"
out=$(q demo n parser-fix r) || fail "major-ahead node read: $out"

# --- fast-statusline read.1: --fast O(quest) read, created_at, skip changes + version_ahead, E_USAGE on writes ---
chg_first_ts=$(sqlite3 "$BP3_DB" "SELECT ts FROM ledger_events WHERE quest='chg' AND node='' ORDER BY id LIMIT 1;")
[ -n "$chg_first_ts" ] || fail "chg ledger missing first ts"
chg_node=$(q r chg | jq -r '.nodes[0].node')
out_full=$(q r chg) || fail "default q r chg: $out_full"
echo "$out_full" | jq -e --arg ts "$chg_first_ts" \
  '.ok == true and .created_at == $ts and (.nodes[0].changes != null) and ((.warnings // []) | index("W_VERSION_AHEAD") != null)' >/dev/null \
  || fail "default q r chg expected created_at, changes, and W_VERSION_AHEAD: $out_full"
out_fast=$(q r chg --fast) || fail "q r chg --fast: $out_fast"
echo "$out_fast" | jq -e --arg ts "$chg_first_ts" \
  '.ok == true and .quest == "chg" and .created_at == $ts and (.nodes | length > 0) and (.nodes | all(.changes == null)) and (((.warnings // []) | index("W_VERSION_AHEAD")) == null)' >/dev/null \
  || fail "q r chg --fast contract failed: $out_fast"
out_fast2=$(q chg r --fast) || fail "q chg r --fast: $out_fast2"
echo "$out_fast2" | jq -e --arg ts "$chg_first_ts" \
  '.ok == true and .quest == "chg" and .created_at == $ts and (.nodes | all(.changes == null)) and (((.warnings // []) | index("W_VERSION_AHEAD")) == null)' >/dev/null \
  || fail "q chg r --fast contract failed: $out_fast2"
out_node_fast=$(q chg n "$chg_node" r --fast) || fail "q chg n <node> r --fast: $out_node_fast"
echo "$out_node_fast" | jq -e '.ok == true and .changes == null and (((.warnings // []) | index("W_VERSION_AHEAD")) == null)' >/dev/null \
  || fail "q chg n <node> r --fast contract failed: $out_node_fast"
out_node_fast2=$(q chg r "$chg_node" --fast) || fail "q chg r <node> --fast: $out_node_fast2"
echo "$out_node_fast2" | jq -e '.ok == true and .changes == null and (((.warnings // []) | index("W_VERSION_AHEAD")) == null)' >/dev/null \
  || fail "q chg r <node> --fast contract failed: $out_node_fast2"
out_all_fast=$(q r --fast) || fail "q r --fast: $out_all_fast"
echo "$out_all_fast" | jq -e '.ok == true and (((.warnings // []) | index("W_VERSION_AHEAD")) == null) and ([.quests[].nodes[].changes] | all(. == null))' >/dev/null \
  || fail "q r --fast contract failed: $out_all_fast"
out_ice_full=$(q icebox r) || fail "q icebox r: $out_ice_full"
echo "$out_ice_full" | jq -e '.ok == true and ((.warnings // []) | index("W_VERSION_AHEAD") != null)' >/dev/null \
  || fail "default q icebox r expected W_VERSION_AHEAD: $out_ice_full"
out_ice_fast=$(q icebox r --fast) || fail "q icebox r --fast: $out_ice_fast"
echo "$out_ice_fast" | jq -e '.ok == true and (((.warnings // []) | index("W_VERSION_AHEAD")) == null)' >/dev/null \
  || fail "q icebox r --fast expected no W_VERSION_AHEAD: $out_ice_fast"
refuse_fast_write() {
  local label=$1 out rc=0; shift
  out=$(q "$@" 2>&1) || rc=$?
  [ "$rc" -eq 2 ] || fail "--fast on $label expected exit 2, got $rc: $out"
  echo "$out" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null || fail "--fast on $label expected E_USAGE: $out"
}
refuse_fast_write "quest c" c fast-bad --fast
refuse_fast_write "quest d" d chg --reason x --fast
refuse_fast_write "node c" chg c fast-n --fast
refuse_fast_write "node d" chg d "$chg_node" --reason x --fast
refuse_fast_write "node dep" chg dep "$chg_node" --depends-on "" --reason x --fast
refuse_fast_write "node e" chg n "$chg_node" e block --reason x --fast

# --- help: -h/--help at every door, stdout, exit 0, no state read ---
out=$(q -h) || fail "q -h exit"
echo "$out" | grep -q "bp3 q c|r|d" || fail "q -h doors: $out"
echo "$out" | grep -q "icebox" || fail "q -h icebox: $out"
out=$(q --help) || fail "q --help exit"
echo "$out" | grep -q "quest door" || fail "q --help text: $out"
out=$(q c -h) || fail "quest door -h exit"
for w in --type --depends-on --format --reason --fast; do echo "$out" | grep -q -- "$w" || fail "quest door help missing $w: $out"; done
out=$(q demo -h) || fail "node door -h exit"
echo "$out" | grep -q "node door" || fail "node door help: $out"
echo "$out" | grep -q -- "--fast" || fail "node door help missing --fast: $out"
out=$(q demo u -h) || fail "update -h exit"
for w in handoff grade land block resume --verdict --commit --reason --target; do echo "$out" | grep -qw -- "$w" || fail "update help missing $w: $out"; done
out=$(q icebox -h) || fail "icebox -h exit"
echo "$out" | grep -q "icebox r" || fail "icebox help: $out"
out=$(q icebox r --help) || fail "icebox r --help exit"
echo "$out" | grep -q "read-only" || fail "icebox r help: $out"
out=$(BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 -h) || fail "wrapper -h exit"
echo "$out" | grep -q "usage: bp3" || fail "wrapper help: $out"
out=$(q r --help) || fail "r --help should be quest-door help"
echo "$out" | grep -q "quest door" || fail "r --help text: $out"
# help reads no state: works for a nonexistent quest
out=$(q no-such-quest -h) || fail "ghost quest -h exit"
echo "$out" | grep -q "node door" || fail "ghost quest help: $out"
refuse_fast_write "short approve" approve-demo approve ag-dep --reason x --fast
# approve -h/--help works both inside and outside a git repo (including after <node>)
mkdir -p "$work/outside-git"
for hargs in "approve -h" "approve --help" "approve ag-gate -h" "approve ag-gate --help"; do
  # shellcheck disable=SC2086
  out=$(cd "$work/outside-git" && BP3_Q_BIN="$work/repo/g-bin" "$work/repo/bin/bp3" q no-such-quest $hargs) || fail "outside-git help failed: $hargs"
  echo "$out" | grep -q "bp3 q <quest> approve <node>" || fail "outside-git help text ($hargs): $out"
done
out=$(q approve-demo -h) || fail "node door help approve check"
echo "$out" | grep -q "bp3 q <quest> approve <node>" || fail "node door help missing approve: $out"

# --- Ticket #55: bp3 q check validates cross-repo <repo>:<slug> depends_on ---
sib_q="$work/sib-qcheck"
mkdir -p "$sib_q/docs/quests/sib-ready" "$sib_q/docs/quests/sib-wip"
cat > "$sib_q/docs/quests/sib-ready/quest.json" <<'EOF'
{"version":1,"quest":"sib-ready","status":"landed","title":"Ready","tldr":"Ready","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
cat > "$sib_q/docs/quests/sib-wip/quest.json" <<'EOF'
{"version":1,"quest":"sib-wip","status":"proposed","title":"Wip","tldr":"Wip","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
git -C "$sib_q" init -q -b master
git -C "$sib_q" config user.email "t@example.com"
git -C "$sib_q" config user.name "Tester"
git -C "$sib_q" add -A && git -C "$sib_q" commit -qm "init sib_q"
BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 repo add "$sib_q" --name sib-qcheck >/dev/null
mkdir -p docs/quests/xdep-soft docs/quests/xdep-bad
cat > docs/quests/xdep-soft/quest.json <<'EOF'
{"version":1,"quest":"xdep-soft","status":"proposed","title":"Soft","tldr":"Soft xdep","bump":"patch","depends_on":["sib-qcheck:sib-ready","sib-qcheck:sib-wip"],"chapters":{"shape":{"preflight_research":{"mode":"waived","reason":"micro test"}},"nodes":[{"id":"node-soft-1","title":"Soft","tldr":"Verify soft cross-repo dependency check.","kind":"direct","lane":"micro","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
cat > docs/quests/xdep-bad/quest.json <<'EOF'
{"version":1,"quest":"xdep-bad","status":"proposed","title":"Bad","tldr":"Bad xdep","bump":"patch","depends_on":["ghost-q:nope"],"chapters":{"shape":{"preflight_research":{"mode":"waived","reason":"micro test"}},"nodes":[{"id":"node-bad-1","title":"Bad","tldr":"Verify missing-repo cross-repo dependency check.","kind":"direct","lane":"micro","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
qsoft=$(q check xdep-soft --chapter scope --format json) || fail "q check xdep-soft failed: $qsoft"
echo "$qsoft" | jq -e '.ok == true and .counts.major == 0 and any(.findings[]; .rule_id == "chapter.dep_unlanded" and .evidence == "sib-qcheck:sib-wip")' >/dev/null || fail "q check xdep-soft json: $qsoft"
if qbad=$(q check xdep-bad --chapter scope --format json); then fail "q check xdep-bad unexpectedly passed: $qbad"; fi
echo "$qbad" | jq -e '.ok == false and any(.findings[]; .rule_id == "chapter.dep_missing_repo" and .severity == "major" and .evidence == "ghost-q:nope")' >/dev/null || fail "q check xdep-bad json: $qbad"
rm -rf docs/quests/xdep-soft docs/quests/xdep-bad

# --- Ticket #83: rich-web-ui quests require non-blank ASCII wireframe in chapters.design.diagrams[] ---
ui_repo="$work/ui-wireframe-repo"
mkdir -p "$ui_repo/docs/quests/ui-missing" "$ui_repo/docs/quests/ui-blank" "$ui_repo/docs/quests/ui-ok"
cat > "$ui_repo/backpack.json" <<'EOF'
{"version":1,"repo":"ui-wireframe-repo","lifecycle":"alpha","domain":"rich-web-ui","execution":{"gate":"true"}}
EOF
cat > "$ui_repo/docs/quests/ui-missing/quest.json" <<'EOF'
{"version":1,"quest":"ui-missing","status":"proposed","title":"UI Missing","tldr":"Missing wireframe","bump":"minor","chapters":{"shape":{"problem":"p","goal":"g","demo":["d"],"success_picture":["s"],"preflight_research":{"mode":"waived","reason":"test"}},"scope":{"in":["a"],"out":["b"]},"contract":{"inputs":["i"],"outputs":["o"],"error_codes":["400"]},"design":{"summary":"s","layout":["web/"],"names":["pane"],"concepts":["viewport"],"alternatives_considered":[{"option":"a","why_rejected":"b"}],"failure_modes":[{"scenario":"overflow","mitigation":"min-w-0"}],"diagrams":[]},"nodes":[{"id":"node-ui-1","title":"Ui pane","tldr":"Build responsive pane.","kind":"code","lane":"standard","intent":"i","output":"web/App.svelte","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
cat > "$ui_repo/docs/quests/ui-blank/quest.json" <<'EOF'
{"version":1,"quest":"ui-blank","status":"proposed","title":"UI Blank","tldr":"Blank wireframe","bump":"minor","chapters":{"shape":{"problem":"p","goal":"g","demo":["d"],"success_picture":["s"],"preflight_research":{"mode":"waived","reason":"test"}},"scope":{"in":["a"],"out":["b"]},"contract":{"inputs":["i"],"outputs":["o"],"error_codes":["400"]},"design":{"summary":"s","layout":["web/"],"names":["pane"],"concepts":["viewport"],"alternatives_considered":[{"option":"a","why_rejected":"b"}],"failure_modes":[{"scenario":"overflow","mitigation":"min-w-0"}],"diagrams":[{"title":"Blank","format":"ascii","lines":["   "]}]},"nodes":[{"id":"node-ui-1","title":"Ui pane","tldr":"Build responsive pane.","kind":"code","lane":"standard","intent":"i","output":"web/App.svelte","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
cat > "$ui_repo/docs/quests/ui-ok/quest.json" <<'EOF'
{"version":1,"quest":"ui-ok","status":"proposed","title":"UI Ok","tldr":"Valid wireframe","bump":"minor","chapters":{"shape":{"problem":"p","goal":"g","demo":["d"],"success_picture":["s"],"preflight_research":{"mode":"waived","reason":"test"}},"scope":{"in":["a"],"out":["b"]},"contract":{"inputs":["i"],"outputs":["o"],"error_codes":["400"]},"design":{"summary":"s","layout":["web/"],"names":["pane"],"concepts":["viewport"],"alternatives_considered":[{"option":"a","why_rejected":"b"}],"failure_modes":[{"scenario":"overflow","mitigation":"min-w-0"}],"diagrams":[{"title":"Mobile + Desktop","format":"ascii","lines":["+------+","| Main |","+------+"]}]},"nodes":[{"id":"node-ui-1","title":"Ui pane","tldr":"Build responsive pane.","kind":"code","lane":"standard","intent":"i","output":"web/App.svelte","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
git -C "$ui_repo" init -q -b master
git -C "$ui_repo" config user.email "t@example.com"
git -C "$ui_repo" config user.name "Tester"
git -C "$ui_repo" add -A && git -C "$ui_repo" commit -qm "init ui wireframe repo"
if ui_miss=$(cd "$ui_repo" && env -u BP3_ROOT BP3_Q_BIN="$work/repo/g-bin" "$work/repo/bin/bp3" q check ui-missing --chapter design --format json); then fail "q check ui-missing unexpectedly passed: $ui_miss"; fi
echo "$ui_miss" | jq -e '.ok == false and any(.findings[]; .rule_id == "domain.missing_ui_wireframe" and .severity == "major")' >/dev/null || fail "q check ui-missing json: $ui_miss"
if ui_blk=$(cd "$ui_repo" && env -u BP3_ROOT BP3_Q_BIN="$work/repo/g-bin" "$work/repo/bin/bp3" q check ui-blank --chapter design --format json); then fail "q check ui-blank unexpectedly passed: $ui_blk"; fi
echo "$ui_blk" | jq -e '.ok == false and any(.findings[]; .rule_id == "domain.missing_ui_wireframe" and .severity == "major")' >/dev/null || fail "q check ui-blank json: $ui_blk"
ui_good=$(cd "$ui_repo" && env -u BP3_ROOT BP3_Q_BIN="$work/repo/g-bin" "$work/repo/bin/bp3" q check ui-ok --chapter design --format json) || fail "q check ui-ok failed: $ui_good"
echo "$ui_good" | jq -e '.ok == true and .counts.major == 0' >/dev/null || fail "q check ui-ok json: $ui_good"

# --- Ticket #97: validate historical preflight_research.files_read against quest base / intro commit ---
pf_repo="$work/preflight-base-repo"
pf_db="$work/preflight-base.sqlite"
mkdir -p "$pf_repo/bin" "$pf_repo/plans" "$pf_repo/legacy_dir" "$pf_repo/docs/quests/pf-reloc"
cp "$root/bin/bp3" "$pf_repo/bin/"
cp "$root"/plans/*.yaml "$pf_repo/plans/"
printf '{"version":1,"repo":"preflight-base-repo","lifecycle":"alpha","execution":{"gate":"true"}}\n' > "$pf_repo/backpack.json"
printf 'let profile = 1\n' > "$pf_repo/market_profile.ml"
printf 'let view = 2\n' > "$pf_repo/terminal_view.ml"
printf 'let disk = 3\n' > "$pf_repo/terminal_disk.ml"
printf 'let inside = 4\n' > "$pf_repo/legacy_dir/inside.ml"
cat > "$pf_repo/docs/quests/pf-reloc/quest.json" <<'EOF'
{"version":1,"quest":"pf-reloc","status":"proposed","date":"2026-12-13","title":"Reloc","tldr":"Relocate terminal modules cleanly.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"Flat files.","goal":"Move modules.","demo":["$ bp3 q check pf-reloc"],"success_picture":["Moves pass check."],"preflight_research":{"mode":"full","summary":"Read terminal modules.","files_read":["market_profile.ml","./terminal_view.ml","././terminal_disk.ml"],"sota_refs":[{"source":"https://git-scm.com/docs/git-cat-file","takeaway":"check blob at base"}]}},"scope":{"in":["move"],"out":["none"]},"design":{"summary":"Move into terminal/.","layout":["terminal/"],"names":["reloc"],"concepts":["base"],"alternatives_considered":[{"option":"edit quest","why_rejected":"immutable"}]},"nodes":[{"id":"node-reloc-1-move","title":"Relocate terminal modules","tldr":"Move market profile and terminal modules into terminal/.","kind":"code","lane":"standard","intent":"move","output":"terminal/display.ml","acceptance":{"objective":"moved","prove_by":["make check"],"done_when":"green"}}]}}
EOF
git -C "$pf_repo" init -q -b master
git -C "$pf_repo" config user.email "t@example.com"
git -C "$pf_repo" config user.name "Tester"
git -C "$pf_repo" add -A && git -C "$pf_repo" commit -qm "base: modules and pf-reloc quest"
C_PF_BASE=$(git -C "$pf_repo" rev-parse HEAD)

pf_bp3() { (cd "$pf_repo" && env -u BP3_ROOT BP3_DB="$pf_db" BP3_Q_BIN="$work/repo/g-bin" "$work/repo/bin/bp3" "$@"); }

# 1. Pre-move check passes; create records base commit_sha on create ledger event while schema_version stays 6
out_pf0=$(pf_bp3 q check pf-reloc --format json) || fail "pre-move q check pf-reloc failed: $out_pf0"
echo "$out_pf0" | jq -e '.ok == true and .counts.major == 0' >/dev/null || fail "pre-move q check pf-reloc json: $out_pf0"
out_pfc=$(pf_bp3 q c pf-reloc --file docs/quests/pf-reloc/quest.json) || fail "q c pf-reloc failed: $out_pfc"
echo "$out_pfc" | jq -e '.ok == true and .quest == "pf-reloc"' >/dev/null || fail "q c pf-reloc json: $out_pfc"
[ "$(sqlite3 "$pf_db" "PRAGMA user_version;")" = "6" ] || fail "schema version drifted from 6"
pf_create_sha=$(sqlite3 "$pf_db" "SELECT commit_sha FROM ledger_events WHERE quest = 'pf-reloc' AND node = '' AND edge = 'create';")
[ "$pf_create_sha" = "$C_PF_BASE" ] || fail "expected create.commit_sha=$C_PF_BASE, got $pf_create_sha"

# Move all three researched modules without touching quest.json -> q check and red-ink finish STILL pass!
mkdir -p "$pf_repo/terminal"
git -C "$pf_repo" mv market_profile.ml terminal/display.ml
git -C "$pf_repo" mv terminal_view.ml terminal/view.ml
git -C "$pf_repo" mv terminal_disk.ml terminal/disk.ml
git -C "$pf_repo" commit -qm "feat: relocate terminal modules"
out_pf1=$(pf_bp3 q check pf-reloc --format json) || fail "post-move q check pf-reloc failed: $out_pf1"
echo "$out_pf1" | jq -e '.ok == true and .counts.major == 0' >/dev/null || fail "post-move q check pf-reloc json: $out_pf1"
# Red-ink finish parity on relocated quest (validates via shared Store.file_exists_for_quest)
pf_bp3 red-ink start --quest pf-reloc >/dev/null || fail "red-ink start pf-reloc failed"
out_pf_ri=$(pf_bp3 red-ink finish pf-reloc) || fail "red-ink finish pf-reloc failed after move: $out_pf_ri"
echo "$out_pf_ri" | jq -e '.ok == true and .finished == true' >/dev/null || fail "red-ink finish pf-reloc json: $out_pf_ri"

# 2. Fabricated path, live/base directory paths, and unsafe paths still fail chapter.invalid_preflight_research
mkdir -p "$pf_repo/docs/quests/pf-bad-missing" "$pf_repo/docs/quests/pf-bad-dirs" "$pf_repo/docs/quests/pf-bad-unsafe"
cat > "$pf_repo/docs/quests/pf-bad-missing/quest.json" <<'EOF'
{"version":1,"quest":"pf-bad-missing","status":"proposed","date":"2026-12-13","title":"Missing","tldr":"Bad missing path.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","demo":["d"],"preflight_research":{"mode":"full","summary":"s","files_read":["never_existed.ml"],"sota_refs":[{"source":"https://example.com","takeaway":"t"}]}},"nodes":[{"id":"node-bad-1-missing","title":"Missing","tldr":"Check missing preflight file.","kind":"code","lane":"micro","intent":"i","output":"a.ml","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
cat > "$pf_repo/docs/quests/pf-bad-dirs/quest.json" <<'EOF'
{"version":1,"quest":"pf-bad-dirs","status":"proposed","date":"2026-12-13","title":"Dirs","tldr":"Reject live and base directories.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","demo":["d"],"preflight_research":{"mode":"full","summary":"s","files_read":["terminal","legacy_dir"],"sota_refs":[{"source":"https://example.com","takeaway":"t"}]}},"nodes":[{"id":"node-bad-1-dirs","title":"Dirs","tldr":"Check directory rejection.","kind":"code","lane":"micro","intent":"i","output":"a.ml","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
cat > "$pf_repo/docs/quests/pf-bad-unsafe/quest.json" <<'EOF'
{"version":1,"quest":"pf-bad-unsafe","status":"proposed","date":"2026-12-13","title":"Unsafe","tldr":"Reject unsafe preflight paths.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","demo":["d"],"preflight_research":{"mode":"full","summary":"s","files_read":[".","./","terminal//display.ml"],"sota_refs":[{"source":"https://example.com","takeaway":"t"}]}},"nodes":[{"id":"node-bad-1-unsafe","title":"Unsafe","tldr":"Check unsafe path rejection.","kind":"code","lane":"micro","intent":"i","output":"a.ml","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
if out_miss=$(pf_bp3 q check pf-bad-missing --format json); then fail "never_existed.ml unexpectedly passed: $out_miss"; fi
echo "$out_miss" | jq -e '.ok == false and any(.findings[]; .rule_id == "chapter.invalid_preflight_research" and .severity == "major" and .evidence == "never_existed.ml")' >/dev/null || fail "pf-bad-missing json: $out_miss"
# Pin pf-bad-dirs to C_PF_BASE and delete legacy_dir live so terminal tests live-dir rejection and legacy_dir tests base-commit 'tree' rejection
pf_bp3 q c pf-bad-dirs --file docs/quests/pf-bad-dirs/quest.json --base "$C_PF_BASE" >/dev/null || fail "q c pf-bad-dirs failed"
git -C "$pf_repo" rm -rqf legacy_dir && git -C "$pf_repo" commit -qm "rm legacy_dir for base-tree check"
if out_dirs=$(pf_bp3 q check pf-bad-dirs --format json); then fail "directory paths unexpectedly passed: $out_dirs"; fi
echo "$out_dirs" | jq -e '.ok == false and ([.findings[] | select(.rule_id == "chapter.invalid_preflight_research" and .severity == "major")] | length) == 2' >/dev/null || fail "pf-bad-dirs json: $out_dirs"
if out_unsafe=$(pf_bp3 q check pf-bad-unsafe --format json); then fail "unsafe paths unexpectedly passed: $out_unsafe"; fi
echo "$out_unsafe" | jq -e '.ok == false and ([.findings[] | select(.rule_id == "chapter.invalid_preflight_research" and .severity == "major")] | length) == 3' >/dev/null || fail "pf-bad-unsafe json: $out_unsafe"

# 3. Pre-fix historical quest (create.commit_sha = NULL) and pre-committed multi-wave quest created after moves both pass via intro commit
sqlite3 "$pf_db" "UPDATE ledger_events SET commit_sha = NULL WHERE quest = 'pf-reloc' AND node = '' AND edge = 'create';"
out_hist=$(pf_bp3 q check pf-reloc --format json) || fail "historical NULL create.commit_sha check failed: $out_hist"
echo "$out_hist" | jq -e '.ok == true and .counts.major == 0' >/dev/null || fail "historical NULL check json: $out_hist"

printf 'let wave_mod = 1\n' > "$pf_repo/wave_mod.ml"
mkdir -p "$pf_repo/docs/quests/pf-wave2" "$pf_repo/docs/quests/pf-wave2-head"
cat > "$pf_repo/docs/quests/pf-wave2/quest.json" <<'EOF'
{"version":1,"quest":"pf-wave2","status":"proposed","date":"2026-12-13","title":"Wave2","tldr":"Multi-wave intro commit check.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","demo":["d"],"preflight_research":{"mode":"full","summary":"s","files_read":["wave_mod.ml"],"sota_refs":[{"source":"https://example.com","takeaway":"t"}]}},"nodes":[{"id":"node-wave2-1-work","title":"Wave2","tldr":"Verify multi-wave intro commit resolution.","kind":"code","lane":"micro","intent":"i","output":"a.ml","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
cat > "$pf_repo/docs/quests/pf-wave2-head/quest.json" <<'EOF'
{"version":1,"quest":"pf-wave2-head","status":"proposed","date":"2026-12-13","title":"Wave2Head","tldr":"Multi-wave explicit HEAD check.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","demo":["d"],"preflight_research":{"mode":"full","summary":"s","files_read":["wave_mod.ml"],"sota_refs":[{"source":"https://example.com","takeaway":"t"}]}},"nodes":[{"id":"node-wave2h-1-work","title":"Wave2Head","tldr":"Verify intro commit fallback even with explicit post-move --base.","kind":"code","lane":"micro","intent":"i","output":"a.ml","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
git -C "$pf_repo" add wave_mod.ml docs/quests/pf-wave2/quest.json docs/quests/pf-wave2-head/quest.json
git -C "$pf_repo" commit -qm "docs: pre-commit wave 2 quests before wave 1 move"
C_W0=$(git -C "$pf_repo" rev-parse HEAD)
git -C "$pf_repo" mv wave_mod.ml terminal/wave_mod.ml
git -C "$pf_repo" commit -qm "feat: wave 1 moves wave_mod"
C_W1=$(git -C "$pf_repo" rev-parse HEAD)
pf_bp3 q c pf-wave2 --file docs/quests/pf-wave2/quest.json >/dev/null || fail "q c pf-wave2 failed"
w2_sha=$(sqlite3 "$pf_db" "SELECT commit_sha FROM ledger_events WHERE quest = 'pf-wave2' AND node = '' AND edge = 'create';")
[ "$w2_sha" = "$C_W0" ] || fail "pf-wave2 expected intro commit $C_W0, got $w2_sha"
out_w2=$(pf_bp3 q check pf-wave2 --format json) || fail "q check pf-wave2 failed: $out_w2"
echo "$out_w2" | jq -e '.ok == true and .counts.major == 0' >/dev/null || fail "q check pf-wave2 json: $out_w2"
# Explicit post-move --base HEAD (without --prepare-desk) records C_W1, yet q check STILL passes via intro commit C_W0
pf_bp3 q c pf-wave2-head --file docs/quests/pf-wave2-head/quest.json --base HEAD >/dev/null || fail "q c pf-wave2-head --base HEAD failed"
w2h_sha=$(sqlite3 "$pf_db" "SELECT commit_sha FROM ledger_events WHERE quest = 'pf-wave2-head' AND node = '' AND edge = 'create';")
[ "$w2h_sha" = "$C_W1" ] || fail "pf-wave2-head expected HEAD $C_W1, got $w2h_sha"
out_w2h=$(pf_bp3 q check pf-wave2-head --format json) || fail "q check pf-wave2-head failed: $out_w2h"
echo "$out_w2h" | jq -e '.ok == true and .counts.major == 0' >/dev/null || fail "q check pf-wave2-head json: $out_w2h"

# 4. --base <sha> works without --prepare-desk for untracked quests; invalid --base fails E_NOT_FOUND before SQLite write; unborn HEAD allowed
mkdir -p "$pf_repo/docs/quests/pf-explicit-base"
cat > "$pf_repo/docs/quests/pf-explicit-base/quest.json" <<'EOF'
{"version":1,"quest":"pf-explicit-base","status":"proposed","date":"2026-12-13","title":"ExplicitBase","tldr":"Untracked quest pinned via --base.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","demo":["d"],"preflight_research":{"mode":"full","summary":"s","files_read":["market_profile.ml"],"sota_refs":[{"source":"https://example.com","takeaway":"t"}]}},"nodes":[{"id":"node-expbase-1-work","title":"ExplicitBase","tldr":"Verify explicit --base without --prepare-desk.","kind":"code","lane":"micro","intent":"i","output":"a.ml","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
pf_bp3 q c pf-explicit-base --file docs/quests/pf-explicit-base/quest.json --base "$C_PF_BASE" >/dev/null || fail "q c --file --base without --prepare-desk failed"
exp_sha=$(sqlite3 "$pf_db" "SELECT commit_sha FROM ledger_events WHERE quest = 'pf-explicit-base' AND node = '' AND edge = 'create';")
[ "$exp_sha" = "$C_PF_BASE" ] || fail "pf-explicit-base expected $C_PF_BASE, got $exp_sha"
out_exp=$(pf_bp3 q check pf-explicit-base --format json) || fail "q check pf-explicit-base failed: $out_exp"
echo "$out_exp" | jq -e '.ok == true and .counts.major == 0' >/dev/null || fail "q check pf-explicit-base json: $out_exp"
pf_bp3 q c pf-plain-base --base "$C_PF_BASE" >/dev/null || fail "q c plain --base failed"
plain_sha=$(sqlite3 "$pf_db" "SELECT commit_sha FROM ledger_events WHERE quest = 'pf-plain-base' AND node = '' AND edge = 'create';")
[ "$plain_sha" = "$C_PF_BASE" ] || fail "pf-plain-base expected $C_PF_BASE, got $plain_sha"

mkdir -p "$pf_repo/docs/quests/pf-bad-base"
cat > "$pf_repo/docs/quests/pf-bad-base/quest.json" <<'EOF'
{"version":1,"quest":"pf-bad-base","status":"proposed","date":"2026-12-13","title":"BadBase","tldr":"Invalid --base refusal.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"preflight_research":{"mode":"waived","reason":"micro test"}},"nodes":[{"id":"node-badbase-1-work","title":"BadBase","tldr":"Verify invalid --base refuses before SQLite write.","kind":"code","lane":"micro","intent":"i","output":"a.ml","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
rc=0; out_bb=$(pf_bp3 q c pf-bad-base --file docs/quests/pf-bad-base/quest.json --base nonexistent-ref 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "invalid --base --file rc=$rc: $out_bb"
echo "$out_bb" | jq -e '.ok == false and .error.code == "E_NOT_FOUND"' >/dev/null || fail "invalid --base --file code: $out_bb"
[ "$(sqlite3 "$pf_db" "SELECT COUNT(*) FROM quests WHERE slug = 'pf-bad-base';")" = "0" ] || fail "invalid --base --file left partial SQLite quest row"
rc=0; out_bp=$(pf_bp3 q c pf-bad-plain --base nonexistent-ref 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "invalid --base plain rc=$rc: $out_bp"
echo "$out_bp" | jq -e '.ok == false and .error.code == "E_NOT_FOUND"' >/dev/null || fail "invalid --base plain code: $out_bp"
[ "$(sqlite3 "$pf_db" "SELECT COUNT(*) FROM quests WHERE slug = 'pf-bad-plain';")" = "0" ] || fail "invalid --base plain left partial SQLite quest row"

unborn_repo="$work/unborn-head-repo"
unborn_db="$work/unborn-head.sqlite"
mkdir -p "$unborn_repo/plans"
cp "$root"/plans/*.yaml "$unborn_repo/plans/"
git -C "$unborn_repo" init -q -b master
out_ub=$(cd "$unborn_repo" && env -u BP3_ROOT BP3_DB="$unborn_db" BP3_Q_BIN="$work/repo/g-bin" "$work/repo/bin/bp3" q c unborn-q) || fail "q c on unborn HEAD failed: $out_ub"
echo "$out_ub" | jq -e '.ok == true and .quest == "unborn-q"' >/dev/null || fail "unborn HEAD q c json: $out_ub"
[ "$(sqlite3 "$unborn_db" "SELECT COALESCE(commit_sha, 'NULL') FROM ledger_events WHERE quest = 'unborn-q' AND node = '' AND edge = 'create';")" = "NULL" ] || fail "unborn HEAD expected NULL commit_sha"

# --- Ticket #132 & #124: strict bp3 q check --file (path, dir, slug, digest, strict flags) & embedded owner signoff lint ---
mkdir -p "$pf_repo/docs/quests/qc-file-demo"
cat > "$pf_repo/docs/quests/qc-file-demo/quest.json" <<'EOF'
{"version":1,"quest":"qc-file-demo","status":"proposed","date":"2026-12-18","title":"File Check Demo","tldr":"Valid canonical quest book.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"preflight_research":{"mode":"waived","reason":"micro test"}},"nodes":[{"id":"node-qc-1-check","node":"qc.1","title":"qc-check","tldr":"Validate canonical quest check behavior.","kind":"code","lane":"micro","intent":"Implement check.","output":"src/a.ml","acceptance":{"objective":"ok","prove_by":["make check"],"done_when":"green"}}]}}
EOF
cat > "$pf_repo/docs/quests/qc-file-demo/quest.red-ink.json" <<'EOF'
{"version":1,"quest":"qc-file-demo","status":"proposed","date":"2026-12-18","title":"File Check Demo","tldr":"Broken working copy with empty node tldr.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"preflight_research":{"mode":"waived","reason":"micro test"}},"nodes":[{"id":"node-qc-1-check","node":"qc.1","title":"qc-check","tldr":"","kind":"code","lane":"micro","intent":"Implement check.","output":"src/a.ml","acceptance":{"objective":"ok","prove_by":["make check"],"done_when":"green"}}]}}
EOF
cat > "$work/other-slug-quest.json" <<'EOF'
{"version":1,"quest":"different-quest","status":"proposed","date":"2026-12-18","title":"Other","tldr":"Mismatched slug.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"preflight_research":{"mode":"waived","reason":"micro test"}},"nodes":[{"id":"node-qc-1-check","node":"qc.1","title":"qc-check","tldr":"Valid single-line summary for node.","kind":"code","lane":"micro","intent":"Implement check.","output":"src/a.ml","acceptance":{"objective":"ok","prove_by":["make check"],"done_when":"green"}}]}}
EOF
# 1. Missing file and directory path -> E_NOT_FOUND (exit 2)
rc=0; out_nf=$(pf_bp3 q check qc-file-demo --file /nonexistent/quest.json 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "q check missing --file rc=$rc: $out_nf"
echo "$out_nf" | jq -e '.ok == false and .error.code == "E_NOT_FOUND"' >/dev/null || fail "q check missing --file code: $out_nf"
rc=0; out_dir=$(pf_bp3 q check qc-file-demo --file "$work" 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "q check directory --file rc=$rc: $out_dir"
echo "$out_dir" | jq -e '.ok == false and .error.code == "E_NOT_FOUND"' >/dev/null || fail "q check directory --file code: $out_dir"
# 2. Unknown flag & duplicate flag -> E_USAGE (exit 2)
rc=0; out_unk=$(pf_bp3 q check qc-file-demo --commit abc123 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "q check unknown flag rc=$rc: $out_unk"
echo "$out_unk" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null || fail "q check unknown flag code: $out_unk"
rc=0; out_dup=$(pf_bp3 q check qc-file-demo --file docs/quests/qc-file-demo/quest.json --file docs/quests/qc-file-demo/quest.red-ink.json 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "q check duplicate --file rc=$rc: $out_dup"
echo "$out_dup" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null || fail "q check duplicate --file code: $out_dup"
# 3. Mismatched spec.quest -> E_INVALID_SPEC (exit 1)
rc=0; out_mis=$(pf_bp3 q check qc-file-demo --file "$work/other-slug-quest.json" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "q check slug mismatch rc=$rc: $out_mis"
echo "$out_mis" | jq -e '.ok == false and .error.code == "E_INVALID_SPEC" and .error.facts.expected_quest == "qc-file-demo" and .error.facts.actual_quest == "different-quest"' >/dev/null || fail "q check slug mismatch code: $out_mis"
# 4. Canonical quest.json passes with resolved file & digest; broken relative & absolute working copies fail exit 1 with working copy's file & distinct digest
out_canon=$(pf_bp3 q check qc-file-demo --format json) || fail "q check canonical failed: $out_canon"
canon_dig=$(echo "$out_canon" | jq -r .digest)
echo "$out_canon" | jq -e '.ok == true and (.file | endswith("docs/quests/qc-file-demo/quest.json")) and (.digest | test("^[0-9a-f]{32}$"))' >/dev/null || fail "q check canonical json: $out_canon"
rc=0; out_rel=$(pf_bp3 q check qc-file-demo --file docs/quests/qc-file-demo/quest.red-ink.json --format json 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "q check broken relative --file rc=$rc: $out_rel"
rel_dig=$(echo "$out_rel" | jq -r .digest)
echo "$out_rel" | jq -e '.ok == false and (.file | endswith("docs/quests/qc-file-demo/quest.red-ink.json")) and (.digest | test("^[0-9a-f]{32}$")) and any(.findings[]; .rule_id == "chapter.missing_node_tldr" and .severity == "major")' >/dev/null || fail "q check broken relative --file json: $out_rel"
[ "$rel_dig" != "$canon_dig" ] || fail "broken working copy digest matched canonical digest"
rc=0; out_abs=$(pf_bp3 q check qc-file-demo --file "$pf_repo/docs/quests/qc-file-demo/quest.red-ink.json" --format json 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "q check broken absolute --file rc=$rc: $out_abs"
[ "$(echo "$out_abs" | jq -r .digest)" = "$rel_dig" ] || fail "absolute and relative --file digests differed"
[ "$(echo "$out_abs" | jq -r .file)" = "$(echo "$out_rel" | jq -r .file)" ] || fail "absolute and relative --file resolved paths differed"
# 5. Embedded pre-code owner signoff prose emits Minor chapter.embedded_owner_signoff (exit 0)
cat > "$work/signoff-quest.json" <<'EOF'
{"version":1,"quest":"qc-file-demo","status":"proposed","date":"2026-12-18","title":"Signoff Lint Demo","tldr":"Check embedded owner signoff lint.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"preflight_research":{"mode":"waived","reason":"micro test"}},"nodes":[{"id":"node-snap-1-capture","node":"snap.1","title":"snap-capture","tldr":"Capture snapshot after owner signoff.","kind":"code","lane":"micro","intent":"Before snap.1, require owner agreement on retention policy.","output":"src/snap.ml","acceptance":{"objective":"ok","prove_by":["make check"],"done_when":"green"}}]}}
EOF
out_so=$(pf_bp3 q check qc-file-demo --file "$work/signoff-quest.json" --format json) || fail "q check embedded signoff should exit 0 (minor): $out_so"
echo "$out_so" | jq -e '.ok == true and .counts.minor >= 1 and any(.findings[]; .rule_id == "chapter.embedded_owner_signoff" and .severity == "minor" and .evidence == "node-snap-1-capture")' >/dev/null || fail "q check embedded signoff json: $out_so"

# --- Ticket #121: compact bp3 q approve [<quest> [<node>]] --show & --expect-seq/--commit CAS ---
ca_repo="$work/compact-approve-repo"
ca_db="$work/compact-approve.sqlite"
ca_desks="$work/compact-approve-desks"
mkdir -p "$ca_repo/plans" "$ca_repo/docs/quests/ca-q1" "$ca_desks"
cp "$root"/plans/*.yaml "$ca_repo/plans/"
printf '{"version":1,"repo":"compact-approve-repo","lifecycle":"alpha","execution":{"gate":"true"}}\n' > "$ca_repo/backpack.json"
cat > "$ca_repo/docs/quests/ca-q1/quest.json" <<'EOF'
{"version":1,"quest":"ca-q1","status":"proposed","date":"2026-12-18","title":"Compact Approve","tldr":"Verify compact human-actor approval.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"preflight_research":{"mode":"waived","reason":"test"}},"nodes":[{"id":"node-ca-actor-1","node":"ca.1","title":"ca-actor","tldr":"Verify hardware action live.","kind":"human-actor","lane":"micro","intent":"Run live check.","output":"docs/ok.md","acceptance":{"objective":"verified","prove_by":["live"],"done_when":"approved"}}]}}
EOF
git -C "$ca_repo" init -q -b master
git -C "$ca_repo" config user.email "t@example.com"
git -C "$ca_repo" config user.name "Tester"
git -C "$ca_repo" add -A && git -C "$ca_repo" commit -qm "base compact approve repo"
C_CA_MASTER=$(git -C "$ca_repo" rev-parse HEAD)

ca_bp3() { (cd "$ca_repo" && env -u BP3_ROOT BP3_DB="$ca_db" BP3_DESKS_DIR="$ca_desks" BP3_Q_BIN="$work/repo/g-bin" "$work/repo/bin/bp3" "$@"); }

# 1. Pre-git-root -h works for compact bp3 q approve
for hargs in "approve -h" "approve --help" "approve ca-q1 -h"; do
  # shellcheck disable=SC2086
  out_h=$(cd "$work/outside-git" && BP3_Q_BIN="$work/repo/g-bin" "$work/repo/bin/bp3" q $hargs) || fail "outside-git compact approve help failed: $hargs"
  echo "$out_h" | grep -q "bp3 q approve" || fail "compact approve help text ($hargs): $out_h"
done

# 2. 0 pending -> E_NOT_FOUND (exit 2)
rc=0; out_zero=$(ca_bp3 q approve --show 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "0 pending expected exit 2, got $rc: $out_zero"
echo "$out_zero" | jq -e '.ok == false and .error.code == "E_NOT_FOUND"' >/dev/null || fail "0 pending code: $out_zero"

# 3. 1 pending with active quest desk whose HEAD differs from master
out_init=$(ca_bp3 q c ca-q1 --file docs/quests/ca-q1/quest.json --prepare-desk) || fail "ca-q1 init failed: $out_init"
ca_desk=$(echo "$out_init" | jq -r .desk)
echo "desk change 1" > "$ca_desk/desk.txt"
git -C "$ca_desk" add desk.txt && git -C "$ca_desk" commit -qm "desk commit 1"
C_DESK_1=$(git -C "$ca_desk" rev-parse HEAD)
C_DESK_1_SHORT=$(git -C "$ca_desk" rev-parse --short=7 HEAD)
[ "$C_DESK_1" != "$C_CA_MASTER" ] || fail "expected desk HEAD to differ from master"

# --show resolves sole pending node & desk HEAD even from main repo root
out_show=$(ca_bp3 q approve --show) || fail "compact approve --show failed: $out_show"
echo "$out_show" | jq -e --arg desk "$ca_desk" --arg hc "$C_DESK_1" \
  '.ok == true and .quest == "ca-q1" and .node == "node-ca-actor-1" and .kind == "human-actor" and .tldr == "Verify hardware action live." and .desk == $desk and .seq == 1 and .head_commit == $hc' >/dev/null \
  || fail "compact approve --show json: $out_show"
out_tbl=$(ca_bp3 q approve --show --format table) || fail "compact approve --show table failed: $out_tbl"
echo "$out_tbl" | grep -q "node-ca-actor-1" || fail "compact approve --show table: $out_tbl"

# 4. --show and --expect-seq refused on non-approve verbs (E_USAGE, exit 2)
rc=0; out_nu1=$(ca_bp3 q r --show 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "q r --show expected exit 2, got $rc: $out_nu1"
echo "$out_nu1" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "q r --show code: $out_nu1"
rc=0; out_nu2=$(ca_bp3 q ca-q1 n node-ca-actor-1 e block --expect-seq 1 --reason "bad" 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "block --expect-seq expected exit 2, got $rc: $out_nu2"
echo "$out_nu2" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "block --expect-seq code: $out_nu2"

# 5. human-actor still refuses agent & yolo deciders (E_HUMAN_REQUIRED)
rc=0; out_ag=$(ca_bp3 q approve --expect-seq 1 --commit "$C_DESK_1_SHORT" --reason "agent try" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "agent compact approve rc=$rc: $out_ag"
echo "$out_ag" | jq -e '.error.code == "E_HUMAN_REQUIRED"' >/dev/null || fail "agent compact approve: $out_ag"
rc=0; out_yo=$(BP3_DECIDER=human-approved-llm-yolo ca_bp3 q approve --expect-seq 1 --commit "$C_DESK_1_SHORT" --reason "yolo try" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "yolo compact approve rc=$rc: $out_yo"
echo "$out_yo" | jq -e '.error.code == "E_HUMAN_REQUIRED" and .error.facts.kind == "human-actor"' >/dev/null || fail "yolo compact approve: $out_yo"

# 6. State drift: advancing seq via dep refuses E_STALE_WORLD with 0 approve ledger writes
ca_bp3 q ca-q1 dep node-ca-actor-1 --depends-on "" --reason "bump seq" >/dev/null
events_before=$(sqlite3 "$ca_db" "SELECT COUNT(*) FROM ledger_events WHERE quest='ca-q1' AND node='node-ca-actor-1' AND edge='approve';")
[ "$events_before" = "0" ] || fail "expected 0 approve events before drift test"
rc=0; out_stale=$(BP3_DECIDER=human ca_bp3 q approve --expect-seq 1 --commit "$C_DESK_1_SHORT" --reason "stale seq" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "stale seq rc=$rc: $out_stale"
echo "$out_stale" | jq -e '.error.code == "E_STALE_WORLD" and .error.facts.expected_seq == 1 and .error.facts.actual_seq == 2' >/dev/null || fail "stale seq refusal: $out_stale"
[ "$(sqlite3 "$ca_db" "SELECT COUNT(*) FROM ledger_events WHERE quest='ca-q1' AND node='node-ca-actor-1' AND edge='approve';")" = "0" ] || fail "E_STALE_WORLD wrote ledger event"

# 7. Commit drift: advancing desk HEAD refuses E_COMMIT_MISMATCH with 0 approve ledger writes
echo "desk change 2" > "$ca_desk/desk2.txt"
git -C "$ca_desk" add desk2.txt && git -C "$ca_desk" commit -qm "desk commit 2"
C_DESK_2=$(git -C "$ca_desk" rev-parse HEAD)
C_DESK_2_SHORT=$(git -C "$ca_desk" rev-parse --short=7 HEAD)
rc=0; out_cm=$(BP3_DECIDER=human ca_bp3 q approve --expect-seq 2 --commit "$C_DESK_1_SHORT" --reason "stale commit" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "stale commit rc=$rc: $out_cm"
echo "$out_cm" | jq -e '.error.code == "E_COMMIT_MISMATCH"' >/dev/null || fail "stale commit refusal: $out_cm"
[ "$(sqlite3 "$ca_db" "SELECT COUNT(*) FROM ledger_events WHERE quest='ca-q1' AND node='node-ca-actor-1' AND edge='approve';")" = "0" ] || fail "E_COMMIT_MISMATCH wrote ledger event"

# 8. Happy path: updated --expect-seq 2 + short SHA succeeds and persists approved_commit in extra_json
out_ok=$(BP3_DECIDER=human ca_bp3 q approve --expect-seq 2 --commit "$C_DESK_2_SHORT" --reason "verified live") || fail "compact approve happy path failed: $out_ok"
echo "$out_ok" | jq -e --arg hc "$C_DESK_2" \
  '.ok == true and .quest == "ca-q1" and .node == "node-ca-actor-1" and .state == "landed" and .fin == "node_fin" and .commit == null and .decider == "human" and .approved_commit == $hc' >/dev/null \
  || fail "compact approve happy path json: $out_ok"
extra_ac=$(sqlite3 "$ca_db" "SELECT json_extract(extra_json, '$.approved_commit') FROM ledger_events WHERE quest='ca-q1' AND node='node-ca-actor-1' AND edge='approve';")
[ "$extra_ac" = "$C_DESK_2" ] || fail "expected approved_commit=$C_DESK_2 in extra_json, got $extra_ac"

# 9. 2 pending -> E_CONFLICT (exit 1) listing both candidates; explicit <quest> <node> succeeds
ca_bp3 q c ca-q2 >/dev/null
ca_bp3 q ca-q2 c g-one --kind human-gate >/dev/null
ca_bp3 q ca-q2 c g-two --kind human-actor >/dev/null
rc=0; out_conf=$(ca_bp3 q approve --show 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "2 pending expected exit 1, got $rc: $out_conf"
echo "$out_conf" | jq -e '.ok == false and .error.code == "E_CONFLICT" and (.error.facts.candidates | length) == 2' >/dev/null || fail "2 pending conflict json: $out_conf"
out_exp=$(ca_bp3 q approve ca-q2 g-two --show) || fail "explicit approve --show failed: $out_exp"
echo "$out_exp" | jq -e '.ok == true and .quest == "ca-q2" and .node == "g-two" and .kind == "human-actor"' >/dev/null || fail "explicit approve --show json: $out_exp"

# 10. Ticket #143: BP3_DECIDER=human-lgtm-from-llm-session on human-gate & human-actor + help + distinct ledger/q r surfacing
out_ap_h=$(ca_bp3 q approve -h) || fail "q approve -h failed"
echo "$out_ap_h" | grep -qF "human-lgtm-from-llm-session" || fail "q approve -h missing human-lgtm-from-llm-session: $out_ap_h"
echo "$out_ap_h" | grep -qF "never autonomous" || fail "q approve -h missing never autonomous guidance: $out_ap_h"
# Preserves --expect-seq and --commit CAS checks under human-lgtm-from-llm-session
rc=0; out_lgtm_stale=$(BP3_DECIDER=human-lgtm-from-llm-session ca_bp3 q approve ca-q2 g-two --expect-seq 99 --commit "$C_CA_MASTER" --reason "bad seq" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "lgtm stale seq rc=$rc: $out_lgtm_stale"
echo "$out_lgtm_stale" | jq -e '.error.code == "E_STALE_WORLD"' >/dev/null || fail "lgtm stale seq code: $out_lgtm_stale"
rc=0; out_lgtm_cm=$(BP3_DECIDER=human-lgtm-from-llm-session ca_bp3 q approve ca-q2 g-two --expect-seq 1 --commit "$C_DESK_2" --reason "bad commit" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "lgtm commit mismatch rc=$rc: $out_lgtm_cm"
echo "$out_lgtm_cm" | jq -e '.error.code == "E_COMMIT_MISMATCH"' >/dev/null || fail "lgtm commit mismatch code: $out_lgtm_cm"
# Succeeds on human-actor (explicit) and human-gate (auto-resolved once sole pending)
out_lgtm_actor=$(BP3_DECIDER=human-lgtm-from-llm-session ca_bp3 q approve ca-q2 g-two --expect-seq 1 --commit "$C_CA_MASTER" --reason "owner confirmed Caps->Option in chat") || fail "lgtm approve human-actor failed: $out_lgtm_actor"
echo "$out_lgtm_actor" | jq -e --arg hc "$C_CA_MASTER" \
  '.ok == true and .kind == "human-actor" and .state == "landed" and .fin == "node_fin" and .decider == "human-lgtm-from-llm-session" and .approved_commit == $hc' >/dev/null \
  || fail "lgtm approve human-actor json: $out_lgtm_actor"
out_lgtm_gate=$(BP3_DECIDER=human-lgtm-from-llm-session ca_bp3 q approve --expect-seq 1 --commit "$C_CA_MASTER" --reason "owner LGTM on gate in chat") || fail "lgtm approve human-gate failed: $out_lgtm_gate"
echo "$out_lgtm_gate" | jq -e '.ok == true and .quest == "ca-q2" and .node == "g-one" and .kind == "human-gate" and .state == "landed" and .decider == "human-lgtm-from-llm-session"' >/dev/null \
  || fail "lgtm approve human-gate json: $out_lgtm_gate"
# SQLite ledger persists decider=human-lgtm-from-llm-session distinctly (not human)
lgtm_db_dec=$(sqlite3 "$ca_db" "SELECT decider FROM ledger_events WHERE quest='ca-q2' AND node='g-two' AND edge='approve';")
[ "$lgtm_db_dec" = "human-lgtm-from-llm-session" ] || fail "expected ledger decider=human-lgtm-from-llm-session, got $lgtm_db_dec"
# bp3 q r <quest> and bp3 q <quest> n <node> r surface distinct decider without conflating with human or yolo_approvals
out_qr_lgtm=$(ca_bp3 q r ca-q2 --format json) || fail "q r ca-q2 failed: $out_qr_lgtm"
echo "$out_qr_lgtm" | jq -e '.yolo_approvals == [] and (.approvals | length) == 2 and any(.approvals[]; .node == "g-two" and .kind == "human-actor" and .decider == "human-lgtm-from-llm-session") and any(.approvals[]; .node == "g-one" and .kind == "human-gate" and .decider == "human-lgtm-from-llm-session") and any(.nodes[]; .node == "g-two" and .approval.decider == "human-lgtm-from-llm-session")' >/dev/null \
  || fail "q r ca-q2 distinct approval decider: $out_qr_lgtm"
out_nr_lgtm=$(ca_bp3 q ca-q2 n g-two r --format json) || fail "q ca-q2 n g-two r failed: $out_nr_lgtm"
echo "$out_nr_lgtm" | jq -e '.approval.decider == "human-lgtm-from-llm-session" and .approval.reason == "owner confirmed Caps->Option in chat"' >/dev/null \
  || fail "q n r distinct approval decider: $out_nr_lgtm"
out_qr_human=$(ca_bp3 q r ca-q1 --format json) || fail "q r ca-q1 failed: $out_qr_human"
echo "$out_qr_human" | jq -e 'any(.approvals[]; .node == "node-ca-actor-1" and .decider == "human") and any(.nodes[]; .node == "node-ca-actor-1" and .approval.decider == "human")' >/dev/null \
  || fail "q r ca-q1 human decider: $out_qr_human"

# --- cli-output-standard doors.1: --format=val, dup refusal, --format list on collection doors, E_USAGE on non-collections ---
out_qr_eq=$(ca_bp3 q r --format=json) || fail "q r --format=json failed: $out_qr_eq"
echo "$out_qr_eq" | jq -e '.ok == true and (.quests | length) >= 2' >/dev/null || fail "q r --format=json verdict: $out_qr_eq"
out_qr_list=$(ca_bp3 q r --format=list) || fail "q r --format=list failed: $out_qr_list"
echo "$out_qr_list" | grep -qx "ca-q1" || fail "q r --format=list missing ca-q1: $out_qr_list"
echo "$out_qr_list" | grep -qx "ca-q2" || fail "q r --format=list missing ca-q2: $out_qr_list"
# Non-collection q doors refuse --format list with E_USAGE (exit 2)
for bad_cmd in \
  "q r ca-q1 --format list" \
  "q ca-q1 r --format=list" \
  "q ca-q1 n node-ca-actor-1 r --format list" \
  "q c dup-bad --format list" \
  "q r --format=json --format table" \
  "q ca-q1 r --format json --format=table"; do
  rc=0
  # shellcheck disable=SC2086
  out_bad=$(ca_bp3 $bad_cmd 2>&1) || rc=$?
  [ "$rc" -eq 2 ] || fail "$bad_cmd expected exit 2, got $rc: $out_bad"
  echo "$out_bad" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "$bad_cmd expected E_USAGE: $out_bad"
done
# Icebox --format list works on listing, refused on exact slug
mkdir -p "$ca_repo/docs/icebox"
printf '{"version":1,"slug":"ib-one","date":"2026-12-18","status":"frozen","title":"Icebox One","tldr":"t","context":"c","shape":"s","blockers":[],"promotion_trigger":"p"}\n' > "$ca_repo/docs/icebox/ib-one.json"
out_ib_list=$(ca_bp3 q icebox r --format=list) || fail "q icebox r --format=list failed: $out_ib_list"
[ "$out_ib_list" = "ib-one" ] || fail "q icebox r --format=list expected ib-one, got: $out_ib_list"
out_ib_empty=$(ca_bp3 q icebox r nomatchxyz --format=list) || fail "q icebox r empty --format=list failed: $out_ib_empty"
[ -z "$out_ib_empty" ] || fail "q icebox r empty --format=list expected empty, got: $out_ib_empty"
rc=0; out_ib_bad=$(ca_bp3 q icebox r ib-one --format list 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "q icebox r <slug> --format list expected exit 2, got $rc: $out_ib_bad"
echo "$out_ib_bad" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "q icebox r <slug> --format list code: $out_ib_bad"
# harness desk list / worktree list: --format=list (run_id), --format=table (target_dirty), dup refusal
out_dl_list=$(ca_bp3 harness desk list --format=list) || fail "desk list --format=list failed: $out_dl_list"
echo "$out_dl_list" | grep -qx "quest-ca-q1" || fail "desk list --format=list missing quest-ca-q1: $out_dl_list"
out_wt_list=$(ca_bp3 worktree list --format list) || fail "worktree list --format list failed: $out_wt_list"
[ "$out_dl_list" = "$out_wt_list" ] || fail "harness desk list and worktree list diverged: $out_dl_list vs $out_wt_list"
out_dl_tbl=$(ca_bp3 harness desk list --format=table) || fail "desk list --format=table failed: $out_dl_tbl"
echo "$out_dl_tbl" | grep -q "target_dirty" || fail "desk list table missing target_dirty: $out_dl_tbl"
echo "$out_dl_tbl" | grep -q "quest-ca-q1" || fail "desk list table missing quest-ca-q1: $out_dl_tbl"
rc=0; out_dl_dup=$(ca_bp3 harness desk list --format=json --format table 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "desk list dup --format expected exit 2, got $rc: $out_dl_dup"
echo "$out_dl_dup" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "desk list dup --format code: $out_dl_dup"
# pass list: --format=list, --format=table, dup refusal
out_pl_list=$(ca_bp3 pass list --format=list) || fail "pass list --format=list failed: $out_pl_list"
echo "$out_pl_list" | grep -qx "entry:codebase-spirit" || fail "pass list --format=list missing entry:codebase-spirit: $out_pl_list"
echo "$out_pl_list" | grep -qx "exit:red-chair" || fail "pass list --format=list missing exit:red-chair: $out_pl_list"
out_pl_tbl=$(ca_bp3 pass list --format=table) || fail "pass list --format=table failed: $out_pl_tbl"
echo "$out_pl_tbl" | grep -q "STAGE" || fail "pass list --format=table missing header: $out_pl_tbl"
rc=0; out_pl_dup=$(ca_bp3 pass list --format=json --format list 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "pass list dup --format expected exit 2, got $rc: $out_pl_dup"
echo "$out_pl_dup" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "pass list dup --format code: $out_pl_dup"

echo "g tests: ok"
