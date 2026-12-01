#!/usr/bin/env bash
# Fixture tests for scripts/agy-statusline.
set -euo pipefail
unset AGY_CONVERSATION_ID CLAUDE_SESSION_ID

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

work="$(mktemp -d "${TMPDIR:-/tmp}/bp3-agy-statusline.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT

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
printf -- '---\nstatus: active\n---\n# demo-q\n' > "$proj/docs/quests/demo-q/QUEST.md"
touch "$proj/src/quest/main.ml"
git -C "$proj" add -A && git -C "$proj" commit -qm init

(cd "$proj" && ./bin/bp3 q c demo-q >/dev/null)
(cd "$proj" && ./bin/bp3 q demo-q c node-1-first >/dev/null)
(cd "$proj" && ./bin/bp3 q demo-q c node-2-second >/dev/null)
sha="$(git -C "$proj" rev-parse HEAD)"
(cd "$proj" && ./bin/bp3 q demo-q n node-1-first e handoff --commit "$sha" --reason "ok" >/dev/null)
(cd "$proj" && ./bin/bp3 q demo-q n node-1-first e grade --verdict ship --reason "ok" >/dev/null)
(cd "$proj" && ./bin/bp3 q demo-q n node-2-second e handoff --commit "$sha" --reason "wip" >/dev/null)

payload="$(printf '{"cwd":"%s","context_window":{"context_window_size":1048576,"used_percentage":25.0,"total_input_tokens":200000,"total_output_tokens":60000}}' "$proj")"
out="$(printf '%s' "$payload" | NO_COLOR=1 "$script")"
assert_contains "$out" "bp3: demo-q" "quest name"
assert_contains "$out" "[████░░░░] 1/2 (50%)" "progress bar and pct"
assert_contains "$out" "2-second (handed_off c1)" "active node and state"
assert_contains "$out" "ctx 262k/1.0M (25%)" "context token usage"

# 3. Red-ink working copy takes precedence over active/landed QUEST.md
touch "$proj/docs/quests/demo-q/QUEST.red-ink.md"
out="$(printf '%s' "$payload" | NO_COLOR=1 "$script")"
assert_contains "$out" "bp3: demo-q [red-ink]" "red-ink mode"
assert_contains "$out" "ctx 262k/1.0M (25%)" "context tokens in red-ink mode"
rm -f "$proj/docs/quests/demo-q/QUEST.red-ink.md"

# 3b. Multiple active quests on one branch emits WARN
mkdir -p "$proj/docs/quests/second-q"
printf -- '---\nstatus: active\n---\n# second-q\n' > "$proj/docs/quests/second-q/QUEST.md"
out="$(printf '%s' "$payload" | NO_COLOR=1 "$script")"
assert_contains "$out" "WARN: 2 active quests" "multi-active warning"
rm -rf "$proj/docs/quests/second-q"

# 4. Idle bp3 repo (no active quest) still prints context tokens and exits 0
printf -- '---\nstatus: landed\n---\n# demo-q\n' > "$proj/docs/quests/demo-q/QUEST.md"
out="$(printf '%s' "$payload" | NO_COLOR=1 "$script")"
assert_contains "$out" "bp3: idle" "idle state"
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
printf -- '---\nstatus: proposed\n---\n# q-alpha\n' > "$proj/docs/quests/q-alpha/QUEST.md"
printf -- '---\nstatus: proposed\n---\n# q-beta\n' > "$proj/docs/quests/q-beta/QUEST.md"
printf -- '---\nstatus: proposed\n---\n# stale-q\n' > "$proj/docs/quests/stale-q/QUEST.md"
git -C "$proj" add -A && git -C "$proj" commit -qm "add parallel quest fixtures"
sha2="$(git -C "$proj" rev-parse HEAD)"

(cd "$proj" && ./bin/bp3 q c q-alpha >/dev/null)
(cd "$proj" && ./bin/bp3 q q-alpha c node-1-first >/dev/null)
(cd "$proj" && ./bin/bp3 q q-alpha c node-2-second >/dev/null)
(cd "$proj" && ./bin/bp3 q q-alpha n node-1-first e handoff --commit "$sha2" --reason "ok" >/dev/null)
(cd "$proj" && ./bin/bp3 q q-alpha n node-1-first e grade --verdict ship --reason "ok" >/dev/null)
(cd "$proj" && ./bin/bp3 q q-alpha n node-2-second e handoff --commit "$sha2" --reason "wip" >/dev/null)

touch "$proj/docs/quests/q-beta/QUEST.red-ink.md"
# Plant an abandoned QUEST.2b-reviewed.md that used to hijack every terminal
touch "$proj/docs/quests/stale-q/QUEST.2b-reviewed.md"

sess_dir="$(cd "$proj" && cd "$(git rev-parse --git-common-dir)" && pwd -P)/bp3/sessions"
mkdir -p "$sess_dir"
printf '{"session_id":"sess-A","quest":"q-alpha","mode":"induct","desk":null,"red_ink_path":null,"updated_ts":1795640000}\n' > "$sess_dir/sess-A.json"
printf '{"session_id":"sess-B","quest":"q-beta","mode":"red-ink","desk":null,"red_ink_path":"docs/quests/q-beta/QUEST.red-ink.md","updated_ts":1795640000}\n' > "$sess_dir/sess-B.json"

# 6a. Parallel sessions sess-A (session_id) and sess-B (conversationId) show distinct quests simultaneously
pay_a="$(printf '{"session_id":"sess-A","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":20.0}}' "$proj")"
out_a="$(printf '%s' "$pay_a" | NO_COLOR=1 "$script")"
assert_contains "$out_a" "bp3: q-alpha [████░░░░] 1/2 (50%)" "sess-A induct progress"
assert_contains "$out_a" "2-second (handed_off c1)" "sess-A active node"
assert_contains "$out_a" "ctx 200k/1.0M (20%)" "sess-A ctx"

pay_b="$(printf '{"conversationId":"sess-B","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":20.0}}' "$proj")"
out_b="$(printf '%s' "$pay_b" | NO_COLOR=1 "$script")"
assert_contains "$out_b" "bp3: q-beta [red-ink]" "sess-B red-ink mode"
assert_contains "$out_b" "ctx 200k/1.0M (20%)" "sess-B ctx"

# 6b. Unbound session sess-C shows bp3: idle even with stale-q/QUEST.2b-reviewed.md on disk
pay_c="$(printf '{"session_id":"sess-C","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":20.0}}' "$proj")"
out_c="$(printf '%s' "$pay_c" | NO_COLOR=1 "$script")"
assert_contains "$out_c" "bp3: idle" "unbound sess-C not hijacked by stale 2b-reviewed"
assert_contains "$out_c" "ctx 200k/1.0M (20%)" "unbound sess-C ctx"

# 6b2. Malformed session_id (../evil) fails safe to bp3: idle (never falls back to global red-ink glob)
pay_bad="$(printf '{"session_id":"../evil","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":20.0}}' "$proj")"
out_bad="$(printf '%s' "$pay_bad" | NO_COLOR=1 "$script")"
assert_contains "$out_bad" "bp3: idle" "invalid session_id fails safe to idle"

# 6c. Deleting q-beta/QUEST.red-ink.md immediately unfreezes sess-B -> bp3: idle
rm -f "$proj/docs/quests/q-beta/QUEST.red-ink.md"
out_b2="$(printf '%s' "$pay_b" | NO_COLOR=1 "$script")"
assert_contains "$out_b2" "bp3: idle" "sess-B drops red-ink when working copy removed"

# 6d. transcript_path fallback extracts session ID when session_id / conversation_id omitted
pay_tx="$(printf '{"transcript_path":"/Users/test/.gemini/antigravity-cli/brain/sess-A/.system_generated/logs/transcript.jsonl","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":20.0}}' "$proj")"
out_tx="$(printf '%s' "$pay_tx" | NO_COLOR=1 "$script")"
assert_contains "$out_tx" "bp3: q-alpha [████░░░░] 1/2 (50%)" "transcript_path fallback resolves sess-A"

# 6e. Promoted/landed bound quest drops session to bp3: idle
printf -- '---\nstatus: landed\n---\n# q-alpha\n' > "$proj/docs/quests/q-alpha/QUEST.md"
out_a_landed="$(printf '%s' "$pay_a" | NO_COLOR=1 "$script")"
assert_contains "$out_a_landed" "bp3: idle" "landed bound quest drops to idle"
printf -- '---\nstatus: proposed\n---\n# q-alpha\n' > "$proj/docs/quests/q-alpha/QUEST.md"

# 6f. Worktree on quest/<slug> branch falls back to quest/<slug> for an unbound session
wt_q="$work/wt-q-alpha"
git -C "$proj" worktree add -q -b quest/q-alpha "$wt_q"
pay_wt="$(printf '{"session_id":"sess-wt-unbound","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":20.0}}' "$wt_q")"
out_wt="$(printf '%s' "$pay_wt" | NO_COLOR=1 "$script")"
assert_contains "$out_wt" "bp3: q-alpha [████░░░░] 1/2 (50%)" "quest/<slug> worktree fallback for unbound session"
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
printf -- '---\nstatus: proposed\n---\n# host-q\n' > "$host/docs/quests/host-q/QUEST.md"
git -C "$host" add -A && git -C "$host" commit -qm init
(cd "$host" && env -u BP3_Q_BIN PATH="$work/bin:$PATH" bp3 q c host-q >/dev/null)
(cd "$host" && env -u BP3_Q_BIN PATH="$work/bin:$PATH" bp3 q host-q c node-1-one >/dev/null)
host_sess="$(cd "$host" && cd "$(git rev-parse --git-common-dir)" && pwd -P)/bp3/sessions"
mkdir -p "$host_sess"
printf '{"session_id":"host-S","quest":"host-q","mode":"induct","desk":null,"red_ink_path":null,"updated_ts":1795640000}\n' > "$host_sess/host-S.json"
pay_host="$(printf '{"conversation_id":"host-S","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":15.0}}' "$host")"
out_host="$(printf '%s' "$pay_host" | NO_COLOR=1 env -u BP3_Q_BIN PATH="$work/bin:$PATH" "$script")"
assert_contains "$out_host" "bp3: host-q [░░░░░░░░] 0/1 (0%)" "host repo session lookup"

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
# Plant 50 historical QUEST.md files to prove O(1) outer grep count
i=1
while [ "$i" -le 50 ]; do
  qslug="$(printf 'hist-%02d' "$i")"
  mkdir -p "$fast_repo/docs/quests/$qslug"
  printf -- '---\nstatus: landed\n---\n# %s\n' "$qslug" > "$fast_repo/docs/quests/$qslug/QUEST.md"
  i=$((i + 1))
done
printf -- '---\nstatus: proposed\n---\n# fast-q\n' > "$fast_repo/docs/quests/fast-q/QUEST.md"
printf -- '---\nstatus: landed\n---\n# old-99\n' > "$fast_repo/docs/quests/old-99/QUEST.md"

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
git -C "$fast_repo" add -A && git -C "$fast_repo" commit -qm "init 50-quest fixture"
fast_sha="$(git -C "$fast_repo" rev-parse HEAD)"

(cd "$fast_repo" && BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" ./bin/bp3 q c fast-q >/dev/null)
(cd "$fast_repo" && BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" ./bin/bp3 q fast-q c node-1-first >/dev/null)
(cd "$fast_repo" && BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" ./bin/bp3 q fast-q c node-2-second >/dev/null)
(cd "$fast_repo" && BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" ./bin/bp3 q fast-q n node-1-first e handoff --commit "$fast_sha" --reason "ok" >/dev/null)
(cd "$fast_repo" && BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" ./bin/bp3 q fast-q n node-1-first e grade --verdict ship --reason "ok" >/dev/null)
(cd "$fast_repo" && BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" ./bin/bp3 q fast-q n node-2-second e handoff --commit "$fast_sha" --reason "wip" >/dev/null)

# Plant an unrelated quest with a 99.0.0 bp3_version stamp (proves --fast skips repo-wide scan)
(cd "$fast_repo" && BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" ./bin/bp3 q c old-99 >/dev/null)
(cd "$fast_repo" && BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" ./bin/bp3 q old-99 c node-o1 >/dev/null)
o1_br="bp3/node/old-99/node-o1"
o1_path="docs/quests/old-99/nodes/node-o1/ledger.jsonl"
o1_tip="$(git -C "$fast_repo" rev-parse "$o1_br")"
o1_led="$(git -C "$fast_repo" show "$o1_br:$o1_path")"
o1_idx="$work/o1.idx"
GIT_INDEX_FILE="$o1_idx" git -C "$fast_repo" read-tree "$o1_tip"
o1_blob="$(printf '%s\n{"ts":"2026-01-01T00:00:00Z","edge":"note","from":"todo","to":"todo","cycle":1,"commit":null,"verdict":null,"reason":"stamp","harness":"t","model":"t","bp3_version":"99.0.0"}\n' "$o1_led" | git -C "$fast_repo" hash-object -w --stdin)"
GIT_INDEX_FILE="$o1_idx" git -C "$fast_repo" update-index --add --cacheinfo "100644,$o1_blob,$o1_path"
o1_tree="$(GIT_INDEX_FILE="$o1_idx" git -C "$fast_repo" write-tree)"
o1_nt="$(git -C "$fast_repo" commit-tree "$o1_tree" -p "$o1_tip" -m "stamp 99.0.0")"
git -C "$fast_repo" update-ref "refs/heads/$o1_br" "$o1_nt" "$o1_tip"
rm -f "$o1_idx"

fast_common="$(cd "$fast_repo" && cd "$(git rev-parse --git-common-dir)" && pwd -P)"
mkdir -p "$fast_common/bp3/sessions"
for psid in sess-fast sess-p1 sess-p2 sess-p3 sess-p4 sess-p5; do
  printf '{"session_id":"%s","quest":"fast-q","mode":"induct","desk":null,"red_ink_path":null,"updated_ts":1796100000}\n' "$psid" > "$fast_common/bp3/sessions/${psid}.json"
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
assert_contains "$out_fast" "bp3: fast-q [████░░░░] 1/2 (50%)" "50-quest cold miss progress"
assert_contains "$out_fast" "2-second (handed_off c1)" "50-quest cold miss active node"
assert_contains "$out_fast" "ctx 250k/1.0M (25%)" "50-quest cold miss ctx"
printf '%s' "$out_fast" | grep -qE '\| [0-9]+[smh]' || fail "50-quest cold miss missing wall time: $out_fast"
checks=$((checks + 1))

c_grep="$(count_lines "$tool_log" '^grep ')"
c_awk="$(count_lines "$tool_log" '^awk ')"
c_date="$(count_lines "$tool_log" '^date ')"
c_jq="$(count_lines "$tool_log" '^jq ')"
c_git_rev="$(count_lines "$tool_log" '^git .*rev-parse')"
c_git_all="$(count_lines "$tool_log" '^git ')"
c_git_diff="$(count_lines "$tool_log" '^git .*diff-tree')"
c_git_show="$(count_lines "$tool_log" '^git .*show ')"
c_bp3="$(count_lines "$bp3_log" '^q r fast-q --fast$')"
c_bp3_all="$(count_lines "$bp3_log" '.')"
[ "$c_grep" -le 1 ] || fail "50-quest cold miss grep count expected <=1, got $c_grep"
[ "$c_awk" -eq 0 ] || fail "50-quest cold miss awk count expected 0, got $c_awk"
[ "$c_date" -eq 0 ] || fail "50-quest cold miss date count expected 0, got $c_date"
[ "$c_jq" -le 3 ] || fail "50-quest cold miss jq count expected <=3, got $c_jq"
[ "$c_git_rev" -le 1 ] || fail "50-quest cold miss outer git rev-parse expected <=1, got $c_git_rev"
[ "$c_git_all" -le 3 ] || fail "50-quest cold miss total git count expected <=3 (1 rev-parse + bp3 for-each-ref + cat-file), got $c_git_all"
[ "$c_git_diff" -eq 0 ] || fail "50-quest cold miss git diff-tree expected 0, got $c_git_diff"
[ "$c_git_show" -eq 0 ] || fail "50-quest cold miss git show expected 0, got $c_git_show"
[ "$c_bp3" -eq 1 ] && [ "$c_bp3_all" -eq 1 ] || fail "50-quest cold miss expected 1 'q r fast-q --fast' call, got fast=$c_bp3 all=$c_bp3_all"
checks=$((checks + 9))

# 8. Shared per-repo cache across 5 distinct agy sessions/processes -> O(1) bp3 & grep work (not per-process!)
rm -f "$fast_common/bp3/cache"/*.tsv
: > "$tool_log"
: > "$bp3_log"
for psid in sess-p1 sess-p2 sess-p3 sess-p4 sess-p5; do
  pay_p="$(printf '{"session_id":"%s","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":30.0}}' "$psid" "$fast_repo")"
  out_p="$(printf '%s' "$pay_p" | NO_COLOR=1 BP3_STATUSLINE_CACHE_TTL=30 BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" PATH="$shim_dir:$PATH" "$script")"
  assert_contains "$out_p" "bp3: fast-q [████░░░░] 1/2 (50%)" "shared cache $psid progress"
  assert_contains "$out_p" "2-second (handed_off c1)" "shared cache $psid node"
done
p_bp3="$(count_lines "$bp3_log" '.')"
p_grep="$(count_lines "$tool_log" '^grep ')"
p_awk="$(count_lines "$tool_log" '^awk ')"
p_date="$(count_lines "$tool_log" '^date ')"
[ "$p_bp3" -eq 1 ] || fail "5 distinct sessions expected 1 shared bp3 call (not per-process), got $p_bp3"
[ "$p_grep" -eq 1 ] || fail "5 distinct sessions expected 1 shared grep call (not per-process), got $p_grep"
[ "$p_awk" -eq 0 ] || fail "5 distinct sessions expected 0 awk calls, got $p_awk"
[ "$p_date" -eq 0 ] || fail "5 distinct sessions expected 0 date calls, got $p_date"
checks=$((checks + 4))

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
  assert_contains "$out_p" "bp3: fast-q [████░░░░] 1/2 (50%)" "parallel cold race $psid progress"
  [ -z "$err_p" ] || fail "parallel cold race $psid leaked stderr: $err_p"
done
par_bp3="$(count_lines "$bp3_log" '.')"
par_grep="$(count_lines "$tool_log" '^grep ')"
[ "$par_bp3" -eq 1 ] || fail "5 concurrent cold processes expected 1 single-flight bp3 call, got $par_bp3"
[ "$par_grep" -eq 1 ] || fail "5 concurrent cold processes expected 1 single-flight grep call, got $par_grep"
checks=$((checks + 7))

# 9. Zero-ms invalidation on bp3 q ref move even under a long TTL (60s)
# Remove the planted 99.0.0 fixture ref first so E_VERSION_AHEAD allows advancing fast-q
git -C "$fast_repo" update-ref -d "refs/heads/$o1_br"
(cd "$fast_repo" && BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" ./bin/bp3 q fast-q n node-2-second e grade --verdict ship --reason "shipped" >/dev/null)
pay_p1="$(printf '{"session_id":"sess-p1","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":30.0}}' "$fast_repo")"
out_after="$(printf '%s' "$pay_p1" | NO_COLOR=1 BP3_STATUSLINE_CACHE_TTL=60 BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" "$script")"
assert_contains "$out_after" "bp3: fast-q [████████] 2/2 (100%)" "instant loose-ref invalidation progress"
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
assert_contains "$out_swr" "bp3: fast-q [████████] 2/2 (100%)" "single-flight peer serves stale-while-revalidate cache"
[ "$(count_lines "$bp3_log" '.')" -eq 0 ] || fail "peer holding lock should avoid duplicate bp3 fork, got $(count_lines "$bp3_log" '.')"
checks=$((checks + 1))

# Stale lock (ts=1, >10s old) with no cache file must be reclaimed cleanly
rm -f "$rcache_file"
printf '1\n' > "$rlock_dir/ts"
: > "$bp3_log"
out_reclaim="$(printf '%s' "$pay_p1" | NO_COLOR=1 BP3_STATUSLINE_CACHE_TTL=5 BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" "$script")"
assert_contains "$out_reclaim" "bp3: fast-q [████████] 2/2 (100%)" "stale lock reclaimed cleanly"
[ ! -d "$rlock_dir" ] || fail "stale lock directory was not released"
checks=$((checks + 1))

# 11. Idle session fast-exit skips grep and bp3 completely
rm -f "$fast_common/bp3/cache"/*.tsv
: > "$tool_log"
: > "$bp3_log"
pay_idle="$(printf '{"session_id":"sess-idle","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":10.0}}' "$fast_repo")"
out_idle="$(printf '%s' "$pay_idle" | NO_COLOR=1 BP3_ROOT="$fast_repo" BP3_Q_BIN="$fast_repo/_build/default/src/quest/main.exe" PATH="$shim_dir:$PATH" "$script")"
assert_contains "$out_idle" "bp3: idle" "idle fast-exit output"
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
printf -- '---\nstatus: active\n---\n# legacy-q\n' > "$legacy_repo/docs/quests/legacy-q/QUEST.md"
git -C "$legacy_repo" add -A && git -C "$legacy_repo" commit -qm "init legacy"
leg_sha="$(git -C "$legacy_repo" rev-parse HEAD)"
(cd "$legacy_repo" && BP3_ROOT="$legacy_repo" ./bin/bp3 q c legacy-q >/dev/null)
(cd "$legacy_repo" && BP3_ROOT="$legacy_repo" ./bin/bp3 q legacy-q c node-1-first >/dev/null)
(cd "$legacy_repo" && BP3_ROOT="$legacy_repo" ./bin/bp3 q legacy-q c node-2-second >/dev/null)
(cd "$legacy_repo" && BP3_ROOT="$legacy_repo" ./bin/bp3 q legacy-q n node-1-first e handoff --commit "$leg_sha" --reason "ok" >/dev/null)
(cd "$legacy_repo" && BP3_ROOT="$legacy_repo" ./bin/bp3 q legacy-q n node-1-first e grade --verdict ship --reason "ok" >/dev/null)
(cd "$legacy_repo" && BP3_ROOT="$legacy_repo" ./bin/bp3 q legacy-q n node-2-second e handoff --commit "$leg_sha" --reason "wip" >/dev/null)
pay_leg="$(printf '{"cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":40.0}}' "$legacy_repo")"
out_leg="$(printf '%s' "$pay_leg" | NO_COLOR=1 "$script")"
assert_contains "$out_leg" "bp3: legacy-q [████░░░░] 1/2 (50%)" "older bp3 --fast fallback progress"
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
printf -- '---\nstatus: proposed\n---\n# sub-q\n' > "$sub_outer/docs/quests/sub-q/QUEST.md"
git -C "$sub_outer" init -q -b master
git -C "$sub_outer" config user.email test@bp3
git -C "$sub_outer" config user.name test
git -C "$sub_outer" add -A && git -C "$sub_outer" commit -qm "init nested subdir fixture"
(cd "$sub_outer" && BP3_ROOT="$sub_outer" BP3_Q_BIN="$sub_outer/_build/default/src/quest/main.exe" ./bin/bp3 q c sub-q >/dev/null)
(cd "$sub_outer" && BP3_ROOT="$sub_outer" BP3_Q_BIN="$sub_outer/_build/default/src/quest/main.exe" ./bin/bp3 q sub-q c node-1-first >/dev/null)
sub_common="$(cd "$sub_outer" && cd "$(git rev-parse --git-common-dir)" && pwd -P)"
mkdir -p "$sub_common/bp3/sessions"
printf '{"session_id":"sess-sub","quest":"sub-q","mode":"induct","desk":null,"red_ink_path":null,"updated_ts":1796100000}\n' > "$sub_common/bp3/sessions/sess-sub.json"
pay_sub="$(printf '{"session_id":"sess-sub","cwd":"%s/sub/deep","context_window":{"context_window_size":1000000,"used_percentage":25.0}}' "$sub_outer")"
out_sub="$(printf '%s' "$pay_sub" | NO_COLOR=1 "$script")"
assert_contains "$out_sub" "bp3: sub-q [░░░░░░░░] 0/1 (0%)" "nested subdir session lookup progress"
assert_contains "$out_sub" "1-first (todo c1)" "nested subdir session lookup node"
[ ! -e "$work/outer/.git" ] || fail "spurious .git directory created at $work/outer/.git"
[ ! -e "$work/outer/mid/.git" ] || fail "spurious .git directory created at $work/outer/mid/.git"
[ -d "$sub_common/bp3/cache" ] || fail "expected cache under real common dir $sub_common/bp3/cache"
checks=$((checks + 3))

echo "agy-statusline tests: ok ($checks assertions)"
