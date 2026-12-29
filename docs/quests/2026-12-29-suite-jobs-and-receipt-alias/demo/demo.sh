#!/usr/bin/env bash
# Demo for 2026-12-29-suite-jobs-and-receipt-alias (#175).
# Exercises happy path (BP3_SUITE_JOBS=2 + env isolation), refusal path
# (invalid BP3_SUITE_JOBS=0 exits 2 before --list), override recovery
# (--jobs 2 overrides invalid BP3_SUITE_JOBS=bad), and Grade_evidence
# opam exec gate-alias unit proof. Uses a scratch dir; never mutates repo state.
set -euo pipefail

root="$(cd "$(dirname "$0")/../../../.." && pwd)"
rs="$root/scripts/run-suites"
work="$(mktemp -d "${TMPDIR:-/tmp}/bp3-demo-175.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
unset BP3_SUITE_JOBS

T="$(printf '\t')"
printf '%s\n' \
  "envcheck${T}fixture${T}env > $work/env.out${T}5${T}0${T}-${T}-" \
  "noop${T}fixture${T}true${T}5${T}0${T}-${T}-" > "$work/demo.tsv"

echo "=== 1. Happy path: BP3_SUITE_JOBS=2 bounds concurrency and does not leak ==="
out1="$(BP3_SUITE_JOBS=2 "$rs" --table "$work/demo.tsv")"
echo "$out1"
grep -q '^run-suites: 2 suites, 2 jobs, HOME isolated$' <<< "$out1"
if grep -q '^BP3_SUITE_JOBS=' "$work/env.out"; then exit 1; fi
echo "verified: 2 jobs banner + zero child env leakage"

echo "=== 2. Refusal path: invalid BP3_SUITE_JOBS=0 exits 2 before --list ==="
rc=0
err2="$(BP3_SUITE_JOBS=0 "$rs" --table "$work/demo.tsv" --list 2>&1)" || rc=$?
echo "exit=$rc stderr=$err2"
[ "$rc" -eq 2 ]
grep -q 'BP3_SUITE_JOBS must be a positive integer' <<< "$err2"

echo "=== 3. Override recovery: explicit --jobs 2 wins over broken BP3_SUITE_JOBS=bad ==="
out3="$(BP3_SUITE_JOBS=bad "$rs" --jobs 2 --table "$work/demo.tsv")"
echo "$out3"
grep -q '^run-suites: 2 suites, 2 jobs, HOME isolated$' <<< "$out3"

echo "=== 4. Grade_evidence opam exec gate alias + symmetric inspect guard ==="
(cd "$root" && opam exec -- dune exec test/unit/test_store.exe)
(cd "$root" && opam exec -- dune exec test/unit/test_suites.exe)

echo "demo: ok"
