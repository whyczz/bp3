#!/usr/bin/env bash
# Optional CAP_CHECKOUT: absolute path to a local copy containing the pinned commit.
set -euo pipefail
repo=$(cd "$(dirname "$0")/../../../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/test"
cp -R "$repo/dune-project" "$repo/evals" "$scratch/"
cp -R "$repo/test/eval_consumer" "$scratch/test/"
cd "$scratch"
eval "$(opam env)"
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
if [[ -d $sdk ]]; then export SDKROOT="$sdk"; fi

echo '$ dune exec test/eval_consumer/probe.exe -- --cap missing'
rc=0
dune exec test/eval_consumer/probe.exe -- --cap missing >out 2>err || rc=$?
[[ $rc == 1 ]]
grep -F 'proof: source:' err
echo 'Refused missing source. No fallback to routine.'

echo '$ dune exec test/eval_consumer/probe.exe'
dune exec test/eval_consumer/probe.exe >out
grep -qx 'mode=routine' out
grep -qx 'stage=proof ok' out
if grep -q '^stage=parity' out; then exit 1; fi
sed 's|^library=.*/prefix/|library=<prefix>/|' out

if [[ -n ${CAP_CHECKOUT:-} ]]; then
  echo "\$ dune exec test/eval_consumer/probe.exe -- --cap \"\$CAP_CHECKOUT\""
  dune exec test/eval_consumer/probe.exe -- --cap "$CAP_CHECKOUT" >out
  grep -qx 'stage=parity ok' out
  sed -n '/^cap=/,$p' out
else
  echo 'Routine only. Set CAP_CHECKOUT to run the independent parity check.'
fi
