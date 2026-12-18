#!/usr/bin/env bash
# Runnable sandbox demo for quest 2026-12-18-cli-output-standard
# Exercises Tickets #123 (TTY aligned tables, piped/redirected JSON, explicit
# --format table|list|json, pre-side-effect E_USAGE, machine-only/write JSON defaults)
# and #129 (harmonized llm-tool scaffold + three-point release-version provenance).
set -euo pipefail

repo_root=$(cd "$(dirname "$0")/../../../.." && pwd)
bp3_bin="${BP3_Q_BIN:-$repo_root/_build/default/src/quest/main.exe}"
if [ ! -x "$bp3_bin" ]; then
  bp3_bin="$repo_root/bin/bp3"
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-demo-cli-output.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

export HOME="$work/home"
export BP3_DB="$work/bp3.sqlite"
mkdir -p "$HOME"

bs=$(printf '\010')
run_pty() {
  if [ "$(uname -s)" = "Darwin" ]; then
    script -q /dev/null "$@" </dev/null | tr -d '\r' | sed "1s/^\^D${bs}${bs}//"
  else
    script -q -c "$(printf '%q ' "$@")" /dev/null </dev/null | tr -d '\r'
  fi
}

step() { printf '\n=== %s ===\n' "$1"; }
check() {
  local desc="$1"; shift
  if ! "$@" >/dev/null; then
    printf 'FAIL: %s\n' "$desc" >&2
    exit 1
  fi
  printf 'OK: %s\n' "$desc"
}

demo_repo="$work/demo-tool"
mkdir -p "$demo_repo/plans"
cp "$repo_root/plans/default.yaml" "$demo_repo/plans/default.yaml"
git -C "$demo_repo" init -q -b master
git -C "$demo_repo" config user.email demo@example.com
git -C "$demo_repo" config user.name Demo
echo "init" > "$demo_repo/README.md"
git -C "$demo_repo" add .
git -C "$demo_repo" commit -q -m "chore: init demo repo"

cd "$demo_repo"

step "1. Ticket #129 — init-repo --domain llm-tool emits harmonized output & three-point version checks"
init_json=$("$bp3_bin" init-repo --lifecycle alpha --domain llm-tool)
check "init-repo --domain llm-tool succeeds" jq -e '.ok == true' <<< "$init_json"
check "context.json permits TTY tables via isatty(stdout) + NO_COLOR" \
  jq -e '.chapters.terms.invariants[] | select(.id == "stdout-http-json") | (.rule | contains("isatty(stdout)") and contains("--format table|list|json") and contains("NO_COLOR"))' "$demo_repo/context.json"
check "context.json embeds three-point release-version provenance verification" \
  jq -e '.chapters.grading.rules[] | select(.id == "health-schema-verbs") | (.text | contains("intended git tag") and contains("built release artifact") and contains("installed \u0024PATH"))' "$demo_repo/context.json"

"$bp3_bin" repo add "$demo_repo" --name demo-tool >/dev/null
"$bp3_bin" ticket add --to demo-tool --from demo-tool --kind feature --title "Demo output standard" --body "Verify formats" >/dev/null
"$bp3_bin" q c 2026-12-18-demo-q --type default >/dev/null
"$bp3_bin" q 2026-12-18-demo-q c node-demo-1 --kind code >/dev/null

step "2. Ticket #123 — TTY stdout -> aligned UTF-8 table; piped/redirected stdout -> single JSON"
tty_out=$(run_pty "$bp3_bin" repo list)
printf '%s\n' "$tty_out"
check "TTY repo list renders aligned table header" grep -qE '^name[[:space:]]+mode[[:space:]]+root_path' <<< "$tty_out"

pipe_out=$("$bp3_bin" repo list | cat)
printf '%s\n' "$pipe_out"
check "Piped repo list emits unchanged JSON envelope" jq -e '.ok == true and .repos[0].name == "demo-tool"' <<< "$pipe_out"

"$bp3_bin" ticket list > "$work/tickets.json"
check "Redirected ticket list emits unchanged JSON envelope" jq -e '.ok == true and (.tickets | length) == 1' "$work/tickets.json"

step "3. Ticket #123 — Explicit --format table|list|json overrides & pre-side-effect E_USAGE refusals"
list_out=$("$bp3_bin" ticket list --format=list)
printf 'ticket list --format=list -> %s\n' "$list_out"
check "--format=list emits one stable ticket id per line" test "$list_out" = "1"

q_list=$("$bp3_bin" q r --format list)
printf 'q r --format list -> %s\n' "$q_list"
check "q r --format list emits quest slug" test "$q_list" = "2026-12-18-demo-q"

# Refusal 1: bogus format -> E_USAGE (exit 2)
rc=0
bad_out=$("$bp3_bin" repo list --format=bogus 2>&1) || rc=$?
check "bogus --format exits 2" test "$rc" -eq 2
check "bogus --format emits E_USAGE" jq -e '.ok == false and .error.code == "E_USAGE"' <<< "$bad_out"

# Refusal 2: duplicate --format -> E_USAGE (exit 2)
rc=0
dup_out=$("$bp3_bin" repo list --format json --format table 2>&1) || rc=$?
check "duplicate --format exits 2" test "$rc" -eq 2
check "duplicate --format emits E_USAGE" jq -e '.ok == false and .error.code == "E_USAGE"' <<< "$dup_out"

# Refusal 3: --format list on non-collection door -> E_USAGE (exit 2)
rc=0
noncol_out=$("$bp3_bin" q 2026-12-18-demo-q r --format list 2>&1) || rc=$?
check "non-collection --format list exits 2" test "$rc" -eq 2
check "non-collection --format list emits E_USAGE" jq -e '.ok == false and .error.code == "E_USAGE"' <<< "$noncol_out"

step "4. Ticket #123 — Machine-only and mutating write doors stay JSON-by-default on TTY"
set_tty=$(run_pty "$bp3_bin" db config set depth_cap 4)
printf '%s\n' "$set_tty"
check "mutating db config set stays JSON on TTY" jq -e '.ok == true and .key == "depth_cap" and .value == "4"' <<< "$set_tty"

pass_tty=$(run_pty "$bp3_bin" pass render quest --stage entry --intent "demo")
check "machine-only pass render stays JSON on TTY" jq -e '.ok == true and (.passes | length) >= 1' <<< "$pass_tty"

printf '\ndemo: all checks passed!\n'
