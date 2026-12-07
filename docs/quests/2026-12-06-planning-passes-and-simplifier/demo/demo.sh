#!/usr/bin/env bash
# Runnable demo for 2026-12-06-planning-passes-and-simplifier (runs in an isolated mktemp scratch repo).
set -euo pipefail
root=$(cd "$(dirname "$0")/../../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export BP3_DB="$work/bp3.sqlite"
export BP3_DESKS_DIR="$work/desks"

mkdir -p "$work/repo/bin" "$work/repo/docs/quests/demo-q" "$work/repo/docs/passes"
cp "$root/bin/bp3" "$work/repo/bin/bp3"
cp "$root/_build/default/src/quest/main.exe" "$work/bp3-bin"
cd "$work/repo"
git init -q -b master
git config user.email demo@bp3.local
git config user.name Demo
echo base > a.txt
git add a.txt bin/bp3 && git commit -qm base

bp() { BP3_Q_BIN="$work/bp3-bin" ./bin/bp3 "$@"; }

echo "=== 1. Default planning passes (zero backpack.json config) ==="
bp pass list --format table

echo ""
echo "=== 2. Render Entry Pass cold briefs (3 sibling files + 3-line prompt_stubs) ==="
entry_out=$(bp pass render quest --stage entry --intent "Add SQLite cache")
echo "$entry_out" | jq '{ok, skill, stage, passes: [.passes[] | {id, model, skipped, digest_len: (.brief_digest | length)}]}'
simp_path=$(echo "$entry_out" | jq -r '.passes[2].brief_path')
echo "--- Simplifier brief excerpt ---"
grep -E 'simplifier\.(cut|collapse|simplify|delete)|0 cuts found' "$simp_path"

echo ""
echo "=== 3. Explicit backpack.json (planning.passes custom lens + execution.{gate,graders}) ==="
printf 'Audit tail-risk exposure and kill-switch invariants.\n' > docs/passes/quant-risk.md
cat > backpack.json <<'JSON'
{
  "version": 1,
  "repo": "demo-repo",
  "lifecycle": "alpha",
  "planning": {
    "passes": {
      "entry": [
        { "id": "codebase-spirit", "model": "flash" },
        { "id": "simplifier", "model": "flash" },
        { "id": "quant-risk", "model": "pro", "prompt_file": "docs/passes/quant-risk.md" }
      ],
      "exit": [
        { "id": "red-chair", "model": "flash" },
        { "id": "simplifier", "model": "flash" }
      ]
    }
  },
  "execution": { "gate": "echo demo-gate" }
}
JSON
bp pass list --format table
bp config | jq '{ok, planning: .repo_config.planning.passes.entry | map(.id), execution_gate: .repo_config.execution.gate}'

echo ""
echo "=== 4. red-ink Entry auto-skips populated preflight_research + simplifier.* (--force overrides) ==="
cat > docs/quests/demo-q/quest.json <<'JSON'
{
  "version": 1, "quest": "demo-q", "status": "proposed", "title": "Demo", "tldr": "Demo", "bump": "minor",
  "chapters": {
    "shape": { "problem": "p", "goal": "g", "preflight_research": { "mode": "full", "summary": "done", "files_read": ["a.txt"] } },
    "red_chair": { "findings": [{ "id": "rc-1", "rule_id": "simplifier.cut", "severity": "major", "claim": "cut" }] },
    "nodes": []
  }
}
JSON
bp pass render red-ink --stage entry --quest demo-q | jq '[.passes[] | {id, skipped, skip_reason}]'
bp pass render red-ink --stage entry --quest demo-q --force | jq '[.passes[] | {id, skipped}]'

echo ""
echo "=== 5. Refusal path: legacy 'grade' key in backpack.json gets crisp E_INVALID_CONFIG migration hint ==="
printf '{"version":1,"repo":"demo-repo","lifecycle":"alpha","grade":{"gate":"make check"}}\n' > backpack.json
set +e
bad=$(bp config 2>&1)
rc=$?
set -e
echo "exit=$rc"
echo "$bad" | jq '{ok, code: .error.code, detail: .error.facts.detail}'
[ "$rc" -eq 1 ]
echo "$bad" | jq -e '.ok == false and .error.code == "E_INVALID_CONFIG" and (.error.facts.detail | contains("execution"))' >/dev/null

echo ""
echo "=== 6. Refusal path: --quest + --map together refused E_USAGE ==="
printf '{"version":1,"repo":"demo-repo","lifecycle":"alpha"}\n' > backpack.json
set +e
bad2=$(bp pass render quest --stage exit --quest demo-q --map demo-m 2>&1)
rc2=$?
set -e
echo "exit=$rc2"
echo "$bad2" | jq '{ok, code: .error.code}'
[ "$rc2" -ne 0 ]
echo "$bad2" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null

echo ""
echo "demo: OK"
