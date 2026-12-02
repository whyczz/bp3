#!/usr/bin/env bash
set -euo pipefail

# Self-contained scratch-sandbox demo for 2026-12-02-lifecycle-and-concepts.
# Never mutates this repo's git state, SQLite DB, or global skills/completions.

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/../../../.." && pwd)
BP3="$REPO_ROOT/bin/bp3"
export BP3_Q_BIN="$REPO_ROOT/_build/default/src/quest/main.exe"
[ -x "$BP3_Q_BIN" ] || { echo "build first: make check" >&2; exit 1; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/bp3-lifecycle-demo.XXXXXX")
trap 'rm -rf -- "$WORK"' EXIT

export BP3_DB="$WORK/bp3.sqlite"
export BP3_DESKS_DIR="$WORK/desks"
export BP3_GLOBAL_HOME="$WORK/home"
export BP3_COMPLETIONS_DIR="$WORK/completions"

FX="$WORK/demo-repo"
mkdir -p "$FX"
git -C "$FX" init -q -b master
git -C "$FX" config user.email demo@example.com
git -C "$FX" config user.name demo
printf '# demo\n' > "$FX/README.md"
git -C "$FX" add README.md && git -C "$FX" commit -qm "chore: init demo repo"
git -C "$FX" tag -a v0.1.0 -m "v0.1.0"

step() { printf '\n=== %s ===\n' "$1"; }
run_fx() { (cd "$FX" && BP3_ROOT="$FX" BP3_TARGET="$FX" "$BP3" "$@"); }

step "1. Refusal: bp3 init-repo refuses when --lifecycle is omitted (zero silent defaults)"
if out=$(run_fx init-repo 2>&1); then
  echo "FAIL: init-repo succeeded without --lifecycle: $out" >&2
  exit 1
else
  rc=$?
  echo "$out"
  [ "$rc" -eq 2 ] || { echo "FAIL: expected exit 2, got $rc" >&2; exit 1; }
  jq -e '.ok == false and .error.code == "E_USAGE"' <<< "$out" >/dev/null
fi

step "2. Happy path: bp3 init-repo --lifecycle prod creates backpack.json + typed docs/concepts.json"
run_fx init-repo --lifecycle prod --lifecycle-note "Live users: strict compat + rollback" | jq .
cat "$FX/backpack.json"
mkdir -p "$FX/docs"
cat > "$FX/docs/concepts.json" <<'EOF'
{
  "version": 1,
  "repo": "demo-repo",
  "summary": "Demo repo showcasing backpack.json lifecycle and typed docs/concepts.json.",
  "terms": [
    {"name": "order", "definition": "Immutable customer order record."}
  ],
  "namespaces": [
    {"name": "orders", "path": "src/orders/", "owns": "Order state machine"}
  ],
  "invariants": [
    {"id": "prod-rollback", "rule": "Every prod schema change ships with a tested rollback."}
  ]
}
EOF
git -C "$FX" add backpack.json docs/concepts.json plans && git -C "$FX" commit -qm "chore: add backpack.json and docs/concepts.json"
run_fx config | jq '{lifecycle: .repo_config.lifecycle, lifecycle_note: .repo_config.lifecycle_note, concepts_repo: .concepts.repo, terms: (.concepts.terms | length)}'

step "3. Refusal & recovery: duplicate lifecycle key in docs/concepts.json -> E_INVALID_CONCEPTS"
cp "$FX/docs/concepts.json" "$WORK/concepts.good.json"
jq '. + {"lifecycle": "alpha"}' "$WORK/concepts.good.json" > "$FX/docs/concepts.json"
if out=$(run_fx config 2>&1); then
  echo "FAIL: duplicate lifecycle in docs/concepts.json was accepted" >&2
  exit 1
else
  echo "$out" | jq .
  jq -e '.ok == false and .error.code == "E_INVALID_CONCEPTS"' <<< "$out" >/dev/null
fi
mv "$WORK/concepts.good.json" "$FX/docs/concepts.json"

step "4. Refusal: prod quest without blast_radius -> E_INVALID_SPEC"
mkdir -p "$FX/docs/quests/prod-no-br"
cat > "$FX/docs/quests/prod-no-br/quest.json" <<'EOF'
{
  "version": 1,
  "quest": "prod-no-br",
  "title": "Prod quest missing blast_radius",
  "tldr": "Should fail in prod without blast_radius.",
  "bump": "minor",
  "nodes": [
    {"id": "n1", "title": "N1", "kind": "direct", "intent": "i", "output": "o", "acceptance": {"objective": "o", "prove_by": ["p"], "done_when": "d"}}
  ]
}
EOF
if out=$(run_fx q c --file docs/quests/prod-no-br/quest.json 2>&1); then
  echo "FAIL: prod quest without blast_radius was accepted" >&2
  exit 1
else
  echo "$out" | jq .
  jq -e '.ok == false and .error.code == "E_INVALID_SPEC"' <<< "$out" >/dev/null
fi
rm -rf "$FX/docs/quests/prod-no-br"

step "5. Happy path: alpha quest override inside prod repo skips blast_radius & stamps bound brief"
mkdir -p "$FX/docs/quests/alpha-rewrite"
cat > "$FX/docs/quests/alpha-rewrite/quest.json" <<'EOF'
{
  "version": 1,
  "quest": "alpha-rewrite",
  "title": "Experimental alpha rewrite",
  "tldr": "Free renames inside an alpha feature quest.",
  "bump": "major",
  "lifecycle": "alpha",
  "nodes": [
    {"id": "n1", "title": "N1", "kind": "code", "intent": "Ship experimental rewrite", "output": "work.txt", "acceptance": {"objective": "File exists", "prove_by": ["test -f work.txt"], "done_when": "work.txt committed"}}
  ]
}
EOF
cat > "$FX/docs/quests/alpha-rewrite/QUEST.md" <<'EOF'
---
status: proposed
home_repo: demo-repo
date: 2026-12-03
bump: major
lifecycle: alpha
---
# Experimental alpha rewrite
EOF
git -C "$FX" add docs/quests/alpha-rewrite && git -C "$FX" commit -qm "docs(quest): frame alpha-rewrite"
run_fx q c --file docs/quests/alpha-rewrite/quest.json | jq '{ok, quest, lifecycle, lifecycle_source}'

git -C "$FX" checkout -q -b quest/alpha-rewrite
printf 'alpha work\n' > "$FX/work.txt"
git -C "$FX" add work.txt && git -C "$FX" commit -qm "feat: experimental alpha rewrite"
SHA=$(git -C "$FX" rev-parse HEAD)
run_fx q alpha-rewrite n n1 e handoff --commit "$SHA" --reason "demo handoff" | jq '{ok, state, commit}'
run_fx q alpha-rewrite n n1 brief | jq -r .brief | grep -E '^(Lifecycle:|Repo gate|- CLAUDE)'
run_fx q alpha-rewrite n n1 e grade --verdict ship --reason "demo ship" | jq '{ok, state, fin}'

step "6. Release soft-clamp: declared major under alpha -> minor + W_PRE_PROD_MAJOR_CLAMPED; explicit --bump major overrides"
git -C "$FX" checkout -q master
run_fx release alpha-rewrite --dry-run --format table
run_fx release alpha-rewrite --dry-run | jq -e '.ok == true and .lifecycle == "alpha" and .lifecycle_source == "quest" and .declared_bump == "major" and .bump == "minor" and .tag == "v0.2.0" and any(.warnings[]; .code == "W_PRE_PROD_MAJOR_CLAMPED")' >/dev/null

echo ""
echo "--- Explicit override: --bump major ---"
run_fx release alpha-rewrite --bump major --dry-run | jq '{lifecycle, declared_bump, bump, tag, warnings: (.warnings // [])}'
run_fx release alpha-rewrite --bump major --dry-run | jq -e '.ok == true and .bump == "major" and .tag == "v1.0.0" and (has("warnings") | not)' >/dev/null

printf '\ndemo: all lifecycle, concepts.json, blast_radius, brief, and release-clamp checks passed!\n'
