#!/usr/bin/env bash
# Scratch-only walkthrough. Synthetic specialist answers, real CLI and gate.
set -euo pipefail
root=$(cd "$(dirname "$0")/../../../.." && pwd)
# shellcheck source=/dev/null
source "$root/test/grade-evidence.sh"
bin="$root/_build/default/src/quest/main.exe"
if [ ! -x "$bin" ]; then echo 'Build first: dune build src/quest/main.exe' >&2; exit 1; fi
work=$(mktemp -d)
trap 'if [ -n "${work:-}" ] && [ -d "$work" ]; then find "$work" -delete; fi' EXIT
export HOME="$work" BP3_ROOT="$work/repo" BP3_DB="$work/demo.sqlite" BP3_DESKS_DIR="$work/desks"
export BP3_HARNESS=pi BP3_MODEL=demo
unset BP3_RECEIPT_GATE GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
mkdir -p "$BP3_ROOT/plans"
cd "$BP3_ROOT"
git init -q -b master
git config user.name demo; git config user.email demo@example.com
cp "$root/plans/default.yaml" plans/
fixture_policy sample
# Both queries yield the same ten matching rows. Count actual input records.
printf '%s\n' '#!/bin/sh' 'set -eu' 'sh query > observed' \
  "cmp expected observed && [ \"\$(wc -l < scanned)\" -le 10 ]" > fixture-gate
printf '%s\n' observed scanned > .gitignore
for i in {1..10}; do echo "hit $i"; done > expected
{ printf 'miss\n'; grep '^hit' expected; } > rows
cp expected indexed
git add .; git commit -qm 'Approve budget: ten rows scanned'
q() { printf '+ bp3 q %s\n' "$*" >&2; "$bin" q "$@"; }
refusal() {
  local expected=$1 rc=0
  q sample update scan grade --evidence "$2" --reason demo > "$work/result.json" || rc=$?
  [ "$rc" = 1 ]
  jq -er --arg expected "$expected" 'select(.error.code=="E_INVALID_SPEC" and .error.facts.reason==$expected) | .error.facts.reason' "$work/result.json"
  q sample n scan r | jq -er 'select(.state=="handed_off" and .grades==[]) | .state'
}
prepare() {
  binding=$(q sample n scan prepare-grades --attempt "$1" | jq -ec .grade_prep.binding)
  packet=$(fixture_packet "$binding" ship false '')
}
cast() {
  q sample update scan grade --evidence "$packet" --release-desk "$(jq -er .run_id <<<"$binding")" --reason demo |
    jq -ec --arg v "$1" 'select(.released and .verdict==$v) | {state,cycle,verdict,verify_verdict}'
}
echo 'Scratch demo: role answers are fixtures. Gate results and grade events are real.'
q c sample >/dev/null; q sample c scan >/dev/null
printf '%s\n' 'tee scanned < rows | grep ^hit' > query
git add query; git commit -qm 'Return ten hits by scanning eleven rows'
q sample u scan handoff --commit HEAD --reason initial >/dev/null
prepare 1
old=$packet
jq '.results=["correctness.json"]' "$old" > "$work/incomplete"
mv "$work/incomplete" "$old"
refusal missing "$old"
prepare 2
refusal replay "$old"
echo 'Both roles say ship; the scan budget still fails.'
cast needs_fix
printf '%s\n' 'tee scanned < indexed | grep ^hit' > query
git commit -qam 'Read only the ten indexed rows'
q sample u scan handoff --commit HEAD --reason indexed >/dev/null
prepare 1
cast ship
q sample n scan r | jq -ec 'select(.state=="landed" and [.grades[].verdict]==["needs_fix","ship"] and
  [.evidence[].proof.gate_passed]==[false,true] and all(.evidence[]; .status=="verified")) |
  {state,cycles:[.evidence[]|{cycle,gate_passed:.proof.gate_passed}]}'
