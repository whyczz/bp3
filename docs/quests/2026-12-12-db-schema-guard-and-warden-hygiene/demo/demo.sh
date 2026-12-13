#!/usr/bin/env bash
set -euo pipefail

# Scratch sandbox demo for 2026-12-12-db-schema-guard-and-warden-hygiene.
# Exercises: cold Pi grader/pass subagent filtering in warden human-log
# (--session latest + explicit cold session), E_DB_CORRUPT preservation in
# bp3 db check, and unified compaction checkpoints in skills/induct-quest/SKILL.md.
# Never touches this repo's live state.

repo_root=$(cd "$(dirname "$0")/../../../.." && pwd)
bp3="$repo_root/bin/bp3"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

export BP3_DB="$work/bp3.sqlite"
export BP3_DESKS_DIR="$work/desks"

echo "==> 1. Cold Pi grader/pass subagents skipped by warden human-log --session latest"
mkdir -p "$work/empty" "$work/pi" "$work/repo"
git -C "$work/repo" init -q -b master
git -C "$work/repo" config user.email "demo@example.com"
git -C "$work/repo" config user.name "Demo"
printf '{"version":1,"repo":"demo","lifecycle":"alpha"}\n' > "$work/repo/backpack.json"
git -C "$work/repo" add backpack.json
git -C "$work/repo" commit -qm "init"

cat > "$work/pi/2026-12-12T10-00-00Z_human-1.jsonl" <<'EOF'
{"type":"session","version":3,"id":"human-1","timestamp":"2026-12-12T10:00:00.000Z","cwd":"/tmp"}
{"type":"message","id":"m1","timestamp":"2026-12-12T10:00:05.000Z","message":{"role":"user","content":[{"type":"text","text":"induct my-quest"}]}}
{"type":"message","id":"m2","timestamp":"2026-12-12T10:00:10.000Z","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"text","text":"ok"}],"usage":{"input":10,"output":5,"cacheRead":0,"cacheWrite":0,"totalTokens":15}}}
EOF
cat > "$work/pi/2026-12-12T10-05-00Z_cold-grade.jsonl" <<'EOF'
{"type":"session","version":3,"id":"cold-grade","timestamp":"2026-12-12T10:05:00.000Z","cwd":"/tmp"}
{"type":"message","id":"m1","timestamp":"2026-12-12T10:05:05.000Z","message":{"role":"user","content":[{"type":"text","text":"Grade node-1 [correctness] at abc1234 (full SHA abc1234567) in quest my-quest, cycle 1."}]}}
EOF
cat > "$work/pi/2026-12-12T10-06-00Z_cold-pass.jsonl" <<'EOF'
{"type":"session","version":3,"id":"cold-pass","timestamp":"2026-12-12T10:06:00.000Z","cwd":"/tmp"}
{"type":"message","id":"m1","timestamp":"2026-12-12T10:06:05.000Z","message":{"role":"user","content":[{"type":"text","text":"Pass quest/exit [red-chair] (quest my-quest)"}]}}
EOF
touch -t 202612121000 "$work/pi/2026-12-12T10-00-00Z_human-1.jsonl"
touch -t 202612121005 "$work/pi/2026-12-12T10-05-00Z_cold-grade.jsonl"
touch -t 202612121006 "$work/pi/2026-12-12T10-06-00Z_cold-pass.jsonl"

latest_out=$(cd "$work/repo" && env -u BP3_ROOT "$bp3" warden human-log --session latest --dir "$work/empty" --pi-dir "$work/pi" --agy-dir "$work/empty")
echo "$latest_out" | jq '{ok, session_id, sessions, interactions_count: (.interactions | length)}'
echo "$latest_out" | jq -e '.ok == true and .session_id == "human-1" and .sessions == ["human-1"] and (.interactions | length) == 1' >/dev/null

cold_out=$(cd "$work/repo" && env -u BP3_ROOT "$bp3" warden human-log --session cold-grade --dir "$work/empty" --pi-dir "$work/pi" --agy-dir "$work/empty")
echo "$cold_out" | jq '{ok, session_id, sessions, interactions_count: (.interactions | length)}'
echo "$cold_out" | jq -e '.ok == true and .sessions == [] and (.interactions | length) == 0' >/dev/null

echo "==> 2. Refusal path: bp3 db check preserves E_DB_CORRUPT on corrupt SQLite file"
printf 'not a sqlite db' > "$work/corrupt.sqlite"
if corrupt_out=$(BP3_DB="$work/corrupt.sqlite" "$bp3" db check); then
  echo "expected E_DB_CORRUPT, got pass: $corrupt_out" >&2
  exit 1
fi
echo "$corrupt_out" | jq '{ok, code: .error.code}'
echo "$corrupt_out" | jq -e '.ok == false and .error.code == "E_DB_CORRUPT"' >/dev/null

echo "==> 3. Unified compaction checkpoints in skills/induct-quest/SKILL.md"
grep -n 'Pre-flight & boundary compaction\|/red-chair\|node_fin' "$repo_root/skills/induct-quest/SKILL.md" | head -n 5
echo "demo: ok"
