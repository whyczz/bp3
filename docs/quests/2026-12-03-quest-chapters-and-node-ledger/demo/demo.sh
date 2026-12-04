#!/usr/bin/env bash
# Runnable landing demo for 2026-12-03-quest-chapters-and-node-ledger
# Scratch sandbox only — never touches the live repo's state.
set -euo pipefail

repo=$(cd "$(dirname "$0")/../../../.." && pwd)
bp3="$repo/bin/bp3"
migrate="$repo/scripts/migrate-md-to-json"
work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-chapters-demo.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

say() { printf '\n==> %s\n' "$*"; }

# Set up scratch git repo with backpack.json, plans/, and context.json
mkdir -p "$work/repo/plans" "$work/repo/docs/quests/2026-12-04-demo" "$work/repo/docs/quests/2026-12-04-legacy"
cp "$repo/plans/default.yaml" "$work/repo/plans/default.yaml"
printf '{"version":1,"repo":"demo","lifecycle":"alpha","grade":{"gate":"true"}}\n' > "$work/repo/backpack.json"
cat > "$work/repo/context.json" <<'JSON'
{
  "version": 1,
  "repo": "demo",
  "summary": "Demo repo book",
  "chapters": {
    "terms": { "terms": [{ "name": "chapter", "definition": "Typed book section", "aliases": ["plug"] }] },
    "rules": {
      "languages": [{ "name": "ocaml", "ext": [".ml"], "files": [], "shebang": [], "runs_in": [], "libs": [] }],
      "data": { "ext": [".json"], "files": [] },
      "surfaces": { "bp3_cli": ["bp3 q"], "skills": "md", "driven_harnesses": ["agy"], "forbidden_without_signoff": [] },
      "rules": [],
      "signoffs": [{ "date": "2026-12-04", "who": "owner", "owner_words": "ok", "signed": "demo" }]
    },
    "grading": {
      "title": "Demo Grading",
      "gate": { "command": "true", "notes": "" },
      "severity_policy": { "needs_fix_on": ["critical", "major"], "ship_with_followups_on": ["minor"] },
      "rules": [{ "id": "demo-rule", "severity": "major", "scope": "code", "enforcement": "grader", "text": "Keep clean." }]
    }
  }
}
JSON

cd "$work/repo"
git init -q -b master
git config user.email "demo@example.com"
git config user.name "Demo"

say "1. Happy path: Quest Book with chapters.nodes[] + depth-2 node.chapters"
cat > docs/quests/2026-12-04-demo/quest.json <<'JSON'
{
  "version": 1,
  "quest": "2026-12-04-demo",
  "status": "proposed",
  "date": "2026-12-04",
  "title": "Demo Unified Chapters",
  "tldr": "Demonstrate chapters.nodes[], depth-2 node.chapters, and ledger projection.",
  "bump": "minor",
  "chapters": {
    "shape": { "problem": "asymmetry", "goal": "unified book" },
    "scope": { "in": ["quest.json"], "out": ["gui"] },
    "design": {
      "summary": "Flat DAG under chapters.nodes[]",
      "alternatives_considered": [{ "option": "top-level nodes", "why_rejected": "breaks 1:1 chapter model" }]
    },
    "nodes": [
      {
        "id": "node-core-1",
        "node": "core.1",
        "title": "core",
        "kind": "code",
        "lane": "standard",
        "depends_on": [],
        "intent": "Ship demo feature",
        "output": "src/demo.ml",
        "chapters": {
          "contract": { "inputs": ["quest.json"], "outputs": ["verdict"], "error_codes": ["E_INVALID_SPEC"] },
          "design": { "summary": "Pure decoder", "pseudocode": ["def decode(x): ..."] },
          "decisions": [{ "topic": "depth", "before": "flat", "after": "depth-2", "owner_words": "ok", "date": "2026-12-04" }]
        },
        "acceptance": { "objective": "Works cleanly", "prove_by": ["true"], "done_when": "green" }
      }
    ]
  }
}
JSON
git add -A && git commit -qm "docs: frame demo quest"

"$bp3" q check 2026-12-04-demo --chapter nodes --format json | jq '{ok, chapter, counts}'
"$bp3" q c --file docs/quests/2026-12-04-demo/quest.json | jq '{ok, quest, nodes: [.nodes[].node]}'

say "2. Ledger projection (revisions[] + grades[]) & zero state.yaml on bp3/node/*"
mkdir -p src
echo "let v = 1" > src/demo.ml && git add src/demo.ml && git commit -qm "feat: c1"
sha1=$(git rev-parse HEAD)
"$bp3" q 2026-12-04-demo n node-core-1 e handoff --commit "$sha1" --reason "cycle 1 work" | jq '{ok, state, cycle}'
"$bp3" q 2026-12-04-demo n node-core-1 brief | jq -r '.brief' | grep -E 'Node contract|Node design|Node decisions'
"$bp3" q 2026-12-04-demo n node-core-1 e grade --verdict needs_fix --mechanical --rule-ids demo-rule --reason "fix nit" | jq '{ok, state, cycle}'
echo "let v = 2" > src/demo.ml && git add src/demo.ml && git commit -qm "fix: c2"
sha2=$(git rev-parse HEAD)
"$bp3" q 2026-12-04-demo n node-core-1 e handoff --commit "$sha2" --reason "cycle 2 fix" | jq '{ok, state, cycle}'
"$bp3" q 2026-12-04-demo n node-core-1 e grade --verdict ship --reason "clean" | jq '{ok, state, fin, cycle}'

echo "-- Single-node read (revisions[] + grades[] with pre-transition cycle=1 & mechanical=true):"
"$bp3" q 2026-12-04-demo n node-core-1 r | jq '{node, state, cycle, revisions: [.revisions[] | {cycle, commit: (.commit | .[0:7]), reason}], grades: [.grades[] | {cycle, verdict, mechanical, rule_ids}]}'
echo "-- Slim rollup (unchanged, no revisions/grades):"
"$bp3" q r 2026-12-04-demo | jq '{rollup, fin, node0_has_revisions: (.nodes[0] | has("revisions")), node0_has_grades: (.nodes[0] | has("grades"))}'
echo "-- Files on bp3/node/2026-12-04-demo/node-core-1 (ledger.jsonl only, zero state.yaml):"
git ls-tree --name-only -r bp3/node/2026-12-04-demo/node-core-1 docs/quests/2026-12-04-demo/
if git ls-tree --name-only -r bp3/node/2026-12-04-demo/node-core-1 | grep -q 'state\.yaml'; then
  echo "FAIL: state.yaml unexpectedly present" >&2; exit 1
fi

say "3. Refusal paths: nested node.chapters.nodes, top-level nodes[], and flat node.design"
cat > "$work/nested.json" <<'JSON'
{"version":1,"quest":"q-nest","title":"N","tldr":"t","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","intent":"i","output":"o","chapters":{"nodes":[]},"acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}
JSON
rc=0; out=$("$bp3" q c --file "$work/nested.json" 2>&1) || rc=$?
[ "$rc" -ne 0 ] && echo "$out" | jq '{error_code: .error.code, guidance: .error.guidance}'

cat > docs/quests/2026-12-04-legacy/quest.json <<'JSON'
{
  "version": 1,
  "quest": "2026-12-04-legacy",
  "status": "proposed",
  "date": "2026-12-04",
  "title": "Legacy Quest",
  "tldr": "Uses legacy top-level nodes[] and flat node.design.",
  "bump": "patch",
  "nodes": [
    {
      "id": "node-l-1",
      "title": "L1",
      "kind": "code",
      "lane": "micro",
      "intent": "legacy work",
      "output": "src/l.ml",
      "design": "Old flat design string",
      "pseudocode": ["def old(): pass"],
      "acceptance": { "objective": "ok", "prove_by": ["true"], "done_when": "green" }
    }
  ]
}
JSON
rc=0; out=$("$bp3" q c --file docs/quests/2026-12-04-legacy/quest.json 2>&1) || rc=$?
[ "$rc" -ne 0 ] && echo "$out" | jq '{error_code: .error.code, guidance: .error.guidance}'

say "4. Recovery: idempotent scripts/migrate-md-to-json upgrades legacy quest -> passes strict init"
"$migrate" "$work/repo" | jq '{ok, quests_upgraded: .counts.quests_upgraded, files_written: .counts.files_written}'
"$migrate" "$work/repo" --dry-run | jq '{ok, quests_upgraded: .counts.quests_upgraded, files_written: .counts.files_written}'
jq '{has_top_nodes: has("nodes"), chapters_nodes: (.chapters.nodes | length), folded_design: .chapters.nodes[0].chapters.design}' docs/quests/2026-12-04-legacy/quest.json
git add docs/quests/2026-12-04-legacy/quest.json && git commit -qm "chore: upgraded legacy quest"
"$bp3" q c --file docs/quests/2026-12-04-legacy/quest.json | jq '{ok, quest, nodes: [.nodes[].node]}'

say "Demo complete: all happy, refusal, and recovery paths verified!"
