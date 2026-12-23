#!/usr/bin/env bash
# mvp.5: blocked-fail-fast at the bp3 state layer — failure
# is a state transition, never a waiting process. The node
# read itself carries the decision point (reason,
# checkpoint, since), a stale edge attempt after a block
# refuses naming the current state, dirty work is
# checkpointed only when the tree is dirty at block time,
# and a human resume revives the node for a fresh worker
# that binds a new commit from bp3 reads alone.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=/dev/null
source "$root/test/grade-evidence.sh"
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
fixture_policy blocked-fx
echo base > a.txt; git add .; git commit -qm base

export BP3_HARNESS=muse-code BP3_MODEL=test-model
export BP3_DB="$work/bp3.sqlite" BP3_DESKS_DIR="$work/desks"
q() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
ledger_count() { sqlite3 "$BP3_DB" "SELECT COUNT(*) FROM ledger_events WHERE quest='demo' AND node='$1';"; }

q c demo >/dev/null

# --- cap escalation: the decision point rests on the node read ---
q demo c cap-node >/dev/null
echo work > w.txt; git add w.txt; git commit -qm work
W=$(git rev-parse HEAD)
q demo u cap-node handoff --commit "$W" --reason work >/dev/null
out=$(fixture_grade q demo u cap-node grade --verdict needs_fix --reason "choose storage shape")
echo "$out" | jq -e '.ok == true and .state == "blocked" and .human_action_required == true' >/dev/null || fail "cap blocks: $out"
out=$(q demo r cap-node)
echo "$out" | jq -e '.state == "blocked" and .blocked.reason == "choose storage shape" and (.blocked | has("checkpoint")) and (.blocked.since | test("^20")) and (.legal_edges == ["resume", "delete"])' >/dev/null || fail "blocked node read carries decision point: $out"
out=$(q r demo)
echo "$out" | jq -e '([.inbox[] | select(.node == "cap-node")] | length == 1) and (.inbox[] | select(.node == "cap-node") | .reason == "choose storage shape")' >/dev/null || fail "exactly one inbox entry: $out"

# --- stale worker after block: refused with current state, nothing ledgered ---
before=$(ledger_count cap-node)
if out=$(q demo u cap-node handoff --commit "$W" --reason "stale retry" 2>&1); then fail "stale handoff after block accepted"; fi
echo "$out" | jq -e '.ok == false and .error.code == "E_ILLEGAL_EDGE" and .error.facts.state == "blocked" and (.error.facts.legal_edges == ["resume", "delete"]) and (.error.guidance | length > 0)' >/dev/null || fail "stale refusal names current state: $out"
[ "$(ledger_count cap-node)" = "$before" ] || fail "stale refusal ledgered"

# --- revival is fresh: human resume, then a new commit binds from reads alone ---
out=$(BP3_DECIDER=human q demo u cap-node resume --reason "use localStorage")
echo "$out" | jq -e '.ok == true and .state == "todo" and .cycle == 2' >/dev/null || fail "resume revives: $out"
out=$(q demo r cap-node)
echo "$out" | jq -e '.state == "todo" and .blocked == null and (.legal_edges | index("handoff") != null)' >/dev/null || fail "revived read is clean todo: $out"
echo more > w.txt; git add w.txt; git commit -qm more
W2=$(git rev-parse HEAD)
out=$(q demo u cap-node handoff --commit "$W2" --reason "fresh worker")
echo "$out" | jq -e '.ok == true and .state == "handed_off" and .cycle == 2' >/dev/null || fail "fresh handoff after resume: $out"

# --- checkpoint only when the human needs the diff: clean block has none ---
q demo c clean-node >/dev/null
out=$(q demo u clean-node block --reason "pick a name")
echo "$out" | jq -e '.ok == true and .state == "blocked" and .human_action_required == true' >/dev/null || fail "clean block: $out"
out=$(q demo r clean-node)
echo "$out" | jq -e '.blocked.reason == "pick a name" and .blocked.checkpoint == null' >/dev/null || fail "clean block carries no checkpoint: $out"
if out=$(q demo u clean-node resume --reason "named" 2>&1); then fail "resume without human accepted"; fi
echo "$out" | jq -e '.ok == false and .error.code == "E_HUMAN_REQUIRED"' >/dev/null || fail "resume human gate: $out"

# --- dirty block checkpoints the exact work the human must see ---
q demo c dirty-node >/dev/null
echo wip > wip.txt
out=$(q demo u dirty-node block --reason "review this diff")
echo "$out" | jq -e '.ok == true and .state == "blocked"' >/dev/null || fail "dirty block: $out"
ckpt=$(q demo r dirty-node | jq -r '.blocked.checkpoint')
[ -n "$ckpt" ] && [ "$ckpt" != "null" ] || fail "dirty block checkpoint missing"
[ "$(git cat-file -t "$ckpt")" = "commit" ] || fail "checkpoint is not a commit: $ckpt"
rm wip.txt

# --- siblings continue: a blocked node starves only its dependents ---
q c blast >/dev/null
q blast c bx >/dev/null; q blast c by --depends-on bx >/dev/null; q blast c bw >/dev/null
q blast u bx block --reason "decide" >/dev/null
out=$(q r blast)
echo "$out" | jq -e '.ready == ["bw"] and .starved == [{"blocked": "bx", "starved": ["by"]}]' >/dev/null || fail "siblings continue, dependents starve: $out"

# --- Ticket #134: owner-bound resume --commit <rb> splits Signed scope delta vs Author delta without clobbering last_commit ---
q c rdelta >/dev/null
mkdir -p docs/quests/rdelta src
cat > docs/quests/rdelta/quest.json <<'JSON'
{
  "version": 1,
  "quest": "rdelta",
  "status": "proposed",
  "title": "Resume Delta",
  "tldr": "Verify owner-bound resume baseline split.",
  "bump": "patch",
  "chapters": {
    "nodes": [
      {"id": "n1", "title": "n1", "intent": "impl", "output": "src/f1.ml, src/f2.ml, src/f3.ml, src/f4.ml",
       "acceptance": {"objective": "initial gate", "prove_by": ["make check"], "done_when": "ok"}}
    ]
  }
}
JSON
cat > context.json <<'JSON'
{
  "version": 1,
  "repo": "blocked-fx",
  "summary": "Blocked fixture",
  "chapters": {
    "terms": {"terms": [{"name": "quest", "definition": "DAG"}]},
    "rules": {
      "languages": [{"name": "ocaml", "ext": [".ml"], "files": [], "shebang": [], "runs_in": [], "libs": []}],
      "data": {"ext": [".json"], "files": []},
      "surfaces": {"bp3_cli": ["bp3 q"], "skills": "md", "driven_harnesses": ["agy"], "forbidden_without_signoff": []},
      "rules": [],
      "signoffs": [{"date": "2026-12-02", "who": "owner", "owner_words": "ok", "signed": "stack"}]
    },
    "grading": {
      "title": "Grading",
      "gate": {"command": "make check", "notes": "Run gate."},
      "severity_policy": {"needs_fix_on": ["critical", "major"], "ship_with_followups_on": ["minor"]},
      "rules": [{"id": "run-gate", "severity": "critical", "scope": "code", "enforcement": "grader", "text": "Run gate."}]
    },
    "claims": {"refresh_days": 90, "dossier": "docs/dossiers/d.md", "claims": [], "lessons": []}
  }
}
JSON
git add docs/quests/rdelta/quest.json context.json; git commit -qm "rdelta spec"
q rdelta c n1 >/dev/null
echo "v1" > src/f1.ml; git add src/f1.ml; git commit -qm "n1 cycle 1"
C1=$(git rev-parse HEAD)
q rdelta u n1 handoff --commit "$C1" --reason "c1" >/dev/null
fixture_grade q rdelta u n1 grade --verdict needs_fix --reason "needs owner scope signoff" >/dev/null

# Invalid --commit fails E_NOT_FOUND (exit 2); non-human resume with --commit fails E_HUMAN_REQUIRED (exit 1)
rc=0; out=$(BP3_DECIDER=human q rdelta u n1 resume --commit deadbeef --reason "bad" 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "bad resume --commit exit code: $rc ($out)"
echo "$out" | jq -e '.ok == false and .error.code == "E_NOT_FOUND"' >/dev/null || fail "bad resume --commit error: $out"
rc=0; out=$(q rdelta u n1 resume --commit "$C1" --reason "no human" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "non-human resume --commit exit code: $rc ($out)"
echo "$out" | jq -e '.ok == false and .error.code == "E_HUMAN_REQUIRED"' >/dev/null || fail "non-human resume --commit error: $out"

# Divergent commit off C1 (does not descend from owner baseline RB)
git checkout -qb divergent "$C1"
echo "div" > src/f1.ml; git add src/f1.ml; git commit -qm "divergent fix"
DIV=$(git rev-parse HEAD)
git checkout -q master

# Owner merges dated signoff + updated acceptance at RB and resumes with --commit RB
sed 's/initial gate/owner-signed gate/' docs/quests/rdelta/quest.json > docs/quests/rdelta/quest.json.tmp
mv docs/quests/rdelta/quest.json.tmp docs/quests/rdelta/quest.json
sed 's/"signed": "stack"/"signed": "stack+scope"/' context.json > context.json.tmp
mv context.json.tmp context.json
git add docs/quests/rdelta/quest.json context.json; git commit -qm "owner signed scope merge"
RB=$(git rev-parse HEAD)
out=$(BP3_DECIDER=human q rdelta u n1 resume --commit "$RB" --reason "owner signed scope merge")
echo "$out" | jq -e --arg c1 "$C1" --arg rb "$RB" '.ok == true and .state == "todo" and .cycle == 2 and .commit == $c1 and .resume_commit == $rb' >/dev/null || fail "resume --commit clobbered last_commit or omitted resume_commit: $out"
db_lc=$(sqlite3 "$BP3_DB" "SELECT last_commit FROM nodes WHERE quest='rdelta' AND node='n1';")
[ "$db_lc" = "$C1" ] || fail "nodes.last_commit clobbered: want $C1, got $db_lc"

# Handoff of commit not descending from RB fails E_MISSING_ANCESTOR
rc=0; out=$(q rdelta u n1 handoff --commit "$DIV" --reason "divergent" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "divergent handoff exit code: $rc ($out)"
echo "$out" | jq -e --arg rb "$RB" '.ok == false and .error.code == "E_MISSING_ANCESTOR" and .error.facts.resume_baseline == $rb' >/dev/null || fail "divergent handoff error: $out"

# Author commits 4 owned files on top of RB; brief isolates them in Author delta
for f in f1 f2 f3 f4; do echo "impl $f" > "src/$f.ml"; done
git add src/f1.ml src/f2.ml src/f3.ml src/f4.ml; git commit -qm "author 4 owned files"
C2=$(git rev-parse HEAD)
q rdelta u n1 handoff --commit "$C2" --reason "author fix" >/dev/null
b_split=$(q rdelta n n1 brief --desk /tmp | jq -r .brief)
printf '%s' "$b_split" | grep -qF -- "- Signed scope delta: \`git diff ${C1:0:7}..${RB:0:7}\`" || fail "Read first missing Signed scope delta: $b_split"
printf '%s' "$b_split" | grep -qF -- "- Author delta: \`git diff ${RB:0:7}..${C2:0:7}\`" || fail "Read first missing Author delta: $b_split"
printf '%s' "$b_split" | grep -qF -- "owner resumed at baseline ${RB:0:7}" || fail "Previous round missing owner baseline: $b_split"
if printf '%s' "$b_split" | grep -qF -- "git diff ${C1:0:7}..${C2:0:7}"; then fail "brief collapsed prev..commit: $b_split"; fi
author_files=$(git diff --name-only "$RB..$C2" | LC_ALL=C sort | paste -sd, -)
[ "$author_files" = "src/f1.ml,src/f2.ml,src/f3.ml,src/f4.ml" ] || fail "Author delta did not isolate 4 owned files: $author_files"

# Post-baseline author edit to quest.json acceptance appears inside Author delta
git checkout -qb post-tamper "$RB"
sed 's/owner-signed gate/tampered gate/' docs/quests/rdelta/quest.json > docs/quests/rdelta/quest.json.tmp
mv docs/quests/rdelta/quest.json.tmp docs/quests/rdelta/quest.json
git add docs/quests/rdelta/quest.json; git commit -qm "tamper acceptance after rb"
echo "ok" > src/f1.ml; git add src/f1.ml; git commit -qm "follow-up code"
C3=$(git rev-parse HEAD)
git diff --name-only "$RB..$C3" | grep -qF "docs/quests/rdelta/quest.json" || fail "post-baseline acceptance edit missing from Author delta"
git checkout -q master

echo "blocked tests: ok"
