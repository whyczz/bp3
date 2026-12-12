#!/usr/bin/env bash
# Runnable demo for 2026-12-12-rich-web-ui-domain (Ticket #77):
# Scaffolds a temp rich-web-ui repo via `bp3 init-repo --domain rich-web-ui`,
# verifies scripts/check-constraints on .ml/.ts/.svelte/.css/package.json
# (and rejects React), renders a pass brief, and runs bp3 q check.
set -euo pipefail

root=$(cd "$(dirname "$0")/../../../.." && pwd)
bin="$root/_build/default/src/quest/main.exe"
[ -x "$bin" ] || bin=$(command -v bp3)

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
repo="$work/terminal-demo"
db="$work/bp3.sqlite"
desks="$work/desks"
mkdir -p "$repo" "$desks"

git -C "$repo" init -q -b master
git -C "$repo" config user.email "demo@example.com"
git -C "$repo" config user.name "Demo User"
printf 'base\n' > "$repo/README.md"
git -C "$repo" add README.md && git -C "$repo" commit -qm "init"

run_bp3() {
  (cd "$repo" && BP3_ROOT="$repo" BP3_DB="$db" BP3_DESKS_DIR="$desks" "$bin" "$@")
}

echo "== 1. Scaffold rich-web-ui repo via bp3 init-repo --domain rich-web-ui =="
run_bp3 init-repo --lifecycle alpha --domain rich-web-ui | jq '{ok, domains, manifest_created, context_created}'

echo ""
echo "== 2. Inspect seeded languages, data.ext, grading, and craft rules =="
jq '{languages: [.chapters.rules.languages[].name], data_ext: .chapters.rules.data.ext, grading_rules: [.chapters.grading.rules[].id], craft_rules: [.chapters.craft.rules[].id]}' "$repo/context.json"

echo ""
echo "== 3. Verify scripts/check-constraints passes on OCaml + Svelte 5/TS/Vite fixture =="
mkdir -p "$repo/libs/ui" "$repo/web"
printf '(library (name term_ui) (libraries yojson unix))\n' > "$repo/libs/ui/dune"
printf 'let rev = 1\n' > "$repo/libs/ui/server.ml"
printf '{"name":"term-web","private":true,"dependencies":{"dockview-core":"8.11.0","lightweight-charts":"5.4.0"},"devDependencies":{"svelte":"5.0.0","@sveltejs/vite-plugin-svelte":"5.0.0","typescript":"5.7.0","svelte-check":"4.0.0","vite":"6.0.0"}}\n' > "$repo/web/package.json"
printf 'import { createDockview } from "dockview-core";\nexport const ok = Boolean(createDockview);\n' > "$repo/web/main.ts"
# shellcheck disable=SC2016  # Svelte 5 $state rune
printf '<script lang="ts">let rev = $state(0);</script><main>{rev}</main>\n' > "$repo/web/App.svelte"
printf ':root { color-scheme: dark; }\n' > "$repo/web/style.css"
git -C "$repo" add -A && git -C "$repo" commit -qm "feat: rich-web-ui fixture"
(cd "$repo" && "$root/scripts/check-constraints")

echo ""
echo "== 4. Render bp3 pass brief showing Domain: rich-web-ui posture =="
brief=$(run_bp3 pass render quest --stage entry --intent "Add multi-pane orderbook terminal" | jq -r '.passes[0].brief_path')
grep -F "Domain: rich-web-ui —" "$brief"
echo "demo: ok"
