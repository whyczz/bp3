#!/usr/bin/env bash
# Runnable sandbox demo for 2026-12-13-warden-vacuous-bounce-and-brief-receipt-gate (#94, #95).
# Uses an isolated temp directory, scratch HOME, and scratch BP3_DB; never mutates the repo or global DB.
set -euo pipefail

root=$(cd "$(dirname "$0")/../../../.." && pwd)
bp3_bin="$root/_build/default/src/quest/main.exe"
if [ ! -x "$bp3_bin" ]; then
  bp3_bin="$root/bin/bp3"
fi
[ -x "$bp3_bin" ] || { echo "FAIL: bp3 binary not found" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export HOME="$work/home"
export BP3_DB="$work/bp3.sqlite"
export BP3_GLOBAL_HOME="$work/home"
export BP3_DESKS_DIR="$work/desks"
mkdir -p "$work/home" "$work/desks"

repo="$work/demo-repo"
mkdir -p "$repo/plans" "$repo/docs/quests/2026-12-13-qdemo"
cp "$root"/plans/*.yaml "$repo/plans/"
git -C "$repo" init -q -b master
git -C "$repo" config user.email demo@bp3.local
git -C "$repo" config user.name demo
printf '{"version":1,"repo":"demo-repo","lifecycle":"alpha","execution":{"gate":"make check-full"}}\n' > "$repo/backpack.json"
cat > "$repo/context.json" <<'EOF'
{
  "version": 1,
  "repo": "demo-repo",
  "summary": "Host repo with bp3-copied grading chapter",
  "chapters": {
    "terms": {"terms": [{"name": "quest", "definition": "DAG"}]},
    "rules": {
      "languages": [{"name": "bash", "ext": [".sh"], "files": [], "shebang": [], "runs_in": [], "libs": []}],
      "data": {"ext": [".json"], "files": []},
      "surfaces": {"bp3_cli": ["bp3 q"], "skills": "md", "driven_harnesses": ["agy"], "forbidden_without_signoff": []},
      "signoffs": [{"date": "2026-12-13", "who": "owner", "owner_words": "ok", "signed": "stack"}]
    },
    "grading": {
      "title": "Grading host",
      "gate": {"command": "./scripts/receipt", "notes": "Run from desk alone (runs make check-full and scripts/red-first)."},
      "severity_policy": {
        "needs_fix_on": ["critical", "major"],
        "ship_with_followups_on": ["minor"],
        "deterministic_first": "scripts/red-first proves changed tests fail on parent code."
      },
      "rules": [{"id": "no-rm-rf-var", "severity": "critical", "scope": "code", "enforcement": "grader", "text": "Never rm -rf a var."}]
    }
  }
}
EOF
cat > "$repo/docs/quests/2026-12-13-qdemo/quest.json" <<'EOF'
{"version":1,"quest":"2026-12-13-qdemo","status":"proposed","date":"2026-12-13","title":"Demo","tldr":"Demo quest for #94 and #95.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","success_picture":["s"]},"scope":{"in":["i"],"out":["o"]},"nodes":[{"id":"node-fp","title":"FP","tldr":"Predictor CHECKED mutant receipt.","kind":"code","lane":"micro","intent":"i","output":"app.txt","acceptance":{"objective":"o","prove_by":["make check-full"],"done_when":"d"}},{"id":"node-tp","title":"TP","tldr":"Predictor FINDINGS vacuous defect.","kind":"code","lane":"micro","intent":"i","output":"app.txt","acceptance":{"objective":"o","prove_by":["make check-full"],"done_when":"d"}}]}}
EOF
git -C "$repo" add . && git -C "$repo" commit -qm "init"

(
  cd "$repo"
  "$bp3_bin" q c 2026-12-13-qdemo --file docs/quests/2026-12-13-qdemo/quest.json >/dev/null

  echo "== 1. Ticket #95: Host repo without scripts/ gates ./scripts/receipt & scripts/red-first =="
  echo "v1" > app.txt && git add app.txt && git commit -qm "feat: fp c1"
  sha_fp1=$(git rev-parse HEAD)
  "$bp3_bin" q 2026-12-13-qdemo n node-fp e handoff --commit "$sha_fp1" --reason "fp c1" >/dev/null

  for role in correctness craft red-chair; do
    brief=$("$bp3_bin" q 2026-12-13-qdemo n node-fp brief --role "$role" | jq -r '.brief')
    if grep -qF "scripts/receipt" <<< "$brief" || grep -qF "scripts/red-first" <<< "$brief"; then
      echo "FAIL: $role brief leaked missing script reference" >&2
      exit 1
    fi
  done
  b_host=$("$bp3_bin" q 2026-12-13-qdemo n node-fp brief --role correctness | jq -r '.brief')
  echo "-- 1a. Host without scripts/ renders backpack.json#execution.gate --"
  grep -F -C 1 -- "## Gate" <<< "$b_host"
  grep -qF -- "- Command: \`make check-full\`" <<< "$b_host"

  echo ""
  echo "== 2. Ticket #94: Findings-scoped vacuous_test_bounce classification =="
  "$bp3_bin" q 2026-12-13-qdemo n node-fp e grade --verdict needs_fix \
    --reason "$(printf 'VERDICT: needs_fix\nFINDINGS:\n1. [major] stale desk fingerprints\n2. [major] inventory cardinality assertion\nCHECKED: All five Parquet mutant families passed.')" >/dev/null
  echo "v2" >> app.txt && git add app.txt && git commit -qm "fix: fp c2"
  sha_fp2=$(git rev-parse HEAD)
  "$bp3_bin" q 2026-12-13-qdemo n node-fp e handoff --commit "$sha_fp2" --reason "fp c2" >/dev/null
  "$bp3_bin" q 2026-12-13-qdemo n node-fp e grade --verdict ship --reason "clean" >/dev/null

  echo "tp1" >> app.txt && git add app.txt && git commit -qm "feat: tp c1"
  sha_tp1=$(git rev-parse HEAD)
  "$bp3_bin" q 2026-12-13-qdemo n node-tp e handoff --commit "$sha_tp1" --reason "tp c1" >/dev/null
  "$bp3_bin" q 2026-12-13-qdemo n node-tp e grade --verdict needs_fix \
    --reason "$(printf 'VERDICT: needs_fix\nFINDINGS:\n1. [major] terminal-cli test stays green under mutant deletion\nCHECKED: build ok')" >/dev/null

  echo "-- 2a. Committing scripts/receipt + scripts/red-first restores them on correctness brief --"
  mkdir -p scripts
  printf '#!/usr/bin/env bash\necho ok\n' > scripts/receipt
  printf '#!/usr/bin/env bash\necho ok\n' > scripts/red-first
  git add scripts/receipt scripts/red-first && git commit -qm "chore: add scripts"
  sha_tp2=$(git rev-parse HEAD)
  "$bp3_bin" q 2026-12-13-qdemo n node-tp e handoff --commit "$sha_tp2" --allow-protected --reason "tp c2" >/dev/null
  b_scripts=$("$bp3_bin" q 2026-12-13-qdemo n node-tp brief --role correctness | jq -r '.brief')
  grep -F -C 1 -- "## Gate" <<< "$b_scripts"
  grep -qF -- "- Command: \`./scripts/receipt\`" <<< "$b_scripts"
  grep -qF -- "scripts/red-first" <<< "$b_scripts"
  "$bp3_bin" q 2026-12-13-qdemo n node-tp e grade --verdict ship --reason "clean" >/dev/null

  echo "-- 2b. bp3 warden ignores CHECKED mutant receipt (node-fp) and catches FINDINGS vacuous defect (node-tp) --"
  w_json=$("$bp3_bin" warden 2026-12-13-qdemo --no-sessions)
  echo "$w_json" | jq '[.findings[] | select(.rule == "vacuous_test_bounce") | {node, severity, observed, evidence_ref}]'
  jq -e 'all(.findings[]; (.rule != "vacuous_test_bounce") or (.node != "node-fp"))' <<< "$w_json" >/dev/null
  jq -e 'any(.findings[]; .rule == "vacuous_test_bounce" and .severity == "major" and .node == "node-tp" and .evidence_ref == "ledger:node-tp:c1")' <<< "$w_json" >/dev/null
)

echo ""
echo "demo: ok"
