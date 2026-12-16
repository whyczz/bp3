#!/bin/bash
# Offline Pitch acceptance replay. Run after dune build src/quest/main.exe.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/../../../.." && pwd -P)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
export BP3_DB="$scratch/bp3.sqlite" BP3_GLOBAL_HOME="$scratch/home"
export BP3_TARGET="$scratch/target" BP3_COMPLETIONS_DIR="$scratch/comp"
unset BP3_ROOT
bp="$repo/bin/bp3"
slug=2026-12-15-frame-review
mkdir "$BP3_TARGET"
cd -P "$BP3_TARGET"
git init -q -b draft/demo
mkdir -p bin src/quest
touch bin/bp3 src/quest/main.ml
cp "$repo"/{backpack.json,context.json} .
git add .
git -c user.name=Test -c user.email=test@example.invalid commit -qm fixture

echo '$ bp3 skills install --harness=pi  # temporary home'
"$bp" skills install --harness=pi > "$scratch/install"
pitch="$BP3_GLOBAL_HOME/.pi/agent/skills/pitch/SKILL.md"
grep -x 'name: pitch' "$pitch"
awk '/^```bash$/ {inside=1; next} /^```$/ {inside=0} inside' "$pitch" > "$scratch/pitch.sh"
# shellcheck disable=SC1091
source "$scratch/pitch.sh"
echo '$ pitch_dir frames  # unignored host'
if pitch_dir frames; then exit 1; fi
echo 'Refused. Fixture owner explicitly ignores .bp3/ and retries.'
printf '.bp3/\n' > .gitignore
dir=$(pitch_dir frames)
mkdir -p "$dir"
cp "$here/frames.md" "$dir/quest.md"
printf '# Frame rename review\nReview · frame.1\n' > "$dir/LOG.md"
echo '$ pitch_lookup frames id  # board absent'
test "$(pitch_lookup frames id)" = "$dir"
grep 'Review' "$dir/LOG.md"
echo '$ pitch_pair  # frozen input and independent cold translation'
blob=$(git hash-object "$dir/quest.md")
stage() { pitch_pair "$slug" "$here/frames.md" "$here/frames.json" "$dir/quest.md" "$blob"; }
stage
if stage; then exit 1; fi
echo 'Second publication refused; original pair intact.'
plan="docs/quests/$slug/quest.json"
cmp "$here/frames.json" "$plan"
cmp "$here/frames.md" "docs/pitches/$slug/quest.md"
unset BP3_TARGET
echo '$ bp3 q check 2026-12-15-frame-review'
"$bp" q check "$slug" --format table
echo 'Control: remove acceptance.objective.'
jq 'del(.chapters.nodes[0].acceptance.objective)' "$here/frames.json" > "$plan"
if "$bp" q check "$slug" > "$scratch/failure"; then exit 1; fi
jq -er '.error.facts.errors[] | select(contains("acceptance.objective"))' "$scratch/failure"
echo 'Control: weaken proof and invent a gallery.'
jq '.chapters.nodes[0].acceptance.prove_by=["Match captions"] |
    .chapters.contract.outputs=["Export a public PNG gallery"]' "$here/frames.json" > "$plan"
"$bp" q check "$slug" --format table
echo 'Structure passed; FRAME-1 fidelity fails. Restore reviewed pair.'
cp "$here/frames.json" "$plan"
"$bp" q check "$slug" --format table
echo 'Proposed only. No live quest, agent, release or user installation.'
