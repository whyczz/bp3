#!/usr/bin/env bash
# Thin real-git smoke for dirty block checkpointing and Ticket #134 resume --commit split brief.
# Full cap-escalation/stale-refusal/human-gate/starved matrices live in test/unit/test_cli_doors.ml.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=/dev/null
source "$root/test/grade-evidence.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/repo/bin" "$work/repo/plans" "$work/repo/src" "$work/repo/docs/quests/rdelta"
cp "$root/bin/bp3" "$work/repo/bin/"
cp "$root/_build/default/src/quest/main.exe" "$work/repo/g-bin"
cp "$root"/plans/*.yaml "$work/repo/plans/"
sed 's/^max_cycles: .*/max_cycles: 1/' "$work/repo/plans/default.yaml" > "$work/repo/plans/default.yaml.tmp"
mv "$work/repo/plans/default.yaml.tmp" "$work/repo/plans/default.yaml"
cd "$work/repo"
git init -q -b master && git config user.email t@t.t && git config user.name t
fixture_policy blocked-fx
printf 'check:\n\t@true\n' > Makefile
cat > docs/quests/rdelta/quest.json <<'JSON'
{"version":1,"quest":"rdelta","status":"proposed","title":"Resume Delta","tldr":"Verify resume baseline split.","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"n1","intent":"impl","output":"src/f1.ml","acceptance":{"objective":"initial gate","prove_by":["make check"],"done_when":"ok"}}]}}
JSON
cat > context.json <<'JSON'
{"version":1,"repo":"blocked-fx","summary":"Blocked fixture","chapters":{"terms":{"terms":[{"name":"quest","definition":"DAG"}]},"rules":{"languages":[{"name":"ocaml","ext":[".ml"],"files":[],"shebang":[],"runs_in":[],"libs":[]}],"data":{"ext":[".json"],"files":[]},"surfaces":{"bp3_cli":["bp3 q"],"skills":"md","driven_harnesses":["agy"],"forbidden_without_signoff":[]},"rules":[],"signoffs":[{"date":"2026-12-02","who":"owner","owner_words":"ok","signed":"stack"}]},"grading":{"title":"Grading","gate":{"command":"make check","notes":"Run gate."},"severity_policy":{"needs_fix_on":["critical","major"],"ship_with_followups_on":["minor"]},"rules":[{"id":"run-gate","severity":"critical","scope":"code","enforcement":"grader","text":"Run gate."}]},"claims":{"refresh_days":90,"dossier":"docs/dossiers/d.md","claims":[],"lessons":[]}}}
JSON
echo base > a.txt && git add . && git commit -qm base
export BP3_HARNESS=muse-code BP3_MODEL=test-model BP3_DESKS_DIR="$work/desks" BP3_DB="${BP3_DB:-$work/bp3.sqlite}"
q() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

# 1. Clean block has null checkpoint; dirty block checkpoints a real git commit
q c demo >/dev/null && q demo c clean-n >/dev/null && q demo c dirty-n >/dev/null
q demo u clean-n block --reason "pick" >/dev/null
q demo r clean-n | jq -e '.blocked.checkpoint == null' >/dev/null || fail "clean ckpt"
echo wip > wip.txt
q demo u dirty-n block --reason "review" >/dev/null
ckpt=$(q demo r dirty-n | jq -r '.blocked.checkpoint')
[ "$(git cat-file -t "$ckpt")" = "commit" ] || fail "dirty ckpt not commit: $ckpt"
rm wip.txt

# 2. Ticket #134: resume --commit preserves last_commit, rejects bad/diverged SHAs, splits Signed vs Author delta in brief
q c --file docs/quests/rdelta/quest.json >/dev/null
echo v1 > src/f1.ml && git add src/f1.ml && git commit -qm c1; C1=$(git rev-parse HEAD)
q rdelta u n1 handoff --commit "$C1" --reason c1 >/dev/null
fixture_grade q rdelta u n1 grade --verdict needs_fix --reason "scope" >/dev/null
rc=0; out=$(BP3_DECIDER=human q rdelta u n1 resume --commit deadbeef --reason bad 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "bad resume sha rc=$rc: $out"
echo "$out" | jq -e '.error.code == "E_NOT_FOUND"' >/dev/null || fail "bad resume sha: $out"
git checkout -qb div "$C1" && echo div > src/f1.ml && git add src/f1.ml && git commit -qm div; DIV=$(git rev-parse HEAD)
git checkout -q master
sed 's/initial gate/owner-signed gate/' docs/quests/rdelta/quest.json > q.tmp && mv q.tmp docs/quests/rdelta/quest.json
git add docs/quests/rdelta/quest.json && git commit -qm rb; RB=$(git rev-parse HEAD)
BP3_DECIDER=human q rdelta u n1 resume --commit "$RB" --reason "signed" \
  | jq -e --arg c1 "$C1" --arg rb "$RB" '.state == "todo" and .cycle == 2 and .commit == $c1 and .resume_commit == $rb' >/dev/null || fail "resume --commit"
[ "$(sqlite3 "$BP3_DB" "SELECT last_commit FROM nodes WHERE quest='rdelta' AND node='n1';")" = "$C1" ] || fail "last_commit clobbered"
rc=0; out=$(q rdelta u n1 handoff --commit "$DIV" --reason div 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "div handoff rc=$rc: $out"
echo "$out" | jq -e --arg rb "$RB" '.error.code == "E_MISSING_ANCESTOR" and .error.facts.resume_baseline == $rb' >/dev/null || fail "div handoff: $out"
echo v2 > src/f1.ml && git add src/f1.ml && git commit -qm c2; C2=$(git rev-parse HEAD)
q rdelta u n1 handoff --commit "$C2" --reason fix >/dev/null
b=$(q rdelta n n1 brief --desk /tmp | jq -r .brief)
printf '%s' "$b" | grep -qF -- "- Signed scope delta: \`git diff ${C1:0:7}..${RB:0:7}\`" || fail "missing Signed delta"
printf '%s' "$b" | grep -qF -- "- Author delta: \`git diff ${RB:0:7}..${C2:0:7}\`" || fail "missing Author delta"
printf '%s' "$b" | grep -qF -- "owner resumed at baseline ${RB:0:7}" || fail "missing baseline note"
if printf '%s' "$b" | grep -qF -- "git diff ${C1:0:7}..${C2:0:7}"; then fail "brief collapsed delta"; fi
echo "blocked tests: ok"
