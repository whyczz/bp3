#!/usr/bin/env bash
# E2E fixture suite for `bp3 log` (2026-12-13-bp3-log).
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
cleanup() {
  [ -n "${work:-}" ] && [ -d "$work" ] && find "$work" -delete
}
trap cleanup EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

export BP3_DB="$work/bp3.sqlite"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null
bp3_bin="$root/_build/default/src/quest/main.exe"
[ -x "$bp3_bin" ] || fail "built main.exe not found at $bp3_bin"
mkdir -p "$work/nogit"

bp3() { "$bp3_bin" "$@"; }

# 1. Works outside git repos when BP3_DB is absent, returning W_DB_ABSENT without creating DB
out=$(cd "$work/nogit" && bp3 log --format=json) || fail "absent-db log failed: $out"
echo "$out" | jq -e '.ok == true and .events == [] and .repos == [] and .truncated == false and (.warnings | map(.code) == ["W_DB_ABSENT"])' >/dev/null \
  || fail "absent-db json mismatch: $out"
[ ! -e "$BP3_DB" ] || fail "read-only bp3 log created BP3_DB"

# -h / --help works anywhere and exits 0
out_h=$(cd "$work/nogit" && bp3 log --last 7d --help) || fail "log --help failed"
echo "$out_h" | grep -qF "bp3 log -" || fail "help header missing: $out_h"
echo "$out_h" | grep -qF "Exit codes:" || fail "help exit codes missing: $out_h"

# 2. Usage / validation errors exit 2 with E_USAGE
expect_usage() {
  local label="$1"; shift
  local rc=0
  out=$(cd "$work/nogit" && "$@" 2>&1) || rc=$?
  [ "$rc" -eq 2 ] || fail "$label: expected exit 2, got $rc ($out)"
  echo "$out" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null \
    || fail "$label: expected E_USAGE json, got $out"
}

expect_usage "duplicate --last" bp3 log --last 7d --last 3d
expect_usage "duplicate --format" bp3 log --format json --format table
expect_usage "duplicate --mine" bp3 log --mine --mine
expect_usage "last + from" bp3 log --last 7d --from 2026-12-12
expect_usage "to without from" bp3 log --to 2026-12-12
expect_usage "from > to" bp3 log --from 2026-12-14 --to 2026-12-12
expect_usage "csv --kind" bp3 log --kind release,commit
expect_usage "milestones + kind" bp3 log --milestones --kind release
expect_usage "limit 0" bp3 log --limit=0
expect_usage "bad branches" bp3 log --branches bogus
expect_usage "stray positional" bp3 log stray-arg
expect_usage "bad BP3_LOG_GIT_TIMEOUT_S" env BP3_LOG_GIT_TIMEOUT_S=bogus "$bp3_bin" log
expect_usage "out-of-range BP3_LOG_GIT_TIMEOUT_S" env BP3_LOG_GIT_TIMEOUT_S=99 "$bp3_bin" log

# 3. Build fixture repos: alpha (master + quest/wip + tags + scoped quest), noid (unset git config), missing
alpha="$work/repos/alpha"
noid="$work/repos/noid"
missing="$work/repos/missing"
mkdir -p "$alpha" "$noid" "$missing"

git -C "$alpha" init -q -b master
git -C "$alpha" config user.name "Alice"
git -C "$alpha" config user.email "alice@example.com"
mkdir -p "$alpha/docs/quests/2026-12-12-alpha-q"
printf '%s\n' '{"version":1,"quest":"2026-12-12-alpha-q","title":"Alpha Feed","status":"proposed"}' \
  > "$alpha/docs/quests/2026-12-12-alpha-q/quest.json"
git -C "$alpha" add .
GIT_AUTHOR_DATE="2026-12-12T12:00:00Z" GIT_COMMITTER_DATE="2026-12-20T12:00:00Z" \
  git -C "$alpha" commit -qm "docs(quest): scope alpha feed"
git -C "$alpha" tag -a --cleanup=verbatim v0.1.0 -m "# v0.1.0 — Alpha Feed" \
  >/dev/null 2>&1 || true
GIT_COMMITTER_DATE="2026-12-12T15:00:00Z" \
  git -C "$alpha" tag -f -a --cleanup=verbatim v0.1.0 -m "# v0.1.0 — Alpha Feed" >/dev/null
GIT_COMMITTER_DATE="2026-12-12T16:00:00Z" \
  git -C "$alpha" tag -a v0.1.1 -m "Standalone fix" >/dev/null

git -C "$alpha" checkout -qb quest/wip
echo "wip" > "$alpha/wip.txt"
git -C "$alpha" add wip.txt
GIT_AUTHOR_NAME="Bob" GIT_AUTHOR_EMAIL="bob@example.com" \
  GIT_AUTHOR_DATE="2026-12-12T17:00:00Z" GIT_COMMITTER_DATE="2026-12-12T17:00:00Z" \
  git -C "$alpha" commit -qm "feat: wip branch work"
git -C "$alpha" checkout -q master

git -C "$noid" init -q -b master
echo "x" > "$noid/x.txt"
git -C "$noid" add x.txt
GIT_AUTHOR_NAME="Anon" GIT_AUTHOR_EMAIL="anon@example.com" \
  GIT_COMMITTER_NAME="Anon" GIT_COMMITTER_EMAIL="anon@example.com" \
  GIT_AUTHOR_DATE="2026-12-12T14:00:00Z" GIT_COMMITTER_DATE="2026-12-12T14:00:00Z" \
  git -C "$noid" commit -qm "feat: anon commit"

git -C "$missing" init -q -b master
bp3 repo add "$alpha" --name alpha >/dev/null || fail "repo add alpha"
bp3 repo add "$noid" --name noid >/dev/null || fail "repo add noid"
bp3 repo add "$missing" --name missing >/dev/null || fail "repo add missing"
find "$missing" -delete

# Seed linked quest in SQLite so v0.1.0 links via quests.release_tag
sqlite3 "$BP3_DB" "
  INSERT INTO quests (repo_id, slug, map_slug, goal_type, status, depends_on_json, started_at, landed_at, release_tag, created_at)
  SELECT repo_id, '2026-12-12-alpha-q', NULL, 'default', 'landed', '[]', '2026-12-12T13:00:00Z', '2026-12-12T15:00:00Z', 'v0.1.0', '2026-12-12T13:00:00Z'
  FROM repos WHERE name = 'alpha';
"

# 4. Unknown --repo -> E_NOT_FOUND exit 2
rc=0
out=$(cd "$work/nogit" && bp3 log --repo ghost 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "unknown repo: expected exit 2, got $rc"
echo "$out" | jq -e '.ok == false and .error.code == "E_NOT_FOUND"' >/dev/null \
  || fail "unknown repo json: $out"

# 5. Full RFC3339 offset window (EST 06:00 -> 11:00Z) across all repos
out=$(cd "$work/nogit" && bp3 log --from=2026-12-12T06:00:00-05:00 --to=2026-12-13T06:00:00-05:00 --format=json) \
  || fail "offset window failed: $out"
echo "$out" | jq -e '
  .ok == true
  and .window.from == "2026-12-12T11:00:00Z"
  and .window.to == "2026-12-13T11:00:00Z"
  and (.warnings | map(.code) | index("W_REPO_UNAVAILABLE") != null)
  and (.events | map(select(.kind == "release" and .ref == "v0.1.0")) | .[0].meta.quest == "2026-12-12-alpha-q")
  and (.events | map(select(.kind == "release" and .ref == "v0.1.0")) | .[0].title == "Alpha Feed")
  and (.events | map(select(.kind == "release" and .ref == "v0.1.1")) | .[0].meta.quest == null)
  and (.events | map(select(.kind == "commit" and .title == "feat: wip branch work")) | length == 1)
  and (.events | map(select(.kind == "commit" and .title == "docs(quest): scope alpha feed")) | length == 1)
' >/dev/null || fail "offset window assertions failed: $out"

# 6. --branches default excludes quest/wip commit
out=$(cd "$work/nogit" && bp3 log --repo alpha --from 2026-12-12 --to 2026-12-12 --kind commit --branches default) \
  || fail "branches default failed: $out"
echo "$out" | jq -e '(.events | length == 1) and (.events[0].title == "docs(quest): scope alpha feed")' >/dev/null \
  || fail "branches default mismatch: $out"

# 7. --milestones excludes commits; repeatable --kind filters strictly
out=$(cd "$work/nogit" && bp3 log --repo alpha --from 2026-12-12 --to 2026-12-12 --milestones) \
  || fail "milestones failed: $out"
echo "$out" | jq -e '(.events | map(select(.kind == "commit")) | length == 0) and (.events | length >= 4)' >/dev/null \
  || fail "milestones mismatch: $out"

out=$(cd "$work/nogit" && bp3 log --repo alpha --from 2026-12-12 --to 2026-12-12 --kind release --kind quest) \
  || fail "repeatable kind failed: $out"
echo "$out" | jq -e '(.events | all(.kind == "release" or .kind == "quest"))' >/dev/null \
  || fail "repeatable kind mismatch: $out"

# 8. --mine fail-closed on noid (W_IDENTITY_UNSET + 0 commits) vs --author bob@example.com on alpha
out=$(cd "$work/nogit" && bp3 log --repo noid --from 2026-12-12 --to 2026-12-12 --kind commit --mine) \
  || fail "mine noid failed: $out"
echo "$out" | jq -e '(.events | length == 0) and (.warnings | map(.code) == ["W_IDENTITY_UNSET"])' >/dev/null \
  || fail "mine fail-closed mismatch: $out"

out=$(cd "$work/nogit" && bp3 log --repo alpha --from 2026-12-12 --to 2026-12-12 --kind commit --author bob@example.com) \
  || fail "author filter failed: $out"
echo "$out" | jq -e '(.events | length == 1) and (.events[0].title == "feat: wip branch work")' >/dev/null \
  || fail "author filter mismatch: $out"

# 9. --limit sets truncated=true and keeps newest N in ascending order
out=$(cd "$work/nogit" && bp3 log --repo alpha --from 2026-12-12 --to 2026-12-12 --limit 2) \
  || fail "limit failed: $out"
echo "$out" | jq -e '.truncated == true and (.events | length == 2) and (.events[0].ts_s <= .events[1].ts_s)' >/dev/null \
  || fail "limit mismatch: $out"

# 10. --format table renders header, rows, and warnings cleanly
tbl=$(cd "$work/nogit" && bp3 log --from 2026-12-12 --to 2026-12-12 --format table) \
  || fail "table format failed: $tbl"
echo "$tbl" | grep -qF "TS" || fail "table header missing: $tbl"
echo "$tbl" | grep -qF "W_REPO_UNAVAILABLE" || fail "table warning missing: $tbl"

echo "log tests: ok"
