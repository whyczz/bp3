#!/usr/bin/env bash
# Integration fixture for top-level `bp3 red-ink` SQLite v4 slice FSM (fsm.1, Ticket #35).
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export BP3_DB="$work/bp3.sqlite"
export HOME="$work/home"
mkdir -p "$work/home"

fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir -p "$work/repo/bin" "$work/repo/plans" "$work/repo/src" \
  "$work/repo/docs/quests/demo" "$work/repo/docs/quests/q-prop" \
  "$work/repo/docs/quests/q-landed" "$work/repo/docs/maps/m-demo"
cp "$root/bin/bp3" "$work/repo/bin/"
cp "$root/_build/default/src/quest/main.exe" "$work/repo/bp3-bin"
cp "$root"/plans/*.yaml "$work/repo/plans/"
echo "let x = 1" > "$work/repo/src/core.ml"

cat > "$work/repo/backpack.json" <<'JSON'
{
  "version": 1,
  "repo": "ri-test",
  "lifecycle": "alpha",
  "execution": { "gate": "make check" },
  "release": { "target": "master" }
}
JSON

cat > "$work/repo/docs/quests/demo/quest.json" <<'JSON'
{
  "version": 1,
  "quest": "demo",
  "status": "proposed",
  "title": "Demo Red-Ink Quest",
  "tldr": "Exercise bp3 red-ink FSM lifecycle.",
  "bump": "minor",
  "lifecycle": "alpha",
  "chapters": {
    "shape": {
      "problem": "Prose willpower drifts.",
      "goal": "Enforce slice transitions in OCaml.",
      "demo": ["$ bp3 red-ink start --quest demo", "-> ok:true"],
      "success_picture": ["Zero skipped LGTM gates."],
      "preflight_research": {
        "mode": "full",
        "summary": "Audited core files and SOTA.",
        "files_read": ["src/core.ml"],
        "sota_refs": [{"source": "https://example.com/sota", "takeaway": "CLI state beats prose."}]
      }
    },
    "scope": {"in": ["fsm"], "out": ["gui"]},
    "design": {
      "layout": ["src/core.ml"],
      "names": ["core.1"],
      "concepts": ["event fold"],
      "alternatives_considered": [{"option": "json file", "why_rejected": "dirty tree"}]
    },
    "nodes": [
      {
        "id": "node-core-1-fsm",
        "node": "core.1",
        "title": "core-fsm",
        "tldr": "Implement pure core FSM logic and unit tests.",
        "kind": "code",
        "lane": "standard",
        "intent": "Build core FSM.",
        "output": "src/core.ml",
        "acceptance": {"objective": "Ship core", "prove_by": ["make check"], "done_when": "green"}
      }
    ]
  }
}
JSON

cp "$work/repo/docs/quests/demo/quest.json" "$work/repo/docs/quests/q-prop/quest.json"
jq '.quest = "q-prop"' "$work/repo/docs/quests/q-prop/quest.json" > "$work/qp.tmp" && mv "$work/qp.tmp" "$work/repo/docs/quests/q-prop/quest.json"

cp "$work/repo/docs/quests/demo/quest.json" "$work/repo/docs/quests/q-landed/quest.json"
jq '.quest = "q-landed" | .status = "landed"' "$work/repo/docs/quests/q-landed/quest.json" > "$work/ql.tmp" && mv "$work/ql.tmp" "$work/repo/docs/quests/q-landed/quest.json"

cat > "$work/repo/docs/maps/m-demo/map.json" <<'JSON'
{
  "version": 1,
  "id": "m-demo",
  "title": "Demo Recursive Map",
  "tldr": "Test recursive map red-ink slice expansion.",
  "context": "Map context.",
  "status": "proposed",
  "lifecycle": "alpha",
  "tracks": [{"id": "core", "title": "Core"}],
  "quests": [
    {"slug": "q-landed", "track": "core", "summary": "Already landed", "owns": ["src/old/**"]},
    {"slug": "q-prop", "track": "core", "summary": "Proposed quest", "depends_on": ["q-landed"], "owns": ["src/core.ml"]},
    {"slug": "q-ice", "track": "core", "summary": "Icebox", "owns": [], "icebox": ["docs/icebox/q-ice.json"], "trigger": "later"}
  ]
}
JSON
mkdir -p "$work/repo/docs/icebox"
echo '{"slug":"q-ice","title":"Ice","status":"icebox"}' > "$work/repo/docs/icebox/q-ice.json"

cd "$work/repo"
git init -q -b master
git config user.email t@t.t; git config user.name t
git add . && git commit -qm "init"

ri() { BP3_Q_BIN="$work/repo/bp3-bin" ./bin/bp3 red-ink "$@"; }

# 1. Start single quest session (with derived downstream_dependents + baseline_metrics)
out=$(ri start --quest demo) || fail "start demo failed: $out"
echo "$out" | jq -e '.ok == true and .current_slice == "shape" and .turns_in_slice == 0 and .breaker_state == "clear" and .action == "CONTINUE" and .downstream_dependents == []' >/dev/null || fail "start json: $out"
[ -f docs/quests/demo/quest.red-ink.json ] || fail "working copy not created"
bm_json=$(sqlite3 "$BP3_DB" "SELECT payload_json FROM red_ink_events WHERE target_slug='demo' AND kind='start' LIMIT 1;")
echo "$bm_json" | jq -e '.baseline_metrics.active_items > 0 and .baseline_metrics.compact_bytes > 0' >/dev/null || fail "baseline_metrics missing in Start payload: $bm_json"

# Duplicate start refuses E_CONFLICT
rc=0; dup=$(ri start --quest demo 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "duplicate start rc=$rc: $dup"
echo "$dup" | jq -e '.error.code == "E_CONFLICT"' >/dev/null || fail "duplicate start code: $dup"

# Status with omitted target auto-selects sole active session (+ table format)
st=$(ri status) || fail "status omit-target failed: $st"
echo "$st" | jq -e '.target_slug == "demo" and .current_slice == "shape"' >/dev/null || fail "status json: $st"
ri status --format table | grep -q "current_slice" || fail "status table missing header"

# 2. Empty --owner-quote refuses E_ILLEGAL_EDGE
rc=0; bad_adv=$(ri advance demo --owner-quote "" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "empty quote rc=$rc: $bad_adv"
echo "$bad_adv" | jq -e '.error.code == "E_ILLEGAL_EDGE"' >/dev/null || fail "empty quote code: $bad_adv"

# 3. Editing Slice 1 shape does NOT auto-trip pivot; 5 ticks -> WARN, 8 ticks -> PAUSE_AND_REFLECT
jq '.chapters.shape.problem = "Updated problem in Slice 1"' docs/quests/demo/quest.red-ink.json > "$work/ed.tmp" && mv "$work/ed.tmp" docs/quests/demo/quest.red-ink.json
for i in 1 2 3 4; do
  t=$(ri tick demo) || fail "tick $i failed: $t"
  echo "$t" | jq -e '.pivots_in_slice == 0 and .action == "CONTINUE"' >/dev/null || fail "tick $i unexpected: $t"
done
t5=$(ri tick demo) || fail "tick 5 failed: $t5"
echo "$t5" | jq -e '.turns_in_slice == 5 and .action == "WARN_SLOW_SLICE"' >/dev/null || fail "tick 5 warn: $t5"
ri tick demo >/dev/null
ri tick demo >/dev/null
t8=$(ri tick demo) || fail "tick 8 failed: $t8"
echo "$t8" | jq -e '.turns_in_slice == 8 and .breaker_state == "pause_and_reflect" and .action == "PAUSE_AND_REFLECT"' >/dev/null || fail "tick 8 pause: $t8"

# Advancing while PAUSE_AND_REFLECT refuses E_ILLEGAL_EDGE
rc=0; locked=$(ri advance demo --owner-quote "lgtm" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "advance while paused rc=$rc: $locked"
echo "$locked" | jq -e '.error.code == "E_ILLEGAL_EDGE"' >/dev/null || fail "advance while paused code: $locked"

# Resume clears breaker
res=$(ri resume demo --diagnosis "re-aligned shape" --owner-quote "re-scope and continue") || fail "resume failed: $res"
echo "$res" | jq -e '.breaker_state == "clear" and .turns_in_slice == 0' >/dev/null || fail "resume json: $res"

# Advance via --owner-lgtm alias moves to output; back returns to shape
adv=$(ri advance demo --owner-lgtm "lgtm shape") || fail "advance failed: $adv"
echo "$adv" | jq -e '.current_slice == "output" and .turns_in_slice == 0 and (.lgtm_history | length == 1)' >/dev/null || fail "advance json: $adv"
bk=$(ri back demo --to shape --reason "revisit shape") || fail "back failed: $bk"
echo "$bk" | jq -e '.current_slice == "shape" and .back_count == 1' >/dev/null || fail "back json: $bk"

# 4. Pre-adopt check refuses broken copy on finish without overwriting original,
#    and `bp3 q check --file` validates the exact same working copy with matching digest
cp docs/quests/demo/quest.red-ink.json "$work/good-copy.json"
jq '.chapters.nodes[0].tldr = ""' docs/quests/demo/quest.red-ink.json > "$work/bad.tmp" && mv "$work/bad.tmp" docs/quests/demo/quest.red-ink.json
st_bad=$(ri status demo) || fail "status on broken copy failed: $st_bad"
bad_sha=$(echo "$st_bad" | jq -r .artifact_sha256)
rc=0; qck_bad=$(BP3_Q_BIN="$work/repo/bp3-bin" ./bin/bp3 q check demo --file docs/quests/demo/quest.red-ink.json --format json 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "q check --file on broken red-ink copy rc=$rc: $qck_bad"
echo "$qck_bad" | jq -e --arg sha "$bad_sha" '.ok == false and (.file | endswith("docs/quests/demo/quest.red-ink.json")) and .digest == $sha and any(.findings[]; .rule_id == "chapter.missing_node_tldr")' >/dev/null || fail "q check --file broken copy json: $qck_bad"
rc=0; bad_fin=$(ri finish demo 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "broken finish rc=$rc: $bad_fin"
echo "$bad_fin" | jq -e '.error.code == "E_INVALID_SPEC"' >/dev/null || fail "broken finish code: $bad_fin"
[ -f docs/quests/demo/quest.red-ink.json ] || fail "broken finish deleted working copy"

# A fully assessed sibling cannot supply either missing rating. No blob I/O here.
copy=docs/quests/demo/quest.red-ink.json
cp docs/quests/demo/quest.json "$work/original.json"
jq '.chapters.design += {blueprint:{pin:{path:"blueprints/blueprint.v1.json",sha256:("a"*64)}},correctness_radius:"low"}
  | .chapters.nodes[0].chapters.design = {perf_radius:"high",blueprint:{components:["queue"]}}
  | .chapters.nodes += [(.chapters.nodes[0] | .id="node-help-1-text" | .node="help.1"
      | .title="help-text" | .tldr="Describe the query in the help text."
      | .chapters.design.correctness_radius="low")]' "$work/good-copy.json" > "$work/rated.json"
check_copy() { BP3_Q_BIN="$work/repo/bp3-bin" ./bin/bp3 q check demo --file "$copy" --format json; }
cp "$work/rated.json" "$copy"
check_copy >/dev/null || fail "low inherited correctness and high local performance exposure"
for gap in correctness_radius perf_radius pin; do
  if [ "$gap" = pin ]; then
    jq 'del(.chapters.design.blueprint)' "$work/rated.json" > "$copy"
  else
    jq --arg axis "$gap" 'del(.chapters.design[$axis],.chapters.nodes[0].chapters.design[$axis])' "$work/rated.json" > "$copy"
  fi
  rc=0; refusal=$(check_copy 2>&1) || rc=$?
  [ "$rc" -eq 1 ] || fail "q check missing $gap: $refusal"
  if [ "$gap" = pin ]; then
    jq -e '.error.code == "E_INVALID_SPEC" and (tostring | contains("pin"))' <<<"$refusal" >/dev/null || fail "$refusal"
  else
    jq -e --arg rule "chapter.missing_$gap" 'any(.findings[]; .rule_id == $rule and .severity == "major")' <<<"$refusal" >/dev/null || fail "$refusal"
  fi
  rc=0; refusal=$(ri finish demo 2>&1) || rc=$?
  [ "$rc" -eq 1 ] || fail "finish missing $gap rc=$rc"
  jq -e '.error.code == "E_INVALID_SPEC"' <<<"$refusal" >/dev/null || fail "finish missing $gap: $refusal"
  cmp "$work/original.json" docs/quests/demo/quest.json || fail "finish changed original"
  echo "missing $gap: q check and adoption refused; original unchanged"
done

# Restore valid edited copy and adopt via finish
cp "$work/good-copy.json" docs/quests/demo/quest.red-ink.json
fin=$(ri finish demo) || fail "finish failed: $fin"
echo "$fin" | jq -e '.ok == true and .current_slice == "settled" and .finished == true' >/dev/null || fail "finish json: $fin"
[ ! -f docs/quests/demo/quest.red-ink.json ] || fail "working copy should be adopted/removed"
jq -e '.chapters.shape.problem == "Updated problem in Slice 1"' docs/quests/demo/quest.json >/dev/null || fail "adopted edit missing from quest.json"

# 5. Recursive map mode: expands plan:q-prop, leaves q-landed & q-ice untouched
mout=$(ri start --map m-demo) || fail "map start failed: $mout"
echo "$mout" | jq -e '.target_kind == "map" and (.slices | index("plan:q-prop") != null) and (.slices | index("plan:q-landed") == null) and (.slices | index("plan:q-ice") == null)' >/dev/null || fail "map slices: $mout"
[ -f docs/maps/m-demo/map.red-ink.json ] || fail "map.red-ink.json missing"
[ -f docs/quests/q-prop/quest.red-ink.json ] || fail "q-prop/quest.red-ink.json missing"
[ ! -f docs/quests/q-landed/quest.red-ink.json ] || fail "landed quest must stay untouched"

# Edit map copy and adopt via finish
jq '.tldr = "Updated recursive map tldr."' docs/maps/m-demo/map.red-ink.json > "$work/m.tmp" && mv "$work/m.tmp" docs/maps/m-demo/map.red-ink.json
mfin=$(ri finish m-demo) || fail "map finish failed: $mfin"
echo "$mfin" | jq -e '.ok == true and .finished == true' >/dev/null || fail "map finish json: $mfin"
[ ! -f docs/maps/m-demo/map.red-ink.json ] || fail "map working copy not adopted"
[ ! -f docs/quests/q-prop/quest.red-ink.json ] || fail "q-prop working copy not adopted"
jq -e '.tldr == "Updated recursive map tldr."' docs/maps/m-demo/map.json >/dev/null || fail "map edit not adopted"

# 6. --map-only skips plan:<q> and --cancel discards working copy
m2=$(ri start --map m-demo --map-only) || fail "map-only start failed: $m2"
echo "$m2" | jq -e '.scope == "map-only" and (.slices | index("plan:q-prop") == null)' >/dev/null || fail "map-only slices: $m2"
[ ! -f docs/quests/q-prop/quest.red-ink.json ] || fail "--map-only should not copy quest.json"
mc=$(ri finish m-demo --cancel) || fail "map cancel failed: $mc"
echo "$mc" | jq -e '.ok == true and .canceled == true' >/dev/null || fail "map cancel json: $mc"
[ ! -f docs/maps/m-demo/map.red-ink.json ] || fail "--cancel did not remove map.red-ink.json"

# 7. Derived downstream_dependents on start --quest (skips disk-canceled, SQLite-canceled, & malformed sibling maps)
mkdir -p docs/maps/m-canceled docs/maps/m-sql-cancel docs/maps/m-broken
cat > docs/maps/m-canceled/map.json <<'JSON'
{
  "version": 1,
  "id": "m-canceled",
  "title": "Canceled Map",
  "tldr": "Should be skipped by downstream_dependents.",
  "context": "Canceled.",
  "status": "canceled",
  "lifecycle": "alpha",
  "tracks": [{"id": "core", "title": "Core"}],
  "quests": [
    {"slug": "q-landed", "track": "core", "summary": "Base", "owns": ["src/old/**"]},
    {"slug": "q-ghost", "track": "core", "summary": "Ghost", "depends_on": ["q-landed"], "owns": ["src/ghost/**"]}
  ]
}
JSON
cat > docs/maps/m-sql-cancel/map.json <<'JSON'
{
  "version": 1,
  "id": "m-sql-cancel",
  "title": "SQLite Canceled Map",
  "tldr": "Status stays proposed on disk while SQLite marks canceled.",
  "context": "Canceled via bp3 map cancel.",
  "status": "proposed",
  "lifecycle": "alpha",
  "tracks": [{"id": "core", "title": "Core"}],
  "quests": [
    {"slug": "q-landed", "track": "core", "summary": "Base", "owns": ["src/old/**"]},
    {"slug": "q-sql-ghost", "track": "core", "summary": "Ghost", "depends_on": ["q-landed"], "owns": ["src/sql-ghost/**"]}
  ]
}
JSON
BP3_Q_BIN="$work/repo/bp3-bin" ./bin/bp3 map start m-sql-cancel >/dev/null || fail "map start m-sql-cancel failed"
BP3_Q_BIN="$work/repo/bp3-bin" ./bin/bp3 map cancel m-sql-cancel --reason "test sqlite cancel" >/dev/null || fail "map cancel m-sql-cancel failed"
echo "{not valid json" > docs/maps/m-broken/map.json
qdep=$(ri start --quest q-landed) || fail "start q-landed failed: $qdep"
echo "$qdep" | jq -e '.ok == true and .downstream_dependents == ["m-demo:q-prop"]' >/dev/null || fail "downstream_dependents mismatch: $qdep"
ri finish q-landed --cancel >/dev/null || fail "cancel q-landed failed"

# 8. Ticket #91: live non-blocking W_UNRECORDED_ROUNDS warning on status & advance (zero synthetic ticks)
ri_brain="$work/home/.gemini/antigravity-cli/brain"
mkdir -p "$ri_brain/conv-ri-live/.system_generated/logs" "$ri_brain/conv-ri-cold/.system_generated/logs"
BP3_SESSION_ID=conv-ri-live ri start --quest demo >/dev/null || fail "start demo for #91 failed"
t_now=$(date -u +%s)
iso_of() { date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ; }
cat > "$ri_brain/conv-ri-live/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_now + 5)))","content":"<USER_REQUEST>\nturn 1\n</USER_REQUEST>"}
{"step_index":2,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_now + 10)))","content":"<USER_REQUEST>\nturn 2\n</USER_REQUEST>"}
{"step_index":3,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_now + 15)))","content":"<USER_REQUEST>\nturn 3\n</USER_REQUEST>"}
{"step_index":4,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_now + 20)))","content":"<USER_REQUEST>\nturn 4\n</USER_REQUEST>"}
EOF
# status warns non-blockingly in JSON & table with slice + step_refs (works even with BP3_SESSION_ID unset via s_session_id)
st_w=$(env -u BP3_SESSION_ID BP3_Q_BIN="$work/repo/bp3-bin" ./bin/bp3 red-ink status demo) || fail "status warn failed: $st_w"
echo "$st_w" | jq -e '.ok == true and (.warnings | length) == 1 and .warnings[0].code == "W_UNRECORDED_ROUNDS" and .warnings[0].slice == "shape" and .warnings[0].count == 4 and .warnings[0].step_refs == [1,2,3,4]' >/dev/null || fail "status warning json: $st_w"
env -u BP3_SESSION_ID BP3_Q_BIN="$work/repo/bp3-bin" ./bin/bp3 red-ink status demo --format table | grep -qF "warning: W_UNRECORDED_ROUNDS:" || fail "status table missing warning"
# advance succeeds (exit 0), surfaces the pre-transition warning, and writes ZERO synthetic tick events
ticks_before=$(sqlite3 "$BP3_DB" "SELECT COUNT(*) FROM red_ink_events WHERE target_slug='demo' AND kind='tick';")
adv_w=$(env -u BP3_SESSION_ID BP3_Q_BIN="$work/repo/bp3-bin" ./bin/bp3 red-ink advance demo --owner-quote "lgtm shape") || fail "advance with warning blocked: $adv_w"
echo "$adv_w" | jq -e '.ok == true and .current_slice == "output" and (.warnings | length) == 1 and .warnings[0].code == "W_UNRECORDED_ROUNDS" and .warnings[0].slice == "shape" and .warnings[0].step_refs == [1,2,3,4]' >/dev/null || fail "advance warning json: $adv_w"
ticks_after=$(sqlite3 "$BP3_DB" "SELECT COUNT(*) FROM red_ink_events WHERE target_slug='demo' AND kind='tick';")
[ "$ticks_before" = "$ticks_after" ] || fail "advance fabricated tick events ($ticks_before -> $ticks_after)"
# Cold grader session set in BP3_SESSION_ID never triggers W_UNRECORDED_ROUNDS
cat > "$ri_brain/conv-ri-cold/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_now + 5)))","content":"<USER_REQUEST>\nGrade node-1 [correctness] at abc1234 (full SHA abc1234567890) in quest demo, cycle 1.\n</USER_REQUEST>"}
{"step_index":2,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_now + 10)))","content":"<USER_REQUEST>\nextra 1\n</USER_REQUEST>"}
{"step_index":3,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_now + 15)))","content":"<USER_REQUEST>\nextra 2\n</USER_REQUEST>"}
{"step_index":4,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_now + 20)))","content":"<USER_REQUEST>\nextra 3\n</USER_REQUEST>"}
EOF
st_cold=$(BP3_SESSION_ID=conv-ri-cold ri status demo) || fail "cold status failed: $st_cold"
echo "$st_cold" | jq -e '.ok == true and (has("warnings") | not)' >/dev/null || fail "cold session triggered warning: $st_cold"
# Closed session suppresses warnings
ri finish demo --cancel >/dev/null || fail "cancel demo #91 failed"
st_closed=$(BP3_SESSION_ID=conv-ri-live ri status demo) || fail "closed status failed: $st_closed"
echo "$st_closed" | jq -e '.ok == true and .canceled == true and (has("warnings") | not)' >/dev/null || fail "closed session triggered warning: $st_closed"

# 9. Ticket #96: live artifact_sha256 + map graph_digest in JSON and bounded --format handoff
st_m0=$(ri start --map m-demo) || fail "start m-demo for #96 failed: $st_m0"
sha_m0=$(echo "$st_m0" | jq -r .artifact_sha256)
dg_m0=$(echo "$st_m0" | jq -r .graph_digest)
ck_m0=$(BP3_Q_BIN="$work/repo/bp3-bin" ./bin/bp3 map check m-demo --file docs/maps/m-demo/map.red-ink.json) || fail "map check --file m0 failed: $ck_m0"
echo "$st_m0" | jq -e --arg dg "$(echo "$ck_m0" | jq -r .graph_digest)" \
  '.ok == true and (.artifact_sha256 | test("^[0-9a-f]{32}$")) and .graph_digest == $dg and (has("handoff") | not)' >/dev/null || fail "start m-demo digests: $st_m0"

# Edit map.red-ink.json on disk after start (no tick) -> live status updates both artifact_sha256 and graph_digest immediately
jq '.quests += [{"slug":"q-extra","track":"core","summary":"Extra","depends_on":["q-prop"],"owns":["src/extra/**"]}]' \
  docs/maps/m-demo/map.red-ink.json > docs/maps/m-demo/map.red-ink.json.tmp
mv docs/maps/m-demo/map.red-ink.json.tmp docs/maps/m-demo/map.red-ink.json

st_m1=$(ri status m-demo) || fail "live status m-demo failed: $st_m1"
sha_m1=$(echo "$st_m1" | jq -r .artifact_sha256)
dg_m1=$(echo "$st_m1" | jq -r .graph_digest)
ck_m1=$(BP3_Q_BIN="$work/repo/bp3-bin" ./bin/bp3 map check m-demo --file docs/maps/m-demo/map.red-ink.json) || fail "map check --file m1 failed: $ck_m1"
[ "$sha_m1" != "$sha_m0" ] || fail "live status did not update artifact_sha256 after disk edit"
[ "$dg_m1" != "$dg_m0" ] || fail "live status did not update graph_digest after DAG edit"
[ "$dg_m1" = "$(echo "$ck_m1" | jq -r .graph_digest)" ] || fail "live red-ink graph_digest ($dg_m1) != map check --file digest"

# --format handoff emits raw compact handoff anchored to live digests; --format table omits prose handoff; invalid --format -> E_USAGE
ho_m1=$(ri status m-demo --format handoff) || fail "status --format handoff failed: $ho_m1"
printf '%s\n' "$ho_m1" | grep -qF "red-ink handoff: map:m-demo" || fail "handoff missing header: $ho_m1"
printf '%s\n' "$ho_m1" | grep -qF "artifact_sha256: $sha_m1" || fail "handoff missing live sha: $ho_m1"
printf '%s\n' "$ho_m1" | grep -qF "graph_digest: $dg_m1" || fail "handoff missing live graph_digest: $ho_m1"
printf '%s\n' "$ho_m1" | grep -qF "resume: bp3 red-ink status m-demo" || fail "handoff missing resume cmd: $ho_m1"

tbl_m1=$(ri status m-demo --format table) || fail "status --format table failed"
if printf '%s\n' "$tbl_m1" | grep -qF "red-ink handoff:"; then
  fail "table format duplicated handoff prose: $tbl_m1"
fi

rc=0; bad_fmt=$(ri status m-demo --format bogus 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "invalid --format rc=$rc: $bad_fmt"
echo "$bad_fmt" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "invalid --format code: $bad_fmt"

# Closed session --format handoff prints 1-line terminal summary
ri finish m-demo --cancel >/dev/null || fail "cancel m-demo #96 failed"
ho_closed=$(ri status m-demo --format handoff) || fail "closed handoff failed: $ho_closed"
[ "$(printf '%s\n' "$ho_closed" | wc -l | tr -d ' ')" -eq 1 ] || fail "closed handoff must be 1 line: $ho_closed"
printf '%s\n' "$ho_closed" | grep -qF "red-ink map:m-demo [canceled]" || fail "closed handoff text: $ho_closed"

# 10. Ticket #115: record resolved session_id on every transition (BP3_SESSION_ID -> PI_SESSION_ID -> quest_sessions)
repo_id_115=$(sqlite3 "$BP3_DB" "SELECT repo_id FROM repos LIMIT 1;")
sqlite3 "$BP3_DB" "INSERT INTO quest_sessions (repo_id, quest, session_id, harness, first_seen_at, last_seen_at, phases_json) VALUES ($repo_id_115, 'demo', 'sess-qs-fallback-3', 'pi', '2026-12-18T09:00:00Z', '2026-12-18T09:05:00Z', '[{\"phase\":\"red-ink\",\"ts\":1797584400}]');"
env -u PI_SESSION_ID BP3_SESSION_ID=sess-bp3-1 BP3_Q_BIN="$work/repo/bp3-bin" ./bin/bp3 red-ink start --quest demo >/dev/null || fail "t115 start failed"
env -u BP3_SESSION_ID PI_SESSION_ID=sess-pi-2 BP3_Q_BIN="$work/repo/bp3-bin" ./bin/bp3 red-ink tick demo >/dev/null || fail "t115 tick failed"
env -u BP3_SESSION_ID -u PI_SESSION_ID BP3_Q_BIN="$work/repo/bp3-bin" ./bin/bp3 red-ink advance demo --owner-quote "lgtm shape" >/dev/null || fail "t115 advance failed"
env -u PI_SESSION_ID BP3_SESSION_ID=sess-bp3-4 BP3_Q_BIN="$work/repo/bp3-bin" ./bin/bp3 red-ink finish demo >/dev/null || fail "t115 finish failed"
sids_115=$(sqlite3 "$BP3_DB" "SELECT json_extract(payload_json, '$.session_id') FROM red_ink_events WHERE target_slug='demo' AND seq >= (SELECT MAX(seq) FROM red_ink_events WHERE target_slug='demo' AND kind='start') ORDER BY seq ASC;" | paste -sd, -)
[ "$sids_115" = "sess-bp3-1,sess-pi-2,sess-qs-fallback-3,sess-bp3-4" ] || fail "t115 session_ids mismatch: got '$sids_115'"

echo "red-ink tests: ok"
