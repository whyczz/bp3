#!/usr/bin/env bash
# Thin black-box binary smoke for `bp3 db backup|check|config`.
# Full precedence/pruning/cloud-warning/whitelist/corrupt matrices live in test/unit/test_cli_control.ml.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-db-backup-tests.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
export BP3_DB="$work/bp3.sqlite" BP3_Q_BIN="$repo/_build/default/src/quest/main.exe"
fail() { echo "FAIL: $*" >&2; exit 1; }

"$repo/bin/bp3" db check | jq -e '.ok and .schema_version == 6 and .integrity == "ok" and .foreign_keys == "ok"' >/dev/null || fail "check"
"$repo/bin/bp3" db check --format table | grep -q "integrity" || fail "check table"
"$repo/bin/bp3" db config set backup_dir "$work/bks" | jq -e '.ok and .key == "backup_dir"' >/dev/null || fail "config set"
bk=$(env -u BP3_BACKUP_DIR "$repo/bin/bp3" db backup)
echo "$bk" | jq -e '.ok and .integrity == "ok" and .bytes > 0' >/dev/null || fail "backup"
[ ! -e "$work/bks/bp3-latest.sqlite-wal" ] && [ ! -e "$work/bks/bp3-latest.sqlite-shm" ] || fail "sidecars"
snap=$(jq -r .snapshot <<< "$bk")
BP3_DB="$snap" "$repo/bin/bp3" db check | jq -e '.ok and .integrity == "ok"' >/dev/null || fail "snap check"
printf 'not-sqlite' > "$work/corrupt.sqlite"
rc=0; out=$(BP3_DB="$work/corrupt.sqlite" "$repo/bin/bp3" db check 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "corrupt rc=$rc"
echo "$out" | jq -e '.error.code == "E_DB_CORRUPT"' >/dev/null || fail "corrupt code: $out"
echo "db-backup tests: ok"
