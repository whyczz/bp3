#!/usr/bin/env bash
set -euo pipefail

# Runnable end-to-end demo of composable domains (llm-tool + web-automation).
root=$(git rev-parse --show-toplevel)
bp3="$root/bin/bp3"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export BP3_DB="$work/bp3.sqlite"

mkdir -p "$work/hands-demo"
cd "$work/hands-demo"
git init -q -b master
git config user.email demo@local
git config user.name demo
echo demo > README.md
git add README.md
git commit -qm init

echo "=== 1. bp3 init-repo --lifecycle alpha --domain llm-tool --domain web-automation ==="
"$bp3" init-repo --lifecycle alpha --domain llm-tool --domain web-automation | jq .

echo "=== 2. Generated backpack.json ==="
cat backpack.json

echo "=== 3. Seeded context.json invariants ==="
jq -r '.chapters.terms.invariants[].id' context.json

echo "=== 4. bp3 pass render (both Domain posture lines) ==="
brief=$("$bp3" pass render quest --stage entry --intent "Add discord provider" | jq -r '.passes[0].brief_path')
grep '^Domain:' "$brief"

echo "=== 5. bp3 tool list (multi-domain repo discovered) ==="
"$bp3" tool list --format json | jq '.tools[] | {name, domains}'
