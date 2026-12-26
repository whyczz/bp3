#!/usr/bin/env bash
# The installed-only probe owns its disposable prefix, HOME and example projects.
set -euo pipefail
cd "$(dirname "$0")/../../../.."
cmd=(dune exec test/eval_consumer/probe.exe)
if [[ -n "${CAP_CHECKOUT:-}" ]]; then
  echo "+ dune exec test/eval_consumer/probe.exe -- --cap \"\$CAP_CHECKOUT\""
  cmd+=(-- --cap "$CAP_CHECKOUT")
else
  echo '+ dune exec test/eval_consumer/probe.exe'
fi
log=$("${cmd[@]}")
printf '%s\n' "$log"
expect() {
  grep -Fxq -- "$1" <<< "$log" || { echo "Missing: $1" >&2; exit 1; }
}
expect 'old-link: rejected'
expect 'private decoder: rejected'
expect 'invalid preview UTF-8: rejected'
expect 'simulated cap.topics: M -> lifts, unknown; Ready'
expect 'simulated esc3.coach: Blocked(advice_requested) -> add hook -> Ready'
expect 'restart: identical definitions; no preview files'
if [[ -n "${CAP_CHECKOUT:-}" ]]; then
  expect 'cap=220495857581abad01d70d8b537d02ed20e7af3a'
  expect 'stage=parity ok'
fi
expect 'stage=proof ok'
