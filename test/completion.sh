#!/usr/bin/env bash
# Tab completion fixture: static lists pin against the q door's source
# (src/quest/main.ml plus cli.ml, where its argv helpers live),
# scripted candidate traces (bash and zsh), silent failure, delivery.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export BP3_DB="${BP3_DB:-$work/bp3.sqlite}"

fail() { echo "FAIL: $*" >&2; exit 1; }

# --- static lists: every spelling in the scripts exists in the door's source ---
main_ml="$work/door.ml"
cat "$root/src/cli/bp3_cli.ml" "$root/src/quest/main.ml" "$root/src/quest/cli.ml" > "$main_ml"
for shell_file in "$root/completions/_bp3" "$root/completions/bp3.bash"; do
  [ -f "$shell_file" ] || fail "missing completion script: $shell_file"
  flags=$(sed -n 's/^_bp3_flags=//p' "$shell_file" | tr -d "()'" | tr ' ' '\n' | sed '/^$/d')
  for flag in $flags; do
    grep -q -- "\"$flag\"" "$main_ml" || fail "flag $flag in $shell_file not in main.ml/cli.ml"
  done
  # Reverse: every flag main.ml parses is completed.
  for flag in $(sed -n '/^let parse_flags/,/^let split_flags/p' "$main_ml" | grep -o '"--[a-z-]*"' | tr -d '"' | sort -u); do
    echo "$flags" | grep -qx -- "$flag" || fail "flag $flag in main.ml/cli.ml not in $shell_file"
  done
  edges=$(sed -n 's/^_bp3_edges=//p' "$shell_file" | tr -d "()'" | tr ' ' '\n' | sed '/^$/d')
  for edge in $edges; do
    grep -q "\"$edge\"" "$main_ml" || fail "edge $edge in $shell_file not in main.ml/cli.ml"
  done
  for edge in handoff grade land approve iterate block resume; do
    echo "$edges" | grep -qx -- "$edge" || fail "edge $edge in main.ml/cli.ml not in $shell_file"
  done
  for verb in c create r read u update d delete; do
    grep -qw -- "$verb" "$shell_file" || fail "verb $verb not in $shell_file"
    grep -q "\"$verb\"" "$main_ml" || fail "verb $verb not in main.ml/cli.ml"
  done
  # Internal completion helper pipelines must always pass explicit --format json.
  grep -qF 'q r --format json' "$shell_file" || fail "_bp3_quests in $shell_file missing --format json"
  # shellcheck disable=SC2016 # Match literal "$quest" in completion script source.
  grep -qF 'q "$quest" r --format json' "$shell_file" || fail "_bp3_nodes in $shell_file missing --format json"
  grep -qF 'map list --format json' "$shell_file" || fail "_bp3_maps in $shell_file missing --format json"
  grep -qF 'tool list --format json' "$shell_file" || fail "_bp3_tools in $shell_file missing --format json"
  grep -qF 'taste list --format json' "$shell_file" || fail "missing static Taste discovery"
  grep -qF 'registry list --format json' "$shell_file" || fail "_bp3_registry_entries in $shell_file missing --format json"
done
grep -q '#compdef bp3' "$root/completions/_bp3" || fail "zsh script lacks #compdef bp3"
grep -q 'compadd' "$root/completions/_bp3" || fail "zsh script lacks compadd"
grep -q 'complete -F _bp3 bp3' "$root/completions/bp3.bash" || fail "bash script lacks complete -F _bp3 bp3"

# --- scratch repo with live quests/nodes ---
mkdir -p "$work/repo/bin" "$work/repo/plans"
cp "$root/bin/bp3" "$work/repo/bin/"
cp "$root/_build/default/src/quest/main.exe" "$work/repo/g-bin"
cp "$root"/plans/*.yaml "$work/repo/plans/"
sed 's/^max_cycles: .*/max_cycles: 1/' "$work/repo/plans/default.yaml" > "$work/repo/plans/default.yaml.tmp"; mv "$work/repo/plans/default.yaml.tmp" "$work/repo/plans/default.yaml"  # fixtures assert one review round
cd "$work/repo"
git init -q -b master
git config user.email t@t.t; git config user.name t
echo base > a.txt; git add .; git commit -qm base

export BP3_HARNESS=muse-code BP3_MODEL=test-model
export BP3_Q_BIN="$work/repo/g-bin"
export BP3_COMPLETION_BP3="$work/repo/bin/bp3"
q() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q "$@"; }
q c toy-drive >/dev/null
q c demo >/dev/null
q toy-drive c parser-fix >/dev/null
q toy-drive c skill-probe >/dev/null
mkdir -p "$work/repo/docs/maps/demo-map"
printf '{"version":1,"id":"demo-map","title":"Demo Map","tldr":"t","context":"c","status":"proposed","tracks":[{"id":"c","title":"C"}],"quests":[]}\n' > "$work/repo/docs/maps/demo-map/map.json"

has() { # has <candidates> <word>
  echo "$1" | grep -qx -- "$2" || fail "candidates [$1] missing $2"
}
lacks() {
  if echo "$1" | grep -qx -- "$2"; then fail "candidates [$1] unexpectedly has $2"; fi
}

code_traces() {
  local candidates=$1 out
  out=$("$candidates" "")
  has "$out" code
  out=$("$candidates" code "")
  has "$out" list; has "$out" show; lacks "$out" read; lacks "$out" --commit
  out=$("$candidates" code list "--")
  has "$out" --quest; has "$out" --kind; lacks "$out" --node; lacks "$out" --commit
  out=$("$candidates" code list --quest scratchpad --kind "")
  [[ $out == $'coding\ntesting\nprofiling\nreference' ]] || fail "$candidates: wrong code kinds: $out"
  out=$("$candidates" code list --kind "te")
  [[ $out == testing ]] || fail "$candidates: kind prefix"
  out=$("$candidates" code list --kind coding --quest queue "")
  [[ $out == --node ]] || fail "$candidates: expected only --node"
  out=$("$candidates" code show cli-exits "--")
  has "$out" --quest; lacks "$out" --node; lacks "$out" --kind; lacks "$out" --commit
  out=$("$candidates" code show cli-exits --quest queue "")
  [[ $out == --node ]] || fail "$candidates: show scope"
  [[ -z $("$candidates" code show cli-exits --kind "") ]] || fail "kind values on show"
  [[ -z $("$candidates" code show cli-exits --quest queue --node first "") ]] || fail "duplicate options"
  [[ -z $("$candidates" code read "--") ]] || fail "reader options"
  out=$("$candidates" q toy-drive c new-node --kind "")
  has "$out" code; lacks "$out" coding
  out=$("$candidates" log --kind "")
  has "$out" commit; lacks "$out" testing
}

# --- bash traces ---
# shellcheck disable=SC1091
source "$root/completions/bp3.bash"
code_traces _bp3_candidates
out=$(_bp3_candidates q "toy-")
has "$out" toy-drive; lacks "$out" demo
out=$(_bp3_candidates q "")
has "$out" toy-drive; has "$out" demo; has "$out" check; has "$out" approve; lacks "$out" r
out=$(_bp3_candidates q approve "")
has "$out" toy-drive; has "$out" demo; has "$out" --show; has "$out" --expect-seq
out=$(_bp3_candidates q approve "--")
has "$out" --show; has "$out" --expect-seq; has "$out" --commit; has "$out" --reason
out=$(_bp3_candidates q check "")
has "$out" toy-drive; has "$out" demo
out=$(_bp3_candidates q check toy-drive "")
has "$out" --chapter; has "$out" --probe; has "$out" --format
out=$(_bp3_candidates q check toy-drive --chapter "")
for ch in shape scope contract design decisions red_chair nodes; do has "$out" "$ch"; done
out=$(_bp3_candidates q toy-drive u parser-fix grade "--r")
has "$out" --rule-ids; has "$out" --reason
out=$(_bp3_candidates q toy-drive n parser-fix "")
has "$out" r; has "$out" e; has "$out" brief
out=$(_bp3_candidates q toy-drive n parser-fix brief "")
has "$out" --role; has "$out" --desk; has "$out" --out
out=$(_bp3_candidates q toy-drive n parser-fix brief --role "")
for r in correctness craft red-chair; do has "$out" "$r"; done
out=$(_bp3_candidates q c demo "--")
has "$out" --file; has "$out" --prepare-desk; has "$out" --base; lacks "$out" --scaffold
out=$(_bp3_candidates q toy-drive n parser-fix e handoff "--")
has "$out" --prepare-grades; has "$out" --attempt
out=$(_bp3_candidates q toy-drive n parser-fix e grade "--")
has "$out" --release-desk
out=$(_bp3_candidates q r "")
has "$out" toy-drive
out=$(_bp3_candidates q toy-drive r "")
has "$out" parser-fix; has "$out" skill-probe
out=$(_bp3_candidates q toy-drive r "parser-")
has "$out" parser-fix; lacks "$out" skill-probe
out=$(_bp3_candidates q toy-drive u parser-fix "")
for edge in handoff grade land approve iterate block resume; do has "$out" "$edge"; done
lacks "$out" verify
out=$(_bp3_candidates q toy-drive c new-node "--")
for fl in --kind --allow-protected --target --max-iterations --outcome --note --file; do has "$out" "$fl"; done
lacks "$out" --scaffold
out=$(_bp3_candidates q c demo "--")
has "$out" --file; lacks "$out" --scaffold
out=$(_bp3_candidates q toy-drive c new-node --kind "")
for k in code direct research explore human-gate human-actor; do has "$out" "$k"; done
out=$(_bp3_candidates q toy-drive u parser-fix handoff --outcome "")
for o in hit missed inconclusive; do has "$out" "$o"; done
out=$(_bp3_candidates q toy-drive r parser-fix "--f")
has "$out" --format; has "$out" --fast; lacks "$out" --reason
out=$(_bp3_candidates q toy-drive r parser-fix --format "")
has "$out" json; has "$out" table; has "$out" tree
out=$(_bp3_candidates q toy-drive "")
has "$out" r; has "$out" u; has "$out" approve
out=$(_bp3_candidates q toy-drive approve "")
has "$out" parser-fix; has "$out" skill-probe
out=$(_bp3_candidates q toy-drive approve "parser-")
has "$out" parser-fix; lacks "$out" skill-probe
out=$(_bp3_candidates "")
has "$out" map; has "$out" red-ink; has "$out" pass; has "$out" harness; has "$out" worktree; has "$out" config; has "$out" warden; has "$out" release; has "$out" db; has "$out" repo; has "$out" ticket
lacks "$out" n; lacks "$out" e
out=$(_bp3_candidates pass "")
has "$out" list; has "$out" render
out=$(_bp3_candidates pass list "--")
has "$out" --format; lacks "$out" --stage
out=$(_bp3_candidates pass render "")
for sk in quest map red-ink; do has "$out" "$sk"; done
out=$(_bp3_candidates pass render quest "--")
has "$out" --stage; has "$out" --quest; has "$out" --map; has "$out" --intent; has "$out" --force
out=$(_bp3_candidates pass render quest --stage "")
has "$out" entry; has "$out" exit; lacks "$out" post
out=$(_bp3_candidates red-ink "")
for v in start tick advance back resume status finish; do has "$out" "$v"; done
out=$(_bp3_candidates red-ink start "--")
has "$out" --quest; has "$out" --map; has "$out" --map-only
out=$(_bp3_candidates red-ink advance toy-drive "--")
has "$out" --owner-quote; has "$out" --owner-lgtm
out=$(_bp3_candidates red-ink finish toy-drive "--")
has "$out" --cancel
out=$(_bp3_candidates red-ink status toy-drive --format "")
has "$out" json; has "$out" table; has "$out" handoff; lacks "$out" tree
out=$(_bp3_candidates red-ink status toy-drive "--format=h")
has "$out" --format=handoff
out=$(_bp3_candidates map "")
for v in list ls r read diagram check wave start unlock merged wave-pass cancel; do has "$out" "$v"; done
out=$(_bp3_candidates map r "")
has "$out" --fast; has "$out" --branch; has "$out" --file; has "$out" --format
out=$(_bp3_candidates map check "")
lacks "$out" --fast; has "$out" --branch; has "$out" --file; has "$out" --format
out=$(_bp3_candidates map start "")
has "$out" --branch; has "$out" --reason
out=$(_bp3_candidates map unlock "")
has "$out" --quest; has "$out" --reason
out=$(_bp3_candidates map wave-pass "")
has "$out" --wave; has "$out" --commit; has "$out" --reason
out=$(_bp3_candidates db "")
has "$out" info
out=$(_bp3_candidates repo "")
has "$out" add; has "$out" list; has "$out" remove
out=$(_bp3_candidates ticket "")
for v in add list read claim unclaim "done" dismiss; do has "$out" "$v"; done
out=$(_bp3_candidates warden "")
has "$out" toy-drive; has "$out" demo-map; has "$out" --no-sessions; has "$out" --all; has "$out" --last
out=$(_bp3_candidates release "")
has "$out" toy-drive; has "$out" --map; lacks "$out" --partial; has "$out" --commit; has "$out" --bump; has "$out" --ff-only; has "$out" --no-gh; has "$out" --no-deploy; has "$out" --no-install; has "$out" --dry-run; has "$out" --publish-only
out=$(_bp3_candidates "")
has "$out" registry; has "$out" log
out=$(_bp3_candidates log "")
for fl in --last --from --to --repo --kind --milestones --branches --mine --author --limit --format; do has "$out" "$fl"; done
out=$(_bp3_candidates log --kind "")
for k in release commit quest red_ink map deploy ticket; do has "$out" "$k"; done
out=$(_bp3_candidates log --branches "")
has "$out" all; has "$out" default
out=$(_bp3_candidates log --format "")
has "$out" json; has "$out" table; lacks "$out" tree
out=$(_bp3_candidates registry "")
for v in list find status up rollback history; do has "$out" "$v"; done
out=$(_bp3_candidates registry status "--")
has "$out" --probe; has "$out" --type; has "$out" --format
out=$(_bp3_candidates registry up "--")
has "$out" --all; has "$out" --target; has "$out" --build; has "$out" --force; has "$out" --dry-run
out=$(_bp3_candidates registry list --type "")
has "$out" tool; has "$out" service
out=$(_bp3_candidates config "")
has "$out" --source; has "$out" --format
out=$(_bp3_candidates harness "")
has "$out" desk; has "$out" d; lacks "$out" supervisor; lacks "$out" find-tape
out=$(_bp3_candidates harness desk "")
for v in derive create inspect remove prepare check exit release land list prune; do has "$out" "$v"; done
out=$(_bp3_candidates harness desk list "")
has "$out" --quest; has "$out" --all; has "$out" --format
out=$(_bp3_candidates harness desk list "--")
has "$out" --quest; has "$out" --all; has "$out" --format
# Collection doors advertise --format json|table|list (and --format=list); non-collections omit list.
for cmd_words in \
  "q r" \
  "q icebox r" \
  "harness desk list" \
  "worktree list" \
  "pass list" \
  "repo list" \
  "ticket list" \
  "map list" \
  "map ls" \
  "tool list" \
  "registry list" \
  "registry find"; do
  # shellcheck disable=SC2086
  out=$(_bp3_candidates $cmd_words --format "")
  has "$out" json; has "$out" table; has "$out" list
  # shellcheck disable=SC2086
  out=$(_bp3_candidates $cmd_words "--format=l")
  has "$out" "--format=list"
done
out=$(_bp3_candidates q r toy-drive --format "")
has "$out" json; has "$out" table; has "$out" tree; lacks "$out" list
out=$(_bp3_candidates q toy-drive r parser-fix --format "")
has "$out" json; has "$out" table; has "$out" tree; lacks "$out" list
out=$(_bp3_candidates q icebox r my-slug --format "")
has "$out" json; has "$out" table; lacks "$out" list
out=$(_bp3_candidates q check toy-drive --format "")
has "$out" json; has "$out" table; lacks "$out" list
out=$(_bp3_candidates ticket read 1 --format "")
has "$out" json; has "$out" table; lacks "$out" list
out=$(_bp3_candidates tool check mock-ok --format "")
has "$out" json; has "$out" table; lacks "$out" list
out=$(_bp3_candidates registry status --format "")
has "$out" json; has "$out" table; lacks "$out" list
out=$(_bp3_candidates map r demo-map --format "")
has "$out" json; has "$out" table; lacks "$out" list
out=$(_bp3_candidates map diagram demo-map --format "")
has "$out" ascii; has "$out" mermaid; has "$out" json; lacks "$out" list
out=$(_bp3_candidates harness d "")
has "$out" prepare; has "$out" release; has "$out" land; has "$out" prune
out=$(_bp3_candidates worktree "")
has "$out" land; has "$out" prune
out=$(_bp3_candidates warden "")
has "$out" human-log; has "$out" query; has "$out" --session
out=$(_bp3_candidates warden human-log "")
has "$out" demo-map; has "$out" --phase; has "$out" --after-step; has "$out" --limit; has "$out" --session
out=$(_bp3_candidates warden query "")
has "$out" latest; has "$out" --around; has "$out" --window
out=$(_bp3_candidates q toy-drive "")
has "$out" scratchpad
out=$(_bp3_candidates q toy-drive scratchpad "")
has "$out" add; has "$out" resolve; has "$out" read
out=$(_bp3_candidates q toy-drive scratchpad add --kind "")
for k in fact gotcha handoff todo decision; do has "$out" "$k"; done
out=$(_bp3_candidates q toy-drive scratchpad read --format "")
has "$out" json; has "$out" md
out=$(_bp3_candidates q toy-drive scratchpad add "--")
has "$out" --body; has "$out" --json; has "$out" --key; has "$out" --refs
out=$(_bp3_candidates "")
has "$out" init-repo
out=$(_bp3_candidates init-repo "--")
has "$out" --lifecycle; has "$out" --lifecycle-note
out=$(_bp3_candidates init-repo --lifecycle "")
for lc in alpha beta prod; do has "$out" "$lc"; done
out=$(_bp3_candidates db "")
for v in info check backup config; do has "$out" "$v"; done
out=$(_bp3_candidates db backup "--")
has "$out" --to; has "$out" --keep; lacks "$out" --format
out=$(_bp3_candidates db config get "")
for k in backup_dir backup_keep setup_slow_s depth_cap; do has "$out" "$k"; done

# --- zsh traces (same candidate logic) ---
if command -v zsh >/dev/null 2>&1; then
  zcand() { zsh -c 'source "$1"; shift; _bp3_candidates "$@"' _ "$root/completions/_bp3" "$@"; }
  code_traces zcand
  # Capture the actual entry point, including a trailing empty word.
  zentry() {
    # shellcheck disable=SC2016 # Expand the array named by compadd -a inside zsh.
    zsh -fc '
      zmodload zsh/complete
      source "$1"; shift
      compadd() { print -rl -- "${(@P)2}"; }
      words=(bp3 "$@")
      _bp3
    ' _ "$root/completions/_bp3" "$@"
  }
  out=$(zentry code "")
  has "$out" list; has "$out" show
  out=$(zentry code list --kind te)
  [[ $out == testing ]] || fail "zsh entry lost word boundaries: $out"
  out=$(zentry code show cli-exits --quest queue "")
  [[ $out == --node ]] || fail "zsh entry lost scope: $out"
  out=$(zcand q "toy-")
  has "$out" toy-drive; lacks "$out" demo
  out=$(zcand q toy-drive r "")
  has "$out" parser-fix; has "$out" skill-probe
  out=$(zcand q toy-drive u parser-fix "")
  for edge in handoff grade land approve iterate block resume; do has "$out" "$edge"; done
  lacks "$out" verify
  out=$(zcand q toy-drive c new-node "--")
  for fl in --kind --allow-protected --target --max-iterations --outcome --note --file; do has "$out" "$fl"; done
  lacks "$out" --scaffold
  out=$(zcand q c demo "--")
  has "$out" --file; lacks "$out" --scaffold
  out=$(zcand q toy-drive c new-node --kind "")
  for k in code direct research explore human-gate human-actor; do has "$out" "$k"; done
  out=$(zcand q toy-drive u parser-fix handoff --outcome "")
  for o in hit missed inconclusive; do has "$out" "$o"; done
  out=$(zcand q toy-drive r parser-fix "--f")
  has "$out" --format; has "$out" --fast
  out=$(zcand "")
  has "$out" map; has "$out" red-ink; has "$out" pass; has "$out" log; has "$out" db; has "$out" repo; has "$out" ticket; has "$out" init-repo
  out=$(zcand log "--")
  for fl in --last --from --to --repo --kind --milestones --branches --mine --author --limit --format; do has "$out" "$fl"; done
  out=$(zcand log --kind "")
  for k in release commit quest red_ink map deploy ticket; do has "$out" "$k"; done
  out=$(zcand log --branches "")
  has "$out" all; has "$out" default
  out=$(zcand log --format "")
  has "$out" json; has "$out" table; lacks "$out" tree
  out=$(zcand pass "")
  has "$out" list; has "$out" render
  out=$(zcand pass list "--")
  has "$out" --format; lacks "$out" --stage
  out=$(zcand pass render "")
  for sk in quest map red-ink; do has "$out" "$sk"; done
  out=$(zcand pass render quest "--")
  has "$out" --stage; has "$out" --quest; has "$out" --map; has "$out" --intent; has "$out" --force
  out=$(zcand pass render quest --stage "")
  has "$out" entry; has "$out" exit; lacks "$out" post
  out=$(zcand red-ink "")
  for v in start tick advance back resume status finish; do has "$out" "$v"; done
  out=$(zcand red-ink start "--")
  has "$out" --quest; has "$out" --map; has "$out" --map-only
  out=$(zcand red-ink advance toy-drive "--")
  has "$out" --owner-quote; has "$out" --owner-lgtm
  out=$(zcand red-ink finish toy-drive "--")
  has "$out" --cancel
  out=$(zcand red-ink status toy-drive --format "")
  has "$out" json; has "$out" table; has "$out" handoff; lacks "$out" tree
  out=$(zcand red-ink status toy-drive "--format=h")
  has "$out" --format=handoff
  out=$(zcand init-repo "--")
  has "$out" --lifecycle; has "$out" --lifecycle-note
  out=$(zcand init-repo --lifecycle "")
  for lc in alpha beta prod; do has "$out" "$lc"; done
  out=$(zcand map "")
  for v in list ls r read diagram check wave start unlock merged wave-pass cancel; do has "$out" "$v"; done
  out=$(zcand map r "")
  has "$out" --fast; has "$out" --branch; has "$out" --file; has "$out" --format
  out=$(zcand map check "")
  lacks "$out" --fast; has "$out" --branch; has "$out" --file; has "$out" --format
  out=$(zcand map start "")
  has "$out" --branch; has "$out" --reason
  out=$(zcand map unlock "")
  has "$out" --quest; has "$out" --reason
  out=$(zcand ticket "")
  for v in add list read claim unclaim "done" dismiss; do has "$out" "$v"; done
  out=$(zcand harness desk "")
  has "$out" land
  out=$(zcand harness desk list "")
  has "$out" --quest; has "$out" --all; has "$out" --format
  out=$(zcand harness desk list "--")
  has "$out" --quest; has "$out" --all; has "$out" --format
  for cmd_words in \
    "q r" \
    "q icebox r" \
    "harness desk list" \
    "worktree list" \
    "pass list" \
    "repo list" \
    "ticket list" \
    "map list" \
    "map ls" \
    "tool list" \
    "registry list" \
    "registry find"; do
    # shellcheck disable=SC2086
    out=$(zcand $cmd_words --format "")
    has "$out" json; has "$out" table; has "$out" list
    # shellcheck disable=SC2086
    out=$(zcand $cmd_words "--format=l")
    has "$out" "--format=list"
  done
  out=$(zcand q r toy-drive --format "")
  has "$out" json; has "$out" table; has "$out" tree; lacks "$out" list
  out=$(zcand q icebox r my-slug --format "")
  has "$out" json; has "$out" table; lacks "$out" list
  out=$(zcand q check toy-drive --format "")
  has "$out" json; has "$out" table; lacks "$out" list
  out=$(zcand ticket read 1 --format "")
  has "$out" json; has "$out" table; lacks "$out" list
  out=$(zcand map diagram demo-map --format "")
  has "$out" ascii; has "$out" mermaid; has "$out" json; lacks "$out" list
  out=$(zcand worktree "")
  has "$out" land
  out=$(zcand release "")
  has "$out" --map; lacks "$out" --partial; has "$out" --ff-only
  out=$(zcand warden "")
  has "$out" human-log; has "$out" query; has "$out" demo-map; has "$out" --session
  out=$(zcand warden human-log "")
  has "$out" demo-map; has "$out" --phase; has "$out" --after-step; has "$out" --limit
  out=$(zcand warden query "")
  has "$out" latest; has "$out" --around; has "$out" --window
  out=$(zcand q toy-drive "")
  has "$out" scratchpad; has "$out" approve
  out=$(zcand q toy-drive approve "")
  has "$out" parser-fix; has "$out" skill-probe
  out=$(zcand q toy-drive approve "parser-")
  has "$out" parser-fix; lacks "$out" skill-probe
  out=$(zcand q toy-drive scratchpad "")
  has "$out" add; has "$out" resolve; has "$out" read
  out=$(zcand q toy-drive scratchpad add --kind "")
  for k in fact gotcha handoff todo decision; do has "$out" "$k"; done
  out=$(zcand q toy-drive scratchpad read --format "")
  has "$out" json; has "$out" md
  out=$(zcand q "")
  has "$out" check; has "$out" approve; has "$out" toy-drive
  out=$(zcand q approve "")
  has "$out" toy-drive; has "$out" demo; has "$out" --show; has "$out" --expect-seq
  out=$(zcand q approve "--")
  has "$out" --show; has "$out" --expect-seq; has "$out" --commit; has "$out" --reason
  out=$(zcand q check "")
  has "$out" toy-drive; has "$out" demo
  out=$(zcand q check toy-drive --chapter "")
  for ch in shape scope contract design decisions red_chair nodes; do has "$out" "$ch"; done
  out=$(zcand q toy-drive u parser-fix grade "--r")
  has "$out" --rule-ids; has "$out" --release-desk
  out=$(zcand q toy-drive n parser-fix brief "")
  has "$out" --role; has "$out" --desk; has "$out" --out
  out=$(zcand q c demo "--")
  has "$out" --prepare-desk; has "$out" --base
  out=$(zcand q toy-drive n parser-fix e handoff "--")
  has "$out" --prepare-grades; has "$out" --attempt
  out=$(zcand db "")
  for v in info check backup config; do has "$out" "$v"; done
  out=$(zcand db backup "--")
  has "$out" --to; has "$out" --keep; lacks "$out" --format
  out=$(zcand db config get "")
  for k in backup_dir backup_keep setup_slow_s depth_cap; do has "$out" "$k"; done
  out=$(zcand "")
  has "$out" tool
  out=$(zcand init-repo "--")
  has "$out" --domain
  out=$(zcand init-repo --domain "")
  has "$out" llm-tool; has "$out" web-automation; has "$out" rich-web-ui
  out=$(zcand tool "")
  for v in list teach install check; do has "$out" "$v"; done
  out=$(zcand tool teach mock-ok --format "")
  has "$out" md; has "$out" json; lacks "$out" table
  out=$(zcand tool check mock-ok --format "")
  has "$out" json; has "$out" table; lacks "$out" md
  out=$(zcand "")
  has "$out" registry
  out=$(zcand registry "")
  for v in list find status up rollback history; do has "$out" "$v"; done
  out=$(zcand registry status "--")
  has "$out" --probe; has "$out" --type; has "$out" --format
  out=$(zcand registry up "--")
  has "$out" --all; has "$out" --target; has "$out" --build; has "$out" --force; has "$out" --dry-run
  out=$(zcand registry list --type "")
  has "$out" tool; has "$out" service
  out=$(zcand release "")
  has "$out" --no-deploy; has "$out" --no-install
fi

# Completion reads only the advertised names, without installed bindings.
(
  export HOME="$work/taste-home" BP3_DB="$work/taste.db"
  mkdir -p "$HOME"
  printf '%s\n' '{"version":1,"repo":"cap","lifecycle":"alpha","provides":["taste:provider","taste:offers:topics"]}' >backpack.json
  "$BP3_Q_BIN" repo add "$work/repo" --name cap >/dev/null
  check_taste() {
    local get=$1 out
    has "$("$get" "")" taste
    out=$("$get" taste "")
    for v in list status review compare; do has "$out" "$v"; done
    lacks "$out" next; lacks "$out" suggest
    has "$("$get" taste status "")" cap
    out=$("$get" taste status --format list "")
    lacks "$out" cap; lacks "$out" --format
    out=$("$get" taste status --format=list "")
    lacks "$out" cap; lacks "$out" --format
    lacks "$("$get" taste status --format=list --)" --format
    has "$("$get" taste status --format json "")" cap
    has "$("$get" taste status --format=table "")" cap
    lacks "$("$get" taste compare --format json --)" --format
    out=$("$get" taste status scratchpad --format "")
    has "$out" table; lacks "$out" md; lacks "$out" list
    has "$("$get" taste review cap.)" cap.topics
    has "$("$get" taste compare "")" cap.topics
    lacks "$("$get" taste review cap.topics --)" --format
    has "$("$get" taste compare cap.topics --)" --format
    has "$("$get" taste list --format "")" list
    has "$("$get" taste status --format=)" --format=list
    lacks "$("$get" taste status cap --format "")" list
    out=$("$get" taste compare cap.topics --format "")
    has "$out" json; has "$out" table; lacks "$out" list
  }
  check_taste _bp3_candidates
  if command -v zsh >/dev/null 2>&1; then check_taste zcand; fi
)

# --- -C <dir> global flag stripping & dynamic forwarding (bash + zsh) ---
mkdir -p "$work/outside"
(
  cd "$work/outside"
  check_global_c() {
    local get=$1 out
    out=$("$get" -C "")
    [ -z "$out" ] || fail "$get: expected no command completion right after -C, got: $out"
    out=$("$get" "-C=")
    [ -z "$out" ] || fail "$get: expected no candidates for -C= completion, got: $out"
    out=$("$get" -C "$work/repo" "")
    has "$out" q; has "$out" map; has "$out" code
    out=$("$get" -C "$work/repo" q "")
    has "$out" toy-drive; has "$out" demo
    out=$("$get" -C="$work/repo" q toy-drive r "")
    has "$out" parser-fix; has "$out" skill-probe
    out=$("$get" -C "$work" -C repo q "toy-")
    has "$out" toy-drive; lacks "$out" demo
    out=$("$get" -C "$work/repo" code "")
    has "$out" list; has "$out" show
  }
  check_global_c _bp3_candidates
  if command -v zsh >/dev/null 2>&1; then check_global_c zcand; fi
)

# --- silent failure: unbuilt binary / non-bp3 cwd says nothing ---
mkdir -p "$work/nowhere"
cd "$work/nowhere"
err="$work/err.txt"
out=$(BP3_COMPLETION_BP3="$work/no-such-bp3" _bp3_candidates q "" 2>"$err")
[ -z "$out" ] || fail "silent failure produced candidates: $out"
[ ! -s "$err" ] || fail "silent failure made noise: $(cat "$err")"
if command -v zsh >/dev/null 2>&1; then
  out=$(BP3_COMPLETION_BP3="$work/no-such-bp3" zsh -c 'source "$1"; shift; _bp3_candidates "$@"' _ "$root/completions/_bp3" q "" 2>"$err")
  [ -z "$out" ] || fail "zsh silent failure produced candidates: $out"
  [ ! -s "$err" ] || fail "zsh silent failure made noise: $(cat "$err")"
fi

# --- delivery: bp3 init copies _bp3, edits no rc file ---
mkdir -p "$work/delivery" "$work/dest" "$work/home"
cp -R "$root/bin" "$root/completions" "$root/skills" "$root/scripts" "$work/delivery/"
out=$(HOME="$work/home" BP3_Q_BIN="$work/repo/g-bin" BP3_COMPLETIONS_DIR="$work/dest" "$work/delivery/bin/bp3" init --harness=muse)
echo "$out" | grep -q "installed _bp3 -> $work/dest/_bp3" || fail "delivery did not install _bp3: $out"
cmp "$root/completions/_bp3" "$work/dest/_bp3" || fail "delivered _bp3 differs from source"
[ ! -e "$work/home/.zshrc" ] || fail "delivery edited .zshrc"
[ ! -e "$work/home/.bashrc" ] || fail "delivery edited .bashrc"

echo "completion tests: ok"
