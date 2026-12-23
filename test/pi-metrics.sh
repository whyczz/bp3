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

# Ticket #110: session-bound codemode helper handoffs via PI_SESSION_ID (strict session_id match,
# zero fallback onto overlapping peer, invalid PI_SESSION_ID ignored without blocking handoff).
mkdir -p "$work/pi-bound"
bp q c q-bound-a --type default >/dev/null
bp q q-bound-a c n1 --kind code >/dev/null
bp q c q-bound-b --type default >/dev/null
bp q q-bound-b c n1 --kind code >/dev/null
bp q c q-unbound --type default >/dev/null
bp q q-unbound c n1 --kind code >/dev/null
t_b_start=$(now_iso)
sleep 1

echo ba1 >> a.txt; git add a.txt; git commit -qm ba1
sha_ba1=$(git rev-parse HEAD)
t_ba1=$(now_iso)
PI_SESSION_ID=pi-bound-a bp q q-bound-a n n1 e handoff --commit "$sha_ba1" --reason "bound a" >/dev/null
PI_SESSION_ID=pi-bound-b bp q q-bound-b n n1 e handoff --commit "$sha_ba1" --reason "bound b" >/dev/null
# Invalid PI_SESSION_ID must not block handoff and must be omitted from ledger
PI_SESSION_ID="../bad id" bp q q-unbound n n1 e handoff --commit "$sha_ba1" --reason "invalid sid" >/dev/null
sleep 1
bp q q-bound-a n n1 e grade --verdict ship --reason "ok" >/dev/null
bp q q-bound-b n n1 e grade --verdict ship --reason "ok" >/dev/null
bp q q-unbound n n1 e grade --verdict ship --reason "ok" >/dev/null

# Opaque codemode helper calls: no expanded bp3 handoff command, no handoff JSON receipt.
cat > "$work/pi-bound/2026-12-18T12-00-00-000Z_pi-bound-a.jsonl" <<EOF
{"type":"session","id":"pi-bound-a","cwd":"$work/repo"}
{"type":"message","id":"u1","timestamp":"$t_b_start","message":{"role":"user","content":"run q-bound-a"}}
{"type":"message","id":"a1","timestamp":"$t_ba1","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"c1","name":"codemode","arguments":{"code":"await runOpaqueHelper();"}}],"usage":{"input":130,"output":25,"cacheRead":0,"cacheWrite":0,"totalTokens":155}}}
{"type":"message","id":"r1","timestamp":"$t_ba1","message":{"role":"toolResult","toolCallId":"c1","toolName":"codemode","content":[{"type":"text","text":"done"}],"isError":false}}
EOF

# Peer session pi-bound-b ALSO contains a legacy bash handoff string for q-bound-a to prove zero fallback.
cat > "$work/pi-bound/2026-12-18T12-00-00-000Z_pi-bound-b.jsonl" <<EOF
{"type":"session","id":"pi-bound-b","cwd":"$work/repo"}
{"type":"message","id":"u1","timestamp":"$t_b_start","message":{"role":"user","content":"run q-bound-b"}}
{"type":"message","id":"a1","timestamp":"$t_ba1","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"c2","name":"codemode","arguments":{"code":"await runOpaqueHelperB();"}}],"usage":{"input":240,"output":35,"cacheRead":0,"cacheWrite":0,"totalTokens":275}}}
{"type":"message","id":"r1","timestamp":"$t_ba1","message":{"role":"toolResult","toolCallId":"c2","toolName":"codemode","content":[{"type":"text","text":"done"}],"isError":false}}
EOF

scrape_ba=$(bp q q-bound-a metrics scrape --pi-dir "$work/pi-bound")
expect "bound-a scrape ok" "true" "$(jq -r '.ok' <<< "$scrape_ba")"
expect "bound-a authored=1" "1" "$(jq -r '.nodes.n1.authored' <<< "$scrape_ba")"
expect "bound-a author_missing=0" "0" "$(jq -r '.nodes.n1.author_missing' <<< "$scrape_ba")"
read_ba=$(bp q q-bound-a metrics r)
expect "bound-a run=pi:pi-bound-a" "pi:pi-bound-a" "$(jq -r '.nodes.n1.cycles["1"].author.run' <<< "$read_ba")"
expect "bound-a tokens_in=130" "130" "$(jq -r '.nodes.n1.cycles["1"].author.tokens_in' <<< "$read_ba")"

scrape_bb=$(bp q q-bound-b metrics scrape --pi-dir "$work/pi-bound")
expect "bound-b scrape ok" "true" "$(jq -r '.ok' <<< "$scrape_bb")"
expect "bound-b authored=1" "1" "$(jq -r '.nodes.n1.authored' <<< "$scrape_bb")"
read_bb=$(bp q q-bound-b metrics r)
expect "bound-b run=pi:pi-bound-b" "pi:pi-bound-b" "$(jq -r '.nodes.n1.cycles["1"].author.run' <<< "$read_bb")"
expect "bound-b tokens_in=240" "240" "$(jq -r '.nodes.n1.cycles["1"].author.tokens_in' <<< "$read_bb")"

# Unbound quest (invalid PI_SESSION_ID ignored) with two overlapping opaque sessions stays author_missing=1
scrape_unb=$(bp q q-unbound metrics scrape --pi-dir "$work/pi-bound")
expect "unbound invalid-sid authored=0" "0" "$(jq -r '.nodes.n1.authored' <<< "$scrape_unb")"
expect "unbound invalid-sid author_missing=1" "1" "$(jq -r '.nodes.n1.author_missing' <<< "$scrape_unb")"

# Remove bound session pi-bound-a (even if peer has legacy match for q-bound-miss) -> author_missing=1, zero fallback
mkdir -p "$work/pi-bound-missing"
bp q c q-bound-miss --type default >/dev/null
bp q q-bound-miss c n1 --kind code >/dev/null
t_miss_start=$(now_iso)
sleep 1
t_miss=$(now_iso)
PI_SESSION_ID=pi-bound-a bp q q-bound-miss n n1 e handoff --commit "$sha_ba1" --reason "bound miss" >/dev/null
sleep 1
bp q q-bound-miss n n1 e grade --verdict ship --reason "ok" >/dev/null
cat > "$work/pi-bound-missing/2026-12-18T12-00-00-000Z_pi-bound-b.jsonl" <<EOF
{"type":"session","id":"pi-bound-b","cwd":"$work/repo"}
{"type":"message","id":"u1","timestamp":"$t_miss_start","message":{"role":"user","content":"peer"}}
{"type":"message","id":"a1","timestamp":"$t_miss","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"c3","name":"bash","arguments":{"command":"bp3 q q-bound-miss n n1 e handoff --commit $sha_ba1 --reason peer"}}],"usage":{"input":999,"output":10,"cacheRead":0,"cacheWrite":0,"totalTokens":1009}}}
{"type":"message","id":"r1","timestamp":"$t_miss","message":{"role":"toolResult","toolCallId":"c3","toolName":"bash","content":[{"type":"text","text":"{\\"ok\\":true,\\"quest\\":\\"q-bound-miss\\",\\"node\\":\\"n1\\",\\"state\\":\\"handed_off\\",\\"commit\\":\\"$sha_ba1\\"}"}],"isError":false}}
EOF
scrape_miss=$(bp q q-bound-miss metrics scrape --pi-dir "$work/pi-bound-missing")
expect "bound-miss authored=0 (zero fallback)" "0" "$(jq -r '.nodes.n1.authored' <<< "$scrape_miss")"
expect "bound-miss author_missing=1" "1" "$(jq -r '.nodes.n1.author_missing' <<< "$scrape_miss")"
expect "bound-miss author_joins reason=session_not_found" "missing:session_not_found:pi-bound-a" \
  "$(jq -r '.nodes.n1.author_joins[0] | "\(.status):\(.reason):\(.session_id)"' <<< "$scrape_miss")"
expect "bound-miss keeps grade role_joins absent" "false" "$(jq -r '.nodes.n1 | has("role_joins")' <<< "$scrape_miss")"

# Ticket #149: cross-directory bound Pi author attribution (even when repo's own Pi session dir already exists)
repo_real=$(cd "$work/repo" && pwd -P)
repo_pi_slug="--$(printf '%s' "${repo_real#/}" | tr '/\\:' '---')--"
mkdir -p "$HOME/.pi/agent/sessions/$repo_pi_slug" "$HOME/.pi/agent/sessions/--outside-caps-dir--" "$work/pi-empty-explicit"
# Put an unrelated session in the repo's own Pi dir so default_pi_dirs() is non-empty
cat > "$HOME/.pi/agent/sessions/$repo_pi_slug/2026-12-22T09-00-00-000Z_unrelated-repo-sess.jsonl" <<EOF
{"type":"session","id":"unrelated-repo-sess","cwd":"$repo_real"}
{"type":"message","id":"u1","timestamp":"2026-12-22T09:00:01.000Z","message":{"role":"user","content":"hi"}}
EOF

bp q c q-xdir --type default >/dev/null
bp q q-xdir c n1 --kind code >/dev/null
t_xd_start=$(now_iso)
sleep 1
echo xd1 >> a.txt; git add a.txt; git commit -qm xd1
sha_xd1=$(git rev-parse HEAD)
t_xd1=$(now_iso)
PI_SESSION_ID=pi-xdir-1 bp q q-xdir n n1 e handoff --commit "$sha_xd1" --reason "xdir handoff" >/dev/null
sleep 1
bp q q-xdir n n1 e grade --verdict ship --reason "ok" >/dev/null

# Author session lives under an outside launch cwd slug (--outside-caps-dir--)
cat > "$HOME/.pi/agent/sessions/--outside-caps-dir--/2026-12-22T17-41-00-000Z_pi-xdir-1.jsonl" <<EOF
{"type":"session","id":"pi-xdir-1","cwd":"/tmp/outside-caps"}
{"type":"message","id":"u1","timestamp":"$t_xd_start","message":{"role":"user","content":"cd repo && induct"}}
{"type":"message","id":"a1","timestamp":"$t_xd1","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"xd1","name":"codemode","arguments":{"code":"await cdAndHandoff();"}}],"usage":{"input":175,"output":30,"cacheRead":0,"cacheWrite":0,"totalTokens":205}}}
{"type":"message","id":"r1","timestamp":"$t_xd1","message":{"role":"toolResult","toolCallId":"xd1","toolName":"codemode","content":[{"type":"text","text":"done"}],"isError":false}}
EOF

# Default scrape (no --pi-dir): resolves cross-dir bound session even with non-empty default_pi_dirs,
# without leaking --outside-caps-dir-- into .pi_dirs
scrape_xd=$(bp q q-xdir metrics scrape)
expect "xdir scrape ok" "true" "$(jq -r '.ok' <<< "$scrape_xd")"
expect "xdir authored=1" "1" "$(jq -r '.nodes.n1.authored' <<< "$scrape_xd")"
expect "xdir author_missing=0" "0" "$(jq -r '.nodes.n1.author_missing' <<< "$scrape_xd")"
expect "xdir omits empty author_joins" "false" "$(jq -r '.nodes.n1 | has("author_joins")' <<< "$scrape_xd")"
expect "xdir pi_dirs excludes outside dir" "0" "$(jq '[.pi_dirs[] | select(contains("outside-caps"))] | length' <<< "$scrape_xd")"
read_xd=$(bp q q-xdir metrics r)
expect "xdir run=pi:pi-xdir-1" "pi:pi-xdir-1" "$(jq -r '.nodes.n1.cycles["1"].author.run' <<< "$read_xd")"
expect "xdir tokens_in=175" "175" "$(jq -r '.nodes.n1.cycles["1"].author.tokens_in' <<< "$read_xd")"
# warden human-log --session <sid> without --pi-dir also resolves cross-directory Pi sessions
hlog_xd=$(bp warden human-log --session pi-xdir-1 --format json)
expect "xdir warden human-log ok" "true" "$(jq -r '.ok' <<< "$hlog_xd")"
expect "xdir warden human-log sid" "pi-xdir-1" "$(jq -r '.session_id' <<< "$hlog_xd")"

# Explicit --pi-dir stays strictly isolated (does NOT fall back to ~/.pi/agent/sessions/*/)
scrape_xd_iso=$(bp q q-xdir metrics scrape --pi-dir "$work/pi-empty-explicit")
expect "xdir explicit --pi-dir stays isolated" "0" "$(jq -r '.nodes.n1.authored' <<< "$scrape_xd_iso")"
expect "xdir explicit --pi-dir reports session_not_found" "missing:session_not_found:pi-xdir-1" \
  "$(jq -r '.nodes.n1.author_joins[0] | "\(.status):\(.reason):\(.session_id)"' <<< "$scrape_xd_iso")"

# Ticket #152: interrupted codemode wait leaf with unpaired toolCall followed by a substantive ship
# verdict stays mismatched (exit 1) and reports exact session_id, 1-based step, and missing tool_call_id.
mkdir -p "$work/pi-mtr"
bp q c q-mtr --type default >/dev/null
bp q q-mtr c n1 --kind code >/dev/null
echo mtr1 >> a.txt; git add a.txt; git commit -qm mtr1
sha_mtr=$(git rev-parse HEAD)
bp q q-mtr n n1 e handoff --commit "$sha_mtr" --reason "mtr handoff" >/dev/null
t_mtr_start=$(now_iso)
sleep 1
t_mtr_end=$(now_iso)
cat > "$work/pi-mtr/2026-12-22T18-00-00-000Z_3ed34a91-8921-4b8f-b63c-f7a84247b5f2.jsonl" <<EOF
{"type":"session","id":"3ed34a91-8921-4b8f-b63c-f7a84247b5f2","cwd":"$work/repo"}
{"type":"message","id":"u1","timestamp":"$t_mtr_start","message":{"role":"user","content":"Grade n1 [correctness] at ${sha_mtr:0:7} in quest q-mtr, cycle 1."}}
{"type":"message","id":"a1","timestamp":"$t_mtr_start","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"call_cm_wait_1","name":"codemode","arguments":{"code":"await waitForReceipt();"}}],"usage":{"input":110,"output":20,"cacheRead":0,"cacheWrite":0,"totalTokens":130}}}
{"type":"message","id":"a2","timestamp":"$t_mtr_end","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"text","text":"VERDICT: ship"}],"usage":{"input":120,"output":15,"cacheRead":0,"cacheWrite":0,"totalTokens":135}}}
EOF
bp q q-mtr n n1 e grade --verdict ship --reason "ok" >/dev/null
rc_mtr=0
scrape_mtr=$(bp q q-mtr metrics scrape --pi-dir "$work/pi-mtr") || rc_mtr=$?
expect "mtr interrupted wait exits 1" "1" "$rc_mtr"
expect "mtr ok=false" "false" "$(jq -r '.ok' <<< "$scrape_mtr")"
expect "mtr mismatched=1" "1" "$(jq -r '.nodes.n1.mismatched' <<< "$scrape_mtr")"
expect "mtr role_join detail" "mismatched:missing_tool_result:3ed34a91-8921-4b8f-b63c-f7a84247b5f2:3:call_cm_wait_1" \
  "$(jq -r '.nodes.n1.role_joins[0] | "\(.status):\(.reason):\(.session_id):\(.step):\(.tool_call_id)"' <<< "$scrape_mtr")"

# Ticket #150: micro-lane quest (expected_roles = [correctness]) distinguishing delayed in-window
# completion, post-grade delayed flush (time_window), absent transcript (missing_transcript),
# unexpected extra-role transcript (role_mismatch), and mismatched corrupt transcript (exit 1).
mkdir -p "$work/pi-micro" "$work/pi-micro-bad" docs/quests/q-micro docs/quests/q-micro-bad
cat > docs/quests/q-micro/quest.json <<'JSON'
{
  "version": 1,
  "quest": "q-micro",
  "status": "proposed",
  "title": "Q-Micro Diagnostics",
  "tldr": "Exercise micro-lane Pi grading joins and missing vs mismatched diagnostics.",
  "bump": "patch",
  "chapters": {
    "nodes": [
      {"id": "nm-delay", "title": "nm-delay", "lane": "micro", "intent": "delayed ok", "output": "a", "acceptance": {"objective": "a", "prove_by": ["make check"], "done_when": "ok"}},
      {"id": "nm-late", "title": "nm-late", "lane": "micro", "intent": "post-grade flush", "output": "b", "acceptance": {"objective": "b", "prove_by": ["make check"], "done_when": "ok"}},
      {"id": "nm-absent", "title": "nm-absent", "lane": "micro", "intent": "no file", "output": "c", "acceptance": {"objective": "c", "prove_by": ["make check"], "done_when": "ok"}},
      {"id": "nm-role", "title": "nm-role", "lane": "micro", "intent": "wrong role", "output": "d", "acceptance": {"objective": "d", "prove_by": ["make check"], "done_when": "ok"}}
    ]
  }
}
JSON
cat > docs/quests/q-micro-bad/quest.json <<'JSON'
{
  "version": 1,
  "quest": "q-micro-bad",
  "status": "proposed",
  "title": "Q-Micro Bad",
  "tldr": "Exercise micro-lane mismatched integrity failure.",
  "bump": "patch",
  "chapters": {
    "nodes": [
      {"id": "nm-bad", "title": "nm-bad", "lane": "micro", "intent": "bad usage", "output": "e", "acceptance": {"objective": "e", "prove_by": ["make check"], "done_when": "ok"}}
    ]
  }
}
JSON
git add docs/quests/q-micro/quest.json docs/quests/q-micro-bad/quest.json
git commit -qm "micro-lane quest specs"
bp q c q-micro --type default >/dev/null
for nd in nm-delay nm-late nm-absent nm-role; do bp q q-micro c "$nd" --kind code >/dev/null; done
bp q c q-micro-bad --type default >/dev/null
bp q q-micro-bad c nm-bad --kind code >/dev/null

echo m1 >> a.txt; git add a.txt; git commit -qm m1; sha_m1=$(git rev-parse HEAD)
echo m2 >> a.txt; git add a.txt; git commit -qm m2; sha_m2=$(git rev-parse HEAD)
echo m3 >> a.txt; git add a.txt; git commit -qm m3; sha_m3=$(git rev-parse HEAD)
echo m4 >> a.txt; git add a.txt; git commit -qm m4; sha_m4=$(git rev-parse HEAD)
echo m5 >> a.txt; git add a.txt; git commit -qm m5; sha_m5=$(git rev-parse HEAD)

bp q q-micro n nm-delay e handoff --commit "$sha_m1" --reason "delay" >/dev/null
bp q q-micro n nm-late e handoff --commit "$sha_m2" --reason "late" >/dev/null
bp q q-micro n nm-absent e handoff --commit "$sha_m3" --reason "absent" >/dev/null
bp q q-micro n nm-role e handoff --commit "$sha_m4" --reason "role" >/dev/null
bp q q-micro-bad n nm-bad e handoff --commit "$sha_m5" --reason "bad" >/dev/null
t_m_start=$(now_iso)
sleep 2
t_m_mid=$(now_iso)

# nm-delay: delayed in-window completion (2s gap inside handoff..grade window)
cat > "$work/pi-micro/2026-12-22T18-10-00-000Z_pi-micro-delay.jsonl" <<EOF
{"type":"session","id":"pi-micro-delay","cwd":"$work/repo"}
{"type":"message","id":"u1","timestamp":"$t_m_start","message":{"role":"user","content":"Grade nm-delay [correctness] at ${sha_m1:0:7} in quest q-micro, cycle 1."}}
{"type":"message","id":"a1","timestamp":"$t_m_mid","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"text","text":"VERDICT: ship"}],"usage":{"input":100,"output":20,"cacheRead":0,"cacheWrite":0,"totalTokens":120}}}
EOF

# nm-role: in-window transcript tagged [craft] on micro-lane node expecting only [correctness]
cat > "$work/pi-micro/2026-12-22T18-10-00-000Z_pi-micro-wrong-role.jsonl" <<EOF
{"type":"session","id":"pi-micro-wrong-role","cwd":"$work/repo"}
{"type":"message","id":"u1","timestamp":"$t_m_start","message":{"role":"user","content":"Grade nm-role [craft] at ${sha_m4:0:7} in quest q-micro, cycle 1."}}
{"type":"message","id":"a1","timestamp":"$t_m_mid","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"text","text":"VERDICT: ship"}],"usage":{"input":90,"output":15,"cacheRead":0,"cacheWrite":0,"totalTokens":105}}}
EOF

# nm-bad: corrupt bad_usage transcript on micro-lane node
cat > "$work/pi-micro-bad/2026-12-22T18-10-00-000Z_pi-micro-bad.jsonl" <<EOF
{"type":"session","id":"pi-micro-bad","cwd":"$work/repo"}
{"type":"message","id":"u1","timestamp":"$t_m_start","message":{"role":"user","content":"Grade nm-bad [correctness] at ${sha_m5:0:7} in quest q-micro-bad, cycle 1."}}
{"type":"message","id":"a1","timestamp":"$t_m_mid","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"text","text":"VERDICT: ship"}],"usage":{"input":90,"output":15,"cacheRead":0,"cacheWrite":0,"totalTokens":999}}}
EOF

for nd in nm-delay nm-late nm-absent nm-role; do bp q q-micro n "$nd" e grade --verdict ship --reason "ok" >/dev/null; done
bp q q-micro-bad n nm-bad e grade --verdict ship --reason "ok" >/dev/null
sleep 2
t_m_after=$(now_iso)

# nm-late: transcript finishes strictly after graded_at + 1s
cat > "$work/pi-micro/2026-12-22T18-10-00-000Z_pi-micro-late.jsonl" <<EOF
{"type":"session","id":"pi-micro-late","cwd":"$work/repo"}
{"type":"message","id":"u1","timestamp":"$t_m_start","message":{"role":"user","content":"Grade nm-late [correctness] at ${sha_m2:0:7} in quest q-micro, cycle 1."}}
{"type":"message","id":"a1","timestamp":"$t_m_after","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"text","text":"VERDICT: ship"}],"usage":{"input":80,"output":10,"cacheRead":0,"cacheWrite":0,"totalTokens":90}}}
EOF

rc_micro=0
scrape_micro=$(bp q q-micro metrics scrape --pi-dir "$work/pi-micro") || rc_micro=$?
expect "micro scrape exits 0 (unmeasured only)" "0" "$rc_micro"
expect "micro scrape ok=true" "true" "$(jq -r '.ok' <<< "$scrape_micro")"
expect "micro nm-delay self_checked=1 no role_joins" "1 false" \
  "$(jq -r '.nodes["nm-delay"] | "\(.self_checked) \(has("role_joins"))"' <<< "$scrape_micro")"
read_micro=$(bp q q-micro metrics r)
expect "micro nm-delay coverage complete" "true:correctness" \
  "$(jq -r '.nodes["nm-delay"].cycles["1"].coverage | "\(.complete):\(.measured_roles | join(","))"' <<< "$read_micro")"
expect "micro nm-late unmeasured time_window + session_id" "1 unmeasured:time_window:pi-micro-late" \
  "$(jq -r '.nodes["nm-late"] | "\(.owner) \(.role_joins[0].status):\(.role_joins[0].reason):\(.role_joins[0].session_id)"' <<< "$scrape_micro")"
expect "micro nm-absent unmeasured missing_transcript no session_id" "1 unmeasured:missing_transcript:false" \
  "$(jq -r '.nodes["nm-absent"] | "\(.owner) \(.role_joins[0].status):\(.role_joins[0].reason):\(.role_joins[0] | has("session_id"))"' <<< "$scrape_micro")"
expect "micro nm-role correctness unmeasured role_mismatch + session_id" "unmeasured:role_mismatch:pi-micro-wrong-role" \
  "$(jq -r '.nodes["nm-role"].role_joins[] | select(.role == "correctness") | "\(.status):\(.reason):\(.session_id)"' <<< "$scrape_micro")"

rc_mbad=0
scrape_mbad=$(bp q q-micro-bad metrics scrape --pi-dir "$work/pi-micro-bad") || rc_mbad=$?
expect "micro bad exits 1" "1" "$rc_mbad"
expect "micro bad ok=false" "false" "$(jq -r '.ok' <<< "$scrape_mbad")"
expect "micro bad role_join detail" "1 mismatched:bad_usage:pi-micro-bad:3:false" \
  "$(jq -r '.nodes["nm-bad"] | "\(.mismatched) \(.role_joins[0].status):\(.role_joins[0].reason):\(.role_joins[0].session_id):\(.role_joins[0].step):\(.role_joins[0] | has("tool_call_id"))"' <<< "$scrape_mbad")"

echo "pi-metrics tests: ok ($n assertions)"
