#!/usr/bin/env bash
# Isolated sandbox demo for 2026-12-13-map-check-warden-and-red-ink-handoff (#96):
# 1. Fail-closed bp3 map --branch/--file + canonical graph_digest
# 2. bp3 warden <map-slug> & human-log <map-slug> (with recursive child scope & E_CONFLICT)
# 3. Live artifact_sha256/graph_digest + bounded bp3 red-ink status --format handoff
set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/../../../.." && pwd)
bin="$repo_root/_build/default/src/quest/main.exe"
[ -x "$bin" ] || { echo "build bp3 first: dune build src/quest/main.exe" >&2; exit 2; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fx="$work/repo"
desks="$work/desks"
pi_dir="$work/pi"
empty_dir="$work/empty"
mkdir -p "$fx/plans" "$fx/docs/maps/pred-term" "$fx/docs/quests/child-q1" "$fx/docs/icebox" "$desks" "$pi_dir" "$empty_dir"
cp "$repo_root/plans/default.yaml" "$fx/plans/"
printf '{"version":1,"repo":"demo-fx","lifecycle":"alpha"}\n' > "$fx/backpack.json"
printf '{"version":1,"quest":"child-q1","status":"proposed","date":"2026-12-13","title":"Child Q1","tldr":"Child quest.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","success_picture":["s"]},"scope":{"in":["i"],"out":["o"]},"nodes":[{"id":"node-c-1","title":"C1","tldr":"Child node.","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}\n' > "$fx/docs/quests/child-q1/quest.json"
cat > "$fx/docs/maps/pred-term/map.json" <<'EOF'
{"version":1,"id":"pred-term","title":"Scout Map","tldr":"Scout DAG on master.","context":"ctx","status":"proposed","tracks":[{"id":"scout","title":"Scout"}],"quests":[{"slug":"child-q1","track":"scout","summary":"Scout child","depends_on":[],"owns":["src/c1/**"]}]}
EOF

git -C "$fx" init -q -b master
git -C "$fx" config user.email "demo@example.com"
git -C "$fx" config user.name "Demo"
git -C "$fx" add -A && git -C "$fx" commit -qm "init scout map"

# Branch without map.json (fail-closed Ref check)
git -C "$fx" checkout -qb no-map-branch
git -C "$fx" rm -q docs/maps/pred-term/map.json
git -C "$fx" commit -qm "drop map on branch"

# Draft branch with rewritten domain DAG
git -C "$fx" checkout -q master
git -C "$fx" checkout -qb draft/red-ink-map
cat > "$fx/docs/maps/pred-term/map.json" <<'EOF'
{"version":1,"id":"pred-term","title":"Domain Map","tldr":"Domain DAG on draft branch.","context":"ctx","status":"proposed","tracks":[{"id":"domain","title":"Domain"}],"quests":[{"slug":"child-q1","track":"domain","summary":"Domain 1","depends_on":[],"owns":["src/dom1/**"]},{"slug":"dom-q2","track":"domain","summary":"Domain 2","depends_on":["child-q1"],"owns":["src/dom2/**"]}]}
EOF
git -C "$fx" add -A && git -C "$fx" commit -qm "draft domain DAG"
git -C "$fx" checkout -q master

bp() {
  (cd "$fx" && BP3_ROOT="$fx" BP3_DESKS_DIR="$desks" BP3_DB="$work/bp3.sqlite" "$bin" "$@")
}

echo "=== 1. Map check: checkout vs --branch vs --file (canonical graph_digest) ==="
ck_co=$(bp map check pred-term)
ck_br=$(bp map check pred-term --branch draft/red-ink-map)
echo "$ck_co" | jq -c '{source, graph_digest, waves}'
echo "$ck_br" | jq -c '{source, graph_digest, waves}'
d_co=$(echo "$ck_co" | jq -r .graph_digest)
d_br=$(echo "$ck_br" | jq -r .graph_digest)
[ "$d_co" != "$d_br" ]

# Uncommitted working copy with reordered JSON keys matches draft branch graph_digest identically
cat > "$fx/docs/maps/pred-term/map.red-ink.json" <<'EOF'
{"quests":[{"owns":["src/dom2/**"],"depends_on":["child-q1"],"summary":"Domain 2","track":"domain","slug":"dom-q2"},{"owns":["src/dom1/**"],"depends_on":[],"summary":"Domain 1","track":"domain","slug":"child-q1"}],"tracks":[{"title":"Domain","id":"domain"}],"status":"proposed","context":"reformatted","tldr":"copy","title":"Domain Copy","id":"pred-term","version":1}
EOF
ck_file=$(bp map check pred-term --file docs/maps/pred-term/map.red-ink.json)
echo "$ck_file" | jq -c '{source, graph_digest, waves}'
[ "$(echo "$ck_file" | jq -r .graph_digest)" = "$d_br" ]
bp map check pred-term --branch draft/red-ink-map --format table

echo "=== 2. Refusals: --branch + --file (E_USAGE) & missing ref map (E_NOT_FOUND) ==="
rc=0; err_u=$(bp map check pred-term --branch draft/red-ink-map --file docs/maps/pred-term/map.red-ink.json 2>&1) || rc=$?
[ "$rc" -eq 2 ] && echo "$err_u" | jq -c '.error | {code, message: .facts}'
rc=0; err_nf=$(bp map check pred-term --branch no-map-branch 2>&1) || rc=$?
[ "$rc" -eq 2 ] && echo "$err_nf" | jq -c '.error | {code, facts}'
rm -f "$fx/docs/maps/pred-term/map.red-ink.json"

echo "=== 3. Live red-ink digests + bounded --format handoff ==="
st0=$(BP3_SESSION_ID=demo-s1 bp red-ink start --map pred-term)
echo "$st0" | jq -c '{target_slug, current_slice, artifact_sha256, graph_digest}'
jq '.quests += [{"slug":"dom-q2","track":"scout","summary":"Added","depends_on":["child-q1"],"owns":["src/dom2/**"]}]' \
  "$fx/docs/maps/pred-term/map.red-ink.json" > "$fx/docs/maps/pred-term/map.red-ink.json.tmp"
mv "$fx/docs/maps/pred-term/map.red-ink.json.tmp" "$fx/docs/maps/pred-term/map.red-ink.json"
bp red-ink status pred-term --format handoff

echo "=== 4. Map Warden + human-log (recursive child scope) + E_CONFLICT ==="
now_iso=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
cat > "$pi_dir/demo-s1.jsonl" <<EOF
{"type":"session","id":"demo-s1","timestamp":"$now_iso"}
{"type":"message","timestamp":"$now_iso","message":{"role":"user","content":[{"type":"text","text":"bp3 red-ink start --map pred-term shape lgtm"}]}}
{"type":"message","timestamp":"$now_iso","message":{"role":"assistant","content":[{"type":"toolCall","name":"edit_file","arguments":{"Path":"docs/quests/child-q1/quest.red-ink.json"}}]}}
{"type":"message","timestamp":"$now_iso","message":{"role":"user","content":[{"type":"text","text":"child q1 plan lgtm"}]}}
EOF
BP3_SESSION_ID=demo-s1 bp red-ink advance pred-term --owner-quote "shape lgtm" >/dev/null
BP3_SESSION_ID=demo-s1 bp red-ink advance pred-term --owner-quote "child q1 plan lgtm" >/dev/null
bp warden pred-term --dir "$empty_dir" --pi-dir "$pi_dir" --agy-dir "$empty_dir" | jq -c '{ok, scope, map, quests, sessions_scanned, human_turns_count, total_findings: .counts.total}'
bp warden human-log pred-term --phase red-ink --dir "$empty_dir" --pi-dir "$pi_dir" --agy-dir "$empty_dir" | jq -c '{ok, scope, map, sessions, interactions: [.interactions[].human_said]}'

mkdir -p "$fx/docs/quests/collide" "$fx/docs/maps/collide"
printf '{"version":1,"quest":"collide","status":"proposed","title":"C","tldr":"t","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}\n' > "$fx/docs/quests/collide/quest.json"
printf '{"version":1,"id":"collide","title":"C","tldr":"t","context":"c","status":"proposed","tracks":[{"id":"c","title":"C"}],"quests":[]}\n' > "$fx/docs/maps/collide/map.json"
rc=0; err_c=$(bp warden collide --no-sessions 2>&1) || rc=$?
[ "$rc" -eq 1 ] && echo "$err_c" | jq -c '.error | {code, facts}'

echo "demo ok"
