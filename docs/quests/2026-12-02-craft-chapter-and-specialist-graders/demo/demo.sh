#!/usr/bin/env bash
# Runnable sandbox demo for 2026-12-02-craft-chapter-and-specialist-graders.
# Runs strictly inside a fresh mktemp -d repo — never touches this checkout's state.
set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/../../../.." && pwd)
bp3_bin="$repo_root/bin/bp3"
q_bin="$repo_root/_build/default/src/quest/main.exe"
[ -x "$q_bin" ] || { echo "missing built binary: $q_bin (run make check)" >&2; exit 2; }

work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-craft-demo.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

export HOME="$work/home"
export BP3_DESKS_DIR="$work/desks"
export BP3_Q_BIN="$q_bin"
mkdir -p "$work/demo/bin" "$work/demo/plans" "$work/home"
cp "$bp3_bin" "$work/demo/bin/bp3"
cp "$repo_root"/plans/*.yaml "$work/demo/plans/"
cd "$work/demo"

git init -q -b master
git config user.email demo@bp3.local
git config user.name "bp3 demo"

cat > backpack.json <<'EOF'
{
  "version": 1,
  "repo": "bp3",
  "lifecycle": "alpha",
  "grade": {
    "gate": "true",
    "roles": {
      "standard": { "correctness": "flash", "craft": "pro" },
      "high-blast-radius": { "correctness": "flash", "craft": "pro", "red-chair": "pro" }
    }
  }
}
EOF
cp "$repo_root/context.json" context.json
echo "let x = 1" > app.ml
git add -A && git commit -qm "chore: seed backpack.json with grade.roles and context.json with chapters.craft"

echo "=== 1. Happy path: bp3 config surfaces chapters.craft + grade.roles ==="
cfg=$(./bin/bp3 config)
printf '%s\n' "$cfg" | jq '{craft_rules: .context.craft_rules, roles: .repo_config.grade.roles}'
printf '%s' "$cfg" | jq -e '.context.craft_rules == 5 and .repo_config.grade.roles.standard.craft == "pro" and .repo_config.grade.roles["high-blast-radius"]["red-chair"] == "pro"' >/dev/null

echo ""
echo "=== 2. Happy path: init quest, handoff code node, render 3 specialist role briefs ==="
Q="2026-12-02-craft-demo"
mkdir -p "docs/quests/$Q"
cat > "docs/quests/$Q/quest.json" <<'EOF'
{
  "version": 1,
  "quest": "2026-12-02-craft-demo",
  "status": "proposed",
  "date": "2026-12-02",
  "title": "Craft Demo",
  "tldr": "Exercise chapters.craft and 3-role specialist briefs.",
  "bump": "minor",
  "blast_radius": {
    "surfaces": ["app.ml"],
    "backwards_compat": "Strictly additive.",
    "rollback": "Revert commit."
  },
  "chapters": {
    "shape": {
      "problem": "Need craft rules and specialist grading.",
      "solution": "Read chapters.craft and fan out 3 roles.",
      "success_picture": ["bp3 config shows craft_rules == 5 and grade.roles"]
    },
    "scope": { "in": ["app.ml"], "out": ["foreign repos"] },
    "contract": { "inputs": ["quest.json"], "outputs": ["brief --role"], "error_codes": ["E_PROTECTED_FILE"] },
    "design": {
      "data_models": ["CraftRule"],
      "state_machine": ["todo -> handed_off -> landed"],
      "functions": ["decode_craft_chapter"],
      "alternatives_considered": [{ "option": "single grader", "why_rejected": "misses craft & adversarial checks" }],
      "failure_modes": [{ "scenario": "unauthorized craft edit", "mitigation": "E_PROTECTED_FILE refusal" }]
    },
    "decisions": [],
    "red_chair": { "findings": [], "open_questions": [], "context_citations": [] }
  },
  "nodes": [
    {
      "id": "node-demo-1-feature",
      "title": "feature",
      "kind": "code",
      "lane": "high-blast-radius",
      "intent": "Add feature cleanly.",
      "output": "app.ml",
      "acceptance": {
        "objective": "Feature works.",
        "prove_by": ["true"],
        "done_when": "Tests pass."
      }
    }
  ]
}
EOF
git add "docs/quests/$Q/quest.json" && git commit -qm "docs(quest): add craft demo quest"
check_out=$(./bin/bp3 q check "$Q" --format json)
printf '%s\n' "$check_out" | jq '{ok, counts}'
printf '%s' "$check_out" | jq -e '.ok == true and .counts.critical == 0 and .counts.major == 0' >/dev/null
./bin/bp3 q c --file "docs/quests/$Q/quest.json" | jq '{ok, quest, nodes: (.nodes | length)}'

echo "let x = 2" > app.ml
git add app.ml && git commit -qm "feat: update app.ml"
SHA=$(git rev-parse HEAD)
./bin/bp3 q "$Q" n node-demo-1-feature e handoff --commit "$SHA" --reason "Ready for 3-role grading" | jq '{ok, state, cycle}'

for role in correctness craft red-chair; do
  first_line=$(./bin/bp3 q "$Q" n node-demo-1-feature brief --role "$role" | jq -r '.brief' | head -n 1)
  echo "  [$role] $first_line"
  printf '%s' "$first_line" | grep -q "\[$role\]"
done
./bin/bp3 q "$Q" n node-demo-1-feature brief --role craft | jq -r '.brief' | grep -q 'craft.applicative-json-decode'
./bin/bp3 q "$Q" n node-demo-1-feature brief --role red-chair | jq -r '.brief' | grep -q 'Adversarial review focus'

echo ""
echo "=== 3. Refusal path: unauthorized edit to context.json#chapters.craft -> E_PROTECTED_FILE ==="
./bin/bp3 q "$Q" n node-demo-1-feature e grade --verdict needs_fix --rule-ids craft.applicative-json-decode --reason "demo bounce" >/dev/null
jq '.chapters.craft.rules[0].prefer = "anything goes"' context.json > context.json.tmp && mv context.json.tmp context.json
git add context.json && git commit -qm "chore: unauthorized craft rule edit"
BAD_SHA=$(git rev-parse HEAD)
set +e
refused=$(./bin/bp3 q "$Q" n node-demo-1-feature e handoff --commit "$BAD_SHA" --reason "sneak craft edit" 2>&1)
rc=$?
set -e
printf '%s\n' "$refused" | jq '{ok, code: .error.code, paths: .error.facts.paths}'
[ "$rc" -ne 0 ]
printf '%s' "$refused" | jq -e '.error.code == "E_PROTECTED_FILE" and (.error.facts.paths | index("context.json#chapters.craft") != null)' >/dev/null

echo ""
echo "=== 4. Recovery path: authorized --allow-protected handoff succeeds ==="
./bin/bp3 q "$Q" n node-demo-1-feature e handoff --commit "$BAD_SHA" --allow-protected --reason "owner-approved craft edit" | jq '{ok, state, cycle}'

echo ""
echo "=== 5. Applicative Json_decode multi-error accumulation on backpack.json ==="
cat > backpack.json <<'EOF'
{"version":9,"repo":"bad repo","lifecycle":"staging","grade":{"roles":{"micro":{"style":"ultra"}}}}
EOF
set +e
bad_cfg=$(./bin/bp3 config 2>&1)
rc2=$?
set -e
printf '%s\n' "$bad_cfg" | jq '{ok, code: .error.code, detail: .error.facts.detail}'
[ "$rc2" -ne 0 ]
printf '%s' "$bad_cfg" | jq -e '.error.facts.detail | (contains("unsupported version 9") and contains("invalid lifecycle") and contains("unknown key grade.roles.micro.style") and contains("invalid model tier"))' >/dev/null

echo ""
echo "DEMO OK"
