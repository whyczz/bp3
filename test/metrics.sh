#!/usr/bin/env bash
# Thin real-git smoke fixture for `bp3 q <q> metrics scrape|r`: covers real
# `bp3 q n brief` verbatim vs edited brief checks (brief.2: va..vh) and
# human `resume --commit <rb>` split-brief verbatim parity (Ticket #134),
# plus idempotent rescrape and zero hidden bp3/* refs.
# Full Claude/Pi/Agy scrape, guard, usage, roles, stalls, unreadable, and
# partial-coverage matrices live in test/unit/test_metrics.ml.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=/dev/null
source "$root/test/grade-evidence.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/repo/bin" "$work/repo/plans" "$work/home" "$work/empty"
cp "$root/bin/bp3" "$work/repo/bin/"
cp "$root/_build/default/src/quest/main.exe" "$work/repo/g-bin"
cp "$root"/plans/*.yaml "$work/repo/plans/"
cd "$work/repo"
git init -q -b master && git config user.email t@t.t && git config user.name t
fixture_policy metrics-fx
printf 'check:\n\t@true\n' > Makefile
echo base > a.txt && git add . && git commit -qm base

export BP3_HARNESS=muse-code BP3_MODEL=test-model HOME="$work/home" BP3_DESKS_DIR="$work/desks"
export BP3_DB="${BP3_DB:-$work/bp3.sqlite}"
q() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
expect() { [ "$2" = "$3" ] || fail "$1: want '$2', got '$3'"; }
pi_brief() { # $1 dir $2 id $3 sec $4 prompt
  mkdir -p "$1"
  { jq -cn --arg id "$2" --arg ts "$3.050Z" '{type:"session",version:3,id:$id,timestamp:$ts,cwd:"/r"}'
    jq -cn --arg ts "$3.100Z" --arg p "$4" '{type:"message",id:"u1",parentId:null,timestamp:$ts,message:{role:"user",content:$p}}'
    printf '{"type":"message","id":"a1","parentId":"u1","timestamp":"%s.200Z","message":{"role":"assistant","model":"gpt-6.1-sol","provider":"openai","content":[{"type":"toolCall","id":"c1","name":"bash","arguments":{"command":"make check-full"}}],"usage":{"input":100,"output":10,"cacheRead":0,"cacheWrite":0,"totalTokens":110}}}\n' "$3"
    printf '{"type":"message","id":"r1","parentId":"a1","timestamp":"%s.500Z","message":{"role":"toolResult","toolCallId":"c1","toolName":"bash","content":[],"isError":false}}\n' "$3"
    printf '{"type":"message","id":"a2","parentId":"r1","timestamp":"%s.800Z","message":{"role":"assistant","model":"gpt-6.1-sol","provider":"openai","content":[{"type":"text","text":"VERDICT: ship"}],"usage":{"input":120,"output":5,"cacheRead":40,"cacheWrite":0,"totalTokens":165}}}\n' "$3"
  } > "$1/$3_$2.jsonl"
}
claude_brief() { # $1 file $2 sec $3 prompt
  mkdir -p "$(dirname "$1")"
  { jq -cn --arg ts "$2.100Z" --arg p "$3" '{type:"user",timestamp:$ts,sessionId:"s9",agentId:"g9",message:{role:"user",content:$p}}'
    printf '{"type":"assistant","timestamp":"%s.200Z","message":{"id":"m1","model":"claude-opus-5-5","content":[{"type":"tool_use","id":"t1"}],"usage":{"input_tokens":2,"output_tokens":10,"cache_read_input_tokens":0,"cache_creation_input_tokens":500}}}\n' "$2"
  } > "$1"
}

# 1. brief.2: verbatim vs edited briefs across Pi + Claude + multi-round + later-handoff cut
mkdir -p docs/quests/q4 docs/quests/q10
cat > context.json <<'JSON'
{"version":1,"repo":"metrics-fx","summary":"fx","chapters":{"terms":{"terms":[{"name":"quest","definition":"DAG"}]},"rules":{"languages":[{"name":"ocaml","ext":[".ml"],"files":[],"shebang":[],"runs_in":[],"libs":[]}],"data":{"ext":[".json"],"files":[]},"surfaces":{"bp3_cli":["bp3 q"],"skills":"md","driven_harnesses":["agy"],"forbidden_without_signoff":[]},"rules":[],"signoffs":[{"date":"2026-12-02","who":"owner","owner_words":"ok","signed":"stack"}]},"grading":{"title":"Grading","gate":{"command":"make check-full","notes":"Run."},"severity_policy":{"needs_fix_on":["critical","major"],"ship_with_followups_on":["minor"]},"rules":[{"id":"run-gate","severity":"critical","scope":"code","enforcement":"grader","text":"Run."}]},"claims":{"refresh_days":90,"dossier":"docs/dossiers/d.md","claims":[],"lessons":[]}}}
JSON
cat > docs/quests/q4/quest.json <<'JSON'
{"version":1,"quest":"q4","status":"active","title":"Q4","tldr":"t","bump":"patch","chapters":{"nodes":[{"id":"va","title":"va","intent":"va","output":"a","acceptance":{"objective":"GATE va","prove_by":["make check"],"done_when":"ok"}},{"id":"vb","title":"vb","intent":"vb","output":"b","acceptance":{"objective":"GATE vb","prove_by":["make check"],"done_when":"ok"}},{"id":"vc","title":"vc","intent":"vc","output":"c","acceptance":{"objective":"GATE vc","prove_by":["make check"],"done_when":"ok"}},{"id":"vd","title":"vd","intent":"vd","output":"d","acceptance":{"objective":"GATE vd","prove_by":["make check"],"done_when":"ok"}},{"id":"ve","title":"ve","intent":"ve","output":"e","acceptance":{"objective":"GATE ve","prove_by":["make check"],"done_when":"ok"}},{"id":"vf","title":"vf","intent":"vf","output":"f","acceptance":{"objective":"GATE vf","prove_by":["make check"],"done_when":"ok"}},{"id":"vg","title":"vg","intent":"vg","output":"g","acceptance":{"objective":"GATE vg","prove_by":["make check"],"done_when":"ok"}},{"id":"vh","title":"vh","intent":"vh","output":"h","acceptance":{"objective":"GATE vh","prove_by":["make check"],"done_when":"ok"}}]}}
JSON
cat > docs/quests/q10/quest.json <<'JSON'
{"version":1,"quest":"q10","status":"proposed","title":"Q10","tldr":"t","bump":"patch","chapters":{"nodes":[{"id":"nr","title":"nr","lane":"standard","intent":"nr","output":"nr.txt","acceptance":{"objective":"GATE nr","prove_by":["make check"],"done_when":"ok"}}]}}
JSON
git add context.json docs/quests/q4/quest.json docs/quests/q10/quest.json && git commit -qm "specs"
q c --file docs/quests/q4/quest.json >/dev/null
echo q4 > q4.txt && git add q4.txt && git commit -qm "q4 work"; c4=$(git rev-parse HEAD)
brief4() { q q4 n "$1" brief --desk /tmp | jq -r .brief; }
for nd in va vb vc vd ve vg vh; do q q4 u "$nd" handoff --commit "$c4" --reason work >/dev/null; done
sec=$(date -u +%Y-%m-%dT%H:%M:%S)
b_va=$(brief4 va)
expect "va brief renders acceptance" 1 "$(grep -cF 'GATE va' <<< "$b_va" || true)"
pi_brief "$work/pi4" grade-va-1 "$sec" "$b_va"
pi_brief "$work/pi4" grade-vb-1 "$sec" "$(brief4 vb)
Focus on parse.ml only."
pi_brief "$work/pi4" grade-vc-1 "$sec" "$(brief4 vc)"
fixture_grade q q4 u vc grade --verdict needs_fix --mechanical --reason "SENTINEL" >/dev/null
echo fix > vc.txt && git add vc.txt && git commit -qm "vc fix"; c4b=$(git rev-parse HEAD)
q q4 u vc handoff --commit "$c4b" --reason fix >/dev/null
pi_brief "$work/pi4" grade-vc-2 "$(date -u +%Y-%m-%dT%H:%M:%S)" "$(brief4 vc)"
fixture_grade q q4 u ve grade --verdict needs_fix --mechanical --reason x >/dev/null
echo vf > vf.txt && git add vf.txt && git commit -qm "vf"; cvf=$(git rev-parse HEAD)
echo ve > ve.txt && git add ve.txt && git commit -qm "ve"; cve=$(git rev-parse HEAD)
q q4 u ve handoff --commit "$cve" --reason fix >/dev/null
s0=$(date -u +%s); while [ "$(date -u +%s)" = "$s0" ]; do :; done
q q4 u vf handoff --commit "$cvf" --reason work >/dev/null
b_ve=$(brief4 ve)
expect "ve omits later vf handoff" 0 "$(grep -c "${cvf:0:7} (vf)" <<< "$b_ve" || true)"
pi_brief "$work/pi4" grade-ve-2 "$(date -u +%Y-%m-%dT%H:%M:%S)" "$b_ve"
sec3=$(date -u +%Y-%m-%dT%H:%M:%S)
claude_brief "$work/cl4/s9/subagents/agent-g9.jsonl" "$sec3" "$(brief4 vg)"
printf '{"toolUseId":"tu-g9"}\n' > "$work/cl4/s9/subagents/agent-g9.meta.json"
printf '{"type":"queue-operation","operation":"enqueue","timestamp":"%s.950Z","content":"<task-notification><tool-use-id>tu-g9</tool-use-id><usage><subagent_tokens>512</subagent_tokens><tool_uses>1</tool_uses><duration_ms>100</duration_ms></usage></task-notification>"}\n' "$sec3" >> "$work/cl4/s9.jsonl"
claude_brief "$work/cl4/s9/subagents/agent-h9.jsonl" "$sec3" "$(brief4 vh)
Ship it if make check passes."
for nd in va vb vc vd ve vf vg vh; do fixture_grade q q4 u "$nd" grade --verdict ship --verify-verdict pass --reason ok >/dev/null; done
out4=$(q q4 metrics scrape --claude-dir "$work/cl4" --pi-dir "$work/pi4" --agy-dir "$work/empty")
expect "va verbatim" "1 1 0" "$(jq -r '.nodes.va | "\(.self_checked) \(.brief_verbatim) \(.brief_edited)"' <<< "$out4")"
expect "vb edited" "1 0 1 13" "$(jq -r '.nodes.vb | "\(.self_checked) \(.brief_verbatim) \(.brief_edited) \(.written)"' <<< "$out4")"
expect "vc both verbatim" "2 2 0" "$(jq -r '.nodes.vc | "\(.self_checked) \(.brief_verbatim) \(.brief_edited)"' <<< "$out4")"
expect "vd owner" "1 0 0" "$(jq -r '.nodes.vd | "\(.owner) \(.brief_verbatim) \(.brief_edited)"' <<< "$out4")"
expect "ve verbatim" "1 1 0" "$(jq -r '.nodes.ve | "\(.self_checked) \(.brief_verbatim) \(.brief_edited)"' <<< "$out4")"
expect "vg claude checked verbatim" "1 1 0" "$(jq -r '.nodes.vg | "\(.checked) \(.brief_verbatim) \(.brief_edited)"' <<< "$out4")"
expect "vh claude unchecked edited" "1 0 1" "$(jq -r '.nodes.vh | "\(.unchecked) \(.brief_verbatim) \(.brief_edited)"' <<< "$out4")"
expect "idempotent rescrape" 0 "$(q q4 metrics scrape --claude-dir "$work/cl4" --pi-dir "$work/pi4" --agy-dir "$work/empty" | jq -r .nodes.va.written)"
expect "zero hidden bp3 refs" "" "$(git for-each-ref refs/heads/bp3/)"

# 2. Ticket #134: human resume --commit <rb> split brief stays brief_verbatim across c1 + c2
q c --file docs/quests/q10/quest.json >/dev/null
echo v1 > nr.txt && git add nr.txt && git commit -qm "nr c1"; c10_1=$(git rev-parse HEAD)
q q10 u nr handoff --commit "$c10_1" --reason c1 >/dev/null
s10a=$(date -u +%Y-%m-%dT%H:%M:%S)
pi_brief "$work/pi10" g-nr-c1 "$s10a" "$(q q10 n nr brief --role correctness --desk /tmp | jq -r .brief)"
pi_brief "$work/pi10" g-nr-c1c "$s10a" "$(q q10 n nr brief --role craft --desk /tmp | jq -r .brief)"
fixture_grade q q10 u nr grade --verdict needs_fix --reason wait >/dev/null && q q10 u nr block --reason scope >/dev/null
sed 's/GATE nr/GATE nr signed/' docs/quests/q10/quest.json > "$work/q10.tmp" && mv "$work/q10.tmp" docs/quests/q10/quest.json
git add docs/quests/q10/quest.json && git commit -qm "signed"; rb10=$(git rev-parse HEAD)
BP3_DECIDER=human q q10 u nr resume --commit "$rb10" --reason signed >/dev/null
echo v2 > nr.txt && git add nr.txt && git commit -qm "nr c2"; c10_2=$(git rev-parse HEAD)
q q10 u nr handoff --commit "$c10_2" --reason c2 >/dev/null
b10=$(q q10 n nr brief --role correctness --desk /tmp | jq -r .brief)
expect "Signed scope delta" 2 "$(grep -cF "Signed scope delta: \`git diff ${c10_1:0:7}..${rb10:0:7}\`" <<< "$b10" || true)"
expect "Author delta" 2 "$(grep -cF "Author delta: \`git diff ${rb10:0:7}..${c10_2:0:7}\`" <<< "$b10" || true)"
s10b=$(date -u +%Y-%m-%dT%H:%M:%S)
pi_brief "$work/pi10" g-nr-c2 "$s10b" "$b10"
pi_brief "$work/pi10" g-nr-c2c "$s10b" "$(q q10 n nr brief --role craft --desk /tmp | jq -r .brief)"
fixture_grade q q10 u nr grade --verdict ship --verify-verdict pass --reason ok >/dev/null
out10=$(q q10 metrics scrape --claude-dir "$work/empty" --pi-dir "$work/pi10" --agy-dir "$work/empty")
expect "q10 all 4 split briefs verbatim" "2 4 0" "$(jq -r '.nodes.nr | "\(.self_checked) \(.brief_verbatim) \(.brief_edited)"' <<< "$out10")"

echo "metrics tests: ok"
