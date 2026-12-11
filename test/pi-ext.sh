#!/usr/bin/env bash
# Pi extension TypeScript unit tests (Node native --test runner, zero npm deps).
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

shopt -s nullglob
tests=(extensions/bp3/test/*.test.ts)
if [ ${#tests[@]} -eq 0 ]; then
  echo "pi-ext: FAIL no extensions/bp3/test/*.test.ts files found" >&2
  exit 1
fi

node --test "${tests[@]}"
