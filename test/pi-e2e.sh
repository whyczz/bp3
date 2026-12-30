#!/usr/bin/env bash
# End-to-end Pi delivery verification: bp3 skills install --global --harness=pi
# delivers skills + extensions/bp3/ package cleanly into an isolated BP3_GLOBAL_HOME.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-pi-e2e.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

export BP3_DB="$work/bp3.sqlite"
export BP3_GLOBAL_HOME="$work/home"
export BP3_SELF_ROOT="$root"
export BP3_COMPLETIONS_DIR="$work/completions"
bp3_bin="${BP3_Q_BIN:-$root/_build/default/src/quest/main.exe}"
[ -x "$bp3_bin" ] || { echo "FAIL: build first: dune build src/quest/main.exe" >&2; exit 1; }

checks=0
assert() { "$@" || { printf 'FAIL: %s\n' "$*" >&2; exit 1; }; checks=$((checks + 1)); }

ext_dir="$BP3_GLOBAL_HOME/.pi/agent/extensions/bp3"
skills_dir="$BP3_GLOBAL_HOME/.pi/agent/skills"

# Plant pre-existing retired induct*-yolo global skills to verify auto-pruning.
for retired in induct-yolo induct-quest-yolo induct-map-yolo; do
  mkdir -p "$skills_dir/$retired"
  printf -- '---\nname: %s\ndescription: retired\n---\n<!-- GENERATED from skills/%s/SKILL.md by: bp3 skills install --harness=pi. Edit the source, then re-run. -->\nold\n' "$retired" "$retired" > "$skills_dir/$retired/SKILL.md"
done

# 1. Install global Pi skills + first-party Pi extension into isolated home.
assert "$bp3_bin" skills install --global --harness=pi >/dev/null

# 2. All 11 extension files are installed byte-identically and package.json wires all 3 entrypoints.
for f in package.json index.ts fsm.ts statusline.ts ask.ts hooks.ts subagent.ts tiers.ts goal.ts review.ts codemode.ts; do
  assert test -f "$ext_dir/$f"
  assert cmp -s "$root/extensions/bp3/$f" "$ext_dir/$f"
done
assert jq -e '.pi.extensions == ["./index.ts", "./subagent.ts", "./goal.ts"]' "$ext_dir/package.json" >/dev/null
assert jq -e '(.dependencies // null) == null and (.devDependencies // null) == null' "$ext_dir/package.json" >/dev/null

# 3. Core skills (including induct-human-in-loop) are installed, retired induct*-yolo pruned,
#    and core skills reference Pi native bp3_subagent / ask_question.
for sk in induct induct-quest induct-map induct-human-in-loop quest map red-ink; do
  assert test -f "$skills_dir/$sk/SKILL.md"
done
for retired in induct-yolo induct-quest-yolo induct-map-yolo; do
  assert test ! -e "$skills_dir/$retired"
done
for sk in induct-quest quest map red-ink; do
  assert grep -qF 'bp3_subagent' "$skills_dir/$sk/SKILL.md"
done
assert grep -qF 'ask_question' "$skills_dir/red-ink/SKILL.md"

# 4. Extension unit tests + deterministic installed-package import of all 3 entrypoints pass.
assert env BP3_PI_EXT_VERIFY_DIR="$ext_dir" bash "$root/test/pi-ext.sh" >/dev/null

# 5. When pi CLI is installed, verify it loads the installed extension directory with zero load errors.
if command -v pi >/dev/null 2>&1; then
  pi_out=$(pi --no-extensions --no-session -e "$ext_dir" --help 2>&1)
  assert test -n "$pi_out"
  if grep -qE 'Failed to load extension|SyntaxError|ReferenceError|ERR_MODULE_NOT_FOUND' <<< "$pi_out"; then
    printf 'FAIL: pi extension load error:\n%s\n' "$pi_out" >&2
    exit 1
  fi
  checks=$((checks + 1))
fi

printf 'pi-e2e tests: ok (%s assertions)\n' "$checks"
