#!/usr/bin/env bash
# Pi hook payloads -> bp3 q hooks: completion-time binding from empty registry,
# boolean tool_error normalization (PostToolUseFailure vs PostToolUse), edit/write
# payloads, and fail-open exit 0 on malformed JSON.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/repo/bin" "$work/repo/plans" "$work/home"
cp "$root/bin/bp3" "$work/repo/bin/"
cp "$root/_build/default/src/quest/main.exe" "$work/repo/g-bin"
cp "$root"/plans/*.yaml "$work/repo/plans/"
cd "$work/repo"
git init -q -b master
git config user.email t@t.t; git config user.name t
printf '{"version":1,"repo":"hooks-pi-fx","lifecycle":"alpha"}\n' > backpack.json
echo base > a.txt; git add .; git commit -qm base

export HOME="$work/home" BP3_DESKS_DIR="$work/desks" BP3_DB="$work/bp3.sqlite"
bp() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
n=0
expect() { n=$((n + 1)); [ "$2" = "$3" ] || fail "$1: want '$2', got '$3'"; }

# Create quest + node + active run folder; registry starts completely empty.
bp q c q-hk --type default >/dev/null
bp q q-hk c n1 --kind code >/dev/null
run_id="author-c1-a1"
mkdir -p "docs/quests/q-hk/nodes/n1/runs/$run_id"

# 1. Fresh Pi session (empty binding registry) emits tool_execution_end with BP3_RUN_ID/QUEST/NODE
#    and tool_error=false on make check -> bootstraps binding and emits lint_checked pass.
out1=$(printf '{"harness":"pi","event":"tool_execution_end","session_id":"pi-s1","cwd":"%s","tool_name":"bash","tool_input":{"command":"BP3_RUN_ID=%s BP3_QUEST=q-hk BP3_NODE=n1 make check"},"tool_error":false}\n' "$work/repo" "$run_id" | bp q hooks)
expect "pi fresh pass ok" "true" "$(jq -r '.ok' <<< "$out1")"
expect "pi fresh lint_checked pass" "lint_checked" "$(jq -r '.event_line.event' <<< "$out1")"
expect "pi fresh result pass" "pass" "$(jq -r '.event_line.result' <<< "$out1")"

# 2. Failed check (tool_error=true) normalizes to PostToolUseFailure -> emits lint_checked fail.
out2=$(printf '{"harness":"pi","event":"tool_execution_end","session_id":"pi-s1","cwd":"%s","tool_name":"bash","tool_input":{"command":"make check-full"},"tool_error":true}\n' "$work/repo" | bp q hooks)
expect "pi fail ok" "true" "$(jq -r '.ok' <<< "$out2")"
expect "pi fail lint_checked" "lint_checked" "$(jq -r '.event_line.event' <<< "$out2")"
expect "pi fail result fail" "fail" "$(jq -r '.event_line.result' <<< "$out2")"

# 3. Failed binding-changing command (tool_error=true) must NOT write a success-only session-to-statusline binding.
out3=$(printf '{"harness":"pi","event":"tool_execution_end","session_id":"pi-s-fail","cwd":"%s","tool_name":"bash","tool_input":{"command":"bp3 q r q-hk"},"tool_error":true}\n' "$work/repo" | bp q hooks)
expect "pi failed cmd ok" "true" "$(jq -r '.ok' <<< "$out3")"
sts_fail="$work/repo/.git/bp3/session-to-statusline/pi-s-fail.json"
expect "no statusline binding on tool_error=true" "false" "$([ -f "$sts_fail" ] && echo true || echo false)"

# 4. Pi edit and write payloads succeed cleanly (exit 0, fail-open).
out4=$(printf '{"harness":"pi","event":"tool_execution_end","session_id":"pi-s1","cwd":"%s","tool_name":"edit","tool_input":{"path":"%s/a.txt"},"tool_error":false}\n' "$work/repo" "$work/repo" | bp q hooks)
expect "pi edit ok" "true" "$(jq -r '.ok' <<< "$out4")"

out4w=$(printf '{"harness":"pi","event":"tool_execution_end","session_id":"pi-s1","cwd":"%s","tool_name":"write","tool_input":{"path":"%s/b.txt","content":"hi"},"tool_error":false}\n' "$work/repo" "$work/repo" | bp q hooks)
expect "pi write ok" "true" "$(jq -r '.ok' <<< "$out4w")"

# 4b. Env-only bootstrap from a fresh session (no BP3_* prefix in command).
out4e=$(printf '{"harness":"pi","event":"tool_execution_end","session_id":"pi-s-env","cwd":"%s","tool_name":"bash","tool_input":{"command":"make check"},"tool_error":false}\n' "$work/repo" | BP3_RUN_ID="$run_id" BP3_QUEST=q-hk BP3_NODE=n1 bp q hooks)
expect "pi env-only bootstrap ok" "true" "$(jq -r '.ok' <<< "$out4e")"
expect "pi env-only bootstrap emits event" "true" "$(jq -r '(.event_line != null)' <<< "$out4e")"

# 5. Malformed JSON stays fail-open (exit 0).
out5=$(printf '{not-json\n' | bp q hooks)
expect "malformed json fail-open ok" "true" "$(jq -r '.ok' <<< "$out5")"

echo "hooks-pi tests: ok ($n assertions)"
