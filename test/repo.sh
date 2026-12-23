#!/usr/bin/env bash
# Thin real-git smoke for `bp3 repo` worktree dedup + `bp3 init` auto-register.
# Full add/alias/collision/ephemeral-guard/remove matrices live in test/unit/test_cli_control.ml.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-repo-tests.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
export BP3_DB="${BP3_DB:-$work/bp3.sqlite}" BP3_COMPLETIONS_DIR="$work/comp" BP3_GLOBAL_HOME="$work/home"
export BP3_Q_BIN="$repo/_build/default/src/quest/main.exe"
fail() { echo "FAIL: $*" >&2; exit 1; }
mk_repo() { mkdir -p "$1"; git -C "$1" init -q -b master && git -C "$1" config user.email t@t.t && git -C "$1" config user.name t && echo hi > "$1/README.md" && git -C "$1" add . && git -C "$1" commit -qm init; }

pred="$work/predictor" wt="$work/predictor-wt" esc="$work/esc3"
mk_repo "$pred"; mk_repo "$esc"
git -C "$pred" worktree add -q -b feat "$wt"
canon_pred=$(cd "$pred" && pwd -P)
"$repo/bin/bp3" repo add "$pred" --name predictor | jq -e --arg p "$canon_pred" '.ok and .repo.name == "predictor" and .repo.root_path == $p' >/dev/null || fail "add"
"$repo/bin/bp3" repo add "$wt" | jq -e --arg p "$canon_pred" '.ok and .repo.name == "predictor" and .repo.root_path == $p' >/dev/null || fail "wt dedup"
BP3_TARGET="$esc" "$repo/bin/bp3" init --harness=claude >/dev/null
"$repo/bin/bp3" repo list --format table | grep -q "esc3" || fail "init auto-register"
"$repo/bin/bp3" repo remove esc3 | jq -e '.ok and .removed == "esc3"' >/dev/null || fail "remove"
echo "repo tests: ok"
