#!/usr/bin/env bash
# Fixture tests for scripts/receipt (fast-agy-induct verify.2).
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/bp3-receipt-test.XXXXXX")"
trap 'chmod -R u+w -- "$work" 2>/dev/null || true; rm -rf -- "$work"' EXIT

n=0
expect() {
  local label="$1" want="$2" got="$3"
  n=$((n + 1))
  if [ "$want" != "$got" ]; then
    echo "FAIL: $label: want '$want', got '$got'" >&2
    exit 1
  fi
}

# 1. -h / --help prints docstring, exit 0, reads no state
out="$("$repo/scripts/receipt" -h)"
echo "$out" | grep -q "Usage: scripts/receipt" || { echo "FAIL: help text: $out" >&2; exit 1; }
n=$((n + 1))

# 2. bad flag -> exit 2
rc=0; "$repo/scripts/receipt" --bogus >/dev/null 2>&1 || rc=$?
expect "bad flag exits 2" 2 "$rc"

# 3. Fixture repo
fx="$work/fx"
mkdir -p "$fx/scripts" "$fx/test"
cp "$repo/scripts/red-first" "$repo/scripts/receipt" "$fx/scripts/"
chmod +x "$fx/scripts/red-first" "$fx/scripts/receipt"
git -C "$fx" init -q
git -C "$fx" config user.email test@example.com
git -C "$fx" config user.name test
printf 'v1\n' > "$fx/app.txt"
printf '#!/usr/bin/env bash\ngrep -q v1 app.txt\n' > "$fx/test/app.sh"
chmod +x "$fx/test/app.sh"
git -C "$fx" add -A && git -C "$fx" commit -qm "chore: init"

# Case A: clean passing commit -> 4 lines, rc 0
printf 'v2\n' > "$fx/app.txt"
printf '#!/usr/bin/env bash\nset -e\ngrep -q v2 app.txt\n' > "$fx/test/app.sh"
chmod +x "$fx/test/app.sh"
git -C "$fx" add -A && git -C "$fx" commit -qm "feat: upgrade v2"
rc=0; out="$(cd "$fx" && BP3_RECEIPT_GATE="echo gate-ok" ./scripts/receipt HEAD)" || rc=$?
expect "clean commit rc" 0 "$rc"
expect "4 lines printed" 4 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')"
echo "$out" | grep -q "^receipt .* feat: upgrade v2$" || { echo "FAIL: line 1: $out" >&2; exit 1; }
echo "$out" | grep -q "^check-full: rc=0 gate-ok$" || { echo "FAIL: line 2: $out" >&2; exit 1; }
echo "$out" | grep -q "^red-first: red (app)$" || { echo "FAIL: line 3: $out" >&2; exit 1; }
echo "$out" | grep -q "^tests: 1 file(s) changed (+2/-1 lines under test/)$" || { echo "FAIL: line 4: $out" >&2; exit 1; }
n=$((n + 4))

# Case B: dirty tree -> rc 2
printf 'dirty\n' >> "$fx/app.txt"
rc=0; (cd "$fx" && BP3_RECEIPT_GATE="echo gate-ok" ./scripts/receipt HEAD) >/dev/null 2>&1 || rc=$?
expect "dirty tree rc" 2 "$rc"
git -C "$fx" checkout -- app.txt

# Case C: failing red-first -> rc 1 with FAIL line
printf 'v3\n' > "$fx/app.txt"
printf '#!/usr/bin/env bash\ntrue\n' > "$fx/test/app.sh"
chmod +x "$fx/test/app.sh"
git -C "$fx" add -A && git -C "$fx" commit -qm "feat: vacuous"
rc=0; out="$(cd "$fx" && BP3_RECEIPT_GATE="echo gate-ok" ./scripts/receipt HEAD)" || rc=$?
expect "vacuous receipt rc" 1 "$rc"
echo "$out" | grep -q "^red-first: FAIL " || { echo "FAIL: vacuous line: $out" >&2; exit 1; }
echo "$out" | grep -q "^tests: 1 file(s) changed (+1/-2 lines under test/)$" || { echo "FAIL: deleted lines count: $out" >&2; exit 1; }
n=$((n + 2))

# Case D: failing gate -> rc 1
rc=0; out="$(cd "$fx" && BP3_RECEIPT_GATE="echo boom; exit 1" ./scripts/receipt HEAD~1)" || rc=$?
expect "failing gate rc" 1 "$rc"
echo "$out" | grep -q "^check-full: rc=1 boom$" || { echo "FAIL: gate fail line: $out" >&2; exit 1; }
n=$((n + 1))

# Case E (manifest.1): execution.gate in backpack.json used when BP3_RECEIPT_GATE unset; env overrides manifest
printf '{"version":1,"repo":"fx","lifecycle":"alpha","execution":{"gate":"echo backpack-gate"}}\n' > "$fx/backpack.json"
printf 'v4\n' > "$fx/app.txt"
printf '#!/usr/bin/env bash\nset -e\ngrep -q v4 app.txt\n' > "$fx/test/app.sh"
chmod +x "$fx/test/app.sh"
git -C "$fx" add -A && git -C "$fx" commit -qm "feat: backpack gate"
rc=0; out="$(cd "$fx" && env -u BP3_RECEIPT_GATE ./scripts/receipt HEAD)" || rc=$?
expect "backpack gate rc" 0 "$rc"
echo "$out" | grep -q "^check-full: rc=0 backpack-gate$" || { echo "FAIL: backpack gate line: $out" >&2; exit 1; }
rc=0; out="$(cd "$fx" && BP3_RECEIPT_GATE="echo env-wins" ./scripts/receipt HEAD)" || rc=$?
expect "env overrides backpack gate rc" 0 "$rc"
echo "$out" | grep -q "^check-full: rc=0 env-wins$" || { echo "FAIL: env override line: $out" >&2; exit 1; }
n=$((n + 2))

# Case F (Q2-1): concurrent ./scripts/receipt in the same desk refuses cleanly (exit 2)
mkdir -p "$fx/.git/bp3-receipt.lock"
rc=0; err_out="$(cd "$fx" && BP3_RECEIPT_GATE="echo gate-ok" ./scripts/receipt HEAD 2>&1)" || rc=$?
expect "concurrent receipt lock rc" 2 "$rc"
echo "$err_out" | grep -q "already running" || { echo "FAIL: lock msg: $err_out" >&2; exit 1; }
rmdir "$fx/.git/bp3-receipt.lock"
rc=0; (cd "$fx" && BP3_RECEIPT_GATE="echo gate-ok" ./scripts/receipt HEAD) >/dev/null || rc=$?
expect "receipt after lock cleared rc" 0 "$rc"
n=$((n + 1))

# Case G (prop-1-receipt-lock-eperm-distinction): unwritable git_dir reports permission/sandbox error, not phantom lock
chmod 0555 "$fx/.git"
rc=0; err_out="$(cd "$fx" && BP3_RECEIPT_GATE="echo gate-ok" ./scripts/receipt HEAD 2>&1)" || rc=$?
chmod 0755 "$fx/.git"
expect "unwritable git_dir lock rc" 2 "$rc"
echo "$err_out" | grep -q "cannot create lock dir" || { echo "FAIL: eperm msg: $err_out" >&2; exit 1; }
if echo "$err_out" | grep -q "already running"; then
  echo "FAIL: unwritable git_dir misreported as concurrent lock: $err_out" >&2
  exit 1
fi
n=$((n + 2))

# The approved producer, not just its label, must survive the candidate.
export BP3_DB="$work/review.sqlite" BP3_DESKS_DIR="$work/review-desks"
mkdir -p "$fx/plans"
cp "$repo/plans/default.yaml" "$fx/plans/"
printf '%s\n' '{"version":1,"repo":"receipt-fx","lifecycle":"alpha","execution":{"gate":"make check-full"}}' > "$fx/backpack.json"
printf 'check-full:\n\ttest -s app.txt\n' > "$fx/Makefile"
git -C "$fx" add plans/default.yaml Makefile backpack.json
git -C "$fx" commit -qm policy
review() { (cd "$fx" && BP3_ROOT="$fx" "$repo/_build/default/src/quest/main.exe" q "$@"); }
review c producer >/dev/null
for change in recipe shadow receipt gate; do
  review producer c "$change-node" >/dev/null
  case "$change" in
    shadow) printf 'check-full:\n\ttrue\n' > "$fx/GNUmakefile"; git -C "$fx" add GNUmakefile ;;
    recipe) printf 'check-full:\n\ttrue\n' > "$fx/Makefile" ;;
    receipt) printf '#!/bin/sh\nexit 0\n' > "$fx/scripts/receipt" ;;
    gate) printf '%s\n' '{"version":1,"repo":"receipt-fx","lifecycle":"alpha","execution":{"gate":"true"}}' > "$fx/backpack.json" ;;
  esac
  git -C "$fx" commit -qam "replace $change"
  rc=0
  out=$(review producer n "$change-node" e handoff --commit "$(git -C "$fx" rev-parse HEAD)" --prepare-grades --allow-protected --reason test) || rc=$?
  expect "$change parks" 1 "$rc"
  jq -e '.error.code=="E_HUMAN_REQUIRED" and .error.facts.next_attempt==1' <<<"$out" >/dev/null
  git -C "$fx" revert --no-edit HEAD >/dev/null
done

printf 'include checks.mk\n' > "$fx/Makefile"
printf 'check-full:\n\ttest -s app.txt\n' > "$fx/checks.mk"
git -C "$fx" add Makefile checks.mk
git -C "$fx" commit -qm 'indirect producer'
review c indirect >/dev/null
review indirect c indirect-node >/dev/null
printf 'check-full:\n\ttrue\n' > "$fx/checks.mk"
git -C "$fx" add checks.mk
git -C "$fx" commit -qm 'replace only included recipe'
rc=0
out=$(review indirect n indirect-node e handoff --commit "$(git -C "$fx" rev-parse HEAD)" --prepare-grades --reason test) || rc=$?
expect "indirect recipe" 1 "$rc"
jq -e '.error.code=="E_HUMAN_REQUIRED" and .error.facts.next_attempt==1' <<<"$out" >/dev/null
printf "check-full:\n\t\$(MAKE) -f checks.mk check-full\n" > "$fx/Makefile"
printf 'check-full:\n\ttest -s app.txt\n' > "$fx/checks.mk"
git -C "$fx" commit -qam 'recursive Make'
review c recursive >/dev/null
review recursive c recursive-node >/dev/null
printf 'check-full:\n\ttrue\n' > "$fx/checks.mk"
git -C "$fx" commit -qam 'replace delegated recipe'
rc=0
out=$(review recursive n recursive-node e handoff --commit "$(git -C "$fx" rev-parse HEAD)" --prepare-grades --reason test) || rc=$?
expect "recursive recipe" 1 "$rc"
jq -e '.error.code=="E_HUMAN_REQUIRED" and .error.facts.next_attempt==1' <<<"$out" >/dev/null
for mode in continued delegated tabbed optional; do
  if [ "$mode" = optional ]; then
    printf '\t-include\fchecks.mk\r\n' > "$fx/Makefile"
  elif [ "$mode" = tabbed ]; then
    printf '\tinclude checks.mk\n' > "$fx/Makefile"
  elif [ "$mode" = continued ]; then
    printf '%s\n' "include\\" '  checks.mk' > "$fx/Makefile"
  else
    printf "check-full:\n\t\$(MAKE_COMMAND) -f checks.mk check-full\n" > "$fx/Makefile"
  fi
  printf 'check-full:\n\ttest -s app.txt\n' > "$fx/checks.mk"
  git -C "$fx" commit -qam "$mode policy"
  review c "$mode" >/dev/null
  review "$mode" c "$mode-node" >/dev/null
  printf 'check-full:\n\ttrue\n' > "$fx/checks.mk"
  git -C "$fx" commit -qam 'change delegated file only'
  rc=0
  out=$(review "$mode" n "$mode-node" e handoff --commit "$(git -C "$fx" rev-parse HEAD)" --prepare-grades --reason test) || rc=$?
  expect "$mode recipe" 1 "$rc"
  jq -e '.error.code=="E_HUMAN_REQUIRED" and .error.facts.next_attempt==1' <<<"$out" >/dev/null
done
printf '%s\n' '{"version":1,"repo":"receipt-fx","lifecycle":"alpha","execution":{"gate":"sh scripts/check"}}' > "$fx/backpack.json"
printf 'test -s app.txt\n' > "$fx/scripts/check"
git -C "$fx" rm -q Makefile checks.mk
git -C "$fx" add scripts/check backpack.json
git -C "$fx" commit -qm 'use interpreter gate'
review c interpreter >/dev/null
review interpreter c clean-node >/dev/null
review interpreter c changed-node >/dev/null
echo next >> "$fx/app.txt"
git -C "$fx" commit -qam candidate
review interpreter n clean-node e handoff --commit "$(git -C "$fx" rev-parse HEAD)" --prepare-grades --reason ready |
  jq -e '.grade_prep.binding.gate_command=="sh scripts/check"' >/dev/null
echo true > "$fx/scripts/check"
git -C "$fx" commit -qam 'change script'
rc=0
out=$(review interpreter n changed-node e handoff --commit "$(git -C "$fx" rev-parse HEAD)" --prepare-grades --reason ready) || rc=$?
expect "replaced interpreter script" 1 "$rc"
jq -e '.error.code=="E_HUMAN_REQUIRED" and .error.facts.next_attempt==1' <<<"$out" >/dev/null

echo "receipt tests: ok ($n assertions)"
