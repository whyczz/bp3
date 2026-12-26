#!/usr/bin/env bash
# Run from the repo root, separately from the process-free unit tests.
set -euo pipefail

dune build @install
(
  PRIVATE_PREFIX=$(mktemp -d) || exit 1
  trap 'rm -rf -- "$PRIVATE_PREFIX"' EXIT
  dune install --prefix "$PRIVATE_PREFIX" bp3
  package="$PRIVATE_PREFIX/lib/bp3"
  names=$(awk '/^\(library$/ {getline; sub(/\)$/, "", $2); print $2}' "$package/dune-package")
  [[ "$names" == bp3.taste ]] || { echo "unexpected libraries: $names" >&2; exit 1; }
  echo 'installed: bp3.taste'

  reject() {
    local fixture=$1 expected=$2 diagnostic
    if diagnostic=$(ocamlc -color never -I "$package/taste" -i "test/unit/eval_cases/negative/$fixture.ml" 2>&1); then
      echo "unexpected success: $fixture" >&2
      exit 1
    fi
    [[ "$diagnostic" == *'expected of type'*"$expected"* ]] || { echo "$diagnostic" >&2; exit 1; }
    echo "rejected: $fixture ($expected)"
  }
  reject wrong_answer int
  reject swapped_ids case_id
)
