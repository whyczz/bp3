#!/usr/bin/env bash
# Thin real-git smoke for `bp3 config`: real desk visibility, real `git worktree` shared
# config_dir/desks, and subdir discovery without BP3_ROOT.
# Full strict-argv/backpack/context/doors.2-format matrices live in test/unit/test_cli_control.ml.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/repo/bin" "$work/repo/plans" "$work/repo/sub/nested"
cp "$root/bin/bp3" "$work/repo/bin/"
cp "$root/_build/default/src/quest/main.exe" "$work/repo/g-bin"
cp "$root"/plans/*.yaml "$work/repo/plans/"
cd "$work/repo"
git init -q -b master && git config user.email t@t.t && git config user.name t
echo base > a.txt && git add . && git commit -qm base
export BP3_HARNESS=muse-code BP3_MODEL=test-model BP3_DESKS_DIR="$work/desks" BP3_DB="${BP3_DB:-$work/bp3.sqlite}"
c() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 config "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

c | jq -e '.ok and .mode == "host" and .desks == []' >/dev/null || fail "default"
[ ! -e "$work/repo/.git/bp3" ] && [ -z "$(git status --porcelain)" ] || fail "read-only violated"
c --format table | grep -q "thresholds" || fail "table"
BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q c demo >/dev/null
d1=$(BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 harness desk prepare demo node-1 --run D1 | jq -r .path)
[ ! -e "$work/repo/.bp3" ] || fail "created .bp3"
main_cfg=$(c)
echo "$main_cfg" | jq -e --arg p "$d1" '.desks == [$p]' >/dev/null || fail "desk missing"
git worktree add -q "$work/wt2" -b wt2
wt_cfg=$(cd "$work/wt2" && env -u BP3_ROOT "$work/repo/g-bin" config)
[ "$(jq -r .config_dir <<< "$main_cfg")" = "$(jq -r .config_dir <<< "$wt_cfg")" ] || fail "wt config_dir"
[ "$(jq -c .desks <<< "$main_cfg")" = "$(jq -c .desks <<< "$wt_cfg")" ] || fail "wt desks"
printf '{"version":1,"repo":"demo-repo","lifecycle":"alpha"}\n' > backpack.json
(cd "$work/repo/sub/nested" && env -u BP3_ROOT "$work/repo/g-bin" config) | jq -e '.repo_config.repo == "demo-repo"' >/dev/null || fail "subdir"
echo "config tests: ok"
