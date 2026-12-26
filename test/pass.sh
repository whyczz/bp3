#!/usr/bin/env bash
# Thin black-box binary smoke for `bp3 pass list|render`.
# Full skip/force/custom-prompt/domain/refusal matrices live in test/unit/test_cli_doors.ml.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export BP3_DB="$work/bp3.sqlite" BP3_DESKS_DIR="$work/desks"
mkdir -p "$work/repo/bin" "$work/repo/docs/quests/demo-q"
cp "$root/bin/bp3" "$work/repo/bin/bp3"
cp "$root/_build/default/src/quest/main.exe" "$work/bp3-bin"
cd "$work/repo"
git init -q -b master && git config user.email t@t.t && git config user.name t
echo base > a.txt
printf '{"version":1,"repo":"pass-fx","lifecycle":"alpha","execution":{"gate":"make check"}}\n' > backpack.json
printf '{"version":1,"quest":"demo-q","status":"proposed","title":"Demo","tldr":"Exercise pass.","bump":"minor","chapters":{"shape":{"problem":"p","goal":"g"},"nodes":[]}}\n' > docs/quests/demo-q/quest.json
git add . && git commit -qm base
p() { BP3_Q_BIN="$work/bp3-bin" ./bin/bp3 pass "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

p list | jq -e '.ok and ([.planning.entry[].id] == ["codebase-spirit","external-sota","simplifier"])' >/dev/null || fail "list"
p list --format table | grep -qF "simplifier" || fail "table"
out=$(p render quest --stage entry --intent "Add SQLite cache")
echo "$out" | jq -e '.ok and (.passes | length) == 3 and all(.passes[]; .skipped == false)' >/dev/null || fail "entry"
bp0=$(echo "$out" | jq -r '.passes[0].brief_path')
[ -f "$bp0" ] && [ -z "$(git status --porcelain)" ] || fail "brief path or dirty tree"
p render quest --stage exit --quest demo-q | jq -e '.ok and .target == "quest:demo-q"' >/dev/null || fail "exit"
if err=$(p render quest --stage exit 2>&1); then fail "exit without target"; fi
echo "$err" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "usage error"
echo "pass tests: ok"
