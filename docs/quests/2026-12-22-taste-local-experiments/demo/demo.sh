#!/usr/bin/env bash
# Only synthetic examples, disposable SQLite stores and a temporary install prefix.
set -euo pipefail
cd "$(dirname "$0")/../../../.."
echo '+ dune runtest --force test/unit/taste_experiment'
dune runtest --force test/unit/taste_experiment
echo 'Assertions passed: 4 training families, 6 held out; setup -> trade, conference regression.'
echo 'vs fixed: 2 improved, 1 regressed, 1 abstained; vs lookup: 1 improved, 1 regressed, 2 abstained.'
echo 'Withdrawal before publication: no report. Withdrawal before selection: no live pointer.'
echo '+ dune exec test/eval_consumer/probe.exe'
log=$(dune exec test/eval_consumer/probe.exe)
while IFS= read -r line; do
  grep -Fx -- "$line" <<< "$log" || { echo "Missing: $line" >&2; exit 1; }
done <<'EXPECTED'
mode=routine
stage=install ok
without-prefix: rejected
stage=isolation ok
synthetic: one report and notice; selected trade -> withdraw -> restart abstains
stage=profile ok
stage=proof ok
EXPECTED
