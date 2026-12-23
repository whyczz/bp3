#!/usr/bin/env bash
# metric-collectors (sink.1, scrape.1): metrics scrape joins grade
# edges to synthetic Claude Code subagent transcripts and appends
# samples to metrics.jsonl on each node's state branch, one commit
# per node; metrics r reads them back. Covers the outcome buckets
# (unchecked, owner, ambiguous), idempotence, the rollup staying
# untouched, and which ~/.claude/projects dirs are scanned.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=/dev/null
source "$root/test/grade-evidence.sh"
# Bash 3.2 can skip EXIT traps on successful background functions.
# The parent owns the common temporary root until all workers finish.
scratch=$(mktemp -d "${TMPDIR:-/tmp}/bp3-metrics.XXXXXX")
trap 'if [ -n "${scratch:-}" ] && [ -d "$scratch" ]; then find "$scratch" -delete; fi' EXIT
metrics_setup() {
work=$(mktemp -d "$scratch/group.XXXXXX")
mkdir -p "$work/repo/bin" "$work/repo/plans" "$work/home"
cp "$root/bin/bp3" "$work/repo/bin/"
# Don't put the executable in every detached grade checkout.
cp "$root/_build/default/src/quest/main.exe" "$work/g-bin"
cp "$root"/plans/*.yaml "$work/repo/plans/"
cd "$work/repo"
git init -q -b master
git config user.email t@t.t; git config user.name t
fixture_policy metrics-fx
printf 'check:\n\t./fixture-gate\n' > Makefile
echo base > a.txt; git add .; git commit -qm base

export BP3_HARNESS=muse-code BP3_MODEL=test-model HOME="$work/home" BP3_DESKS_DIR="$work/desks"
unset PI_SESSION_ID
export BP3_DB="$work/bp3.sqlite"
q() { BP3_Q_BIN="$work/g-bin" ./bin/bp3 q "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
n=0
expect() { # $1 label, $2 want, $3 got
  n=$((n + 1)); [ "$2" = "$3" ] || fail "$1: want '$2', got '$3'"; }
metric_count() { sqlite3 "$BP3_DB" "SELECT COUNT(*) FROM metrics WHERE quest='$1' AND node='$2';"; }
count() { metric_count q1 "$1"; }

# a subagent transcript: one prompt naming $node and $sha, two
# messages (one streamed over two lines), three tool calls, one of them
# answered (t1, 0.6 s: grade.tool_s)
transcript() { # $1 file $2 node $3 sha $4 second (YYYY-MM-DDTHH:MM:SS)
  mkdir -p "$(dirname "$1")"
  {
    printf '{"type":"user","timestamp":"%s.100Z","sessionId":"s1","agentId":"a1","message":{"role":"user","content":"Grade %s at %s."}}\n' "$4" "$2" "$3"
    printf '{"type":"assistant","timestamp":"%s.200Z","message":{"id":"m1","model":"claude-opus-5-5","content":[{"type":"tool_use","id":"t1"}],"usage":{"input_tokens":2,"output_tokens":10,"cache_read_input_tokens":0,"cache_creation_input_tokens":500}}}\n' "$4"
    printf '{"type":"assistant","timestamp":"%s.300Z","message":{"id":"m1","model":"claude-opus-5-5","content":[{"type":"tool_use","id":"t2"}],"usage":{"input_tokens":2,"output_tokens":40,"cache_read_input_tokens":0,"cache_creation_input_tokens":500}}}\n' "$4"
    printf '{"type":"user","timestamp":"%s.800Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}\n' "$4"
    printf '{"type":"assistant","timestamp":"%s.900Z","message":{"id":"m2","model":"claude-opus-5-5","content":[{"type":"tool_use","id":"t3"}],"usage":{"input_tokens":1,"output_tokens":5,"cache_read_input_tokens":500,"cache_creation_input_tokens":20}}}\n' "$4"
  } > "$1"
}

# the harness report: a .meta.json naming the spawning call, and a
# queue-operation enqueue line in the parent session file
harness_report() { # $1 transcript $2 tool-use id $3 context $4 tool uses $5 duration ms $6 second
  printf '{"toolUseId":"%s"}\n' "$2" > "${1%.jsonl}.meta.json"
  printf '{"type":"queue-operation","operation":"enqueue","timestamp":"%s.950Z","content":"<task-notification><tool-use-id>%s</tool-use-id><usage><subagent_tokens>%s</subagent_tokens><tool_uses>%s</tool_uses><duration_ms>%s</duration_ms></usage></task-notification>"}\n' \
    "$6" "$2" "$3" "$4" "$5" >> "$(dirname "$(dirname "$1")").jsonl"
}

new_commit() { # $1 quest $2 node -> a commit sha on HEAD
  local t blob tree idx="$work/idx-$1-$2"
  t=$(git rev-parse HEAD); rm -f "$idx"
  blob=$(printf 'work %s\n' "$2" | git hash-object -w --stdin)
  GIT_INDEX_FILE="$idx" git read-tree "$t"
  GIT_INDEX_FILE="$idx" git update-index --add --cacheinfo "100644,$blob,work-$2.txt"
  tree=$(GIT_INDEX_FILE="$idx" git write-tree)
  t=$(printf 'work %s\n' "$2" | git commit-tree "$tree" -p "$t")
  rm -f "$idx"; printf '%s' "$t"
}
}

pi_brief() { # $1 dir $2 id $3 second $4 prompt (raw text; jq escapes it)
  mkdir -p "$1"
  { jq -cn --arg id "$2" --arg ts "$3.050Z" '{type:"session",version:3,id:$id,timestamp:$ts,cwd:"/r"}'
    jq -cn --arg ts "$3.100Z" --arg p "$4" '{type:"message",id:"u1",parentId:null,timestamp:$ts,message:{role:"user",content:$p}}'
    printf '{"type":"message","id":"a1","parentId":"u1","timestamp":"%s.200Z","message":{"role":"assistant","model":"gpt-6.1-sol","provider":"openai","content":[{"type":"toolCall","id":"c1","name":"bash","arguments":{"command":"make check-full"}}],"usage":{"input":100,"output":10,"cacheRead":0,"cacheWrite":0,"totalTokens":110}}}\n' "$3"
    printf '{"type":"message","id":"r1","parentId":"a1","timestamp":"%s.500Z","message":{"role":"toolResult","toolCallId":"c1","toolName":"bash","content":[],"isError":false}}\n' "$3"
    printf '{"type":"message","id":"a2","parentId":"r1","timestamp":"%s.800Z","message":{"role":"assistant","model":"gpt-6.1-sol","provider":"openai","content":[{"type":"text","text":"VERDICT: ship"}],"usage":{"input":120,"output":5,"cacheRead":40,"cacheWrite":0,"totalTokens":165}}}\n' "$3"
  } > "$1/$3_$2.jsonl"
}

audit_windows() {
metrics_setup

claude="$work/claude"; mkdir -p "$claude"
q c q1 >/dev/null
for node in na nb nc; do q q1 c "$node" >/dev/null; done

# the author's main session: its own messages (one streamed over two
# lines), a subagent's line that must not count, and the Bash call that
# cast the handoff, the commit only in its result
author_lines() { # $1 session file $2 node $3 second
  {
    printf '{"type":"assistant","timestamp":"%s.100Z","isSidechain":false,"sessionId":"s1","message":{"id":"w1","model":"claude-opus-5-5","content":[{"type":"tool_use","id":"tw1","name":"Read","input":{}}],"usage":{"input_tokens":3,"output_tokens":30,"cache_read_input_tokens":1000,"cache_creation_input_tokens":100}}}\n' "$3"
    printf '{"type":"assistant","timestamp":"%s.200Z","isSidechain":false,"sessionId":"s1","message":{"id":"w1","model":"claude-opus-5-5","content":[],"usage":{"input_tokens":3,"output_tokens":60,"cache_read_input_tokens":1000,"cache_creation_input_tokens":100}}}\n' "$3"
    printf '{"type":"assistant","timestamp":"%s.300Z","isSidechain":true,"sessionId":"s1","message":{"id":"sub","model":"claude-opus-5-5","content":[],"usage":{"input_tokens":9,"output_tokens":9999,"cache_read_input_tokens":9999,"cache_creation_input_tokens":9}}}\n' "$3"
    # shellcheck disable=SC2016  # the command text is data; nothing expands
    printf '{"type":"assistant","timestamp":"%s.400Z","isSidechain":false,"sessionId":"s1","message":{"id":"w2","model":"claude-opus-5-5","content":[{"type":"tool_use","id":"th1","name":"Bash","input":{"command":"bp3 q q1 u %s handoff --commit \\"$(git rev-parse HEAD)\\" --reason work"}}],"usage":{"input_tokens":1,"output_tokens":5,"cache_read_input_tokens":2000,"cache_creation_input_tokens":10}}}\n' "$3" "$2"
  } >> "$1"
}
author_result() { # $1 session file $2 commit
  printf '{"type":"user","timestamp":"2099-01-01T00:00:00.000Z","isSidechain":false,"message":{"content":[{"type":"tool_result","tool_use_id":"th1","content":"{\\"ok\\":true,\\"state\\":\\"handed_off\\",\\"commit\\":\\"%s\\"}"}]}}\n' "$2" >> "$1"
}

# na: authored in session s1; one grader transcript in the window, its
# harness report agrees, and one junk line rides along; nb: owner
# graded, no author session; nc: two transcripts name it, so the
# grade join refuses
for node in na nb nc; do
  sha=$(new_commit q1 "$node")
  asec=$(date -u +%Y-%m-%dT%H:%M:%S)
  if [ "$node" = na ]; then author_lines "$claude/s1.jsonl" na "$asec"; fi
  q q1 u "$node" handoff --commit "$sha" --reason work >/dev/null
  if [ "$node" = na ]; then author_result "$claude/s1.jsonl" "$sha"; fi
  if [ "$node" = nb ]; then nb_sha=$sha nb_sec=$asec; fi
  sec=$(date -u +%Y-%m-%dT%H:%M:%S)
  case "$node" in
    na) transcript "$claude/s1/subagents/agent-a1.jsonl" "$node" "$sha" "$sec"
        echo 'not json' >> "$claude/s1/subagents/agent-a1.jsonl"
        harness_report "$claude/s1/subagents/agent-a1.jsonl" toolu_a1 526 3 800 "$sec" ;;
    nc) transcript "$claude/s2/subagents/agent-c1.jsonl" "$node" "$sha" "$sec"
        transcript "$claude/s2/subagents/agent-c2.jsonl" "$node" "$sha" "$sec" ;;
  esac
  fixture_grade q q1 u "$node" grade --verdict ship --verify-verdict pass --reason ok >/dev/null
done

# s3: another session that worked during nb's window, then, after every
# handoff, greps nb's ledger; its result names handed_off and nb's
# commit, but it is a read, not the cast (grader, scrape.2 round 1), so
# nb stays author_missing
rsec=2099-01-01T00:00:00   # well after every window: a later read
printf '{"type":"assistant","timestamp":"%s.500Z","isSidechain":false,"sessionId":"s3","message":{"id":"r0","model":"claude-opus-5-5","content":[],"usage":{"input_tokens":1,"output_tokens":7,"cache_read_input_tokens":1,"cache_creation_input_tokens":1}}}\n' "$nb_sec" > "$claude/s3.jsonl"
printf '{"type":"assistant","timestamp":"%s.900Z","isSidechain":false,"sessionId":"s3","message":{"id":"r1","model":"claude-opus-5-5","content":[{"type":"tool_use","id":"tr1","name":"Bash","input":{"command":"./bin/bp3 q q1 n nb r | jq .ledger[] | grep handoff"}}],"usage":{"input_tokens":1,"output_tokens":1,"cache_read_input_tokens":1,"cache_creation_input_tokens":1}}}\n' "$rsec" >> "$claude/s3.jsonl"
printf '{"type":"user","timestamp":"%s.950Z","isSidechain":false,"message":{"content":[{"type":"tool_result","tool_use_id":"tr1","content":"{\\"edge\\":\\"handoff\\",\\"to\\":\\"handed_off\\",\\"commit\\":\\"%s\\"}"}]}}\n' "$rsec" "$nb_sha" >> "$claude/s3.jsonl"

# s4: inside nb's window, another session hands off ANOTHER quest's
# node nb (ids repeat across quests) and gets a result cut to
# {ok, state}; it never names q1, so it is not nb's cast (grader,
# scrape.2 round 2)
# shellcheck disable=SC2016  # the command text is data; nothing expands
printf '{"type":"assistant","timestamp":"%s.600Z","isSidechain":false,"sessionId":"s4","message":{"id":"o1","model":"claude-opus-5-5","content":[{"type":"tool_use","id":"to1","name":"Bash","input":{"command":"bp3 q some-other-quest n nb e handoff --commit \\"$SHA\\" | jq -c ."}}],"usage":{"input_tokens":1,"output_tokens":3,"cache_read_input_tokens":1,"cache_creation_input_tokens":1}}}\n' "$nb_sec" > "$claude/s4.jsonl"
printf '{"type":"user","timestamp":"%s.700Z","isSidechain":false,"message":{"content":[{"type":"tool_result","tool_use_id":"to1","content":"{\\"ok\\":true,\\"state\\":\\"handed_off\\"}"}]}}\n' "$nb_sec" >> "$claude/s4.jsonl"

# s5 (grader probe C, round 3): inside nb's window a cast of another node in
# q1 names nb in its --reason; s6 (probe F3): another quest's nb cast and
# a read of ours in one command. Neither casts q1's nb.
# shellcheck disable=SC2016  # the command text is data; nothing expands
printf '{"type":"assistant","timestamp":"%s.650Z","isSidechain":false,"sessionId":"s5","message":{"id":"c1","model":"claude-opus-5-5","content":[{"type":"tool_use","id":"tc1","name":"Bash","input":{"command":"bp3 q q1 n nz e handoff --commit \\"$C\\" --reason unblocks-nb | jq -c ."}}],"usage":{"input_tokens":1,"output_tokens":3,"cache_read_input_tokens":1,"cache_creation_input_tokens":1}}}\n' "$nb_sec" > "$claude/s5.jsonl"
printf '{"type":"user","timestamp":"%s.660Z","isSidechain":false,"message":{"content":[{"type":"tool_result","tool_use_id":"tc1","content":"{\\"ok\\":true,\\"state\\":\\"handed_off\\"}"}]}}\n' "$nb_sec" >> "$claude/s5.jsonl"
# shellcheck disable=SC2016  # the command text is data; nothing expands
printf '{"type":"assistant","timestamp":"%s.670Z","isSidechain":false,"sessionId":"s6","message":{"id":"f1","model":"claude-opus-5-5","content":[{"type":"tool_use","id":"tf1","name":"Bash","input":{"command":"bp3 q other-quest n nb e handoff --commit \\"$S\\" | jq -c .; bp3 q q1 n nb r | jq -c ."}}],"usage":{"input_tokens":1,"output_tokens":3,"cache_read_input_tokens":1,"cache_creation_input_tokens":1}}}\n' "$nb_sec" > "$claude/s6.jsonl"
printf '{"type":"user","timestamp":"%s.680Z","isSidechain":false,"message":{"content":[{"type":"tool_result","tool_use_id":"tf1","content":"{\\"ok\\":true,\\"quest\\":\\"other-quest\\",\\"node\\":\\"nb\\",\\"state\\":\\"handed_off\\"}\\n{\\"quest\\":\\"q1\\",\\"node\\":\\"nb\\",\\"state\\":\\"handed_off\\"}"}]}}\n' "$nb_sec" >> "$claude/s6.jsonl"

# q2/nd: the harness report counts 4 tool calls, the transcript 3
q c q2 >/dev/null; q q2 c nd >/dev/null
sha=$(new_commit q2 nd)
q q2 u nd handoff --commit "$sha" --reason work >/dev/null
sec=$(date -u +%Y-%m-%dT%H:%M:%S)
transcript "$work/claude2/s9/subagents/agent-d1.jsonl" nd "$sha" "$sec"
harness_report "$work/claude2/s9/subagents/agent-d1.jsonl" toolu_d1 526 4 800 "$sec"
fixture_grade q q2 u nd grade --verdict ship --verify-verdict pass --reason ok >/dev/null

# --- today's surface: refusals ---
expect "unknown quest" E_NOT_FOUND "$(q nope metrics r | jq -r .error.code || true)"
expect "unknown verb" E_USAGE "$(q q1 metrics nope | jq -r .error.code || true)"
expect "help names scrape" yes "$(q q1 metrics -h | grep -q 'metrics scrape' && echo yes)"

# --- guard.1: a repo a newer MAJOR bp3 stamped refuses a scrape that has
# samples to write, E_VERSION_AHEAD, no rows inserted. Run in a copy, so the
# cases below still see an unscraped repo. ---
cp -R "$work/repo" "$work/ahead"
cp "$BP3_DB" "$work/ahead.sqlite"
ahead_root=$(cd "$work/ahead" && pwd -P)
sqlite3 "$work/ahead.sqlite" "
  UPDATE repos SET root_path='$ahead_root';
  INSERT INTO ledger_events(repo_id,quest,node,seq,ts,edge,from_st,to_st,cycle,commit_sha,verdict,reason,harness,model,decider,bp3_version,run_id,checkpoint,extra_json)
  SELECT repo_id,'q1','nc',99,'2026-01-01T00:00:00Z','note','todo','todo',1,NULL,NULL,'fixture stamp','t','t','agent','99.0.0','',NULL,'{}'
  FROM nodes WHERE quest='q1' AND node='nc';
"
ahead_out=$(
  cd "$work/ahead"
  cnt0=$(sqlite3 "$work/ahead.sqlite" "SELECT COUNT(*) FROM metrics;")
  rc=0; out=$(BP3_DB="$work/ahead.sqlite" q q1 metrics scrape --claude-dir "$claude" 2>&1) || rc=$?
  cnt1=$(sqlite3 "$work/ahead.sqlite" "SELECT COUNT(*) FROM metrics;")
  echo "$rc $(jq -r .error.code <<< "$out") $([ "$cnt0" = "$cnt1" ] && echo unmoved || echo moved)"
)
expect "major-ahead scrape refuses, no metrics written" "1 E_VERSION_AHEAD unmoved" "$ahead_out"

# --- usage.1: a usage-less line inside na's author window means the
# window writes nothing (author_bad_usage, exit 1), as a mismatched grade
# does; the same line outside every window changes nothing. Run in
# copies, so the cases below still see an unscraped repo. ---
na_ts=$(head -1 "$claude/s1.jsonl" | jq -r .timestamp)   # na's first author line
bad_usage_scrape() { # $1 copy name, $2 timestamp of the usage-less line -> "rc authored bad written"
  cp -R "$work/repo" "$work/$1"; cp -R "$claude" "$work/$1-claude"
  cp "$BP3_DB" "$work/$1.sqlite"
  local copy_root; copy_root=$(cd "$work/$1" && pwd -P)
  sqlite3 "$work/$1.sqlite" "UPDATE repos SET root_path='$copy_root';"
  printf '{"type":"assistant","timestamp":"%s","isSidechain":false,"sessionId":"s1","message":{"id":"w9","model":"claude-opus-5-5","content":[],"usage":{"input_tokens":1,"cache_read_input_tokens":1,"cache_creation_input_tokens":1}}}\n' "$2" >> "$work/$1-claude/s1.jsonl"
  ( cd "$work/$1"
    rc=0; out=$(BP3_DB="$work/$1.sqlite" q q1 metrics scrape --claude-dir "$work/$1-claude") || rc=$?
    echo "$rc $(jq -r '.nodes.na | "\(.authored) \(.author_bad_usage) \(.written)"' <<< "$out")" )
}
expect "usage-less line in na's window: nothing authored, exit 1" "1 0 1 13" "$(bad_usage_scrape bad-in "${na_ts%.100Z}.250Z")"
expect "usage-less line outside every window: na authored" "0 1 0 23" "$(bad_usage_scrape bad-out 2098-01-01T00:00:00.000Z)"

# --- scrape: buckets, samples, SQLite rows with zero hidden git refs ---
rollup_before=$(q r q1 | jq -S 'del(.nodes[].timing)')
na0=$(count na) nb0=$(count nb) nc0=$(count nc)
out=$(q q1 metrics scrape --claude-dir "$claude")
expect "scrape ok" true "$(jq -r .ok <<< "$out")"
expect "na checked against its report" 1 "$(jq -r .nodes.na.checked <<< "$out")"
expect "na written: 13 grade (12 + 1 role) + 10 author" 23 "$(jq -r .nodes.na.written <<< "$out")"
expect "na junk line counted, not read as zero" 1 "$(jq -r .nodes.na.skipped_lines <<< "$out")"
expect "nb owner" 1 "$(jq -r .nodes.nb.owner <<< "$out")"
expect "nc ambiguous" 1 "$(jq -r .nodes.nc.ambiguous <<< "$out")"
expect "nc writes nothing" 0 "$(jq -r .nodes.nc.written <<< "$out")"
expect "na 23 metric rows" $((na0 + 23)) "$(count na)"
expect "nb no rows" "$nb0" "$(count nb)"
expect "nc no rows" "$nc0" "$(count nc)"
expect "zero hidden bp3 refs" "" "$(git for-each-ref refs/heads/bp3/)"
expect "rollup untouched" "$rollup_before" "$(q r q1 | jq -S 'del(.nodes[].timing)')"

# --- metrics r: the numbers the transcript holds, counted once ---
grade=$(q q1 metrics r | jq -c '.nodes.na.cycles["1"].grade')
expect "tool calls" 3 "$(jq -r .tool_calls <<< "$grade")"
expect "wall" 0.8 "$(jq -r .wall_s <<< "$grade")"
expect "active_s" 0.8 "$(jq -r .active_s <<< "$grade")"
expect "grade tool time: t1's span, the unanswered calls count nothing" 0.6 "$(jq -r .tool_s <<< "$grade")"
author=$(q q1 metrics r | jq -c '.nodes.na.cycles["1"].author')
expect "author times written" "true true true" "$(jq -r '"\(has("wall_s")) \(has("active_s")) \(has("tool_s"))"' <<< "$author")"
expect "author times: 0 <= tool <= active <= wall" true "$(jq -r '0 <= .tool_s and .tool_s <= .active_s and .active_s <= .wall_s' <<< "$author")"
expect "rollup carries author wall and active stats" "true true" "$(q q1 metrics r | jq -r '"\(.rollup.author_wall_s | type == "object") \(.rollup.author_active_s | type == "object")"')"
expect "output, last snapshot" 45 "$(jq -r .tokens_out <<< "$grade")"
expect "cache write" 520 "$(jq -r .tokens_cache_write <<< "$grade")"
expect "context end" 526 "$(jq -r .context_end <<< "$grade")"
expect "run" claude:s1/a1 "$(jq -r .run <<< "$grade")"
expect "owner node has no samples" false "$(q q1 metrics r | jq -c '.nodes.nb.cycles["1"] | has("grade") or has("author")')"

# --- derive.1: timing from the ledger, roll-ups, computed on read ---
view=$(q q1 metrics r)
expect "per-cycle todo sums to the rollup's dwell" "$(q r q1 | jq -c '[.nodes[] | {(.node): (.timing.dwell_s.todo // 0)}] | add')" \
  "$(jq -c '[.nodes | to_entries[] | {(.key): ([.value.cycles[].timing.todo_s // 0] | add // 0)}] | add' <<< "$view")"
expect "quest rollup: grades and measured" "3 1" "$(jq -r '"\(.rollup.grades) \(.rollup.grades_measured)"' <<< "$view")"
expect "quest rollup: handoffs and measured" "3 1" "$(jq -r '"\(.rollup.handoffs) \(.rollup.handoffs_measured)"' <<< "$view")"
expect "quest rollup: median grade wall" 0.8 "$(jq -r .rollup.grade_wall_s.median <<< "$view")"
expect "quest rollup: median grade active" 0.8 "$(jq -r .rollup.grade_active_s.median <<< "$view")"
expect "na rollup: author cache read" 3000 "$(jq -r .nodes.na.rollup.spend.author.tokens_cache_read <<< "$view")"
expect "derived timing is never written" 23 "$(count na)"

# --- author window: the session that cast na's handoff, counted once ---
expect "na authored" 1 "$(jq -r .nodes.na.authored <<< "$out")"
expect "nb no session: author_missing, not zero" 1 "$(jq -r .nodes.nb.author_missing <<< "$out")"
expect "a later read of nb is not its author" 0 "$(jq -r .nodes.nb.authored <<< "$out")"
author=$(q q1 metrics r | jq -c '.nodes.na.cycles["1"].author')
expect "author tool calls" 2 "$(jq -r .tool_calls <<< "$author")"
expect "author output, last snapshot, no subagent line" 65 "$(jq -r .tokens_out <<< "$author")"
expect "author cache read" 3000 "$(jq -r .tokens_cache_read <<< "$author")"
expect "author run is the session" claude:s1 "$(jq -r .run <<< "$author")"
expect "sink is GENERATED SQLite rows" 23 "$(count na)"

# --- idempotent: a second scrape writes nothing ---
c_before=$(count na)
out=$(q q1 metrics scrape --claude-dir "$claude")
expect "rescrape written" 0 "$(jq -r .nodes.na.written <<< "$out")"
expect "rescrape skipped" 23 "$(jq -r .nodes.na.skipped <<< "$out")"
expect "rescrape no new rows" "$c_before" "$(count na)"

# --- default dirs: main repo, central desks bucket, and legacy .bp3/worktrees/, nothing else ---
slug=$(git rev-parse --show-toplevel | tr '/.' '--')
central_derived=$(BP3_Q_BIN="$work/g-bin" ./bin/bp3 harness desk derive q1 na R1 | jq -r '.path')
central_bucket="${central_derived%/runs/q1/na/R1}"
central_slug=$(printf '%s' "$central_bucket" | tr '/.' '--')
other_slug=$(printf '%s' "$work/desks/other-deadbeef" | tr '/.' '--')
projects="$HOME/.claude/projects"
mkdir -p "$projects"
out=$(q q1 metrics scrape)
expect "no projects dir entries" 0 "$(jq -r '.dirs | length' <<< "$out")"
repo_key="${central_bucket##*/}"
legacy_home_bucket="$HOME/.bp3/desks/$repo_key"
legacy_home_slug=$(printf '%s' "$legacy_home_bucket" | tr '/.' '--')
mkdir -p \
  "$projects/$slug" \
  "$projects/$central_slug-quests-q1" \
  "$projects/$central_slug-runs-q1-na-r1" \
  "$projects/$legacy_home_slug-quests-q1" \
  "$projects/$slug--bp3-worktrees-q1" \
  "$projects/$slug-sibling" \
  "$projects/$other_slug-quests-q1"
cp -R "$claude/s1" "$projects/$slug--bp3-worktrees-q1/"      # legacy desk's dir: scanned
cp -R "$claude/s2" "$projects/$slug-sibling/"                # sibling repo's: never scanned
cp -R "$claude/s2" "$projects/$other_slug-quests-q1/"        # other repo's central bucket: never scanned
out=$(q q1 metrics scrape)
want_claude=$(printf '%s\n' \
  "$projects/$slug" \
  "$projects/$central_slug-quests-q1" \
  "$projects/$central_slug-runs-q1-na-r1" \
  "$projects/$legacy_home_slug-quests-q1" \
  "$projects/$slug--bp3-worktrees-q1" | LC_ALL=C sort | paste -sd, -)
expect "default Claude dirs: main + central + legacy home + legacy local only" "$want_claude" "$(jq -r '.dirs | join(",")' <<< "$out")"
expect "desk transcript already counted" 13 "$(jq -r .nodes.na.skipped <<< "$out")"
expect "no parent session copied: unchecked" 1 "$(jq -r .nodes.na.unchecked <<< "$out")"
expect "sibling and other central bucket stay out" 1 "$(jq -r .nodes.nc.owner <<< "$out")"

# --- a transcript that disagrees with its report writes nothing, exit 1 ---
nd0=$(metric_count q2 nd)
rc=0; out=$(q q2 metrics scrape --claude-dir "$work/claude2") || rc=$?
expect "mismatch exits 1" 1 "$rc"
expect "mismatch not ok" false "$(jq -r .ok <<< "$out")"
expect "nd mismatched" 1 "$(jq -r .nodes.nd.mismatched <<< "$out")"

# --- pi-metrics scrape.1: pi grader sessions join like Claude transcripts.
# pa: one pi session names it -> self_checked, written as pi:<id>;
# pb: a pi session and a Claude transcript both name it -> ambiguous;
# pc: a pi session whose total is off by one -> mismatched, exit 1 ---
pi_session() { # $1 dir $2 id $3 node $4 sha $5 second $6 total of the last line [$7 prompt, JSON-escaped]
  mkdir -p "$1"
  {
    printf '{"type":"session","version":3,"id":"%s","timestamp":"%s.050Z","cwd":"/r"}\n' "$2" "$5"
    printf '{"type":"message","id":"u1","parentId":null,"timestamp":"%s.100Z","message":{"role":"user","content":"%s"}}\n' "$5" "${7:-Grade $3 at ${4:0:7}.}"
    printf '{"type":"message","id":"a1","parentId":"u1","timestamp":"%s.200Z","message":{"role":"assistant","model":"gpt-6.1-sol","provider":"openai","content":[{"type":"toolCall","id":"c1","name":"bash","arguments":{"command":"make check-full"}}],"usage":{"input":100,"output":10,"cacheRead":0,"cacheWrite":0,"totalTokens":110}}}\n' "$5"
    printf '{"type":"message","id":"r1","parentId":"a1","timestamp":"%s.500Z","message":{"role":"toolResult","toolCallId":"c1","toolName":"bash","content":[],"isError":false}}\n' "$5"
    printf '{"type":"message","id":"a2","parentId":"r1","timestamp":"%s.800Z","message":{"role":"assistant","model":"gpt-6.1-sol","provider":"openai","content":[{"type":"text","text":"VERDICT: ship"}],"usage":{"input":120,"output":5,"cacheRead":40,"cacheWrite":0,"totalTokens":%s}}}\n' "$5" "$6"
  } > "$1/$5_$2.jsonl"
}
pi3="$work/pi3"; claude3="$work/claude3"; mkdir -p "$claude3"
q c q3 >/dev/null
for node in pa pb pc pd pe; do q q3 c "$node" >/dev/null; done
for node in pa pb pc pd pe; do
  sha=$(new_commit q3 "$node")
  q q3 u "$node" handoff --commit "$sha" --reason work >/dev/null
  sec=$(date -u +%Y-%m-%dT%H:%M:%S)
  case "$node" in
    pa) pi_session "$pi3" "grade-pa-1" pa "$sha" "$sec" 165 ;;
    pb) pi_session "$pi3" "grade-pb-1" pb "$sha" "$sec" 165
        transcript "$claude3/s7/subagents/agent-b1.jsonl" pb "$sha" "$sec" ;;
    pc) pi_session "$pi3" "grade-pc-1" pc "$sha" "$sec" 166 ;;
    # measure.1 cycle 2: pd's own grader names it on its first line; another
    # brief names pd's commit only further down (its previous-round part)
    pd) pi_session "$pi3" "grade-pd-1" pd "$sha" "$sec" 165
        pi_session "$pi3" "grade-px-1" pd "$sha" "$sec" 165 "Grade px at 1111111 in quest q3, cycle 2.\\nOther nodes' commits in that range: ${sha:0:7} (pd)." ;;
    # an older hand-written brief: node and commit below the first line, alone
    pe) pi_session "$pi3" "grade-pe-1" pe "$sha" "$sec" 165 "You are a fresh grader.\\nGrade pe at ${sha:0:7}." ;;
  esac
  fixture_grade q q3 u "$node" grade --verdict ship --verify-verdict pass --reason ok >/dev/null
done
rc=0; out=$(q q3 metrics scrape --claude-dir "$claude3" --pi-dir "$pi3") || rc=$?
expect "pi: a bad total exits 1" 1 "$rc"
expect "pi: pi_dirs reported" "$pi3" "$(jq -r '.pi_dirs | join(",")' <<< "$out")"
expect "pa self_checked, not checked" "1 0 0" "$(jq -r '.nodes.pa | "\(.self_checked) \(.checked) \(.unchecked)"' <<< "$out")"
expect "pa written: 13 grade samples" 13 "$(jq -r .nodes.pa.written <<< "$out")"
expect "pb claimed by pi and Claude: ambiguous" "1 0" "$(jq -r '.nodes.pb | "\(.ambiguous) \(.written)"' <<< "$out")"
expect "pc bad total: mismatched, nothing written" "1 0" "$(jq -r '.nodes.pc | "\(.mismatched) \(.written)"' <<< "$out")"
expect "pd: the join line beats a later mention" "1 0" "$(jq -r '.nodes.pd | "\(.self_checked) \(.ambiguous)"' <<< "$out")"
expect "pe: a lone claimant still joins below the first line" "1 0" "$(jq -r '.nodes.pe | "\(.self_checked) \(.ambiguous)"' <<< "$out")"
view=$(q q3 metrics r)
expect "pa sample run and model" "pi:grade-pa-1 gpt-6.1-sol" "$(jq -r '.nodes.pa.cycles."1".grade | "\(.run) \(.model)"' <<< "$view")"
expect "pa cost read from pi" "1 220 15 40 165" "$(jq -r '.nodes.pa.cycles."1".grade | "\(.tool_calls) \(.tokens_in) \(.tokens_out) \(.tokens_cache_read) \(.context_end)"' <<< "$view")"
expect "pa wall: first user line to last entry" 0.7 "$(jq -r '.nodes.pa.cycles."1".grade.wall_s' <<< "$view")"
expect "pa active_s: first user line to last entry" 0.7 "$(jq -r '.nodes.pa.cycles."1".grade.active_s' <<< "$view")"
expect "pa tool time: toolCall to toolResult" 0.3 "$(jq -r '.nodes.pa.cycles."1".grade.tool_s' <<< "$view")"

# default pi dirs: pi's own naming of main repo, central desks bucket, and legacy .bp3/worktrees/, nothing else
pslug="--$(git rev-parse --show-toplevel | sed 's#^/##; s#[/:\\]#-#g')--"
pcentral="--$(printf '%s' "$central_bucket" | sed 's#^/##; s#[/:\\]#-#g')--"
pleghome="--$(printf '%s' "$legacy_home_bucket" | sed 's#^/##; s#[/:\\]#-#g')--"
pother="--$(printf '%s' "$work/desks/other-deadbeef" | sed 's#^/##; s#[/:\\]#-#g')--"
pisessions="$HOME/.pi/agent/sessions"
mkdir -p \
  "$pisessions/$pslug" \
  "$pisessions/${pcentral%--}-quests-q3--" \
  "$pisessions/${pcentral%--}-runs-q3-pa-r1--" \
  "$pisessions/${pleghome%--}-quests-q3--" \
  "$pisessions/${pslug%--}-.bp3-worktrees-q3--" \
  "$pisessions/${pslug%--}-sibling--" \
  "$pisessions/${pslug%--}-.bp3-worktreesX--" \
  "$pisessions/${pother%--}-quests-q3--"
rc=0; out=$(q q3 metrics scrape --claude-dir "$claude3") || rc=$?
want_pi=$(printf '%s\n' \
  "$pisessions/$pslug" \
  "$pisessions/${pcentral%--}-quests-q3--" \
  "$pisessions/${pcentral%--}-runs-q3-pa-r1--" \
  "$pisessions/${pleghome%--}-quests-q3--" \
  "$pisessions/${pslug%--}-.bp3-worktrees-q3--" | LC_ALL=C sort | paste -sd, -)
expect "default pi dirs: main + central + legacy home + legacy local only" "$want_pi" "$(jq -r '.pi_dirs | join(",")' <<< "$out")"
expect "nd writes nothing" "$nd0" "$(metric_count q2 nd)"

printf 'metrics windows: ok (%s assertions)\n' "$n"
}

# Keep q4's ten casts together on their own ledger and policy, off the
# critical path of the independent q1–q3 window probes.
audit_verbatim() {
metrics_setup
# --- brief.2: each joined grade says whether its brief was bp3's own ---
pi4="$work/pi4"
q c q4 >/dev/null
mkdir -p docs/quests/q4
cat > docs/quests/q4/quest.json <<'JSON'
{
  "version": 1,
  "quest": "q4",
  "status": "active",
  "title": "Q4 Brief Metrics",
  "tldr": "Verify verbatim vs edited brief detection on JSON quest books.",
  "bump": "patch",
  "chapters": {
    "nodes": [
      {"id": "va", "title": "va", "intent": "va", "output": "a", "acceptance": {"objective": "GATE va", "prove_by": ["make check-full"], "done_when": "ok"}},
      {"id": "vb", "title": "vb", "intent": "vb", "output": "b", "acceptance": {"objective": "GATE vb", "prove_by": ["make check-full"], "done_when": "ok"}},
      {"id": "vc", "title": "vc", "intent": "vc", "output": "c", "acceptance": {"objective": "GATE vc", "prove_by": ["make check-full"], "done_when": "ok"}},
      {"id": "vd", "title": "vd", "intent": "vd", "output": "d", "acceptance": {"objective": "GATE vd", "prove_by": ["make check-full"], "done_when": "ok"}},
      {"id": "ve", "title": "ve", "intent": "ve", "output": "e", "acceptance": {"objective": "GATE ve", "prove_by": ["make check-full"], "done_when": "ok"}},
      {"id": "vf", "title": "vf", "intent": "vf", "output": "f", "acceptance": {"objective": "GATE vf", "prove_by": ["make check-full"], "done_when": "ok"}},
      {"id": "vg", "title": "vg", "intent": "vg", "output": "g", "acceptance": {"objective": "GATE vg", "prove_by": ["make check-full"], "done_when": "ok"}},
      {"id": "vh", "title": "vh", "intent": "vh", "output": "h", "acceptance": {"objective": "GATE vh", "prove_by": ["make check-full"], "done_when": "ok"}}
    ]
  }
}
JSON
cat > context.json <<'JSON'
{
  "version": 1,
  "repo": "metrics-fx",
  "summary": "Metrics fixture repo book",
  "chapters": {
    "terms": {"terms": [{"name": "quest", "definition": "DAG of nodes"}]},
    "rules": {
      "languages": [{"name": "ocaml", "ext": [".ml"], "files": [], "shebang": [], "runs_in": [], "libs": []}],
      "data": {"ext": [".json"], "files": []},
      "surfaces": {"bp3_cli": ["bp3 q"], "skills": "md", "driven_harnesses": ["agy"], "forbidden_without_signoff": []},
      "rules": [],
      "signoffs": [{"date": "2026-12-02", "who": "owner", "owner_words": "ok", "signed": "stack"}]
    },
    "grading": {
      "title": "Grading",
      "gate": {"command": "make check-full", "notes": "Run the gate."},
      "severity_policy": {"needs_fix_on": ["critical", "major"], "ship_with_followups_on": ["minor"]},
      "rules": [{"id": "run-gate", "severity": "critical", "scope": "code", "enforcement": "grader", "text": "Run the gate."}]
    },
    "claims": {"refresh_days": 90, "dossier": "docs/dossiers/d.md", "claims": [], "lessons": []}
  }
}
JSON
for node in va vb vc vd ve vf vg vh; do q q4 c "$node" >/dev/null; done
git add docs/quests/q4/quest.json context.json; git commit -qm "q4 nodes"
echo q4-work > q4-work.txt; git add q4-work.txt; git commit -qm "q4 work"; c4=$(git rev-parse HEAD)
brief4() { q q4 n "$1" brief --desk /tmp | jq -r .brief; }   # a fixed desk: a random mktemp path can hold "vd"
for node in va vb vc vd ve vg vh; do q q4 u "$node" handoff --commit "$c4" --reason work >/dev/null; done
b_va=$(brief4 va)
expect "va brief renders JSON acceptance objective" 1 "$(grep -cF 'GATE va' <<< "$b_va" || true)"
expect "va brief renders context.json grading rules" 1 "$(grep -cF 'Repo grading rules (context.json#chapters.grading at' <<< "$b_va" || true)"
sec=$(date -u +%Y-%m-%dT%H:%M:%S)
pi_brief "$pi4" grade-va-1 "$sec" "$b_va"
pi_brief "$pi4" grade-vb-1 "$sec" "$(brief4 vb)
Focus on parse.ml only."
pi_brief "$pi4" grade-vc-1 "$sec" "$(brief4 vc)"   # vc's first round: graded, then sent back
fixture_grade q q4 u vc grade --verdict needs_fix --mechanical --reason "SENTINEL-REASON" >/dev/null
echo fix > vc-fix.txt; git add vc-fix.txt; git commit -qm "vc: fix"; c4b=$(git rev-parse HEAD)
q q4 u vc handoff --commit "$c4b" --reason fix >/dev/null
sec2=$(date -u +%Y-%m-%dT%H:%M:%S)
pi_brief "$pi4" grade-vc-2 "$sec2" "$(brief4 vc)"
# ve: another node (vf) hands off a commit inside ve's range after ve's own
# handoff; the verb, run later, and the scrape both cut at ve's handoff
fixture_grade q q4 u ve grade --verdict needs_fix --mechanical --reason x >/dev/null
echo vf > vf.txt; git add vf.txt; git commit -qm "vf: work"; cvf=$(git rev-parse HEAD)
echo ve > ve-fix.txt; git add ve-fix.txt; git commit -qm "ve: fix"; cve=$(git rev-parse HEAD)
q q4 u ve handoff --commit "$cve" --reason fix >/dev/null
sleep 1  # vf's stamp a whole second later
q q4 u vf handoff --commit "$cvf" --reason work >/dev/null
b_ve=$(brief4 ve)
expect "ve's brief, rendered after vf's handoff, leaves vf out" 0 "$(grep -c "${cvf:0:7} (vf)" <<< "$b_ve" || true)"
pi_brief "$pi4" grade-ve-2 "$(date -u +%Y-%m-%dT%H:%M:%S)" "$b_ve"
# vg, vh: the Claude subagent path (no harness report: unchecked, still written)
claude_brief() { # $1 file $2 second $3 prompt
  mkdir -p "$(dirname "$1")"
  { jq -cn --arg ts "$2.100Z" --arg p "$3" '{type:"user",timestamp:$ts,sessionId:"s9",agentId:"g9",message:{role:"user",content:$p}}'
    printf '{"type":"assistant","timestamp":"%s.200Z","message":{"id":"m1","model":"claude-opus-5-5","content":[{"type":"tool_use","id":"t1"}],"usage":{"input_tokens":2,"output_tokens":10,"cache_read_input_tokens":0,"cache_creation_input_tokens":500}}}\n' "$2"
  } > "$1"
}
sec3=$(date -u +%Y-%m-%dT%H:%M:%S)
claude_brief "$work/claude4/s9/subagents/agent-g9.jsonl" "$sec3" "$(brief4 vg)"
harness_report "$work/claude4/s9/subagents/agent-g9.jsonl" tu-g9 512 1 100 "$sec3"   # vg: checked; vh: no report, unchecked
claude_brief "$work/claude4/s9/subagents/agent-h9.jsonl" "$sec3" "$(brief4 vh)
Ship it if make check passes."
for node in va vb vc vd ve vf vg vh; do fixture_grade q q4 u "$node" grade --verdict ship --verify-verdict pass --reason ok >/dev/null; done
rc=0; out=$(q q4 metrics scrape --claude-dir "$work/claude4" --pi-dir "$pi4") || rc=$?
expect "brief check never fails the scrape" 0 "$rc"
expect "va: the rendered brief, desk included: verbatim" "1 1 0" "$(jq -r '.nodes.va | "\(.self_checked) \(.brief_verbatim) \(.brief_edited)"' <<< "$out")"
expect "vb: one added line: edited, grade still written" "1 0 1 13" "$(jq -r '.nodes.vb | "\(.self_checked) \(.brief_verbatim) \(.brief_edited) \(.written)"' <<< "$out")"
expect "vc: each round rendered as of its own handoff: both verbatim" "2 2 0" "$(jq -r '.nodes.vc | "\(.self_checked) \(.brief_verbatim) \(.brief_edited)"' <<< "$out")"
expect "vd: owner-graded: neither" "1 0 0" "$(jq -r '.nodes.vd | "\(.owner) \(.brief_verbatim) \(.brief_edited)"' <<< "$out")"
expect "ve: a later handoff in range changes neither side: verbatim" "1 1 0" "$(jq -r '.nodes.ve | "\(.self_checked) \(.brief_verbatim) \(.brief_edited)"' <<< "$out")"
expect "vg: a Claude subagent given the brief, checked: verbatim" "1 1 0" "$(jq -r '.nodes.vg | "\(.checked) \(.brief_verbatim) \(.brief_edited)"' <<< "$out")"
expect "vh: a Claude subagent given one more line: edited" "1 0 1" "$(jq -r '.nodes.vh | "\(.unchecked) \(.brief_verbatim) \(.brief_edited)"' <<< "$out")"

expect "vc: both cycles consumed proof, independent of transcript joins" "verified verified" \
  "$(q q4 n vc r | jq -r '[.evidence[].status] | join(" ")')"
printf 'metrics verbatim: ok (%s assertions)\n' "$n"
}

audit_briefs() {
metrics_setup
mkdir -p "$work/empty-pi" "$work/empty-cl" "$work/empty-agy"
# --- fast-agy-induct agy.1: agy grader + author sessions via --agy-dir ---
agy5="$work/agy5"
q c q5 >/dev/null
q q5 c aa >/dev/null
sha5=$(new_commit q5 aa)
sec5_start=$(date -u +%Y-%m-%dT%H:%M:%S)
q q5 u aa handoff --commit "$sha5" --reason work >/dev/null
sec5=$(date -u +%Y-%m-%dT%H:%M:%S)
mkdir -p "$agy5/conv-auth/.system_generated/logs" "$agy5/conv-grade/.system_generated/logs"
{
  printf '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"%sZ","content":"implement aa"}\n' "$sec5_start"
  printf '{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%sZ","model":"gemini-4-neon-medium","input_tokens":800,"cache_read_tokens":100,"output_tokens":40,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\\"./bin/bp3 q q5 n aa e handoff --commit %s --reason work\\""}}]}\n' "$sec5_start" "${sha5:0:7}"
  printf '{"step_index":2,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"%sZ","content":"{\\"ok\\":true,\\"state\\":\\"handed_off\\"}"}\n' "$sec5"
} > "$agy5/conv-auth/.system_generated/logs/transcript.jsonl"
{
  printf '{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"%sZ","content":"truncated","truncated_fields":["content"]}\n' "$sec5"
  printf '{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%sZ","model":"gemini-4-neon-medium","input_tokens":500,"cache_read_tokens":50,"output_tokens":30,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\\"make check-full\\""}}]}\n' "$sec5"
  printf '{"step_index":2,"source":"TOOL","type":"GENERIC","status":"ERROR","created_at":"%sZ","content":"exit 1"}\n' "$sec5"
  printf '{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%sZ","model":"gemini-4-neon-medium","input_tokens":600,"cache_read_tokens":100,"output_tokens":20,"tool_calls":[]}\n' "$sec5"
} > "$agy5/conv-grade/.system_generated/logs/transcript.jsonl"
{
  printf '{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"%sZ","content":"<SYSTEM_MESSAGE>\\n[Message] timestamp=%sZ sender=p priority=HIGH content=Grade aa at %s.\\n</SYSTEM_MESSAGE>"}\n' "$sec5" "$sec5" "${sha5:0:7}"
  printf '{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%sZ","model":"gemini-4-neon-medium","input_tokens":500,"cache_read_tokens":50,"output_tokens":30,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\\"make check-full\\""}}]}\n' "$sec5"
  printf '{"step_index":2,"source":"TOOL","type":"GENERIC","status":"ERROR","created_at":"%sZ","content":"exit 1"}\n' "$sec5"
  printf '{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%sZ","model":"gemini-4-neon-medium","input_tokens":600,"cache_read_tokens":100,"output_tokens":20,"tool_calls":[]}\n' "$sec5"
} > "$agy5/conv-grade/.system_generated/logs/transcript_full.jsonl"
fixture_grade q q5 u aa grade --verdict ship --verify-verdict pass --reason ok >/dev/null
rc=0; out=$(q q5 metrics scrape --claude-dir "$work/empty-cl" --pi-dir "$work/empty-pi" --agy-dir "$agy5") || rc=$?
expect "agy scrape ok" 0 "$rc"
expect "agy agy_dirs reported" "$agy5" "$(jq -r '.agy_dirs | join(",")' <<< "$out")"
expect "agy aa self_checked and authored" "1 1 23" "$(jq -r '.nodes.aa | "\(.self_checked) \(.authored) \(.written)"' <<< "$out")"
v5=$(q q5 metrics r)
expect "agy grade run, model, tool_errors, turns" "agy:conv-grade gemini-4-neon-medium 1 2" "$(jq -r '.nodes.aa.cycles."1".grade | "\(.run) \(.model) \(.tool_errors) \(.turns)"' <<< "$v5")"
expect "agy author run, model, turns" "agy:conv-auth gemini-4-neon-medium 1" "$(jq -r '.nodes.aa.cycles."1".author | "\(.run) \(.model) \(.turns)"' <<< "$v5")"

# --- roles.1: parallel specialist graders (correctness + craft + red-chair) aggregate cleanly without ambiguity; same-role collision still marks ambiguous ---
agy6="$work/agy6"
jq '.execution.graders.standard={"correctness":"flash","craft":"flash","red-chair":"flash"}' backpack.json > "$work/panel"
mv "$work/panel" backpack.json
git add backpack.json && git commit -qm "q6: three-role panel"
q c q6 >/dev/null
q q6 c mr >/dev/null
q q6 c mrdup >/dev/null
sha6=$(new_commit q6 mr)
q q6 u mr handoff --commit "$sha6" --reason work >/dev/null
sec6=$(date -u +%Y-%m-%dT%H:%M:%S)
mkdir -p "$agy6/c-corr/.system_generated/logs" "$agy6/c-craft/.system_generated/logs" "$agy6/c-rc/.system_generated/logs"
{
  printf '{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"%s.000Z","content":"Grade mr [correctness] at %s in quest q6, cycle 1."}\n' "$sec6" "${sha6:0:7}"
  printf '{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%s.400Z","model":"gemini-4-neon-medium","input_tokens":500,"cache_read_tokens":100,"output_tokens":30,"tool_calls":[]}\n' "$sec6"
} > "$agy6/c-corr/.system_generated/logs/transcript.jsonl"
{
  printf '{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"%s.000Z","content":"Grade mr [craft] at %s in quest q6, cycle 1."}\n' "$sec6" "${sha6:0:7}"
  printf '{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%s.800Z","model":"gemini-4-neon-high","input_tokens":700,"cache_read_tokens":200,"output_tokens":40,"tool_calls":[]}\n' "$sec6"
} > "$agy6/c-craft/.system_generated/logs/transcript.jsonl"
{
  printf '{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"%s.000Z","content":"Grade mr [red-chair] at %s in quest q6, cycle 1."}\n' "$sec6" "${sha6:0:7}"
  printf '{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%s.200Z","model":"gemini-4-neon-high","input_tokens":300,"cache_read_tokens":50,"output_tokens":20,"tool_calls":[]}\n' "$sec6"
} > "$agy6/c-rc/.system_generated/logs/transcript.jsonl"
fixture_grade q q6 u mr grade --verdict ship --verify-verdict pass --rule-ids craft.railway,red-chair.edge --reason ok >/dev/null
# Same-role collision (two [craft] transcripts) -> ambiguous: 1
sha6b=$(new_commit q6 mrdup)
q q6 u mrdup handoff --commit "$sha6b" --reason work >/dev/null
sec6b=$(date -u +%Y-%m-%dT%H:%M:%S)
mkdir -p "$agy6/c-dup1/.system_generated/logs" "$agy6/c-dup2/.system_generated/logs"
printf '{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"%s.000Z","content":"Grade mrdup [craft] at %s in quest q6, cycle 1."}\n{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%s.200Z","model":"gemini-4-neon-medium","input_tokens":100,"cache_read_tokens":0,"output_tokens":10,"tool_calls":[]}\n' "$sec6b" "${sha6b:0:7}" "$sec6b" > "$agy6/c-dup1/.system_generated/logs/transcript.jsonl"
printf '{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"%s.000Z","content":"Grade mrdup [craft] at %s in quest q6, cycle 1."}\n{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%s.200Z","model":"gemini-4-neon-medium","input_tokens":100,"cache_read_tokens":0,"output_tokens":10,"tool_calls":[]}\n' "$sec6b" "${sha6b:0:7}" "$sec6b" > "$agy6/c-dup2/.system_generated/logs/transcript.jsonl"
fixture_grade q q6 u mrdup grade --verdict ship --verify-verdict pass --reason ok >/dev/null
rc6=0; out6=$(q q6 metrics scrape --claude-dir "$work/empty-cl" --pi-dir "$work/empty-pi" --agy-dir "$agy6") || rc6=$?
expect "multi-role scrape ok" 0 "$rc6"
expect "multi-role mr zero ambiguity" "1 0" "$(jq -r '.nodes.mr | "\(.self_checked) \(.ambiguous)"' <<< "$out6")"
expect "same-role mrdup ambiguous" "0 1" "$(jq -r '.nodes.mrdup | "\(.self_checked) \(.ambiguous)"' <<< "$out6")"
v6=$(q q6 metrics r)
expect "multi-role tokens summed and wall max" "1500 90 350 0.8 0.8 3 3" "$(jq -r '.nodes.mr.cycles."1".grade | "\(.tokens_in) \(.tokens_out) \(.tokens_cache_read) \(.wall_s) \(.active_s) \(.turns) \(.roles)"' <<< "$v6")"

# --- grade-active-seconds (metrics.1): stalled grader transcript emits grade.wall_s=2230 and grade.active_s=182 ---
agy7="$work/agy7"
fixture_policy metrics-fx
git commit -qm "restore default roles"
q c q7 >/dev/null
q q7 c st >/dev/null
sha7=$(new_commit q7 st)
q q7 u st handoff --commit "$sha7" --reason work >/dev/null
fixture_grade q q7 u st grade --verdict ship --verify-verdict pass --reason ok >/dev/null
# Stamp st's synthetic ledger timestamps into 2026-11-29T02:03..02:41Z so the 2230s transcript joins without sleeping
sqlite3 "$BP3_DB" "
  UPDATE ledger_events SET ts='2026-11-29T02:00:00Z' WHERE quest='q7' AND node='st' AND edge='create';
  UPDATE ledger_events SET ts='2026-11-29T02:03:00Z' WHERE quest='q7' AND node='st' AND edge='handoff';
  UPDATE ledger_events SET ts='2026-11-29T02:41:00Z' WHERE quest='q7' AND node='st' AND edge='grade';
"
mkdir -p "$agy7/c-stall/.system_generated/logs"
{
  printf '{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-11-29T02:03:20Z","content":"Grade st at %s in quest q7, cycle 1."}\n' "${sha7:0:7}"
  printf '{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-29T02:03:50Z","model":"gemini-4-flash","input_tokens":100,"cache_read_tokens":0,"output_tokens":10,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\\"make check-full\\""}}]}\n'
  printf '{"step_index":2,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"2026-11-29T02:05:30Z","content":"ok"}\n'
  printf '{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-29T02:05:44Z","model":"gemini-4-flash","input_tokens":100,"cache_read_tokens":0,"output_tokens":10,"tool_calls":[]}\n'
  printf '{"step_index":4,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-29T02:39:52Z","model":"gemini-4-flash","input_tokens":100,"cache_read_tokens":0,"output_tokens":10,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\\"git status\\""}}]}\n'
  printf '{"step_index":5,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"2026-11-29T02:40:15Z","content":"ok"}\n'
  printf '{"step_index":6,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-29T02:40:30Z","model":"gemini-4-flash","input_tokens":100,"cache_read_tokens":0,"output_tokens":10,"tool_calls":[]}\n'
} > "$agy7/c-stall/.system_generated/logs/transcript.jsonl"
rc7=0; out7=$(q q7 metrics scrape --claude-dir "$work/empty-cl" --pi-dir "$work/empty-pi" --agy-dir "$agy7") || rc7=$?
expect "stalled scrape ok" 0 "$rc7"
expect "stalled self_checked and 13 grade samples" "1 13" "$(jq -r '.nodes.st | "\(.self_checked) \(.written)"' <<< "$out7")"
v7=$(q q7 metrics r)
expect "stalled grade wall_s=2230 active_s=182 tool_s=123 roles=1" "2230 182 123 1" "$(jq -r '.nodes.st.cycles."1".grade | "\(.wall_s) \(.active_s) \(.tool_s) \(.roles)"' <<< "$v7")"
expect "stalled quest rollup grade_wall_s.max=2230 grade_active_s.max=182" "2230 182" "$(jq -r '"\(.rollup.grade_wall_s.max) \(.rollup.grade_active_s.max)"' <<< "$v7")"

# --- Ticket #43: unreadable transcript dirs emit W_TRANSCRIPT_UNREADABLE even on 0-grade quests; ENOENT stays silent ---
q c q8 >/dev/null
q q8 c n0 >/dev/null
unreadable_agy="$work/unreadable-agy"
unreadable_pi="$work/unreadable-pi"
mkdir -p "$unreadable_agy" "$unreadable_pi"
chmod 000 "$unreadable_agy" "$unreadable_pi"
rc8=0; out8=$(q q8 metrics scrape --claude-dir "$work/empty-cl" --pi-dir "$unreadable_pi" --agy-dir "$unreadable_agy") || rc8=$?
chmod 700 "$unreadable_agy" "$unreadable_pi"
expect "unreadable scrape exits 0" 0 "$rc8"
expect "unreadable scrape ok=true and 2 W_TRANSCRIPT_UNREADABLE warnings" "true 2" \
  "$(jq -r '"\(.ok) \([.warnings[]? | select(.code == "W_TRANSCRIPT_UNREADABLE" and (.errno == "EACCES" or .errno == "EPERM"))] | length)"' <<< "$out8")"
expect "unreadable scrape names both blocked dirs" "$unreadable_agy,$unreadable_pi" \
  "$(jq -r '[.warnings[].dir] | sort | join(",")' <<< "$out8")"
rc8b=0; out8b=$(q q8 metrics scrape --claude-dir "$work/empty-cl" --pi-dir "$work/does-not-exist-pi" --agy-dir "$work/does-not-exist-agy") || rc8b=$?
expect "missing dir scrape exits 0" 0 "$rc8b"
expect "missing dir scrape omits warnings" "false" "$(jq -r 'has("warnings")' <<< "$out8b")"

# --- Ticket #99: partial specialist role recovery, role_joins diagnostics, explicit lane gating, and re-scrape upgrade dedupe ---
agy9="$work/agy9"
q c q9 >/dev/null
mkdir -p docs/quests/q9
cat > docs/quests/q9/quest.json <<'JSON'
{
  "version": 1,
  "quest": "q9",
  "status": "proposed",
  "title": "Q9 Partial Specialist Joins",
  "tldr": "Verify partial multi-role grade recovery and per-role role_joins diagnostics.",
  "bump": "patch",
  "chapters": {
    "nodes": [
      {"id": "npart", "title": "npart", "lane": "standard", "intent": "part", "output": "p", "acceptance": {"objective": "p", "prove_by": ["make check"], "done_when": "ok"}},
      {"id": "namb", "title": "namb", "lane": "standard", "intent": "amb", "output": "a", "acceptance": {"objective": "a", "prove_by": ["make check"], "done_when": "ok"}},
      {"id": "nomit", "title": "nomit", "intent": "omit", "output": "o", "acceptance": {"objective": "o", "prove_by": ["make check"], "done_when": "ok"}}
    ]
  }
}
JSON
git add docs/quests/q9/quest.json; git commit -qm "q9 nodes"
for node in npart namb nomit; do q q9 c "$node" >/dev/null; done
sha9p=$(new_commit q9 npart)
sha9a=$(new_commit q9 namb)
sha9o=$(new_commit q9 nomit)
q q9 u npart handoff --commit "$sha9p" --reason work >/dev/null
q q9 u namb handoff --commit "$sha9a" --reason work >/dev/null
q q9 u nomit handoff --commit "$sha9o" --reason work >/dev/null
sec9=$(date -u +%Y-%m-%dT%H:%M:%S)
mkdir -p "$agy9/c-part-corr/.system_generated/logs" \
         "$agy9/c-amb-corr/.system_generated/logs" \
         "$agy9/c-amb-cr1/.system_generated/logs" \
         "$agy9/c-amb-cr2/.system_generated/logs" \
         "$agy9/c-omit-corr/.system_generated/logs"
printf '{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"%s.000Z","content":"Grade npart [correctness] at %s in quest q9, cycle 1."}\n{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%s.300Z","model":"gemini-4-flash","input_tokens":300,"cache_read_tokens":0,"output_tokens":20,"tool_calls":[]}\n' "$sec9" "${sha9p:0:7}" "$sec9" > "$agy9/c-part-corr/.system_generated/logs/transcript.jsonl"
printf '{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"%s.000Z","content":"Grade namb [correctness] at %s in quest q9, cycle 1."}\n{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%s.300Z","model":"gemini-4-flash","input_tokens":250,"cache_read_tokens":0,"output_tokens":15,"tool_calls":[]}\n' "$sec9" "${sha9a:0:7}" "$sec9" > "$agy9/c-amb-corr/.system_generated/logs/transcript.jsonl"
printf '{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"%s.000Z","content":"Grade namb [craft] at %s in quest q9, cycle 1."}\n{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%s.400Z","model":"gemini-4-flash","input_tokens":100,"cache_read_tokens":0,"output_tokens":10,"tool_calls":[]}\n' "$sec9" "${sha9a:0:7}" "$sec9" > "$agy9/c-amb-cr1/.system_generated/logs/transcript.jsonl"
printf '{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"%s.000Z","content":"Grade namb [craft] at %s in quest q9, cycle 1."}\n{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%s.400Z","model":"gemini-4-flash","input_tokens":100,"cache_read_tokens":0,"output_tokens":10,"tool_calls":[]}\n' "$sec9" "${sha9a:0:7}" "$sec9" > "$agy9/c-amb-cr2/.system_generated/logs/transcript.jsonl"
printf '{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"%s.000Z","content":"Grade nomit [correctness] at %s in quest q9, cycle 1."}\n{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%s.300Z","model":"gemini-4-flash","input_tokens":150,"cache_read_tokens":0,"output_tokens":10,"tool_calls":[]}\n' "$sec9" "${sha9o:0:7}" "$sec9" > "$agy9/c-omit-corr/.system_generated/logs/transcript.jsonl"
for node in npart namb nomit; do fixture_grade q q9 u "$node" grade --verdict ship --verify-verdict pass --reason ok >/dev/null; done

rc9=0; out9=$(q q9 metrics scrape --claude-dir "$work/empty-cl" --pi-dir "$work/empty-pi" --agy-dir "$agy9") || rc9=$?
expect "q9 partial scrape exits 0 (integrity-only ok)" 0 "$rc9"
expect "q9 partial scrape ok=true" true "$(jq -r '.ok' <<< "$out9")"
expect "q9 npart writes correctness + reports craft unmeasured" "1 13 craft:unmeasured:0" \
  "$(jq -r '.nodes.npart | "\(.self_checked) \(.written) \(.role_joins[0].role):\(.role_joins[0].status):\(.role_joins[0].claimants)"' <<< "$out9")"
expect "q9 namb writes correctness + reports craft ambiguous" "1 13 craft:ambiguous:2" \
  "$(jq -r '.nodes.namb | "\(.self_checked) \(.written) \(.role_joins[0].role):\(.role_joins[0].status):\(.role_joins[0].claimants)"' <<< "$out9")"
expect "q9 nomit (omitted lane) emits no spurious role_joins" "1 false" \
  "$(jq -r '.nodes.nomit | "\(.self_checked) \(has("role_joins"))"' <<< "$out9")"

# Add craft transcript with non-join-line brief filename prompt, then re-scrape -> replaces cycle-1 grade rows cleanly (no double-count)
mkdir -p "$agy9/c-part-craft/.system_generated/logs"
printf '{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"%s.000Z","content":"Static craft pass:\\nRead /tmp/briefs/brief-npart-c1-craft.md for npart at %s in quest q9."}\n{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%s.500Z","model":"gemini-4-flash","input_tokens":200,"cache_read_tokens":0,"output_tokens":30,"tool_calls":[]}\n' "$sec9" "${sha9p:0:7}" "$sec9" > "$agy9/c-part-craft/.system_generated/logs/transcript.jsonl"
rc9b=0; out9b=$(q q9 metrics scrape --claude-dir "$work/empty-cl" --pi-dir "$work/empty-pi" --agy-dir "$agy9") || rc9b=$?
expect "q9 upgrade rescrape ok" 0 "$rc9b"
expect "q9 npart upgraded clears role_joins" "1 14 false" \
  "$(jq -r '.nodes.npart | "\(.self_checked) \(.written) \(has("role_joins"))"' <<< "$out9b")"
expect "q9 npart sqlite row count stays 14 (no double-count)" 14 "$(metric_count q9 npart)"
v9=$(q q9 metrics r)
expect "q9 npart upgraded tokens_in=500 roles=2" "500 2" \
  "$(jq -r '.nodes.npart.cycles."1".grade | "\(.tokens_in) \(.roles)"' <<< "$v9")"
out9c=$(q q9 metrics scrape --claude-dir "$work/empty-cl" --pi-dir "$work/empty-pi" --agy-dir "$agy9")
expect "q9 third rescrape idempotent" "0 14" "$(jq -r '.nodes.npart | "\(.written) \(.skipped)"' <<< "$out9c")"

printf 'metrics specialist joins: ok (%s assertions)\n' "$n"
}

audit_cycles() {
metrics_setup
mkdir -p "$work/empty-cl" "$work/empty-agy"

# --- Ticket #134: human resume --commit <rb> split brief stays brief_verbatim under metrics scrape (same-second safe) ---
pi10="$work/pi10"
q c q10 >/dev/null
mkdir -p docs/quests/q10
cat > docs/quests/q10/quest.json <<'JSON'
{
  "version": 1,
  "quest": "q10",
  "status": "proposed",
  "title": "Q10 Resume Baseline Verbatim",
  "tldr": "Verify split brief stays verbatim under metrics scrape.",
  "bump": "patch",
  "chapters": {
    "nodes": [
      {"id": "nr", "title": "nr", "lane": "standard", "intent": "nr", "output": "nr.txt",
       "acceptance": {"objective": "GATE nr", "prove_by": ["make check"], "done_when": "ok"}}
    ]
  }
}
JSON
git add docs/quests/q10/quest.json; git commit -qm "q10 spec"
q q10 c nr >/dev/null
echo "v1" > nr.txt; git add nr.txt; git commit -qm "nr c1"; c10_1=$(git rev-parse HEAD)
q q10 u nr handoff --commit "$c10_1" --reason "c1" >/dev/null
b10_c1=$(q q10 n nr brief --role correctness --desk /tmp | jq -r .brief)
b10_c1_craft=$(q q10 n nr brief --role craft --desk /tmp | jq -r .brief)
sec10_1=$(date -u +%Y-%m-%dT%H:%M:%S)
pi_brief "$pi10" grade-nr-c1 "$sec10_1" "$b10_c1"
pi_brief "$pi10" grade-nr-c1-craft "$sec10_1" "$b10_c1_craft"
fixture_grade q q10 u nr grade --verdict needs_fix --reason "wait for owner" >/dev/null
q q10 u nr block --reason "owner scope merge" >/dev/null
sed 's/GATE nr/GATE nr signed/' docs/quests/q10/quest.json > docs/quests/q10/quest.json.tmp
mv docs/quests/q10/quest.json.tmp docs/quests/q10/quest.json
git add docs/quests/q10/quest.json; git commit -qm "owner signed q10"; rb10=$(git rev-parse HEAD)
BP3_DECIDER=human q q10 u nr resume --commit "$rb10" --reason "owner merged scope" >/dev/null
echo "v2" > nr.txt; git add nr.txt; git commit -qm "nr c2"; c10_2=$(git rev-parse HEAD)
q q10 u nr handoff --commit "$c10_2" --reason "c2" >/dev/null
b10_corr=$(q q10 n nr brief --role correctness --desk /tmp | jq -r .brief)
b10_craft=$(q q10 n nr brief --role craft --desk /tmp | jq -r .brief)
expect "q10 correctness brief splits Signed scope delta in Read first + Previous round" 2 "$(grep -cF "Signed scope delta: \`git diff ${c10_1:0:7}..${rb10:0:7}\`" <<< "$b10_corr" || true)"
expect "q10 correctness brief splits Author delta in Read first + Previous round" 2 "$(grep -cF "Author delta: \`git diff ${rb10:0:7}..${c10_2:0:7}\`" <<< "$b10_corr" || true)"
expect "q10 craft brief splits Author delta in Read first + Previous round" 2 "$(grep -cF "Author delta: \`git diff ${rb10:0:7}..${c10_2:0:7}\`" <<< "$b10_craft" || true)"
sec10=$(date -u +%Y-%m-%dT%H:%M:%S)
pi_brief "$pi10" grade-nr-corr "$sec10" "$b10_corr"
pi_brief "$pi10" grade-nr-craft "$sec10" "$b10_craft"
fixture_grade q q10 u nr grade --verdict ship --verify-verdict pass --reason "ok" >/dev/null
rc10=0; out10=$(q q10 metrics scrape --claude-dir "$work/empty-cl" --pi-dir "$pi10" --agy-dir "$work/empty-agy") || rc10=$?
expect "q10 resume-baseline scrape ok" 0 "$rc10"
expect "q10 nr cycle 1 + cycle 2 split briefs all verbatim" "2 4 0" "$(jq -r '.nodes.nr | "\(.self_checked) \(.brief_verbatim) \(.brief_edited)"' <<< "$out10")"

# --- Tickets #108 & #113: cycle-aware mechanical_delta roster and partial specialist coverage ---
pi11="$work/pi11"
q c q11 >/dev/null
mkdir -p docs/quests/q11
cat > docs/quests/q11/quest.json <<'JSON'
{
  "version": 1,
  "quest": "q11",
  "status": "proposed",
  "title": "Q11 Cycle Roster and Partial Coverage",
  "tldr": "Verify mechanical_delta c2 roster and partial 1/2 coverage reporting.",
  "bump": "patch",
  "chapters": {
    "nodes": [
      {"id": "nm", "title": "nm", "lane": "standard", "intent": "mech", "output": "m.txt",
       "acceptance": {"objective": "GATE nm", "prove_by": ["make check"], "done_when": "ok"}},
      {"id": "np", "title": "np", "lane": "standard", "intent": "part", "output": "p.txt",
       "acceptance": {"objective": "GATE np", "prove_by": ["make check"], "done_when": "ok"}},
      {"id": "n0", "title": "n0", "lane": "standard", "intent": "zero", "output": "z.txt",
       "acceptance": {"objective": "GATE n0", "prove_by": ["make check"], "done_when": "ok"}}
    ]
  }
}
JSON
git add docs/quests/q11/quest.json; git commit -qm "q11 spec"
for node in nm np n0; do q q11 c "$node" >/dev/null; done
echo m1 > m.txt; git add m.txt; git commit -qm "nm c1"; cm1=$(git rev-parse HEAD)
q q11 u nm handoff --commit "$cm1" --reason "c1" >/dev/null
sec11a=$(date -u +%Y-%m-%dT%H:%M:%S)
pi_brief "$pi11" g-nm-c1-corr "$sec11a" "Grade nm [correctness] at ${cm1:0:7} in quest q11, cycle 1."
pi_brief "$pi11" g-nm-c1-craft "$sec11a" "Grade nm [craft] at ${cm1:0:7} in quest q11, cycle 1."
fixture_grade q q11 u nm grade --verdict needs_fix --mechanical --reason "fix typo" >/dev/null
echo m2 > m.txt; git add m.txt; git commit -qm "nm c2"; cm2=$(git rev-parse HEAD)
q q11 u nm handoff --commit "$cm2" --reason "c2" >/dev/null
sec11b=$(date -u +%Y-%m-%dT%H:%M:%S)
pi_brief "$pi11" g-nm-c2-corr "$sec11b" "Grade nm [correctness] at ${cm2:0:7} in quest q11, cycle 2."
fixture_grade q q11 u nm grade --verdict ship --verify-verdict pass --reason "ok" >/dev/null
echo p1 > p.txt; git add p.txt; git commit -qm "np c1"; cp1=$(git rev-parse HEAD)
q q11 u np handoff --commit "$cp1" --reason "c1" >/dev/null
sec11c=$(date -u +%Y-%m-%dT%H:%M:%S)
pi_brief "$pi11" g-np-c1-corr "$sec11c" "Grade np [correctness] at ${cp1:0:7} in quest q11, cycle 1."
fixture_grade q q11 u np grade --verdict ship --verify-verdict pass --reason "ok" >/dev/null
echo z1 > z.txt; git add z.txt; git commit -qm "n0 c1"; cz1=$(git rev-parse HEAD)
q q11 u n0 handoff --commit "$cz1" --reason "c1" >/dev/null
fixture_grade q q11 u n0 grade --verdict ship --verify-verdict pass --reason "owner" >/dev/null
rc11=0; out11=$(q q11 metrics scrape --claude-dir "$work/empty-cl" --pi-dir "$pi11" --agy-dir "$work/empty-agy") || rc11=$?
expect "q11 scrape ok" 0 "$rc11"
expect "q11 nm mechanical_delta c2 yields 0 role_joins" "2 false" "$(jq -r '.nodes.nm | "\(.self_checked) \(has("role_joins"))"' <<< "$out11")"
expect "q11 np partial 1/2 reports craft unmeasured" "1 craft:unmeasured:0" "$(jq -r '.nodes.np | "\(.self_checked) \(.role_joins[0].role):\(.role_joins[0].status):\(.role_joins[0].claimants)"' <<< "$out11")"
v11=$(q q11 metrics r)
expect "q11 quest rollup partial_grades=1" 1 "$(jq -r '.rollup.partial_grades' <<< "$v11")"
expect "q11 nm c2 coverage complete correctness-only" "correctness true" "$(jq -r '.nodes.nm.cycles."2".coverage | "\(.expected_roles | join(",")) \(.complete)"' <<< "$v11")"
expect "q11 np c1 retains timing and hides grade.role.* from .grade" "0.7 false" "$(jq -r '.nodes.np.cycles."1".grade | "\(.wall_s) \(has("role.correctness"))"' <<< "$v11")"
expect "q11 np c1 coverage reports craft missing and complete=false" "craft false 1" "$(jq -r '"\(.nodes.np.cycles."1".coverage.missing_roles | join(",")) \(.nodes.np.cycles."1".coverage.complete) \(.nodes.np.rollup.partial_grades)"' <<< "$v11")"
expect "q11 n0 0-grade cycle still surfaces coverage" "correctness,craft false" "$(jq -r '.nodes.n0.cycles."1".coverage | "\(.missing_roles | join(",")) \(.complete)"' <<< "$v11")"

echo "metrics tests: ok ($n assertions)"
}

audit_windows & audit_windows_pid=$!
audit_verbatim & audit_verbatim_pid=$!
audit_briefs & audit_briefs_pid=$!
audit_cycles & audit_cycles_pid=$!
status=0
wait "$audit_windows_pid" || status=1
wait "$audit_verbatim_pid" || status=1
wait "$audit_briefs_pid" || status=1
wait "$audit_cycles_pid" || status=1
exit "$status"
