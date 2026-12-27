#!/usr/bin/env bash
# Thin black-box binary smoke for `bp3 q <quest> diagram` (ascii, mermaid, json).
# Full formatting, starved, read-only, strict-argv, and help matrices live in test/unit/test_cli_doors.ml.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=/dev/null
source "$root/test/grade-evidence.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/repo/bin" "$work/repo/plans"
cp "$root/bin/bp3" "$work/repo/bin/"
cp "$root/_build/default/src/quest/main.exe" "$work/repo/g-bin"
cp "$root"/plans/*.yaml "$work/repo/plans/"
cd "$work/repo"
git init -q -b master && git config user.email t@t.t && git config user.name t
fixture_policy diagram-fx
echo base > a.txt && git add . && git commit -qm base
export BP3_HARNESS=muse-code BP3_MODEL=test-model BP3_DESKS_DIR="$work/desks" BP3_DB="${BP3_DB:-$work/bp3.sqlite}"
q() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

q c quest1 >/dev/null && q quest1 c na >/dev/null && q quest1 c nb >/dev/null && q quest1 c nc --depends-on na,nb >/dev/null
echo work > fa.txt && git add fa.txt && git commit -qm na; C=$(git rev-parse HEAD)
q quest1 u na handoff --commit "$C" --reason w >/dev/null && fixture_grade q quest1 u na grade --verdict ship --reason ok >/dev/null
q quest1 diagram --format ascii | grep -q "na (landed, cycle 1, node_fin)" || fail "ascii smoke"
q quest1 diagram --format mermaid | grep -q 'na -->|dep| nc' || fail "mermaid smoke"
q quest1 diagram --format json | jq -e '.ok and .ready_set_waves == [["nb"],["nc"]]' >/dev/null || fail "json smoke"
q quest1 u nb block --reason "decide" >/dev/null
q quest1 diagram --format ascii | grep -q "nb starves: nc" || fail "starved smoke"
[ -z "$(git for-each-ref refs/heads/bp3/)" ] || fail "hidden bp3/* refs"
echo "diagram tests: ok"
