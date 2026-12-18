#!/usr/bin/env bash
# Run after dune build src/quest/main.exe. Requires the managed Pi launcher,
# Node, Neovim and Margin on PATH. No model network or owner editor.
set -euo pipefail
root=$(cd "$(dirname "$0")/../../../.." && pwd -P)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
export HOME="$scratch/home" BP3_GLOBAL_HOME="$scratch/home"
export BP3_DB="$scratch/state.sqlite" BP3_COMPLETIONS_DIR="$scratch/completions"
export BP3_SELF_ROOT="$root" MARGIN_DATA_DIR="$scratch/margin"
export MARGIN_CONFIG="$scratch/config" NVIM_LOG_FILE="$scratch/nvim.log"
unset BP3_TARGET BP3_ROOT BP3_DECIDER
mkdir "$HOME"
cd "$root"
echo '$ bp3 skills install --global --harness=pi   # isolated home'
"$root/_build/default/src/quest/main.exe" skills install --global --harness=pi > "$scratch/install"
export BP3_PI_EXT_VERIFY_DIR="$HOME/.pi/agent/extensions/bp3"
cmp extensions/bp3/review.ts "$BP3_PI_EXT_VERIFY_DIR/review.ts"
echo '$ node --test extensions/bp3/test/review.test.ts   # scripted Pi provider'
node --test --test-reporter=spec extensions/bp3/test/review.test.ts > "$scratch/result" || {
  tail -40 "$scratch/result" >&2
  exit 1
}
grep -E 'actual Pi lifecycle|installed Pitch handoff|independent host alive|real canvas (cancel|expire|warning|unarchived)|delivers seven|owner copy|another large|ℹ (pass|fail|skipped)' "$scratch/result"
echo 'A: saved notices only; hand-back answered once from seven frozen members. B: no notice or turn.'
echo 'Send: loop -> flywheel. Refused altered bytes. Recovered after Pi exit without a reply or second launch.'
