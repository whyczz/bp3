#!/usr/bin/env bash
# Runnable sandboxed demo for quest 2026-12-02-statusline-red-ink-and-maps.
# Never touches this repo's state; exercises happy, refusal, and recovery paths
# inside a fresh mktemp -d sandbox and fails non-zero on any mismatch.
set -euo pipefail
unset AGY_CONVERSATION_ID CLAUDE_SESSION_ID

repo="$(cd "$(dirname "$0")/../../../.." && pwd)"
bp3_exe="$repo/_build/default/src/quest/main.exe"
statusline="$repo/scripts/agy-statusline"
[ -x "$bp3_exe" ] || { echo "build first: make check" >&2; exit 2; }
[ -x "$statusline" ] || { echo "missing $statusline" >&2; exit 2; }

work="$(mktemp -d "${TMPDIR:-/tmp}/bp3-demo-statusline-maps.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT

fail() { echo "DEMO FAIL: $*" >&2; exit 1; }
say() { printf '\n==> %s\n' "$*"; }

# Set up sandboxed git repo with a 3-quest map (plus canceled & icebox slots)
proj="$work/repo"
mkdir -p "$proj/docs/maps/demo" "$proj/docs/quests/q1" "$proj/docs/quests/q2" \
         "$proj/docs/quests/q3" "$proj/docs/quests/q-can" "$proj/plans" "$proj/bin"
cp "$repo/plans/default.yaml" "$proj/plans/default.yaml"

bp3_log="$work/bp3-calls.log"
cat > "$proj/bin/bp3" <<WRAP
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$bp3_log"
exec "$bp3_exe" "\$@"
WRAP
chmod +x "$proj/bin/bp3"

printf -- '---\nstatus: proposed\n---\n# q1\n' > "$proj/docs/quests/q1/QUEST.md"
printf -- '---\nstatus: proposed\n---\n# q2\n' > "$proj/docs/quests/q2/QUEST.md"
printf -- '---\nstatus: proposed\n---\n# q3\n' > "$proj/docs/quests/q3/QUEST.md"
printf -- '---\nstatus: canceled\n---\n# q-can\n' > "$proj/docs/quests/q-can/QUEST.md"
cat > "$proj/docs/maps/demo/map.json" <<'MJSON'
{
  "version": 1,
  "id": "demo",
  "title": "Demo Map",
  "tldr": "Sandboxed statusline demo.",
  "context": "Verifies draft-desk red-ink, map progress, breadcrumbs, and refusal paths.",
  "status": "active",
  "tracks": [{"id": "core", "title": "Core"}],
  "quests": [
    {"slug": "q1", "track": "core", "summary": "First", "depends_on": [], "owns": ["src/a/**"]},
    {"slug": "q2", "track": "core", "summary": "Second", "depends_on": [], "owns": ["src/b/**"]},
    {"slug": "q3", "track": "core", "summary": "Third", "depends_on": ["q1"], "owns": ["src/c/**"]},
    {"slug": "q-can", "track": "core", "summary": "Canceled", "depends_on": [], "owns": []},
    {"slug": "q-ice", "track": "core", "summary": "Frozen", "depends_on": ["q3"], "owns": [], "icebox": ["docs/icebox/x.md"], "trigger": "later"}
  ]
}
MJSON

git -C "$proj" init -q -b master
git -C "$proj" config user.email demo@bp3
git -C "$proj" config user.name demo
git -C "$proj" add -A && git -C "$proj" commit -qm "init demo sandbox"
sha="$(git -C "$proj" rev-parse HEAD)"

# Prepare map/demo branch, finish q1 (landed_in_map), start q2 (active)
map_wt="$work/desks/maps/demo"
mkdir -p "$(dirname "$map_wt")"
git -C "$proj" worktree add -q -b map/demo "$map_wt"
(cd "$proj" && BP3_ROOT="$proj" ./bin/bp3 q c q1 >/dev/null)
(cd "$proj" && BP3_ROOT="$proj" ./bin/bp3 q q1 c n1 --kind direct >/dev/null)
(cd "$proj" && BP3_ROOT="$proj" ./bin/bp3 q q1 n n1 e handoff --commit "$sha" --reason "ok" >/dev/null)
(cd "$proj" && BP3_ROOT="$proj" ./bin/bp3 q c q2 >/dev/null)
(cd "$proj" && BP3_ROOT="$proj" ./bin/bp3 q q2 c n1 >/dev/null)

# Prepare a draft worktree for /red-ink
draft_wt="$work/desks/drafts/red-ink-q3"
mkdir -p "$(dirname "$draft_wt")"
git -C "$proj" worktree add -q -b draft/red-ink-q3 "$draft_wt"
touch "$draft_wt/docs/quests/q3/QUEST.red-ink.md"

hooks() { printf '%s' "$1" | BP3_ROOT="$proj" "$bp3_exe" q hooks >/dev/null; }
bar() {
  local sid="$1" dir="$2"
  printf '{"session_id":"%s","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":25.0}}' "$sid" "$dir" \
    | NO_COLOR=1 BP3_STATUSLINE_CACHE_TTL=30 BP3_ROOT="$dir" "$statusline"
}

say "1. Happy path: agy write_file on draft-desk QUEST.red-ink.md renders from master cwd"
hooks "$(printf '{"hookEventName":"PostToolUse","conversationId":"sess-red","cwd":"%s","toolCall":{"name":"write_file","args":{"Path":"%s/docs/quests/q3/QUEST.red-ink.md"}}}' "$proj" "$draft_wt")"
out_red="$(bar sess-red "$proj")"
printf '  %s\n' "$out_red"
printf '%s' "$out_red" | grep -qF "bp3: q3 [red-ink] | ctx 250k/1.0M (25%)" || fail "draft red-ink: $out_red"

say "2. Happy path: desk land --draft clears red-ink binding cleanly -> bp3: idle"
hooks "$(printf '{"hookEventName":"PostToolUse","conversationId":"sess-red","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"bp3 harness desk land --draft red-ink-q3"}}}' "$proj")"
out_idle="$(bar sess-red "$proj")"
printf '  %s\n' "$out_idle"
printf '%s' "$out_idle" | grep -qF "bp3: idle | ctx 250k/1.0M (25%)" || fail "land clear: $out_idle"

say "3. Happy path: 5-way concurrent cold map statusline -> O(1) bp3 map r --fast, 0 stderr"
for s in m1 m2 m3 m4 m5; do
  hooks "$(printf '{"hookEventName":"PostToolUse","conversationId":"%s","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"bp3 map wave demo"}}}' "$s" "$proj")"
done
: > "$bp3_log"
mkdir -p "$work/par"
pids=()
for s in m1 m2 m3 m4 m5; do
  (bar "$s" "$proj" > "$work/par/$s.out" 2> "$work/par/$s.err") &
  pids+=("$!")
done
for pid in "${pids[@]}"; do wait "$pid"; done
for s in m1 m2 m3 m4 m5; do
  o="$(cat "$work/par/$s.out")"
  e="$(cat "$work/par/$s.err")"
  [ -z "$e" ] || fail "stderr leak on $s: $e"
  printf '%s' "$o" | grep -qF "bp3: map:demo [███░░░░░] 1/3 (33%) | W1: 1 active, 1 in-map | ctx 250k/1.0M (25%)" || fail "map $s: $o"
done
map_calls="$(grep -c '^map r demo --fast$' "$bp3_log" || true)"
printf '  %s  (5 parallel sessions -> bp3 calls=%s, stderr=0)\n' "$(cat "$work/par/m1.out")" "$map_calls"
[ "$map_calls" -eq 1 ] || fail "expected 1 map r --fast call, got $map_calls"

say "4. Happy path: --base map/demo breadcrumb preserved across subsequent bp3 q calls"
hooks "$(printf '{"hookEventName":"PostToolUse","conversationId":"sess-qm","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"bp3 harness desk prepare --quest q2 --base map/demo"}}}' "$proj")"
hooks "$(printf '{"hookEventName":"PostToolUse","conversationId":"sess-qm","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"bp3 q q2 r"}}}' "$proj")"
out_qm="$(bar sess-qm "$proj")"
printf '  %s\n' "$out_qm"
printf '%s' "$out_qm" | grep -qF "bp3: map:demo > q2 [░░░░░░░░] 0/1 (0%)" || fail "parent-map breadcrumb: $out_qm"

say "5. Refusal path: non-read bp3 map check --fast refuses E_USAGE; legacy sessions/ ignored"
rc=0
ref_out="$(cd "$proj" && BP3_ROOT="$proj" "$bp3_exe" map check demo --fast 2>&1)" || rc=$?
printf '  bp3 map check demo --fast -> rc=%s %s\n' "$rc" "$ref_out"
[ "$rc" -eq 2 ] || fail "expected exit 2, got $rc"
printf '%s' "$ref_out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "expected E_USAGE: $ref_out"

common_state="$(cd "$proj" && cd "$(git rev-parse --git-common-dir)" && pwd -P)/bp3"
mkdir -p "$common_state/sessions"
printf '{"session_id":"sess-old","quest":"q2","mode":"induct","desk":null,"red_ink_path":null,"updated_ts":1796200000}\n' > "$common_state/sessions/sess-old.json"
out_old="$(bar sess-old "$proj")"
printf '  legacy sessions/sess-old.json -> %s\n' "$out_old"
printf '%s' "$out_old" | grep -qF "bp3: idle" || fail "legacy fallback must not exist: $out_old"

say "6. Recovery / 0ms invalidation: blocking q2 updates map bar immediately under 60s TTL"
(cd "$proj" && BP3_ROOT="$proj" ./bin/bp3 q q2 n n1 e block --reason "wait" >/dev/null)
out_blk="$(printf '{"session_id":"m1","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":25.0}}' "$proj" | NO_COLOR=1 BP3_STATUSLINE_CACHE_TTL=60 BP3_ROOT="$proj" "$statusline")"
printf '  %s\n' "$out_blk"
printf '%s' "$out_blk" | grep -qF "bp3: map:demo [███░░░░░] 1/3 (33%) | W1: 1 blocked, 1 in-map" || fail "blocked invalidation: $out_blk"

printf '\ndemo ok: all assertions passed\n'
