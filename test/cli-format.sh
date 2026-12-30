#!/usr/bin/env bash
# Shared POSIX PTY/pipe/redirect conformance suite for bp3 CLI output convention (#123).
# Verifies TTY->table, pipe->JSON, redirect->JSON, explicit --format json|table|list
# overrides (--format v & --format=v), empty results, error exit-class parity (0/1/2),
# and machine-only / mutating write doors remaining JSON-by-default on TTYs.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

bin="$root/_build/default/src/quest/main.exe"
[ -x "$bin" ] || fail "built main.exe not found at $bin"

export BP3_DB="$work/bp3.sqlite"
export BP3_DESKS_DIR="$work/desks"
export BP3_GLOBAL_HOME="$work/home"
export BP3_HARNESS=muse-code
export BP3_MODEL=test-model
export BP3_TOOL_PROBE_TIMEOUT_S=2
mkdir -p "$work/home" "$work/desks" "$work/empty_db_dir" "$work/bk"

# Build a small fixture repo with a quest, node, desk, map, icebox, ticket, and llm-tool.
repo="$work/fx-repo"
mkdir -p "$repo/plans" "$repo/docs/icebox" "$repo/docs/maps/demo-map" "$repo/docs/quests/demo-q" "$repo/bin"
cp "$root/plans/default.yaml" "$root/plans/direct.yaml" "$repo/plans/"
printf '{"version":1,"repo":"fx-repo","lifecycle":"alpha","domain":"llm-tool","tool":{"bin":"fxtool"},"provides":["demo:cap"],"release":{"target":"master"}}\n' > "$repo/backpack.json"
printf '0.1.0\n' > "$repo/VERSION"
cat > "$repo/docs/quests/demo-q/quest.json" <<'JSON'
{"version":1,"quest":"demo-q","status":"proposed","date":"2026-12-18","title":"Demo Quest","tldr":"Fixture quest for cli-format.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"preflight_research":{"mode":"waived","reason":"fixture"}},"nodes":[{"id":"node-format-1-fixture","node":"format.1","title":"format-fixture","tldr":"Verify standardized CLI output defaults on TTY and pipe.","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":{"cmds":["true"]},"done_when":"d"}}]}}
JSON
cat > "$repo/docs/maps/demo-map/map.json" <<'JSON'
{"version":1,"id":"demo-map","title":"Demo Map","tldr":"Fixture map.","context":"ctx","status":"proposed","tracks":[{"id":"t1","title":"T1"}],"quests":[{"slug":"demo-q","track":"t1","summary":"Demo","owns":["a.txt"]}]}
JSON
cat > "$repo/docs/icebox/ib-demo.json" <<'JSON'
{"version":1,"slug":"ib-demo","date":"2026-12-18","status":"frozen","title":"Demo Icebox","tldr":"t","context":"c","shape":"s","blockers":[],"promotion_trigger":"p"}
JSON
cat > "$repo/bin/fxtool" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in
  health)
    printf '%s\n' '{"ok":true,"status":200,"data":{"status":"ok","version":"0.1.0","binary":"fxtool"}}'
    exit 0 ;;
  schema)
    printf '%s\n' '{"ok":true,"status":200,"data":{"version":"0.1.0","verbs":["health","schema"],"error_codes":["E_USAGE"],"exit_codes":{"2xx":0}}}'
    exit 0 ;;
  *)
    exit 2 ;;
esac
SH
chmod +x "$repo/bin/fxtool"

# Failing llm-tool for exit-code parity check (exit 1 in both JSON and table)
bad_repo="$work/bad-tool"
mkdir -p "$bad_repo/bin"
printf '{"version":1,"repo":"bad-tool","lifecycle":"alpha","domain":"llm-tool","tool":{"bin":"badtool"}}\n' > "$bad_repo/backpack.json"
printf '#!/usr/bin/env bash\necho not-json\nexit 1\n' > "$bad_repo/bin/badtool"
chmod +x "$bad_repo/bin/badtool"

git -C "$repo" init -q -b master
git -C "$repo" config user.email "t@example.com"
git -C "$repo" config user.name "Tester"
git -C "$repo" add -A && git -C "$repo" commit -qm "init fx-repo"

git -C "$bad_repo" init -q -b master
git -C "$bad_repo" config user.email "t@example.com"
git -C "$bad_repo" config user.name "Tester"
git -C "$bad_repo" add -A && git -C "$bad_repo" commit -qm "init bad-tool"

bp() { (cd "$repo" && env -u BP3_ROOT PATH="$repo/bin:$bad_repo/bin:$PATH" "$bin" "$@"); }

# macOS script(1) under run-suites (stdin=/dev/null) prepends literal ^D\b\b and emits \r\n.
bs=$(printf '\010')
run_pty() {
  local raw
  raw=$(cd "$repo" && env -u BP3_ROOT PATH="$repo/bin:$bad_repo/bin:$PATH" script -q /dev/null "$bin" "$@" </dev/null)
  printf '%s' "$raw" | tr -d '\r' | sed "1s/^\^D${bs}${bs}//"
}

assert_json_ok() {
  local label="$1" out="$2"
  printf '%s\n' "$out" | jq -e '.ok == true' >/dev/null || fail "$label expected valid .ok==true JSON, got: $out"
}

assert_not_json_has() {
  local label="$1" out="$2" needle="$3"
  if printf '%s\n' "$out" | jq -e 'type == "object"' >/dev/null 2>&1; then
    fail "$label unexpectedly emitted JSON on TTY: $out"
  fi
  printf '%s\n' "$out" | grep -qF -- "$needle" || fail "$label missing $needle in table output: $out"
}

# Seed DB state
bp repo add "$repo" --name fx-repo >/dev/null
bp repo add "$bad_repo" --name bad-tool >/dev/null
bp q c demo-q --file docs/quests/demo-q/quest.json --prepare-desk >/dev/null
tid=$(bp ticket add --to fx-repo --from fx-repo --title "cli format ticket" | jq -r .ticket.id)
echo work > "$repo/work.txt" && git -C "$repo" add work.txt && git -C "$repo" commit -qm "work for brief"
wsha=$(git -C "$repo" rev-parse HEAD)
bp q demo-q n node-format-1-fixture e handoff --commit "$wsha" --reason "handoff for brief" >/dev/null
bp db config set depth_cap 4 >/dev/null
# Wire fx-repo into isolated BP3_GLOBAL_HOME=$work/home so registry status fx-repo exits 0
bp registry up fx-repo --no-check >/dev/null

# 1. Human-facing read/list/status doors: TTY -> aligned table; pipe & redirect -> single JSON
#    (stdin is /dev/null on TTY, proving stdin is NEVER consulted — only isatty(stdout))
check_tty_table_pipe_json() {
  local needle="$1"; shift
  local label="bp3 $*"
  local pty_out pipe_out redir_out
  pty_out=$(run_pty "$@")
  assert_not_json_has "TTY $label" "$pty_out" "$needle"

  pipe_out=$(bp "$@" | cat)
  assert_json_ok "pipe $label" "$pipe_out"

  bp "$@" > "$work/redir.json"
  redir_out=$(cat "$work/redir.json")
  assert_json_ok "redirect $label" "$redir_out"

  # Explicit --format=json overrides TTY auto-table
  local tty_json
  tty_json=$(run_pty "$@" --format=json)
  assert_json_ok "TTY --format=json $label" "$tty_json"

  # Explicit --format=table overrides piped JSON
  local pipe_tbl
  pipe_tbl=$(bp "$@" --format=table | cat)
  assert_not_json_has "pipe --format=table $label" "$pipe_tbl" "$needle"
}

check_tty_table_pipe_json "fx-repo" repo list
check_tty_table_pipe_json "cli format ticket" ticket list
check_tty_table_pipe_json "cli format ticket" ticket read "$tid"
check_tty_table_pipe_json "demo-q" q r
check_tty_table_pipe_json "node-format-1-fixture" q r demo-q
check_tty_table_pipe_json "fx-repo" config
check_tty_table_pipe_json "schema_version" db info
check_tty_table_pipe_json "integrity" db check
check_tty_table_pipe_json "depth_cap" db config
check_tty_table_pipe_json "quest-demo-q" harness desk list
check_tty_table_pipe_json "codebase-spirit" pass list
check_tty_table_pipe_json "demo-map" map list
check_tty_table_pipe_json "demo-map" map r demo-map
check_tty_table_pipe_json "demo-map" map check demo-map
check_tty_table_pipe_json "demo-map" map wave demo-map
check_tty_table_pipe_json "fx-repo" tool list
check_tty_table_pipe_json "fx-repo" registry list
check_tty_table_pipe_json "fx-repo" registry find demo
check_tty_table_pipe_json "fx-repo" registry status fx-repo
check_tty_table_pipe_json "fx-repo" registry history
check_tty_table_pipe_json "RULE" warden demo-q --no-sessions
check_tty_table_pipe_json "demo-q" q check demo-q
check_tty_table_pipe_json "TS" log --last 1d
# Empty registry: both read collections have the same defaults without bindings.
(
  export HOME="$work/home" BP3_DB="$work/empty_db_dir/taste.sqlite"
  check_tty_table_pipe_json "taste" taste list
  check_tty_table_pipe_json "flags" taste status
  [[ -z $(bp taste list --format=list) && -z $(bp taste status --format list) ]] ||
    fail "empty taste collections emitted identifiers"
)

# 2. Whitespace-trimmed --format value works consistently
trim_tbl=$(bp tool list --format " table " | cat)
assert_not_json_has "trimmed --format" "$trim_tbl" "fx-repo"

# 3. --format list strictly on collection-listing doors (one stable ID per line; empty -> 0 bytes)
assert_list_contains() {
  local needle="$1"; shift
  local out
  out=$(bp "$@" --format=list) || fail "bp3 $* --format=list failed: $out"
  printf '%s\n' "$out" | grep -qxF -- "$needle" || fail "bp3 $* --format=list missing $needle: $out"
}

assert_list_contains "demo-q" q r
assert_list_contains "ib-demo" q icebox r
assert_list_contains "quest-demo-q" harness desk list
assert_list_contains "entry:codebase-spirit" pass list
assert_list_contains "fx-repo" repo list
assert_list_contains "$tid" ticket list
assert_list_contains "demo-map" map list
assert_list_contains "fx-repo" tool list
assert_list_contains "fx-repo" registry list
assert_list_contains "fx-repo" registry find demo

# Empty results in --format list emit 0 bytes (empty stdout)
empty_db="$work/empty_db_dir/empty.sqlite"
empty_repo_list=$(BP3_DB="$empty_db" bp repo list --format=list)
[ -z "$empty_repo_list" ] || fail "empty repo list --format=list not empty: $empty_repo_list"
empty_tool_list=$(BP3_DB="$empty_db" bp tool list --format=list)
[ -z "$empty_tool_list" ] || fail "empty tool list --format=list not empty: $empty_tool_list"
empty_reg_list=$(BP3_DB="$empty_db" bp registry list --format=list)
[ -z "$empty_reg_list" ] || fail "empty registry list --format=list not empty: $empty_reg_list"
empty_reg_find=$(BP3_DB="$empty_db" bp registry find nonexistentcap --format=list)
[ -z "$empty_reg_find" ] || fail "empty registry find --format=list not empty: $empty_reg_find"
empty_tk_list=$(BP3_DB="$empty_db" bp ticket list --format=list)
[ -z "$empty_tk_list" ] || fail "empty ticket list --format=list not empty: $empty_tk_list"

# 4. Machine-only & mutating write doors stay single JSON EVEN ON A TTY
for json_tty_cmd in \
  "q hooks" \
  "q demo-q n node-format-1-fixture brief" \
  "pass render quest --stage entry --intent demo" \
  "db config set depth_cap 5" \
  "db config unset depth_cap" \
  "db backup --to $work/bk" \
  "release --commit HEAD --dry-run --no-gh" \
  "registry up fx-repo --dry-run"; do
  # shellcheck disable=SC2086
  tty_out=$(run_pty $json_tty_cmd)
  assert_json_ok "TTY machine/write door ($json_tty_cmd)" "$tty_out"
done

# 5. Domain-specific formats stay intact (diagram ascii, scratchpad json, tool teach md)
diag_pty=$(run_pty q demo-q diagram)
printf '%s\n' "$diag_pty" | grep -qF "quest demo-q diagram" || fail "q diagram TTY default not ascii: $diag_pty"
mdiag_pty=$(run_pty map diagram demo-map)
printf '%s\n' "$mdiag_pty" | grep -qF "map demo-map diagram" || fail "map diagram TTY default not ascii: $mdiag_pty"
teach_pty=$(run_pty tool teach fx-repo)
printf '%s\n' "$teach_pty" | grep -qF "fxtool" || fail "tool teach TTY default not md: $teach_pty"
sp_pty=$(run_pty q demo-q scratchpad read)
assert_json_ok "scratchpad read TTY default" "$sp_pty"

# 6. Pre-side-effect E_USAGE (exit 2) on bogus, missing, duplicate, or disallowed --format list
expect_usage() {
  local rc=0 out
  out=$(bp "$@" 2>&1) || rc=$?
  [ "$rc" -eq 2 ] || fail "bp3 $* expected exit 2, got $rc: $out"
  printf '%s\n' "$out" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null || fail "bp3 $* expected E_USAGE: $out"
}

expect_usage repo list --format=bogus
expect_usage repo list --format
expect_usage repo list --format=json --format table
expect_usage tool list --format=bogus
expect_usage tool list --format=json --format list
expect_usage tool check fx-repo --format=list
expect_usage tool teach fx-repo --format=table
expect_usage registry list --format=json --format table
expect_usage registry status fx-repo --format=list
expect_usage registry history --format=list
expect_usage registry up fx-repo --dry-run --format=list
expect_usage registry rollback fx-repo --target demo --format=list
expect_usage taste list --format
expect_usage taste status --format=json --format table
expect_usage taste status cap --format=list
expect_usage taste compare cap.topics --format=list
expect_usage taste review cap.topics --format=json
expect_usage log --format=list
expect_usage log --format=json --format table
expect_usage q r demo-q --format=list
expect_usage q demo-q n node-format-1-fixture r --format=list
expect_usage db config set depth_cap 99 --format=list
# Prove pre-side-effect: depth_cap was NOT written to 99!
after_bad=$(bp db config get depth_cap)
printf '%s\n' "$after_bad" | jq -e '.value == null' >/dev/null || fail "side effect ran before E_USAGE: $after_bad"

# 7. Error exit-code parity (exit 1) across JSON and table modes
rc_j=0; out_j=$(bp tool check bad-tool --format=json) || rc_j=$?
rc_t=0; out_t=$(bp tool check bad-tool --format=table) || rc_t=$?
[ "$rc_j" -eq 1 ] || fail "tool check bad-tool json expected rc=1, got $rc_j: $out_j"
[ "$rc_t" -eq 1 ] || fail "tool check bad-tool table expected rc=1, got $rc_t: $out_t"
printf '%s\n' "$out_j" | jq -e '.ok == false' >/dev/null || fail "tool check bad-tool json ok!=false: $out_j"
printf '%s\n' "$out_t" | grep -qF "FAIL" || fail "tool check bad-tool table missing FAIL: $out_t"

rc_rj=0; out_rj=$(bp registry status bad-tool --format=json) || rc_rj=$?
rc_rt=0; out_rt=$(bp registry status bad-tool --format=table) || rc_rt=$?
[ "$rc_rj" -eq 1 ] || fail "registry status bad-tool json expected rc=1, got $rc_rj: $out_rj"
[ "$rc_rt" -eq 1 ] || fail "registry status bad-tool table expected rc=1, got $rc_rt: $out_rt"
printf '%s\n' "$out_rj" | jq -e '.ok == false' >/dev/null || fail "registry status bad-tool json ok!=false: $out_rj"
printf '%s\n' "$out_rt" | grep -qF "DRIFT" || fail "registry status bad-tool table missing DRIFT: $out_rt"

echo "cli-format suite: ok"
