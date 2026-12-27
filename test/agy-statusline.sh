#!/usr/bin/env bash
# Thin black-box shim + binary smoke for scripts/agy-statusline (exec -> bp3 harness statusline).
# Full rendering, truncation, session isolation, map, red-ink, and JSON matrices live in test/unit/test_statusline.ml.
set -euo pipefail
unset AGY_CONVERSATION_ID CLAUDE_SESSION_ID
export BP3_STATUSLINE_WIDTH=0

repo="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=/dev/null
source "$repo/test/grade-evidence.sh"
script="$repo/scripts/agy-statusline"
work="$(mktemp -d "${TMPDIR:-/tmp}/bp3-agy-statusline.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
export BP3_DB="${BP3_DB:-$work/bp3.sqlite}"
fail() { echo "FAIL: $*" >&2; exit 1; }
assert_has() { printf '%s' "$1" | grep -qF -- "$2" || fail "$3: expected '$2' in '$1'"; }

# 1. --help exits 0 & shim stays <= 15 lines
[ "$(wc -l < "$script" | tr -d ' ')" -le 15 ] || fail "shim > 15 lines"
assert_has "$("$script" --help)" "agy-statusline" "help"

# 2. Real git repo + real worktree + backpack.json#repo + active quest + ctx bar + zero sub-forks
proj="$work/different-dir"
mkdir -p "$proj/docs/quests/demo-q" "$proj/plans"
cp "$repo/plans/default.yaml" "$proj/plans/default.yaml"
printf '{"version":1,"repo":"predictor","lifecycle":"alpha","execution":{"gate":"./fixture-gate"}}\n' > "$proj/backpack.json"
printf '%s\n' '#!/bin/sh' 'grep -qx pass gate.input' > "$proj/fixture-gate"
chmod +x "$proj/fixture-gate"
echo pass > "$proj/gate.input"
printf '{"version":1,"quest":"demo-q","status":"active","title":"D","tldr":"t","bump":"minor","chapters":{"nodes":[{"id":"node-1-first","title":"First","kind":"code","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}},{"id":"node-2-second","title":"Second","kind":"code","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}\n' > "$proj/docs/quests/demo-q/quest.json"
git -C "$proj" init -q -b master && git -C "$proj" config user.email t@t.t && git -C "$proj" config user.name t
git -C "$proj" add -A && git -C "$proj" commit -qm init
echo work > "$proj/work.txt" && git -C "$proj" add work.txt && git -C "$proj" commit -qm work
sha="$(git -C "$proj" rev-parse HEAD)"
export BP3_DESKS_DIR="$work/desks"
# shellcheck disable=SC2329 # invoked by fixture_grade
sl_q() { BP3_ROOT="$proj" "$repo/_build/default/src/quest/main.exe" q "$@"; }
(cd "$proj" && sl_q c --file docs/quests/demo-q/quest.json >/dev/null)
(cd "$proj" && sl_q demo-q n node-1-first e handoff --commit "$sha" --reason ok >/dev/null)
(cd "$proj" && fixture_grade sl_q demo-q n node-1-first e grade --verdict ship --reason ok >/dev/null)
(cd "$proj" && sl_q demo-q n node-2-second e handoff --commit "$sha" --reason wip >/dev/null)

# Poison PATH for git/jq/grep/awk/date to prove zero sub-forks inside native statusline
pdir="$work/poison"; mkdir -p "$pdir"
for b in git jq grep awk date; do printf '#!/bin/sh\necho POISON %s >&2\nexit 99\n' "$b" > "$pdir/$b"; chmod +x "$pdir/$b"; done
pay="$(printf '{"cwd":"%s","context_window":{"context_window_size":1048576,"used_percentage":25.0}}' "$proj")"
out="$(printf '%s' "$pay" | NO_COLOR=1 PATH="$pdir:/usr/bin:/bin" "$script")"
assert_has "$out" "bp3(predictor): demo-q [████░░░░] 1/2 (50%)" "quest progress"
assert_has "$out" "2-second (handed_off c1)" "active node"
assert_has "$out" "ctx 262k/1.0M (25%)" "ctx bar"

# 3. Width compaction + real git worktree fallback + non-bp3 + malformed stdin fail-open
out58="$(printf '%s' "$pay" | NO_COLOR=1 BP3_STATUSLINE_WIDTH=58 "$script")"
[ "${#out58}" -le 58 ] || fail "width=58 overflow: $out58"
wt="$work/wt-q"
git -C "$proj" worktree add -q -b quest/demo-q "$wt"
out_wt="$(printf '{"session_id":"unbound","cwd":"%s"}' "$wt" | NO_COLOR=1 "$script")"
assert_has "$out_wt" "bp3(predictor): demo-q [████░░░░] 1/2 (50%)" "worktree fallback"
git -C "$proj" worktree remove --force "$wt"
nonbp3="$work/plain"; mkdir -p "$nonbp3"
out_nb="$(printf '{"cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":88.0}}' "$nonbp3" | NO_COLOR=1 "$script")"
assert_has "$out_nb" "ctx 880k/1.0M (88%)" "non-bp3 ctx"
printf '{broken' | NO_COLOR=1 "$script" >/dev/null

# 4. Bounded stdin read on unclosed pipe exits 0 within <= 5s
fifo="$work/hang.fifo"; mkfifo "$fifo"
(sleep 10 > "$fifo") >/dev/null 2>&1 &
bg=$!
t0=$(date -u +%s)
(cd "$nonbp3" && NO_COLOR=1 "$script" < "$fifo" >/dev/null)
t1=$(date -u +%s)
kill "$bg" 2>/dev/null || true; wait "$bg" 2>/dev/null || true
[ $((t1 - t0)) -le 5 ] || fail "unclosed stdin hung $((t1 - t0))s"

# 5. Missing binary fails open with exit 0
shim_copy="$work/isolated/scripts/agy-statusline"
mkdir -p "$(dirname "$shim_copy")"
cp "$script" "$shim_copy"
printf '{}' | env -u BP3_Q_BIN PATH=/usr/bin:/bin "$shim_copy" >/dev/null

echo "agy-statusline tests: ok"
