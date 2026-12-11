#!/usr/bin/env bash
# Runnable demo for 2026-12-11-craft-mental-model-vocab (Ticket #41).
# Runs strictly against scratch temp dirs; never mutates repo or live global skills.
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$script_dir/../../../.." && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/bp3-demo-mental-model.XXXXXX")"
cleanup() {
  if [ -n "${scratch:-}" ] && [ -d "$scratch" ]; then
    rm -rf -- "$scratch"
  fi
}
trap cleanup EXIT
export BP3_DB="$scratch/bp3.sqlite"

echo "== 1. Verify craft.familiar-mental-models in bp3 config =="
(cd "$repo" && ./bin/bp3 config) | jq -e '
  .context.craft_rules >= 8
  and (.context.craft_rule_ids | index("craft.familiar-mental-models") != null)
'
jq -e '
  .chapters.craft.rules[]
  | select(.id == "craft.familiar-mental-models"
           and .scope == "design"
           and .severity == "minor"
           and .enforcement == "design")
' "$repo/context.json"

echo "== 2. Verify bp3 pass render injects craft.familiar-mental-models =="
desks_dir="$scratch/desks"
mkdir -p "$desks_dir"
pass_json="$(cd "$repo" && BP3_DESKS_DIR="$desks_dir" ./bin/bp3 pass render quest --stage entry --intent "Add periodic alert monitor")"
spirit_brief="$(printf '%s\n' "$pass_json" | jq -r '.passes[] | select(.id == "codebase-spirit") | .brief_path')"
simplifier_brief="$(printf '%s\n' "$pass_json" | jq -r '.passes[] | select(.id == "simplifier") | .brief_path')"
grep -qF '[craft.familiar-mental-models]' "$spirit_brief"
grep -qF '[craft.familiar-mental-models]' "$simplifier_brief"
echo "rendered in codebase-spirit + simplifier briefs: ok"

echo "== 3. Preview isolated global core skills install (reaches host repos like predictor) =="
global_home="$scratch/home"
mkdir -p "$global_home"
(cd "$repo" && BP3_GLOBAL_HOME="$global_home" ./bin/bp3 skills install --global) >/dev/null
nm="$global_home/.gemini/config/skills/naming/SKILL.md"
qf="$global_home/.gemini/config/skills/quest/SKILL.md"
ri="$global_home/.gemini/config/skills/red-ink/SKILL.md"
grep -qF '## Architectural mental models (reuse before coining)' "$nm"
grep -qF 'looper' "$nm"
grep -qF 'tick()' "$nm"
grep -qF 'controller' "$nm"
grep -qF 'control plane' "$nm"
grep -qF 'Pending -> Firing -> Resolved' "$nm"
grep -qF 'using-bp3' "$nm"
grep -qF 'architectural mental models' "$qf"
grep -qF 'architectural mental models' "$ri"
echo "global core skills verified: ok"

echo "== 4. Refusal / negative checks: legacy escape hatch gone & line caps intact =="
if grep -qF 'ordinary code identifiers with no bp3 meaning' "$nm"; then
  echo "FAIL: legacy ad-hoc escape hatch survived" >&2
  exit 1
fi
quest_lines="$(wc -l < "$repo/skills/quest/SKILL.md" | tr -d ' ')"
red_ink_lines="$(wc -l < "$repo/skills/red-ink/SKILL.md" | tr -d ' ')"
test "$quest_lines" -le 180
test "$red_ink_lines" -le 200
echo "escape hatch deleted; quest=${quest_lines}L (<=180), red-ink=${red_ink_lines}L (<=200)"

echo "demo: ok"
