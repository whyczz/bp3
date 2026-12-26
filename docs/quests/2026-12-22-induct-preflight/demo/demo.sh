#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(git -C "$here" rev-parse --show-toplevel)
bin="$root/_build/default/src/quest/main.exe"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export BP3_DB="$work/state.sqlite" BP3_ROOT="$work" PATH="$work/bin:$PATH"
cd "$work"
git init -q -b master
mkdir -p bin docs/quests/demo
jq '.chapters.nodes[].lane="micro" | .quest="demo" | .lifecycle="alpha" | del(.closes_tickets) |
    .chapters.shape.preflight_research={mode:"waived",reason:"isolated demo"} |
    .prerequisites=[{argv:["bp3","tool","list","--format","json"],remediation:"Upgrade bp3."}]' \
  "$here/../quest.json" > docs/quests/demo/quest.json
printf '#!/bin/sh\nexit 2\n' > bin/bp3
chmod +x bin/bp3
echo '$ bp3 q check demo --format json  # static'
"$bin" q check demo --format json | jq -e '.ok'
echo '$ bp3 q check demo --probe  # installed CLI lacks tool list'
rc=0
"$bin" q check demo --probe --format json > verdict || rc=$?
[ "$rc" = 1 ]
jq -er '.findings[] | select(.rule_id=="prerequisite.failed") | .message' verdict
echo '$ bp3 q r demo  # no quest started'
rc=0
"$bin" q r demo --format json > verdict || rc=$?
[ "$rc" != 0 ]
jq -er '.error.code | select(.=="E_NOT_FOUND")' verdict
echo '$ bp3 q check demo --probe  # same book, working bp3 on sandbox PATH'
ln -sf "$bin" bin/bp3
"$bin" q check demo --probe --format json | jq -e '.ok'
