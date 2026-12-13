#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
export BP3_HARNESS=muse-code BP3_MODEL=test-model
export BP3_DB="${BP3_DB:-$work/bp3.sqlite}"

# single-cli install.1: dead bp3-shim is removed and self stub carries zero bp3-q references
[ ! -e "$root/scripts/bp3-shim" ] || fail "scripts/bp3-shim still exists"
[ "$(grep -c 'bp3-q' "$root/bin/bp3")" -eq 0 ] || fail "bin/bp3 still references bp3-q"

# simulate a release artifact from the built binary
version=$(sed -n 's/.*bp3_version = "\(.*\)".*/\1/p' "$root/src/quest/gitx.ml" | head -1)
os=$(uname -s | tr '[:upper:]' '[:lower:]'); arch=$(uname -m)
mkdir -p "$work/dist"
art="$work/dist/bp3-v$version-$os-$arch"
cp "$root/_build/default/src/quest/main.exe" "$art"
(cd "$work/dist" && shasum -a 256 "$(basename "$art")" > "$(basename "$art").sha256")

# pre-plant a legacy bp3-q binary + bash bp3 wrapper to verify upgrade cleanup
mkdir -p "$work/agy" "$work/home" "$work/prefix/bin"
printf '#!/usr/bin/env bash\necho 0.13.0\n' > "$work/prefix/bin/bp3-q"
printf '#!/usr/bin/env bash\nexit 2\n' > "$work/prefix/bin/bp3"
chmod +x "$work/prefix/bin/bp3-q" "$work/prefix/bin/bp3"
printf '{"keepMe":true}\n' > "$work/agy/settings.json"
out=$(PREFIX="$work/prefix" BP3_GLOBAL_HOME="$work/home" BP3_AGY_SETTINGS="$work/agy/settings.json" "$root/scripts/install-bp3.sh" "$art")
echo "$out" | grep -q "installed bp3 $version" || fail "install print: $out"
echo "$out" | grep -q "(was: 0.13.0)" || fail "install upgrade old: $out"
echo "$out" | grep -q "installed global bp3 skills + hooks" || fail "install global print: $out"
[ -x "$work/prefix/bin/bp3" ] || fail "bp3 not installed"
[ ! -e "$work/prefix/bin/bp3-q" ] || fail "stale bp3-q was not removed"
if head -c 2 "$work/prefix/bin/bp3" | grep -q '^#!'; then fail "installed bp3 is a script, expected compiled binary"; fi
[ -x "$work/prefix/share/bp3/scripts/agy-statusline" ] || fail "agy-statusline not installed"
[ -f "$work/home/.gemini/config/skills/warden/SKILL.md" ] || fail "global agy warden skill not installed"
[ -f "$work/home/.claude/skills/warden/SKILL.md" ] || fail "global claude warden skill not installed"
[ -f "$work/home/.pi/agent/skills/warden/SKILL.md" ] || fail "global pi warden skill not installed"
[ -f "$work/home/.claude/settings.json" ] && [ -f "$work/home/.gemini/config/hooks.json" ] || fail "global hooks not installed"
jq -e --arg cmd "$work/prefix/share/bp3/scripts/agy-statusline" \
  '.keepMe == true and .statusLine.type == "command" and .statusLine.command == $cmd and .statusLine.enabled == true and .statusLine.stack_with_default == true' \
  "$work/agy/settings.json" >/dev/null || fail "agy statusLine settings: $(cat "$work/agy/settings.json")"
out=$(PREFIX="$work/prefix" BP3_GLOBAL_HOME="$work/home" BP3_AGY_SETTINGS="$work/agy/settings.json" "$root/scripts/install-bp3.sh" "$art")
echo "$out" | grep -q "(was: $version)" || fail "reinstall old->new: $out"
# global.1: BP3_SKIP_GLOBAL_SKILLS=1 skips global skill/hook install cleanly
mkdir -p "$work/home-skip"
PREFIX="$work/prefix" BP3_GLOBAL_HOME="$work/home-skip" BP3_SKIP_GLOBAL_SKILLS=1 BP3_AGY_SETTINGS="$work/agy/settings.json" "$root/scripts/install-bp3.sh" "$art" >/dev/null
[ ! -e "$work/home-skip/.gemini" ] && [ ! -e "$work/home-skip/.claude" ] || fail "BP3_SKIP_GLOBAL_SKILLS=1 still wrote global dirs"

# dogfood: full quest loop in a scratch repo on the single installed bp3 binary only
mkdir -p "$work/esc3" && cd "$work/esc3"
git init -q -b master; git config user.email t@t.t; git config user.name t
echo base > a.txt; git add .; git commit -qm base
export PATH="$work/prefix/bin:$PATH"
ver=$(bp3 --version) || fail "bp3 --version: $ver"
[ "$ver" = "$version" ] || fail "bp3 --version mismatch: $ver != $version"
# core.1: init-repo requires explicit --lifecycle when creating backpack.json (zero defaults)
rc=0; no_lc_out=$(bp3 init-repo 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "init-repo without --lifecycle expected rc=2, got $rc: $no_lc_out"
echo "$no_lc_out" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null || fail "no-lifecycle code: $no_lc_out"
[ ! -e backpack.json ] || fail "init-repo created backpack.json despite missing --lifecycle"
out=$(bp3 init-repo --lifecycle alpha --lifecycle-note "dogfood alpha") || fail "init-repo: $out"
echo "$out" | jq -e '.ok == true and .manifest == "backpack.json" and .manifest_created == true and .lifecycle == "alpha"' >/dev/null || fail "init-repo verdict: $out"
[ -f backpack.json ] || fail "backpack.json not scaffolded"
jq -e '.version == 1 and .repo == "esc3" and .lifecycle == "alpha" and .lifecycle_note == "dogfood alpha"' backpack.json >/dev/null || fail "backpack.json contents: $(cat backpack.json)"
[ -f plans/default.yaml ] && [ -f plans/direct.yaml ] || fail "plans not scaffolded"
# manifest.1 + core.1: second init-repo (without --lifecycle) preserves valid backpack.json byte-for-byte
printf '{"version":1,"repo":"esc3","lifecycle":"beta","warden":{"grade_wall_s":600}}\n' > backpack.json
cp backpack.json "$work/backpack.want"
out2=$(bp3 init-repo) || fail "init-repo 2nd run: $out2"
echo "$out2" | jq -e '.ok == true and .manifest_created == false and .lifecycle == "beta"' >/dev/null || fail "init-repo 2nd verdict: $out2"
cmp -s backpack.json "$work/backpack.want" || fail "init-repo modified backpack.json"
# malformed existing backpack.json (including missing lifecycle) refuses E_INVALID_CONFIG before touching plans/
printf '{"version":1,"repo":"esc3"}\n' > backpack.json
if bad_out=$(bp3 init-repo 2>&1); then fail "init-repo accepted backpack.json missing lifecycle"; fi
echo "$bad_out" | jq -e '.ok == false and .error.code == "E_INVALID_CONFIG"' >/dev/null || fail "missing lifecycle manifest code: $bad_out"
printf '{"version":99,"repo":"esc3","lifecycle":"alpha"}\n' > backpack.json
if bad_out=$(bp3 init-repo 2>&1); then fail "init-repo accepted malformed backpack.json"; fi
echo "$bad_out" | jq -e '.ok == false and .error.code == "E_INVALID_CONFIG"' >/dev/null || fail "bad manifest code: $bad_out"
cp "$work/backpack.want" backpack.json
# init.1: a new host repo gets this repo's plans, byte for byte (max_cycles 10)
for p in default direct; do
  cmp -s "plans/$p.yaml" "$root/plans/$p.yaml" || fail "scaffolded plans/$p.yaml differs from bp3's: $(cat "plans/$p.yaml")"
done
out=$(bp3 q c dogfood) || fail "esc3 quest create: $out"
out=$(bp3 q dogfood c node-1) || fail "esc3 node create: $out"
echo change >> a.txt; git add .; git commit -qm change
out=$(bp3 q dogfood u node-1 handoff --commit HEAD --reason "esc3 dogfood") || fail "esc3 handoff: $out"
echo "$out" | grep -q '"state":"handed_off"' || fail "esc3 handed_off: $out"
out=$(bp3 q r dogfood) || fail "esc3 read: $out"
[ -z "$(git -C "$root" for-each-ref refs/heads/bp3/quest/dogfood)" ] || fail "dogfood quest leaked into home repo refs"
# single-cli: bp3 skills check runs via executable-relative share/bp3 with zero bp3-q
chk_out=$(BP3_GLOBAL_HOME="$work/home" bp3 skills check) || fail "bp3 skills check: $chk_out"
echo "$chk_out" | jq -e '.ok == true and .skills_checked > 0' >/dev/null || fail "bp3 skills check json: $chk_out"

# init-repo refuses differing plans
echo "quest_type: mine" > plans/default.yaml
if out=$(bp3 init-repo 2>&1); then fail "init-repo clobbered differing plan"; fi
echo "$out" | grep -q "E_EXISTS" || fail "init-repo refusal: $out"

# llm-tool domain: init-repo --domain llm-tool refuses E_EXISTS on conflicting existing backpack.json (esc3 has domains=[])
cp "$root/plans/default.yaml" plans/default.yaml
if conf_out=$(bp3 init-repo --domain llm-tool 2>&1); then fail "init-repo --domain llm-tool accepted conflicting backpack.json"; fi
echo "$conf_out" | jq -e '.ok == false and .error.code == "E_EXISTS" and .error.facts.existing_domains == [] and .error.facts.requested_domains == ["llm-tool"]' >/dev/null || fail "conflicting domain code: $conf_out"
[ ! -e context.json ] || fail "conflicting init-repo --domain created context.json"

# llm-tool domain: fresh repo scaffolds backpack.json (domain=llm-tool) + valid context.json passing check-concepts & check-constraints
mkdir -p "$work/llm-tool-repo" && cd "$work/llm-tool-repo"
git init -q -b master; git config user.email t@t.t; git config user.name t
echo base > a.txt; git add .; git commit -qm base
rc=0; bad_dom=$(bp3 init-repo --lifecycle alpha --domain bogus 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "unknown --domain expected rc=2, got $rc: $bad_dom"
echo "$bad_dom" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null || fail "unknown --domain code: $bad_dom"
rc=0; dup_dom=$(bp3 init-repo --lifecycle alpha --domain llm-tool --domain llm-tool 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "dup --domain expected rc=2, got $rc: $dup_dom"
echo "$dup_dom" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null || fail "dup --domain code: $dup_dom"
lt_out=$(bp3 init-repo --lifecycle alpha --domain llm-tool) || fail "init-repo --domain llm-tool: $lt_out"
echo "$lt_out" | jq -e '.ok == true and .manifest_created == true and .lifecycle == "alpha" and .domains == ["llm-tool"] and .context_created == true' >/dev/null || fail "init-repo --domain verdict: $lt_out"
jq -e '.domain == "llm-tool" and .repo == "llm-tool-repo"' backpack.json >/dev/null || fail "llm-tool backpack.json: $(cat backpack.json)"
jq -e '.version == 1 and .repo == "llm-tool-repo" and (has("lifecycle") | not) and .chapters.claims == null' context.json >/dev/null || fail "llm-tool context.json: $(cat context.json)"
git add backpack.json context.json plans && git commit -qm "scaffold llm-tool"
"$root/scripts/check-concepts" --root "$work/llm-tool-repo" >/dev/null || fail "check-concepts failed on scaffolded llm-tool context.json"
(cd "$work/llm-tool-repo" && "$root/scripts/check-constraints" >/dev/null) || fail "check-constraints failed on scaffolded llm-tool repo"
# re-running preserves an edited context.json byte-for-byte
jq '.summary = "Custom edited summary"' context.json > "$work/ctx.edited"
cp "$work/ctx.edited" context.json
lt_out2=$(bp3 init-repo --domain llm-tool) || fail "init-repo --domain 2nd run: $lt_out2"
echo "$lt_out2" | jq -e '.ok == true and .manifest_created == false and .domains == ["llm-tool"] and .context_created == false' >/dev/null || fail "init-repo --domain 2nd verdict: $lt_out2"
cmp -s context.json "$work/ctx.edited" || fail "init-repo --domain clobbered edited context.json"

# composable domains: repeatable --domain llm-tool --domain web-automation writes domains[] + merged valid context.json
mkdir -p "$work/hands-repo" && cd "$work/hands-repo"
git init -q -b master; git config user.email t@t.t; git config user.name t
echo base > a.txt; git add .; git commit -qm base
wa_out=$(bp3 init-repo --lifecycle alpha --domain web-automation --domain llm-tool) || fail "init-repo multi-domain: $wa_out"
echo "$wa_out" | jq -e '.ok == true and .manifest_created == true and .domains == ["llm-tool","web-automation"] and .context_created == true' >/dev/null || fail "init-repo multi-domain verdict: $wa_out"
jq -e '.domains == ["llm-tool","web-automation"] and .repo == "hands-repo"' backpack.json >/dev/null || fail "multi-domain backpack.json: $(cat backpack.json)"
jq -e '([.chapters.terms.invariants[].id] | index("stdout-http-json") != null and index("least-privilege-profiles") != null)' context.json >/dev/null || fail "merged invariants missing: $(cat context.json)"
git add backpack.json context.json plans && git commit -qm "scaffold multi-domain"
"$root/scripts/check-concepts" --root "$work/hands-repo" >/dev/null || fail "check-concepts failed on multi-domain context.json"
(cd "$work/hands-repo" && "$root/scripts/check-constraints" >/dev/null) || fail "check-constraints failed on multi-domain repo"

# rich-web-ui domain: init-repo seeds ocaml+node (Svelte 5/TS/Vite) + .css/.html context.json passing check-constraints on real files
mkdir -p "$work/term-repo" && cd "$work/term-repo"
git init -q -b master; git config user.email t@t.t; git config user.name t
echo base > a.txt; git add .; git commit -qm base
ui_out=$(bp3 init-repo --lifecycle alpha --domain rich-web-ui) || fail "init-repo rich-web-ui: $ui_out"
echo "$ui_out" | jq -e '.ok == true and .manifest_created == true and .domains == ["rich-web-ui"] and .context_created == true' >/dev/null || fail "init-repo rich-web-ui verdict: $ui_out"
jq -e '.domain == "rich-web-ui" and .repo == "term-repo"' backpack.json >/dev/null || fail "rich-web-ui backpack.json: $(cat backpack.json)"
jq -e '([.chapters.rules.languages[].name] == ["bash","ocaml","node"]) and ([.chapters.terms.invariants[].id] | length == 6 and index("zero-runtime-node-or-cdn") != null and index("csrf-csp-no-unsafe-dom") != null and index("mobile-first-responsive") != null) and ([.chapters.grading.rules[].id] | length == 3 and index("mobile-first-responsive-gate") != null) and ([.chapters.craft.rules[].id] | length == 3)' context.json >/dev/null || fail "rich-web-ui context.json: $(cat context.json)"
mkdir -p libs/ui web
printf '(library (name term_ui) (libraries yojson unix))\n' > libs/ui/dune
printf 'let status = "ok"\n' > libs/ui/server.ml
printf '{"name":"term-web","private":true,"dependencies":{"dockview-core":"8.11.0","lightweight-charts":"5.4.0"},"devDependencies":{"svelte":"5.0.0","@sveltejs/vite-plugin-svelte":"5.0.0","typescript":"5.7.0","svelte-check":"4.0.0","vite":"6.0.0"}}\n' > web/package.json
printf 'import { createChart } from "lightweight-charts";\nimport { createDockview } from "dockview-core";\nexport const ready = Boolean(createChart && createDockview);\n' > web/main.ts
# shellcheck disable=SC2016  # Svelte 5 $state rune, not a shell variable
printf '<script lang="ts">let rev = $state(0);</script><main>{rev}</main>\n' > web/App.svelte
printf ':root { color-scheme: dark; }\n' > web/style.css
printf '<!doctype html><div id="app"></div>\n' > web/index.html
git add -A && git commit -qm "scaffold rich-web-ui fixture"
"$root/scripts/check-concepts" --root "$work/term-repo" >/dev/null || fail "check-concepts failed on rich-web-ui context.json"
(cd "$work/term-repo" && "$root/scripts/check-constraints" >/dev/null) || fail "check-constraints failed on rich-web-ui fixture"

# warden proposal 1: self-mode bin/bp3 invoked from another git repo targets cwd's repo, never $root
mkdir -p "$work/other-repo"
git -C "$work/other-repo" init -q -b master
git -C "$work/other-repo" config user.email t@t.t
git -C "$work/other-repo" config user.name t
mkdir -p "$work/other-repo/plans"
cp "$root/plans/default.yaml" "$work/other-repo/plans/default.yaml"
echo hi > "$work/other-repo/README.md"
git -C "$work/other-repo" add -A && git -C "$work/other-repo" commit -qm init
(cd "$work/other-repo" && env -u BP3_ROOT "$root/bin/bp3" q c iso-stub-check >/dev/null) || fail "bin/bp3 from other git repo failed"
(cd "$work/other-repo" && env -u BP3_ROOT "$root/bin/bp3" q r iso-stub-check) | jq -e '.ok == true and .quest == "iso-stub-check"' >/dev/null || fail "bin/bp3 did not store quest for cwd repo"
[ -z "$(git -C "$work/other-repo" for-each-ref refs/heads/bp3/)" ] || fail "bin/bp3 wrote hidden bp3/* refs in other-repo"
if (cd "$root" && env -u BP3_ROOT "$root/bin/bp3" q r iso-stub-check >/dev/null 2>&1); then fail "bin/bp3 leaked quest into home repo"; fi

echo "install tests: ok"
