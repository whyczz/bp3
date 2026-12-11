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

echo "pi-metrics tests: ok ($n assertions)"
