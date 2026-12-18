#!/usr/bin/env bash
# Runnable scratch demo for 2026-12-18-stacked-maps-checks-and-resume-delta
# Exercises Tickets #132 (q check --file + strict flags), #124 (embedded owner-signoff lint),
# and #134 (owner-bound resume --commit baseline + split grading brief) in an isolated temp repo.
set -euo pipefail

repo=$(cd "$(dirname "$0")/../../../.." && pwd)
bin="${BP3_Q_BIN:-$repo/_build/default/src/quest/main.exe}"
[ -x "$bin" ] || { echo "build first: dune build src/quest/main.exe" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-demo-stacked-delta.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/repo/bin" "$work/repo/plans" "$work/repo/docs/quests/demo-q" "$work/repo/src"
cp "$repo/bin/bp3" "$work/repo/bin/"
cp "$repo"/plans/*.yaml "$work/repo/plans/"
sed 's/^max_cycles: .*/max_cycles: 1/' "$work/repo/plans/default.yaml" > "$work/repo/plans/default.yaml.tmp"
mv "$work/repo/plans/default.yaml.tmp" "$work/repo/plans/default.yaml"

cd "$work/repo"
git init -q -b master
git config user.email demo@bp3
git config user.name demo
export BP3_DB="$work/bp3.sqlite" BP3_Q_BIN="$bin" BP3_HARNESS=agy BP3_MODEL=demo

cat > backpack.json <<'JSON'
{"version":1,"repo":"demo-repo","lifecycle":"alpha"}
JSON
cat > context.json <<'JSON'
{
  "version": 1,
  "repo": "demo-repo",
  "summary": "Demo repo book",
  "chapters": {
    "terms": {"terms": [{"name": "quest", "definition": "DAG of nodes"}]},
    "rules": {
      "languages": [{"name": "ocaml", "ext": [".ml"], "files": [], "shebang": [], "runs_in": [], "libs": []}],
      "data": {"ext": [".json"], "files": []},
      "surfaces": {"bp3_cli": ["bp3 q"], "skills": "md", "driven_harnesses": ["agy"], "forbidden_without_signoff": []},
      "rules": [],
      "signoffs": [{"date": "2026-12-18", "who": "owner", "owner_words": "ok", "signed": "stack"}]
    },
    "grading": {
      "title": "Grading",
      "gate": {"command": "make check-full", "notes": "Run gate."},
      "severity_policy": {"needs_fix_on": ["critical", "major"], "ship_with_followups_on": ["minor"]},
      "rules": [{"id": "run-gate", "severity": "critical", "scope": "code", "enforcement": "grader", "text": "Run gate."}]
    },
    "claims": {"refresh_days": 90, "dossier": "docs/dossiers/d.md", "claims": [], "lessons": []}
  }
}
JSON
cat > docs/quests/demo-q/quest.json <<'JSON'
{
  "version": 1,
  "quest": "demo-q",
  "status": "proposed",
  "date": "2026-12-18",
  "title": "Demo Quest",
  "tldr": "Demonstrate q check --file, signoff lint, and resume --commit delta split.",
  "bump": "patch",
  "chapters": {
    "shape": {"preflight_research": {"mode": "waived", "reason": "demo"}},
    "contract": {"inputs": ["demo"], "outputs": ["demo"]},
    "nodes": [
      {
        "id": "node-demo-1-feature",
        "node": "demo.1",
        "title": "feature",
        "tldr": "Implement demo feature.",
        "kind": "code",
        "lane": "micro",
        "depends_on": [],
        "intent": "Before coding, require owner agreement on the schema.",
        "output": "src/demo.ml",
        "acceptance": {"objective": "initial gate", "prove_by": ["make check"], "done_when": "ok"}
      }
    ]
  }
}
JSON
git add -A && git commit -qm "seed demo quest"

echo "=== 1. Ticket #124 + #132: bp3 q check --file returns resolved file + digest and flags embedded owner signoff ==="
chk=$(./bin/bp3 q check demo-q --file docs/quests/demo-q/quest.json)
echo "$chk" | jq '{ok, file, digest, minor_rules: [.findings[] | select(.severity=="minor") | .rule_id]}'
echo "$chk" | jq -e '.ok == true and (.digest | length == 32) and (.findings | any(.rule_id == "chapter.embedded_owner_signoff" and .severity == "minor"))' >/dev/null

echo "=== 2. Ticket #132 refusal: unknown flag --commit exits 2 (E_USAGE) ==="
rc=0; bad=$(./bin/bp3 q check demo-q --commit HEAD 2>&1) || rc=$?
echo "rc=$rc code=$(echo "$bad" | jq -r .error.code)"
[ "$rc" -eq 2 ] && echo "$bad" | jq -e '.error.code == "E_USAGE"' >/dev/null

echo "=== 3. Ticket #134: owner resume --commit <rb> splits Signed scope delta vs Author delta without clobbering last_commit ==="
./bin/bp3 q c demo-q --file docs/quests/demo-q/quest.json >/dev/null
echo "let v = 1" > src/demo.ml && git add src/demo.ml && git commit -qm "c1"
C1=$(git rev-parse HEAD)
./bin/bp3 q demo-q n node-demo-1-feature e handoff --commit "$C1" --reason "c1" >/dev/null
./bin/bp3 q demo-q n node-demo-1-feature e grade --verdict needs_fix --reason "needs owner scope signoff" >/dev/null

sed 's/initial gate/owner-signed gate/' docs/quests/demo-q/quest.json > docs/quests/demo-q/quest.json.tmp
mv docs/quests/demo-q/quest.json.tmp docs/quests/demo-q/quest.json
git add docs/quests/demo-q/quest.json && git commit -qm "owner signed scope merge"
RB=$(git rev-parse HEAD)
res=$(BP3_DECIDER=human ./bin/bp3 q demo-q n node-demo-1-feature e resume --commit "$RB" --reason "signed scope merge")
echo "$res" | jq '{ok, state, cycle, commit_preserved: (.commit == "'"$C1"'"), resume_commit}'
echo "$res" | jq -e --arg c1 "$C1" --arg rb "$RB" '.commit == $c1 and .resume_commit == $rb' >/dev/null

echo "let v = 2" > src/demo.ml && git add src/demo.ml && git commit -qm "c2 author fix"
C2=$(git rev-parse HEAD)
./bin/bp3 q demo-q n node-demo-1-feature e handoff --commit "$C2" --reason "c2" >/dev/null
brief=$(./bin/bp3 q demo-q n node-demo-1-feature brief --desk /tmp | jq -r .brief)
printf '%s\n' "$brief" | grep -E 'Signed scope delta:|Author delta:'
printf '%s' "$brief" | grep -qF -- "- Signed scope delta: \`git diff ${C1:0:7}..${RB:0:7}\`"
printf '%s' "$brief" | grep -qF -- "- Author delta: \`git diff ${RB:0:7}..${C2:0:7}\`"

echo "demo: ok"
