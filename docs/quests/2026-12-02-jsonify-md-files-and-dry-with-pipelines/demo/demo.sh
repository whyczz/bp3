#!/usr/bin/env bash
# Runnable sandbox demo for 2026-12-02-jsonify-md-files-and-dry-with-pipelines.
# Runs strictly inside a fresh mktemp -d repo — never touches this checkout's state.
set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/../../../.." && pwd)
bp3_bin="$repo_root/bin/bp3"
q_bin="$repo_root/_build/default/src/quest/main.exe"
[ -x "$q_bin" ] || { echo "missing built binary: $q_bin (run make check)" >&2; exit 2; }

work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-jsonify-demo.XXXXXX")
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
{"version":1,"repo":"bp3","lifecycle":"alpha","grade":{"gate":"true"}}
EOF
cp "$repo_root/context.json" context.json
echo hello > app.txt
git add -A && git commit -qm "chore: seed repo book context.json"

echo "=== 1. Repo Book: bp3 config reads context.json ==="
cfg=$(./bin/bp3 config)
printf '%s\n' "$cfg" | jq '{lifecycle: .repo_config.lifecycle, context: .context}'
printf '%s' "$cfg" | jq -e '.context.present == true and .context.terms > 0 and .context.grading_rules > 0 and .context.claims > 0' >/dev/null

echo ""
echo "=== 2. Refusal path: bp3 q check catches open red_chair finding + avoided alias ==="
Q="2026-12-02-json-demo"
mkdir -p "docs/quests/$Q"
cat > "docs/quests/$Q/quest.json" <<'EOF'
{
  "version": 1,
  "quest": "2026-12-02-json-demo",
  "status": "proposed",
  "date": "2026-12-02",
  "title": "JSON-Only Demo Quest",
  "tldr": "Prove two JSON books + Chapter pipeline end to end.",
  "bump": "patch",
  "chapters": {
    "shape": {"problem": "Markdown governance files drift from code", "goal": "Unify onto context.json and quest.json"},
    "scope": {"in": ["JSON book"], "out": ["GUI"]},
    "design": {"alternatives_considered": [{"option": "Keep markdown", "why_rejected": "Prose drifts from CLI/Warden"}]},
    "decisions": [{"id": "D-1", "topic": "terminology", "before": "section", "after": "Chapter"}],
    "red_chair": {
      "findings": [
        {"id": "RC-1", "rule_id": "r1", "layer": "llm", "severity": "critical", "claim": "Unsettled edge case", "evidence": "app.txt", "disposition": "open"}
      ],
      "open_questions": []
    }
  },
  "nodes": [
    {
      "id": "node-demo-1",
      "title": "demo-1",
      "kind": "code",
      "lane": "standard",
      "intent": "Use worktree safely",
      "output": "app.txt",
      "acceptance": {"objective": "Prove JSON brief and warden.", "prove_by": ["true"], "done_when": "app.txt updated"}
    }
  ]
}
EOF
rc=0
./bin/bp3 q check "$Q" --format table || rc=$?
echo "(bp3 q check exited $rc — expected 1)"
[ "$rc" -eq 1 ]

echo ""
echo "=== 3. Recovery path: fix finding & alias -> bp3 q check passes (exit 0) ==="
jq '.chapters.red_chair.findings[0].disposition = "settled"
  | .chapters.red_chair.findings[0].resolution = "Settled in demo"
  | .nodes[0].intent = "Use desk safely"' \
  "docs/quests/$Q/quest.json" > "$work/q.tmp"
mv "$work/q.tmp" "docs/quests/$Q/quest.json"
./bin/bp3 q check "$Q" --format table

echo ""
echo "=== 4. JSON-only quest init, handoff, surgical JSON brief, grade --rule-ids, and JSON Warden ==="
git add "docs/quests/$Q/quest.json" && git commit -qm "docs: frame JSON-only quest (zero QUEST.md)"
./bin/bp3 q c "$Q" --file "docs/quests/$Q/quest.json" | jq '{ok, quest, nodes: [.nodes[].node]}'
echo "shipped" >> app.txt && git add app.txt && git commit -qm "feat: demo change"
sha=$(git rev-parse HEAD)
./bin/bp3 q "$Q" n node-demo-1 e handoff --commit "$sha" --reason "demo handoff" | jq '{ok, state, commit: .commit[0:7]}'
brief_txt=$(./bin/bp3 q "$Q" n node-demo-1 brief | jq -r .brief)
printf '%s\n' "$brief_txt" | grep -E 'context\.json|D-1|constraints-signoff' | head -n 6
./bin/bp3 q "$Q" n node-demo-1 e grade --verdict ship --rule-ids constraints-signoff --reason "clean" | jq '{ok, state, fin}'
./bin/bp3 warden "$Q" --no-sessions | jq '{ok, quests, total_findings: .counts.total, grade_rule_ids}'

echo ""
echo "DEMO OK"
