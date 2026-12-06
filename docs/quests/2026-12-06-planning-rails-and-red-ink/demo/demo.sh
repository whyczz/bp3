#!/usr/bin/env bash
# Runnable landing demo for 2026-12-06-planning-rails-and-red-ink (scratch sandbox only).
set -euo pipefail

repo=$(cd "$(dirname "$0")/../../../.." && pwd)
bp="$repo/bin/bp3"
work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-planning-rails-demo.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

echo "== 1. Quest & Map Book Chapter Checks (live repo, read-only) =="
"$bp" q check 2026-12-06-planning-rails-and-red-ink | jq -c '{ok, counts}'
"$bp" map check sqlite-engine | jq -c '{ok, map, errors}'

echo "== 2. Scratch-sandbox bp3 red-ink FSM (happy path + E_ILLEGAL_EDGE refusal + recovery) =="
mkdir -p "$work/repo/docs/quests/2026-12-06-demo" "$work/repo/bin" "$work/repo/plans"
cp "$repo/bin/bp3" "$work/repo/bin/"
cp "$repo/_build/default/src/quest/main.exe" "$work/repo/g-bin"
cp "$repo"/plans/*.yaml "$work/repo/plans/"
cat > "$work/repo/backpack.json" <<'EOF'
{"version":1,"repo":"demo","lifecycle":"alpha"}
EOF
cat > "$work/repo/docs/quests/2026-12-06-demo/quest.json" <<'EOF'
{
  "version": 1, "quest": "2026-12-06-demo", "status": "proposed", "date": "2026-12-06",
  "title": "Demo", "tldr": "Demo quest for bp3 red-ink.", "bump": "patch", "lifecycle": "alpha",
  "chapters": {
    "shape": {
      "problem": "demo problem", "goal": "demo goal", "success_picture": ["green"],
      "preflight_research": {"mode": "waived", "reason": "1 micro demo node"}
    },
    "scope": {"in": ["a"], "out": ["b"]},
    "nodes": [{
      "id": "node-demo-1-hello", "node": "demo.1", "title": "hello",
      "tldr": "Exercise single-line tldr rendering and red-ink FSM.",
      "kind": "code", "lane": "micro", "depends_on": [],
      "intent": "demo", "output": "a.txt",
      "acceptance": {"objective": "o", "prove_by": ["p"], "done_when": "d"}
    }]
  }
}
EOF
(
  cd "$work/repo"
  git init -q -b master
  git config user.email d@d.d
  git config user.name demo
  git add . && git commit -qm "seed demo"
  export BP3_DB="$work/bp3.sqlite" BP3_Q_BIN="$work/repo/g-bin"

  echo "$ bp3 red-ink start --quest 2026-12-06-demo"
  ./bin/bp3 red-ink start --quest 2026-12-06-demo | jq -c '{ok, current_slice, turns_in_slice, breaker_state}'

  echo "$ bp3 red-ink advance 2026-12-06-demo --owner-quote ''  # expects E_ILLEGAL_EDGE"
  set +e
  refused=$(./bin/bp3 red-ink advance 2026-12-06-demo --owner-quote "" 2>&1)
  rc=$?
  set -e
  echo "exit=$rc $(jq -c '{ok, code: .error.code}' <<< "$refused")"
  [ "$rc" -eq 1 ]

  echo "$ bp3 red-ink tick 2026-12-06-demo && bp3 red-ink advance --owner-quote 'lgtm shape'"
  ./bin/bp3 red-ink tick 2026-12-06-demo | jq -c '{ok, current_slice, turns_in_slice, action}'
  ./bin/bp3 red-ink advance 2026-12-06-demo --owner-quote "lgtm shape" | jq -c '{ok, current_slice, lgtm_count: (.lgtm_history | length)}'

  echo "$ bp3 red-ink finish 2026-12-06-demo --cancel"
  ./bin/bp3 red-ink finish 2026-12-06-demo --cancel | jq -c '{ok, canceled: true}'

  echo "== 3. AGY draft-desk human-log --phase red-ink (USER_INPUT + AskUserQuestion TOOL_RESULT) =="
  mkdir -p "$work/agy/conv-demo/.system_generated/logs"
  cat > "$work/agy/conv-demo/.system_generated/logs/transcript.jsonl" <<'TX'
{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-06T12:00:00Z","content":"/red-ink 2026-12-06-demo on /tmp/bp3-desks/x/drafts/red-ink-2026-12-06-demo"}
{"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-06T12:00:05Z","tool_calls":[{"name":"AskUserQuestion","args":{"questions":[{"question":"Approve Shape?"}]}}]}
{"step_index":3,"source":"TOOL","type":"TOOL_RESULT","status":"DONE","created_at":"2026-12-06T12:00:10Z","content":"A1: lgtm shape"}
TX
  ./bin/bp3 warden human-log --session conv-demo --phase red-ink --dir "$work/empty" --pi-dir "$work/empty" --agy-dir "$work/agy" \
    | jq -c '{ok, session_id, count: (.interactions | length), steps: [.interactions[] | {step, source, phase, human_said}]}'
)
echo "demo: ok"
