#!/usr/bin/env bash
# Demo for 2026-12-29-suite-load-tuple:
#   1. Happy path: (time, load/cpus) tuples on per-suite, --report, and summary_ok lines.
#   2. Refusal path: --strict-budget kills a synthetic over-budget suite deterministically
#      and emits a (time, load/cpus) summary_fail line.
#   3. Unit proof: Suites pure load/budget/tuple laws + Quest_map_io.gate_output compatibility.
set -euo pipefail

root=$(cd "$(dirname "$0")/../../../.." && pwd)
rs="$root/scripts/run-suites"
p="$root/test/run-suites"
work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-demo-suite-load-tuple.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir "$work/tmp"
export TMPDIR="$work/tmp"

T=$(printf '\t')
cat > "$work/t.tsv" <<EOF
leak${T}fixture${T}bash $p/leak.sh${T}5${T}0${T}-${T}-
envprobe${T}fixture${T}bash $p/envprobe.sh $work/env.out${T}5${T}0${T}-${T}-
sleeper${T}fixture${T}sleep 3${T}1${T}0${T}-${T}-
EOF

echo "=== 1. Happy path: (time, load/cpus) tuples on suite, --report, and summary_ok ==="
"$rs" --table "$work/t.tsv" --only leak,envprobe --report | tee "$work/happy.out"
grep -Eq '^  ok   leak +\([0-9]+\.[0-9]s, load ([0-9]+\.[0-9]|-)/[0-9]+c\)  \(budget 5s' "$work/happy.out"
grep -Eq '%  leak +\([0-9]+\.[0-9]s, load ([0-9]+\.[0-9]|-)/[0-9]+c\)  budget 5s$' "$work/happy.out"
grep -Eq '^run-suites: ok 2/2  wall \([0-9]+\.[0-9]s, load ([0-9]+\.[0-9]|-)/[0-9]+c\)  \(serial sum [0-9]+\.[0-9]s\)$' "$work/happy.out"

echo
echo "=== 2. Refusal path: --strict-budget kills over-budget suite + emits summary_fail tuple ==="
set +e
"$rs" --table "$work/t.tsv" --only sleeper --strict-budget | tee "$work/fail.out"
rc=${PIPESTATUS[0]}
set -e
echo "exit_code=$rc"
[ "$rc" -eq 1 ]
grep -Eq 'FAIL sleeper +\([0-9]+\.[0-9]s, load ([0-9]+\.[0-9]|-)/[0-9]+c\)  \(budget 1s\)  budget exceeded, group killed$' "$work/fail.out"
grep -Eq '^run-suites: FAIL 1/1: sleeper  wall \([0-9]+\.[0-9]s, load ([0-9]+\.[0-9]|-)/[0-9]+c\)$' "$work/fail.out"

echo
echo "=== 3. Unit proof: test_suites.exe + test_map.exe ==="
(cd "$root" && opam exec -- dune exec test/unit/test_suites.exe && opam exec -- dune exec test/unit/test_map.exe)

echo
echo "demo 2026-12-29-suite-load-tuple: ok"
