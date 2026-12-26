#!/usr/bin/env bash
# macOS; run in the bp3 opam environment. No real registry or bindings.
set -euo pipefail
cd "$(dirname "$0")/../../../.."
echo '+ dune build --display quiet src/quest/main.exe'
dune build --display quiet src/quest/main.exe
bin=_build/default/src/quest/main.exe
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export HOME="$scratch" BP3_DB="$scratch/empty.sqlite"

echo '+ bp3 taste list --format json'
"$bin" taste list --format json | jq -ce 'select(.ok and .providers == [])'
echo '+ bp3 taste compare cap.topics   # missing registration'
rc=0
"$bin" taste compare cap.topics >"$scratch/result" 2>&1 || rc=$?
[[ $rc == 2 ]]
jq -ce 'select(.ok == false and .error.code == "E_NOT_FOUND") | .error.code' "$scratch/result"
[[ ! -e $BP3_DB ]]

echo '+ ./test/taste_router.sh   # register and bind two temporary installations; retry'
./test/taste_router.sh
