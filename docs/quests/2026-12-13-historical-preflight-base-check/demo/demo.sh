#!/usr/bin/env bash
# Runnable scratch demo for quest 2026-12-13-historical-preflight-base-check (#97).
# Runs entirely inside mktemp -d with an isolated BP3_DB; never mutates repo state.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/../../../.." && pwd)
BP3_BIN="$REPO_ROOT/_build/default/src/quest/main.exe"
if [ ! -x "$BP3_BIN" ]; then
  echo "ERROR: built binary missing at $BP3_BIN; run 'dune build src/quest/main.exe' first." >&2
  exit 1
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/repo/bin" "$TMP/repo/plans" "$TMP/repo/legacy_dir" "$TMP/repo/docs/quests/pf-reloc"
cp "$REPO_ROOT/bin/bp3" "$TMP/repo/bin/"
cp "$REPO_ROOT"/plans/*.yaml "$TMP/repo/plans/"

cd "$TMP/repo"
git init -q -b master
git config user.email demo@bp3.local
git config user.name "bp3 demo"
printf '{"version":1,"repo":"demo-97","lifecycle":"alpha","execution":{"gate":"true"}}\n' > backpack.json
printf 'let profile = 1\n' > market_profile.ml
printf 'let view = 2\n' > terminal_view.ml
printf 'let disk = 3\n' > terminal_disk.ml
printf 'let inside = 4\n' > legacy_dir/inside.ml
cat > docs/quests/pf-reloc/quest.json <<'JSON'
{
  "version": 1,
  "quest": "pf-reloc",
  "status": "proposed",
  "date": "2026-12-13",
  "title": "Relocate Terminal Modules",
  "tldr": "Move researched modules into terminal/ without breaking immutable quest checks.",
  "bump": "patch",
  "lifecycle": "alpha",
  "chapters": {
    "shape": {
      "problem": "Flat terminal files.",
      "goal": "Move modules under terminal/.",
      "demo": ["$ bp3 q check pf-reloc"],
      "success_picture": ["Moves pass q check without editing quest.json."],
      "preflight_research": {
        "mode": "full",
        "summary": "Audited market_profile, terminal_view, and terminal_disk.",
        "files_read": ["market_profile.ml", "./terminal_view.ml", "././terminal_disk.ml"],
        "sota_refs": [{"source": "https://git-scm.com/docs/git-cat-file", "takeaway": "Pin checks to base commit blobs."}]
      }
    },
    "scope": {"in": ["terminal/"], "out": ["unrelated"]},
    "design": {
      "summary": "Relocate into terminal/.",
      "layout": ["terminal/"],
      "names": ["reloc"],
      "concepts": ["pinned base"],
      "alternatives_considered": [{"option": "edit quest.json", "why_rejected": "immutable"}]
    },
    "nodes": [
      {
        "id": "node-reloc-1-move",
        "title": "Relocate terminal modules",
        "tldr": "Move market profile and terminal files under terminal/.",
        "kind": "code",
        "lane": "standard",
        "intent": "move files",
        "output": "terminal/display.ml",
        "acceptance": {"objective": "moved", "prove_by": ["make check"], "done_when": "green"}
      }
    ]
  }
}
JSON
git add -A && git commit -qm "base: modules and pf-reloc quest"
BASE_SHA=$(git rev-parse HEAD)

export BP3_DESKS_DIR="$TMP/desks"
export BP3_DB="$TMP/bp3.sqlite"
export BP3_HARNESS=agy BP3_MODEL=demo-model

bp() { env -u BP3_ROOT BP3_Q_BIN="$BP3_BIN" ./bin/bp3 "$@"; }

echo "=== 1. Create quest (schema stays v5) & record base commit SHA ==="
bp q c pf-reloc --file docs/quests/pf-reloc/quest.json | jq '{ok, quest, state}'
SCHEMA_VER=$(sqlite3 "$BP3_DB" "PRAGMA user_version;")
CREATE_SHA=$(sqlite3 "$BP3_DB" "SELECT commit_sha FROM ledger_events WHERE quest = 'pf-reloc' AND node = '' AND edge = 'create';")
echo "schema_version=$SCHEMA_VER create.commit_sha=$CREATE_SHA"
[ "$SCHEMA_VER" = "5" ]
[ "$CREATE_SHA" = "$BASE_SHA" ]

echo ""
echo "=== 2. Planned git mv of all researched modules -> bp3 q check STILL passes ==="
mkdir -p terminal
git mv market_profile.ml terminal/display.ml
git mv terminal_view.ml terminal/view.ml
git mv terminal_disk.ml terminal/disk.ml
git commit -qm "feat: relocate terminal modules"
out_moved=$(bp q check pf-reloc --format json)
echo "$out_moved" | jq '{ok, quest, counts}'
[ "$(jq -r '.ok' <<< "$out_moved")" = "true" ]

echo ""
echo "=== 3. Historical pre-fix NULL create.commit_sha -> passes via quest.json intro commit ==="
sqlite3 "$BP3_DB" "UPDATE ledger_events SET commit_sha = NULL WHERE quest = 'pf-reloc' AND node = '' AND edge = 'create';"
out_hist=$(bp q check pf-reloc --format json)
echo "$out_hist" | jq '{stage: "historical NULL create.commit_sha", ok, counts}'
[ "$(jq -r '.ok' <<< "$out_hist")" = "true" ]

echo ""
echo "=== 4. Refusal paths: missing file, directories (live & base tree), unsafe paths, invalid --base ==="
mkdir -p docs/quests/pf-bad docs/quests/pf-bad-base
cat > docs/quests/pf-bad/quest.json <<'JSON'
{"version":1,"quest":"pf-bad","status":"proposed","date":"2026-12-13","title":"Bad","tldr":"Verify refusal paths.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","demo":["d"],"preflight_research":{"mode":"full","summary":"s","files_read":["never_existed.ml","terminal","legacy_dir",".","./","terminal//display.ml"],"sota_refs":[{"source":"https://example.com","takeaway":"t"}]}},"nodes":[{"id":"node-bad-1-check","title":"Bad check","tldr":"Verify missing, directory, and unsafe paths fail.","kind":"code","lane":"micro","intent":"i","output":"a.ml","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
JSON
bp q c pf-bad --file docs/quests/pf-bad/quest.json --base "$BASE_SHA" >/dev/null
git rm -rqf legacy_dir && git commit -qm "rm legacy_dir so base-tree check runs"
rc=0; out_bad=$(bp q check pf-bad --format json) || rc=$?
echo "$out_bad" | jq '{rc: '"$rc"', ok, counts, failed_paths: [.findings[].evidence]}'
[ "$rc" -eq 1 ]
[ "$(jq -r '.counts.major' <<< "$out_bad")" = "6" ]

cat > docs/quests/pf-bad-base/quest.json <<'JSON'
{"version":1,"quest":"pf-bad-base","status":"proposed","date":"2026-12-13","title":"BadBase","tldr":"Verify invalid --base fails before SQLite write.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"preflight_research":{"mode":"waived","reason":"micro test"}},"nodes":[{"id":"node-bb-1-check","title":"BadBase","tldr":"Verify invalid --base refuses.","kind":"code","lane":"micro","intent":"i","output":"a.ml","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
JSON
rc_bb=0; out_bb=$(bp q c pf-bad-base --file docs/quests/pf-bad-base/quest.json --base nonexistent-ref 2>&1) || rc_bb=$?
echo "$out_bb" | jq '{rc: '"$rc_bb"', ok, code: .error.code}'
[ "$rc_bb" -eq 2 ]
[ "$(jq -r '.error.code' <<< "$out_bb")" = "E_NOT_FOUND" ]
[ "$(sqlite3 "$BP3_DB" "SELECT COUNT(*) FROM quests WHERE slug = 'pf-bad-base';")" = "0" ]

echo ""
echo "demo: ALL CHECKS PASSED"
