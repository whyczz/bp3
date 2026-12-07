#!/usr/bin/env bash
set -euo pipefail

# Runnable scratch demo for 2026-12-07-warden-accuracy-and-desk-prune (Ticket #37).
# Runs 100% in a fresh mktemp -d sandbox; never touches this repo or ~/.local/share/bp3/bp3.sqlite.

ROOT="$(cd "$(dirname "$0")/../../../.." && pwd)"
BP3_BIN="$ROOT/_build/default/src/quest/main.exe"
[ -x "$BP3_BIN" ] || { echo "Build bp3 first: dune build src/quest/main.exe" >&2; exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/bp3-demo-t37.XXXXXX")"
cleanup() {
  chmod -R u+w "$WORK" 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT

export BP3_DB="$WORK/bp3.sqlite"
export BP3_DESKS_DIR="$WORK/desks"
export BP3_Q_BIN="$BP3_BIN"

REPO="$WORK/repo"
mkdir -p "$REPO/bin" "$REPO/plans" "$REPO/docs/quests"
cp "$ROOT/bin/bp3" "$REPO/bin/bp3"
cp "$ROOT/plans/default.yaml" "$REPO/plans/default.yaml"

git -C "$REPO" init -q -b master
git -C "$REPO" config user.email "demo@bp3.local"
git -C "$REPO" config user.name "bp3-demo"
cat > "$REPO/backpack.json" <<'EOF'
{"version":1,"repo":"demo","lifecycle":"alpha","lifecycle_note":"demo"}
EOF
echo "init" > "$REPO/app.txt"
git -C "$REPO" add . && git -C "$REPO" commit -qm "chore: init demo repo"

bp() { (cd "$REPO" && BP3_ROOT="$REPO" ./bin/bp3 "$@"); }
iso_of() { date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ; }

echo "=== 1. Multi-quest shared session partitioning (warden.1) ==="
mkdir -p "$REPO/docs/quests/2026-12-04-alpha" "$REPO/docs/quests/2026-12-05-beta"
cat > "$REPO/docs/quests/2026-12-04-alpha/quest.json" <<'EOF'
{"version":1,"quest":"2026-12-04-alpha","status":"proposed","date":"2026-12-04","title":"Alpha","tldr":"Alpha quest.","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"node-a-1","title":"A1","tldr":"Land alpha code node cleanly.","kind":"code","lane":"micro","intent":"i","output":"app.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
cat > "$REPO/docs/quests/2026-12-05-beta/quest.json" <<'EOF'
{"version":1,"quest":"2026-12-05-beta","status":"proposed","date":"2026-12-05","title":"Beta","tldr":"Beta quest.","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"node-b-1","title":"B1","tldr":"Land beta code node cleanly.","kind":"code","lane":"micro","intent":"i","output":"app.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
git -C "$REPO" add . && git -C "$REPO" commit -qm "docs: frame alpha and beta"
bp q c 2026-12-04-alpha --file docs/quests/2026-12-04-alpha/quest.json >/dev/null
echo "alpha" >> "$REPO/app.txt" && git -C "$REPO" add app.txt && git -C "$REPO" commit -qm "feat: alpha"
SHA_A="$(git -C "$REPO" rev-parse HEAD)"
bp q 2026-12-04-alpha n node-a-1 e handoff --commit "$SHA_A" --reason "a1" >/dev/null
bp q 2026-12-04-alpha n node-a-1 e grade --verdict ship --reason "clean" >/dev/null

T0="$(date -u +%s)"
T_Q2=$((T0 + 300))
T_FIN=$((T0 + 600))
REPO_ID="$(sqlite3 "$BP3_DB" "SELECT repo_id FROM repos LIMIT 1;")"
sqlite3 "$BP3_DB" "INSERT INTO quest_sessions (repo_id, quest, session_id, harness, first_seen_at, last_seen_at, phases_json) VALUES
  ($REPO_ID, '2026-12-04-alpha', 'conv-demo', 'agy', '$(iso_of "$T0")', '$(iso_of "$T_FIN")', '[{\"phase\":\"induct\",\"ts\":$T0},{\"phase\":\"fin\",\"ts\":$T_FIN}]'),
  ($REPO_ID, '2026-12-05-beta',  'conv-demo', 'agy', '$(iso_of "$T_Q2")', '$(iso_of $((T_Q2 + 60)))', '[{\"phase\":\"red-ink\",\"ts\":$T_Q2}]');"

AGY_DIR="$WORK/agy"
mkdir -p "$AGY_DIR/conv-demo/.system_generated/logs"
cat > "$AGY_DIR/conv-demo/.system_generated/logs/transcript.jsonl" <<EOF
{"step_index":10,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of "$T0")","content":"<USER_REQUEST>\n/induct 2026-12-04-alpha\n</USER_REQUEST>"}
{"step_index":20,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((T0 + 20)))","content":"<USER_REQUEST>\nalpha looks good\n</USER_REQUEST>"}
{"step_index":764,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of "$T_Q2")","content":"<USER_REQUEST>\nlet's red-ink beta\n</USER_REQUEST>"}
{"step_index":765,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"$(iso_of $((T_Q2 + 5)))","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bp3 red-ink start --quest 2026-12-05-beta\""}}]}
{"step_index":852,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of $((T_Q2 + 40)))","content":"<USER_REQUEST>\nship beta plan\n</USER_REQUEST>"}
{"step_index":860,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"$(iso_of "$T_FIN")","content":"<USER_REQUEST>\n/warden 2026-12-04-alpha\n</USER_REQUEST>"}
EOF
mkdir -p "$WORK/empty"
HL_A="$(bp warden human-log 2026-12-04-alpha --dir "$WORK/empty" --pi-dir "$WORK/empty" --agy-dir "$AGY_DIR")"
HL_B="$(bp warden human-log 2026-12-05-beta  --dir "$WORK/empty" --pi-dir "$WORK/empty" --agy-dir "$AGY_DIR")"
echo "alpha steps: $(echo "$HL_A" | jq -c '[.interactions[].step]')"
echo "beta  steps: $(echo "$HL_B" | jq -c '[.interactions[].step]')"
echo "$HL_A" | jq -e '[.interactions[].step] == [10, 20, 860]' >/dev/null
echo "$HL_B" | jq -e '[.interactions[].step] == [764, 852]' >/dev/null

echo ""
echo "=== 2. Human-gate dogfood fix (Minor) vs post-goal_fin bugfix (Major) (warden.2) ==="
mkdir -p "$REPO/docs/quests/2026-12-07-gate"
cat > "$REPO/docs/quests/2026-12-07-gate/quest.json" <<'EOF'
{"version":1,"quest":"2026-12-07-gate","status":"proposed","date":"2026-12-07","title":"GateDemo","tldr":"Demo gate commit split.","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"node-g-1","title":"G1","tldr":"Land primary code implementation.","kind":"code","lane":"micro","intent":"i","output":"app.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}},{"id":"node-g-2","title":"G2","tldr":"Owner live dogfood approval gate.","kind":"human-gate","lane":"micro","depends_on":["node-g-1"],"intent":"i","output":"approval","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
git -C "$REPO" add . && git -C "$REPO" commit -qm "docs: frame gate demo"
bp q c 2026-12-07-gate --file docs/quests/2026-12-07-gate/quest.json >/dev/null
git -C "$REPO" checkout -qb quest/2026-12-07-gate
echo "g1" >> "$REPO/app.txt" && git -C "$REPO" add app.txt && git -C "$REPO" commit -qm "feat: g1"
SHA_G1="$(git -C "$REPO" rev-parse HEAD)"
bp q 2026-12-07-gate n node-g-1 e handoff --commit "$SHA_G1" --reason "g1" >/dev/null
bp q 2026-12-07-gate n node-g-1 e grade --verdict ship --reason "ok" >/dev/null
echo "dogfood-tweak" >> "$REPO/app.txt" && git -C "$REPO" add app.txt && git -C "$REPO" commit -qm "fix: live dogfood tweak"
BP3_DECIDER=human bp q 2026-12-07-gate n node-g-2 e approve --reason "dogfood ok" >/dev/null
W_GATE="$(bp warden 2026-12-07-gate --no-sessions)"
echo "before post-goal_fin hotfix: $(echo "$W_GATE" | jq -c '[.findings[] | {rule, severity, observed}]')"
echo "$W_GATE" | jq -e 'any(.findings[]; .rule == "human_gate_fix" and .severity == "minor") and all(.findings[]; .rule != "post_land_bugfix")' >/dev/null

T_POST=$(( $(date -u +%s) + 60 ))
echo "hotfix" >> "$REPO/app.txt" && git -C "$REPO" add app.txt && GIT_COMMITTER_DATE="@$T_POST +0000" git -C "$REPO" commit -qm "fix: post-goal_fin hotfix"
W_BOTH="$(bp warden 2026-12-07-gate --no-sessions)"
echo "after  post-goal_fin hotfix: $(echo "$W_BOTH" | jq -c '[.findings[] | {rule, severity, observed}]')"
echo "$W_BOTH" | jq -e 'any(.findings[]; .rule == "human_gate_fix" and .severity == "minor") and any(.findings[]; .rule == "post_land_bugfix" and .severity == "major")' >/dev/null
git -C "$REPO" checkout -q master

echo ""
echo "=== 3. bp3 harness desk prune EPERM warning & recovery (desk.1) ==="
DESK_PATH="$(bp harness desk prepare --quest demoprune | jq -r '.path')"
mv "$DESK_PATH" "$WORK/moved-demoprune"
chmod 555 "$REPO/.git/worktrees/demoprune" "$REPO/.git/worktrees"
PRUNE_WARN="$(bp harness desk prune)"
chmod 755 "$REPO/.git/worktrees" "$REPO/.git/worktrees/demoprune"
echo "prune under EPERM: $(echo "$PRUNE_WARN" | jq -c '{ok, warnings}')"
echo "$PRUNE_WARN" | jq -e '.ok == true and .warnings[0].code == "W_WORKTREE_PRUNE_FAILED" and (.warnings[0].stale_desks | length) >= 1' >/dev/null
PRUNE_OK="$(bp harness desk prune)"
echo "prune after chmod: $(echo "$PRUNE_OK" | jq -c '{ok, has_warnings: has("warnings")}')"
echo "$PRUNE_OK" | jq -e '.ok == true and (has("warnings") | not)' >/dev/null

echo ""
echo "demo: ok"
