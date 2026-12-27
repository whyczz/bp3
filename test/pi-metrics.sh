#!/usr/bin/env bash
# Thin black-box CLI smoke fixture for Pi metrics scrape (`PI_SESSION_ID` env
# propagation on real `bp3 q handoff`, invalid `PI_SESSION_ID` ignored, `metrics r`,
# `warden human-log --session`, and exit-1 mismatched integrity refusal).
# Full Pi codemode/cross-dir/micro-lane/interrupted-wait matrices live in test/unit/test_pi_tx.ml.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=/dev/null
source "$root/test/grade-evidence.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/repo/bin" "$work/repo/plans" "$work/home" "$work/pi-sessions" "$work/pi-bad"
cp "$root/bin/bp3" "$work/repo/bin/"
cp "$root/_build/default/src/quest/main.exe" "$work/repo/g-bin"
cp "$root"/plans/*.yaml "$work/repo/plans/"
cd "$work/repo"
git init -q -b master && git config user.email t@t.t && git config user.name t
fixture_policy pi-fx
echo base > a.txt && git add . && git commit -qm base

export BP3_HARNESS=pi BP3_MODEL=claude-sonnet-4-6 HOME="$work/home" BP3_DESKS_DIR="$work/desks" BP3_DB="$work/bp3.sqlite"
bp() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 "$@"; }
# shellcheck disable=SC2329 # invoked by fixture_grade
bp_q() { bp q "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
expect() { [ "$2" = "$3" ] || fail "$1: want '$2', got '$3'"; }

# 1. Real PI_SESSION_ID propagation on handoff + invalid PI_SESSION_ID non-blocking
bp q c q-pi --type default >/dev/null
bp q q-pi c n1 --kind code >/dev/null
bp q q-pi c n2 --kind code >/dev/null
echo c1 >> a.txt && git add a.txt && git commit -qm c1; sha1=$(git rev-parse HEAD)
PI_SESSION_ID=pi-smoke-1 bp q q-pi n n1 e handoff --commit "$sha1" --reason c1 >/dev/null
fixture_grade bp_q q-pi n n1 e grade --verdict ship --reason ok >/dev/null
PI_SESSION_ID="../bad id" bp q q-pi n n2 e handoff --commit "$sha1" --reason "invalid sid" >/dev/null
fixture_grade bp_q q-pi n n2 e grade --verdict ship --reason ok >/dev/null
sqlite3 "$BP3_DB" "
  UPDATE ledger_events SET ts='2026-12-18T10:00:00Z' WHERE quest='q-pi' AND edge='create';
  UPDATE ledger_events SET ts='2026-12-18T10:00:10Z' WHERE quest='q-pi' AND edge='handoff';
  UPDATE ledger_events SET ts='2026-12-18T10:00:20Z' WHERE quest='q-pi' AND edge='grade';
"
cat > "$work/pi-sessions/2026-12-18_pi-smoke-1.jsonl" <<EOF
{"type":"session","id":"pi-smoke-1","cwd":"$work/repo"}
{"type":"message","id":"u1","timestamp":"2026-12-18T10:00:01.000Z","message":{"role":"user","content":"run q-pi"}}
{"type":"message","id":"a1","timestamp":"2026-12-18T10:00:05.000Z","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"q1","name":"ask_question","arguments":{"prompt":"Ship?"}}],"usage":{"input":130,"output":25,"cacheRead":0,"cacheWrite":0,"totalTokens":155}}}
{"type":"message","id":"r1","timestamp":"2026-12-18T10:00:06.000Z","message":{"role":"toolResult","toolCallId":"q1","toolName":"ask_question","content":[{"type":"text","text":"{\\"answered\\":true,\\"selection\\":\\"yes\\"}"}],"isError":false}}
EOF
sc=$(bp q q-pi metrics scrape --pi-dir "$work/pi-sessions")
expect "n1 bound authored=1" "1 0" "$(jq -r '.nodes.n1 | "\(.authored) \(.author_missing)"' <<< "$sc")"
expect "n2 invalid-sid unbound" "0 1" "$(jq -r '.nodes.n2 | "\(.authored) \(.author_missing)"' <<< "$sc")"
mr=$(bp q q-pi metrics r)
expect "n1 run and tokens_in" "pi:pi-smoke-1 130" "$(jq -r '.nodes.n1.cycles["1"].author | "\(.run) \(.tokens_in)"' <<< "$mr")"
hl=$(bp warden human-log --session pi-smoke-1 --pi-dir "$work/pi-sessions" --format json)
expect "human-log ask_question" "yes" "$(jq -r '.interactions[] | select(.source == "ask_question") | .human_said' <<< "$hl")"

# 2. Exit-1 mismatched bad_usage integrity refusal
cat > "$work/pi-bad/2026-12-18_pi-bad.jsonl" <<EOF
{"type":"session","id":"pi-bad","cwd":"$work/repo"}
{"type":"message","id":"u1","timestamp":"2026-12-18T10:00:12.000Z","message":{"role":"user","content":"Grade n1 [correctness] at ${sha1:0:7} in quest q-pi, cycle 1."}}
{"type":"message","id":"a1","timestamp":"2026-12-18T10:00:15.000Z","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"text","text":"VERDICT: ship"}],"usage":{"input":10,"output":5,"cacheRead":0,"cacheWrite":0,"totalTokens":999}}}
EOF
rc=0; bad=$(bp q q-pi metrics scrape --pi-dir "$work/pi-bad") || rc=$?
expect "bad_usage exit 1" 1 "$rc"
expect "bad_usage mismatched" "false 1" "$(jq -r '"\(.ok) \(.nodes.n1.mismatched)"' <<< "$bad")"

echo "pi-metrics tests: ok"
