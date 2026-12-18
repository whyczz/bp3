#!/usr/bin/env bash
# Runnable scratch demo for 2026-12-18-warden-signal-calibration (#105, #111, #112, #115, #117, #133).
# Runs 100% inside a temporary scratch repo & SQLite DB; never touches the real repo or ~/.local/share/bp3.
set -euo pipefail

repo_root=$(cd "$(dirname "$0")/../../../.." && pwd)
bin="$repo_root/_build/default/src/quest/main.exe"
[ -x "$bin" ] || { echo "missing built binary: $bin (run make check first)" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-warden-cal-demo.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

export BP3_DB="$work/bp3.sqlite"
export BP3_DESKS_DIR="$work/desks"
export HOME="$work/home"
export BP3_Q_BIN="$bin"
mkdir -p "$work/repo/bin" "$work/repo/plans" "$work/home" "$work/empty"
cp "$repo_root/bin/bp3" "$work/repo/bin/"
cp "$repo_root"/plans/*.yaml "$work/repo/plans/"

cd "$work/repo"
git init -q -b master
git config user.email demo@bp3.local
git config user.name bp3-demo
cat > backpack.json <<'JSON'
{"version":1,"repo":"warden-cal-demo","lifecycle":"alpha","execution":{"gate":"true"},"release":{"target":"master"}}
JSON
echo "base" > a.txt
git add . && git commit -qm "init demo repo"

bp() { BP3_Q_BIN="$bin" ./bin/bp3 "$@"; }
iso_of() { date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ; }
say() { printf '\n=== %s ===\n' "$1"; }

# 1. Model-aware context thresholds (#105)
say "1. Model-aware context thresholds (#105)"
mkdir -p docs/quests/2026-12-18-demo-ctx
cat > docs/quests/2026-12-18-demo-ctx/quest.json <<'JSON'
{"version":1,"quest":"2026-12-18-demo-ctx","status":"proposed","date":"2026-12-18","title":"CtxDemo","tldr":"Demo model-aware context limits.","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"node-ctx-1","title":"ctx","tldr":"Land ctx demo.","kind":"code","lane":"standard","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
JSON
git add docs/quests/2026-12-18-demo-ctx/quest.json && git commit -qm "docs: frame demo-ctx"
bp q c 2026-12-18-demo-ctx --file docs/quests/2026-12-18-demo-ctx/quest.json >/dev/null
echo ctx >> a.txt && git add a.txt && git commit -qm "feat: demo-ctx"
sha_ctx=$(git rev-parse HEAD)
bp q 2026-12-18-demo-ctx n node-ctx-1 e handoff --commit "$sha_ctx" --reason "ctx" >/dev/null
bp q 2026-12-18-demo-ctx n node-ctx-1 e grade --verdict ship --reason "clean" >/dev/null
sqlite3 "$BP3_DB" "
  UPDATE ledger_events SET ts='2026-12-18T10:00:00Z' WHERE quest='2026-12-18-demo-ctx' AND edge='create';
  UPDATE ledger_events SET ts='2026-12-18T10:05:00Z' WHERE quest='2026-12-18-demo-ctx' AND edge='handoff';
  UPDATE ledger_events SET ts='2026-12-18T10:06:00Z' WHERE quest='2026-12-18-demo-ctx' AND edge='grade';
"
run_ctx() {
  local tag="$1" model="$2" in_tok="$3"
  local pdir="$work/pi-$tag"
  mkdir -p "$pdir"
  cat > "$pdir/2026-12-18_$tag.jsonl" <<EOF
{"type":"session","version":3,"id":"$tag","timestamp":"2026-12-18T09:59:00.000Z","cwd":"$work/repo"}
{"type":"message","id":"u1","parentId":null,"timestamp":"2026-12-18T09:59:05.000Z","message":{"role":"user","content":"work"}}
{"type":"message","id":"a1","parentId":"u1","timestamp":"2026-12-18T10:04:40.000Z","message":{"role":"assistant","model":"$model","provider":"test","content":[{"type":"toolCall","id":"c1","name":"bash","arguments":{"command":"bp3 q 2026-12-18-demo-ctx n node-ctx-1 e handoff --commit ${sha_ctx:0:7} --reason ctx"}}],"usage":{"input":$in_tok,"output":500,"cacheRead":0,"cacheWrite":0,"totalTokens":$((in_tok + 500))}}}
{"type":"message","id":"r1","parentId":"a1","timestamp":"2026-12-18T10:04:50.000Z","message":{"role":"toolResult","toolCallId":"c1","toolName":"bash","content":[{"type":"text","text":"{\"ok\":true}"}],"isError":false}}
EOF
  bp warden 2026-12-18-demo-ctx --dir "$work/empty" --pi-dir "$pdir" --agy-dir "$work/empty"
}
out_n140=$(run_ctx neon140 gemini-4-neon 139500)
jq -e 'all(.findings[]; .rule != "compact_advisory" and .rule != "context_bloat")' <<< "$out_n140" >/dev/null
echo "gemini-4-neon @ 140k -> 0 context findings (OK)"
out_n330=$(run_ctx neon330 gemini-4-neon 329500)
jq -e 'any(.findings[]; .rule == "compact_advisory" and (.threshold | contains("320k")))' <<< "$out_n330" >/dev/null
echo "gemini-4-neon @ 330k -> compact_advisory (> 320k) (OK)"
out_a165=$(run_ctx astra165 astra 164500)
jq -e 'any(.findings[]; .rule == "compact_advisory" and (.threshold | contains("160k")))' <<< "$out_a165" >/dev/null
echo "astra         @ 165k -> compact_advisory (> 160k) (OK)"

# 2. Paired grade_inversion (#117) & blocked-only cycle separation (#133)
say "2. Paired grade_inversion (#117) & blocked-cycle separation (#133)"
mkdir -p docs/quests/2026-12-18-demo-cyc
cat > docs/quests/2026-12-18-demo-cyc/quest.json <<'JSON'
{"version":1,"quest":"2026-12-18-demo-cyc","status":"proposed","date":"2026-12-18","title":"CycDemo","tldr":"Demo paired grade_inversion and blocked cycles.","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"node-blk","title":"blk","tldr":"Blocked node.","kind":"code","lane":"standard","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}},{"id":"node-inv","title":"inv","tldr":"Partial author node.","kind":"code","lane":"standard","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
JSON
git add docs/quests/2026-12-18-demo-cyc/quest.json && git commit -qm "docs: frame demo-cyc"
bp q c 2026-12-18-demo-cyc --file docs/quests/2026-12-18-demo-cyc/quest.json >/dev/null
echo b1 >> a.txt && git add a.txt && git commit -qm "feat: blk c1"
sha_b1=$(git rev-parse HEAD)
bp q 2026-12-18-demo-cyc n node-blk e handoff --commit "$sha_b1" --reason "c1" >/dev/null
bp q 2026-12-18-demo-cyc n node-blk e grade --verdict needs_fix --reason "[major] fix" >/dev/null
bp q 2026-12-18-demo-cyc n node-blk e block --reason "owner pause" >/dev/null
BP3_DECIDER=human bp q 2026-12-18-demo-cyc n node-blk e resume --reason "owner resumed" >/dev/null
echo b2 >> a.txt && git add a.txt && git commit -qm "feat: blk c2"
sha_b2=$(git rev-parse HEAD)
bp q 2026-12-18-demo-cyc n node-blk e handoff --commit "$sha_b2" --reason "c2" >/dev/null
bp q 2026-12-18-demo-cyc n node-blk e grade --verdict ship --reason "clean" >/dev/null
sqlite3 "$BP3_DB" "
  UPDATE ledger_events SET ts='2026-12-18T10:00:00Z' WHERE quest='2026-12-18-demo-cyc' AND node='node-blk' AND edge='create';
  UPDATE ledger_events SET ts='2026-12-18T10:05:00Z' WHERE quest='2026-12-18-demo-cyc' AND node='node-blk' AND edge='handoff' AND commit_sha='$sha_b1';
  UPDATE ledger_events SET ts='2026-12-18T10:06:00Z' WHERE quest='2026-12-18-demo-cyc' AND node='node-blk' AND edge='grade' AND verdict='needs_fix';
  UPDATE ledger_events SET ts='2026-12-18T10:08:00Z' WHERE quest='2026-12-18-demo-cyc' AND node='node-blk' AND edge='block';
  UPDATE ledger_events SET ts='2026-12-18T13:26:04Z', cycle=3 WHERE quest='2026-12-18-demo-cyc' AND node='node-blk' AND edge='resume';
  UPDATE ledger_events SET ts='2026-12-18T13:30:04Z', cycle=3 WHERE quest='2026-12-18-demo-cyc' AND node='node-blk' AND edge='handoff' AND commit_sha='$sha_b2';
  UPDATE ledger_events SET ts='2026-12-18T13:32:04Z', cycle=3 WHERE quest='2026-12-18-demo-cyc' AND node='node-blk' AND edge='grade' AND verdict='ship';
"
echo inv1 >> a.txt && git add a.txt && git commit -qm "feat: inv c1"
sha_i1=$(git rev-parse HEAD)
bp q 2026-12-18-demo-cyc n node-inv e handoff --commit "$sha_i1" --reason "i1" >/dev/null
bp q 2026-12-18-demo-cyc n node-inv e grade --verdict ship --reason "clean" >/dev/null
rid=$(sqlite3 "$BP3_DB" "SELECT repo_id FROM repos LIMIT 1;")
sqlite3 "$BP3_DB" "
  INSERT INTO metrics (repo_id, quest, node, ts, metric, value_json, unit, cycle, run_id, harness, model) VALUES
    ($rid, '2026-12-18-demo-cyc', 'node-inv', '2026-12-18T11:00:00Z', 'grade.active_s', '100', 's', 1, 'pi:g1', 'grade-transcripts', 'gemini-4-neon'),
    ($rid, '2026-12-18-demo-cyc', 'node-inv', '2026-12-18T11:00:00Z', 'author.active_s', '150', 's', 1, 'pi:a1', 'author-window', 'gemini-4-neon'),
    ($rid, '2026-12-18-demo-cyc', 'node-inv', '2026-12-18T11:05:00Z', 'grade.active_s', '120', 's', 2, 'pi:g2', 'grade-transcripts', 'gemini-4-neon'),
    ($rid, '2026-12-18-demo-cyc', 'node-inv', '2026-12-18T11:10:00Z', 'grade.active_s', '140', 's', 3, 'pi:g3', 'grade-transcripts', 'gemini-4-neon');
"
out_cm=$(bp q 2026-12-18-demo-cyc metrics r)
jq -e '.nodes["node-blk"].cycles["2"].timing.blocked_s == 11884' <<< "$out_cm" >/dev/null
out_cw=$(bp warden 2026-12-18-demo-cyc --no-sessions)
jq -e 'any(.findings[]; .rule == "human_steer" and .node == "node-blk") and all(.findings[]; .rule != "cycle_outlier" and .rule != "grade_inversion")' <<< "$out_cw" >/dev/null
echo "blocked_s=11884 separated, human_steer preserved, 0 false cycle_outlier, 0 false grade_inversion (OK)"

# 3. OCaml comment-only & fixture coverage diff classifier (#111, #112)
say "3. OCaml comment-only & fixture coverage diff classifier (#111, #112)"
mkdir -p docs/quests/2026-12-18-demo-diff src test
cat > docs/quests/2026-12-18-demo-diff/quest.json <<'JSON'
{"version":1,"quest":"2026-12-18-demo-diff","status":"proposed","date":"2026-12-18","title":"DiffDemo","tldr":"Demo OCaml comment and fixture coverage diffs.","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"node-diff-1","title":"diff","tldr":"Land diff demo.","kind":"code","lane":"standard","intent":"i","output":"src/evidence.ml","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
JSON
cat > src/evidence.ml <<'OCAML'
let fold (f : 'a -> 'b -> 'a) acc xs = List.fold_left f acc xs (* old *)
let banner = "(* old comment *)"
OCAML
cat > test/test_progress.ml <<'OCAML'
let mk_fixture name = (name, 1)
let check_base () = assert_equal 1 (snd (mk_fixture "a"))
OCAML
git add docs/quests/2026-12-18-demo-diff/quest.json src/evidence.ml test/test_progress.ml && git commit -qm "docs: frame demo-diff"
bp q c 2026-12-18-demo-diff --file docs/quests/2026-12-18-demo-diff/quest.json >/dev/null
git checkout -q -b quest/2026-12-18-demo-diff
echo "let v = 1" >> src/evidence.ml
git add src/evidence.ml && git commit -qm "feat: demo-diff n1"
sha_d1=$(git rev-parse HEAD)
bp q 2026-12-18-demo-diff n node-diff-1 e handoff --commit "$sha_d1" --reason "d1" >/dev/null
bp q 2026-12-18-demo-diff n node-diff-1 e grade --verdict ship --reason "clean" >/dev/null
# Comment-only edit on polymorphic 'a signature + test fixture extension -> Minor post_land_test_coverage
cat > src/evidence.ml <<'OCAML'
(* Clarified polymorphic signature *)
let fold (f : 'a -> 'b -> 'a) acc xs = List.fold_left f acc xs (* new *)
let banner = "(* old comment *)"
let v = 1
OCAML
cat > test/test_progress.ml <<'OCAML'
let mk_fixture ?(score = 1) name = (name, score)
let check_base () = assert_equal 1 (snd (mk_fixture "a"))
let case_extra _ = assert_equal 2 (snd (mk_fixture ~score:2 "b"))
OCAML
git add src/evidence.ml test/test_progress.ml && git commit -qm "test: comment-only prod + fixture growth"
out_d_ok=$(bp warden 2026-12-18-demo-diff --no-sessions)
jq -e 'any(.findings[]; .rule == "post_land_test_coverage" and .severity == "minor") and all(.findings[]; .rule != "post_land_bugfix")' <<< "$out_d_ok" >/dev/null
echo "comment-only 'a prod edit + fixture growth -> minor post_land_test_coverage (OK)"
# String-literal edit containing (* comment *) -> Major post_land_bugfix (fail-closed refusal path)
cat > src/evidence.ml <<'OCAML'
(* Clarified polymorphic signature *)
let fold (f : 'a -> 'b -> 'a) acc xs = List.fold_left f acc xs (* new *)
let banner = "(* mutated string literal *)"
let v = 1
OCAML
echo 'let case_extra2 _ = assert_equal 3 3' >> test/test_progress.ml
git add src/evidence.ml test/test_progress.ml && git commit -qm "fix: mutate string literal"
out_d_neg=$(bp warden 2026-12-18-demo-diff --no-sessions)
jq -e 'any(.findings[]; .rule == "post_land_bugfix" and .severity == "major")' <<< "$out_d_neg" >/dev/null
echo "string-literal (* ... *) mutation -> major post_land_bugfix (fail-closed OK)"
git checkout -q master

# 4. Red Ink session join across released draft desk & compaction (#115)
say "4. Red Ink session join across released draft desk & compaction (#115)"
mkdir -p docs/quests/2026-12-18-demo-ri
cat > docs/quests/2026-12-18-demo-ri/quest.json <<'JSON'
{"version":1,"quest":"2026-12-18-demo-ri","status":"proposed","date":"2026-12-18","title":"RedInkDemo","tldr":"Demo Red Ink session joins across compaction.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","demo":["$ bp3 q r","-> ok:true"],"success_picture":["s"],"preflight_research":{"mode":"full","summary":"s","files_read":["a.txt"],"sota_refs":[{"source":"https://example.com","takeaway":"t"}]}},"scope":{"in":["i"],"out":["o"]},"design":{"layout":["a.txt"],"names":["ri.1"],"concepts":["c"],"alternatives_considered":[{"option":"x","why_rejected":"y"}]},"nodes":[{"id":"node-ri-1-demo","node":"ri.1","title":"red-ink-demo","tldr":"Land red-ink demo node.","kind":"code","lane":"standard","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
JSON
git add docs/quests/2026-12-18-demo-ri/quest.json && git commit -qm "docs: frame demo-ri"
d_ri=$(bp harness desk prepare --draft red-ink-2026-12-18-demo-ri | jq -r .path)
(cd "$d_ri" && env -u PI_SESSION_ID BP3_SESSION_ID=conv-s1 BP3_DB="$BP3_DB" BP3_Q_BIN="$bin" "$work/repo/bin/bp3" red-ink start --quest 2026-12-18-demo-ri >/dev/null)
(cd "$d_ri" && env -u PI_SESSION_ID BP3_SESSION_ID=conv-s1 BP3_DB="$BP3_DB" BP3_Q_BIN="$bin" "$work/repo/bin/bp3" red-ink advance 2026-12-18-demo-ri --owner-quote "shape lgtm s1" >/dev/null)
(cd "$d_ri" && env -u BP3_SESSION_ID PI_SESSION_ID=pi-s2 BP3_DB="$BP3_DB" BP3_Q_BIN="$bin" "$work/repo/bin/bp3" red-ink advance 2026-12-18-demo-ri --owner-quote "output lgtm s2" >/dev/null)
(cd "$d_ri" && env -u BP3_SESSION_ID PI_SESSION_ID=pi-s2 BP3_DB="$BP3_DB" BP3_Q_BIN="$bin" "$work/repo/bin/bp3" red-ink finish 2026-12-18-demo-ri >/dev/null)
bp harness desk release --draft red-ink-2026-12-18-demo-ri >/dev/null
t_now=$(date -u +%s)
t_ri=$((t_now - 7200))
sqlite3 "$BP3_DB" "
  UPDATE red_ink_events SET ts='$(iso_of "$t_ri")' WHERE target_slug='2026-12-18-demo-ri' AND seq=1;
  UPDATE red_ink_events SET ts='$(iso_of $((t_ri + 20)))' WHERE target_slug='2026-12-18-demo-ri' AND seq=2;
  UPDATE red_ink_events SET ts='$(iso_of $((t_ri + 50)))' WHERE target_slug='2026-12-18-demo-ri' AND seq=3;
  UPDATE red_ink_events SET ts='$(iso_of $((t_ri + 60)))' WHERE target_slug='2026-12-18-demo-ri' AND seq=4;
"
bp q c 2026-12-18-demo-ri --file docs/quests/2026-12-18-demo-ri/quest.json >/dev/null
echo ri1 >> a.txt && git add a.txt && git commit -qm "feat: demo-ri"
sha_ri=$(git rev-parse HEAD)
bp q 2026-12-18-demo-ri n node-ri-1-demo e handoff --commit "$sha_ri" --reason "ri1" >/dev/null
bp q 2026-12-18-demo-ri n node-ri-1-demo e grade --verdict ship --reason "clean" >/dev/null
ri_agy="$work/ri-agy"
ri_pi="$work/ri-pi"
mkdir -p "$ri_agy/conv-s1/.system_generated/logs" "$ri_pi"
cat > "$ri_agy/conv-s1/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((t_ri + 10)))","content":"<USER_REQUEST>\nshape lgtm s1\n</USER_REQUEST>"}
EOF
cat > "$ri_pi/2026-12-18_pi-s2.jsonl" <<EOF
{"type":"session","version":3,"id":"pi-s2","timestamp":"$(iso_of $((t_ri + 30)))","cwd":"$work/repo"}
{"type":"message","id":"u1","parentId":null,"timestamp":"$(iso_of $((t_ri + 40)))","message":{"role":"user","content":"output lgtm s2"}}
EOF
out_ri_w=$(bp warden 2026-12-18-demo-ri --dir "$work/empty" --pi-dir "$ri_pi" --agy-dir "$ri_agy")
jq -e '.ok == true and all(.findings[]; .rule != "red_ink_lgtm_unverified")' <<< "$out_ri_w" >/dev/null
out_ri_hl=$(bp warden human-log 2026-12-18-demo-ri --dir "$work/empty" --pi-dir "$ri_pi" --agy-dir "$ri_agy")
jq -e 'any(.interactions[]; .session_id == "conv-s1") and any(.interactions[]; .session_id == "pi-s2")' <<< "$out_ri_hl" >/dev/null
echo "released draft desk + compacted s1->s2 -> 0 red_ink_lgtm_unverified, human-log joins both sessions (OK)"

echo ""
echo "warden-signal-calibration demo: ALL 4 CALIBRATIONS VERIFIED"
