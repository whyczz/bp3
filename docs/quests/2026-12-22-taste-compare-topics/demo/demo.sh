#!/usr/bin/env bash
# Disposable profile and installed consumer. Read only the pinned local Cap blobs.
set -euo pipefail
cd "$(dirname "$0")/../../../.."
: "${CAP_CHECKOUT:?Set CAP_CHECKOUT to a local Cap checkout containing the pinned revision}"
echo '+ dune runtest --force test/unit/taste_compare'
dune runtest --force test/unit/taste_compare
echo "+ dune exec test/eval_consumer/probe.exe -- --cap \"\$CAP_CHECKOUT\""
log=$(dune exec test/eval_consumer/probe.exe -- --cap "$CAP_CHECKOUT")
while IFS= read -r line; do
  grep -Fx -- "$line" <<< "$log" || { echo "Missing: $line" >&2; exit 1; }
done <<'EXPECTED'
mode=parity
without-prefix: rejected
stage=isolation ok
review: stale refused; merge -> split; sibling unchanged
review: interrupted tty restored
native: next -> piped flag -> restart -> identical receipt -> drained
stage=native ok
cap=220495857581abad01d70d8b537d02ed20e7af3a
stage=source ok
pending: pending
correct: pass
ignored-tags: pass
empty-tags: fail tags
swapped-routes: fail routes
unmatched: fail unmatched
permuted: pass
combined: fail routes unmatched tags
Eval.score parity=8/8
stage=parity ok
memo: captured=1 initial=3 flagged=1 split=2 sibling=unchanged
restart: events=1 items=5 current=4 runs=5 receipts=5 reviews=4 open=0
offline: fixed-1 vs candidate-1 total=4 improved=1 still_passing=3 unchanged_store=true
Classifier.preview: lifts->gym bp3->project bp3->project unknown->unmatched deliveries=0
memo-workflow=ok
stage=memo-workflow ok
stage=proof ok
EXPECTED
