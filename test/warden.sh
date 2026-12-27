#!/usr/bin/env bash
# Thin black-box real-git smoke fixture for `bp3 warden` covering CLI dispatch,
# JSON/table output, human-log, exit 2 refusals, -h, read-only git invariants,
# desk_leak, post_land_bugfix vs demo/status-only/wave-auto/human_gate_fix/
# post_land_test_coverage diffs, and stacked-ancestor multi_active_quest.
# Full detector, threshold, red-ink, map, and human-log matrices live in test/unit/test_warden.ml.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=/dev/null
source "$root/test/grade-evidence.sh"
work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-warden-tests.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

mkdir -p "$work/repo/bin" "$work/repo/plans" "$work/home" "$work/empty" "$work/agy/c1/.system_generated/logs"
export BP3_DESKS_DIR="$work/desks" BP3_HARNESS=agy BP3_MODEL=gemini-3-pro HOME="$work/home"
export BP3_DB="${BP3_DB:-$work/bp3.sqlite}" BP3_Q_BIN="$work/repo/g-bin"
cp "$root/bin/bp3" "$work/repo/bin/"
cp "$root/_build/default/src/quest/main.exe" "$work/repo/g-bin"
cp "$root"/plans/*.yaml "$work/repo/plans/"

cd "$work/repo"
git init -q -b master && git config user.email t@t.t && git config user.name t
echo base > a.txt && printf '.bp3/\ng-bin\n' > .gitignore
fixture_policy warden-fx
printf '{"version":1,"repo":"warden-fx","lifecycle":"alpha","execution":{"gate":"./fixture-gate"},"release":{"target":"master"}}\n' > backpack.json
printf '0.0.0\n' > VERSION
git add . && git commit -qm base

bp() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 "$@"; }
# shellcheck disable=SC2329 # invoked by fixture_grade
bp_q() { bp q "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
refuse() {
  local want_rc=$1 code=$2 out rc=0; shift 2
  out=$(bp "$@" 2>&1) || rc=$?
  [ "$rc" -eq "$want_rc" ] || fail "$* expected rc=$want_rc got $rc: $out"
  jq -e --arg c "$code" '.ok == false and .error.code == $c' <<< "$out" >/dev/null || fail "$* expected $code: $out"
}
mk_q() { # $1 slug $2 nodes_json [$3 extra_fields]
  mkdir -p "docs/quests/$1"
  printf '{"version":1,"quest":"%s","status":"proposed","date":"2026-12-18","title":"%s","tldr":"t","bump":"patch","lifecycle":"alpha"%s,"chapters":{"nodes":%s}}\n' "$1" "$1" "${3:-}" "$2" > "docs/quests/$1/quest.json"
}
land_n() { # $1 quest $2 node $3 commit
  bp q "$1" n "$2" e handoff --commit "$3" --reason "done" >/dev/null
  fixture_grade bp_q "$1" n "$2" e grade --verdict ship --reason "clean" >/dev/null
}
ONE_NODE='[{"id":"n1","title":"N1","tldr":"t","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]'

# 1. Smoke: demo/, log.json, feedback.json, status-only quest.json flip (0 post_land_bugfix);
#    open grade desk (desk_leak); post-land quest.json node edit + hotfix (post_land_bugfix);
#    read-only git refs/status; --format table; human-log; -h; exit 2 E_USAGE/E_NOT_FOUND
mk_q 2026-12-18-q1 "$ONE_NODE"
git add docs/quests/2026-12-18-q1 && git commit -qm "frame q1"
bp q c 2026-12-18-q1 --file docs/quests/2026-12-18-q1/quest.json >/dev/null
git checkout -qb quest/2026-12-18-q1
echo q1 >> a.txt && git add a.txt && git commit -qm "feat: q1"
sha1=$(git rev-parse HEAD)
land_n 2026-12-18-q1 n1 "$sha1"
bp harness desk prepare 2026-12-18-q1 n1 --run grade-n1-c1-a9 --commit "$sha1" >/dev/null
mkdir -p docs/quests/2026-12-18-q1/demo
printf '#!/usr/bin/env bash\necho demo\n' > docs/quests/2026-12-18-q1/demo/demo.sh
printf '{"entries":[]}\n' > docs/quests/2026-12-18-q1/log.json
git add docs/quests/2026-12-18-q1 && git commit -qm "docs(warden): demo + log"
jq '.status = "landed"' docs/quests/2026-12-18-q1/quest.json > "$work/q1.tmp" && mv "$work/q1.tmp" docs/quests/2026-12-18-q1/quest.json
git add docs/quests/2026-12-18-q1/quest.json && git commit -qm "chore(promote): 2026-12-18-q1"
bp warden 2026-12-18-q1 --no-sessions | jq -e 'all(.findings[]; .rule != "post_land_bugfix") and any(.findings[]; .rule == "desk_leak")' >/dev/null || fail "demo/status-only + desk_leak"
# Ticket #74: feedback.json wave-auto SHA exempts on quest branch & from master; unrecorded + node edit fire
echo wa_fix >> a.txt && git add a.txt && git commit -qm "fix(warden): wave-auto minor"
sha_wa=$(git rev-parse --short=7 HEAD)
printf '{"version":1,"quest":"2026-12-18-q1","proposals":[{"id":"p1","disposition":"applied %s (wave-auto)"}]}\n' "$sha_wa" > docs/quests/2026-12-18-q1/feedback.json
git add docs/quests/2026-12-18-q1/feedback.json && git commit -qm "docs(warden): feedback"
bp warden 2026-12-18-q1 --no-sessions | jq -e 'all(.findings[]; .rule != "post_land_bugfix")' >/dev/null || fail "wave-auto branch"
git checkout -q master
bp warden 2026-12-18-q1 --no-sessions | jq -e 'all(.findings[]; .rule != "post_land_bugfix")' >/dev/null || fail "wave-auto master"
git checkout -q quest/2026-12-18-q1
jq '.chapters.nodes[0].intent = "rewritten"' docs/quests/2026-12-18-q1/quest.json > "$work/q1.tmp" && mv "$work/q1.tmp" docs/quests/2026-12-18-q1/quest.json
git add docs/quests/2026-12-18-q1/quest.json && git commit -qm "chore: rewrite node"
echo hotfix >> a.txt && git add a.txt && git commit -qm "fix: post-land hotfix"
refs_before=$(git show-ref); status_before=$(git status --porcelain)
bp warden 2026-12-18-q1 --no-sessions | jq -e 'any(.findings[]; .rule == "post_land_bugfix" and .severity == "major" and .observed == "2 commits")' >/dev/null || fail "post_land_bugfix"
[ "$refs_before" = "$(git show-ref)" ] && [ "$status_before" = "$(git status --porcelain)" ] || fail "git mutated"
bp warden 2026-12-18-q1 --no-sessions --format table | grep -qF "post_land_bugfix" || fail "table output"
printf '{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"%s","content":"inspect docs/quests/2026-12-18-q1/quest.json"}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$work/agy/c1/.system_generated/logs/transcript.jsonl"
bp warden human-log 2026-12-18-q1 --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$work/agy" | jq -e '.ok and (.interactions | length) == 1' >/dev/null || fail "human-log"
bp warden -h | grep -qF "bp3 warden" || fail "-h"
refuse 2 E_USAGE warden --bad-flag
refuse 2 E_NOT_FOUND warden no-such-quest
bp harness desk release --run grade-n1-c1-a9 >/dev/null
git checkout -q master && sqlite3 "$BP3_DB" "UPDATE quests SET status='landed';"

# 2. Ticket #37(2): commit during open human-gate (tab in subject) -> human_gate_fix (Minor); after goal_fin -> post_land_bugfix (Major)
mk_q 2026-12-18-qgf '[{"id":"n1","title":"N1","tldr":"t","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}},{"id":"g2","title":"G2","tldr":"t","kind":"human-gate","lane":"micro","depends_on":["n1"],"intent":"i","output":"ok","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]'
git add docs/quests/2026-12-18-qgf && git commit -qm "frame qgf"
bp q c 2026-12-18-qgf --file docs/quests/2026-12-18-qgf/quest.json >/dev/null
git checkout -qb quest/2026-12-18-qgf
echo gf1 >> a.txt && git add a.txt && git commit -qm "feat: gf1"
land_n 2026-12-18-qgf n1 "$(git rev-parse HEAD)"
echo gf_dog >> a.txt && git add a.txt && git commit -qm "$(printf 'fix: dogfood\ttweak')"
BP3_DECIDER=human bp q 2026-12-18-qgf n g2 e approve --reason "dogfood ok" >/dev/null
bp warden 2026-12-18-qgf --no-sessions | jq -e 'any(.findings[]; .rule == "human_gate_fix" and .severity == "minor") and all(.findings[]; .rule != "post_land_bugfix")' >/dev/null || fail "human_gate_fix"
t_after=$(( $(date -u +%s) + 60 ))
echo gf_post >> a.txt && git add a.txt && GIT_COMMITTER_DATE="@$t_after +0000" git commit -qm "fix: post-gate"
bp warden 2026-12-18-qgf --no-sessions | jq -e 'any(.findings[]; .rule == "human_gate_fix") and any(.findings[]; .rule == "post_land_bugfix" and .severity == "major")' >/dev/null || fail "post-gate bugfix"
git checkout -q master && sqlite3 "$BP3_DB" "UPDATE quests SET status='landed';"

# 3. Tickets #90/#101/#111/#112: post_land_test_coverage (additive, comment-only OCaml, fixture replacement) vs weakened/string-literal post_land_bugfix
mkdir -p src test
printf 'let fold (f : '\''a -> '\''b -> '\''a) acc xs = List.fold_left f acc xs (* old *)\nlet banner = "(* old comment *)"\n' > src/ev.ml
printf 'let mk name = (name, 1)\nlet check () = assert_equal 1 (snd (mk "a"))\n' > test/test_p.ml
mk_q 2026-12-18-qcov "$ONE_NODE"
git add docs/quests/2026-12-18-qcov src/ev.ml test/test_p.ml && git commit -qm "frame qcov"
bp q c 2026-12-18-qcov --file docs/quests/2026-12-18-qcov/quest.json >/dev/null
git checkout -qb quest/2026-12-18-qcov
echo 'let v = 1' >> src/ev.ml && git add src/ev.ml && git commit -qm "feat: qcov"
land_n 2026-12-18-qcov n1 "$(git rev-parse HEAD)"
printf '(* clarified *)\nlet fold (f : '\''a -> '\''b -> '\''a) acc xs = List.fold_left f acc xs (* new *)\nlet banner = "(* old comment *)"\nlet v = 1\n' > src/ev.ml
printf 'let case_add _ = assert_equal 1 1\n' > test/test_add.ml
git add src/ev.ml test/test_add.ml && git commit -qm "test: additive + OCaml comment"
printf 'let mk ?(s = 1) name = (name, s)\nlet check () = assert_equal 1 (snd (mk "a"))\nlet c1 _ = assert_equal 2 (snd (mk ~s:2 "b"))\nlet c2 _ = assert_equal 3 (snd (mk ~s:3 "c"))\nlet c3 _ = assert_equal 4 (snd (mk ~s:4 "d"))\nlet c4 _ = assert_equal 5 (snd (mk ~s:5 "e"))\n' > test/test_p.ml
git add test/test_p.ml && git commit -qm "test: extend fixture"
mkdir -p receipts/batches/6a6e5de-grade
printf '{"version":2}\n' > receipts/demo.cast && printf 'ok\n' > receipts/batches/6a6e5de-grade/qualification.txt && printf '\x1f\x8b\x08\x00' > receipts/batches/6a6e5de-grade/series-hard.jsonl.gz && printf 'abc\n' > receipts/batches/6a6e5de-grade/series-hard.sha256
git add receipts && git commit -qm "chore: stage A receipts"
bp warden 2026-12-18-qcov --no-sessions | jq -e 'any(.findings[]; .rule == "post_land_test_coverage" and .severity == "minor" and .observed == "2 commits") and all(.findings[]; .rule != "post_land_bugfix")' >/dev/null || fail "post_land_test_coverage + additive receipts"
echo replaced >> receipts/demo.cast && git add receipts/demo.cast && git commit -qm "chore: overwrite receipt"
bp warden 2026-12-18-qcov --no-sessions | jq -e 'any(.findings[]; .rule == "post_land_bugfix" and .severity == "major" and .observed == "1 commits")' >/dev/null || fail "modified receipt bugfix"
sed 's/(\* old comment \*)/(* new comment *)/' src/ev.ml > "$work/ev.tmp" && mv "$work/ev.tmp" src/ev.ml
git add src/ev.ml && git commit -qm "fix: change string literal"
bp warden 2026-12-18-qcov --no-sessions | jq -e 'any(.findings[]; .rule == "post_land_bugfix" and .severity == "major" and .observed == "2 commits")' >/dev/null || fail "string literal bugfix"
git checkout -q master && sqlite3 "$BP3_DB" "UPDATE quests SET status='landed';"

# 4. Ticket #118: stacked ancestor folding (active successor + merged into master + unrelated rogue)
DIRECT='[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]'
mk_q q-3-1 "$DIRECT"; mk_q q-3-2 "$DIRECT" ',"depends_on":["q-3-1"]'; mk_q q-4-1 "$DIRECT"; mk_q q-4-2 "$DIRECT"
git add docs/quests/q-3-1 docs/quests/q-3-2 docs/quests/q-4-1 docs/quests/q-4-2 && git commit -qm "frame stacked"
bp q c q-3-1 --file docs/quests/q-3-1/quest.json >/dev/null
bp q c q-3-2 --file docs/quests/q-3-2/quest.json >/dev/null
bp warden q-3-2 --no-sessions | jq -e 'any(.findings[]; .rule == "multi_active_quest")' >/dev/null || fail "wip stacked fires"
d31=$(bp harness desk prepare --quest q-3-1 --base master | jq -r .path)
echo a31 > "$d31/a31.txt" && git -C "$d31" add a31.txt && git -C "$d31" commit -qm "3.1"
(cd "$d31" && env -u BP3_ROOT BP3_DB="$BP3_DB" BP3_DESKS_DIR="$BP3_DESKS_DIR" BP3_Q_BIN="$BP3_Q_BIN" "$work/repo/bin/bp3" q q-3-1 n n1 e handoff --commit "$(git -C "$d31" rev-parse HEAD)" --reason "done" >/dev/null)
d32=$(bp harness desk prepare --quest q-3-2 --base quest/q-3-1 | jq -r .path)
echo b32 > "$d32/b32.txt" && git -C "$d32" add b32.txt && git -C "$d32" commit -qm "3.2"
bp warden q-3-2 --no-sessions | jq -e 'all(.findings[]; .rule != "multi_active_quest")' >/dev/null || fail "stacked active clears"
(cd "$d32" && env -u BP3_ROOT BP3_DB="$BP3_DB" BP3_DESKS_DIR="$BP3_DESKS_DIR" BP3_Q_BIN="$BP3_Q_BIN" "$work/repo/bin/bp3" q q-3-2 n n1 e handoff --commit "$(git -C "$d32" rev-parse HEAD)" --reason "done" >/dev/null)
BP3_DECIDER=human bp release q-3-2 --no-gh >/dev/null
bp q c q-4-1 --file docs/quests/q-4-1/quest.json >/dev/null
bp warden q-4-1 --no-sessions | jq -e 'all(.findings[]; .rule != "multi_active_quest")' >/dev/null || fail "stacked released clears"
bp q c q-4-2 --file docs/quests/q-4-2/quest.json >/dev/null
bp warden q-4-1 --no-sessions | jq -e 'any(.findings[]; .rule == "multi_active_quest")' >/dev/null || fail "two unrelated fire"
bp harness desk release --quest q-3-1 >/dev/null

echo "warden tests: ok"
