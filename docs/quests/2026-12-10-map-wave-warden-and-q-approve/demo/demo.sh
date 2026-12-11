#!/usr/bin/env bash
set -euo pipefail

# Runnable scratch demo for 2026-12-10-map-wave-warden-and-q-approve
# (Tickets #44, #45). Runs 100% in a fresh mktemp -d sandbox; never touches
# this repo or ~/.local/share/bp3/bp3.sqlite.

ROOT="$(cd "$(dirname "$0")/../../../.." && pwd)"
BP3_BIN="$ROOT/_build/default/src/quest/main.exe"
[ -x "$BP3_BIN" ] || { echo "Build bp3 first: dune build src/quest/main.exe" >&2; exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/bp3-demo-map-wave-approve.XXXXXX")"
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
mkdir -p "$REPO/bin" "$REPO/plans" "$REPO/docs/quests" "$REPO/docs/maps" "$WORK/home" "$WORK/outside-git"
cp "$ROOT/bin/bp3" "$REPO/bin/bp3"
cp "$ROOT/plans/default.yaml" "$REPO/plans/default.yaml"

git -C "$REPO" init -q -b master
git -C "$REPO" config user.email "demo@bp3.local"
git -C "$REPO" config user.name "bp3-demo"
echo "init" > "$REPO/app.txt"
git -C "$REPO" add . && git -C "$REPO" commit -qm "chore: init demo repo"

bp() { (cd "$REPO" && BP3_ROOT="$REPO" ./bin/bp3 "$@"); }

bp init-repo --lifecycle alpha --lifecycle-note "demo alpha" >/dev/null
git -C "$REPO" add . && git -C "$REPO" commit -qm "chore: bp3 init-repo"

echo "=== 1. Map-wave Warden exemption (Tickets #44, #45): disjoint Wave 1 clears multi_active_quest ==="
mkdir -p "$REPO/docs/maps/wave-ok" "$REPO/docs/maps/wave-bad" \
  "$REPO/docs/quests/2026-12-10-q1" "$REPO/docs/quests/2026-12-10-q2"
printf '{"version":1,"quest":"2026-12-10-q1","status":"proposed","date":"2026-12-10","title":"Q1","tldr":"Track 1","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"code","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}\n' > "$REPO/docs/quests/2026-12-10-q1/quest.json"
printf '{"version":1,"quest":"2026-12-10-q2","status":"proposed","date":"2026-12-10","title":"Q2","tldr":"Track 2","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"code","intent":"i","output":"b.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}\n' > "$REPO/docs/quests/2026-12-10-q2/quest.json"
cat > "$REPO/docs/maps/wave-ok/map.json" <<'EOF'
{
  "version": 1,
  "id": "wave-ok",
  "title": "Disjoint Parallel Wave",
  "tldr": "Two disjoint Wave 1 quests sharing allowlisted dune.",
  "context": "Demo map.",
  "status": "proposed",
  "overlap_files": ["dune"],
  "tracks": [{"id": "t1", "title": "T1"}, {"id": "t2", "title": "T2"}],
  "quests": [
    {"slug": "2026-12-10-q1", "track": "t1", "summary": "Q1", "owns": ["src/a/**", "dune"]},
    {"slug": "2026-12-10-q2", "track": "t2", "summary": "Q2", "owns": ["src/b/**", "dune"]}
  ]
}
EOF
cat > "$REPO/docs/maps/wave-bad/map.json" <<'EOF'
{
  "version": 1,
  "id": "wave-bad",
  "title": "Overlapping Wave",
  "tldr": "Two overlapping Wave 1 quests.",
  "context": "Negative demo map.",
  "status": "proposed",
  "tracks": [{"id": "t1", "title": "T1"}, {"id": "t2", "title": "T2"}],
  "quests": [
    {"slug": "2026-12-10-q1", "track": "t1", "summary": "Q1", "owns": ["src/shared/**"]},
    {"slug": "2026-12-10-q2", "track": "t2", "summary": "Q2", "owns": ["src/shared/core.ml"]}
  ]
}
EOF
git -C "$REPO" add docs && git -C "$REPO" commit -qm "docs: frame demo maps and quests"

bp map start wave-ok >/dev/null
bp q c 2026-12-10-q1 --file docs/quests/2026-12-10-q1/quest.json >/dev/null
bp q c 2026-12-10-q2 --file docs/quests/2026-12-10-q2/quest.json >/dev/null

W_OK="$(bp warden 2026-12-10-q1 --no-sessions)"
echo "disjoint Wave 1 findings: $(jq -c '.findings' <<< "$W_OK")"
jq -e '.ok == true and .counts.total == 0' <<< "$W_OK" >/dev/null

echo ""
echo "=== 2. Refusal + recovery: rogue active quest fires multi_active_quest, canceling clears ==="
bp q c 2026-12-10-qrogue --type default >/dev/null
W_ROGUE="$(bp warden 2026-12-10-q1 --no-sessions)"
echo "wave + rogue findings: $(jq -c '[.findings[] | {rule, severity, observed}]' <<< "$W_ROGUE")"
jq -e 'any(.findings[]; .rule == "multi_active_quest" and .severity == "major" and .observed == "3 active quests (2 independent units)")' <<< "$W_ROGUE" >/dev/null

bp q d 2026-12-10-qrogue --reason "cancel rogue" >/dev/null
W_REC="$(bp warden 2026-12-10-q1 --no-sessions)"
echo "recovered after rogue cancel: $(jq -c '.counts' <<< "$W_REC")"
jq -e '.counts.total == 0' <<< "$W_REC" >/dev/null

bp map cancel wave-ok --reason "switch to overlap map" >/dev/null
bp map start wave-bad >/dev/null
W_BAD="$(bp warden 2026-12-10-q1 --no-sessions)"
echo "overlapping owns[] findings: $(jq -c '[.findings[] | {rule, severity, observed}]' <<< "$W_BAD")"
jq -e 'any(.findings[]; .rule == "multi_active_quest" and .observed == "2 active quests")' <<< "$W_BAD" >/dev/null

echo ""
echo "=== 3. Short approve alias (Ticket #44): bp3 q <quest> approve <node> --reason ... ==="
bp map cancel wave-bad --reason "done map demo" >/dev/null
bp q d 2026-12-10-q2 --reason "done map demo" >/dev/null
bp q 2026-12-10-q1 c gate-1 --kind human-gate >/dev/null
bp q 2026-12-10-q1 c actor-1 --kind human-actor >/dev/null

RC_BARE=0; OUT_BARE="$(bp q 2026-12-10-q1 approve gate-1 --reason "bare try" 2>&1)" || RC_BARE=$?
echo "bare approve refusal (rc=$RC_BARE): $(jq -c '{ok, code: .error.code}' <<< "$OUT_BARE")"
[ "$RC_BARE" -eq 1 ] && jq -e '.error.code == "E_HUMAN_REQUIRED"' <<< "$OUT_BARE" >/dev/null

RC_YOLO=0; OUT_YOLO="$(BP3_DECIDER=human-approved-llm-yolo bp q 2026-12-10-q1 approve actor-1 --reason "yolo try" 2>&1)" || RC_YOLO=$?
echo "yolo on human-actor refusal (rc=$RC_YOLO): $(jq -c '{ok, code: .error.code, kind: .error.facts.kind}' <<< "$OUT_YOLO")"
[ "$RC_YOLO" -eq 1 ] && jq -e '.error.code == "E_HUMAN_REQUIRED" and .error.facts.kind == "human-actor"' <<< "$OUT_YOLO" >/dev/null

OUT_OK="$(BP3_DECIDER=human bp q 2026-12-10-q1 approve gate-1 --reason "owner LGTM")"
echo "human approve gate-1: $(jq -c '{ok, node, kind, state, fin, decider}' <<< "$OUT_OK")"
jq -e '.ok == true and .state == "landed" and .fin == "node_fin" and .decider == "human"' <<< "$OUT_OK" >/dev/null

OUT_ACTOR="$(BP3_DECIDER=human bp q 2026-12-10-q1 approve actor-1 --reason "owner ran physical step")"
echo "human approve actor-1: $(jq -c '{ok, node, kind, state, fin, decider}' <<< "$OUT_ACTOR")"
jq -e '.ok == true and .state == "landed" and .fin == "node_fin" and .decider == "human"' <<< "$OUT_ACTOR" >/dev/null

HELP_OUT="$(cd "$WORK/outside-git" && "$REPO/bin/bp3" q ghost approve gate-1 -h)"
echo "help outside git repo:"
printf '%s\n' "$HELP_OUT" | head -n 2
grep -q "bp3 q <quest> approve <node>" <<< "$HELP_OUT"

echo ""
echo "demo: ok"
