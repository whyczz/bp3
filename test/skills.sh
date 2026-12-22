#!/bin/bash
# shellcheck disable=SC2016 # Literal JSON and Markdown in fixtures.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-skills-tests.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
export BP3_DB="${BP3_DB:-$work/bp3.sqlite}"
export BP3_COMPLETIONS_DIR="${BP3_COMPLETIONS_DIR:-$work/completions}"
export BP3_GLOBAL_HOME="$work/home"
export BP3_Q_BIN="${BP3_Q_BIN:-$repo/_build/default/src/quest/main.exe}"
[ -x "$BP3_Q_BIN" ] || { echo "build first: dune build src/quest/main.exe" >&2; exit 1; }
checks=0
assert() { "$@" || { printf 'FAIL: %s\n' "$*" >&2; exit 1; }; checks=$((checks + 1)); }
rejects() {
  if "$@" > "$work/out" 2> "$work/error"; then printf 'FAIL: expected rejection: %s\n' "$*" >&2; exit 1; fi
  checks=$((checks + 1))
}
# A fresh checkout must carry backpack.json, DEV_SKILLS-only local renders,
# zero local CORE_SKILLS/hooks, and DEV_SKILLS discovery exclusions.
assert test -f "$repo/backpack.json"
for id in add-bp3-skill add-yap-skill using-bp3; do
  assert jq -e --arg pattern "!**/.agents/skills/$id/SKILL.md" '.skills | index($pattern) != null' "$repo/.pi/settings.json"
  for d in .agents/skills .claude/skills .pi/skills; do
    assert test -f "$repo/$d/$id/SKILL.md"
  done
done
for core in induct induct-quest induct-map induct-human-in-loop pitch quest map icebox naming red-ink warden; do
  assert grep -qF 'backpack.json' "$repo/skills/$core/SKILL.md"
  for d in .agents/skills .claude/skills .pi/skills; do
    assert test ! -e "$repo/$d/$core"
  done
done
assert test ! -e "$repo/.agents/hooks.json"
assert test ! -e "$repo/.claude/hooks.json"
assert test ! -e "$repo/.muse/hooks.json"
assert test ! -e "$repo/.claude/settings.json"

mkdir -p "$work/project with spaces/bin" "$work/project with spaces/scripts"
root="$work/project with spaces"
cp "$repo/bin/bp3" "$root/bin/"
cp "$repo/scripts/check-skills" "$root/scripts/"
cp -R "$repo/skills" "$root/"
# A self repo by derivation (dogfood.3): tracked src/quest + bin/bp3.
# The fixture names its target explicitly (BP3_TARGET); mode still
# derives from the fixture repo itself, never from a flag.
mkdir -p "$root/src/quest"
touch "$root/src/quest/.keep"
git -C "$root" init -q -b main
git -C "$root" config user.email t@t.t
git -C "$root" config user.name t
git -C "$root" add bin/bp3 src/quest
export BP3_TARGET="$root"
source="$root/skills/add-yap-skill/SKILL.md"
cp "$source" "$work/good.md"

# The exact original nested-mapping regression: an unquoted colon+space.
awk '/^description:/ {$0="description: Add a portable, human-invoked skill to bp3-yap-skills through its gates: clarify, prior art, red chair, and trigger tests."} {print}' "$work/good.md" > "$source"
rejects "$root/scripts/check-skills"
rejects "$root/bin/bp3" skills install --harness=all
assert test ! -e "$root/.pi"
assert test ! -e "$root/.agents"
assert test ! -e "$root/.claude"
assert grep -Eq 'mapping|YAML' "$work/error"

# Quoted colon and block-scalar descriptions must pass real YAML parsing.
cp "$work/good.md" "$source"
"$root/scripts/check-skills" > /dev/null
assert test "$(yq --front-matter=extract '.description' "$source")" = 'Add a portable, human-invoked skill to bp3-yap-skills through its gates: clarify, prior art, red chair, and trigger tests.'
awk '/^description:/ {$0="description: |\n  A valid description: with a colon."} {print}' "$work/good.md" > "$source"
"$root/scripts/check-skills" > /dev/null

for description in 'description: [broken' 'description: {nested: mapping}' 'description: 42' 'description: ""'; do
  awk -v description="$description" '/^description:/ {$0=description} {print}' "$work/good.md" > "$source"
  rejects "$root/scripts/check-skills"
done
cp "$work/good.md" "$source"
awk '/^name:/ {$0="name: wrong"} {print}' "$work/good.md" > "$source"
rejects "$root/scripts/check-skills"
cp "$work/good.md" "$source"
rejects "$root/bin/bp3" skills install --harness=unknown
assert test ! -e "$root/.pi"
rejects "$root/bin/bp3" skills install --harness

mkdir -p "$root/.pi" "$work/home/.gemini/config/skills/yap-commit" "$work/home/.claude" "$work/home/.gemini/config"
printf '{"defaultModel":"keep","skills":["/extra","!**/ignored/**"]}\n' > "$root/.pi/settings.json"
# Plant a yap skill + custom user hooks in BP3_GLOBAL_HOME: bp3 must NEVER clobber them!
printf -- '---\nname: yap-commit\ndescription: yap user skill\n---\nyap body\n' > "$work/home/.gemini/config/skills/yap-commit/SKILL.md"
printf '{"version":"0.1.0"}\n' > "$work/home/.gemini/config/skills/yap-skills.lock.json"
printf '{"keepMe":true,"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"echo custom-claude-hook"}]}],"PreToolUse":[{"matcher":"Edit","hooks":[{"type":"command","command":"echo custom-edit"}]}]}}\n' > "$work/home/.claude/settings.json"
printf '{"my-custom-hook":{"Stop":[{"type":"command","command":"echo custom-agy-stop"}]}}\n' > "$work/home/.gemini/config/hooks.json"

"$root/bin/bp3" skills install --harness=all > /dev/null
"$root/scripts/check-skills" "$root/skills" "$root/.pi/skills" "$root/.agents/skills" "$root/.claude/skills" \
  "$work/home/.gemini/config/skills" "$work/home/.claude/skills" "$work/home/.pi/agent/skills" "$work/home/.codex/skills" "$work/home/.muse/skills" > /dev/null
# compat.1: fail-fast skills install auto-registers "project with spaces" -> "project-with-spaces"
assert jq -e '([.repos[].name] | index("project-with-spaces") != null)' <<< "$("$repo/bin/bp3" repo list)" >/dev/null
# yap skill & lockfile untouched
assert test -f "$work/home/.gemini/config/skills/yap-commit/SKILL.md"
assert test -f "$work/home/.gemini/config/skills/yap-skills.lock.json"

# Stale global renders: a generated copy whose skill left CORE_SKILLS is pruned;
# hand-written / yap skills (no GENERATED notice) are never touched.
mkdir -p "$work/home/.claude/skills/retired-skill" "$work/home/.claude/skills/hand-made"
printf -- '---\nname: retired-skill\n---\n<!-- GENERATED from skills/retired-skill/SKILL.md by: bp3 skills install --harness=claude. Edit the source, then re-run. -->\nold\n' > "$work/home/.claude/skills/retired-skill/SKILL.md"
printf -- '---\nname: hand-made\n---\nmine\n' > "$work/home/.claude/skills/hand-made/SKILL.md"
"$root/bin/bp3" skills install --harness=claude > "$work/prune.out"
assert test ! -e "$work/home/.claude/skills/retired-skill"
assert test -f "$work/home/.claude/skills/hand-made/SKILL.md"
assert grep -q 'pruned retired-skill' "$work/prune.out"
rm -rf "$work/home/.claude/skills/hand-made"

# Render freshness (followup.2, global.1): checks global CORE_SKILLS + self-local DEV_SKILLS.
"$root/bin/bp3" skills check > "$work/check-fresh.json"
assert jq -e '.ok == true and .skills_checked > 0' "$work/check-fresh.json"
# A drifted global pitch must be detected even in self mode.
pitch="$work/home/.pi/agent/skills/pitch/SKILL.md"
printf '\ndrift\n' >> "$pitch"
rejects "$root/bin/bp3" skills check
assert grep -qF 'pitch/SKILL.md' "$work/out"
# Retired Muse JS workflows in self repo are pruned on skills install.
mkdir -p "$root/.agents/workflows"
for wf in node-loop induct-grade induct-land induct-node bp3g-node; do
  printf '// legacy\n' > "$root/.agents/workflows/$wf.js"
done
"$root/bin/bp3" skills install --harness=all > "$work/prune-wf.out"
for wf in node-loop induct-grade induct-land induct-node bp3g-node; do
  assert test ! -e "$root/.agents/workflows/$wf.js"
  assert grep -q "pruned $wf" "$work/prune-wf.out"
done
assert test ! -e "$root/.agents/workflows"
# Drift in global CORE_SKILL or local DEV_SKILL refuses E_RENDER_STALE
printf '\n<!-- drifted skill body -->\n' >> "$work/home/.gemini/config/skills/quest/SKILL.md"
rejects "$root/bin/bp3" skills check
assert grep -q 'E_RENDER_STALE' "$work/out"
assert grep -q 'quest/SKILL.md' "$work/out"
assert grep -q 'skills/quest/SKILL.md' "$work/out"
"$root/bin/bp3" skills install --harness=all > /dev/null
rm -rf "$work/home/.claude/skills/warden"
rejects "$root/bin/bp3" skills check
assert grep -q 'E_RENDER_STALE' "$work/out"
assert grep -q 'warden/SKILL.md' "$work/out"
# A tagged global upgrade must accept the checkout's untagged DEV_SKILLS.
"$root/bin/bp3" skills install --harness=all > /dev/null
git -C "$root" add .pi/skills .claude/skills .agents/skills
mkdir -p "$work/share-rel"
printf '{"tag":"v0.3.1","version":"0.3.1"}\n' > "$work/share-rel/RELEASE"
BP3_SHARE_DIR="$work/share-rel" rejects "$root/bin/bp3" skills check
assert grep -q 'E_RENDER_STALE' "$work/out"
assert jq -e --arg home "$BP3_GLOBAL_HOME/" 'all(.error.facts.stale[]; .render | startswith($home))' "$work/out"
BP3_SHARE_DIR="$work/share-rel" "$root/bin/bp3" skills install --global --harness=all > /dev/null
BP3_SHARE_DIR="$work/share-rel" "$root/bin/bp3" skills check > "$work/check-upgrade.json"
assert jq -e --slurpfile before "$work/check-fresh.json" '.ok and .skills_checked == $before[0].skills_checked' "$work/check-upgrade.json"
dev=.pi/skills/using-bp3/SKILL.md
printf '\nchanged body\n' >> "$root/$dev"
BP3_SHARE_DIR="$work/share-rel" rejects "$root/bin/bp3" skills check
assert jq -e --arg dev "$dev" '.error.code=="E_RENDER_STALE" and [.error.facts.stale[].render]==[$dev]' "$work/out"
BP3_SHARE_DIR="$work/share-rel" "$root/bin/bp3" skills install --harness=all > /dev/null
assert git -C "$root" diff --exit-code -- .pi/skills .claude/skills .agents/skills
BP3_SHARE_DIR="$work/share-rel" "$root/bin/bp3" skills check > "$work/check-tagged.json"
assert jq -e '.ok == true and .skills_checked > 0' "$work/check-tagged.json"
"$root/bin/bp3" skills install --harness=all > /dev/null
"$root/bin/bp3" skills check > "$work/check-rerendered.json"
assert jq -e '.ok == true' "$work/check-rerendered.json"
# Self-mode .pi/settings.json carries DEV_SKILLS exclusions only (never CORE_SKILLS)
assert jq -e '.defaultModel == "keep" and .skills == ["/extra","!**/ignored/**","!**/.agents/skills/add-bp3-skill/SKILL.md","!**/.agents/skills/add-yap-skill/SKILL.md","!**/.agents/skills/using-bp3/SKILL.md"]' "$root/.pi/settings.json"
# CORE_SKILLS live globally; retired names render nowhere.
for d in .pi/agent/skills .gemini/config/skills .claude/skills .codex/skills .muse/skills; do
  assert test -f "$work/home/$d/induct/SKILL.md"
  assert test -f "$work/home/$d/induct-human-in-loop/SKILL.md"
  assert grep -qx 'name: pitch' "$work/home/$d/pitch/SKILL.md"
  for retired in traverse traverse-no-human bp3g bp3g-frame bp3g-no-human bp3g-landing-demo induct-inline induct-inline-yolo induct-yolo induct-quest-yolo induct-map-yolo; do
    assert test ! -e "$work/home/$d/$retired"
  done
done
# Self-mode repo-local dirs carry ONLY DEV_SKILLS (0 CORE_SKILLS).
for h in .pi .agents .claude; do
  assert test -f "$root/$h/skills/add-yap-skill/SKILL.md"
  assert test "$(yq --front-matter=extract '.description' "$root/$h/skills/add-yap-skill/SKILL.md")" = "$(yq --front-matter=extract '.description' "$source")"
  assert test ! -e "$root/$h/skills/quest"
  assert test ! -e "$root/$h/skills/induct"
done
# Pruning legacy induct-inline* and retired induct*-yolo global renders automatically on skills install
for s in induct-inline induct-inline-yolo induct-yolo induct-quest-yolo induct-map-yolo; do
  mkdir -p "$work/home/.claude/skills/$s"
  printf -- '---\nname: %s\n---\n<!-- GENERATED from skills/%s/SKILL.md by: bp3 skills install --harness=claude. Edit the source, then re-run. -->\nold\n' "$s" "$s" > "$work/home/.claude/skills/$s/SKILL.md"
done
"$root/bin/bp3" skills install --harness=claude > "$work/prune-inline.out"
for s in induct-inline induct-inline-yolo induct-yolo induct-quest-yolo induct-map-yolo; do
  assert test ! -e "$work/home/.claude/skills/$s"
  assert grep -q "pruned $s" "$work/prune-inline.out"
done
assert test ! -e "$root/.agents/workflows"

# Non-clobbering global hooks: custom user hooks in ~/.claude/settings.json & ~/.gemini/config/hooks.json survive!
assert test -f "$work/home/.claude/settings.json"
assert jq -e '.keepMe == true and (.hooks.SessionStart | length) == 2 and .hooks.SessionStart[0].hooks[0].command == "echo custom-claude-hook" and .hooks.SessionStart[1].hooks[0].command == "bp3 q hooks || true" and (.hooks.PreToolUse | length) == 2 and .hooks.PreToolUse[0].matcher == "Edit" and (.hooks | has("PostLLMCall") | not)' "$work/home/.claude/settings.json"
# Re-running skills install is idempotent (no duplicate bp3 q hooks entries!)
"$root/bin/bp3" skills install --harness=claude > /dev/null
assert jq -e '(.hooks.SessionStart | length) == 2 and .hooks.SessionStart[0].hooks[0].command == "echo custom-claude-hook" and .hooks.SessionStart[1].hooks[0].command == "bp3 q hooks || true"' "$work/home/.claude/settings.json"
assert test -f "$work/home/.gemini/config/hooks.json"
assert jq -e '."my-custom-hook".Stop[0].command == "echo custom-agy-stop" and .bp3.SessionStart[0].command == "bp3 q hooks || true" and .bp3.PreToolUse[0].matcher == "run_command|write_file|edit_file" and .bp3.PreToolUse[0].hooks[0].command == "bp3 q hooks || true" and .bp3.PostToolUse[0].matcher == "run_command|write_file|edit_file" and .bp3.PostToolUse[0].hooks[0].command == "bp3 q hooks || true" and .bp3.Stop[0].command == "bp3 q hooks || true"' "$work/home/.gemini/config/hooks.json"
assert test -f "$work/home/.muse/hooks.json"
assert jq -e '.hooks.SessionStart[0].hooks[0].command == "bp3 q hooks || true" and (.hooks | has("PostLLMCall"))' "$work/home/.muse/hooks.json"

cp "$root/.pi/settings.json" "$work/settings.before"
"$root/bin/bp3" skills install --harness=pi > /dev/null
assert cmp "$work/settings.before" "$root/.pi/settings.json"
# Stale retired & core bp3 skill exclusions in .pi/settings.json are pruned automatically
jq '.skills += ["!**/.agents/skills/induct-inline/SKILL.md","!**/.agents/skills/quest/SKILL.md","!**/.agents/skills/bp3g/SKILL.md"]' "$root/.pi/settings.json" > "$work/settings.stale"
mv "$work/settings.stale" "$root/.pi/settings.json"
"$root/bin/bp3" skills install --harness=pi > /dev/null
assert cmp "$work/settings.before" "$root/.pi/settings.json"

# Corrupt settings must fail BEFORE rewriting any installed files.
printf 'sentinel\n' > "$root/.pi/skills/using-bp3/SKILL.md"
for settings in '{broken' '{"skills":null}' '{"skills":[1]}'; do
  printf '%s\n' "$settings" > "$root/.pi/settings.json"
  rejects "$root/bin/bp3" skills install --harness=all
  assert grep -qx sentinel "$root/.pi/skills/using-bp3/SKILL.md"
done
# Non-Pi installations must leave project Pi settings alone.
printf '{broken' > "$root/.pi/settings.json"
"$root/bin/bp3" skills install --harness=codex > /dev/null
assert grep -qx '{broken' "$root/.pi/settings.json"

# global.1: bp3 skills prune-local removes generated bp3 copies & legacy hooks while preserving repo-owned skills & custom hooks
legacy_host="$work/legacy-host"
mkdir -p "$legacy_host/.agents/skills/quest" "$legacy_host/.agents/skills/new-strategy" "$legacy_host/.claude/skills/warden" "$legacy_host/.claude" "$legacy_host/.muse" "$legacy_host/.pi"
git -C "$legacy_host" init -q -b master
printf -- '---\nname: quest\ndescription: old\n---\n<!-- GENERATED from skills/quest/SKILL.md by: bp3 skills install --harness=agy. Edit the source, then re-run. -->\nold\n' > "$legacy_host/.agents/skills/quest/SKILL.md"
printf -- '---\nname: new-strategy\ndescription: repo owned\n---\nkeep me\n' > "$legacy_host/.agents/skills/new-strategy/SKILL.md"
printf -- '---\nname: warden\ndescription: old\n---\n<!-- GENERATED from skills/warden/SKILL.md by: bp3 skills install --harness=claude. Edit the source, then re-run. -->\nold\n' > "$legacy_host/.claude/skills/warden/SKILL.md"
printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"bp3 q hooks || true"}]}]}}\n' > "$legacy_host/.claude/hooks.json"
printf '{"keep":1,"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"echo keep-me"}]},{"hooks":[{"type":"command","command":"bp3 q hooks || true"}]}]}}\n' > "$legacy_host/.claude/settings.json"
printf '{"bp3":{"Stop":[{"type":"command","command":"bp3 q hooks || true"}]},"custom":{"Stop":[{"type":"command","command":"echo keep-agy"}]}}\n' > "$legacy_host/.agents/hooks.json"
printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"bp3 q hooks || true"}]}]}}\n' > "$legacy_host/.muse/hooks.json"
printf '{"skills":["/keep","!**/.agents/skills/quest/SKILL.md"]}\n' > "$legacy_host/.pi/settings.json"
prune_json=$(BP3_TARGET="$legacy_host" "$root/bin/bp3" skills prune-local)
assert jq -e '.ok == true and .mode == "host" and (.pruned_skills | length) == 2' <<< "$prune_json" >/dev/null
assert test ! -e "$legacy_host/.agents/skills/quest"
assert test ! -e "$legacy_host/.claude/skills/warden"
assert test -f "$legacy_host/.agents/skills/new-strategy/SKILL.md"
assert test ! -e "$legacy_host/.claude/hooks.json"
assert test ! -e "$legacy_host/.muse/hooks.json"
assert jq -e '.keep == 1 and (.hooks.SessionStart | length) == 1 and .hooks.SessionStart[0].hooks[0].command == "echo keep-me"' "$legacy_host/.claude/settings.json" >/dev/null
assert jq -e '(has("bp3") | not) and .custom.Stop[0].command == "echo keep-agy"' "$legacy_host/.agents/hooks.json" >/dev/null
assert jq -e '.skills == ["/keep"]' "$legacy_host/.pi/settings.json" >/dev/null

# Quest red-chair of the source: critical/major concerns settle or become follow-up nodes.
assert grep -q 'Red-chair the source itself' "$repo/skills/quest/SKILL.md"
assert grep -q 'appended as a \*\*follow-up node\*\*' "$repo/skills/quest/SKILL.md"
# Human touchpoints are irreducible: what a machine can do or observe is scripted.
assert grep -q 'Human touchpoints are irreducible' "$repo/skills/quest/SKILL.md"
assert grep -q 'one command the human starts' "$repo/skills/quest/SKILL.md"
# Icebox copy & delete: delete original docs/icebox/ entry right after copying to icebox.json.
assert grep -q 'delete the original entry from `docs/icebox/` right away' "$repo/skills/quest/SKILL.md"
# Retired log.json: live state lives in bp3.sqlite (ledger_events + scratchpad_entries).
assert grep -qF 'scratchpad_entries' "$repo/skills/quest/SKILL.md"
# Red-ink round 1 opener, per-slice 0-to-N 100%-confidence interview loop, before->after slice TL;DR, & closing plan slice.
assert grep -qF 'The 10k-ft TL;DR' "$repo/skills/red-ink/SKILL.md"
assert grep -qF 'numbered ASCII end-to-end flow diagram' "$repo/skills/red-ink/SKILL.md"
assert grep -qF 'Why it is built this way' "$repo/skills/red-ink/SKILL.md"
assert grep -qF 'PRFAQ-style Demo' "$repo/skills/red-ink/SKILL.md"
assert grep -qF 'Shape (10k-ft)' "$repo/skills/red-ink/SKILL.md"
assert grep -qF 'Plan (nodes)' "$repo/skills/red-ink/SKILL.md"
assert grep -qF '100% confidence gate (per slice)' "$repo/skills/red-ink/SKILL.md"
assert grep -qF 'Zero questions is valid' "$repo/skills/red-ink/SKILL.md"
assert grep -qF 'Slice-settled TL;DR (`before -> after`)' "$repo/skills/red-ink/SKILL.md"
assert grep -qF 'AskUserQuestion' "$repo/skills/red-ink/SKILL.md"
assert grep -q 'Risks is not a parking lot' "$repo/skills/quest/SKILL.md"
assert grep -q 'Red-chair the source itself' "$work/home/.gemini/config/skills/quest/SKILL.md"

# Cycle autonomy (node-6): needs_fix rides, blocked escalates at cycle cap.
assert grep -q 'cycle cap' "$repo/skills/induct-quest/SKILL.md"
assert grep -q 'scope change autonomously' "$repo/skills/induct-quest/SKILL.md"
assert grep -q 'human attestation comes only from actual human words' "$repo/skills/induct-quest/SKILL.md"
assert grep -q 'induct-human-in-loop' "$repo/skills/induct-quest/SKILL.md"

# test-pyramid tier.3: grade and land run the full gate. No line that
# grades, lands or hands off may name the inner loop (plain make check),
# and each conducting skill names make check-full.
# grep -h: the filter must see the line only, never its file name
# or the repo path.
gate_grep() { grep -hnE 'make check([^-]|$)' "$@" | grep -iE 'grade|land|handoff|gate' || true; }
gate_lines=$(gate_grep "$repo"/skills/*/SKILL.md)
[ -z "$gate_lines" ] || { echo "FAIL: a grade/land instruction names plain make check: $gate_lines" >&2; exit 1; }
checks=$((checks + 1))
# metric-followups skills.1: a plain line in a file whose name says
# "grade" passes; a line that grades with plain make check still fails.
# /dev/null makes it two files: grep names files only then, as it does
# over the real skill list, so without -h the plain line would fail.
mkdir -p "$work/gate-grade-land"
printf '// author cycles run make check\n' > "$work/gate-grade-land/grade-probe.txt"
assert test -z "$(gate_grep "$work/gate-grade-land/grade-probe.txt" /dev/null)"
printf '// grade with make check\n' >> "$work/gate-grade-land/grade-probe.txt"
assert test -n "$(gate_grep "$work/gate-grade-land/grade-probe.txt" /dev/null)"
for s in induct-quest induct-map using-bp3; do
  assert grep -q 'make check-full' "$repo/skills/$s/SKILL.md"
done

core_dirs=("$repo/skills" "$work/home/.claude/skills" "$work/home/.pi/agent/skills" "$work/home/.gemini/config/skills")
dev_dirs=("$repo/skills" "$repo/.claude/skills" "$repo/.pi/skills" "$repo/.agents/skills")

# constraints-context read.1 + jsonify-md-files skills.1: plans and grades read
# Repo Book context.json (chapters.rules + chapters.claims; legacy CONSTRAINTS.md / CONTEXT.md compat),
# in the sources and in every harness render.
for dir in "${core_dirs[@]}"; do
  q="$dir/quest/SKILL.md" r="$dir/red-ink/SKILL.md" i="$dir/induct-quest/SKILL.md"
  assert grep -q '^| 2 | Research the ground.*`context\.json`' "$q"
  assert grep -q '^| 7 | .*\*\*constraints pass\*\*.*`/teach` pitch and the owner.s words before approval' "$q"
  assert grep -q '^| 7 | .*\*\*common-sense pass\*\*.*older than 90 days' "$q"
  assert grep -q 'step 7.s two fixed passes: the \*\*constraints pass\*\*' "$r"
  assert grep -q 'is `needs_fix`, \*\*owner class\*\*: never' "$i"
  assert grep -q 'new dated \*\*owner-words row\*\* in its Sign-off log' "$i"
done
# CLAUDE.md and AGENTS.md stay identical and link Repo Book context.json.
assert cmp -s "$repo/CLAUDE.md" "$repo/AGENTS.md"
assert grep -q '\[context.json\](context.json)' "$repo/CLAUDE.md"

# metric-collectors read.1: conductors measure every grade, as evidence
# and never as a gate; the docs name the metrics door and its GENERATED
# file. In the sources and in every harness render.
for dir in "${core_dirs[@]}"; do
  ic="$dir/induct-quest/SKILL.md"
  assert grep -q '^  `bp3 q <quest> metrics scrape`. It finds the grader' "$ic"
  assert grep -q 'evidence, never a gate: a `mismatched` grade' "$ic"
  assert grep -q 'samples and' "$ic"
done
for dir in "${dev_dirs[@]}"; do
  ub="$dir/using-bp3/SKILL.md"
  assert grep -q 'Measure with `./bin/bp3 q <quest> metrics r`' "$ub"
  assert grep -q 'in `bp3.sqlite` `metrics`, GENERATED' "$ub"
  assert grep -q 'a finding to report, not a failed step' "$ub"
done
assert grep -q 'bp3\.sqlite' "$repo/CLAUDE.md"
assert grep -q 'Never parse or edit `bp3.sqlite` by hand' "$repo/CLAUDE.md"
assert grep -q '^\./bin/bp3 q <quest> metrics scrape|r' "$repo/CLAUDE.md"

# metric-followups skills.1: the skills describe the engine that exists.
# induct-quest names the scrape as its one non-edge write;
# using-bp3 lists real edges and doors only. Sources and every render.
for dir in "${core_dirs[@]}"; do
  ic="$dir/induct-quest/SKILL.md"
  assert grep -q '`bp3.sqlite` `metrics` samples and' "$ic"
  assert grep -q 'moves no edge;' "$ic"
  assert test -z "$(grep -n '`cancel`' "$dir"/*/SKILL.md || true)"
  assert test -z "$(grep -nE 'q (show|list)|q create |--engine|bp3-writer' "$ic" || true)"
  assert test -z "$(grep -nE 'induct-grade|node-loop|induct-node|induct-land|induct-inline' "$dir"/*/SKILL.md || true)"
done
for dir in "${dev_dirs[@]}"; do
  ub="$dir/using-bp3/SKILL.md"
  assert grep -q '`block` from any of the three' "$ub"
  assert grep -q '^   `--mechanical` `needs_fix` (an exact file, line and text fix,$' "$ub"
  assert test -z "$(grep -n '`cancel`' "$dir"/*/SKILL.md || true)"
  assert test -z "$(grep -nE 'q (show|list)|q create |--engine|bp3-writer' "$ub" || true)"
  assert test -z "$(grep -nE 'induct-grade|node-loop|induct-node|induct-land|induct-inline' "$dir"/*/SKILL.md || true)"
  assert test -z "$(grep -nE 'outside quest folders|descend from the recorded|live in .fsm\.yaml.|Judgment moves need|move.s commit message' "$ub" || true)"
  assert grep -q '^   node dependency is `landed` or `deleted`' "$ub"
done

# pi-metrics skills.1: induct-quest names pi as a grader runtime, with
# the command, one session per grade, the join's first line, and the
# verdict cast as printed. In the source and every render.
for dir in "${core_dirs[@]}"; do
  ic="$dir/induct-quest/SKILL.md"
  assert grep -q '^  `pi -p --tools read,bash --session-id <fresh id> "<cold brief>"`\.$' "$ic"
  assert grep -q '^  session per grade: a fresh `--session-id` each time, never$' "$ic"
  assert grep -q 'whose first line names the node id$' "$ic"
  assert grep -q 'The verdict is the printed text, cast as returned\.' "$ic"
  assert grep -q 'fresh grader in the background' "$ic"
done

# codebase-diet skills.1: induct-quest is the single-quest conducting skill,
# with background grades in grade desks, the rendered brief passed verbatim,
# the cast boundary, verify-then-cast, and one session per quest.
for dir in "${core_dirs[@]}"; do
  ic="$dir/induct-quest/SKILL.md"
  assert grep -qF '`bp3 q <quest> n <node> brief --desk <grade desk path>` and pass' "$ic"
  assert grep -qF 'its `brief` text verbatim, adding nothing and leaving nothing' "$ic"
  assert grep -qF '`bp3 harness desk prepare <quest> <node> --run grade-<node>-c<cycle>-a<attempt> --commit <sha>`.' "$ic"
  assert grep -q 'at the \*\*cast boundary\*\* (right after that handoff, or when' "$ic"
  assert grep -q '^- \*\*Verify, then cast\*\*: before casting a verdict, check its grade$' "$ic"
  assert grep -q '^- One quest per session; one node being authored at a time;$' "$ic"
  assert test -z "$(grep -n 'one node in flight' "$ic" || true)"
  assert grep -q '^  desk\. `git rev-parse HEAD` must print the bound commit, and$' "$ic"
  assert grep -qF '`git status --short` must print nothing. Then cast the verdict' "$ic"
  assert grep -q '^  the verdict is void: cast nothing, keep the desk for the owner,$' "$ic"
  assert grep -q '^  and start the next attempt in a fresh desk\.$' "$ic"
  assert grep -qF 'Attempts count from `a1`; a grade dispatched again gets the next' "$ic"
  assert grep -qF 'per quest: this session runs this quest and no other' "$ic"
  assert grep -qF '(running, or finished with its verdict not yet cast): start one' "$ic"
  assert grep -qF 'seconds for graders, and counts `brief_verbatim` or' "$ic"
done
for dir in "${dev_dirs[@]}"; do
  ub="$dir/using-bp3/SKILL.md"
  assert grep -q '^use `induct`, the default: this session authors each$' "$ub"
done

# central-desks-dir skills.1: induct-quest prepares a central quest desk in both
# self and host modes (no self-only split). Sources and every render.
for dir in "${core_dirs[@]}"; do
  ic="$dir/induct-quest/SKILL.md"
  assert test -z "$(grep -n 'host mode works in the repo' "$ic" || true)"
  assert test -z "$(grep -n 'In self mode,' "$ic" || true)"
  assert grep -qF 'Prepare the quest desk' "$ic"
  assert grep -qF '`bp3 harness desk prepare --quest <quest>`' "$ic"
done

# induct-quest (default unattended no-human rails) + induct-human-in-loop overlay:
# induct*-yolo retired into retired_skills; induct-human-in-loop carries no numbered procedure.
assert grep -q '"induct-human-in-loop"' "$repo/src/skills/skills.ml"
assert grep -q '"induct-yolo"' "$repo/src/skills/skills.ml"
for dir in "${core_dirs[@]}"; do
  ih="$dir/induct-human-in-loop/SKILL.md" ic="$dir/induct-quest/SKILL.md"
  assert test -f "$ih"
  assert grep -q '^name: induct-human-in-loop$' "$ih"
  assert test -z "$(grep -nE '^[0-9]+\. ' "$ih" || true)"
  # dag-contracts skills.1: BP3_DECIDER=human is never set; human-approved-llm-yolo is scoped to human-gate approve only
  assert grep -qF '**Never attest as human**: `BP3_DECIDER=human` is never set' "$ic"
  assert grep -q 'Never take `resume` or `delete`, never promote, never push' "$ic"
  assert grep -qF '**Park, never page**' "$ic"
  assert grep -qF '**Budget**: optional stated budget in grades or wall minutes' "$ic"
  assert grep -q '^## Check-in report$' "$ic"
  assert grep -q '^- nodes at `node_fin`' "$ic"
  assert grep -q 'parked nodes' "$ic"
  assert grep -q 'metrics readout' "$ic"
  assert grep -q 'desks still open' "$ic"
  assert grep -qF '`bp3 q <quest> metrics r`, the last `bp3 q <quest> metrics scrape`' "$ic"
  assert grep -q '`brief_verbatim` / `brief_edited`' "$ic"
done

# global.1: --harness=agy installs CORE_SKILLS + hooks globally under BP3_GLOBAL_HOME
# (self renders ONLY DEV_SKILLS locally; host creates ZERO local files).
agy_home="$work/agy-home"
agy_self="$work/agy-self"
mkdir -p "$agy_self/src/quest" "$agy_self/bin"
git -C "$agy_self" init -q
touch "$agy_self/src/quest/main.ml" "$agy_self/bin/bp3"
git -C "$agy_self" add -A && git -C "$agy_self" commit -qm init
BP3_GLOBAL_HOME="$agy_home" BP3_TARGET="$agy_self" BP3_COMPLETIONS_DIR="$work/comp-agy" "$repo/bin/bp3" skills install --harness=agy >/dev/null
assert test -f "$agy_home/.gemini/config/skills/induct/SKILL.md"
assert test -f "$agy_self/.agents/skills/using-bp3/SKILL.md"
assert test ! -e "$agy_self/.agents/skills/induct"
assert test ! -e "$agy_self/.agents/hooks.json"
assert jq -e '.bp3.PreToolUse[0].matcher == "run_command|write_file|edit_file" and .bp3.PreToolUse[0].hooks[0].command == "bp3 q hooks || true"' "$agy_home/.gemini/config/hooks.json"
assert jq -e '.bp3.SessionStart[0].command == "bp3 q hooks || true"' "$agy_home/.gemini/config/hooks.json"
agy_host="$work/agy-host"
mkdir -p "$agy_host"
git -C "$agy_host" init -q
touch "$agy_host/README.md"
git -C "$agy_host" add -A && git -C "$agy_host" commit -qm init
BP3_GLOBAL_HOME="$agy_home" BP3_TARGET="$agy_host" BP3_COMPLETIONS_DIR="$work/comp-agy" "$repo/bin/bp3" skills install --harness=agy >/dev/null
assert test ! -e "$agy_host/.agents"
assert test -f "$agy_home/.gemini/config/skills/pitch/SKILL.md"

# Run the actual installed instructions in separate repos and a linked desk.
# No user home, real whiteboard or live quest database participates.
# Routing replay (six independent cold readers, not a model in CI): use
# only $work/home/.pi/agent/skills and a host with queue-v2 renamed,
# Review §4 ordering, quest.md "earlier date wins", no board. Ask each
# reader for the selected skill, first action and evidence; no writes.
# Request                                Observed action (P1.1)
# /pitch a new reading queue             pitch: check possible match first
# /pitch improve search                  pitch: inspect current search
# /pitch resume queue-v2                 pitch: §4, earlier date wins
# /quest a known change to ordering      quest: check draft runway
# /map migrate two separate books        map: locate both books
# /red-ink an existing Quest Book        red-ink: require quest.json
assert grep -q '^description: .*Use /pitch' "$pitch"
awk '/^```bash$/ {inside=1; next} /^```$/ {inside=0} inside' "$pitch" > "$work/pitch.sh"
(
  # shellcheck disable=SC1091
  source "$work/pitch.sh"
  for project in "$agy_self" "$agy_host"; do
    cd "$project"
    rejects pitch_dir demo
    printf '.bp3/\n' > .gitignore
    mkdir -p .bp3/pitches/demo
    dir=$(pitch_dir demo)
    assert test "$dir" = "$(pwd -P)/.bp3/pitches/demo"
    printf '%s\n' "$project" > "$dir/quest.md"
    rejects pitch_dir ../demo
    ln -s demo .bp3/pitches/link
    rejects pitch_dir link
    git add -f .bp3/pitches/demo/quest.md
    rejects pitch_dir demo
    git reset -q -- .bp3/pitches/demo/quest.md
    assert test "$(git hash-object .gitignore)" = "$(printf '.bp3/\n' | git hash-object --stdin)"
  done
  assert grep -qxF "$agy_self" "$agy_self/.bp3/pitches/demo/quest.md"
  mkdir "$dir/../second"
  printf '# Queue\nBrainstorm · frame S.1 · note on right\n' > "$dir/LOG.md"
  cp "$dir/LOG.md" "$dir/../second/LOG.md"
  # Simulate a read error even when run as root. It must not yield one match.
  (
    # shellcheck disable=SC2329 # Invoked indirectly by the sourced pitch_lookup.
    grep() { if [[ ${!#} == */second/LOG.md ]]; then return 2; fi; command grep "$@"; }
    rc=0
    pitch_lookup demo headline Queue > "$work/partial" || rc=$?
    assert test "$rc" = 2
  )
  rc=0
  pitch_lookup demo headline Missing || rc=$?
  assert test "$rc" = 1
  before=$(git hash-object "$dir/LOG.md")
  rc=0
  pitch_lookup demo headline Queue > "$work/out" || rc=$?
  assert test "$rc" = 3
  assert grep -qxF "$dir" "$work/out"
  assert grep -qxF "${dir%/*}/second" "$work/out"
  assert test "$before" = "$(git hash-object "$dir/LOG.md")"
  assert test "$before" = "$(git hash-object "$dir/../second/LOG.md")"
  printf '# Renamed\nBrainstorm · frame S.1 · note on right\n' > "$dir/LOG.md"
  git worktree add -q --detach "$work/pitch desk" HEAD
  cd "$work/pitch desk"
  pickup() { bash -c 'source "$1"; pitch_lookup demo id' _ "$work/pitch.sh"; }
  assert test "$(pickup)" = "$dir"
  assert test "$(pitch_lookup demo headline Renamed)" = "$dir"
  assert grep -qxF 'Brainstorm · frame S.1 · note on right' "$(pickup)/LOG.md"
  assert grep -qxF "$agy_host" "$dir/quest.md"
  board="$dir/board.excalidraw"
  printf '%s\n' '{"elements":[{"id":"frame"},{"id":"note"}]}' > "$board"
  start=$(board_version "$board")
  printf '%s\n' '{"elements":[{"id":"frame","name":"A"},{"id":"note"}]}' > "$dir/a.excalidraw"
  printf '%s\n' '{"elements":[{"id":"frame","name":"B"},{"id":"note"}]}' > "$dir/b.excalidraw"
  before=$(git hash-object "$dir/LOG.md")
  for outcome in cancelled failed; do
    rejects promote_board demo "$start" a.excalidraw "$outcome"
    assert test "$(board_version "$board")" = "$start"
    assert test "$(git hash-object "$dir/LOG.md")" = "$before"
  done
  rejects promote_board demo "$start" missing.excalidraw sent
  assert test "$(board_version "$board")" = "$start"
  promote_board demo "$start" b.excalidraw sent
  rejects promote_board demo "$start" a.excalidraw sent
  assert grep -qF '"name":"B"' "$board"
  assert grep -qF '"name":"A"' "$dir/a.excalidraw"
  assert grep -qF '"id":"note"' "$dir/a.excalidraw"
  rm "$board"
  # The installed skill must recover the original version and exact turn;
  # latest disk state, a copied record or a receipt alone never authorize mv.
  turn=review-one.excalidraw
  ids='review agent-1 human-1 new'
  start=$(board_version "$board")
  printf 'before\n' > "$dir/$turn"
  rejects record_turn demo "$start" "$turn" 'review repeated repeated new'
  rejects record_turn demo "$start" "$turn" 'review a b HEAD'
  record_turn demo "$start" "$turn" "$ids"
  rejects record_turn demo "$start" "$turn" "$ids"
  assert test "$(jq -r .start <<<"$(pickup_turn demo "$turn")")" = absent
  printf 'submitted\n' > "$dir/$turn"
  sum=$(shasum -a 256 < "$dir/$turn")
  digest=${sum%% *}
  rejects promote_board demo "$start" "$turn" sent
  printf 'unverified\n' > "$dir/$turn"
  rejects promote_board demo "$start" Review-one.excalidraw sent
  rejects promote_board demo "$start" rEvIeW-one.excalidraw sent
  ln "$dir/$turn" "$dir/alias.excalidraw"
  rejects promote_board demo "$start" alias.excalidraw sent
  rm "$dir/alias.excalidraw"
  assert test ! -e "$board"
  assert grep -qx unverified "$dir/$turn"
  printf 'submitted\n' > "$dir/$turn"
  rejects promote_board demo "$start" "$turn" sent "$ids" ""
  rejects promote_board demo "$start" "$turn" sent 'review a b new' "$digest"
  cp "$dir/$turn.pickup" "$work/record"
  for field in turn start ids; do
    jq "del(.$field)" "$work/record" > "$dir/$turn.pickup"
    rejects pickup_turn demo "$turn"
    rejects promote_board demo "$start" "$turn" sent "$ids" "$digest"
  done
  cp "$work/record" "$dir/$turn.pickup"
  mkdir "$dir/.publish"
  rejects promote_board demo "$start" "$turn" sent "$ids" "$digest"
  rmdir "$dir/.publish"
  printf 'competing\n' > "$board"
  rejects promote_board demo "$start" "$turn" sent "$ids" "$digest"
  rejects promote_board demo "$(board_version "$board")" "$turn" sent "$ids" "$digest"
  assert grep -qx competing "$board"
  assert grep -qx submitted "$dir/$turn"
  rm "$board"
  (
    # shellcheck disable=SC2329 # Interpose at lock acquisition.
    mkdir() { command mkdir "$@" && printf 'late mutation\n' > "$dir/$turn"; }
    rejects promote_board demo "$start" "$turn" sent "$ids" "$digest"
  )
  assert grep -qx 'late mutation' "$dir/$turn"
  assert test ! -e "$board"
  printf 'submitted\n' > "$dir/$turn"
  promote_board demo "$start" "$turn" sent "$ids" "$digest"
  assert grep -qx submitted "$board"
  rm "$board"
  assert grep -qF 'By default run `margin canvas' "$pitch"
  assert grep -qF 'Space m h' "$pitch"
  assert grep -qF 'Store.lookup_receipt' "$pitch"
  printf '# Renamed\nReview · §4 · ordering\n' > "$dir/LOG.md"
  assert grep -qxF 'Review · §4 · ordering' "$(pickup)/LOG.md"
  assert grep -qxF "$agy_host" "$(pickup)/quest.md"
)
assert jq -e '.bp3.PreToolUse[0].matcher == "run_command|write_file|edit_file" and .bp3.PreToolUse[0].hooks[0].command == "bp3 q hooks || true"' "$agy_home/.gemini/config/hooks.json"

# P3 cold replay (manual, no live model in CI). Use four fresh readers:
# 1. Only repo + reviewed Markdown revision 2 for /frame-review. Replace
#    caption matching with same-ID rename and require core, never dev.
#    Observed: contract and FRAME-1 proof required ID and host distribution.
# 2. Same input but remove distribution choice: blocked for core vs dev.
# 3. Repo + generated JSON only: recovered the catalog and test paths,
#    distinct-ID removal/addition and missing/duplicate-ID rejection.
# 4. Reviewed text + weakened JSON: flagged caption matching, XOR-only
#    catalog proof and an invented public PNG gallery despite q check OK.
# Rehearse the installed pair staging in a disposable target. The workflow
# must leave execution state alone. Skill fixtures never use the live registry.
(
  unset BP3_TARGET
  export BP3_DB="$work/pair.sqlite"
  # shellcheck disable=SC1091
  source "$work/pitch.sh"
  mkdir "$work/desk"
  cd "$work/desk"
  git init -q -b draft/probe
  cp "$repo/backpack.json" "$repo/context.json" .
  git add backpack.json context.json
  git commit -qm fixture
  slug=2026-12-15-frame-review
  text="$work/approved.md"
  candidate="$work/candidate.json"
  live="$work/live.md"
  printf '# Frames\n\n**TL;DR** Rename only with the same ID.\n' > "$text"
  cp "$text" "$live"
  hash=$(git hash-object --no-filters -- "$text")
  jq -n --arg slug "$slug" '{
    version:1, quest:$slug, status:"proposed", date:"2026-12-15",
    title:"Review frame changes", tldr:"Identify frame renames.", bump:"minor",
    chapters:{shape:{preflight_research:{mode:"waived", reason:"One micro node."}},
      contract:{inputs:["Two scenes"],outputs:["Rename only with the same ID"]},
      nodes:[{id:"node-frame-1-report-rename", node:"frame.1",title:"report-rename",
        tldr:"Report frame renames by ID.",kind:"code",lane:"micro",depends_on:[],
        intent:"Identify changed frame names.",output:"test/frames.sh",
        acceptance:{objective:"Detect renamed frames.",prove_by:["Match the same ID, not the name."],
          done_when:"Both scenes are unchanged and rename is reported.",trace:["FRAME-1"]}}]}}' > "$candidate"
  stage_pair() { pitch_pair "$1" "$text" "$candidate" "$live" "$hash"; }
  rejects stage_pair ../escape
  printf 'later correction\n' >> "$live"
  rejects stage_pair "$slug"
  cp "$text" "$live"
  mkdir docs "$work/outside"
  ln -s "$work/outside" docs/quests
  rejects stage_pair "$slug"
  assert test ! -e "$work/outside/$slug"
  rm docs/quests
  archive=docs/pitches/$slug/quest.md
  plan=docs/quests/$slug/quest.json
  stage_pair "$slug"
  assert cmp "$text" "$archive"
  assert cmp "$candidate" "$plan"
  rejects stage_pair "$slug"
  assert cmp "$text" "$archive"
  assert cmp "$candidate" "$plan"
  "$repo/bin/bp3" q check "$slug" > "$work/valid"
  assert jq -e '.ok and .lifecycle_source=="repo"' "$work/valid"
  jq 'del(.chapters.nodes[0].acceptance.objective)' "$candidate" > "$plan"
  rejects "$repo/bin/bp3" q check "$slug"
  assert grep -Fq 'acceptance.objective' "$work/out"
  # A weakened contract and invented output still parse. A checker alone
  # cannot substitute for the independent comparison prescribed in /pitch.
  jq '.chapters.contract.outputs=["Match captions","Publish a gallery"] |
      .chapters.nodes[0].acceptance.prove_by=["Similar labels suffice"]' "$candidate" > "$plan"
  assert "$repo/bin/bp3" q check "$slug" >/dev/null
  rejects grep -qF 'same ID' "$plan"
  cp "$candidate" "$plan"
  # Inject a failure at the second copy. Never advertise a partial pair.
  next=2026-12-15-other-review
  jq --arg next "$next" '.quest=$next' "$plan" > "$candidate"
  # shellcheck disable=SC2329 # Called by the installed pitch_pair helper.
  cp() { if [[ ${!#} == */quest.json ]]; then return 1; fi; command cp "$@"; }
  rejects stage_pair "$next"
  assert grep -Fq "Incomplete draft" "$work/error"
  assert test -f "docs/pitches/$next/quest.md"
  assert test ! -e "docs/quests/$next/quest.json"
  assert cmp "$text" "$archive"
  assert jq -e '(.chapters.contract.outputs[0] | contains("same ID")) and
    (.chapters.nodes[0].acceptance.prove_by[0] | contains("same ID"))' "$plan"
  assert test -z "$(git diff --name-only HEAD)"
  rejects "$repo/bin/bp3" q r "$slug"
  assert grep -qF E_NOT_FOUND "$work/out"
)

# Real optional integration: clean Neovim process, private Margin sidecar,
# no user config, GUI, profile invocation or network. Do not make Margin
# a build dependency of every installation.
if command -v margin >/dev/null && command -v nvim >/dev/null; then
  (
    export MARGIN_DATA_DIR="$work/margin" MARGIN_CONFIG="$work/config.json" NVIM_LOG_FILE="$work/nvim.log"
    file="$(cd "$work" && pwd -P)/review.md"
    printf '# Queue\n\n**TL;DR** Sort oldest first.\n\nWhy oldest?\n\nAdd a tie break.\n' > "$file"
    printf '\n## Failure and proof\n\n**TL;DR** Reject missing time before mutation.\n\nRemove time, expect an error and an unchanged queue.\n' >> "$file"
    # shellcheck disable=SC2329 # Invoked by assert and rejects.
    summaries() {
      awk '/^#+ / {n++; if (getline <= 0) exit 1; if ($0 == "") getline
        if (!/^\*\*TL;DR\*\* .+/) exit 1} END {if (n < 2) exit 1}' "$1"
    }
    assert summaries "$file"
    grep -v 'Reject missing time' "$file" > "$work/no-summary"
    rejects summaries "$work/no-summary"
    margin open "$file" >/dev/null
    margin thread "$file" add --kind question --line 5 --body 'Can it reverse?' >/dev/null
    margin thread "$file" add --kind directive --line 7 --body 'Use stable IDs.' >/dev/null
    sock="$work/review.sock"
    nvim -u NONE -i NONE --headless --listen "$sock" "$file" > "$work/nvim.out" 2>&1 &
    editor=$!
    trap 'kill "$editor" 2>/dev/null || true; wait "$editor" 2>/dev/null || true' EXIT
    for _ in {1..100}; do [ ! -S "$sock" ] || break; sleep .05; done
    rpc() { nvim --server "$sock" --remote-expr "$1"; }
    # shellcheck disable=SC1091
    source "$work/pitch.sh"
    rpc 'execute("set noautoread")' >/dev/null
    cp "$file" "$work/baseline"
    printf 'External change\n' >> "$file"
    rejects review_stamp "$sock" "$file"
    assert test "$(rpc '&modified')" = 0
    cp "$work/baseline" "$file"
    rpc 'execute("edit")' >/dev/null
    first=$(review_stamp "$sock" "$file")
    rejects review_stamp "$work/missing.sock" "$file"
    (
      peer="$work/peer.sock"
      nvim -u NONE -i NONE --headless --listen "$peer" "$file" > "$work/peer.out" 2>&1 &
      other=$!
      trap 'kill "$other" 2>/dev/null || true; wait "$other" 2>/dev/null || true' EXIT
      for _ in {1..100}; do [ ! -S "$peer" ] || break; sleep .05; done
      assert review_stamp "$peer" "$file" > /dev/null
      rejects review_stamp "$sock" "$file" "$peer"
    )
    rejects review_stamp "$sock" "$work/good.md"
    rpc 'setline(3, "**TL;DR** Sort newest first.")' >/dev/null
    rpc 'execute("write")' >/dev/null
    submitted=$(review_stamp "$sock" "$file")
    assert test "$first" != "$submitted"
    margin emit "$file" --format json > "$work/packet"
    assert jq -e '.data.files[0] | (.diff | tostring | contains("newest")) and
      ([.threads[].kind] == ["question","directive"])' "$work/packet"
    margin thread "$file" reply --id T1 --author agent --body 'Yes. Newest first.' >/dev/null
    rpc 'setline(7, "Break ties by stable ID.")' >/dev/null
    rpc 'execute("write")' >/dev/null
    assert grep -qxF 'Break ties by stable ID.' "$file"
    saved=$(review_stamp "$sock" "$file")
    quote=$(jq -er '.data.files[0].threads[0].anchor.exact' "$work/packet")
    assert unique_quote "$file" "$quote"
    assert summaries "$file"
    assert grep -qF 'expect an error and an unchanged queue' "$file"
    rpc 'setline(1, "Unsaved revision")' >/dev/null
    cp "$file" "$work/submitted"
    printf '%s\n' "$quote" >> "$file"
    rejects unique_quote "$file" "$quote"
    rejects review_stamp "$sock" "$file"
    grep -vxF "$quote" "$work/submitted" > "$file"
    rejects unique_quote "$file" "$quote"
    rejects review_stamp "$sock" "$file"
    margin emit "$file" --format json > "$work/unanchored"
    assert jq -e '.data.files[0].threads[0] | .anchor.exact=="Why oldest?" and
      .messages[0].body=="Can it reverse?" and (.resolved|not)' "$work/unanchored"
    assert test "$(rpc 'getline(1)')" = 'Unsaved revision'
    cp "$work/submitted" "$file"
    rpc 'execute("undo")' >/dev/null
    restored=$(review_stamp "$sock" "$file")
    assert test "$restored" != "$saved"
    rpc 'execute("normal! v")' >/dev/null
    rejects review_stamp "$sock" "$file"
    margin emit "$file" --format json > "$work/after"
    assert jq -e '.data.files[0].threads[0] | .anchor.exact=="Why oldest?" and
      .messages[1].author=="agent" and (.resolved|not)' "$work/after"
    printf 'pitch: isolated Markdown review passed\n'
  )
else
  printf 'pitch: skipped isolated review (needs nvim and margin)\n'
fi

# fast-agy-induct skills.1 + predictor-tickets-bundle skills.1 (#9, #11a):
# induct-quest semantic invariants (receipt, severity gate, agy invoke_subagent
# model tiering including c2+ mechanical delta -> flash, and retired /swarm absent)
for dir in "${core_dirs[@]}"; do
  ic="$dir/induct-quest/SKILL.md"
  assert grep -qF './scripts/receipt' "$ic"
  assert grep -qF 'Severity gate' "$ic"
  assert grep -qF '[critical]' "$ic"
  assert grep -qF '[minor]' "$ic"
  assert grep -qF 'invoke_subagent' "$ic"
  assert grep -qF '"flash"' "$ic"
  assert grep -qF '"pro"' "$ic"
  assert grep -qF 'mechanical delta re-grades' "$ic"
  assert grep -A 2 -F 'mechanical delta re-grades' "$ic" | grep -qF 'Model: "flash"'
  assert test -z "$(grep -n '/swarm' "$ic" || true)"
done

# warden-v0 skills.1: unified /warden replaces /trial across all harnesses
for dir in "${core_dirs[@]}"; do
  w="$dir/warden/SKILL.md"
  assert test -f "$w"
  assert test ! -e "$dir/trial"
  assert grep -qF 'feedback.json' "$w"
  assert grep -qF '<= 3' "$w"
  assert grep -qF 'Deterministic first' "$w"
  assert grep -qF 'Pruning check' "$w"
  assert grep -qF '1–2 files' "$w"
  assert grep -qF 'docs/icebox/' "$w"
  assert grep -qF 'owner disposes' "$w"
  assert grep -qF 'missing_repo_config' "$w"
  assert grep -qF 'bp3 init-repo' "$w"
  assert grep -qF 'bp3 skills prune-local' "$w"
done
assert grep -qF '`warden`' "$repo/skills/quest/SKILL.md"
assert grep -qF '`warden`' "$repo/skills/induct-quest/SKILL.md"

# quest-promote-release skills.1: bump: frontmatter and bp3 release across harnesses
for dir in "${core_dirs[@]}"; do
  assert grep -qF 'bump: major | minor | patch | none' "$dir/quest/SKILL.md"
  assert grep -qF 'RELEASING.md' "$dir/quest/SKILL.md"
  assert grep -qF 'bp3 release <quest> --dry-run' "$dir/warden/SKILL.md"
  assert grep -qF 'BP3_DECIDER=human bp3 release <quest>' "$dir/warden/SKILL.md"
done
for dir in "${dev_dirs[@]}"; do
  assert grep -qF 'bp3 release' "$dir/using-bp3/SKILL.md"
  assert grep -qF -- '--commit <sha>' "$dir/using-bp3/SKILL.md"
  assert grep -qF 'BP3_DECIDER=human' "$dir/using-bp3/SKILL.md"
  assert grep -qF 'W_LOCAL_SKILLS_LEGACY' "$dir/using-bp3/SKILL.md"
  assert grep -qF 'bp3 skills prune-local' "$dir/using-bp3/SKILL.md"
done

# sqlite-control-plane skills.1: cross-repo bp3 ticket / repo / db across harnesses
for dir in "${core_dirs[@]}"; do
  assert grep -qF 'bp3 ticket add --to bp3' "$dir/warden/SKILL.md"
  assert grep -qF 'bp3 ticket list --to bp3' "$dir/warden/SKILL.md"
done
for dir in "${dev_dirs[@]}"; do
  assert grep -qF 'bp3 ticket' "$dir/using-bp3/SKILL.md"
  assert grep -qF 'bp3 repo' "$dir/using-bp3/SKILL.md"
  assert grep -qF 'bp3 db info' "$dir/using-bp3/SKILL.md"
done

# draft-desk-guard skills.1: clean-runway draft desk guards across icebox,
# quest, red-ink, RELEASING.md, and AGENTS.md/CLAUDE.md. Sources and global renders.
for dir in "${core_dirs[@]}"; do
  ib="$dir/icebox/SKILL.md" qf="$dir/quest/SKILL.md" ri="$dir/red-ink/SKILL.md"
  assert grep -qF 'target_dirty' "$ib"
  assert grep -qF 'bp3 harness desk prepare --draft' "$ib"
  assert grep -qF 'bp3 harness desk land --draft' "$ib"
  assert test -z "$(grep -n 'branches, ledger lines' "$ib" || true)"
  assert grep -qF 'bp3 harness desk prepare --draft' "$qf"
  assert grep -qF 'bp3 harness desk land --draft' "$qf"
  assert grep -qF 'bp3 harness desk prepare --draft' "$ri"
  assert grep -qF 'bp3 harness desk land --draft' "$ri"
done
assert grep -qF 'merge-tree' "$repo/RELEASING.md"
assert grep -qF -- '--ff-only' "$repo/RELEASING.md"
assert cmp -s "$repo/AGENTS.md" "$repo/CLAUDE.md"
assert grep -qF 'prepare|land|release --draft' "$repo/AGENTS.md"
assert grep -qF 'prepare --draft' "$repo/AGENTS.md"

# desk-auto-cleanup skills.1: automatic release desk/branch cleanup and desk prune across harnesses
for dir in "${core_dirs[@]}"; do
  assert grep -qF 'auto-release clean quest' "$dir/warden/SKILL.md"
  assert grep -qF 'bp3 harness desk prune [--dry-run]' "$dir/warden/SKILL.md"
done
for dir in "${dev_dirs[@]}"; do
  assert grep -qF 'desk prune [--dry-run]' "$dir/using-bp3/SKILL.md"
  assert grep -qF 'auto-releases clean quest/grade desks' "$dir/using-bp3/SKILL.md"
done

# dag-fsm-v2 skills.1: 2-edge auto-land, retired standalone verify, and E_MISSING_ANCESTOR
for dir in "${core_dirs[@]}"; do
  assert grep -qF 'auto-lands directly' "$dir/induct-quest/SKILL.md"
  assert grep -qF 'E_MISSING_ANCESTOR' "$dir/induct-quest/SKILL.md"
done
for dir in "${dev_dirs[@]}"; do
  assert grep -qF 'E_MISSING_ANCESTOR' "$dir/using-bp3/SKILL.md"
  assert grep -qF 'land: auto' "$dir/using-bp3/SKILL.md"
  assert test -z "$(grep -n -- '--verify-verdict' "$dir/using-bp3/SKILL.md" || true)"
done
assert cmp -s "$repo/AGENTS.md" "$repo/CLAUDE.md"
assert grep -qF 'E_MISSING_ANCESTOR' "$repo/AGENTS.md"
assert grep -qF 'land: auto' "$repo/AGENTS.md"

# dag-contracts skills.1: 5+ node flavors, E_PROTECTED_FILE, E_DOC_ONLY_NODE, E_EXPLORE_BOUND, and human-gate yolo rail
for dir in "${core_dirs[@]}"; do
  qf="$dir/quest/SKILL.md" ic="$dir/induct-quest/SKILL.md"
  assert grep -qF '`human-gate`' "$qf"
  assert grep -qF 'place a `human-gate` after `research` or `explore`' "$qf"
  assert grep -qF 'E_PROTECTED_FILE' "$qf"
  assert grep -qF 'E_EXPLORE_BOUND' "$qf"
  assert grep -qF 'E_PROTECTED_FILE' "$ic"
  assert grep -qF 'E_DOC_ONLY_NODE' "$ic"
  assert grep -qF 'E_EXPLORE_BOUND' "$ic"
  assert grep -qF 'e iterate --note' "$ic"
  assert grep -qF 'BP3_DECIDER=human-approved-llm-yolo' "$ic"
  assert grep -qF 'yolo_approvals' "$ic"
  assert grep -qF 'reversibility' "$ic"
  assert grep -qF 'scratchpad' "$ic"
done
for dir in "${dev_dirs[@]}"; do
  ub="$dir/using-bp3/SKILL.md"
  assert grep -qF -- '--kind code|direct|research|explore|human-gate' "$ub"
  assert grep -qF 'E_PROTECTED_FILE' "$ub"
  assert grep -qF 'E_DOC_ONLY_NODE' "$ub"
  assert grep -qF 'E_EXPLORE_BOUND' "$ub"
  assert grep -qF 'BP3_DECIDER=human-approved-llm-yolo' "$ub"
done
assert cmp -s "$repo/AGENTS.md" "$repo/CLAUDE.md"
assert grep -qF 'E_PROTECTED_FILE' "$repo/AGENTS.md"
assert grep -qF 'E_EXPLORE_BOUND' "$repo/AGENTS.md"
assert grep -qF 'e iterate --note' "$repo/AGENTS.md"
assert grep -qF 'e approve --reason' "$repo/AGENTS.md"

# predictor-tickets-bundle skills.1 (#7, #8, #9, #10, #11a):
# red-ink explicit owner LGTM gate, Internals: layout, Acceptance gates alignment,
# no parallel-waves push, and zero /swarm in induct across all global renders.
for dir in "${core_dirs[@]}"; do
  ri="$dir/red-ink/SKILL.md"
  assert grep -qF 'Explicit owner LGTM before advancing' "$ri"
  assert grep -qF 'explicit owner confirmation' "$ri"
  assert grep -qF '| Internals: layout |' "$ri"
  assert grep -qF '[wait: owner LGTM]' "$ri"
  layout_ln=$(grep -nF '| Internals: layout |' "$ri" | head -n1 | cut -d: -f1)
  names_ln=$(grep -nF '| Internals: names |' "$ri" | head -n1 | cut -d: -f1)
  assert test -n "$layout_ln"
  assert test -n "$names_ln"
  assert test "$layout_ln" -lt "$names_ln"
  assert grep -qF '| Acceptance gates |' "$ri"
  assert test -z "$(grep -n '| Acceptance test |' "$ri" || true)"
  assert test -z "$(grep -n 'parallel waves' "$ri" || true)"
done

# warden-planned-gates skills.1: human-gate hygiene (planned_gates) + full-session warden human-log/query
for dir in "${core_dirs[@]}"; do
  wd="$dir/warden/SKILL.md" ic="$dir/induct-quest/SKILL.md" ih="$dir/induct-human-in-loop/SKILL.md"
  assert grep -qF 'planned_gates' "$wd"
  assert grep -qF 'bp3 warden human-log' "$wd"
  assert grep -qF 'bp3 warden query' "$wd"
  assert grep -qF -- '--session latest' "$wd"
  assert grep -qF 'planned_gates' "$ic"
  assert grep -qF 'planned_gates' "$ih"
done
for dir in "${dev_dirs[@]}"; do
  ub="$dir/using-bp3/SKILL.md"
  assert grep -qF 'planned_gates' "$ub"
  assert grep -qF 'bp3 warden human-log' "$ub"
  assert grep -qF 'bp3 warden query' "$ub"
done

# declarative-json-quest-init skills.1: quest.json schema v1 default, bp3 q c --file, induct-quest auto-init, and E_INVALID_SPEC
for dir in "${core_dirs[@]}"; do
  assert grep -qF 'quest.json' "$dir/quest/SKILL.md"
  assert grep -qF 'Default for new quests:' "$dir/quest/SKILL.md"
  assert grep -qF -- '--file docs/quests/<quest>/quest.json' "$dir/quest/SKILL.md"
  assert grep -qF 'E_INVALID_SPEC' "$dir/quest/SKILL.md"
  assert grep -qF 'quest.json' "$dir/red-ink/SKILL.md"
  assert grep -qF 'by default' "$dir/red-ink/SKILL.md"
  assert grep -qF -- '--file <path>' "$dir/red-ink/SKILL.md"
  assert grep -qF 'E_NOT_FOUND' "$dir/induct-quest/SKILL.md"
  assert grep -qF -- '--file docs/quests/<quest>/quest.json' "$dir/induct-quest/SKILL.md"
done
for dir in "${dev_dirs[@]}"; do
  ub="$dir/using-bp3/SKILL.md"
  assert grep -qF -- '--file docs/quests/<quest>/quest.json' "$ub"
  assert grep -qF 'E_INVALID_SPEC' "$ub"
done
assert cmp -s "$repo/AGENTS.md" "$repo/CLAUDE.md"
assert grep -qF -- '--file docs/quests/<quest>/quest.json' "$repo/AGENTS.md"
assert grep -qF 'E_INVALID_SPEC' "$repo/AGENTS.md"

# quest-maps map.4: /map core skill + quest & using-bp3 map/human-actor hooks
for dir in "${core_dirs[@]}"; do
  mp="$dir/map/SKILL.md" qf="$dir/quest/SKILL.md"
  assert test -f "$mp"
  assert grep -qF 'overlap_files' "$mp"
  assert grep -qF 'proposed \| active \| landed \| canceled' "$mp"
  assert grep -qF 'ROADMAP.md' "$mp"
  assert grep -qF 'bp3 map check' "$mp"
  assert grep -qF 'bp3 map diagram' "$mp"
  assert grep -qF 'bp3 harness desk prepare --draft map-<slug>' "$mp"
  assert grep -qF '`human-actor`' "$qf"
  assert grep -qF 'E_HUMAN_REQUIRED' "$qf"
  assert grep -qF 'bp3 map r' "$qf"
done
for dir in "${dev_dirs[@]}"; do
  ub="$dir/using-bp3/SKILL.md"
  assert grep -qF '`human-actor`' "$ub"
  assert grep -qF 'bp3 release --map <slug>' "$ub"
  assert test -z "$(grep -n -- '--partial' "$ub" || true)"
  assert grep -qF 'bp3 map list|ls' "$ub"
  assert grep -qF 'bp3 map r|read|diagram|check|wave' "$ub"
  assert grep -qF 'bp3 map start|unlock|merged|wave-pass|cancel' "$ub"
  assert grep -qF 'desk list [--quest <q>] [--all]' "$ub"
done

# quest-maps map.5 + Ticket #65: 4-skill default-unattended induct layout
# (induct, induct-quest, induct-map, induct-human-in-loop), human-actor park rails,
# Continuous induct-map onto map/<slug>, Stage A owns-scoped Warden apply,
# and Stage B unified E2E Wave Warden.
for dir in "${core_dirs[@]}"; do
  ir="$dir/induct/SKILL.md" ih="$dir/induct-human-in-loop/SKILL.md"
  iq="$dir/induct-quest/SKILL.md" im="$dir/induct-map/SKILL.md"
  # Thin router (<= 40 lines, dispatch to map vs quest, zero duplicated numbered steps)
  assert test "$(wc -l < "$ir")" -le 40
  assert grep -qF 'induct-map' "$ir"
  assert grep -qF 'induct-quest' "$ir"
  assert grep -qF 'docs/maps/<target>/map.json' "$ir"
  assert grep -qF 'induct-human-in-loop' "$ir"
  assert test -z "$(grep -nE '^[0-9]+\. ' "$ir" || true)"
  # Thin interactive overlay (zero duplicated numbered steps)
  assert grep -qF 'induct-map' "$ih"
  assert grep -qF 'induct-quest' "$ih"
  assert test -z "$(grep -nE '^[0-9]+\. ' "$ih" || true)"
  # human-actor park rails in induct-quest & induct-human-in-loop
  assert grep -qF '`human-actor`' "$iq"
  assert grep -qF 'ALWAYS park in `todo`' "$iq"
  assert grep -qF 'E_HUMAN_REQUIRED' "$iq"
  assert grep -qF '`human-actor`' "$ih"
  # #146/#147: execute the actual installed decision, not a second controller.
  for skill in "$ir" "$im"; do
    assert grep -qF 'all remaining waves' "$skill"
    assert grep -qF -- '--one-wave' "$skill"
    assert test -z "$(grep -E -- 'never loop|--all-waves|one unattended wave|Re-invoke' "$skill" || true)"
  done
  assert grep -qF 'each wave' "$ih"
  assert grep -qF 'map worker' "$iq"
  assert grep -qF 'after every pass' "$im"
  assert grep -qF 'even if it has independent work' "$im"
  assert grep -qF 'bp3 release --map <slug> --dry-run' "$im"
  assert grep -qF 'never merge twice' "$im"
  assert awk '/Stage B — ONE/ { audit=NR } /bp3 map wave-pass/ { pass=NR }
    END { exit !(audit && pass > audit) }' "$im"
  policy=$(awk '/^```jq$/ { inside=1; next } inside && /^```$/ { exit } inside' "$im")
  assert test -n "$policy"
  # shellcheck disable=SC2016 # jq variables belong to the filter.
  assert jq -en "def decide: ($policy);"'
    def green: {failed:false,required:[],ready_for_gate:true,verified:true,
                passed:false,one_wave:false};
    def saved: green + {passed:true,complete:false};
    def expect($value; $answer): ($value | decide) == $answer;
    expect(green; "pass") and
    expect(green + {advisory:["optional"]}; "pass") and
    expect(green + {required:["owner action"],ready_for_gate:false}; "handoff") and
    expect(saved + {required:["required Warden decision"]}; "handoff") and
    expect(green + {required:["approve","unlock"],independent:true}; "handoff") and
    expect(green + {failed:true}; "stop") and
    expect(green + {verified:false}; "stop") and
    expect(green + {ready_for_gate:false}; "stop") and
    expect({}; "stop") and
    expect(saved + {one_wave:true}; "checkpoint") and
    expect(saved + {complete:true,one_wave:true}; "preview") and
    expect(saved + {passed:null}; "stop") and
    all((1,4); . as $start |
      [range($start;9) as $wave |
        (saved + {wave:$wave,complete:($wave==8),advisory:["optional"]} | decide)]
      == ([range($start;8) | "continue"] + ["preview"]))
  ' >/dev/null
  assert grep -qF 'bp3 harness desk prepare --map <slug>' "$im"
  assert grep -qF 'bp3 map wave <slug>' "$im"
  assert grep -qF 'bp3 harness desk prepare --quest <q> --base map/<slug>' "$im"
  assert grep -qF 'git merge --no-ff quest/<q>' "$im"
  assert grep -qF 'make check-full' "$im"
  assert grep -qF 'Stage A per-quest `/warden <q>`' "$im"
  assert grep -qF 'Stage B — ONE unified E2E Wave Warden' "$im"
  assert grep -qF '<= 3' "$im"
  assert grep -qF 'BP3_DECIDER=human bp3 release --map <slug>' "$im"
  assert test -z "$(grep -n -- '--partial' "$im" || true)"
  assert grep -qF 'bp3 map merged <slug>' "$im"
  assert grep -qF 'bp3 map wave-pass <slug>' "$im"
  assert grep -qF 'bp3 map unlock <slug>' "$im"
  assert grep -qF '`<= 2` files' "$im"
  assert grep -qF 'overlap_files' "$im"
  assert grep -qF 'wave-auto' "$im"
  assert grep -qF 'pending-owner' "$im"
  assert grep -qF '`human-actor`' "$im"
done

# quest-scratchpad skills.1: bp3 q <quest> scratchpad docs, compaction reload, cold-grader isolation, and Warden scratchpad_gotchas
for dir in "${core_dirs[@]}"; do
  ic="$dir/induct-quest/SKILL.md" wd="$dir/warden/SKILL.md"
  assert grep -qF 'bp3 q <quest> scratchpad add' "$ic"
  assert grep -qF 'bp3 q <quest> scratchpad read --active --format md' "$ic"
  assert grep -qF 'cold-grader briefs' "$ic"
  assert grep -qF 'never committed' "$ic"
  assert grep -qE '^  - `standard` nodes -> `Model: "flash"`' "$ic"
  assert grep -qF 'scratchpad_gotchas' "$wd"
done
for dir in "${dev_dirs[@]}"; do
  ub="$dir/using-bp3/SKILL.md"
  assert grep -qF 'bp3 q <quest> scratchpad add|resolve|read' "$ub"
  assert grep -qF 'scratchpad read --active --format md' "$ub"
  assert grep -qF 'cold-grader briefs' "$ub"
  assert grep -qF 'scratchpad_gotchas' "$ub"
done
assert cmp -s "$repo/AGENTS.md" "$repo/CLAUDE.md"
assert grep -qF 'bp3 q <quest> scratchpad add|resolve|read' "$repo/AGENTS.md"

# lifecycle-and-concepts skills.1: backpack.json, explicit lifecycle (quest > map > repo),
# stage-gated blast_radius, context.json#chapters.terms, and W_PRE_PROD_MAJOR_CLAMPED across skills & docs
for dir in "${core_dirs[@]}"; do
  qf="$dir/quest/SKILL.md" mp="$dir/map/SKILL.md" ri="$dir/red-ink/SKILL.md" wd="$dir/warden/SKILL.md"
  assert test -z "$(grep -n 'backpack\.toml' "$dir"/*/SKILL.md || true)"
  assert grep -qF 'bp3 config' "$qf"
  assert grep -qF 'context.json#chapters.terms' "$qf"
  assert grep -qF 'blast_radius' "$qf"
  assert grep -qF 'quest > map > repo' "$qf"
  assert grep -qF 'E_LIFECYCLE_MISSING' "$qf"
  assert grep -qF 'W_PRE_PROD_MAJOR_CLAMPED' "$qf"
  assert grep -qF '"lifecycle": "alpha"' "$mp"
  assert grep -qF 'context.json' "$mp"
  assert grep -qF 'blast_radius' "$mp"
  assert grep -qF 'W_PRE_PROD_MAJOR_CLAMPED' "$mp"
  assert grep -qF 'bp3 config' "$ri"
  assert grep -qF 'context.json#chapters.terms' "$ri"
  assert grep -qF 'blast_radius' "$ri"
  assert grep -qF 'quest > map > repo' "$ri"
  assert grep -qF 'W_PRE_PROD_MAJOR_CLAMPED' "$ri"
  assert grep -qF 'backpack.json' "$wd"
  assert grep -qF 'bp3 init-repo --lifecycle alpha|beta|prod' "$wd"
done
for dir in "${dev_dirs[@]}"; do
  ub="$dir/using-bp3/SKILL.md"
  assert test -z "$(grep -n 'backpack\.toml' "$ub" || true)"
  assert grep -qF 'backpack.json' "$ub"
  assert grep -qF 'bp3 init-repo --lifecycle alpha|beta|prod' "$ub"
  assert grep -qF 'context.json' "$ub"
  assert grep -qF 'blast_radius' "$ub"
  assert grep -qF 'E_LIFECYCLE_MISSING' "$ub"
  assert grep -qF 'W_PRE_PROD_MAJOR_CLAMPED' "$ub"
done
assert cmp -s "$repo/AGENTS.md" "$repo/CLAUDE.md"
assert test -z "$(grep -n 'backpack\.toml' "$repo/AGENTS.md" "$repo/CLAUDE.md" "$repo/RELEASING.md" || true)"
assert grep -qF 'backpack.json' "$repo/AGENTS.md"
assert grep -qF 'context.json' "$repo/AGENTS.md"
assert grep -qF 'init-repo --lifecycle alpha|beta|prod' "$repo/AGENTS.md"
assert grep -qF 'E_LIFECYCLE_MISSING' "$repo/AGENTS.md"
assert grep -qF 'W_PRE_PROD_MAJOR_CLAMPED' "$repo/RELEASING.md"
assert grep -qF 'backpack.json' "$repo/RELEASING.md"
assert grep -qF 'W_PRE_PROD_MAJOR_CLAMPED' "$repo/docs/designs/map-spec-v1.md"
assert grep -qF 'blast_radius' "$repo/docs/designs/map-spec-v1.md"
assert grep -qF 'docs/concepts.json' "$repo/docs/designs/map-spec-v1.md"

# #72: source and installed skills must gate both fresh and recovery paths.
for dir in "${core_dirs[@]}"; do
  qf="$dir/quest/SKILL.md" iq="$dir/induct-quest/SKILL.md" im="$dir/induct-map/SKILL.md"
  assert grep -qF '"prerequisites":' "$qf"
  assert grep -qF '"remediation":' "$qf"
  assert grep -qF '["bp3","tool","list","--format","json"]' "$qf"
  assert grep -qF '["margin","health"]' "$qf"
  assert grep -qF 'initialization or recovery' "$iq"
  assert grep -qF 'whole wave' "$im"
  for f in "$iq" "$im"; do
    assert awk '
      /bp3 q check <(quest|q)> --probe --format json/ { checked=1 }
      /bp3 q c |bp3 harness desk prepare --quest/ { if (!checked) exit 1; prepared=1 }
      END { if (!checked || !prepared) exit 1 }
    ' "$f"
  done
done

# map-shared-context skills.1: /map shared_context authoring & /induct-map wave-brief injection
for dir in "${core_dirs[@]}"; do
  mp="$dir/map/SKILL.md" im="$dir/induct-map/SKILL.md"
  assert grep -qF 'shared_context' "$mp"
  assert grep -qF 'diagrams[].lines' "$mp"
  assert grep -qF 'metadata' "$mp"
  assert grep -qF 'E_INVALID_SPEC' "$mp"
  assert grep -qF 'bp3 map r <slug>' "$im"
  assert grep -qF 'map.shared_context' "$im"
  assert grep -qF 'map.refs' "$im"
done

# jsonify-md-files-and-dry-with-pipelines skills.1: two-book JSON architecture
# (context.json + quest.json), Chapter pipeline (bp3 q check, e grade --rule-ids),
# quest.red-ink.json, docs/icebox/*.json, log.json, feedback.json, and mandatory
# per-chapter /red-ink sanity-check + red-chair invariant across sources and renders.
for dir in "${core_dirs[@]}"; do
  qf="$dir/quest/SKILL.md" ri="$dir/red-ink/SKILL.md" wd="$dir/warden/SKILL.md"
  ib="$dir/icebox/SKILL.md" mp="$dir/map/SKILL.md"
  iq="$dir/induct-quest/SKILL.md" im="$dir/induct-map/SKILL.md" ih="$dir/induct-human-in-loop/SKILL.md"
  assert grep -qF 'context.json' "$qf"
  assert grep -qF 'bp3 q check <quest>' "$qf"
  assert grep -qF 'feedback.json' "$qf"
  assert grep -qF 'docs/icebox/<date>-<slug>.json' "$qf"
  assert grep -qF 'quest.red-ink.json' "$ri"
  assert grep -qF 'bp3 q check <quest>' "$ri"
  assert grep -qF 'NEVER skip a chapter' "$ri"
  assert grep -qF 'sanity-check and red-chair EVERY chapter no matter what' "$ri"
  assert grep -qF 'context.json#chapters.rules' "$ri"
  assert grep -qF 'feedback.json' "$wd"
  assert grep -qF 'quest.red-ink.json' "$wd"
  assert grep -qF 'design_followup_unlanded' "$wd"
  assert grep -qF 'open_questions_survived' "$wd"
  assert grep -qF 'feedback_rollup' "$wd"
  assert grep -qF 'grade_rule_ids' "$wd"
  assert grep -qF 'docs/icebox/YYYY-MM-DD-<slug>.json' "$ib"
  assert grep -qF 'icebox.json' "$ib"
  assert grep -qF 'context.json' "$mp"
  assert grep -qF 'docs/icebox/*.json' "$mp"
  assert grep -qF 'bp3 q check <quest>' "$iq"
  assert grep -qF -- '--rule-ids' "$iq"
  assert grep -qF 'context.json#chapters.grading' "$iq"
  assert grep -qF 'scratchpad_entries' "$iq"
  assert grep -qF 'feedback.json' "$im"
  assert grep -qF 'context.json' "$im"
  # sqlite-runtime-and-maps skills.1: zero stale log.json or --partial references
  assert test -z "$(grep -nF 'log.json' "$qf" "$wd" "$iq" "$ih" || true)"
  assert test -z "$(grep -n -- '--partial' "$mp" "$im" "$ih" || true)"
done
for dir in "${dev_dirs[@]}"; do
  ub="$dir/using-bp3/SKILL.md"
  assert grep -qF 'context.json' "$ub"
  assert grep -qF 'bp3 q check <quest>' "$ub"
  assert grep -qF -- '--rule-ids' "$ub"
  assert grep -qF 'feedback.json' "$ub"
  assert test -z "$(grep -nF 'log.json' "$ub" || true)"
done
assert cmp -s "$repo/AGENTS.md" "$repo/CLAUDE.md"
assert grep -qF 'context.json' "$repo/AGENTS.md"
assert grep -qF 'bp3 q check <quest>' "$repo/AGENTS.md"
assert grep -qF -- '--rule-ids' "$repo/AGENTS.md"
assert grep -qF 'feedback.json' "$repo/AGENTS.md"
assert grep -qF 'bp3 map start|unlock|merged|wave-pass|cancel' "$repo/AGENTS.md"
assert grep -qF 'desk list [--quest <q>] [--all]' "$repo/AGENTS.md"
assert test -z "$(grep -nF 'log.json' "$repo/AGENTS.md" "$repo/CLAUDE.md" || true)"
assert test -z "$(grep -n -- '--partial' "$repo/AGENTS.md" "$repo/CLAUDE.md" || true)"
assert grep -qF 'docs/icebox/YYYY-MM-DD-<slug>.json' "$repo/docs/icebox/README.md"

# Ticket #22: induct-map reads execution.gate from bp3 config / backpack.json,
# falling back to make check-full only when unset.
for dir in "${core_dirs[@]}"; do
  im="$dir/induct-map/SKILL.md"
  assert grep -qF 'repo_config.execution.gate' "$im"
  assert grep -qF 'backpack.json` `execution.gate`' "$im"
  assert grep -qF 'falling back to `make check-full` only when' "$im"
done

# retire-legacy-md-and-convert-to-json skills.1: strictly JSON-only bp3 books with zero legacy .md compat or --scaffold drift
legacy_pat='QUEST\.md|NODE\.md|LOG\.md|FEEDBACK\.md|ICEBOX\.md|GRADING\.md|CONSTRAINTS\.md|CONTEXT\.md|docs/concepts\.json|--scaffold|red-ink\.md'
for dir in "${core_dirs[@]}"; do
  # The one private pickup log is not legacy Quest Book state.
  for file in "$dir"/*/SKILL.md; do
    if [ "$file" = "$dir/pitch/SKILL.md" ]; then
      assert test -z "$(awk '{gsub(/[.]bp3\/pitches\/<id>\/LOG[.]md|quest[.]md,LOG[.]md,[.]publish|note=[$]dir\/LOG[.]md/, ""); print}' "$file" | grep -E "$legacy_pat" || true)"
    else
      assert test -z "$(grep -nE "$legacy_pat" "$file" || true)"
    fi
  done
done
for dir in "${dev_dirs[@]}"; do
  assert test -z "$(grep -rnE "$legacy_pat" "$dir/using-bp3/SKILL.md" || true)"
done
assert test -z "$(grep -nE "$legacy_pat" "$repo/AGENTS.md" "$repo/CLAUDE.md" "$repo/docs/icebox/README.md" || true)"

# craft-chapter-and-specialist-graders skills.1: design-first chapters.craft ordering in
# /quest and /red-ink, configurable execution.graders parallel specialist fan-out in /induct-quest,
# and brief --role across using-bp3 + AGENTS.md/CLAUDE.md.
for dir in "${core_dirs[@]}"; do
  qf="$dir/quest/SKILL.md" ri="$dir/red-ink/SKILL.md"
  iq="$dir/induct-quest/SKILL.md"
  assert grep -qF 'context.json#chapters.craft' "$qf"
  assert grep -qF 'Inputs & Outputs and BEFORE Data -> State -> Functions -> Layout -> Names -> Concepts -> Plan' "$qf"
  assert grep -qF 'repo_config.execution.graders' "$qf"
  assert grep -qF 'context.json#chapters.craft' "$ri"
  assert grep -qF 'Design-first craft gate' "$ri"
  assert grep -qF 'Internals: data -> state -> functions -> layout -> names -> concepts -> Plan (nodes)' "$ri"
  assert grep -qF 'repo_config.execution.graders' "$iq"
  assert grep -qF 'backpack.json#execution.graders' "$iq"
  assert grep -qF 'brief --role <role> --desk <grade desk path>' "$iq"
  assert grep -qF '`correctness` | `craft` | `red-chair`' "$iq"
  assert grep -qF 'Parallel specialist fan-out' "$iq"
  assert grep -qF 'Single aggregated cast' "$iq"
  assert grep -qF 'context.json#chapters.craft' "$iq"
done
for dir in "${dev_dirs[@]}"; do
  ub="$dir/using-bp3/SKILL.md"
  assert grep -qF 'context.json#chapters.craft' "$ub"
  assert grep -qF 'backpack.json#execution.graders' "$ub"
  assert grep -qF -- '--role correctness|craft|red-chair' "$ub"
done
assert cmp -s "$repo/AGENTS.md" "$repo/CLAUDE.md"
assert grep -qF 'chapters: { terms, rules, grading, craft, claims }' "$repo/AGENTS.md"
assert grep -qF 'execution.graders' "$repo/AGENTS.md"
assert grep -qF -- 'brief [--role correctness|craft|red-chair]' "$repo/AGENTS.md"

# quest-chapters-and-node-ledger skills.1: unified chapters.nodes[], depth-2 node.chapters
# (no nested nodes), ledger-projected revisions[]/grades[], and retired state.yaml.
for dir in "${core_dirs[@]}"; do
  assert test -z "$(grep -rn 'state\.yaml' "$dir"/*/SKILL.md || true)"
  qf="$dir/quest/SKILL.md" ri="$dir/red-ink/SKILL.md" wd="$dir/warden/SKILL.md"
  assert grep -qF 'chapters.nodes[]' "$qf"
  assert grep -qF 'node.chapters' "$qf"
  assert grep -qF 'nested `node.chapters.nodes` is forbidden' "$qf"
  assert grep -qF '"data_models"' "$qf"
  assert grep -qF '"failure_modes"' "$qf"
  assert grep -qF 'revisions[]' "$qf"
  assert grep -qF 'chapters: { nodes, shape, scope, contract, design, decisions, red_chair }' "$ri"
  assert grep -qF 'quest.json#chapters.nodes[]' "$wd"
done
for dir in "${dev_dirs[@]}"; do
  ub="$dir/using-bp3/SKILL.md"
  assert test -z "$(grep -n 'state\.yaml' "$ub" || true)"
  assert grep -qF 'chapters.nodes[]' "$ub"
  assert grep -qF 'node.chapters' "$ub"
  assert grep -qF 'revisions[]' "$ub"
  assert grep -qF 'grades[]' "$ub"
done
assert test -z "$(grep -rn 'state\.yaml' "$repo/skills" "$repo/AGENTS.md" "$repo/CLAUDE.md" || true)"
assert grep -qF 'chapters: { nodes, shape, scope, contract, design, decisions, red_chair }' "$repo/AGENTS.md"
assert grep -qF 'revisions[]' "$repo/AGENTS.md"
assert grep -qF 'grades[]' "$repo/AGENTS.md"

# fast-induct-levers skills.1: /tmp/bp3-desks default, 1-shot --prepare-desk / --prepare-grades /
# --release-desk / brief --out prompt_stub, inverted coder inner loop vs parallel cold correctness verifier,
# once-per-quest metrics scrape, zero flash_lite default recommendation, coarser 2-4 node DAG guidance,
# and frozen parallel-coder-subworkers icebox sketch.
for dir in "${core_dirs[@]}"; do
  iq="$dir/induct-quest/SKILL.md"
  im="$dir/induct-map/SKILL.md" qf="$dir/quest/SKILL.md"
  assert grep -qF '/tmp/bp3-desks/' "$iq"
  assert grep -qF -- '--prepare-desk' "$iq"
  assert grep -qF -- '--prepare-grades' "$iq"
  assert grep -qF -- '--release-desk' "$iq"
  assert grep -qF 'prompt_stub' "$iq"
  assert grep -qF 'fast inner loop' "$iq"
  assert grep -qF 'Measure once at quest end.' "$iq"
  assert test -z "$(grep -n 'flash_lite' "$iq" || true)"
  assert grep -qF -- '--prepare-desk --base map/<slug>' "$im"
  assert grep -qF '2–4 node wide DAGs' "$qf"
done
for dir in "${dev_dirs[@]}"; do
  ub="$dir/using-bp3/SKILL.md"
  assert grep -qF '/tmp/bp3-desks/' "$ub"
  assert grep -qF -- '--prepare-desk' "$ub"
  assert grep -qF -- '--prepare-grades' "$ub"
  assert grep -qF -- '--release-desk' "$ub"
  assert grep -qF 'prompt_stub' "$ub"
done
assert cmp -s "$repo/AGENTS.md" "$repo/CLAUDE.md"
assert grep -qF -- '--prepare-desk' "$repo/AGENTS.md"
assert grep -qF -- '--prepare-grades' "$repo/AGENTS.md"
assert grep -qF -- '--release-desk' "$repo/AGENTS.md"
assert grep -qF 'prompt_stub' "$repo/AGENTS.md"
assert test -f "$repo/docs/icebox/2026-12-04-parallel-coder-subworkers.json"
assert jq -e '.version == 1 and .status == "frozen" and .promoted == null' "$repo/docs/icebox/2026-12-04-parallel-coder-subworkers.json" >/dev/null

# sqlite-quest-store skills.1: bp3.sqlite quest/node/metrics truth, status-immutable
# quest.json, bp3 db check|backup|config, and bp3 db backup at landing in warden.
for dir in "${core_dirs[@]}"; do
  qf="$dir/quest/SKILL.md" wd="$dir/warden/SKILL.md"
  iq="$dir/induct-quest/SKILL.md" ih="$dir/induct-human-in-loop/SKILL.md" nm="$dir/naming/SKILL.md"
  assert grep -qF 'bp3.sqlite' "$qf"
  assert grep -qF 'status-immutable' "$qf"
  assert grep -qF 'bp3 db backup' "$wd"
  assert grep -qF 'bp3.sqlite' "$wd"
  assert test -z "$(grep -nE 'ledger\.jsonl|metrics\.jsonl' "$iq" "$ih" "$nm" || true)"
done
for dir in "${dev_dirs[@]}"; do
  ub="$dir/using-bp3/SKILL.md"
  assert grep -qF 'bp3.sqlite' "$ub"
  assert grep -qF 'bp3 db check' "$ub"
  assert grep -qF 'bp3 db backup' "$ub"
  assert grep -qF 'bp3 db config' "$ub"
done
assert grep -qF 'bp3 db backup' "$repo/AGENTS.md"
assert grep -qF 'bp3 db backup' "$repo/completions/_bp3"
assert grep -qF 'bp3.sqlite' "$repo/context.json"

# planning-passes-and-simplifier skills.1: planning skills invoke bp3 pass render,
# explicit planning.passes + execution.{gate,graders}, zero stale grade.{gate,roles},
# and concise line budgets (red-ink <= 200L, quest <= 180L).
for dir in "${core_dirs[@]}"; do
  qf="$dir/quest/SKILL.md" mf="$dir/map/SKILL.md" ri="$dir/red-ink/SKILL.md" nm="$dir/naming/SKILL.md"
  assert grep -qF 'bp3 pass render quest --stage entry' "$qf"
  assert grep -qF 'bp3 pass render quest --stage exit' "$qf"
  assert grep -qF 'planning.passes' "$qf"
  assert grep -qF 'bp3 pass render map --stage entry' "$mf"
  assert grep -qF 'bp3 pass render map --stage exit' "$mf"
  assert grep -qF 'planning.passes' "$mf"
  assert grep -qF 'bp3 pass render red-ink --stage entry' "$ri"
  assert grep -qF 'bp3 pass render red-ink --stage exit' "$ri"
  assert grep -qF 'planning.passes' "$ri"
  assert grep -qF 'bp3 pass' "$nm"
  assert test -z "$(grep -rnE 'grade\.roles|grade\.gate' "$dir"/*/SKILL.md || true)"
done
for dir in "${dev_dirs[@]}"; do
  ub="$dir/using-bp3/SKILL.md"
  assert grep -qF 'bp3 pass render' "$ub"
  assert grep -qF 'planning.passes' "$ub"
  assert test -z "$(grep -nE 'grade\.roles|grade\.gate' "$ub" || true)"
done
assert grep -qF 'planning.passes' "$repo/AGENTS.md"
assert grep -qF 'bp3 pass list|render' "$repo/AGENTS.md"
assert test -z "$(grep -nE 'grade\.roles|grade\.gate' "$repo/AGENTS.md" "$repo/CLAUDE.md" || true)"
assert test "$(wc -l < "$repo/skills/red-ink/SKILL.md")" -le 200
assert test "$(wc -l < "$repo/skills/quest/SKILL.md")" -le 180

# map-wave-warden-and-q-approve skills.1 (Ticket #44): short approve alias surfaced in skills & AGENTS/CLAUDE
for dir in "${core_dirs[@]}"; do
  assert grep -qF 'bp3 q <quest> approve <node> --reason' "$dir/induct-quest/SKILL.md"
  assert grep -qF 'bp3 q <quest> approve <node> --reason' "$dir/induct-human-in-loop/SKILL.md"
done
for dir in "${dev_dirs[@]}"; do
  assert grep -qF 'bp3 q <quest> approve <node> --reason' "$dir/using-bp3/SKILL.md"
done
assert cmp -s "$repo/AGENTS.md" "$repo/CLAUDE.md"
assert grep -qF 'bp3 q <quest> approve <node> --reason' "$repo/AGENTS.md"
assert grep -qF 'e approve --reason' "$repo/AGENTS.md"

# red-ink-warden-accuracy skills.1 (Tickets #46, #47, #48): Slice 1 reality check & warden red-ink doc sync
for dir in "${core_dirs[@]}"; do
  assert grep -qF 'downstream_dependents' "$dir/red-ink/SKILL.md"
  assert grep -qF 'existing_overlap' "$dir/red-ink/SKILL.md"
  assert grep -qF '1-line Reality Check' "$dir/red-ink/SKILL.md"
  assert grep -qF '[simplification-cut]' "$dir/warden/SKILL.md"
  assert grep -qF '/auto-red-ink' "$dir/warden/SKILL.md"
done
assert test "$(wc -l < "$repo/skills/red-ink/SKILL.md")" -le 200

# craft-mental-model-vocab skills.1 (Ticket #41): architectural mental models in naming + inline quest/red-ink pointers
for dir in "${core_dirs[@]}"; do
  nm="$dir/naming/SKILL.md" qf="$dir/quest/SKILL.md" ri="$dir/red-ink/SKILL.md"
  assert grep -qF '## Architectural mental models' "$nm"
  assert grep -qF 'looper' "$nm"
  assert grep -qF 'tick()' "$nm"
  assert grep -qF 'controller' "$nm"
  assert grep -qF 'control plane' "$nm"
  assert grep -qF 'Pending -> Firing -> Resolved' "$nm"
  assert grep -qF 'using-bp3' "$nm"
  assert test -z "$(grep -nF 'ordinary code identifiers with no bp3 meaning' "$nm" || true)"
  assert grep -qF 'architectural mental models' "$qf"
  assert grep -qF 'architectural mental models' "$ri"
done
assert test "$(wc -l < "$repo/skills/quest/SKILL.md")" -le 180
assert test "$(wc -l < "$repo/skills/red-ink/SKILL.md")" -le 200

# pi-install-and-skills install.1: --harness=pi delivers extensions/bp3/ into $BP3_GLOBAL_HOME/.pi/agent/extensions/bp3/
pi_only_home="$work/pi-only-home"
claude_only_home="$work/claude-only-home"
BP3_GLOBAL_HOME="$pi_only_home" BP3_SELF_ROOT="$repo" "$BP3_Q_BIN" skills install --global --harness=pi >/dev/null
for f in package.json index.ts fsm.ts statusline.ts ask.ts hooks.ts subagent.ts tiers.ts goal.ts review.ts; do
  assert test -f "$pi_only_home/.pi/agent/extensions/bp3/$f"
done
assert jq -e '.pi.extensions == ["./index.ts", "./subagent.ts", "./goal.ts"]' "$pi_only_home/.pi/agent/extensions/bp3/package.json" >/dev/null
BP3_GLOBAL_HOME="$claude_only_home" BP3_SELF_ROOT="$repo" "$BP3_Q_BIN" skills install --global --harness=claude >/dev/null
assert test ! -e "$claude_only_home/.pi/agent/extensions/bp3"

# llm-tool-domain skills.1: domain="llm-tool" and bp3 tool list|teach|install|check documented
# across quest, red-ink, using-bp3 (+ local dev renders), and byte-identical AGENTS.md/CLAUDE.md.
for dir in "${core_dirs[@]}"; do
  qf="$dir/quest/SKILL.md" ri="$dir/red-ink/SKILL.md"
  assert grep -qF 'domain="llm-tool"' "$qf"
  assert grep -qF 'bp3 tool teach' "$qf"
  assert grep -qF 'domain="llm-tool"' "$ri"
  assert grep -qF 'bp3 tool check' "$ri"
done
for dir in "${dev_dirs[@]}"; do
  ub="$dir/using-bp3/SKILL.md"
  assert grep -qF -- '--domain llm-tool' "$ub"
  assert grep -qF 'bp3 tool list' "$ub"
  assert grep -qF 'bp3 tool teach' "$ub"
  assert grep -qF 'bp3 tool install' "$ub"
  assert grep -qF 'bp3 tool check' "$ub"
done
assert cmp -s "$repo/AGENTS.md" "$repo/CLAUDE.md"
assert grep -qF -- '--domain llm-tool' "$repo/AGENTS.md"
assert grep -qF 'bp3 tool list|teach|install|check' "$repo/AGENTS.md"
assert test "$(wc -l < "$repo/skills/quest/SKILL.md")" -le 180
assert test "$(wc -l < "$repo/skills/red-ink/SKILL.md")" -le 200

# web-automation-domain skills.1: composable domains + web-automation documented across skills and AGENTS.md/CLAUDE.md
for dir in "${core_dirs[@]}"; do
  assert grep -qF 'web-automation' "$dir/quest/SKILL.md"
  assert grep -qF 'web-automation' "$dir/red-ink/SKILL.md"
done
for dir in "${dev_dirs[@]}"; do
  assert grep -qF -- '--domain web-automation' "$dir/using-bp3/SKILL.md"
done
assert grep -qF -- '--domain web-automation' "$repo/AGENTS.md"

# induct-yolo-default-and-statusbar (Tickets #65, #63, #60):
# unattended-by-default /induct, induct-human-in-loop overlay, post-/red-ink /compact, eager follow-ups
assert test -f "$repo/skills/induct-human-in-loop/SKILL.md"
assert grep -qF 'name: induct-human-in-loop' "$repo/skills/induct-human-in-loop/SKILL.md"
assert grep -qF 'induct-human-in-loop' "$repo/skills/induct/SKILL.md"
assert grep -qF 'unattended no-human rails are the default' "$repo/skills/induct/SKILL.md"
assert grep -qF 'Pre-flight & boundary compaction (Tickets #39, #60, #73)' "$repo/skills/induct-quest/SKILL.md"
assert grep -qF '/compact' "$repo/skills/induct-quest/SKILL.md"
assert grep -qF 'Ticket #63' "$repo/skills/induct-quest/SKILL.md"
assert grep -qF 'Eagerly apply concrete follow-ups' "$repo/skills/warden/SKILL.md"
assert grep -qF 'Ticket #63' "$repo/skills/warden/SKILL.md"

# bp3-registry skills.1: bp3 registry, provides[]/requires[], deployment.targets[], and bp3 release --no-deploy
# documented across using-bp3 (+ local dev renders) and byte-identical AGENTS.md/CLAUDE.md.
for dir in "${dev_dirs[@]}"; do
  ub="$dir/using-bp3/SKILL.md"
  assert grep -qF 'bp3 registry list' "$ub"
  assert grep -qF 'bp3 registry find' "$ub"
  assert grep -qF 'bp3 registry status' "$ub"
  assert grep -qF 'bp3 registry up' "$ub"
  assert grep -qF 'bp3 registry rollback' "$ub"
  assert grep -qF 'bp3 registry history' "$ub"
  assert grep -qF 'provides[]' "$ub"
  assert grep -qF 'requires[]' "$ub"
  assert grep -qF 'deployment.targets[]' "$ub"
  assert grep -qF -- '--no-deploy' "$ub"
done
assert cmp -s "$repo/AGENTS.md" "$repo/CLAUDE.md"
assert grep -qF 'bp3 registry list|find|status|up|rollback|history' "$repo/AGENTS.md"
assert grep -qF 'bp3 tool list|teach|install|check' "$repo/AGENTS.md"
assert grep -qF -- '--no-deploy' "$repo/AGENTS.md"

# Ticket #68: quest & red-ink require a trailing human-actor node for external accounts/webhooks/channels/secrets/host config
for dir in "${core_dirs[@]}"; do
  assert grep -qF 'require a trailing `human-actor` node' "$dir/quest/SKILL.md"
  assert grep -qF 'host-side config keys' "$dir/quest/SKILL.md"
  assert grep -qF 'require a trailing `human-actor` node' "$dir/red-ink/SKILL.md"
  assert grep -qF 'host-side config keys' "$dir/red-ink/SKILL.md"
done

# auto-close-tickets-on-release skills.1: closes_tickets documented in quest and using-bp3 (+ local renders)
for dir in "${core_dirs[@]}"; do
  assert grep -qF 'closes_tickets' "$dir/quest/SKILL.md"
done
for dir in "${dev_dirs[@]}"; do
  assert grep -qF 'closes_tickets' "$dir/using-bp3/SKILL.md"
  assert grep -qF 'W_TICKET_CLOSE_FAILED' "$dir/using-bp3/SKILL.md"
done

# rich-web-ui-domain skills.1: rich-web-ui documented across quest, red-ink, using-bp3 (+ renders), and AGENTS.md/CLAUDE.md
for dir in "${core_dirs[@]}"; do
  assert grep -qF 'rich-web-ui' "$dir/quest/SKILL.md"
  assert grep -qF 'rich-web-ui' "$dir/red-ink/SKILL.md"
done
for dir in "${dev_dirs[@]}"; do
  assert grep -qF -- '--domain rich-web-ui' "$dir/using-bp3/SKILL.md"
done
assert grep -qF -- '--domain rich-web-ui' "$repo/AGENTS.md"

# ui-wireframes-and-mobile-first skills.1 (Tickets #83, #84, #86, #87): Slice 1 ASCII UI wireframe,
# optional mockup.html, mobile-first breakpoints, expert-ui dispatch, and craft.explicit-over-implicit
for dir in "${core_dirs[@]}"; do
  qf="$dir/quest/SKILL.md" ri="$dir/red-ink/SKILL.md"
  assert grep -qF 'ASCII UI wireframe' "$qf"
  assert grep -qF 'mockup.html' "$qf"
  assert grep -qF 'mobile-first' "$qf"
  assert grep -qF 'expert-ui' "$qf"
  assert grep -qF 'craft.explicit-over-implicit' "$qf"
  assert grep -qF 'ASCII UI wireframe' "$ri"
  assert grep -qF 'mockup.html' "$ri"
  assert grep -qF 'mobile-first' "$ri"
  assert grep -qF 'expert-ui' "$ri"
  assert grep -qF 'craft.explicit-over-implicit' "$ri"
done
assert test "$(wc -l < "$repo/skills/quest/SKILL.md")" -le 180
assert test "$(wc -l < "$repo/skills/red-ink/SKILL.md")" -le 200

# db-schema-guard-and-warden-hygiene skills.1 (Tickets #39, #60, #73): unified post-/red-ink,
# post-/red-chair, and node_fin compaction checkpoints in global core skill induct-quest
for dir in "${core_dirs[@]}"; do
  iq="$dir/induct-quest/SKILL.md"
  assert grep -qF 'Pre-flight & boundary compaction (Tickets #39, #60, #73)' "$iq"
  assert grep -qF '/red-ink' "$iq"
  assert grep -qF '/red-chair' "$iq"
  assert grep -qF 'node_fin' "$iq"
  assert grep -qF 'scratchpad read --active --format md' "$iq"
done

# bp3-log skills.1: bp3 log documented across using-bp3 (+ local dev renders) and byte-identical AGENTS.md/CLAUDE.md
for dir in "${dev_dirs[@]}"; do
  ub="$dir/using-bp3/SKILL.md"
  assert grep -qF 'bp3 log' "$ub"
  assert grep -qF 'BP3_LOG_GIT_TIMEOUT_S' "$ub"
  assert grep -qF -- '--milestones' "$ub"
  assert grep -qF -- '--mine' "$ub"
  assert grep -qF -- 'auto-format (`table` on TTY stdout, `json` on pipe/redirect)' "$ub"
done
assert cmp -s "$repo/AGENTS.md" "$repo/CLAUDE.md"
assert grep -qF './bin/bp3 log' "$repo/AGENTS.md"
assert grep -qF 'src/log/' "$repo/AGENTS.md"

# stacked-maps-checks-and-resume-delta skills.1 (Tickets #124, #132, #134):
# q check --file + digest, chapter.embedded_owner_signoff, and human resume --commit baselines
for dir in "${core_dirs[@]}"; do
  ri="$dir/red-ink/SKILL.md" iq="$dir/induct-quest/SKILL.md"
  assert grep -qF 'bp3 q check <quest> [--file <path>]' "$ri"
  assert grep -qF 'chapter.embedded_owner_signoff' "$ri"
  assert grep -qF 'bp3 q check <quest> [--file <path>]' "$iq"
  assert grep -qF 'e resume --commit <sha>' "$iq"
  assert grep -qF 'Signed scope delta' "$iq"
done
for dir in "${dev_dirs[@]}"; do
  ub="$dir/using-bp3/SKILL.md"
  assert grep -qF './bin/bp3 q check <quest> [--file <path>]' "$ub"
  assert grep -qF 'chapter.embedded_owner_signoff' "$ub"
  assert grep -qF 'e resume --commit <sha>' "$ub"
  assert grep -qF 'Signed scope delta' "$ub"
done

# pi-metrics-scrape-fidelity skills.1 (Tickets #108, #109, #110, #113, #114):
# cycle-aware coverage/partial_grades, role_joins[].reason, missing_verdict retries, and PI_SESSION_ID binding
for dir in "${core_dirs[@]}"; do
  iq="$dir/induct-quest/SKILL.md"
  assert grep -qF 'missing_verdict: true' "$iq"
  assert grep -qF 'empty_verdict' "$iq"
  assert grep -qF 'role_joins[].reason' "$iq"
  assert grep -qF 'partial_grades' "$iq"
  assert grep -qF 'PI_SESSION_ID' "$iq"
done
for dir in "${dev_dirs[@]}"; do
  ub="$dir/using-bp3/SKILL.md"
  assert grep -qF 'partial_grades' "$ub"
  assert grep -qF 'role_joins[].reason' "$ub"
  assert grep -qF 'empty_verdict' "$ub"
  assert grep -qF 'PI_SESSION_ID' "$ub"
  assert grep -qF 'grade.role.<role>' "$ub"
done

# owner-approvals-and-release-ack skills.1 (Tickets #121, #122, #131):
# compact bp3 q approve --show/--expect-seq/--commit, chat-LGTM release preview_digest +
# --ack-session/--ack-step/--preview-digest + worktree_blockers[], and paste-safe Bash blocks.
for dir in "${core_dirs[@]}"; do
  iq="$dir/induct-quest/SKILL.md"
  im="$dir/induct-map/SKILL.md"
  ih="$dir/induct-human-in-loop/SKILL.md"
  wd="$dir/warden/SKILL.md"
  assert grep -qF 'bp3 q approve --show' "$iq"
  assert grep -qF -- '--expect-seq' "$iq"
  assert grep -qF 'preview_digest' "$iq"
  assert grep -qF 'worktree_blockers[]' "$iq"
  assert grep -qF -- '--ack-session' "$iq"
  assert grep -qF 'bp3 q approve --show' "$im"
  assert grep -qF 'preview_digest' "$im"
  assert grep -qF 'worktree_blockers[]' "$im"
  assert grep -qF -- '--ack-session' "$im"
  assert grep -qF 'bp3 q approve --show' "$ih"
  assert grep -qF -- '--expect-seq' "$ih"
  assert grep -qF -- '--ack-session' "$ih"
  assert grep -qF 'preview_digest' "$wd"
  assert grep -qF 'worktree_blockers[]' "$wd"
  assert grep -qF -- '--ack-session' "$wd"
  assert grep -qF -- '--ack-step' "$wd"
  assert grep -qF -- '--preview-digest' "$wd"
  assert grep -qF 'release_acks' "$wd"
done
for dir in "${dev_dirs[@]}"; do
  ub="$dir/using-bp3/SKILL.md"
  assert grep -qF 'bp3 q approve --show' "$ub"
  assert grep -qF -- '--expect-seq' "$ub"
  assert grep -qF 'preview_digest' "$ub"
  assert grep -qF 'worktree_blockers[]' "$ub"
  assert grep -qF -- '--ack-session' "$ub"
  assert grep -qF -- '--ack-step' "$ub"
  assert grep -qF -- '--preview-digest' "$ub"
  assert grep -qF 'release_acks' "$ub"
  assert grep -qF 'schema v6' "$ub"
done
assert cmp -s "$repo/AGENTS.md" "$repo/CLAUDE.md"
assert grep -qF 'release_acks' "$repo/AGENTS.md"
assert grep -qF 'schema v6' "$repo/AGENTS.md"
assert grep -qF './bin/bp3 q approve [<quest> [<node>]]' "$repo/AGENTS.md"
assert grep -qF -- '--ack-session <id> --ack-step <n> --preview-digest <hex>' "$repo/AGENTS.md"

# cli-output-standard skills.1 (Tickets #123, #129):
# TTY-table / piped-JSON / --format table|list|json convention + migration note,
# three-point release-version provenance check, and external expert-cli handoff checklist.
for dir in "${core_dirs[@]}"; do
  wd="$dir/warden/SKILL.md"
  ib="$dir/icebox/SKILL.md"
  assert grep -qF 'Three-point release-version provenance check (#129)' "$wd"
  assert grep -qF 'bp3-yap-skills/skills/expert-cli/SKILL.md' "$wd"
  assert grep -qF 'bp3 harness desk list --format json' "$ib"
done
for dir in "${dev_dirs[@]}"; do
  ub="$dir/using-bp3/SKILL.md"
  assert grep -qF 'Standardized CLI output convention & script migration (#123)' "$ub"
  assert grep -qF 'Unix.isatty Unix.stdout' "$ub"
  assert grep -qF -- '--format json|table|list' "$ub"
  assert grep -qF 'Release-version provenance (#129)' "$ub"
  assert grep -qF 'bp3-yap-skills/skills/expert-cli/SKILL.md' "$ub"
done
assert grep -qF 'Standardized CLI output (#123)' "$repo/AGENTS.md"
assert grep -qF 'Three-point release-version provenance (#129)' "$repo/AGENTS.md"
assert grep -qF 'bp3-yap-skills/skills/expert-cli/SKILL.md' "$repo/AGENTS.md"
assert grep -qF './bin/bp3 harness desk list [--quest <q>] [--all] [--format json|table|list]' "$repo/AGENTS.md"

# Deterministic lint for Ticket #131: every fenced bash/sh human command block in skills/
# must have zero trailing spaces after `\`, `!` strictly on line 1, `\` on every non-final
# line so it pastes as one single command, and valid `bash -n` syntax.
check_paste_safe_skill_blocks() {
  local md="$1" min_blocks="${2:-0}"
  local in_fence=0 block="" found=0 line trimmed
  validate_one_block() {
    local b="$1"
    if ! printf '%s\n' "$b" | grep -Eq '(bp3[[:space:]]+q[[:space:]]+(approve|.*e[[:space:]]+resume)|bp3[[:space:]]+map[[:space:]]+unlock|bp3[[:space:]]+release)'; then
      return 0
    fi
    found=$((found + 1))
    local -a lines=()
    local l
    while IFS= read -r l; do
      [ -z "$l" ] && continue
      [[ "$l" =~ ^[[:space:]]*# ]] && continue
      lines+=("$l")
    done <<< "$b"
    local n="${#lines[@]}" i
    [ "$n" -gt 0 ] || { echo "$md: empty human command block" >&2; return 1; }
    for ((i = 0; i < n; i++)); do
      l="${lines[$i]}"
      if [[ "$l" =~ \\[[:space:]]+$ ]]; then
        echo "$md: trailing whitespace after backslash: $l" >&2
        return 1
      fi
      if [ "$i" -gt 0 ] && [[ "$l" =~ ^[[:space:]]*! ]]; then
        echo "$md: Pi bang (!) allowed only on line 1: $l" >&2
        return 1
      fi
      if [ "$i" -lt $((n - 1)) ] && [[ "$l" != *\\ ]]; then
        echo "$md: non-final line missing trailing backslash: $l" >&2
        return 1
      fi
    done
    if ! bash -n <<< "$b" 2>/dev/null; then
      echo "$md: bash -n syntax check failed on fenced block" >&2
      return 1
    fi
    return 0
  }
  while IFS= read -r line || [ -n "$line" ]; do
    trimmed="${line#"${line%%[![:space:]]*}"}"
    if [ "$in_fence" -eq 0 ]; then
      if [[ "$trimmed" =~ ^\`\`\`(bash|sh)[[:space:]]*$ ]]; then
        in_fence=1
        block=""
      fi
    else
      if [[ "$trimmed" == '```' ]]; then
        in_fence=0
        validate_one_block "$block" || return 1
        block=""
      else
        if [ -z "$block" ]; then block="$line"; else block="$block"$'\n'"$line"; fi
      fi
    fi
  done < "$md"
  if [ "$found" -lt "$min_blocks" ]; then
    echo "$md: expected at least $min_blocks paste-safe human command blocks, found $found" >&2
    return 1
  fi
  return 0
}

for md in "$repo"/skills/*/SKILL.md; do
  assert check_paste_safe_skill_blocks "$md" 0
done
for id in induct-quest induct-map induct-human-in-loop warden using-bp3; do
  assert check_paste_safe_skill_blocks "$repo/skills/$id/SKILL.md" 1
done

# Negative proofs for paste-safe lint: trailing space after `\`, `!` on line 2, split lines
printf '```bash\n! BP3_DECIDER=human bp3 q approve \\ \n  --reason "bad"\n```\n' > "$work/bad-trail.md"
rejects check_paste_safe_skill_blocks "$work/bad-trail.md" 1
printf '```bash\n! BP3_DECIDER=human bp3 q approve \\\n! --reason "bad"\n```\n' > "$work/bad-bang.md"
rejects check_paste_safe_skill_blocks "$work/bad-bang.md" 1
printf '```bash\n! BP3_DECIDER=human bp3 q approve\n  --reason "split"\n```\n' > "$work/bad-split.md"
rejects check_paste_safe_skill_blocks "$work/bad-split.md" 1

# alpha-lifecycle-move-fast skills.1 (Ticket #136): MOVE FAST breaking-change default,
# ship-before-dogfooding via installed command, single-shot authorized push/release without
# temp-desk owner smoke or optional migration blockers, explicit unrun live checks, and
# preserved beta/prod + destructive-change owner approvals (with line caps intact).
for dir in "${core_dirs[@]}"; do
  qf="$dir/quest/SKILL.md"
  ri="$dir/red-ink/SKILL.md"
  iq="$dir/induct-quest/SKILL.md"
  wd="$dir/warden/SKILL.md"
  assert grep -qF 'MOVE FAST' "$qf"
  assert grep -qF 'simplest breaking change' "$qf"
  assert grep -qF '## Breaking changes' "$qf"
  assert grep -qF 'destructive data/config' "$qf"
  assert grep -qF 'MOVE FAST' "$ri"
  assert grep -qF 'simplest breaking change' "$ri"
  assert grep -qF 'installed command' "$ri"
  assert grep -qF 'destructive data/config' "$ri"
  assert grep -qF 'temp-desk owner smoke tests' "$iq"
  assert grep -qF 'installed command' "$iq"
  assert grep -qF 'unrun live checks' "$iq"
  assert grep -qF 'never marked complete by release' "$iq"
  assert grep -qF 'destructive data/config' "$iq"
  assert grep -qF 'Alpha MOVE FAST' "$wd"
  assert grep -qF 'temp-desk owner smoke' "$wd"
  assert grep -qF 'installed command' "$wd"
  assert grep -qF 'unrun live checks' "$wd"
  assert grep -qF 'never mark them complete by release' "$wd"
  assert grep -qF 'destructive data/config' "$wd"
done
assert test "$(wc -l < "$repo/skills/quest/SKILL.md")" -le 180
assert test "$(wc -l < "$repo/skills/red-ink/SKILL.md")" -le 200

# Ticket #143: BP3_DECIDER=human-lgtm-from-llm-session documented across skills & AGENTS/CLAUDE
for dir in "${core_dirs[@]}"; do
  assert grep -qF 'human-lgtm-from-llm-session' "$dir/induct-quest/SKILL.md"
  assert grep -qF 'human-lgtm-from-llm-session' "$dir/induct-human-in-loop/SKILL.md"
  assert grep -qF 'human-lgtm-from-llm-session' "$dir/induct-map/SKILL.md"
  assert grep -qF 'human-lgtm-from-llm-session' "$dir/quest/SKILL.md"
done
for dir in "${dev_dirs[@]}"; do
  assert grep -qF 'human-lgtm-from-llm-session' "$dir/using-bp3/SKILL.md"
done
assert grep -qF 'human-lgtm-from-llm-session' "$repo/AGENTS.md"
assert grep -qF 'human-lgtm-from-llm-session' "$repo/CLAUDE.md"

printf 'skills tests: ok (%s assertions)\n' "$checks"
