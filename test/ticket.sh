#!/usr/bin/env bash
# Thin black-box real-process smoke for `bp3 ticket`: 10-way concurrent claim race
# under SQLite BEGIN IMMEDIATE, real `bp3 init` auto-register + clean git status,
# cross-process persistence, and real ~/.local/share/bp3/bp3.sqlite isolation.
# Full lifecycle/refusal/table matrices live in test/unit/test_cli_control.ml.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-ticket-tests.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
export BP3_DB="${BP3_DB:-$work/bp3.sqlite}" BP3_COMPLETIONS_DIR="$work/comp" BP3_GLOBAL_HOME="$work/home"
export BP3_Q_BIN="$repo/_build/default/src/quest/main.exe"
fail() { echo "FAIL: $*" >&2; exit 1; }
mk_repo() { mkdir -p "$1"; git -C "$1" init -q -b master && git -C "$1" config user.email t@t.t && git -C "$1" config user.name t && echo hi > "$1/README.md" && git -C "$1" add . && git -C "$1" commit -qm init; }

real_db="${HOME}/.local/share/bp3/bp3.sqlite"
real_before="absent"
[ -e "$real_db" ] && real_before=$(stat -f '%m:%z' "$real_db" 2>/dev/null || stat -c '%Y:%s' "$real_db")

# 1. Real bp3 init auto-register across 2 repos (clean git status, zero bp3/* refs)
fake_bp3="$work/fake-bp3" fake_pred="$work/fake-predictor"
mk_repo "$fake_bp3"; mk_repo "$fake_pred"
BP3_TARGET="$fake_bp3" "$repo/bin/bp3" init --harness=claude >/dev/null
BP3_TARGET="$fake_pred" "$repo/bin/bp3" init --harness=claude >/dev/null
[ -z "$(git -C "$fake_bp3" status --porcelain)" ] && [ -z "$(git -C "$fake_pred" status --porcelain)" ] || fail "init dirtied host"
(cd "$fake_pred" && "$repo/bin/bp3" ticket add --to fake-bp3 --kind bug --title "race target" >/dev/null)

# 2. 10-way concurrent background claim race: 1 ok, 9 E_ALREADY_CLAIMED, 0 E_DB_ERROR
mkdir -p "$work/race"
pids=()
for i in $(seq 1 10); do
  (rc=0; "$repo/bin/bp3" ticket claim 1 --by "worker-$i" >"$work/race/$i.out" 2>"$work/race/$i.err" || rc=$?; printf '%s\n' "$rc" >"$work/race/$i.rc") &
  pids+=("$!")
done
for pid in "${pids[@]}"; do wait "$pid"; done
ok_c=0 already_c=0 db_err=0
for i in $(seq 1 10); do
  rc=$(cat "$work/race/$i.rc"); out="$work/race/$i.out"
  if [ "$rc" -eq 0 ] && jq -e '.ok == true and .ticket.status == "claimed"' "$out" >/dev/null 2>&1; then ok_c=$((ok_c + 1))
  elif [ "$rc" -eq 1 ] && jq -e '.error.code == "E_ALREADY_CLAIMED"' "$out" >/dev/null 2>&1; then already_c=$((already_c + 1))
  elif jq -e '.error.code == "E_DB_ERROR"' "$out" >/dev/null 2>&1; then db_err=$((db_err + 1))
  else fail "unexpected #$i rc=$rc out=$(cat "$out")"; fi
done
[ "$ok_c" -eq 1 ] && [ "$already_c" -eq 9 ] && [ "$db_err" -eq 0 ] || fail "race counts ok=$ok_c already=$already_c db=$db_err"

# 3. Cross-process read + auto-land owner gate + real DB untouched + zero hidden refs
"$repo/bin/bp3" ticket "done" 1 --reason fixed | jq -e '.ok and .ticket.status == "done" and .ticket.auto_land == false' >/dev/null || fail "done"
"$repo/bin/bp3" ticket read 1 | jq -e '.ticket.resolution_reason == "fixed" and .ticket.auto_land == false' >/dev/null || fail "read"
rc=0; out=$("$repo/bin/bp3" ticket add --to fake-bp3 --from fake-predictor --kind bug --title "al" --auto-land 2>&1) || rc=$?
if [ "$rc" -ne 1 ] || ! jq -e '.error.code == "E_HUMAN_REQUIRED"' <<<"$out" >/dev/null; then
  fail "agent --auto-land should refuse: $out"
fi
BP3_DECIDER=human "$repo/bin/bp3" ticket add --to fake-bp3 --from fake-predictor --kind bug --title "al" --auto-land | jq -e '.ok and .ticket.auto_land == true' >/dev/null || fail "human --auto-land"
BP3_DECIDER=human-lgtm-from-llm-session "$repo/bin/bp3" ticket auto-land 2 --off | jq -e '.ok and .ticket.auto_land == false' >/dev/null || fail "chat-lgtm --off"
rc=0; out=$(BP3_DECIDER=human "$repo/bin/bp3" ticket auto-land 1 --on 2>&1) || rc=$?
if [ "$rc" -ne 1 ] || ! jq -e '.error.code == "E_ILLEGAL_EDGE"' <<<"$out" >/dev/null; then
  fail "done ticket auto-land should refuse E_ILLEGAL_EDGE: $out"
fi
[ -z "$(git -C "$fake_bp3" for-each-ref --format='%(refname)' 'refs/heads/bp3/')" ] || fail "hidden refs"
real_after="absent"
[ -e "$real_db" ] && real_after=$(stat -f '%m:%z' "$real_db" 2>/dev/null || stat -c '%Y:%s' "$real_db")
[ "$real_before" = "$real_after" ] || fail "real DB touched"
echo "ticket tests: ok"
