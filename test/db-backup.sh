#!/usr/bin/env bash
# shellcheck disable=SC2016 # Literal jq expressions using $d.
# Fixture tests for `bp3 db backup`, `bp3 db check`, and `bp3 db config` (sqlite-quest-store backup.1).
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-db-backup-tests.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
export BP3_DB="$work/bp3.sqlite"
export BP3_Q_BIN="$repo/_build/default/src/quest/main.exe"
[ -x "$BP3_Q_BIN" ] || { echo "build first: dune build src/quest/main.exe" >&2; exit 1; }

checks=0
assert() { "$@" || { printf 'FAIL: %s\n' "$*" >&2; exit 1; }; checks=$((checks + 1)); }
rejects() {
  local want_rc="$1"; shift
  local rc=0
  "$@" >"$work/out" 2>"$work/err" || rc=$?
  [ "$rc" -eq "$want_rc" ] || { printf 'FAIL: expected rc %s, got %s for %s (out=%s err=%s)\n' "$want_rc" "$rc" "$*" "$(cat "$work/out")" "$(cat "$work/err")" >&2; exit 1; }
  checks=$((checks + 1))
}

# 1. Help never creates the DB file
out=$("$repo/bin/bp3" db -h)
assert test ! -e "$BP3_DB"
assert grep -q 'bp3 db backup' <<< "$out"
assert grep -q 'bp3 db check' <<< "$out"
assert grep -q 'bp3 db config' <<< "$out"

# 2. bp3 db check on fresh DB initializes schema v2, returns integrity=ok, foreign_keys=ok, sandbox_hint (read-only)
fake_home="$work/fake-home"
mkdir -p "$fake_home"
ck=$(HOME="$fake_home" "$repo/bin/bp3" db check)
assert jq -e '.ok == true and .schema_version == 2 and .integrity == "ok" and .foreign_keys == "ok" and (.warnings | length == 0) and (.sandbox_hint.allow_rules | length == 2)' <<< "$ck" >/dev/null
assert test ! -e "$fake_home/.gemini/antigravity-cli/settings.json"

ck_tbl=$("$repo/bin/bp3" db check --format table)
assert grep -q '^field' <<< "$ck_tbl"
assert grep -q 'integrity' <<< "$ck_tbl"

# 3. bp3 db backup fails E_BACKUP_CONFIG (exit 2) when destination unset or --keep < 1
rejects 2 env -u BP3_BACKUP_DIR "$repo/bin/bp3" db backup
assert jq -e '.ok == false and .error.code == "E_BACKUP_CONFIG"' "$work/out" >/dev/null

rejects 2 "$repo/bin/bp3" db backup --to "$work/b0" --keep 0
assert jq -e '.ok == false and .error.code == "E_BACKUP_CONFIG"' "$work/out" >/dev/null

# 4. bp3 db config strict whitelist CRUD + E_USAGE on unknown key or invalid int
cfg_empty=$("$repo/bin/bp3" db config)
assert jq -e '.ok == true and (.entries | length == 0)' <<< "$cfg_empty" >/dev/null

set_dir=$("$repo/bin/bp3" db config set backup_dir "$work/kv-backups")
assert jq -e --arg d "$work/kv-backups" '.ok == true and .key == "backup_dir" and .value == $d' <<< "$set_dir" >/dev/null

set_keep=$("$repo/bin/bp3" db config set backup_keep 3)
assert jq -e '.ok == true and .key == "backup_keep" and .value == "3"' <<< "$set_keep" >/dev/null

get_dir=$("$repo/bin/bp3" db config get backup_dir)
assert jq -e --arg d "$work/kv-backups" '.ok == true and .key == "backup_dir" and .value == $d' <<< "$get_dir" >/dev/null

rejects 2 "$repo/bin/bp3" db config set unknown_key val
assert jq -e '.ok == false and .error.code == "E_USAGE"' "$work/out" >/dev/null

rejects 2 "$repo/bin/bp3" db config set backup_keep 0
assert jq -e '.ok == false and .error.code == "E_USAGE"' "$work/out" >/dev/null

# 5. Precedence: kv_config < BP3_BACKUP_DIR < --to; verify zero -wal/-shm sidecars
bk_kv=$(env -u BP3_BACKUP_DIR "$repo/bin/bp3" db backup)
assert jq -e --arg d "$work/kv-backups" '.ok == true and .integrity == "ok" and .bytes > 0 and (.snapshot | startswith($d)) and (.latest == ($d + "/bp3-latest.sqlite"))' <<< "$bk_kv" >/dev/null
assert test ! -e "$work/kv-backups/bp3-latest.sqlite-wal"
assert test ! -e "$work/kv-backups/bp3-latest.sqlite-shm"

bk_env=$(BP3_BACKUP_DIR="$work/env-backups" "$repo/bin/bp3" db backup)
assert jq -e --arg d "$work/env-backups" '.ok == true and (.snapshot | startswith($d))' <<< "$bk_env" >/dev/null

bk_flag=$(BP3_BACKUP_DIR="$work/env-backups" "$repo/bin/bp3" db backup --to "$work/flag-backups" --keep 2)
assert jq -e --arg d "$work/flag-backups" '.ok == true and (.snapshot | startswith($d))' <<< "$bk_flag" >/dev/null

# 6. Daily snapshot pruning respects --keep N and never touches non-daily files or bp3-latest.sqlite
pdir="$work/prune-backups"
mkdir -p "$pdir"
touch "$pdir/bp3-2025-01-01.sqlite" "$pdir/bp3-2025-01-02.sqlite" "$pdir/bp3-2025-01-03.sqlite" "$pdir/keep-me.txt"
bk_prune=$("$repo/bin/bp3" db backup --to "$pdir" --keep 2)
assert jq -e '.ok == true and (.pruned | length == 2) and (.pruned[0] == "bp3-2025-01-01.sqlite") and (.pruned[1] == "bp3-2025-01-02.sqlite")' <<< "$bk_prune" >/dev/null
assert test ! -e "$pdir/bp3-2025-01-01.sqlite"
assert test ! -e "$pdir/bp3-2025-01-02.sqlite"
assert test -e "$pdir/bp3-2025-01-03.sqlite"
assert test -e "$pdir/bp3-latest.sqlite"
assert test -e "$pdir/keep-me.txt"

# Verify snapshot itself passes bp3 db check
snap_path=$(jq -r .snapshot <<< "$bk_prune")
snap_ck=$(BP3_DB="$snap_path" "$repo/bin/bp3" db check)
assert jq -e '.ok == true and .integrity == "ok" and .schema_version == 2' <<< "$snap_ck" >/dev/null

# 7. Cloud sync warning (W_DB_IN_CLOUD_SYNC) on info and check
cloud_db="$work/CloudStorage/GoogleDrive/bp3.sqlite"
cloud_ck=$(BP3_DB="$cloud_db" "$repo/bin/bp3" db check)
assert jq -e '.ok == true and (.warnings | index("W_DB_IN_CLOUD_SYNC") != null)' <<< "$cloud_ck" >/dev/null
cloud_info=$(BP3_DB="$cloud_db" "$repo/bin/bp3" db info)
assert jq -e '.ok == true and (.warnings | index("W_DB_IN_CLOUD_SYNC") != null)' <<< "$cloud_info" >/dev/null

# 8. E_DB_CORRUPT (exit 1) on damaged DB file
corrupt_db="$work/corrupt.sqlite"
printf 'not-a-sqlite-header-at-all-0123456789' > "$corrupt_db"
rejects 1 env BP3_DB="$corrupt_db" "$repo/bin/bp3" db check
assert jq -e '.ok == false and .error.code == "E_DB_CORRUPT"' "$work/out" >/dev/null

# 9. Unset config key cleanly
unset_res=$("$repo/bin/bp3" db config unset backup_keep)
assert jq -e '.ok == true and .key == "backup_keep" and .value == null and .removed == true' <<< "$unset_res" >/dev/null

printf 'db-backup tests: ok (%s assertions)\n' "$checks"
