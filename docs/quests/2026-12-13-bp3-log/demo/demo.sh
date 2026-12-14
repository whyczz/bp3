#!/usr/bin/env bash
# Runnable sandbox demo for 2026-12-13-bp3-log (bp3 log).
# Uses an isolated mktemp sandbox for BP3_DB and temp git repos; never mutates repo state.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/../../../.." && pwd)"
bp3_bin="$repo_root/bin/bp3"

work="$(mktemp -d "${TMPDIR:-/tmp}/bp3-log-demo.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT

say() { printf '\n==> %s\n' "$*"; }

say "1. Non-repo execution with absent BP3_DB (exits 0, emits W_DB_ABSENT, never creates DB)"
absent_db="$work/absent.sqlite"
out="$(cd "$work" && BP3_DB="$absent_db" "$bp3_bin" log --format=json)"
printf '%s\n' "$out" | jq '{ok, warnings, events_count: (.events | length)}'
[ ! -e "$absent_db" ] || { echo "FAIL: absent BP3_DB was created!" >&2; exit 1; }
printf '%s\n' "$out" | jq -e '.ok == true and .warnings[0].code == "W_DB_ABSENT"' >/dev/null

say "2. Seed isolated scratch BP3_DB + two git repos (alpha healthy, ghost missing)"
db="$work/bp3.sqlite"
alpha="$work/alpha"
noid="$work/noid"
ghost="$work/ghost"
mkdir -p "$alpha" "$noid"

git -C "$alpha" init -q -b master
git -C "$alpha" config user.name "Alice"
git -C "$alpha" config user.email "alice@example.com"
mkdir -p "$alpha/docs/quests/2026-12-12-alpha-feed"
printf '%s\n' '{"version":1,"quest":"2026-12-12-alpha-feed","title":"Alpha Feed","status":"proposed"}' \
  > "$alpha/docs/quests/2026-12-12-alpha-feed/quest.json"
git -C "$alpha" add .
GIT_AUTHOR_DATE="2026-12-12T12:00:00Z" GIT_COMMITTER_DATE="2026-12-12T12:00:00Z" \
  git -C "$alpha" commit -qm "docs(quest): scope alpha feed"
GIT_COMMITTER_DATE="2026-12-12T15:00:00Z" \
  git -C "$alpha" tag -a --cleanup=verbatim v0.1.0 -m "# v0.1.0 — Alpha Feed" >/dev/null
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
  git -C "$noid" commit -qm "feat: noid commit"

BP3_DB="$db" "$bp3_bin" repo add "$alpha" --name alpha >/dev/null
BP3_DB="$db" "$bp3_bin" repo add "$noid" --name noid >/dev/null
mkdir -p "$ghost"
git -C "$ghost" init -q -b master
BP3_DB="$db" "$bp3_bin" repo add "$ghost" --name ghost >/dev/null
rm -rf -- "$ghost"

sqlite3 "$db" "
  INSERT INTO quests (repo_id, slug, map_slug, goal_type, status, depends_on_json, started_at, landed_at, release_tag, created_at)
  SELECT repo_id, '2026-12-12-alpha-feed', NULL, 'default', 'landed', '[]', '2026-12-12T12:05:00Z', '2026-12-12T15:00:00Z', 'v0.1.0', '2026-12-12T12:05:00Z'
  FROM repos WHERE name = 'alpha';
"

say "3. Human table view across all registered repos (with graceful W_REPO_UNAVAILABLE)"
BP3_DB="$db" "$bp3_bin" log --from 2026-12-12 --to 2026-12-12 --format table

say "4. JSON release linking (quest-backed v0.1.0 carries meta.quest & cleaned title)"
rel_json="$(BP3_DB="$db" "$bp3_bin" log --from 2026-12-12 --to 2026-12-12 --repo alpha --kind release --format json)"
printf '%s\n' "$rel_json" | jq '{ok, events}'
printf '%s\n' "$rel_json" | jq -e '.events[0].ref == "v0.1.0" and .events[0].title == "Alpha Feed" and .events[0].meta.quest == "2026-12-12-alpha-feed"' >/dev/null

say "5. Fail-closed --mine on unset git identity (W_IDENTITY_UNSET, 0 commits)"
mine_json="$(GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null BP3_DB="$db" "$bp3_bin" log --from 2026-12-12 --to 2026-12-12 --repo noid --kind commit --mine --format json)"
printf '%s\n' "$mine_json" | jq '{ok, events, warnings}'
printf '%s\n' "$mine_json" | jq -e '(.events | length) == 0 and .warnings[0].code == "W_IDENTITY_UNSET"' >/dev/null

say "6. Refusal paths (duplicate flag -> E_USAGE exit 2; unknown repo -> E_NOT_FOUND exit 2; bad timeout env -> E_USAGE exit 2)"
set +e
dup_out="$(BP3_DB="$db" "$bp3_bin" log --last 7d --last 3d 2>&1)"; dup_rc=$?
nf_out="$(BP3_DB="$db" "$bp3_bin" log --repo does-not-exist 2>&1)"; nf_rc=$?
env_out="$(BP3_DB="$db" BP3_LOG_GIT_TIMEOUT_S=bogus "$bp3_bin" log 2>&1)"; env_rc=$?
set -e
printf 'duplicate --last: rc=%d %s\n' "$dup_rc" "$dup_out"
printf 'unknown --repo:   rc=%d %s\n' "$nf_rc" "$nf_out"
printf 'bad timeout env:  rc=%d %s\n' "$env_rc" "$env_out"
[ "$dup_rc" -eq 2 ] && printf '%s\n' "$dup_out" | jq -e '.error.code == "E_USAGE"' >/dev/null
[ "$nf_rc" -eq 2 ] && printf '%s\n' "$nf_out" | jq -e '.error.code == "E_NOT_FOUND"' >/dev/null
[ "$env_rc" -eq 2 ] && printf '%s\n' "$env_out" | jq -e '.error.code == "E_USAGE"' >/dev/null

say "demo ok!"
