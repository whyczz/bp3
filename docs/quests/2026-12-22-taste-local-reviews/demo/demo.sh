#!/usr/bin/env bash
# Both fixtures create and remove their own synthetic files.
set -euo pipefail
cd "$(dirname "$0")/../../../.."
echo '+ dune runtest --force test/unit/taste_store'
dune runtest --force test/unit/taste_store
echo 'passed: foreign WAL refusal, recovery after pause, deletion and stale edits'
echo '+ dune exec test/eval_consumer/probe.exe'
log=$(dune exec test/eval_consumer/probe.exe)
for line in \
  'restart: memo M at boundary 2: A=lifts, B1 and B2 pending' \
  'restart: isolated profiles A and B' \
  'stage=profile ok' \
  'stage=proof ok'; do
  grep -Fx -- "$line" <<< "$log" || { echo "Missing: $line" >&2; exit 1; }
done
