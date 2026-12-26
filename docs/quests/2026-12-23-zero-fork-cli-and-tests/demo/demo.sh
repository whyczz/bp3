#!/usr/bin/env bash
# Runnable demo for 2026-12-23-zero-fork-cli-and-tests.
# Runs entirely in a scratch temp sandbox (never touches repo state).
# Exercises:
#   1. Happy path: native OCaml `bp3 harness statusline` (ANSI + JSON) and 14L `scripts/agy-statusline`
#      shim running under a poisoned PATH where git/jq/grep/awk/date all exit 99 (zero sub-forks).
#   2. Refusal path: `bp3 harness statusline --format bogus` exits 2 with E_USAGE.
#   3. Fail-open recovery: malformed stdin JSON still exits 0 without crashing agy.
#   4. Pure-OCaml `bp3 skills check --frontmatter` with zero bash/awk/sed forks.
set -euo pipefail

repo=$(cd "$(dirname "$0")/../../../.." && pwd)
bin="$repo/_build/default/src/quest/main.exe"
shim="$repo/scripts/agy-statusline"
[ -x "$bin" ] || { echo "build first: make check" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-zero-fork-demo.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
export BP3_DB="$work/bp3.sqlite"

echo "=== 1. Prepare scratch git repo & quest ==="
proj="$work/demo-repo"
mkdir -p "$proj/docs/quests/demo-q" "$proj/plans"
cp "$repo/plans/default.yaml" "$proj/plans/default.yaml"
printf '{"version":1,"repo":"zero-fork-demo","lifecycle":"alpha"}\n' > "$proj/backpack.json"
printf '{"version":1,"quest":"demo-q","status":"active","title":"Demo","tldr":"t","bump":"minor","chapters":{"nodes":[]}}\n' > "$proj/docs/quests/demo-q/quest.json"
git -C "$proj" init -q -b master && git -C "$proj" config user.email demo@bp3 && git -C "$proj" config user.name demo
git -C "$proj" add -A && git -C "$proj" commit -qm init
echo "code" > "$proj/app.ml" && git -C "$proj" add app.ml && git -C "$proj" commit -qm "feat: app"
sha=$(git -C "$proj" rev-parse HEAD)
(cd "$proj" && BP3_ROOT="$proj" "$bin" q c demo-q >/dev/null)
(cd "$proj" && BP3_ROOT="$proj" "$bin" q demo-q c node-1-first >/dev/null)
(cd "$proj" && BP3_ROOT="$proj" "$bin" q demo-q c node-2-second >/dev/null)
(cd "$proj" && BP3_ROOT="$proj" "$bin" q demo-q n node-1-first e handoff --commit "$sha" --reason ok >/dev/null)
(cd "$proj" && BP3_ROOT="$proj" "$bin" q demo-q n node-1-first e grade --verdict ship --reason ok >/dev/null)
(cd "$proj" && BP3_ROOT="$proj" "$bin" q demo-q n node-2-second e handoff --commit "$sha" --reason wip >/dev/null)

echo "=== 2. Happy path under poisoned PATH (git/jq/grep/awk/date exit 99) ==="
pdir="$work/poison"
mkdir -p "$pdir"
for tool in git jq grep awk date; do
  printf '#!/bin/sh\necho POISON %s >&2\nexit 99\n' "$tool" > "$pdir/$tool"
  chmod +x "$pdir/$tool"
done
payload=$(printf '{"cwd":"%s","context_window":{"context_window_size":1048576,"used_percentage":25.0}}' "$proj")
ansi_out=$(printf '%s' "$payload" | NO_COLOR=1 BP3_STATUSLINE_WIDTH=0 PATH="$pdir:/usr/bin:/bin" "$shim")
echo "agy-statusline (14L shim, 0 sub-forks): $ansi_out"
printf '%s' "$ansi_out" | grep -qF "bp3(zero-fork-demo): demo-q [████░░░░] 1/2 (50%)"
printf '%s' "$ansi_out" | grep -qF "2-second (handed_off c1)"
printf '%s' "$ansi_out" | grep -qF "ctx 262k/1.0M (25%)"

json_out=$(PATH="$pdir:/usr/bin:/bin" "$bin" harness statusline --format json --cwd "$proj")
echo "Pi single-call JSON snapshot (0 sub-forks): $json_out"
printf '%s' "$json_out" | jq -e '.ok == true and .repo_name == "zero-fork-demo" and .has_backpack == true' >/dev/null

echo "=== 3. Refusal path (--format bogus -> exit 2 E_USAGE) ==="
rc=0
err_out=$("$bin" harness statusline --format bogus 2>&1) || rc=$?
echo "refusal rc=$rc: $err_out"
[ "$rc" -eq 2 ]
printf '%s' "$err_out" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null

echo "=== 4. Fail-open recovery on malformed stdin (exit 0) ==="
printf '{broken-json' | NO_COLOR=1 PATH="$pdir:/usr/bin:/bin" "$shim" >/dev/null
echo "malformed stdin exited 0 cleanly"

echo "=== 5. Pure-OCaml skills frontmatter check (0 bash/awk forks) ==="
PATH="$pdir:/usr/bin:/bin" "$bin" skills check --frontmatter "$repo/skills"

echo "demo: ok"
