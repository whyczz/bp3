#!/usr/bin/env bash
set -euo pipefail

# Runnable scratch demo for 2026-12-11-red-ink-warden-accuracy
# (Tickets #46, #47, #48). Runs 100% in a fresh mktemp -d sandbox; never touches
# this repo or ~/.local/share/bp3/bp3.sqlite.

ROOT="$(cd "$(dirname "$0")/../../../.." && pwd)"
BP3_BIN="$ROOT/_build/default/src/quest/main.exe"
[ -x "$BP3_BIN" ] || { echo "Build bp3 first: dune build src/quest/main.exe" >&2; exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/bp3-demo-red-ink-warden.XXXXXX")"
cleanup() {
  if [ -n "${WORK:-}" ]; then
    rm -rf -- "$WORK"
  fi
}
trap cleanup EXIT

export BP3_DB="$WORK/bp3.sqlite"
export BP3_DESKS_DIR="$WORK/desks"
export BP3_Q_BIN="$BP3_BIN"
export HOME="$WORK/home"

REPO="$WORK/repo"
AGY_DIR="$WORK/agy"
EMPTY_DIR="$WORK/empty"
mkdir -p "$REPO/bin" "$REPO/plans" "$REPO/docs/quests/2026-12-11-qbase" \
  "$REPO/docs/quests/2026-12-11-qalone" "$REPO/docs/quests/2026-12-11-qforged" \
  "$REPO/docs/maps/m-demo" "$REPO/docs/maps/m-canceled" \
  "$WORK/home" "$AGY_DIR/conv-demo/.system_generated/logs" "$EMPTY_DIR"
cp "$ROOT/bin/bp3" "$REPO/bin/bp3"
cp "$ROOT/plans/default.yaml" "$REPO/plans/default.yaml"

git -C "$REPO" init -q -b master
git -C "$REPO" config user.email "demo@bp3.local"
git -C "$REPO" config user.name "bp3-demo"
echo "init" > "$REPO/app.txt"
git -C "$REPO" add . && git -C "$REPO" commit -qm "chore: init demo repo"

bp() { (cd "$REPO" && BP3_ROOT="$REPO" ./bin/bp3 "$@"); }
iso_of() { date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ; }

bp init-repo --lifecycle alpha --lifecycle-note "demo alpha" >/dev/null
git -C "$REPO" add . && git -C "$REPO" commit -qm "chore: bp3 init-repo"

cat > "$REPO/docs/quests/2026-12-11-qbase/quest.json" <<'EOF'
{
  "version": 1,
  "quest": "2026-12-11-qbase",
  "status": "proposed",
  "date": "2026-12-11",
  "title": "Trade Analyzer Baseline",
  "tldr": "Bloated DuckDB+Parquet baseline ready for Simplifier cut.",
  "bump": "minor",
  "lifecycle": "alpha",
  "chapters": {
    "shape": {
      "problem": "Build 6-dim DuckDB statistical factory with parquet export",
      "goal": "Analyze trades with DuckDB, Parquet, and --emit-desk",
      "success_picture": ["DuckDB rollup table", "Parquet archive export"]
    },
    "scope": {
      "in": ["duckdb ingest", "parquet export", "emit desk flag"],
      "out": ["gui"]
    },
    "contract": {
      "inputs": ["--emit-desk", "--out", "--db"],
      "outputs": ["parquet table", "rollup json"],
      "error_codes": ["E_DUCKDB", "E_PARQUET", "E_EMIT", "E_BAD_SQL"]
    },
    "nodes": [
      {"id": "node-b-1", "title": "B1", "tldr": "Implement core trade analyzer.", "kind": "code", "lane": "micro", "intent": "i", "output": "app.txt", "acceptance": {"objective": "o", "prove_by": ["p"], "done_when": "d"}}
    ]
  }
}
EOF
jq '.quest = "2026-12-11-qalone"' "$REPO/docs/quests/2026-12-11-qbase/quest.json" > "$REPO/docs/quests/2026-12-11-qalone/quest.json"
jq '.quest = "2026-12-11-qforged"' "$REPO/docs/quests/2026-12-11-qbase/quest.json" > "$REPO/docs/quests/2026-12-11-qforged/quest.json"

cat > "$REPO/docs/maps/m-demo/map.json" <<'EOF'
{
  "version": 1,
  "id": "m-demo",
  "title": "Demo Map",
  "tldr": "Map with one downstream dependent on qbase.",
  "context": "Demo.",
  "status": "active",
  "tracks": [{"id": "t1", "title": "Track 1"}],
  "quests": [
    {"slug": "2026-12-11-qbase", "track": "t1", "summary": "Base", "owns": ["src/a/**"]},
    {"slug": "2026-12-11-qdown", "track": "t1", "summary": "Downstream", "depends_on": ["2026-12-11-qbase"], "owns": ["src/b/**"]}
  ]
}
EOF
cat > "$REPO/docs/maps/m-canceled/map.json" <<'EOF'
{
  "version": 1,
  "id": "m-canceled",
  "title": "Canceled Map",
  "tldr": "Canceled map must be skipped.",
  "context": "Canceled.",
  "status": "canceled",
  "tracks": [{"id": "t1", "title": "Track 1"}],
  "quests": [
    {"slug": "2026-12-11-qbase", "track": "t1", "summary": "Base", "owns": ["src/a/**"]},
    {"slug": "2026-12-11-qghost", "track": "t1", "summary": "Ghost", "depends_on": ["2026-12-11-qbase"], "owns": ["src/g/**"]}
  ]
}
EOF
git -C "$REPO" add docs && git -C "$REPO" commit -qm "docs: frame demo quests and maps"

echo "=== 1. Ticket #46: bp3 red-ink start --quest surfaces derived downstream_dependents[] ==="
START_BASE="$(BP3_SESSION_ID=conv-demo bp red-ink start --quest 2026-12-11-qbase)"
echo "qbase downstream_dependents: $(jq -c '.downstream_dependents' <<< "$START_BASE")"
jq -e '.ok == true and .downstream_dependents == ["m-demo:2026-12-11-qdown"]' <<< "$START_BASE" >/dev/null

START_ALONE="$(bp red-ink start --quest 2026-12-11-qalone)"
echo "qalone downstream_dependents: $(jq -c '.downstream_dependents' <<< "$START_ALONE")"
jq -e '.ok == true and .downstream_dependents == []' <<< "$START_ALONE" >/dev/null
bp red-ink finish 2026-12-11-qalone --cancel >/dev/null

echo ""
echo "=== 2. Tickets #47 & #48: shrinking Simplifier cut -> Minor [simplification-cut] + mid-walk /auto-red-ink across /compact ==="
BP3_SESSION_ID=conv-demo bp red-ink advance 2026-12-11-qbase --owner-quote "shape ok initially" >/dev/null
BP3_SESSION_ID=conv-demo bp red-ink back 2026-12-11-qbase --to shape --reason "cut duckdb and parquet" >/dev/null
cat > "$REPO/docs/quests/2026-12-11-qbase/quest.red-ink.json" <<'EOF'
{
  "version": 1,
  "quest": "2026-12-11-qbase",
  "status": "proposed",
  "date": "2026-12-11",
  "title": "Trade Analyzer Simplified",
  "tldr": "Read-only SQLite viewer after Simplifier cut.",
  "bump": "minor",
  "lifecycle": "alpha",
  "chapters": {
    "shape": {
      "problem": "Read-only SQLite trade viewer",
      "goal": "Inspect trades directly from SQLite",
      "success_picture": ["SQLite rollup view"]
    },
    "scope": {
      "in": ["sqlite rollup"],
      "out": ["gui", "duckdb", "parquet", "--emit-desk", "--out"]
    },
    "contract": {
      "inputs": ["--db"],
      "outputs": ["rollup json"],
      "error_codes": ["E_BAD_SQL"]
    },
    "decisions": [
      {"topic": "simplifier", "before": "duckdb", "after": "sqlite", "owner_words": "cut duckdb", "date": "2026-12-11"}
    ],
    "nodes": [
      {"id": "node-b-1", "title": "B1", "tldr": "Implement core trade analyzer.", "kind": "code", "lane": "micro", "intent": "i", "output": "app.txt", "acceptance": {"objective": "o", "prove_by": ["p"], "done_when": "d"}}
    ]
  }
}
EOF
DELEG="can we auto red ink the rest? this should be straightforward"
BP3_SESSION_ID=conv-demo bp red-ink advance 2026-12-11-qbase --owner-quote "lgtm shrunk shape" >/dev/null
BP3_SESSION_ID=conv-demo bp red-ink advance 2026-12-11-qbase --owner-quote "lgtm output" >/dev/null
for _i in 1 2 3 4 5 6 7 8; do
  BP3_SESSION_ID=conv-demo bp red-ink advance 2026-12-11-qbase --owner-quote "$DELEG" >/dev/null
done

T_BASE="$(date -u +%s)"
T_S0=$((T_BASE - 900))
for seq_idx in $(seq 1 13); do
  TS_I="$(iso_of $((T_S0 + seq_idx * 10)))"
  sqlite3 "$BP3_DB" "UPDATE red_ink_events SET ts='$TS_I' WHERE target_slug='2026-12-11-qbase' AND seq=$seq_idx;"
done
REPO_ID="$(sqlite3 "$BP3_DB" "SELECT repo_id FROM red_ink_events LIMIT 1;")"
sqlite3 "$BP3_DB" "INSERT INTO quest_sessions (repo_id, quest, session_id, harness, first_seen_at, last_seen_at, phases_json) VALUES
  ($REPO_ID, '2026-12-11-qbase', 'conv-demo', 'agy', '$(iso_of "$T_BASE")', '$(iso_of $((T_BASE + 30)))', '[{\"phase\":\"induct\",\"ts\":$T_BASE}]');"
cat > "$AGY_DIR/conv-demo/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((T_S0 + 15)))","content":"<USER_REQUEST>\nshape ok initially\n</USER_REQUEST>"}
{"step_index":2,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((T_S0 + 35)))","content":"<USER_REQUEST>\nlgtm shrunk shape\n</USER_REQUEST>"}
{"step_index":3,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((T_S0 + 45)))","content":"<USER_REQUEST>\nlgtm output\n</USER_REQUEST>"}
{"step_index":4,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((T_S0 + 55)))","content":"<USER_REQUEST>\n$DELEG\n</USER_REQUEST>"}
{"step_index":5,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((T_BASE - 60)))","content":"<USER_REQUEST>\n/compact\n</USER_REQUEST>"}
{"step_index":6,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of "$T_BASE")","content":"<USER_REQUEST>\n/induct-yolo 2026-12-11-qbase\n</USER_REQUEST>"}
EOF

W_SIMP="$(bp warden 2026-12-11-qbase --dir "$EMPTY_DIR" --pi-dir "$EMPTY_DIR" --agy-dir "$AGY_DIR")"
echo "qbase findings: $(jq -c '[.findings[] | {rule, severity, observed}]' <<< "$W_SIMP")"
jq -e 'any(.findings[]; .rule == "red_ink_baseline_rewrite" and .severity == "minor" and (.observed | contains("[simplification-cut]")))' <<< "$W_SIMP" >/dev/null
jq -e 'any(.findings[]; .rule == "red_ink_slice_thrash" and .severity == "minor" and (.observed | contains("[simplification-cut]")))' <<< "$W_SIMP" >/dev/null
jq -e 'all(.findings[]; .rule != "red_ink_lgtm_unverified")' <<< "$W_SIMP" >/dev/null

echo ""
echo "=== 3. Anti-forgery refusal: forged auto-red-ink quote never spoken by owner still fires Major ==="
mkdir -p "$AGY_DIR/conv-forged/.system_generated/logs"
BP3_SESSION_ID=conv-forged bp red-ink start --quest 2026-12-11-qforged >/dev/null
BP3_SESSION_ID=conv-forged bp red-ink advance 2026-12-11-qforged --owner-quote "auto-red-ink everything" >/dev/null
cat > "$AGY_DIR/conv-forged/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of "$T_BASE")","content":"<USER_REQUEST>\n/red-ink 2026-12-11-qforged\n</USER_REQUEST>"}
EOF
W_FORGED="$(bp warden 2026-12-11-qforged --dir "$EMPTY_DIR" --pi-dir "$EMPTY_DIR" --agy-dir "$AGY_DIR")"
echo "qforged findings: $(jq -c '[.findings[] | {rule, severity, observed}]' <<< "$W_FORGED")"
jq -e 'any(.findings[]; .rule == "red_ink_lgtm_unverified" and .severity == "major")' <<< "$W_FORGED" >/dev/null

echo ""
echo "demo: ok"
