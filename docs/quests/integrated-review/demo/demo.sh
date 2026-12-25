#!/usr/bin/env bash
# Build from the quest tip first: dune build src/quest/main.exe
set -euo pipefail
cd "$(dirname "$0")/../../../.."
if [[ ! -x _build/default/src/quest/main.exe ]]; then
  echo 'Build first: dune build src/quest/main.exe' >&2
  exit 1
fi
printf '%s\n' \
  'Scratch only: real bp3 commands, fixture child answers and simulated owner turns.' \
  'Watch for two different refusals: mismatched protocol, then a matching but loose reader.' \
  '+ ./test/engineering-flow.sh'
./test/engineering-flow.sh
printf '%s\n' \
  'PASS: bootstrap reused one start. A failing gate got no reviewer.' \
  'PASS: a blocking review required another graded fix and fresh checks.' \
  'PASS: pause finished the running gate. Resume and reading granted no release.' \
  'PASS: restoring the target did not revive proof. Fresh proof + owner approval matched the scratch tag.'
