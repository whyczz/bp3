#!/usr/bin/env bash
# Fixture tests for scripts/agy-statusline.
set -euo pipefail
unset AGY_CONVERSATION_ID CLAUDE_SESSION_ID
export BP3_STATUSLINE_WIDTH=0

repo="$(cd "$(dirname "$0")/.." && pwd)"
script="$repo/scripts/agy-statusline"
checks=0

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

assert_contains() {
  local hay="$1" needle="$2" label="$3"
  checks=$((checks + 1))
  printf '%s' "$hay" | grep -qF -- "$needle" || fail "$label: expected '$needle' in '$hay'"
}

write_quest_json() {
  local path="$1" slug="$2" status="$3"
  printf '{"version":1,"quest":"%s","status":"%s","title":"%s","tldr":"t","bump":"minor","chapters":{"nodes":[]}}\n' "$slug" "$status" "$slug" > "$path"
}

# shellcheck source=/dev/null
source "$repo/test/grade-evidence.sh"
fixture_q() { ./bin/bp3 q "$@"; }
# Empty statusline books are display samples, not declarative contracts.
host_policy() (
  cd "$1"
  fixture_policy "${1##*/}"
  git add plans/default.yaml
  git commit -qm "seed host policy"
)
work="$(mktemp -d "${TMPDIR:-/tmp}/bp3-agy-statusline.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
export BP3_DB="$work/bp3.sqlite" BP3_DESKS_DIR="$work/desks"

# 1. --help exits 0
out="$("$script" --help)"
assert_contains "$out" "agy-statusline" "help docstring"

# 2. Active quest fixture: progress bar, active node, wall time, context token usage
proj="$work/repo"
mkdir -p "$proj/docs/quests/demo-q" "$proj/plans" "$proj/bin" "$proj/src/quest"
cp "$repo/plans/default.yaml" "$proj/plans/default.yaml"
cp "$repo/bin/bp3" "$proj/bin/bp3"
chmod +x "$proj/bin/bp3"
mkdir -p "$proj/_build/default/src/quest"
cp "$repo/_build/default/src/quest/main.exe" "$proj/_build/default/src/quest/main.exe"
git -C "$proj" init -q
git -C "$proj" config user.email test@bp3
git -C "$proj" config user.name test
host_policy "$proj"
(cd "$proj" && ./bin/bp3 q c demo-q >/dev/null)
write_quest_json "$proj/docs/quests/demo-q/quest.json" "demo-q" "active"
touch "$proj/src/quest/main.ml"
git -C "$proj" add -A && git -C "$proj" commit -qm init
echo work > "$proj/work.txt"
git -C "$proj" add work.txt && git -C "$proj" commit -qm "demo-q work"


(cd "$proj" && ./bin/bp3 q demo-q c node-1-first >/dev/null)
(cd "$proj" && ./bin/bp3 q demo-q c node-2-second >/dev/null)
sha="$(git -C "$proj" rev-parse HEAD)"
(cd "$proj" && ./bin/bp3 q demo-q n node-1-first e handoff --commit "$sha" --reason "ok" >/dev/null)
(cd "$proj" && fixture_grade fixture_q demo-q n node-1-first e grade --verdict ship --reason "ok" | jq -e '.fin=="node_fin" and .released and .consumed' >/dev/null)
(cd "$proj" && ./bin/bp3 q demo-q n node-2-second e handoff --commit "$sha" --reason "wip" >/dev/null)

payload="$(printf '{"cwd":"%s","context_window":{"context_window_size":1048576,"used_percentage":25.0,"total_input_tokens":200000,"total_output_tokens":60000}}' "$proj")"
out="$(printf '%s' "$payload" | NO_COLOR=1 "$script")"
assert_contains "$out" "bp3(repo): demo-q" "quest name"
assert_contains "$out" "[████░░░░] 1/2 (50%)" "progress bar and pct"
assert_contains "$out" "2-second (handed_off c1)" "active node and state"
assert_contains "$out" "ctx 262k/1.0M (25%)" "context token usage"

# 3. Red-ink working copy takes precedence over active/landed quest.json
touch "$proj/docs/quests/demo-q/quest.red-ink.json"
out="$(printf '%s' "$payload" | NO_COLOR=1 "$script")"
assert_contains "$out" "bp3(repo): demo-q [red-ink]" "red-ink mode"
assert_contains "$out" "ctx 262k/1.0M (25%)" "context tokens in red-ink mode"
rm -f "$proj/docs/quests/demo-q/quest.red-ink.json"

# 3b. Multiple active quests on one branch emits WARN
mkdir -p "$proj/docs/quests/second-q"
write_quest_json "$proj/docs/quests/second-q/quest.json" "second-q" "active"
out="$(printf '%s' "$payload" | NO_COLOR=1 "$script")"
assert_contains "$out" "WARN: 2 active quests" "multi-active warning"
rm -rf "$proj/docs/quests/second-q"

# 4. Idle bp3 repo (no active quest) still prints context tokens and exits 0
write_quest_json "$proj/docs/quests/demo-q/quest.json" "demo-q" "landed"
out="$(printf '%s' "$payload" | NO_COLOR=1 "$script")"
assert_contains "$out" "bp3(repo): idle" "idle state"
assert_contains "$out" "ctx 262k/1.0M (25%)" "context tokens in idle state"

# 4. Non-bp3 directory prints context tokens only and exits 0
nonbp3="$work/plain"
mkdir -p "$nonbp3"
payload2="$(printf '{"cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":88.0}}' "$nonbp3")"
out="$(printf '%s' "$payload2" | NO_COLOR=1 "$script")"
assert_contains "$out" "ctx 880k/1.0M (88%)" "non-bp3 ctx only"

# 5. Malformed stdin fails open (exit 0)
printf '{broken' | NO_COLOR=1 "$script" >/dev/null
checks=$((checks + 1))

# --- session-scoped-statusline session.2: parallel session isolation & anti-hijack ---
mkdir -p "$proj/docs/quests/q-alpha" "$proj/docs/quests/q-beta" "$proj/docs/quests/stale-q"
(cd "$proj" && ./bin/bp3 q c q-alpha >/dev/null)
write_quest_json "$proj/docs/quests/q-alpha/quest.json" "q-alpha" "proposed"
write_quest_json "$proj/docs/quests/q-beta/quest.json" "q-beta" "proposed"
write_quest_json "$proj/docs/quests/stale-q/quest.json" "stale-q" "proposed"
git -C "$proj" add -A && git -C "$proj" commit -qm "add parallel quest fixtures"
echo alpha >> "$proj/work.txt"
git -C "$proj" add work.txt && git -C "$proj" commit -qm "q-alpha work"
sha2="$(git -C "$proj" rev-parse HEAD)"


(cd "$proj" && ./bin/bp3 q q-alpha c node-1-first >/dev/null)
(cd "$proj" && ./bin/bp3 q q-alpha c node-2-second >/dev/null)
(cd "$proj" && ./bin/bp3 q q-alpha n node-1-first e handoff --commit "$sha2" --reason "ok" >/dev/null)
(cd "$proj" && fixture_grade fixture_q q-alpha n node-1-first e grade --verdict ship --reason "ok" | jq -e '.fin=="node_fin" and .released and .consumed' >/dev/null)
(cd "$proj" && ./bin/bp3 q q-alpha n node-2-second e handoff --commit "$sha2" --reason "wip" >/dev/null)

touch "$proj/docs/quests/q-beta/quest.red-ink.json"
# Plant an abandoned quest.2b-reviewed.json that used to hijack every terminal
touch "$proj/docs/quests/stale-q/quest.2b-reviewed.json"

sess_dir="$(cd "$proj" && cd "$(git rev-parse --git-common-dir)" && pwd -P)/bp3/session-to-statusline"
mkdir -p "$sess_dir"
printf '{"session_id":"sess-A","target_kind":"quest","quest":"q-alpha","map":null,"mode":"induct","desk":null,"red_ink_path":null,"updated_ts":1795640000}\n' > "$sess_dir/sess-A.json"
printf '{"session_id":"sess-B","target_kind":"quest","quest":"q-beta","map":null,"mode":"red-ink","desk":null,"red_ink_path":"docs/quests/q-beta/quest.red-ink.json","updated_ts":1795640000}\n' > "$sess_dir/sess-B.json"

# 6a. Parallel sessions sess-A (session_id) and sess-B (conversationId) show distinct quests simultaneously
pay_a="$(printf '{"session_id":"sess-A","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":20.0}}' "$proj")"
out_a="$(printf '%s' "$pay_a" | NO_COLOR=1 "$script")"
assert_contains "$out_a" "bp3(repo): q-alpha [████░░░░] 1/2 (50%)" "sess-A induct progress"
assert_contains "$out_a" "2-second (handed_off c1)" "sess-A active node"
assert_contains "$out_a" "ctx 200k/1.0M (20%)" "sess-A ctx"

pay_b="$(printf '{"conversationId":"sess-B","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":20.0}}' "$proj")"
out_b="$(printf '%s' "$pay_b" | NO_COLOR=1 "$script")"
assert_contains "$out_b" "bp3(repo): q-beta [red-ink]" "sess-B red-ink mode"
assert_contains "$out_b" "ctx 200k/1.0M (20%)" "sess-B ctx"

# 6b. Unbound session sess-C shows bp3(repo): idle even with stale-q/quest.2b-reviewed.json on disk
pay_c="$(printf '{"session_id":"sess-C","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":20.0}}' "$proj")"
out_c="$(printf '%s' "$pay_c" | NO_COLOR=1 "$script")"
assert_contains "$out_c" "bp3(repo): idle" "unbound sess-C not hijacked by stale 2b-reviewed"
assert_contains "$out_c" "ctx 200k/1.0M (20%)" "unbound sess-C ctx"

# 6b2. Malformed session_id (../evil) fails safe to bp3(repo): idle (never falls back to global red-ink glob)
pay_bad="$(printf '{"session_id":"../evil","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":20.0}}' "$proj")"
out_bad="$(printf '%s' "$pay_bad" | NO_COLOR=1 "$script")"
assert_contains "$out_bad" "bp3(repo): idle" "invalid session_id fails safe to idle"

# 6c. Deleting q-beta/quest.red-ink.json immediately unfreezes sess-B -> bp3(repo): idle
rm -f "$proj/docs/quests/q-beta/quest.red-ink.json"
out_b2="$(printf '%s' "$pay_b" | NO_COLOR=1 "$script")"
assert_contains "$out_b2" "bp3(repo): idle" "sess-B drops red-ink when working copy removed"

# 6d. transcript_path fallback extracts session ID when session_id / conversation_id omitted
pay_tx="$(printf '{"transcript_path":"/Users/test/.gemini/antigravity-cli/brain/sess-A/.system_generated/logs/transcript.jsonl","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":20.0}}' "$proj")"
out_tx="$(printf '%s' "$pay_tx" | NO_COLOR=1 "$script")"
assert_contains "$out_tx" "bp3(repo): q-alpha [████░░░░] 1/2 (50%)" "transcript_path fallback resolves sess-A"

# 6e. Promoted/landed bound quest drops session to bp3(repo): idle
write_quest_json "$proj/docs/quests/q-alpha/quest.json" "q-alpha" "landed"
out_a_landed="$(printf '%s' "$pay_a" | NO_COLOR=1 "$script")"
assert_contains "$out_a_landed" "bp3(repo): idle" "landed bound quest drops to idle"
write_quest_json "$proj/docs/quests/q-alpha/quest.json" "q-alpha" "proposed"

# 6f. Worktree on quest/<slug> branch falls back to quest/<slug> for an unbound session
wt_q="$work/wt-q-alpha"
git -C "$proj" worktree add -q -b quest/q-alpha "$wt_q"
pay_wt="$(printf '{"session_id":"sess-wt-unbound","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":20.0}}' "$wt_q")"
out_wt="$(printf '%s' "$pay_wt" | NO_COLOR=1 "$script")"
assert_contains "$out_wt" "bp3(repo): q-alpha [████░░░░] 1/2 (50%)" "quest/<slug> worktree fallback for unbound session"
git -C "$proj" worktree remove --force "$wt_q"

# 6g. Host repo (no $host/bin/bp3, single installed bp3 binary on PATH) resolves session binding cleanly
host="$work/host-repo"
mkdir -p "$host/docs/quests/host-q" "$host/plans" "$work/bin"
cp "$repo/_build/default/src/quest/main.exe" "$work/bin/bp3"
cp "$repo/plans/default.yaml" "$host/plans/default.yaml"
chmod +x "$work/bin/bp3"
git -C "$host" init -q -b master
git -C "$host" config user.email test@bp3
git -C "$host" config user.name test
write_quest_json "$host/docs/quests/host-q/quest.json" "host-q" "proposed"
git -C "$host" add -A && git -C "$host" commit -qm init
(cd "$host" && env -u BP3_Q_BIN PATH="$work/bin:$PATH" bp3 q c host-q >/dev/null)
(cd "$host" && env -u BP3_Q_BIN PATH="$work/bin:$PATH" bp3 q host-q c node-1-one >/dev/null)
host_sess="$(cd "$host" && cd "$(git rev-parse --git-common-dir)" && pwd -P)/bp3/session-to-statusline"
mkdir -p "$host_sess"
printf '{"session_id":"host-S","target_kind":"quest","quest":"host-q","map":null,"mode":"induct","desk":null,"red_ink_path":null,"updated_ts":1795640000}\n' > "$host_sess/host-S.json"
pay_host="$(printf '{"conversation_id":"host-S","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":15.0}}' "$host")"
out_host="$(printf '%s' "$pay_host" | NO_COLOR=1 env -u BP3_Q_BIN PATH="$work/bin:$PATH" "$script")"
assert_contains "$out_host" "bp3(host-repo): host-q [░░░░░░░░] 0/1 (0%)" "host repo session lookup"

# --- fast-statusline status.1: deterministic fork caps, shared per-repo cache, fallback, bounded stdin ---
count_lines() {
  local file="$1" pat="$2"
  if [ ! -f "$file" ]; then
    echo 0
    return 0
  fi
  grep -c -- "$pat" "$file" 2>/dev/null || true
}

fast_repo="$work/fast-repo"
mkdir -p "$fast_repo/docs/quests/fast-q" "$fast_repo/docs/quests/old-99" "$fast_repo/plans" "$fast_repo/bin" "$fast_repo/_build/default/src/quest"
cp "$repo/plans/default.yaml" "$fast_repo/plans/default.yaml"
cp "$repo/_build/default/src/quest/main.exe" "$fast_repo/_build/default/src/quest/main.exe"
# Plant 50 historical quest.json files to prove O(1) outer scan count
i=1
while [ "$i" -le 50 ]; do
  qslug="$(printf 'hist-%02d' "$i")"
  mkdir -p "$fast_repo/docs/quests/$qslug"
  write_quest_json "$fast_repo/docs/quests/$qslug/quest.json" "$qslug" "landed"
  i=$((i + 1))
done
write_quest_json "$fast_repo/docs/quests/fast-q/quest.json" "fast-q" "proposed"
write_quest_json "$fast_repo/docs/quests/old-99/quest.json" "old-99" "landed"

# Counting bp3 wrapper in fast_repo/bin/bp3
bp3_log="$work/bp3-calls.log"
cat > "$fast_repo/bin/bp3" <<WRAP
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$bp3_log"
exec "$repo/bin/bp3" "\$@"
WRAP
chmod +x "$fast_repo/bin/bp3"

git -C "$fast_repo" init -q -b master
git -C "$fast_repo" config user.email test@bp3
git -C "$fast_repo" config user.name test
host_policy "$fast_repo"
(cd "$fast_repo" && BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" ./bin/bp3 q c fast-q >/dev/null)
git -C "$fast_repo" add -A && git -C "$fast_repo" commit -qm "init 50-quest fixture"
echo fast > "$fast_repo/work.txt"
git -C "$fast_repo" add work.txt && git -C "$fast_repo" commit -qm "fast-q work"
fast_sha="$(git -C "$fast_repo" rev-parse HEAD)"


(cd "$fast_repo" && BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" ./bin/bp3 q fast-q c node-1-first >/dev/null)
(cd "$fast_repo" && BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" ./bin/bp3 q fast-q c node-2-second >/dev/null)
(cd "$fast_repo" && BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" ./bin/bp3 q fast-q n node-1-first e handoff --commit "$fast_sha" --reason "ok" >/dev/null)
(cd "$fast_repo" && BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" fixture_grade fixture_q fast-q n node-1-first e grade --verdict ship --reason "ok" | jq -e '.fin=="node_fin" and .released and .consumed' >/dev/null)
(cd "$fast_repo" && BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" ./bin/bp3 q fast-q n node-2-second e handoff --commit "$fast_sha" --reason "wip" >/dev/null)

# Plant an unrelated quest with a 99.0.0 bp3_version stamp (proves --fast skips repo-wide scan)
(cd "$fast_repo" && BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" ./bin/bp3 q c old-99 >/dev/null)
(cd "$fast_repo" && BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" ./bin/bp3 q old-99 c node-o1 >/dev/null)
sqlite3 "$BP3_DB" "
  INSERT INTO ledger_events(repo_id,quest,node,seq,ts,edge,from_st,to_st,cycle,commit_sha,verdict,reason,harness,model,decider,bp3_version,run_id,checkpoint,extra_json)
  SELECT repo_id,'old-99','node-o1',2,'2026-01-01T00:00:00Z','note','todo','todo',1,NULL,NULL,'stamp','t','t','agent','99.0.0','',NULL,'{}'
  FROM nodes WHERE quest='old-99' AND node='node-o1';
"

fast_common="$(cd "$fast_repo" && cd "$(git rev-parse --git-common-dir)" && pwd -P)"
mkdir -p "$fast_common/bp3/session-to-statusline"
for psid in sess-fast sess-p1 sess-p2 sess-p3 sess-p4 sess-p5; do
  printf '{"session_id":"%s","target_kind":"quest","quest":"fast-q","map":null,"mode":"induct","desk":null,"red_ink_path":null,"updated_ts":1796100000}\n' "$psid" > "$fast_common/bp3/session-to-statusline/${psid}.json"
done

# Build deterministic PATH counting shim for grep, awk, date, jq, git
shim_dir="$work/shim-bin"
tool_log="$work/tools.log"
mkdir -p "$shim_dir"
for tool in grep awk date jq git; do
  real_bin="$(command -v "$tool")"
  cat > "$shim_dir/$tool" <<SHIM
#!/usr/bin/env bash
printf '%s %s\n' "$tool" "\$*" >> "$tool_log"
exec "$real_bin" "\$@"
SHIM
  chmod +x "$shim_dir/$tool"
done

# 7. Cold miss on 50-quest repo: deterministic fork bounds + --fast path + wall time
: > "$tool_log"
: > "$bp3_log"
pay_fast="$(printf '{"session_id":"sess-fast","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":25.0}}' "$fast_repo")"
out_fast="$(printf '%s' "$pay_fast" | NO_COLOR=1 BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" PATH="$shim_dir:$PATH" "$script")"
assert_contains "$out_fast" "bp3(fast-repo): fast-q [████░░░░] 1/2 (50%)" "50-quest cold miss progress"
assert_contains "$out_fast" "2-second (handed_off c1)" "50-quest cold miss active node"
assert_contains "$out_fast" "ctx 250k/1.0M (25%)" "50-quest cold miss ctx"
printf '%s' "$out_fast" | grep -qE '\| [0-9]+[smh]' || fail "50-quest cold miss missing wall time: $out_fast"
checks=$((checks + 1))

c_grep="$(count_lines "$tool_log" '^grep ')"
c_awk="$(count_lines "$tool_log" '^awk ')"
c_date="$(count_lines "$tool_log" '^date ')"
c_jq="$(count_lines "$tool_log" '^jq ')"
c_jq_scan="$(count_lines "$tool_log" '^jq .*quest\.json')"
c_git_rev="$(count_lines "$tool_log" '^git .*rev-parse')"
c_git_all="$(count_lines "$tool_log" '^git ')"
c_git_diff="$(count_lines "$tool_log" '^git .*diff-tree')"
c_git_show="$(count_lines "$tool_log" '^git .*show ')"
c_bp3="$(count_lines "$bp3_log" '^q r fast-q --fast$')"
c_bp3_all="$(count_lines "$bp3_log" '.')"
[ "$c_grep" -eq 0 ] || fail "50-quest cold miss grep count expected 0, got $c_grep"
[ "$c_awk" -eq 0 ] || fail "50-quest cold miss awk count expected 0, got $c_awk"
[ "$c_date" -eq 0 ] || fail "50-quest cold miss date count expected 0, got $c_date"
[ "$c_jq" -le 4 ] || fail "50-quest cold miss jq count expected <=4, got $c_jq"
[ "$c_jq_scan" -eq 1 ] || fail "50-quest cold miss jq quest.json scan expected 1, got $c_jq_scan"
[ "$c_git_rev" -le 2 ] || fail "50-quest cold miss git rev-parse expected <=2 (1 outer + 1 bp3 --git-common-dir), got $c_git_rev"
[ "$c_git_all" -le 2 ] || fail "50-quest cold miss total git count expected <=2 (zero for-each-ref/cat-file under SQLite), got $c_git_all"
[ "$c_git_diff" -eq 0 ] || fail "50-quest cold miss git diff-tree expected 0, got $c_git_diff"
[ "$c_git_show" -eq 0 ] || fail "50-quest cold miss git show expected 0, got $c_git_show"
[ "$c_bp3" -eq 1 ] && [ "$c_bp3_all" -eq 1 ] || fail "50-quest cold miss expected 1 'q r fast-q --fast' call, got fast=$c_bp3 all=$c_bp3_all"
checks=$((checks + 10))

# 8. Shared per-repo cache across 5 distinct agy sessions/processes -> O(1) bp3 & jq scan work (not per-process!)
rm -f "$fast_common/bp3/cache"/*.tsv
: > "$tool_log"
: > "$bp3_log"
for psid in sess-p1 sess-p2 sess-p3 sess-p4 sess-p5; do
  pay_p="$(printf '{"session_id":"%s","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":30.0}}' "$psid" "$fast_repo")"
  out_p="$(printf '%s' "$pay_p" | NO_COLOR=1 BP3_STATUSLINE_CACHE_TTL=30 BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" PATH="$shim_dir:$PATH" "$script")"
  assert_contains "$out_p" "bp3(fast-repo): fast-q [████░░░░] 1/2 (50%)" "shared cache $psid progress"
  assert_contains "$out_p" "2-second (handed_off c1)" "shared cache $psid node"
done
p_bp3="$(count_lines "$bp3_log" '.')"
p_jq_scan="$(count_lines "$tool_log" '^jq .*quest\.json')"
p_grep="$(count_lines "$tool_log" '^grep ')"
p_awk="$(count_lines "$tool_log" '^awk ')"
p_date="$(count_lines "$tool_log" '^date ')"
[ "$p_bp3" -eq 1 ] || fail "5 distinct sessions expected 1 shared bp3 call (not per-process), got $p_bp3"
[ "$p_jq_scan" -eq 1 ] || fail "5 distinct sessions expected 1 shared jq quest.json scan (not per-process), got $p_jq_scan"
[ "$p_grep" -eq 0 ] || fail "5 distinct sessions expected 0 grep calls, got $p_grep"
[ "$p_awk" -eq 0 ] || fail "5 distinct sessions expected 0 awk calls, got $p_awk"
[ "$p_date" -eq 0 ] || fail "5 distinct sessions expected 0 date calls, got $p_date"
checks=$((checks + 5))

# 8b. 5 truly concurrent parallel processes racing a cold cache -> single-flight prevents thundering herd and leaks zero stderr
rm -f "$fast_common/bp3/cache"/*.tsv
: > "$tool_log"
: > "$bp3_log"
par_dir="$work/par-out"
mkdir -p "$par_dir"
par_pids=()
for psid in sess-p1 sess-p2 sess-p3 sess-p4 sess-p5; do
  pay_p="$(printf '{"session_id":"%s","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":30.0}}' "$psid" "$fast_repo")"
  (printf '%s' "$pay_p" | NO_COLOR=1 BP3_STATUSLINE_CACHE_TTL=30 BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" PATH="$shim_dir:$PATH" "$script" > "$par_dir/${psid}.out" 2> "$par_dir/${psid}.err") &
  par_pids+=("$!")
done
for pid in "${par_pids[@]}"; do
  wait "$pid"
done
for psid in sess-p1 sess-p2 sess-p3 sess-p4 sess-p5; do
  out_p="$(cat "$par_dir/${psid}.out")"
  err_p="$(cat "$par_dir/${psid}.err")"
  assert_contains "$out_p" "bp3(fast-repo): fast-q [████░░░░] 1/2 (50%)" "parallel cold race $psid progress"
  [ -z "$err_p" ] || fail "parallel cold race $psid leaked stderr: $err_p"
done
par_bp3="$(count_lines "$bp3_log" '.')"
par_jq_scan="$(count_lines "$tool_log" '^jq .*quest\.json')"
par_grep="$(count_lines "$tool_log" '^grep ')"
[ "$par_bp3" -eq 1 ] || fail "5 concurrent cold processes expected 1 single-flight bp3 call, got $par_bp3"
[ "$par_jq_scan" -eq 1 ] || fail "5 concurrent cold processes expected 1 single-flight jq quest.json scan, got $par_jq_scan"
[ "$par_grep" -eq 0 ] || fail "5 concurrent cold processes expected 0 grep calls, got $par_grep"
checks=$((checks + 8))

# 9. Zero-ms invalidation on bp3 q cache stamp move even under a long TTL (60s)
# Remove the planted 99.0.0 fixture row first so E_VERSION_AHEAD allows advancing fast-q
sqlite3 "$BP3_DB" "DELETE FROM ledger_events WHERE quest='old-99' AND bp3_version='99.0.0';"
(cd "$fast_repo" && BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" fixture_grade fixture_q fast-q n node-2-second e grade --verdict ship --reason "shipped" | jq -e '.fin=="node_fin" and .released and .consumed' >/dev/null)
pay_p1="$(printf '{"session_id":"sess-p1","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":30.0}}' "$fast_repo")"
out_after="$(printf '%s' "$pay_p1" | NO_COLOR=1 BP3_STATUSLINE_CACHE_TTL=60 BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" "$script")"
assert_contains "$out_after" "bp3(fast-repo): fast-q [████████] 2/2 (100%)" "instant loose-ref invalidation progress"
assert_contains "$out_after" "finished (goal_fin)" "instant loose-ref invalidation goal_fin"

# 10. Single-flight lock: peer holding fresh lock serves existing cache (0 bp3 calls); stale lock (>10s) is reclaimed
rcache_file="$(echo "$fast_common/bp3/cache"/rollup-*.tsv)"
[ -f "$rcache_file" ] || fail "expected rollup cache file under $fast_common/bp3/cache"
rlock_dir="${rcache_file/rollup-/.lock-rollup-}"
rlock_dir="${rlock_dir%.tsv}"
# Backdate cached_ts to 1 so TTL is expired, and hold a fresh lock as a simulated peer
rest_tsv="$(cut -f2- "$rcache_file")"
printf '1\t%s\n' "$rest_tsv" > "$rcache_file"
mkdir -p "$rlock_dir"
date -u +%s > "$rlock_dir/ts"
: > "$bp3_log"
out_swr="$(printf '%s' "$pay_p1" | NO_COLOR=1 BP3_STATUSLINE_CACHE_TTL=5 BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" "$script")"
assert_contains "$out_swr" "bp3(fast-repo): fast-q [████████] 2/2 (100%)" "single-flight peer serves stale-while-revalidate cache"
[ "$(count_lines "$bp3_log" '.')" -eq 0 ] || fail "peer holding lock should avoid duplicate bp3 fork, got $(count_lines "$bp3_log" '.')"
checks=$((checks + 1))

# Stale lock (ts=1, >10s old) with no cache file must be reclaimed cleanly
rm -f "$rcache_file"
printf '1\n' > "$rlock_dir/ts"
: > "$bp3_log"
out_reclaim="$(printf '%s' "$pay_p1" | NO_COLOR=1 BP3_STATUSLINE_CACHE_TTL=5 BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" "$script")"
assert_contains "$out_reclaim" "bp3(fast-repo): fast-q [████████] 2/2 (100%)" "stale lock reclaimed cleanly"
[ ! -d "$rlock_dir" ] || fail "stale lock directory was not released"
checks=$((checks + 1))

# 11. Idle session fast-exit skips grep and bp3 completely
rm -f "$fast_common/bp3/cache"/*.tsv
: > "$tool_log"
: > "$bp3_log"
pay_idle="$(printf '{"session_id":"sess-idle","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":10.0}}' "$fast_repo")"
out_idle="$(printf '%s' "$pay_idle" | NO_COLOR=1 BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" PATH="$shim_dir:$PATH" "$script")"
assert_contains "$out_idle" "bp3(fast-repo): idle" "idle fast-exit output"
[ "$(count_lines "$tool_log" '^grep ')" -eq 0 ] || fail "idle fast-exit should run 0 greps"
[ "$(count_lines "$bp3_log" '.')" -eq 0 ] || fail "idle fast-exit should run 0 bp3 calls"
checks=$((checks + 2))

# 12. Older bp3 binary rejecting --fast falls back cleanly to `bp3 q r <quest>`
legacy_repo="$work/legacy-repo"
mkdir -p "$legacy_repo/docs/quests/legacy-q" "$legacy_repo/plans" "$legacy_repo/bin"
cp "$repo/plans/default.yaml" "$legacy_repo/plans/default.yaml"
cat > "$legacy_repo/bin/bp3" <<LEG
#!/usr/bin/env bash
for arg in "\$@"; do
  if [ "\$arg" = "--fast" ]; then
    printf '{"ok":false,"error":{"code":"E_USAGE","facts":{"detail":"unknown flag: --fast"},"guidance":"Fix the call"}}\n'
    exit 2
  fi
done
exec "$repo/_build/default/src/quest/main.exe" "\$@"
LEG
chmod +x "$legacy_repo/bin/bp3"
git -C "$legacy_repo" init -q -b master
git -C "$legacy_repo" config user.email test@bp3
git -C "$legacy_repo" config user.name test
host_policy "$legacy_repo"
(cd "$legacy_repo" && BP3_ROOT="$legacy_repo" ./bin/bp3 q c legacy-q >/dev/null)
write_quest_json "$legacy_repo/docs/quests/legacy-q/quest.json" "legacy-q" "active"
git -C "$legacy_repo" add -A && git -C "$legacy_repo" commit -qm "init legacy"
echo leg > "$legacy_repo/work.txt"
git -C "$legacy_repo" add work.txt && git -C "$legacy_repo" commit -qm "legacy work"
leg_sha="$(git -C "$legacy_repo" rev-parse HEAD)"

(cd "$legacy_repo" && BP3_ROOT="$legacy_repo" ./bin/bp3 q legacy-q c node-1-first >/dev/null)
(cd "$legacy_repo" && BP3_ROOT="$legacy_repo" ./bin/bp3 q legacy-q c node-2-second >/dev/null)
(cd "$legacy_repo" && BP3_ROOT="$legacy_repo" ./bin/bp3 q legacy-q n node-1-first e handoff --commit "$leg_sha" --reason "ok" >/dev/null)
(cd "$legacy_repo" && BP3_ROOT="$legacy_repo" fixture_grade fixture_q legacy-q n node-1-first e grade --verdict ship --reason "ok" | jq -e '.fin=="node_fin" and .released and .consumed' >/dev/null)
(cd "$legacy_repo" && BP3_ROOT="$legacy_repo" ./bin/bp3 q legacy-q n node-2-second e handoff --commit "$leg_sha" --reason "wip" >/dev/null)
pay_leg="$(printf '{"cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":40.0}}' "$legacy_repo")"
out_leg="$(printf '%s' "$pay_leg" | NO_COLOR=1 "$script")"
assert_contains "$out_leg" "bp3(legacy-repo): legacy-q [████░░░░] 1/2 (50%)" "older bp3 --fast fallback progress"
assert_contains "$out_leg" "2-second (handed_off c1)" "older bp3 --fast fallback active node"

# 13. Bounded stdin read: unclosed pipe exits 0 within ~2s (never blocks 10s until 5s SIGKILL)
hang_fifo="$work/hang.fifo"
mkfifo "$hang_fifo"
(sleep 10 > "$hang_fifo") >/dev/null 2>&1 &
bg_pid=$!
t_start="$(date -u +%s)"
(cd "$nonbp3" && NO_COLOR=1 "$script" < "$hang_fifo" >/dev/null)
t_end="$(date -u +%s)"
kill "$bg_pid" 2>/dev/null || true
wait "$bg_pid" 2>/dev/null || true
t_elapsed=$(( t_end - t_start ))
[ "$t_elapsed" -le 6 ] || fail "unclosed stdin pipe took ${t_elapsed}s (expected <= 6s bounded read)"
checks=$((checks + 1))

# 14. Nested subdirectory cwd resolves relative --git-common-dir against $cwd (not $root) and creates no spurious .git outside repo
sub_outer="$work/outer/mid/subrepo"
mkdir -p "$sub_outer/sub/deep" "$sub_outer/docs/quests/sub-q" "$sub_outer/plans" "$sub_outer/bin" "$sub_outer/_build/default/src/quest"
cp "$repo/plans/default.yaml" "$sub_outer/plans/default.yaml"
cp "$repo/bin/bp3" "$sub_outer/bin/bp3"
chmod +x "$sub_outer/bin/bp3"
cp "$repo/_build/default/src/quest/main.exe" "$sub_outer/_build/default/src/quest/main.exe"
write_quest_json "$sub_outer/docs/quests/sub-q/quest.json" "sub-q" "proposed"
git -C "$sub_outer" init -q -b master
git -C "$sub_outer" config user.email test@bp3
git -C "$sub_outer" config user.name test
git -C "$sub_outer" add -A && git -C "$sub_outer" commit -qm "init nested subdir fixture"
(cd "$sub_outer" && BP3_ROOT="$sub_outer" BP3_Q_BIN="$sub_outer/_build/default/src/quest/main.exe" ./bin/bp3 q c sub-q >/dev/null)
(cd "$sub_outer" && BP3_ROOT="$sub_outer" BP3_Q_BIN="$sub_outer/_build/default/src/quest/main.exe" ./bin/bp3 q sub-q c node-1-first >/dev/null)
sub_common="$(cd "$sub_outer" && cd "$(git rev-parse --git-common-dir)" && pwd -P)"
mkdir -p "$sub_common/bp3/session-to-statusline"
printf '{"session_id":"sess-sub","target_kind":"quest","quest":"sub-q","map":null,"mode":"induct","desk":null,"red_ink_path":null,"updated_ts":1796100000}\n' > "$sub_common/bp3/session-to-statusline/sess-sub.json"
pay_sub="$(printf '{"session_id":"sess-sub","cwd":"%s/sub/deep","context_window":{"context_window_size":1000000,"used_percentage":25.0}}' "$sub_outer")"
out_sub="$(printf '%s' "$pay_sub" | NO_COLOR=1 "$script")"
assert_contains "$out_sub" "bp3(subrepo): sub-q [░░░░░░░░] 0/1 (0%)" "nested subdir session lookup progress"
assert_contains "$out_sub" "1-first (todo c1)" "nested subdir session lookup node"
[ ! -e "$work/outer/.git" ] || fail "spurious .git directory created at $work/outer/.git"
[ ! -e "$work/outer/mid/.git" ] || fail "spurious .git directory created at $work/outer/mid/.git"
[ -d "$sub_common/bp3/cache" ] || fail "expected cache under real common dir $sub_common/bp3/cache"
checks=$((checks + 3))

# --- statusline-red-ink-and-maps status.1: clean cut, draft red-ink, map render, parent-map breadcrumb, concurrent map cache ---
# 15a. Legacy sessions/<sid>.json is strictly ignored (no fallback)
proj_state="$(cd "$proj" && cd "$(git rev-parse --git-common-dir)" && pwd -P)/bp3"
legacy_sess_dir="$proj_state/sessions"
mkdir -p "$legacy_sess_dir"
printf '{"session_id":"sess-legacy-only","quest":"q-alpha","mode":"induct","desk":null,"red_ink_path":null,"updated_ts":1796100000}\n' > "$legacy_sess_dir/sess-legacy-only.json"
pay_leg_only="$(printf '{"session_id":"sess-legacy-only","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":20.0}}' "$proj")"
out_leg_only="$(printf '%s' "$pay_leg_only" | NO_COLOR=1 "$script")"
assert_contains "$out_leg_only" "bp3(repo): idle" "legacy sessions/ directory strictly ignored"
rm -rf "$legacy_sess_dir"

# 15b. Draft-desk quest red-ink renders from master cwd; deleting copy drops to idle; traversal red_ink_path rejected
draft_wt="$work/wt-draft-red-ink"
git -C "$proj" worktree add -q -b draft/red-ink-q-beta "$draft_wt"
draft_wt_real="$(cd "$draft_wt" && pwd -P)"
mkdir -p "$draft_wt/docs/quests/q-beta" "$draft_wt/docs/maps/demo-map"
touch "$draft_wt/docs/quests/q-beta/quest.red-ink.json"
touch "$draft_wt/docs/maps/demo-map/map.red-ink.json"

printf '{"session_id":"sess-draft-q","target_kind":"quest","quest":"q-beta","map":null,"mode":"red-ink","desk":"%s","red_ink_path":"docs/quests/q-beta/quest.red-ink.json","updated_ts":1796100000}\n' "$draft_wt_real" > "$sess_dir/sess-draft-q.json"
pay_dq="$(printf '{"session_id":"sess-draft-q","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":20.0}}' "$proj")"
out_dq="$(printf '%s' "$pay_dq" | NO_COLOR=1 "$script")"
assert_contains "$out_dq" "bp3(repo): q-beta [red-ink]" "draft-desk quest red-ink from master cwd"

rm -f "$draft_wt/docs/quests/q-beta/quest.red-ink.json"
out_dq_gone="$(printf '%s' "$pay_dq" | NO_COLOR=1 "$script")"
assert_contains "$out_dq_gone" "bp3(repo): idle" "draft-desk quest red-ink drops to idle when copy deleted"

# Missing/deleted s_desk must fail closed even if a stale in-repo copy exists under $root
touch "$proj/docs/quests/q-beta/quest.red-ink.json"
printf '{"session_id":"sess-gone-desk","target_kind":"quest","quest":"q-beta","map":null,"mode":"red-ink","desk":"%s/no-such-draft-desk","red_ink_path":"docs/quests/q-beta/quest.red-ink.json","updated_ts":1796100000}\n' "$work" > "$sess_dir/sess-gone-desk.json"
pay_gd="$(printf '{"session_id":"sess-gone-desk","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":20.0}}' "$proj")"
out_gd="$(printf '%s' "$pay_gd" | NO_COLOR=1 "$script")"
assert_contains "$out_gd" "bp3(repo): idle" "missing s_desk fails closed instead of falling back to root"
rm -f "$proj/docs/quests/q-beta/quest.red-ink.json"

# Traversal red_ink_path must be rejected
printf '{"session_id":"sess-trav","target_kind":"quest","quest":"q-beta","map":null,"mode":"red-ink","desk":"%s","red_ink_path":"../../etc/hosts","updated_ts":1796100000}\n' "$draft_wt_real" > "$sess_dir/sess-trav.json"
pay_trav="$(printf '{"session_id":"sess-trav","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":20.0}}' "$proj")"
out_trav="$(printf '%s' "$pay_trav" | NO_COLOR=1 "$script")"
assert_contains "$out_trav" "bp3(repo): idle" "traversal red_ink_path rejected"

# 15c. Draft-desk map red-ink renders map:<m> [red-ink]
printf '{"session_id":"sess-draft-m","target_kind":"map","quest":null,"map":"demo-map","mode":"red-ink","desk":"%s","red_ink_path":"docs/maps/demo-map/map.red-ink.json","updated_ts":1796100000}\n' "$draft_wt_real" > "$sess_dir/sess-draft-m.json"
pay_dm="$(printf '{"session_id":"sess-draft-m","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":20.0}}' "$proj")"
out_dm="$(printf '%s' "$pay_dm" | NO_COLOR=1 "$script")"
assert_contains "$out_dm" "bp3(repo): map:demo-map [red-ink]" "draft-desk map red-ink from master cwd"
git -C "$proj" worktree remove --force "$draft_wt"

# 15d. Map-backed quest session renders parent map breadcrumb (map:<m> > <quest>)
printf '{"session_id":"sess-qm","target_kind":"quest","quest":"q-alpha","map":"demo-map","mode":"induct","desk":null,"red_ink_path":null,"updated_ts":1796100000}\n' > "$sess_dir/sess-qm.json"
pay_qm="$(printf '{"session_id":"sess-qm","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":20.0}}' "$proj")"
out_qm="$(printf '%s' "$pay_qm" | NO_COLOR=1 "$script")"
assert_contains "$out_qm" "bp3(repo): map:demo-map > q-alpha [████░░░░] 1/2 (50%)" "map-backed quest breadcrumb"

# 15e. Map progress bar, blocked state, all-merged state, map/<slug> worktree fallback, 0ms landed invalidation, 5-way concurrent cold map cache, and older-bp3 fallback
map_repo="$work/map-repo"
mkdir -p "$map_repo/docs/maps/demo-map" "$map_repo/docs/quests/mq1" "$map_repo/docs/quests/mq2" "$map_repo/docs/quests/mq3" "$map_repo/docs/quests/mq-can" "$map_repo/plans" "$map_repo/bin" "$map_repo/_build/default/src/quest"
cp "$repo/plans/default.yaml" "$map_repo/plans/default.yaml"
cp "$repo/_build/default/src/quest/main.exe" "$map_repo/_build/default/src/quest/main.exe"
map_bp3_log="$work/map-bp3.log"
cat > "$map_repo/bin/bp3" <<MWRAP
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$map_bp3_log"
exec "$repo/bin/bp3" "\$@"
MWRAP
chmod +x "$map_repo/bin/bp3"

write_quest_json "$map_repo/docs/quests/mq1/quest.json" "mq1" "proposed"
write_quest_json "$map_repo/docs/quests/mq2/quest.json" "mq2" "proposed"
write_quest_json "$map_repo/docs/quests/mq3/quest.json" "mq3" "proposed"
write_quest_json "$map_repo/docs/quests/mq-can/quest.json" "mq-can" "canceled"
cat > "$map_repo/docs/maps/demo-map/map.json" <<'MJSON'
{
  "version": 1,
  "id": "demo-map",
  "title": "Demo Map",
  "tldr": "Statusline map fixture mentioning \"landed\" in prose.",
  "context": "Tests map progress bar, wave counts, and caching.",
  "status": "active",
  "tracks": [{"id": "core", "title": "Core"}],
  "quests": [
    {"slug": "mq1", "track": "core", "summary": "First", "depends_on": [], "owns": ["src/a/**"]},
    {"slug": "mq2", "track": "core", "summary": "Second", "depends_on": [], "owns": ["src/b/**"]},
    {"slug": "mq3", "track": "core", "summary": "Third", "depends_on": ["mq1"], "owns": ["src/c/**"]},
    {"slug": "mq-can", "track": "core", "summary": "Canceled", "depends_on": [], "owns": []},
    {"slug": "mq-ice", "track": "core", "summary": "Frozen", "depends_on": ["mq3"], "owns": [], "icebox": ["docs/icebox/x.md"], "trigger": "later"}
  ]
}
MJSON
git -C "$map_repo" init -q -b master
git -C "$map_repo" config user.email test@bp3
git -C "$map_repo" config user.name test
git -C "$map_repo" add -A && git -C "$map_repo" commit -qm "init map fixture"

# Prepare map/demo-map worktree + finish mq1 on map/demo-map only (landed_in_map) + start mq2 (active)
map_wt="$work/wt-map-demo"
git -C "$map_repo" worktree add -q -b map/demo-map "$map_wt"
echo map > "$map_wt/work.txt"
git -C "$map_wt" add work.txt && git -C "$map_wt" commit -qm "mq1 work"
m_sha="$(git -C "$map_wt" rev-parse HEAD)"
(cd "$map_repo" && BP3_ROOT="$map_repo" BP3_Q_BIN="$map_repo/_build/default/src/quest/main.exe" ./bin/bp3 q c mq1 >/dev/null)
(cd "$map_repo" && BP3_ROOT="$map_repo" BP3_Q_BIN="$map_repo/_build/default/src/quest/main.exe" ./bin/bp3 q mq1 c n1 --kind direct >/dev/null)
(cd "$map_repo" && BP3_ROOT="$map_repo" BP3_Q_BIN="$map_repo/_build/default/src/quest/main.exe" ./bin/bp3 q mq1 n n1 e handoff --commit "$m_sha" --reason "ok" >/dev/null)
(cd "$map_repo" && BP3_ROOT="$map_repo" BP3_Q_BIN="$map_repo/_build/default/src/quest/main.exe" ./bin/bp3 q c mq2 >/dev/null)
(cd "$map_repo" && BP3_ROOT="$map_repo" BP3_Q_BIN="$map_repo/_build/default/src/quest/main.exe" ./bin/bp3 q mq2 c n1 >/dev/null)

map_common="$(cd "$map_repo" && cd "$(git rev-parse --git-common-dir)" && pwd -P)"
mkdir -p "$map_common/bp3/session-to-statusline"
for msid in ms1 ms2 ms3 ms4 ms5; do
  printf '{"session_id":"%s","target_kind":"map","quest":null,"map":"demo-map","mode":"map","desk":null,"red_ink_path":null,"updated_ts":1796100000}\n' "$msid" > "$map_common/bp3/session-to-statusline/${msid}.json"
done

# 5-way concurrent cold map cache -> bp3 called exactly once (map r demo-map --fast), 0 stderr!
: > "$map_bp3_log"
mpar_dir="$work/mpar-out"
mkdir -p "$mpar_dir"
mpar_pids=()
for msid in ms1 ms2 ms3 ms4 ms5; do
  pay_m="$(printf '{"session_id":"%s","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":25.0}}' "$msid" "$map_repo")"
  (printf '%s' "$pay_m" | NO_COLOR=1 BP3_STATUSLINE_CACHE_TTL=30 BP3_ROOT="$map_repo" BP3_Q_BIN="$map_repo/_build/default/src/quest/main.exe" "$script" > "$mpar_dir/${msid}.out" 2> "$mpar_dir/${msid}.err") &
  mpar_pids+=("$!")
done
for pid in "${mpar_pids[@]}"; do wait "$pid"; done
for msid in ms1 ms2 ms3 ms4 ms5; do
  out_m="$(cat "$mpar_dir/${msid}.out")"
  err_m="$(cat "$mpar_dir/${msid}.err")"
  assert_contains "$out_m" "bp3(map-repo): map:demo-map [███░░░░░] 1/3 (33%) | W1: 1 active, 1 in-map | ctx 250k/1.0M (25%)" "concurrent map $msid output"
  [ -z "$err_m" ] || fail "concurrent map $msid leaked stderr: $err_m"
done
mpar_bp3="$(count_lines "$map_bp3_log" '^map r demo-map --fast$')"
mpar_bp3_all="$(count_lines "$map_bp3_log" '.')"
[ "$mpar_bp3" -eq 1 ] && [ "$mpar_bp3_all" -eq 1 ] || fail "5 concurrent cold map processes expected 1 'map r demo-map --fast', got fast=$mpar_bp3 all=$mpar_bp3_all"
checks=$((checks + 6))

# Unbound session in map/<slug> worktree falls back to map mode
pay_mwt="$(printf '{"session_id":"sess-map-wt-unbound","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":25.0}}' "$map_wt")"
out_mwt="$(printf '%s' "$pay_mwt" | NO_COLOR=1 BP3_ROOT="$map_wt" BP3_Q_BIN="$map_repo/_build/default/src/quest/main.exe" "$script")"
assert_contains "$out_mwt" "bp3(map-repo): map:demo-map [███░░░░░] 1/3 (33%) | W1: 1 active, 1 in-map" "map/<slug> worktree fallback"

# Blocking mq2 invalidates cache immediately (0ms via loose-ref stamp) under 60s TTL -> shows blocked
(cd "$map_repo" && BP3_ROOT="$map_repo" BP3_Q_BIN="$map_repo/_build/default/src/quest/main.exe" ./bin/bp3 q mq2 n n1 e block --reason "wait" >/dev/null)
pay_ms1="$(printf '{"session_id":"ms1","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":25.0}}' "$map_repo")"
out_mblk="$(printf '%s' "$pay_ms1" | NO_COLOR=1 BP3_STATUSLINE_CACHE_TTL=60 BP3_ROOT="$map_repo" BP3_Q_BIN="$map_repo/_build/default/src/quest/main.exe" "$script")"
assert_contains "$out_mblk" "bp3(map-repo): map:demo-map [███░░░░░] 1/3 (33%) | W1: 1 blocked, 1 in-map" "blocked map quest instant invalidation"

# Flipping map.json status active -> landed invalidates cache immediately (same byte length!) -> bp3(map-repo): idle
sed 's/"status": "active"/"status": "landed"/' "$map_repo/docs/maps/demo-map/map.json" > "$map_repo/docs/maps/demo-map/map.json.tmp"
mv "$map_repo/docs/maps/demo-map/map.json.tmp" "$map_repo/docs/maps/demo-map/map.json"
out_mland="$(printf '%s' "$pay_ms1" | NO_COLOR=1 BP3_STATUSLINE_CACHE_TTL=60 BP3_ROOT="$map_repo" BP3_Q_BIN="$map_repo/_build/default/src/quest/main.exe" "$script")"
assert_contains "$out_mland" "bp3(map-repo): idle" "landed map drops session to idle immediately"
git -C "$map_repo" checkout -- docs/maps/demo-map/map.json
git -C "$map_repo" worktree remove --force "$map_wt"

# 15f. Map-only repo (docs/maps/ without docs/quests/) + older bp3 binary refusing --fast on bp3 map r
map_only="$work/map-only"
mkdir -p "$map_only/docs/maps/solo" "$map_only/plans" "$map_only/bin"
cp "$repo/plans/default.yaml" "$map_only/plans/default.yaml"
cat > "$map_only/bin/bp3" <<OLEG
#!/usr/bin/env bash
for arg in "\$@"; do
  if [ "\$arg" = "--fast" ]; then
    printf '{"ok":false,"error":{"code":"E_USAGE","facts":{"detail":"unknown flag: --fast"},"guidance":"Fix the call"}}\n'
    exit 2
  fi
done
exec "$repo/_build/default/src/quest/main.exe" "\$@"
OLEG
chmod +x "$map_only/bin/bp3"
cat > "$map_only/docs/maps/solo/map.json" <<'SJSON'
{
  "version": 1,
  "id": "solo",
  "title": "Solo Map",
  "tldr": "Map-only repo test.",
  "context": "No docs/quests dir.",
  "status": "active",
  "tracks": [{"id": "core", "title": "Core"}],
  "quests": [
    {"slug": "sq1", "track": "core", "summary": "First", "depends_on": [], "owns": ["src/**"]}
  ]
}
SJSON
git -C "$map_only" init -q -b master
git -C "$map_only" config user.email test@bp3
git -C "$map_only" config user.name test
git -C "$map_only" add -A && git -C "$map_only" commit -qm "init map-only"
mo_common="$(cd "$map_only" && cd "$(git rev-parse --git-common-dir)" && pwd -P)"
mkdir -p "$mo_common/bp3/session-to-statusline"
printf '{"session_id":"mo-S","target_kind":"map","quest":null,"map":"solo","mode":"map","desk":null,"red_ink_path":null,"updated_ts":1796100000}\n' > "$mo_common/bp3/session-to-statusline/mo-S.json"
pay_mo="$(printf '{"session_id":"mo-S","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":10.0}}' "$map_only")"
out_mo="$(printf '%s' "$pay_mo" | NO_COLOR=1 "$script")"
assert_contains "$out_mo" "bp3(map-only): map:solo [░░░░░░░░] 0/1 (0%) | W1: 1 ready | ctx 100k/1.0M (10%)" "map-only repo + older bp3 map --fast fallback"

# 15g. Map with shared_context.metadata carrying nested "status": "active" BEFORE root "status":
# in-place active -> landed root flip (same byte length) still busts map_ref_stamp immediately!
cat > "$map_only/docs/maps/solo/map.json" <<'SCJSON'
{
  "version": 1,
  "id": "solo",
  "title": "Solo Map",
  "tldr": "Map with shared_context before root status.",
  "context": "Verifies root status matching ignores nested metadata status.",
  "shared_context": {
    "prose": "Shared invariants.",
    "diagrams": [
      {"title": "Stack", "format": "ascii", "lines": ["A -> B"]}
    ],
    "metadata": {
      "nested_items": [
        {
          "name": "keep-active",
          "status": "active"
        }
      ]
    }
  },
  "status": "active",
  "tracks": [{"id": "core", "title": "Core"}],
  "quests": [
    {"slug": "sq1", "track": "core", "summary": "First", "depends_on": [], "owns": ["src/**"]}
  ]
}
SCJSON
out_sc_active="$(printf '%s' "$pay_mo" | NO_COLOR=1 BP3_STATUSLINE_CACHE_TTL=60 "$script")"
assert_contains "$out_sc_active" "bp3(map-only): map:solo [░░░░░░░░] 0/1 (0%) | W1: 1 ready" "shared_context map active renders"
sed 's/^  "status": "active",/  "status": "landed",/' "$map_only/docs/maps/solo/map.json" > "$map_only/docs/maps/solo/map.json.tmp"
mv "$map_only/docs/maps/solo/map.json.tmp" "$map_only/docs/maps/solo/map.json"
out_sc_landed="$(printf '%s' "$pay_mo" | NO_COLOR=1 BP3_STATUSLINE_CACHE_TTL=60 "$script")"
assert_contains "$out_sc_landed" "bp3(map-only): idle" "shared_context nested status does not mask root active->landed flip"

# 16. Horizontal width awareness (narrow tiled Ghostty/AeroSpace panes never clip mid-bar)
assert_max_cols() {
  local line="$1" limit="$2" label="$3"
  checks=$((checks + 1))
  [ "${#line}" -le "$limit" ] || fail "$label: len=${#line} > max=$limit ('$line')"
}

long_q="2026-12-02-jsonify-md-files-and-dry-with-pipelines"
mkdir -p "$proj/docs/quests/$long_q"
(cd "$proj" && ./bin/bp3 q c "$long_q" >/dev/null)
write_quest_json "$proj/docs/quests/$long_q/quest.json" "$long_q" "proposed"
git -C "$proj" add -A && git -C "$proj" commit -qm "add long-slug quest fixture"
echo long >> "$proj/work.txt"
git -C "$proj" add work.txt && git -C "$proj" commit -qm "long-slug work"
sha_l="$(git -C "$proj" rev-parse HEAD)"

(cd "$proj" && ./bin/bp3 q "$long_q" c node-schema-1-quest-json-and-icebox-core >/dev/null)
(cd "$proj" && ./bin/bp3 q "$long_q" c node-chapters-1-chapter-pipeline-brief-check >/dev/null)
(cd "$proj" && ./bin/bp3 q "$long_q" n node-schema-1-quest-json-and-icebox-core e handoff --commit "$sha_l" --reason "ok" >/dev/null)
(cd "$proj" && fixture_grade fixture_q "$long_q" n node-schema-1-quest-json-and-icebox-core e grade --verdict ship --reason "ok" | jq -e '.fin=="node_fin" and .released and .consumed' >/dev/null)
(cd "$proj" && ./bin/bp3 q "$long_q" n node-chapters-1-chapter-pipeline-brief-check e handoff --commit "$sha_l" --reason "wip" >/dev/null)

printf '{"session_id":"sess-W","target_kind":"quest","quest":"%s","map":null,"mode":"induct","desk":null,"red_ink_path":null,"updated_ts":1796200000}\n' "$long_q" > "$sess_dir/sess-W.json"
pay_w="$(printf '{"session_id":"sess-W","cwd":"%s","context_window":{"context_window_size":1048576,"used_percentage":25.0}}' "$proj")"

# 16a. Wide (200 cols): full untruncated format
out_w200="$(printf '%s' "$pay_w" | NO_COLOR=1 BP3_STATUSLINE_WIDTH=200 "$script")"
assert_contains "$out_w200" "bp3(repo): ${long_q} [████░░░░] 1/2 (50%)" "width=200 keeps full slug + bar + pct"
assert_contains "$out_w200" "chapters-1-chapter-pipeline-brief-check (handed_off c1)" "width=200 keeps full node"
assert_max_cols "$out_w200" 200 "width=200 fits"

# 16b. Narrow 58 cols (3 tiled Ghostty panes): drops progress bar in favor of numbers (1/2) so slug + node + ctx stay readable
out_w58="$(printf '%s' "$pay_w" | NO_COLOR=1 BP3_STATUSLINE_WIDTH=58 "$script")"
assert_max_cols "$out_w58" 58 "width=58 fits"
assert_contains "$out_w58" "1/2" "width=58 keeps numeric progress"
assert_contains "$out_w58" "(ho c1)" "width=58 keeps node state+cycle"
assert_contains "$out_w58" "ctx 25%" "width=58 keeps compact ctx"
assert_contains "$out_w58" "…" "width=58 truncates long slug with ellipsis"
case "$out_w58" in
  *'['*|*']'*) fail "width=58 should drop ASCII bar in favor of numbers: $out_w58" ;;
esac
checks=$((checks + 1))

# 16c. Very narrow 42 cols: drops node + bar, keeps truncated slug + 1/2 + ctx 25%
out_w42="$(printf '%s' "$pay_w" | NO_COLOR=1 BP3_STATUSLINE_WIDTH=42 "$script")"
assert_max_cols "$out_w42" 42 "width=42 fits"
assert_contains "$out_w42" "1/2" "width=42 keeps numeric progress"
assert_contains "$out_w42" "ctx 25%" "width=42 keeps compact ctx"

# 16d. Ultra-narrow 28 cols: keeps slug… + 1/2 + ctx 25%
out_w28="$(printf '%s' "$pay_w" | NO_COLOR=1 BP3_STATUSLINE_WIDTH=28 "$script")"
assert_max_cols "$out_w28" 28 "width=28 fits"
assert_contains "$out_w28" "1/2" "width=28 keeps numeric progress"

# 16e. JSON terminal_width auto-detection (with 2-col frame safety margin when BP3_STATUSLINE_WIDTH unset)
pay_jw="$(printf '{"session_id":"sess-W","terminal_width":60,"cwd":"%s","context_window":{"context_window_size":1048576,"used_percentage":25.0}}' "$proj")"
out_jw="$(printf '%s' "$pay_jw" | env -u BP3_STATUSLINE_WIDTH NO_COLOR=1 "$script")"
assert_max_cols "$out_jw" 58 "json terminal_width=60 reserves 2-col frame margin"
assert_contains "$out_jw" "1/2" "json terminal_width keeps numeric progress"

# 16f. Narrow red-ink mode keeps [red-ink] + ctx visible
touch "$proj/docs/quests/$long_q/quest.red-ink.json"
printf '{"session_id":"sess-WRI","target_kind":"quest","quest":"%s","map":null,"mode":"red-ink","desk":null,"red_ink_path":"docs/quests/%s/quest.red-ink.json","updated_ts":1796200000}\n' "$long_q" "$long_q" > "$sess_dir/sess-WRI.json"
pay_wri="$(printf '{"session_id":"sess-WRI","cwd":"%s","context_window":{"context_window_size":1048576,"used_percentage":25.0}}' "$proj")"
out_wri="$(printf '%s' "$pay_wri" | NO_COLOR=1 BP3_STATUSLINE_WIDTH=45 "$script")"
assert_max_cols "$out_wri" 45 "red-ink width=45 fits"
assert_contains "$out_wri" "[red-ink]" "red-ink width=45 keeps badge"
assert_contains "$out_wri" "ctx 25%" "red-ink width=45 keeps compact ctx"
rm -f "$proj/docs/quests/$long_q/quest.red-ink.json"

# 16g. Narrow map mode drops bar -> numbers (0/1) so map:<slug…> + detail/ctx stay readable
long_m="2026-12-02-multi-track-long-roadmap-feature-chain"
mkdir -p "$map_only/docs/maps/$long_m"
cat > "$map_only/docs/maps/$long_m/map.json" <<MJSON
{"version":1,"id":"$long_m","title":"Long Map","tldr":"t","context":"c","status":"active","tracks":[{"id":"core","title":"Core"}],"quests":[{"slug":"sq1","track":"core","summary":"First","depends_on":[],"owns":["src/**"]}]}
MJSON
printf '{"session_id":"mo-WL","target_kind":"map","quest":null,"map":"%s","mode":"map","desk":null,"red_ink_path":null,"updated_ts":1796200000}\n' "$long_m" > "$mo_common/bp3/session-to-statusline/mo-WL.json"
pay_mwl="$(printf '{"session_id":"mo-WL","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":10.0}}' "$map_only")"
out_mwl="$(printf '%s' "$pay_mwl" | NO_COLOR=1 BP3_STATUSLINE_WIDTH=58 "$script")"
assert_max_cols "$out_mwl" 58 "map width=58 fits"
assert_contains "$out_mwl" "bp3(map-only): map:" "map width=58 keeps map prefix"
assert_contains "$out_mwl" "0/1" "map width=58 keeps numeric progress"
assert_contains "$out_mwl" "W1: 1 ready" "map width=58 keeps detail after dropping bar"
assert_contains "$out_mwl" "ctx 10%" "map width=58 keeps compact ctx"

# 16h. Narrow idle mode compacts ctx
pay_idw="$(printf '{"session_id":"sess-idle-w","cwd":"%s","context_window":{"context_window_size":1048576,"used_percentage":25.0}}' "$proj")"
out_idw="$(printf '%s' "$pay_idw" | NO_COLOR=1 BP3_STATUSLINE_WIDTH=28 "$script")"
assert_max_cols "$out_idw" 28 "idle width=28 fits"
assert_contains "$out_idw" "bp3(repo): idle | ctx 25%" "idle width=28 uses compact ctx"

# 17. status.1: JSON-only quests (<=1 jq cold scan, no hybrid double-counting, bound induct drop-to-idle on status=="landed", draft-desk quest.red-ink.json)
j_repo="$work/json-quests-repo"
mkdir -p "$j_repo/plans" "$j_repo/bin" "$j_repo/_build/default/src/quest"
cp "$repo/plans/default.yaml" "$j_repo/plans/default.yaml"
cp "$repo/_build/default/src/quest/main.exe" "$j_repo/_build/default/src/quest/main.exe"
cp "$repo/bin/bp3" "$j_repo/bin/bp3"
# 10 JSON-only quests (2 active: jq-01, jq-02; 8 proposed) + 1 quest.json active + 1 legacy QUEST.md-only dir (ignored!)
for idx in 01 02 03 04 05 06 07 08 09 10; do
  mkdir -p "$j_repo/docs/quests/jq-$idx"
  jst="proposed"
  [ "$idx" = "01" ] || [ "$idx" = "02" ] && jst="active"
  printf '{"version":1,"quest":"jq-%s","status":"%s","title":"JQ %s","tldr":"t","bump":"minor","chapters":{"nodes":[]}}\n' "$idx" "$jst" "$idx" > "$j_repo/docs/quests/jq-$idx/quest.json"
done
mkdir -p "$j_repo/docs/quests/jq-hyb" "$j_repo/docs/quests/jq-legacy-ignored"
printf '{"version":1,"quest":"jq-hyb","status":"active","title":"Hyb","tldr":"t","bump":"minor","chapters":{"nodes":[]}}\n' > "$j_repo/docs/quests/jq-hyb/quest.json"
printf -- '---\nstatus: active\n---\n# jq-legacy-ignored\n' > "$j_repo/docs/quests/jq-legacy-ignored/QUEST.md"
git -C "$j_repo" init -q -b master
git -C "$j_repo" config user.email test@bp3
git -C "$j_repo" config user.name test
git -C "$j_repo" add -A && git -C "$j_repo" commit -qm "init json quests"
echo "work" > "$j_repo/work.txt"
git -C "$j_repo" add work.txt && git -C "$j_repo" commit -qm "feat: jq-01 work"
j_sha="$(git -C "$j_repo" rev-parse HEAD)"
(cd "$j_repo" && BP3_ROOT="$j_repo" BP3_Q_BIN="$j_repo/_build/default/src/quest/main.exe" ./bin/bp3 q c jq-01 >/dev/null)
(cd "$j_repo" && BP3_ROOT="$j_repo" BP3_Q_BIN="$j_repo/_build/default/src/quest/main.exe" ./bin/bp3 q jq-01 c n1 >/dev/null)
(cd "$j_repo" && BP3_ROOT="$j_repo" BP3_Q_BIN="$j_repo/_build/default/src/quest/main.exe" ./bin/bp3 q jq-01 n n1 e handoff --commit "$j_sha" --reason "ok" >/dev/null)
j_common="$(cd "$j_repo" && cd "$(git rev-parse --git-common-dir)" && pwd -P)"
mkdir -p "$j_common/bp3/session-to-statusline"
printf '{"session_id":"jsess-1","target_kind":"quest","quest":"jq-01","map":null,"mode":"induct","desk":null,"red_ink_path":null,"updated_ts":1796100000}\n' > "$j_common/bp3/session-to-statusline/jsess-1.json"

: > "$tool_log"
pay_j1="$(printf '{"session_id":"jsess-1","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":20.0}}' "$j_repo")"
out_j1="$(printf '%s' "$pay_j1" | NO_COLOR=1 BP3_ROOT="$j_repo" BP3_Q_BIN="$j_repo/_build/default/src/quest/main.exe" PATH="$shim_dir:$PATH" "$script")"
assert_contains "$out_j1" "bp3(json-quests-repo): jq-01" "json-only bound quest renders"
assert_contains "$out_j1" "WARN: 3 active quests" "10 json-only (2 active) + 1 hybrid active -> exactly 3 (no double-counting)"
# Count jq invocations on cold scan: 1 stdin + 1 session file + 1 multi-file quest.json scan + 1 rollup = <= 4 total, and specifically <=1 scanning quest.json!
j_scan_jq="$(count_lines "$tool_log" '^jq .*quest\.json')"
j_scan_grep="$(count_lines "$tool_log" '^grep ')"
[ "$j_scan_jq" -eq 1 ] || fail "expected exactly 1 jq call scanning quest.json across 11 files, got $j_scan_jq"
[ "$j_scan_grep" -eq 0 ] || fail "expected 0 grep calls when all QUEST.md dirs have quest.json status, got $j_scan_grep"
checks=$((checks + 2))

# Bound induct JSON-only quest drops immediately to bp3(json-quests-repo): idle when quest.json status flips to "landed"
jq '.status = "landed"' "$j_repo/docs/quests/jq-01/quest.json" > "$j_repo/docs/quests/jq-01/quest.json.tmp"
mv "$j_repo/docs/quests/jq-01/quest.json.tmp" "$j_repo/docs/quests/jq-01/quest.json"
out_jland="$(printf '%s' "$pay_j1" | NO_COLOR=1 BP3_STATUSLINE_CACHE_TTL=60 BP3_ROOT="$j_repo" BP3_Q_BIN="$j_repo/_build/default/src/quest/main.exe" "$script")"
assert_contains "$out_jland" "bp3(json-quests-repo): idle" "json-only bound induct quest drops to idle on status==landed"

# store.1: canceling a status-immutable quest via `bp3 q d` (quest.json stays "proposed") drops statusline immediately to bp3(json-quests-repo): idle
(cd "$j_repo" && BP3_ROOT="$j_repo" BP3_Q_BIN="$j_repo/_build/default/src/quest/main.exe" ./bin/bp3 q c jq-03 >/dev/null)
(cd "$j_repo" && BP3_ROOT="$j_repo" BP3_Q_BIN="$j_repo/_build/default/src/quest/main.exe" ./bin/bp3 q jq-03 c n1 >/dev/null)
printf '{"session_id":"jsess-can","target_kind":"quest","quest":"jq-03","map":null,"mode":"induct","desk":null,"red_ink_path":null,"updated_ts":1796100000}\n' > "$j_common/bp3/session-to-statusline/jsess-can.json"
pay_jcan="$(printf '{"session_id":"jsess-can","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":20.0}}' "$j_repo")"
out_jcan_pre="$(printf '%s' "$pay_jcan" | NO_COLOR=1 BP3_STATUSLINE_CACHE_TTL=60 BP3_ROOT="$j_repo" BP3_Q_BIN="$j_repo/_build/default/src/quest/main.exe" "$script")"
assert_contains "$out_jcan_pre" "bp3(json-quests-repo): jq-03 [░░░░░░░░] 0/1 (0%)" "bound quest renders before bp3 q d"
(cd "$j_repo" && BP3_ROOT="$j_repo" BP3_Q_BIN="$j_repo/_build/default/src/quest/main.exe" ./bin/bp3 q d jq-03 --reason "aborted" >/dev/null)
out_jcan_post="$(printf '%s' "$pay_jcan" | NO_COLOR=1 BP3_STATUSLINE_CACHE_TTL=60 BP3_ROOT="$j_repo" BP3_Q_BIN="$j_repo/_build/default/src/quest/main.exe" "$script")"
assert_contains "$out_jcan_post" "bp3(json-quests-repo): idle" "canceled status-immutable quest drops to idle immediately under 60s TTL"

# Draft-desk quest.red-ink.json renders [red-ink]
j_draft="$work/j-draft-wt"
git -C "$j_repo" worktree add -q -b draft/ri-jq-02 "$j_draft"
cp "$j_draft/docs/quests/jq-02/quest.json" "$j_draft/docs/quests/jq-02/quest.red-ink.json"
j_draft_real="$(cd "$j_draft" && pwd -P)"
printf '{"session_id":"jsess-ri","target_kind":"quest","quest":"jq-02","map":null,"mode":"red-ink","desk":"%s","red_ink_path":"docs/quests/jq-02/quest.red-ink.json","updated_ts":1796100000}\n' "$j_draft_real" > "$j_common/bp3/session-to-statusline/jsess-ri.json"
pay_jri="$(printf '{"session_id":"jsess-ri","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":15.0}}' "$j_repo")"
out_jri="$(printf '%s' "$pay_jri" | NO_COLOR=1 BP3_ROOT="$j_repo" BP3_Q_BIN="$j_repo/_build/default/src/quest/main.exe" "$script")"
assert_contains "$out_jri" "bp3(json-quests-repo): jq-02 [red-ink]" "draft-desk quest.red-ink.json renders [red-ink]"
git -C "$j_repo" worktree remove --force "$j_draft"

# 18. Project name from backpack.json#repo wins over directory basename (both main checkout & worktree)
named_repo="$work/different-dir-name"
mkdir -p "$named_repo/docs/quests/demo-wt" "$named_repo/plans" "$named_repo/bin" "$named_repo/_build/default/src/quest"
cp "$repo/plans/default.yaml" "$named_repo/plans/default.yaml"
cp "$repo/_build/default/src/quest/main.exe" "$named_repo/_build/default/src/quest/main.exe"
cp "$repo/bin/bp3" "$named_repo/bin/bp3"
write_quest_json "$named_repo/docs/quests/demo-wt/quest.json" "demo-wt" "proposed"
printf '{"version":1,"repo":"predictor","lifecycle":"alpha"}\n' > "$named_repo/backpack.json"
git -C "$named_repo" init -q -b master
git -C "$named_repo" config user.email test@bp3
git -C "$named_repo" config user.name test
git -C "$named_repo" add -A && git -C "$named_repo" commit -qm "init named repo"
pay_named="$(printf '{"session_id":"sess-named","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":10.0}}' "$named_repo")"
out_named="$(printf '%s' "$pay_named" | NO_COLOR=1 "$script")"
assert_contains "$out_named" "bp3(predictor): idle" "backpack.json#repo overrides directory basename"
named_wt="$work/wt-named"
git -C "$named_repo" worktree add -q -b quest/demo-wt "$named_wt"
pay_named_wt="$(printf '{"session_id":"sess-named-wt","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":10.0}}' "$named_wt")"
out_named_wt="$(printf '%s' "$pay_named_wt" | NO_COLOR=1 "$script")"
assert_contains "$out_named_wt" "bp3(predictor): demo-wt" "backpack.json#repo preserved inside quest worktree"
git -C "$named_repo" worktree remove --force "$named_wt"

echo "agy-statusline tests: ok ($checks assertions)"
