#!/usr/bin/env bash
# Run after make check. The integration fixture creates its own git repo, desks and DB.
set -euo pipefail
root=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
cd "$root"
echo '$ bash test/map.sh  # real scratch map: partial pass refused, resume and replay'
bash test/map.sh

echo '$ jq -f <induct-map boundary filter>  # synthetic controller observations'
policy=$(awk '/^```jq$/ { inside=1; next } inside && /^```$/ { exit } inside' skills/induct-map/SKILL.md)
test -n "$policy"
check() {
  local got
  got=$(jq -nr --argjson observation "$2" \
    "({failed:false,required:[],verified:true,ready_for_gate:true,passed:false,one_wave:false}
      + \$observation) | ($policy)")
  printf '%s -> %s\n' "$2" "$got"
  test "$got" = "$1"
}
check handoff '{"required":["owner action","manual unlock"],"ready_for_gate":false}'
check stop '{"verified":false}'
check pass '{"advisory":["optional suggestion"]}'
check continue '{"passed":true,"complete":false}'
check checkpoint '{"passed":true,"complete":false,"one_wave":true}'
check preview '{"passed":true,"complete":true}'
