#!/usr/bin/env bash
# Thin black-box real-git smoke fixture for `bp3 q hooks`: covers missing-binary
# bin/bp3 fail-open, real stdin dispatch, real `git worktree add` draft desk
# red-ink session binding (write_file, edit_file, cd && cp, cross-repo reject,
# desk land --draft clear), and clean git status.
# Full stdin/registry/sweep/parallel/SQLite/statusline matrices live in test/unit/test_hooks.ml.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/repo/bin" "$work/repo/plans" "$work/host-bp3/docs/quests"
cp "$root/bin/bp3" "$work/repo/bin/"
cp "$root/_build/default/src/quest/main.exe" "$work/repo/g-bin"
cp "$root"/plans/*.yaml "$work/repo/plans/"
cd "$work/repo"
git init -q -b master && git config user.email t@t.t && git config user.name t
echo base > a.txt && git add . && git commit -qm base
git -C "$work/host-bp3" init -q -b master && git -C "$work/host-bp3" config user.email t@t.t && git -C "$work/host-bp3" config user.name t
printf '{"version":1,"repo":"host-bp3","lifecycle":"alpha"}\n' > "$work/host-bp3/backpack.json"
git -C "$work/host-bp3" add . && git -C "$work/host-bp3" commit -qm init

repo=$(pwd -P)
export BP3_HARNESS=muse-code BP3_MODEL=test-model BP3_DB="${BP3_DB:-$work/bp3.sqlite}"
q() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q "$@"; }
hooks() { printf '%s' "$1" | BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q hooks; }
fail() { echo "FAIL: $*" >&2; exit 1; }

# 1. Missing binary in bin/bp3 wrapper: hooks fails open (exit 0), other doors exit 2
nobin() { BP3_Q_BIN="$work/none" PATH=/usr/bin:/bin ./bin/bp3 q "$@"; }
printf '{"hook_event_name":"PreToolUse"}' | nobin hooks 2>/dev/null || fail "missing binary hooks nonzero"
rc=0; nobin r </dev/null 2>/dev/null || rc=$?
[ "$rc" -eq 2 ] || fail "missing binary q r rc=$rc"

# 2. Real binary stdin smoke: garbage fail-open, bound run lifecycle, agy reply, global /tmp re-root
q c demo >/dev/null && q demo c parser-fix >/dev/null
hooks 'not json' | jq -e '.ok and .event_line == null' >/dev/null || fail "garbage"
RUN1=20260101T000000Z-handoff-muse-code-test-model-c1
mkdir -p "docs/quests/demo/nodes/parser-fix/runs/$RUN1"
hooks "$(printf '{"hook_event_name":"PreToolUse","session_id":"S1","cwd":"%s","tool_input":{"command":"BP3_RUN_ID=%s BP3_QUEST=demo BP3_NODE=parser-fix ./bin/bp3 q demo r parser-fix"}}' "$repo" "$RUN1")" \
  | jq -e '.event_line.event == "run_started"' >/dev/null || fail "run_started"
hooks "$(printf '{"hook_event_name":"PostToolUse","session_id":"S1","cwd":"%s","tool_input":{"command":"make check"},"tool_response":"ok"}' "$repo")" \
  | jq -e '.event_line.event == "lint_checked" and .event_line.result == "pass"' >/dev/null || fail "lint_checked"
hooks "$(printf '{"hook_event_name":"SessionEnd","session_id":"S1","cwd":"%s"}' "$repo")" \
  | jq -e '.event_line.event == "run_settled"' >/dev/null || fail "run_settled"
hooks "$(printf '{"hookEventName":"PreToolUse","conversationId":"C1","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"bp3 q demo r"}}}' "$repo")" \
  | jq -e '.decision == "allow"' >/dev/null || fail "agy allow"
(cd /tmp && env -u BP3_ROOT "$work/repo/g-bin" q hooks <<< "$(printf '{"hookEventName":"PostToolUse","conversationId":"C-HOST","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"bp3 harness desk prepare --quest hq"}}}' "$work/host-bp3")" >/dev/null)
[ -f "$work/host-bp3/.git/bp3/session-to-statusline/C-HOST.json" ] || fail "global /tmp re-root"

# 3. Real git worktree draft desk red-ink (write_file, edit_file, cd && cp, cross-repo reject, desk land --draft clear)
sess_dir="$(cd "$(git rev-parse --git-common-dir)" && pwd -P)/bp3/session-to-statusline"
draft_wt="$work/desks/drafts/red-ink-q-draft"
mkdir -p "$(dirname "$draft_wt")"
git -C "$repo" worktree add -q -b draft/red-ink-q-draft "$draft_wt"
draft_real=$(cd "$draft_wt" && pwd -P)
hooks "$(printf '{"hookEventName":"PostToolUse","conversationId":"D1","cwd":"%s","toolCall":{"name":"write_file","args":{"Path":"%s/docs/quests/q-draft/quest.red-ink.json"}}}' "$repo" "$draft_wt")" >/dev/null
jq -e --arg d "$draft_real" '.quest == "q-draft" and .mode == "red-ink" and .desk == $d and .red_ink_path == "docs/quests/q-draft/quest.red-ink.json"' "$sess_dir/D1.json" >/dev/null || fail "draft write_file"
hooks "$(printf '{"hookEventName":"PostToolUse","conversationId":"D2","cwd":"%s","toolCall":{"name":"edit_file","args":{"Path":"%s/docs/quests/q-draft/quest.2b-reviewed.json"}}}' "$repo" "$draft_wt")" >/dev/null
jq -e --arg d "$draft_real" '.quest == "q-draft" and .mode == "red-ink" and .desk == $d and .red_ink_path == "docs/quests/q-draft/quest.2b-reviewed.json"' "$sess_dir/D2.json" >/dev/null || fail "draft edit_file"
hooks "$(printf '{"hookEventName":"PostToolUse","conversationId":"D3","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"cd %s && cp docs/quests/q-draft/quest.json docs/quests/q-draft/quest.red-ink.json"}}}' "$repo" "$draft_wt")" >/dev/null
jq -e --arg d "$draft_real" '.quest == "q-draft" and .mode == "red-ink" and .desk == $d' "$sess_dir/D3.json" >/dev/null || fail "draft cd&&cp"
hooks "$(printf '{"hookEventName":"PostToolUse","conversationId":"FOREIGN","cwd":"%s","toolCall":{"name":"write_file","args":{"Path":"%s/docs/quests/q-evil/quest.red-ink.json"}}}' "$repo" "$work/host-bp3")" >/dev/null
[ ! -e "$sess_dir/FOREIGN.json" ] || fail "cross-repo polluted"
hooks "$(printf '{"hookEventName":"PostToolUse","conversationId":"D1","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"bp3 harness desk land --draft red-ink-q-draft"}}}' "$repo")" >/dev/null
[ ! -e "$sess_dir/D1.json" ] && [ -f "$sess_dir/D2.json" ] || fail "desk land clear"
git -C "$repo" worktree remove --force "$draft_wt"
[ -z "$(git -C "$work/host-bp3" status --porcelain)" ] || fail "host repo dirtied"

echo "hooks tests: ok"
