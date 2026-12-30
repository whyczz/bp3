#!/usr/bin/env bash
# Thin black-box binary smoke for `bp3 red-ink` (quest + recursive map lifecycle).
# Full breaker/refusal/W_UNRECORDED_ROUNDS/handoff/session_id matrices live in test/unit/test_cli_doors.ml.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export BP3_DB="$work/bp3.sqlite" HOME="$work/home"
mkdir -p "$work/home" "$work/repo/bin" "$work/repo/plans" "$work/repo/src" "$work/repo/docs/quests/demo" "$work/repo/docs/maps/m-demo"
cp "$root/bin/bp3" "$work/repo/bin/"
cp "$root/_build/default/src/quest/main.exe" "$work/repo/bp3-bin"
cp "$root"/plans/*.yaml "$work/repo/plans/"
echo "let x = 1" > "$work/repo/src/core.ml"
printf '{"version":1,"repo":"ri-test","lifecycle":"alpha","execution":{"gate":"make check"},"release":{"target":"master"}}\n' > "$work/repo/backpack.json"
cat > "$work/repo/docs/quests/demo/quest.json" <<'JSON'
{"version":1,"quest":"demo","status":"proposed","title":"Demo","tldr":"Exercise bp3 red-ink FSM lifecycle.","bump":"minor","lifecycle":"alpha","chapters":{"shape":{"problem":"Prose drifts.","goal":"CLI FSM.","demo":["$ bp3 red-ink start --quest demo"],"success_picture":["Zero skipped LGTM."],"preflight_research":{"mode":"full","summary":"Audited.","files_read":["src/core.ml"],"sota_refs":[{"source":"https://example.com","takeaway":"CLI"}]}},"scope":{"in":["fsm"],"out":["gui"]},"design":{"layout":["src/core.ml"],"names":["core.1"],"concepts":["fold"],"alternatives_considered":[{"option":"json","why_rejected":"dirty"}]},"nodes":[{"id":"node-core-1-fsm","node":"core.1","title":"core-fsm","tldr":"Implement pure core FSM logic and unit tests.","kind":"code","lane":"standard","intent":"Build.","output":"src/core.ml","acceptance":{"objective":"Ship","prove_by":{"cmds":["make check"]},"done_when":"green"}}]}}
JSON
cat > "$work/repo/docs/maps/m-demo/map.json" <<'JSON'
{"version":1,"id":"m-demo","title":"Map","tldr":"Recursive map.","context":"c","status":"proposed","lifecycle":"alpha","tracks":[{"id":"core","title":"Core"}],"quests":[{"slug":"demo","track":"core","summary":"Demo","owns":["src/core.ml"]}]}
JSON
cd "$work/repo"
git init -q -b master && git config user.email t@t.t && git config user.name t && git add . && git commit -qm init
ri() { BP3_Q_BIN="$work/repo/bp3-bin" ./bin/bp3 red-ink "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

ri start --quest demo | jq -e '.ok and .current_slice == "shape"' >/dev/null || fail "start"
[ -f docs/quests/demo/quest.red-ink.json ] || fail "copy missing"
ri tick demo | jq -e '.turns_in_slice == 1' >/dev/null || fail "tick"
ri advance demo --owner-quote "lgtm shape" | jq -e '.current_slice == "output"' >/dev/null || fail "advance"
ri status --format table | grep -q "current_slice" || fail "table"
ri finish demo | jq -e '.ok and .finished == true' >/dev/null || fail "finish"
[ ! -f docs/quests/demo/quest.red-ink.json ] || fail "copy remained"
ri start --map m-demo | jq -e '.target_kind == "map" and (.slices | index("plan:demo") != null)' >/dev/null || fail "map start"
ri status m-demo --format handoff | grep -qF "red-ink handoff: map:m-demo" || fail "handoff"
ri finish m-demo --cancel | jq -e '.ok and .canceled == true' >/dev/null || fail "cancel"
echo "red-ink tests: ok"
