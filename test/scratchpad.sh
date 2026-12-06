#!/usr/bin/env bash
# quest-scratchpad (cli.1, Ticket #13): per-quest bp3 q <quest> scratchpad
# add|resolve|read CLI contract, JSON/Markdown formats, --json stdin/inline,
# refusal paths, 16-way parallel writer safety, worktree sharing, clean git
# status, and byte-identical cold-grader brief isolation.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-scratchpad-tests.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

mkdir -p "$work/repo/bin" "$work/repo/plans" "$work/home"
export BP3_DESKS_DIR="$work/desks"
cp "$root/bin/bp3" "$work/repo/bin/"
cp "$root/_build/default/src/quest/main.exe" "$work/repo/g-bin"
cp "$root"/plans/*.yaml "$work/repo/plans/"

cd "$work/repo"
git init -q -b master
git config user.email t@t.t
git config user.name t
echo base > a.txt
printf '.bp3/\ng-bin\n' > .gitignore
git add .
git commit -qm base

export BP3_HARNESS=agy BP3_MODEL=gemini-3-pro HOME="$work/home"
export BP3_Q_BIN="$work/repo/g-bin"
export BP3_DB="${BP3_DB:-$work/bp3.sqlite}"
bp() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
checks=0
assert() { "$@" || fail "$*"; checks=$((checks + 1)); }
expect_eq() {
  checks=$((checks + 1))
  [ "$2" = "$3" ] || fail "$1: want '$2', got '$3'"
}

# 1. Help & reading an unused quest (read-only, exit 0, 0 entries)
help_out=$(bp q q-empty scratchpad --help)
assert grep -qF "bp3 q <quest> scratchpad" <<< "$help_out"
out_empty=$(bp q q-empty scratchpad read)
assert jq -e '.ok == true and .quest == "q-empty" and .count == 0 and .active_count == 0 and (.entries | length) == 0' <<< "$out_empty" >/dev/null
assert test ! -d .git/bp3/scratchpad

# 2. Happy path: add, keyed upsert, --json @- (stdin) and inline, filters, json+md, resolve --key and --id
out_a1=$(bp q q1 scratchpad add --node node-a-1 --kind gotcha --key mac-sym --refs src/a.ml,src/b.ml --body "watch out v1")
assert jq -e '.ok == true and .quest == "q1" and .entry.id == "sp-1" and .entry.kind == "gotcha" and .entry.key == "mac-sym" and .entry.active == true and .entry.refs == ["src/a.ml","src/b.ml"]' <<< "$out_a1" >/dev/null

out_a2=$(bp q q1 scratchpad add --node node-a-1 --kind gotcha --key mac-sym --ref src/c.ml --body "watch out v2")
assert jq -e '.ok == true and .entry.id == "sp-2" and .entry.body == "watch out v2"' <<< "$out_a2" >/dev/null

out_a3=$(printf '{"kind":"handoff","node":"node-b-1","body":"next step from stdin","refs":["Makefile"]}' | bp q q1 scratchpad add --json @-)
assert jq -e '.ok == true and .entry.id == "sp-3" and .entry.kind == "handoff" and .entry.node == "node-b-1" and .entry.refs == ["Makefile"]' <<< "$out_a3" >/dev/null

out_a4=$(bp q q1 scratchpad add --json '{"kind":"todo","body":"inline todo"}')
assert jq -e '.ok == true and .entry.id == "sp-4" and .entry.kind == "todo"' <<< "$out_a4" >/dev/null

out_r_all=$(bp q q1 scratchpad read)
assert jq -e '.ok == true and .count == 3 and .active_count == 3 and ([.entries[].id] == ["sp-2","sp-3","sp-4"])' <<< "$out_r_all" >/dev/null

out_r_node=$(bp q q1 scratchpad read --node node-a-1)
assert jq -e '.count == 1 and .entries[0].body == "watch out v2"' <<< "$out_r_node" >/dev/null

out_r_kind=$(bp q q1 scratchpad read --kind handoff)
assert jq -e '.count == 1 and .entries[0].id == "sp-3"' <<< "$out_r_kind" >/dev/null

md_out=$(bp q q1 scratchpad read --active --format md)
assert grep -qF "# Scratchpad: q1" <<< "$md_out"
assert grep -qF "[gotcha]" <<< "$md_out"
assert grep -qF "watch out v2" <<< "$md_out"
assert grep -qF "Makefile" <<< "$md_out"

out_res_k=$(bp q q1 scratchpad resolve --key mac-sym --reason "fixed in hooks.ml")
assert jq -e '.ok == true and .entry.active == false and .entry.key == "mac-sym" and .entry.resolution == "fixed in hooks.ml"' <<< "$out_res_k" >/dev/null

out_res_id=$(bp q q1 scratchpad resolve --id sp-4 --reason "completed")
assert jq -e '.ok == true and .entry.active == false and .entry.resolves_id == "sp-4"' <<< "$out_res_id" >/dev/null

out_r_act=$(bp q q1 scratchpad read --active)
assert jq -e '.count == 1 and .active_count == 1 and .entries[0].id == "sp-3"' <<< "$out_r_act" >/dev/null

# 3. Refusal paths
rc=0
err_slug=$(bp q ../evil scratchpad add --body "nope" 2>&1) || rc=$?
expect_eq "bad slug rc" "2" "$rc"
assert jq -e '.ok == false and .error.code == "E_USAGE"' <<< "$err_slug" >/dev/null

rc=0
err_kind=$(bp q q1 scratchpad add --kind bogus --body "nope" 2>&1) || rc=$?
expect_eq "bad kind rc" "2" "$rc"
assert jq -e '.ok == false and .error.code == "E_USAGE"' <<< "$err_kind" >/dev/null

rc=0
err_nobody=$(bp q q1 scratchpad add --kind fact 2>&1) || rc=$?
expect_eq "missing body rc" "2" "$rc"
assert jq -e '.ok == false and .error.code == "E_USAGE"' <<< "$err_nobody" >/dev/null

rc=0
err_both=$(bp q q1 scratchpad add --body "a" --json '{"body":"b"}' 2>&1) || rc=$?
expect_eq "both body and json rc" "2" "$rc"
assert jq -e '.ok == false and .error.code == "E_USAGE"' <<< "$err_both" >/dev/null

rc=0
err_nf=$(bp q q1 scratchpad resolve --key nonexistent 2>&1) || rc=$?
expect_eq "missing resolve key rc" "2" "$rc"
assert jq -e '.ok == false and .error.code == "E_NOT_FOUND"' <<< "$err_nf" >/dev/null

rc=0
err_res_both=$(bp q q1 scratchpad resolve --key mac-sym --id sp-3 2>&1) || rc=$?
expect_eq "resolve both key and id rc" "2" "$rc"
assert jq -e '.ok == false and .error.code == "E_USAGE"' <<< "$err_res_both" >/dev/null

# 4. 16 concurrent parallel writers under SQLite BEGIN IMMEDIATE -> 16 intact rows, 16 unique IDs, zero .jsonl/.lock files
pids=()
for i in $(seq 1 16); do
  bp q q-par scratchpad add --kind fact --body "worker-$i" >/dev/null &
  pids+=("$!")
done
for p in "${pids[@]}"; do
  wait "$p"
done
out_par=$(bp q q-par scratchpad read)
assert jq -e '.ok == true and .count == 16 and .active_count == 16 and (([.entries[].id] | unique | length) == 16)' <<< "$out_par" >/dev/null
assert test ! -e .git/bp3/scratchpad
db_rows=$(sqlite3 "$BP3_DB" "SELECT COUNT(*) FROM scratchpad_entries WHERE quest='q-par';")
expect_eq "16 sqlite scratchpad rows" "16" "$db_rows"

# 5. Worktree sharing: add from a git worktree desk, read from main repo and vice versa
git worktree add -q -b wt-sp "$work/wt" HEAD
(cd "$work/wt" && BP3_ROOT="$work/wt" BP3_Q_BIN="$work/repo/g-bin" "$work/repo/bin/bp3" q q-wt scratchpad add --kind decision --key wt-k --body "from worktree" >/dev/null)
out_wt_main=$(bp q q-wt scratchpad read)
assert jq -e '.count == 1 and .entries[0].key == "wt-k" and .entries[0].body == "from worktree"' <<< "$out_wt_main" >/dev/null
bp q q-wt scratchpad add --kind fact --body "from main" >/dev/null
out_wt_sub=$(cd "$work/wt" && BP3_ROOT="$work/wt" BP3_Q_BIN="$work/repo/g-bin" "$work/repo/bin/bp3" q q-wt scratchpad read)
assert jq -e '.count == 2' <<< "$out_wt_sub" >/dev/null

# 6. Git working tree stays completely clean after scratchpad writes
gs=$(git status --short)
expect_eq "git status clean after scratchpad ops" "" "$gs"

# 7. Hard cold-grader brief isolation: brief JSON renders quest.json + context.json and is byte-identical before and after scratchpad writes
mkdir -p docs/quests/q-iso
cat > docs/quests/q-iso/quest.json <<'JSON'
{
  "version": 1,
  "quest": "q-iso",
  "status": "active",
  "title": "Scratchpad Isolation",
  "tldr": "Prove cold-grader briefs never include scratchpad entries.",
  "bump": "patch",
  "chapters": {
    "nodes": [
      {
        "id": "node-a-1",
        "title": "iso",
        "intent": "Verify isolation",
        "output": "a.txt",
        "acceptance": {
          "objective": "Verify scratchpad isolation",
          "prove_by": ["make check-full"],
          "done_when": "brief unchanged"
        }
      }
    ]
  }
}
JSON
cat > context.json <<'JSON'
{
  "version": 1,
  "repo": "scratchpad-fx",
  "summary": "Scratchpad fixture repo book",
  "chapters": {
    "terms": {"terms": [{"name": "quest", "definition": "DAG of nodes"}]},
    "rules": {
      "languages": [{"name": "ocaml", "ext": [".ml"], "files": [], "shebang": [], "runs_in": [], "libs": []}],
      "data": {"ext": [".json"], "files": []},
      "surfaces": {"bp3_cli": ["bp3 q"], "skills": "md", "driven_harnesses": ["agy"], "forbidden_without_signoff": []},
      "rules": [],
      "signoffs": [{"date": "2026-12-02", "who": "owner", "owner_words": "ok", "signed": "stack"}]
    },
    "grading": {
      "title": "Grading",
      "gate": {"command": "make check-full", "notes": "Run full gate."},
      "severity_policy": {"needs_fix_on": ["critical", "major"], "ship_with_followups_on": ["minor"]},
      "rules": [{"id": "run-gate", "severity": "critical", "scope": "code", "enforcement": "grader", "text": "Run full gate."}]
    },
    "claims": {"refresh_days": 90, "dossier": "docs/dossiers/d.md", "claims": [], "lessons": []}
  }
}
JSON
git add docs/quests/q-iso/quest.json context.json
git commit -qm "docs: frame q-iso"
bp q c q-iso --type default >/dev/null
bp q q-iso c node-a-1 --target "iso" >/dev/null
echo work >> a.txt
git add a.txt
git commit -qm "feat: node-a-1 work"
sha_iso=$(git rev-parse HEAD)
bp q q-iso n node-a-1 e handoff --commit "$sha_iso" --reason "ready" >/dev/null
bp q q-iso n node-a-1 brief > "$work/brief-before.json"
assert jq -e '(.brief | contains("Verify scratchpad isolation")) and (.brief | contains("Repo grading rules (context.json#chapters.grading at"))' "$work/brief-before.json" >/dev/null
bp q q-iso scratchpad add --node node-a-1 --kind gotcha --key g-iso --body "SECRET_AUTHOR_HINT_NEVER_LEAK" >/dev/null
bp q q-iso scratchpad add --node node-a-1 --kind handoff --body "SECOND_SECRET_NOTE_FOR_AUTHOR" >/dev/null
bp q q-iso scratchpad add --kind fact --body "QUEST_WIDE_SECRET_FACT" >/dev/null
bp q q-iso n node-a-1 brief > "$work/brief-after.json"
assert cmp -s "$work/brief-before.json" "$work/brief-after.json"
if grep -q "SECRET_AUTHOR_HINT_NEVER_LEAK\|SECOND_SECRET_NOTE_FOR_AUTHOR\|QUEST_WIDE_SECRET_FACT" "$work/brief-after.json"; then
  fail "scratchpad leaked into cold-grader brief!"
fi
checks=$((checks + 1))

printf 'scratchpad tests: ok (%s assertions)\n' "$checks"
