#!/usr/bin/env bash
# Runnable sandbox demo for 2026-12-18-release-fast-drift-and-progress:
# 1. Stacked self-mode release after pure bp3_version bump -> drift_kind=doc_only, verified_merged=lint,
#    live TTY stderr phase ticks (verify, cas) while stdout stays clean JSON.
# 2. Fail-closed refusal on non-version edit in src/quest/gitx.ml -> E_VERIFY_FAILED (drift_kind=code).
# 3. Quiet --dry-run (PTY) and non-TTY stderr -> 0 progress lines / 0 bytes on stderr.
set -euo pipefail

repo_root=$(cd "$(dirname "$0")/../../../.." && pwd)
qbin="$repo_root/_build/default/src/quest/main.exe"
if [ ! -x "$qbin" ]; then
  echo "Building bp3 binary..."
  dune build --root "$repo_root" src/quest/main.exe
fi

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

export BP3_DB="$work/bp3.sqlite"
export BP3_DESKS_DIR="$work/desks"
export BP3_HARNESS=agy
export BP3_MODEL=demo
unset BP3_DECIDER || true

say() { printf '\n==> %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

demo_repo="$work/self-demo"
mkdir -p "$demo_repo/plans" "$demo_repo/src/quest" "$demo_repo/bin"
cp "$repo_root"/plans/*.yaml "$demo_repo/plans/"
cp "$repo_root/bin/bp3" "$demo_repo/bin/bp3"
printf '(* header *)\nlet bp3_version = "0.2.0"\nlet helper = 1\n' > "$demo_repo/src/quest/gitx.ml"
printf 'lint:\n\t@true\n' > "$demo_repo/Makefile"

git -C "$demo_repo" init -q -b master
git -C "$demo_repo" config user.email "demo@example.com"
git -C "$demo_repo" config user.name "Demo User"
git -C "$demo_repo" add -A
git -C "$demo_repo" commit -qm "chore: initial self-mode demo repo"
git -C "$demo_repo" tag -a v0.2.0 -m "v0.2.0"

run_bp3() {
  (cd "$demo_repo" && BP3_ROOT="$demo_repo" "$qbin" "$@")
}

run_pty_stderr() { # out_file args...
  local out_f=$1 bs
  shift
  bs=$(printf '\010')
  # shellcheck disable=SC2016 # intentional positional args inside sh -c
  (cd "$demo_repo" && BP3_ROOT="$demo_repo" script -q /dev/null sh -c 'bin=$1; out=$2; shift 2; "$bin" "$@" >"$out"' _ "$qbin" "$out_f" "$@" </dev/null) | tr -d '\r' | sed "1s/^\^D${bs}${bs}//"
}

land_direct() { # quest msg
  local q=$1 msg=$2 sha
  run_bp3 q c "$q" --type direct >/dev/null
  run_bp3 q "$q" c n1 >/dev/null
  mkdir -p "$demo_repo/docs/quests/$q"
  printf '{"version":1,"quest":"%s","status":"proposed","date":"2026-12-18","title":"%s","tldr":"Demo quest %s.","bump":"minor","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}\n' "$q" "$q" "$q" > "$demo_repo/docs/quests/$q/quest.json"
  git -C "$demo_repo" add "docs/quests/$q/quest.json"
  git -C "$demo_repo" commit -qm "docs: frame $q"
  echo "$msg" > "$demo_repo/work-$q.txt"
  git -C "$demo_repo" add "work-$q.txt"
  git -C "$demo_repo" commit -qm "$msg"
  sha=$(git -C "$demo_repo" rev-parse HEAD)
  run_bp3 q "$q" n n1 e handoff --commit "$sha" --reason "done" >/dev/null
}

say "1. Stack qs2 on top of qs1 and release qs1 (bumps src/quest/gitx.ml 0.2.0 -> 0.3.0)"
base_sha=$(git -C "$demo_repo" rev-parse master)
git -C "$demo_repo" checkout -q -b quest/qs1 "$base_sha"
land_direct qs1 "feat: qs1 base work"
git -C "$demo_repo" checkout -q -b quest/qs2 quest/qs1
land_direct qs2 "feat: qs2 stacked work"
git -C "$demo_repo" checkout -q master

out_qs1=$(BP3_DECIDER=human run_bp3 release qs1 --no-gh --no-deploy 2>"$work/qs1.err")
echo "$out_qs1" | jq '{ok, tag, strategy, drift_kind, verified_merged}'
[ ! -s "$work/qs1.err" ] || fail "non-TTY stderr was not empty: $(cat "$work/qs1.err")"
echo "Non-TTY stderr bytes: 0 (ok)"

say "2. --dry-run on PTY stays quiet (0 progress lines, clean JSON stdout)"
dry_out="$work/dry.stdout"
dry_err=$(run_pty_stderr "$dry_out" release qs2 --dry-run --no-gh --no-deploy)
jq '{ok, dry_run, tag, strategy, drift_kind}' "$dry_out"
if printf '%s\n' "$dry_err" | grep -qF "bp3 release:"; then
  fail "PTY --dry-run emitted progress lines: $dry_err"
fi
echo "PTY --dry-run stderr progress lines: 0 (ok)"

say "3. Stacked release qs2 with BP3_RELEASE_VERIFY_CMD=false on PTY"
echo "   Master drifted only by qs1/quest.json + pure bp3_version bump -> Doc_only (lint), skipping check-full!"
qs2_out="$work/qs2.stdout"
qs2_err=$(BP3_DECIDER=human BP3_RELEASE_VERIFY_CMD=false run_pty_stderr "$qs2_out" release qs2 --no-gh --no-deploy)
printf 'PTY stderr phase lines:\n%s\n' "$(printf '%s\n' "$qs2_err" | grep 'bp3 release:' || true)"
printf 'Stdout JSON:\n'
jq '{ok, tag, strategy, drift_kind, verified_merged}' "$qs2_out"
jq -e '.ok == true and .tag == "v0.4.0" and .strategy == "merge" and .drift_kind == "doc_only" and .verified_merged == "lint"' "$qs2_out" >/dev/null || fail "qs2 release mismatch"
printf '%s\n' "$qs2_err" | grep -qF "bp3 release: verify:" || fail "missing verify tick"
printf '%s\n' "$qs2_err" | grep -qF "bp3 release: cas:" || fail "missing cas tick"
if printf '%s\n' "$qs2_err" | grep -qE "bp3 release: (publish|deploy):"; then
  fail "unexpected skipped-phase tick: $qs2_err"
fi

say "4. Refusal path: non-version code edit in src/quest/gitx.ml fails closed to Code (E_VERIFY_FAILED)"
m_before=$(git -C "$demo_repo" rev-parse master)
git -C "$demo_repo" checkout -q -b quest/qs3 "$m_before"
land_direct qs3 "feat: qs3 work"
git -C "$demo_repo" checkout -q master
printf '(* header *)\nlet bp3_version = "0.4.1"\nlet helper = 2\n' > "$demo_repo/src/quest/gitx.ml"
git -C "$demo_repo" add src/quest/gitx.ml
git -C "$demo_repo" commit -qm "fix: edit non-version line in gitx.ml"
m_after_drift=$(git -C "$demo_repo" rev-parse master)

rc=0
out_qs3=$(BP3_DECIDER=human BP3_RELEASE_VERIFY_CMD=false run_bp3 release qs3 --no-gh --no-deploy 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "expected exit 1 on non-version gitx.ml drift, got $rc"
echo "$out_qs3" | jq '{ok, error: {code: .error.code, drift_kind: .error.facts.drift_kind, verify_mode: .error.facts.verify_mode}}'
echo "$out_qs3" | jq -e '.ok == false and .error.code == "E_VERIFY_FAILED" and .error.facts.drift_kind == "code"' >/dev/null || fail "unexpected refusal json: $out_qs3"
[ "$(git -C "$demo_repo" rev-parse master)" = "$m_after_drift" ] || fail "refusal moved master!"

say "Demo passed: pure version bumps classify as Doc_only (fast lint), non-version edits fail closed to Code, and TTY stderr streams conditional phase ticks without polluting JSON stdout."
