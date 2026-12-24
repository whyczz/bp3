#!/bin/bash
# Thin black-box CLI smoke for `bp3 skills` binary wiring, bash -n syntax of
# fenced skill command blocks, and induct-map jq decision policy.
# Full doc/skill contracts and Skills_io matrices live in test/unit/test_skills.ml.
# shellcheck disable=SC2016 # Literal JSON/jq expressions in fixtures.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-skills-smoke.XXXXXX")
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

# 1. Real binary frontmatter check across repo skill trees (positive + negative)
assert "$repo/bin/bp3" skills check --frontmatter "$repo/skills" "$repo/.pi/skills" "$repo/.agents/skills" "$repo/.claude/skills" >/dev/null
mkdir -p "$work/bad-skills/broken"
printf -- '---\nname: broken\ndescription: unquoted: colon\n---\nbody\n' > "$work/bad-skills/broken/SKILL.md"
rejects "$repo/bin/bp3" skills check --frontmatter "$work/bad-skills"

# 2. Real binary install + check + prune-local smoke on a temp repo
root="$work/proj"
mkdir -p "$root/src/quest" "$root/bin"
cp "$repo/bin/bp3" "$root/bin/"
cp -R "$repo/skills" "$root/"
touch "$root/src/quest/main.ml"
git -C "$root" init -q -b main
BP3_TARGET="$root" BP3_SELF_ROOT="$root" "$root/bin/bp3" skills install --harness=all >/dev/null
assert jq -e '.ok == true and .skills_checked > 0' <<< "$(BP3_TARGET="$root" BP3_SELF_ROOT="$root" "$root/bin/bp3" skills check)" >/dev/null
assert test -f "$work/home/.gemini/config/skills/induct/SKILL.md"
assert test -f "$root/.pi/skills/using-bp3/SKILL.md"
assert test ! -e "$root/.pi/skills/induct"

host="$work/host"
mkdir -p "$host/.agents/skills/quest"
git -C "$host" init -q -b master
printf -- '---\nname: quest\ndescription: old\n---\n<!-- GENERATED from skills/quest/SKILL.md by: bp3 skills install --harness=agy. Edit the source, then re-run. -->\nold\n' > "$host/.agents/skills/quest/SKILL.md"
assert jq -e '.ok == true and .mode == "host" and (.pruned_skills | length) == 1' <<< "$(BP3_TARGET="$host" "$repo/bin/bp3" skills prune-local)" >/dev/null
assert test ! -e "$host/.agents/skills/quest"

# 3. bash -n syntax check on every fenced bash/sh human-command block in skills/
for md in "$repo"/skills/*/SKILL.md; do
  in_fence=0; block=""
  while IFS= read -r line || [ -n "$line" ]; do
    trimmed="${line#"${line%%[![:space:]]*}"}"
    if [ "$in_fence" -eq 0 ]; then
      if [[ "$trimmed" =~ ^\`\`\`(bash|sh)[[:space:]]*$ ]]; then in_fence=1; block=""; fi
    elif [[ "$trimmed" == '```' ]]; then
      in_fence=0
      if printf '%s\n' "$block" | grep -Eq '(bp3[[:space:]]+q[[:space:]]+(approve|.*e[[:space:]]+resume)|bp3[[:space:]]+map[[:space:]]+unlock|bp3[[:space:]]+release)'; then
        assert bash -n <<< "$block"
      fi
      block=""
    else
      block="${block:+$block$'\n'}$line"
    fi
  done < "$md"
done

# 4. Execute induct-map's embedded jq wave-decision policy against real jq (full 13-case matrix)
policy=$(awk '/^```jq$/ { inside=1; next } inside && /^```$/ { exit } inside' "$repo/skills/induct-map/SKILL.md")
assert test -n "$policy"
assert jq -en "def decide: ($policy);"'
  def green: {failed:false,required:[],ready_for_gate:true,verified:true,passed:false,one_wave:false};
  def saved: green + {passed:true,complete:false};
  def expect($v; $a): ($v | decide) == $a;
  expect(green; "pass") and
  expect(green + {advisory:["optional"]}; "pass") and
  expect(green + {resolved_conflicts:["src/learning/dune","src/cli/dispatch.ml"]}; "pass") and
  expect(saved + {resolved_conflicts:["src/learning/dune"]}; "continue") and
  expect(green + {required:["owner action"],ready_for_gate:false}; "handoff") and
  expect(green + {required:["contradictory contracts: q1 vs q2"],ready_for_gate:false}; "handoff") and
  expect(saved + {required:["required Warden decision"]}; "handoff") and
  expect(green + {required:["approve","unlock"],independent:true}; "handoff") and
  expect(green + {failed:true}; "stop") and
  expect(green + {verified:false}; "stop") and
  expect(green + {resolved_conflicts:["src/cli/dispatch.ml"],verified:false}; "stop") and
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

printf 'skills tests: ok (%s assertions)\n' "$checks"
