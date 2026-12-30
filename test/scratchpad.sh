#!/usr/bin/env bash
# Thin black-box real-process smoke for `bp3 q <quest> scratchpad`: 16-way parallel writer
# race under SQLite BEGIN IMMEDIATE, real git worktree sharing, clean git status, and
# byte-identical cold-grader brief isolation. Full CRUD/filter/md/refusal matrices live in test/unit/test_cli_doors.ml.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-scratchpad-tests.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/repo/bin" "$work/repo/plans" "$work/home" "$work/repo/docs/quests/q-iso"
export BP3_DESKS_DIR="$work/desks" HOME="$work/home" BP3_HARNESS=agy BP3_MODEL=gemini-3-pro BP3_DB="${BP3_DB:-$work/bp3.sqlite}"
cp "$root/bin/bp3" "$work/repo/bin/"
cp "$root/_build/default/src/quest/main.exe" "$work/repo/g-bin"
cp "$root"/plans/*.yaml "$work/repo/plans/"
cd "$work/repo"
git init -q -b master && git config user.email t@t.t && git config user.name t
echo base > a.txt && printf '.bp3/\ng-bin\n' > .gitignore
cat > docs/quests/q-iso/quest.json <<'JSON'
{"version":1,"quest":"q-iso","status":"active","title":"Iso","tldr":"Prove cold-grader brief isolation.","bump":"patch","chapters":{"nodes":[{"id":"node-a-1","title":"iso","intent":"Verify","output":"a.txt","acceptance":{"objective":"Verify scratchpad isolation","prove_by":["make check"],"done_when":"unchanged"}}]}}
JSON
cat > context.json <<'JSON'
{"version":1,"repo":"sp-fx","summary":"FX","chapters":{"terms":{"terms":[{"name":"quest","definition":"DAG"}]},"rules":{"languages":[{"name":"ocaml","ext":[".ml"],"files":[],"shebang":[],"runs_in":[],"libs":[]}],"data":{"ext":[".json"],"files":[]},"surfaces":{"bp3_cli":["bp3 q"],"skills":"md","driven_harnesses":["agy"],"forbidden_without_signoff":[]},"rules":[],"signoffs":[{"date":"2026-12-02","who":"owner","owner_words":"ok","signed":"stack"}]},"grading":{"title":"Grading","gate":{"command":"make check","notes":"Run."},"severity_policy":{"needs_fix_on":["critical","major"],"ship_with_followups_on":["minor"]},"rules":[{"id":"run-gate","severity":"critical","scope":"code","enforcement":"grader","text":"Run."}]},"claims":{"refresh_days":90,"dossier":"docs/dossiers/d.md","claims":[],"lessons":[]}}}
JSON
git add . && git commit -qm base
bp() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

# 1. 16 concurrent parallel writers -> 16 unique SQLite rows, zero .git/bp3/scratchpad
# Pre-initialize $BP3_DB + WAL once (scratchpad read is read-only and skips absent DBs)
# so all 16 parallel workers exercise BEGIN IMMEDIATE contention rather than cold-file WAL init.
bp repo add "$work/repo" --name sp-fx >/dev/null
[ -f "$BP3_DB" ] || fail "db not initialized"
pids=()
for i in $(seq 1 16); do bp q q-par scratchpad add --kind fact --body "worker-$i" >"$work/worker-$i.log" 2>&1 & pids+=("$!"); done
worker_rc=0
for p in "${pids[@]}"; do wait "$p" || worker_rc=$?; done
if [ "$worker_rc" -ne 0 ]; then
  head -n 20 "$work"/worker-*.log >&2 || true
  fail "16-way worker exit $worker_rc"
fi
bp q q-par scratchpad read | jq -e '.count == 16 and .active_count == 16 and (([.entries[].id] | unique | length) == 16)' >/dev/null || fail "16-way race"
[ ! -e .git/bp3/scratchpad ] && [ "$(sqlite3 "$BP3_DB" "SELECT COUNT(*) FROM scratchpad_entries WHERE quest='q-par';")" = "16" ] || fail "sqlite rows"

# 2. Real git worktree sharing + clean git status
git worktree add -q -b wt-sp "$work/wt" HEAD
(cd "$work/wt" && BP3_ROOT="$work/wt" BP3_Q_BIN="$work/repo/g-bin" "$work/repo/bin/bp3" q q-wt scratchpad add --kind decision --key wt-k --body "from wt" >/dev/null)
bp q q-wt scratchpad read | jq -e '.count == 1 and .entries[0].key == "wt-k"' >/dev/null || fail "wt->main"
bp q q-wt scratchpad add --kind fact --body "from main" >/dev/null
(cd "$work/wt" && BP3_ROOT="$work/wt" BP3_Q_BIN="$work/repo/g-bin" "$work/repo/bin/bp3" q q-wt scratchpad read) | jq -e '.count == 2' >/dev/null || fail "main->wt"
[ -z "$(git status --short)" ] || fail "dirty status"

# 3. Byte-identical cold-grader brief isolation
bp q c q-iso --type default >/dev/null && bp q q-iso c node-a-1 --target iso >/dev/null
echo work >> a.txt && git add a.txt && git commit -qm work; sha=$(git rev-parse HEAD)
bp q q-iso n node-a-1 e handoff --commit "$sha" --reason ready >/dev/null
bp q q-iso n node-a-1 brief > "$work/before.json"
bp q q-iso scratchpad add --node node-a-1 --kind gotcha --key g-iso --body "SECRET_AUTHOR_HINT_NEVER_LEAK" >/dev/null
bp q q-iso n node-a-1 brief > "$work/after.json"
cmp -s "$work/before.json" "$work/after.json" || fail "brief changed after scratchpad"
if grep -q "SECRET_AUTHOR_HINT_NEVER_LEAK" "$work/after.json"; then fail "scratchpad leaked"; fi
echo "scratchpad tests: ok"
