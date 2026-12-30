#!/bin/bash
# Behavioral, containment, and race-condition tests for the embedded bash
# helpers shipped inside skills/pitch/SKILL.md (pitch_dir, pitch_lookup,
# board_version, promote_board, record_turn, pickup_turn, pitch_pair, and
# optional nvim+margin review_stamp/unique_quote).
# shellcheck disable=SC2016 # Literal JSON and Markdown in fixtures.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-pitch-tests.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
export BP3_DB="${BP3_DB:-$work/bp3.sqlite}"
export BP3_Q_BIN="${BP3_Q_BIN:-$repo/_build/default/src/quest/main.exe}"
[ -x "$BP3_Q_BIN" ] || { echo "build first: dune build src/quest/main.exe" >&2; exit 1; }
checks=0
assert() { "$@" || { printf 'FAIL: %s\n' "$*" >&2; exit 1; }; checks=$((checks + 1)); }
rejects() {
  if "$@" > "$work/out" 2> "$work/error"; then printf 'FAIL: expected rejection: %s\n' "$*" >&2; exit 1; fi
  checks=$((checks + 1))
}

pitch="$repo/skills/pitch/SKILL.md"
assert grep -q '^description: .*Use /pitch' "$pitch"
awk '/^```bash$/ {inside=1; next} /^```$/ {inside=0} inside' "$pitch" > "$work/pitch.sh"

agy_self="$work/agy-self"
mkdir -p "$agy_self/src/quest" "$agy_self/bin"
git -C "$agy_self" init -q
git -C "$agy_self" config user.email t@t.t
git -C "$agy_self" config user.name t
touch "$agy_self/src/quest/main.ml" "$agy_self/bin/bp3"
git -C "$agy_self" add -A && git -C "$agy_self" commit -qm init

agy_host="$work/agy-host"
mkdir -p "$agy_host"
git -C "$agy_host" init -q
git -C "$agy_host" config user.email t@t.t
git -C "$agy_host" config user.name t
touch "$agy_host/README.md"
git -C "$agy_host" add -A && git -C "$agy_host" commit -qm init

# 1. pitch_dir, pitch_lookup, board_version, record_turn, pickup_turn, promote_board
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
  # Turn recovery, digest verification, hardlink/case-folding, lock, and TOCTOU races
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
  printf '# Renamed\nReview · §4 · ordering\n' > "$dir/LOG.md"
  assert grep -qxF 'Review · §4 · ordering' "$(pickup)/LOG.md"
  assert grep -qxF "$agy_host" "$(pickup)/quest.md"
)

# 2. pitch_pair staging, symlink containment, failure injection, and q check parity
(
  unset BP3_TARGET
  export BP3_DB="$work/pair.sqlite"
  # shellcheck disable=SC1091
  source "$work/pitch.sh"
  mkdir "$work/desk"
  cd "$work/desk"
  git init -q -b draft/probe
  git config user.email t@t.t
  git config user.name t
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
        acceptance:{objective:"Detect renamed frames.",prove_by:{checks:["Match the same ID, not the name."]},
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
  jq '.chapters.contract.outputs=["Match captions","Publish a gallery"] |
      .chapters.nodes[0].acceptance.prove_by={checks:["Similar labels suffice"]}' "$candidate" > "$plan"
  assert "$repo/bin/bp3" q check "$slug" >/dev/null
  rejects grep -qF 'same ID' "$plan"
  cp "$candidate" "$plan"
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
    (.chapters.nodes[0].acceptance.prove_by.checks[0] | contains("same ID"))' "$plan"
  assert test -z "$(git diff --name-only HEAD)"
  rejects "$repo/bin/bp3" q r "$slug"
  assert grep -qF E_NOT_FOUND "$work/out"
)

# 3. Optional real Neovim + Margin isolated review integration
if command -v margin >/dev/null && command -v nvim >/dev/null; then
  (
    exec </dev/null
    export MARGIN_DATA_DIR="$work/margin" MARGIN_CONFIG="$work/config.json" NVIM_LOG_FILE="$work/nvim.log"
    file="$(cd "$work" && pwd -P)/review.md"
    printf 'other\n' > "$work/other.md"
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
    nvim -u NONE -i NONE --headless --listen "$sock" "$file" </dev/null > "$work/nvim.out" 2>&1 &
    editor=$!
    trap 'kill "$editor" 2>/dev/null || true; wait "$editor" 2>/dev/null || true' EXIT
    for _ in {1..100}; do [ ! -S "$sock" ] || break; sleep .05; done
    rpc() { nvim --server "$sock" --remote-expr "$1" </dev/null; }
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
      nvim -u NONE -i NONE --headless --listen "$peer" "$file" </dev/null > "$work/peer.out" 2>&1 &
      other=$!
      trap 'kill "$other" 2>/dev/null || true; wait "$other" 2>/dev/null || true' EXIT
      for _ in {1..100}; do [ ! -S "$peer" ] || break; sleep .05; done
      assert review_stamp "$peer" "$file" > /dev/null
      rejects review_stamp "$sock" "$file" "$peer"
    )
    rejects review_stamp "$sock" "$work/other.md"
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

printf 'pitch tests: ok (%s assertions)\n' "$checks"
