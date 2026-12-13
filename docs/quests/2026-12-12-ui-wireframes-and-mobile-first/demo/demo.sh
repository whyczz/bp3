#!/usr/bin/env bash
set -euo pipefail

# Scratch sandbox demo for 2026-12-12-ui-wireframes-and-mobile-first.
# Exercises: rich-web-ui init-repo scaffold, domain.missing_ui_wireframe refusal
# (empty and whitespace-only ASCII lines), recovery with a valid ASCII wireframe,
# and entry-pass domain posture rendering. Never touches this repo's state.

repo_root=$(cd "$(dirname "$0")/../../../.." && pwd)
bp3="$repo_root/bin/bp3"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

export BP3_DB="$work/bp3.sqlite"
export BP3_DESKS_DIR="$work/desks"

echo "==> 1. Scaffold a scratch rich-web-ui repo"
mkdir -p "$work/app"
git -C "$work/app" init -q -b master
git -C "$work/app" config user.email "demo@example.com"
git -C "$work/app" config user.name "Demo"
echo "readme" > "$work/app/README.md"
git -C "$work/app" add README.md
git -C "$work/app" commit -qm "init"

(cd "$work/app" && env -u BP3_ROOT "$bp3" init-repo --lifecycle alpha --domain rich-web-ui) | jq '{ok, domains, context_created}'
jq '{invariants: [.chapters.terms.invariants[].id], grading_rules: [.chapters.grading.rules[].id], craft_rules: [.chapters.craft.rules[].id]}' "$work/app/context.json"

echo "==> 2. Refusal path: forward-only rich-web-ui quest without ASCII wireframe"
mkdir -p "$work/app/docs/quests/2026-12-12-ui-panel"
cat > "$work/app/docs/quests/2026-12-12-ui-panel/quest.json" <<'EOF'
{
  "version": 1,
  "quest": "2026-12-12-ui-panel",
  "status": "proposed",
  "date": "2026-12-12",
  "title": "Responsive Panel",
  "tldr": "Add responsive live panel",
  "bump": "minor",
  "chapters": {
    "shape": {
      "problem": "Need responsive chart panel",
      "goal": "Ship mobile-first panel",
      "demo": ["$ open / -> panel renders at 390px and 1280px"],
      "success_picture": ["Zero overflow at 390px"],
      "preflight_research": { "mode": "waived", "reason": "demo fixture" }
    },
    "scope": { "in": ["panel"], "out": ["auth"] },
    "contract": { "inputs": ["GET /api/panel"], "outputs": ["200 JSON"], "error_codes": ["409"] },
    "design": {
      "summary": "Responsive panel",
      "layout": ["web/Panel.svelte"],
      "names": ["panel"],
      "concepts": ["mobile-first-responsive"],
      "alternatives_considered": [{ "option": "desktop-only", "why_rejected": "breaks 390px" }],
      "failure_modes": [{ "scenario": "390px overflow", "mitigation": "min-w-0 flex wrap" }],
      "diagrams": [{ "title": "Blank", "format": "ascii", "lines": ["   "] }]
    },
    "nodes": [
      {
        "id": "node-ui-1-panel",
        "node": "ui.1",
        "title": "panel",
        "tldr": "Build responsive Svelte 5 panel with teardown",
        "kind": "code",
        "lane": "standard",
        "depends_on": [],
        "intent": "Add panel",
        "output": "web/Panel.svelte",
        "acceptance": { "objective": "o", "prove_by": ["make check"], "done_when": "d" }
      }
    ]
  }
}
EOF

if out=$(cd "$work/app" && env -u BP3_ROOT "$bp3" q check 2026-12-12-ui-panel --chapter design --format json); then
  echo "expected domain.missing_ui_wireframe refusal, got pass: $out" >&2
  exit 1
fi
echo "$out" | jq '{ok, counts, findings: [.findings[] | {rule_id, severity}]}'
echo "$out" | jq -e '.ok == false and any(.findings[]; .rule_id == "domain.missing_ui_wireframe" and .severity == "major")' >/dev/null

echo "==> 3. Recovery path: add non-blank ASCII mobile + desktop wireframe"
jq '.chapters.design.diagrams = [{
  "title": "Mobile (<768px) + Desktop (>=1280px) Wireframe",
  "format": "ascii",
  "lines": [
    "Mobile (390px)          Desktop (>=1280px)",
    "+------------+          +--------+------------+",
    "| [Tabs]     |          | Watch  | Live Chart |",
    "| Live Chart |          | List   | + Controls |",
    "+------------+          +--------+------------+"
  ]
}]' "$work/app/docs/quests/2026-12-12-ui-panel/quest.json" > "$work/app/docs/quests/2026-12-12-ui-panel/quest.json.tmp"
mv "$work/app/docs/quests/2026-12-12-ui-panel/quest.json.tmp" "$work/app/docs/quests/2026-12-12-ui-panel/quest.json"

ok_out=$(cd "$work/app" && env -u BP3_ROOT "$bp3" q check 2026-12-12-ui-panel --chapter design --format json)
echo "$ok_out" | jq '{ok, counts}'
echo "$ok_out" | jq -e '.ok == true and .counts.major == 0' >/dev/null

echo "==> 4. Entry pass posture includes mobile-first breakpoints and Slice 1 ASCII wireframe"
pass_out=$(cd "$work/app" && env -u BP3_ROOT "$bp3" pass render quest --stage entry --intent "Add live chart panel")
brief_path=$(echo "$pass_out" | jq -r '.passes[0].brief_path')
grep -n 'mobile-first' "$brief_path" | head -n 3
echo "demo: ok"
