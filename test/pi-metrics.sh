#!/usr/bin/env bash
# Pi author-session metrics scrape + warden human-log ask_question extraction.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/repo/bin" "$work/repo/plans" "$work/home" "$work/pi-sessions"
cp "$root/bin/bp3" "$work/repo/bin/"
cp "$root/_build/default/src/quest/main.exe" "$work/repo/g-bin"
cp "$root"/plans/*.yaml "$work/repo/plans/"
cd "$work/repo"
git init -q -b master
git config user.email t@t.t; git config user.name t
printf '{"version":1,"repo":"pi-fx","lifecycle":"alpha"}\n' > backpack.json
echo base > a.txt; git add .; git commit -qm base

export BP3_HARNESS=pi BP3_MODEL=claude-sonnet-4-6 HOME="$work/home" BP3_DESKS_DIR="$work/desks"
export BP3_DB="$work/bp3.sqlite"
bp() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
n=0
expect() { n=$((n + 1)); [ "$2" = "$3" ] || fail "$1: want '$2', got '$3'"; }
now_iso() { date -u +"%Y-%m-%dT%H:%M:%S.000Z"; }

bp q c q-pi --type default >/dev/null
bp q q-pi c n1 --kind code >/dev/null
t_start=$(now_iso)
sleep 1

echo c1 >> a.txt; git add a.txt; git commit -qm c1
sha1=$(git rev-parse HEAD)
t_c1=$(now_iso)
bp q q-pi n n1 e handoff --commit "$sha1" --reason "cycle 1" >/dev/null
sleep 1
bp q q-pi n n1 e grade --verdict needs_fix --reason "fix" >/dev/null
sleep 1

t_ask=$(now_iso)
sleep 1
echo c2 >> a.txt; git add a.txt; git commit -qm c2
sha2=$(git rev-parse HEAD)
t_c2=$(now_iso)
bp q q-pi n n1 e handoff --commit "$sha2" --reason "cycle 2" >/dev/null
sleep 1
bp q q-pi n n1 e grade --verdict ship --reason "ok" >/dev/null

# Write synthetic Pi author session spanning both cycles + ask_question Q&A.
cat > "$work/pi-sessions/2026-12-11T10-00-00-000Z_pi-auth-1.jsonl" <<EOF
{"type":"session","id":"pi-auth-1","cwd":"$work/repo"}
{"type":"message","id":"u1","timestamp":"$t_start","message":{"role":"user","content":"run q-pi"}}
{"type":"message","id":"a1","timestamp":"$t_c1","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"c1","name":"bash","arguments":{"command":"bp3 q q-pi n n1 e handoff --commit $sha1 --reason c1"}}],"usage":{"input":100,"output":20,"cacheRead":50,"cacheWrite":0,"totalTokens":170}}}
{"type":"message","id":"r1","timestamp":"$t_c1","message":{"role":"toolResult","toolCallId":"c1","toolName":"bash","content":[{"type":"text","text":"{\\"ok\\":true,\\"state\\":\\"handed_off\\",\\"commit\\":\\"$sha1\\"}"}],"isError":false}}
{"type":"message","id":"a2","timestamp":"$t_ask","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"q1","name":"ask_question","arguments":{"prompt":"Ship cycle 2?"}}],"usage":{"input":200,"output":30,"cacheRead":0,"cacheWrite":0,"totalTokens":230}}}
{"type":"message","id":"r2","timestamp":"$t_ask","message":{"role":"toolResult","toolCallId":"q1","toolName":"ask_question","content":[{"type":"text","text":"{\\"answered\\":true,\\"selection\\":\\"yes\\"}"}],"isError":false}}
{"type":"message","id":"a3","timestamp":"$t_c2","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"c2","name":"bash","arguments":{"command":"bp3 q q-pi n n1 e handoff --commit $sha2 --reason c2"}}],"usage":{"input":150,"output":15,"cacheRead":0,"cacheWrite":0,"totalTokens":165}}}
{"type":"message","id":"r3","timestamp":"$t_c2","message":{"role":"toolResult","toolCallId":"c2","toolName":"bash","content":[{"type":"text","text":"{\\"ok\\":true,\\"state\\":\\"handed_off\\",\\"commit\\":\\"$sha2\\"}"}],"isError":false}}
EOF

scrape=$(bp q q-pi metrics scrape --pi-dir "$work/pi-sessions")
expect "scrape ok" "true" "$(jq -r '.ok' <<< "$scrape")"
expect "authored 2 cycles" "2" "$(jq -r '.nodes.n1.authored' <<< "$scrape")"
expect "author_missing 0" "0" "$(jq -r '.nodes.n1.author_missing' <<< "$scrape")"

read_out=$(bp q q-pi metrics r)
c1_in=$(jq -r '.nodes.n1.cycles["1"].author.tokens_in' <<< "$read_out")
c2_in=$(jq -r '.nodes.n1.cycles["2"].author.tokens_in' <<< "$read_out")
c1_run=$(jq -r '.nodes.n1.cycles["1"].author.run' <<< "$read_out")
expect "cycle 1 tokens_in" "100" "$c1_in"
expect "cycle 2 tokens_in (non-overlapping)" "350" "$c2_in"
expect "run key pi:pi-auth-1" "pi:pi-auth-1" "$c1_run"

hlog=$(bp warden human-log --session pi-auth-1 --pi-dir "$work/pi-sessions" --format json)
expect "human-log ok" "true" "$(jq -r '.ok' <<< "$hlog")"
expect "human-log captures ask_question" "yes" "$(jq -r '.interactions[] | select(.source == "ask_question") | .human_said' <<< "$hlog")"

# Ticket #89: helper-composed Pi codemode handoff attributes via structured toolResult receipt,
# while read-only bp3 q n r and e grade --verdict ship sessions do NOT false-attribute.
mkdir -p "$work/pi-codemode"
bp q c q-cm --type default >/dev/null
bp q q-cm c n1 --kind code >/dev/null
bp q q-cm c n2 --kind code >/dev/null
t_cm_start=$(now_iso)
sleep 1

echo cm1 >> a.txt; git add a.txt; git commit -qm cm1
sha_cm1=$(git rev-parse HEAD)
t_cm1=$(now_iso)
cm1_receipt=$(bp q q-cm n n1 e handoff --commit "$sha_cm1" --reason "cm1")
sleep 1
bp q q-cm n n1 e grade --verdict ship --reason "ok" >/dev/null
sleep 1

echo cm2 >> a.txt; git add a.txt; git commit -qm cm2
sha_cm2=$(git rev-parse HEAD)
t_cm2=$(now_iso)
bp q q-cm n n2 e handoff --commit "$sha_cm2" --reason "cm2" >/dev/null
n2_read=$(bp q q-cm n n2 r)
sleep 1
n2_grade=$(bp q q-cm n n2 e grade --verdict ship --reason "ok")

cm1_json_escaped=$(jq -Rs . <<< "$cm1_receipt")
n2_read_escaped=$(jq -Rs . <<< "$n2_read")
n2_grade_escaped=$(jq -Rs . <<< "$n2_grade")

cat > "$work/pi-codemode/2026-12-13T10-00-00-000Z_pi-cm-1.jsonl" <<EOF
{"type":"session","id":"pi-cm-1","cwd":"$work/repo"}
{"type":"message","id":"u1","timestamp":"$t_cm_start","message":{"role":"user","content":"run q-cm"}}
{"type":"message","id":"a1","timestamp":"$t_cm1","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"cm1","name":"codemode","arguments":{"code":"await handoffNode(node, sha);"}}],"usage":{"input":180,"output":40,"cacheRead":20,"cacheWrite":0,"totalTokens":240}}}
{"type":"message","id":"r1","timestamp":"$t_cm1","message":{"role":"toolResult","toolCallId":"cm1","toolName":"codemode","content":[{"type":"text","text":$cm1_json_escaped}],"isError":false}}
{"type":"message","id":"a2","timestamp":"$t_cm2","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"cm2","name":"codemode","arguments":{"code":"await readNode(node);"}}],"usage":{"input":90,"output":10,"cacheRead":0,"cacheWrite":0,"totalTokens":100}}}
{"type":"message","id":"r2","timestamp":"$t_cm2","message":{"role":"toolResult","toolCallId":"cm2","toolName":"codemode","content":[{"type":"text","text":$n2_read_escaped}],"isError":false}}
{"type":"message","id":"a3","timestamp":"$t_cm2","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"cm3","name":"codemode","arguments":{"code":"await gradeNode(node, 'ship');"}}],"usage":{"input":90,"output":10,"cacheRead":0,"cacheWrite":0,"totalTokens":100}}}
{"type":"message","id":"r3","timestamp":"$t_cm2","message":{"role":"toolResult","toolCallId":"cm3","toolName":"codemode","content":[{"type":"text","text":$n2_grade_escaped}],"isError":false}}
EOF

scrape_cm=$(bp q q-cm metrics scrape --pi-dir "$work/pi-codemode")
expect "cm scrape ok" "true" "$(jq -r '.ok' <<< "$scrape_cm")"
expect "cm helper handoff n1 authored=1" "1" "$(jq -r '.nodes.n1.authored' <<< "$scrape_cm")"
expect "cm helper handoff n1 author_missing=0" "0" "$(jq -r '.nodes.n1.author_missing' <<< "$scrape_cm")"
expect "cm read+grade-only n2 authored=0" "0" "$(jq -r '.nodes.n2.authored' <<< "$scrape_cm")"
expect "cm read+grade-only n2 author_missing=1" "1" "$(jq -r '.nodes.n2.author_missing' <<< "$scrape_cm")"

# Ticket #99: Pi codemode tools.bash with wrapped/prefixed JSON receipt + spanning toolCall/toolResult timestamps.
mkdir -p "$work/pi-codemode-wrapped"
t_cmw_call_before=$(now_iso)
sleep 1
bp q c q-cmw --type default >/dev/null
bp q q-cmw c n1 --kind code >/dev/null
bp q q-cmw c n2 --kind code >/dev/null
sleep 1

echo cmw1 >> a.txt; git add a.txt; git commit -qm cmw1
sha_cmw1=$(git rev-parse HEAD)
t_cmw1_res=$(now_iso)
cmw1_receipt=$(bp q q-cmw n n1 e handoff --commit "$sha_cmw1" --reason "cmw1")
sleep 1
bp q q-cmw n n1 e grade --verdict ship --reason "ok" >/dev/null
sleep 1

echo cmw2 >> a.txt; git add a.txt; git commit -qm cmw2
sha_cmw2=$(git rev-parse HEAD)
t_cmw2=$(now_iso)
bp q q-cmw n n2 e handoff --commit "$sha_cmw2" --reason "cmw2" >/dev/null
cmw2_read=$(bp q q-cmw n n2 r)
sleep 1
bp q q-cmw n n2 e grade --verdict ship --reason "ok" >/dev/null

cmw1_wrapped=$(jq -cn --arg out "stdout: $cmw1_receipt" '{stdout:$out,exitCode:0}' | jq -Rs .)
cmw2_wrapped=$(jq -cn --arg out "$cmw2_read" '{stdout:$out,exitCode:0}' | jq -Rs .)

cat > "$work/pi-codemode-wrapped/2026-12-13T11-00-00-000Z_pi-cmw-1.jsonl" <<EOF
{"type":"session","id":"pi-cmw-1","cwd":"$work/repo"}
{"type":"message","id":"u1","timestamp":"$t_cmw_call_before","message":{"role":"user","content":"run q-cmw"}}
{"type":"message","id":"a1","timestamp":"$t_cmw_call_before","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"cmw1","name":"codemode","arguments":{"code":"const args=['bp3','q',q,'n',n,'e','handoff','--commit',sha]; return await tools.bash({ command: args.join(' ') });"}}],"usage":{"input":210,"output":45,"cacheRead":15,"cacheWrite":0,"totalTokens":270}}}
{"type":"message","id":"r1","timestamp":"$t_cmw1_res","message":{"role":"toolResult","toolCallId":"cmw1","toolName":"codemode","content":[{"type":"text","text":$cmw1_wrapped}],"isError":false}}
{"type":"message","id":"a2","timestamp":"$t_cmw2","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"cmw2","name":"codemode","arguments":{"code":"return await tools.bash({ command: 'bp3 q q-cmw n n2 r' });"}}],"usage":{"input":80,"output":10,"cacheRead":0,"cacheWrite":0,"totalTokens":90}}}
{"type":"message","id":"r2","timestamp":"$t_cmw2","message":{"role":"toolResult","toolCallId":"cmw2","toolName":"codemode","content":[{"type":"text","text":$cmw2_wrapped}],"isError":false}}
EOF

scrape_cmw=$(bp q q-cmw metrics scrape --pi-dir "$work/pi-codemode-wrapped")
expect "cmw scrape ok" "true" "$(jq -r '.ok' <<< "$scrape_cmw")"
expect "cmw wrapped+spanning n1 authored=1" "1" "$(jq -r '.nodes.n1.authored' <<< "$scrape_cmw")"
expect "cmw wrapped+spanning n1 author_missing=0" "0" "$(jq -r '.nodes.n1.author_missing' <<< "$scrape_cmw")"
expect "cmw read-only n2 authored=0" "0" "$(jq -r '.nodes.n2.authored' <<< "$scrape_cmw")"
expect "cmw read-only n2 author_missing=1" "1" "$(jq -r '.nodes.n2.author_missing' <<< "$scrape_cmw")"

cmw_read=$(bp q q-cmw metrics r)
expect "cmw spanning n1 tokens_in=210" "210" "$(jq -r '.nodes.n1.cycles["1"].author.tokens_in' <<< "$cmw_read")"

echo "pi-metrics tests: ok ($n assertions)"
