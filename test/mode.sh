#!/usr/bin/env bash
# Thin black-box smoke for `bin/bp3` dev stub line limit, --version parity,
# direct skills check, and self vs host mode derivation.
# Full skill-set partitioning, --mode refusals, and multi-harness install matrices live in test/unit/test_cli_control.ml.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-mode-tests.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
gbin="$repo/_build/default/src/quest/main.exe"
export BP3_DB="${BP3_DB:-$work/bp3.sqlite}" BP3_Q_BIN="${BP3_Q_BIN:-$gbin}"
export BP3_COMPLETIONS_DIR="$work/comp" BP3_GLOBAL_HOME="$work/home"
fail() { echo "FAIL: $*" >&2; exit 1; }

[ "$(wc -l < "$repo/bin/bp3" | tr -d ' ')" -le 35 ] || fail "bin/bp3 > 35 lines"
[ "$("$repo/bin/bp3" --version)" = "$("$gbin" --version)" ] || fail "version mismatch"
BP3_GLOBAL_HOME="$work/hd" "$gbin" skills install --global --harness=agy >/dev/null
BP3_GLOBAL_HOME="$work/hd" "$gbin" skills check >/dev/null
(cd "$repo" && ./bin/bp3 config) | jq -e '.mode == "self"' >/dev/null || fail "self mode"
host="$work/host"; mkdir -p "$host"
git -C "$host" init -q -b main && git -C "$host" config user.email t@t.t && git -C "$host" config user.name t
echo app > "$host/app.txt" && git -C "$host" add . && git -C "$host" commit -qm base
(cd "$host" && "$gbin" config) | jq -e '.mode == "host"' >/dev/null || fail "host mode"
BP3_TARGET="$host" "$repo/bin/bp3" skills install --harness=all >/dev/null
[ ! -e "$host/.agents" ] && [ ! -e "$host/.claude" ] && [ -f "$work/home/.gemini/config/skills/warden/SKILL.md" ] || fail "global host install"
echo "mode tests: ok"
