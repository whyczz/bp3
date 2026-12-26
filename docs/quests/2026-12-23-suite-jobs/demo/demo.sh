#!/usr/bin/env bash
# Run after make check. Only planted rows run, in a disposable directory.
set -euo pipefail
root=$(cd "$(dirname "$0")/../../../.." && pwd)
run="$root/scripts/run-suites"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/suite-jobs.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
export TMPDIR="$tmp"
for name in first second; do
  printf '%s\tfixture\ttrue\t5\t0\t-\t-\n' "$name"
done > "$tmp/rows"
probe() {
  local expected=$1
  shift
  echo "+ BP3_SUITE_JOBS=$BP3_SUITE_JOBS scripts/run-suites --table rows $*"
  "$run" --table "$tmp/rows" "$@" > "$tmp/result" 2>&1
  grep -F "2 suites, $expected jobs," "$tmp/result"
  grep -F 'ok 2/2' "$tmp/result"
}
BP3_SUITE_JOBS=2 probe 2
echo '+ BP3_SUITE_JOBS=0 scripts/run-suites --table rows'
rc=0
BP3_SUITE_JOBS=0 "$run" --table "$tmp/rows" > "$tmp/result" 2>&1 || rc=$?
test "$rc" = 2
grep -F 'BP3_SUITE_JOBS must be a positive integer' "$tmp/result"
BP3_SUITE_JOBS=0 probe 1 --jobs 1
