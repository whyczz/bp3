#!/usr/bin/env bash
# Sandboxed runnable demo for quest 2026-12-01-fast-statusline.
# Uses a scratch mktemp directory and never mutates the real repository or $HOME.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../../.." && pwd)"
MAIN_BIN="${BP3_BIN:-$REPO_ROOT/_build/default/src/quest/main.exe}"
STATUSLINE="$REPO_ROOT/scripts/agy-statusline"

if [ ! -x "$MAIN_BIN" ]; then
  echo "error: build main.exe first (dune build src/quest/main.exe): $MAIN_BIN" >&2
  exit 1
fi
if [ ! -x "$STATUSLINE" ]; then
  echo "error: missing executable statusline script: $STATUSLINE" >&2
  exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PROJ="$TMP/outer/mid/repo"
mkdir -p "$PROJ/sub/deep" "$PROJ/docs/quests/demo" "$PROJ/docs/quests/other" "$PROJ/plans" "$PROJ/bin"
cp "$REPO_ROOT/plans/default.yaml" "$PROJ/plans/default.yaml"

# Plant 25 historical QUEST.md files to demonstrate O(1) active-quest scanning
i=1
while [ "$i" -le 25 ]; do
  qslug="$(printf 'hist-%02d' "$i")"
  mkdir -p "$PROJ/docs/quests/$qslug"
  printf -- '---\nstatus: landed\n---\n# %s\n' "$qslug" > "$PROJ/docs/quests/$qslug/QUEST.md"
  i=$((i + 1))
done
printf -- '---\nstatus: active\n---\n# demo\n' > "$PROJ/docs/quests/demo/QUEST.md"
printf -- '---\nstatus: landed\n---\n# other\n' > "$PROJ/docs/quests/other/QUEST.md"

BP3_LOG="$TMP/bp3.log"
cat > "$PROJ/bin/bp3" <<WRAP
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$BP3_LOG"
exec "$MAIN_BIN" "\$@"
WRAP
chmod +x "$PROJ/bin/bp3"

git -C "$PROJ" init -q -b master
git -C "$PROJ" config user.email "demo@bp3.local"
git -C "$PROJ" config user.name "bp3 demo"
git -C "$PROJ" add -A
git -C "$PROJ" commit -qm "chore: init demo repo with 25 historical quests"
SHA="$(git -C "$PROJ" rev-parse HEAD)"

(cd "$PROJ" && BP3_ROOT="$PROJ" ./bin/bp3 q c demo >/dev/null)
(cd "$PROJ" && BP3_ROOT="$PROJ" ./bin/bp3 q demo c node-1-first >/dev/null)
(cd "$PROJ" && BP3_ROOT="$PROJ" ./bin/bp3 q demo c node-2-second >/dev/null)
(cd "$PROJ" && BP3_ROOT="$PROJ" ./bin/bp3 q demo n node-1-first e handoff --commit "$SHA" --reason "ok" >/dev/null)
(cd "$PROJ" && BP3_ROOT="$PROJ" ./bin/bp3 q demo n node-1-first e grade --verdict ship --reason "ok" >/dev/null)
(cd "$PROJ" && BP3_ROOT="$PROJ" ./bin/bp3 q demo n node-2-second e handoff --commit "$SHA" --reason "wip" >/dev/null)

# Stamp an unrelated quest with bp3_version 0.99.0 (minor-ahead) to prove --fast skips repo-wide scan
(cd "$PROJ" && BP3_ROOT="$PROJ" ./bin/bp3 q c other >/dev/null)
(cd "$PROJ" && BP3_ROOT="$PROJ" ./bin/bp3 q other c node-o1 >/dev/null)
O_BR="bp3/node/other/node-o1"
O_PATH="docs/quests/other/nodes/node-o1/ledger.jsonl"
O_TIP="$(git -C "$PROJ" rev-parse "$O_BR")"
O_LED="$(git -C "$PROJ" show "$O_BR:$O_PATH")"
O_IDX="$TMP/o.idx"
GIT_INDEX_FILE="$O_IDX" git -C "$PROJ" read-tree "$O_TIP"
O_BLOB="$(printf '%s\n{"ts":"2026-01-01T00:00:00Z","edge":"note","from":"todo","to":"todo","cycle":1,"commit":null,"verdict":null,"reason":"stamp","harness":"t","model":"t","bp3_version":"0.99.0"}\n' "$O_LED" | git -C "$PROJ" hash-object -w --stdin)"
GIT_INDEX_FILE="$O_IDX" git -C "$PROJ" update-index --add --cacheinfo "100644,$O_BLOB,$O_PATH"
O_TREE="$(GIT_INDEX_FILE="$O_IDX" git -C "$PROJ" write-tree)"
O_NT="$(git -C "$PROJ" commit-tree "$O_TREE" -p "$O_TIP" -m "stamp 0.99.0")"
git -C "$PROJ" update-ref "refs/heads/$O_BR" "$O_NT" "$O_TIP"
rm -f "$O_IDX"

echo "=== 1. Happy path: default bp3 q r vs O(quest) bp3 q r --fast ==="
FULL_JSON="$(cd "$PROJ" && BP3_ROOT="$PROJ" ./bin/bp3 q r demo)"
FAST_JSON="$(cd "$PROJ" && BP3_ROOT="$PROJ" ./bin/bp3 q r demo --fast)"
printf 'default -> created_at=%s changes=%s warnings=%s\n' \
  "$(printf '%s' "$FULL_JSON" | jq -r '.created_at')" \
  "$(printf '%s' "$FULL_JSON" | jq -c '.nodes[0].changes | length')" \
  "$(printf '%s' "$FULL_JSON" | jq -c '.warnings // []')"
printf ' --fast -> created_at=%s changes=%s warnings=%s\n' \
  "$(printf '%s' "$FAST_JSON" | jq -r '.created_at')" \
  "$(printf '%s' "$FAST_JSON" | jq -c '.nodes[0].changes')" \
  "$(printf '%s' "$FAST_JSON" | jq -c '.warnings // []')"
printf '%s' "$FULL_JSON" | jq -e '.ok == true and (.created_at != null) and (.nodes[0].changes != null) and ((.warnings // []) | index("W_VERSION_AHEAD") != null)' >/dev/null
printf '%s' "$FAST_JSON" | jq -e '.ok == true and (.created_at != null) and (.nodes | all(.changes == null)) and (((.warnings // []) | index("W_VERSION_AHEAD")) == null)' >/dev/null

echo ""
echo "=== 2. Refusal path: --fast rejected on write verbs (E_USAGE, exit 2) ==="
RC=0
REF_OUT="$(cd "$PROJ" && BP3_ROOT="$PROJ" ./bin/bp3 q c should-fail --fast 2>&1)" || RC=$?
echo "bp3 q c should-fail --fast (exit $RC): $REF_OUT"
[ "$RC" -eq 2 ]
printf '%s' "$REF_OUT" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null

echo ""
echo "=== 3. Shared per-repo cache across 5 concurrent agy sessions (incl. nested subdir) ==="
COMMON="$(cd "$PROJ" && cd "$(git rev-parse --git-common-dir)" && pwd -P)"
mkdir -p "$COMMON/bp3/sessions"
for s in s1 s2 s3 s4 s5; do
  printf '{"session_id":"%s","quest":"demo","mode":"induct","desk":null,"red_ink_path":null,"updated_ts":1796100000}\n' "$s" > "$COMMON/bp3/sessions/${s}.json"
done

SHIM="$TMP/shim"
TLOG="$TMP/tools.log"
mkdir -p "$SHIM"
for tool in grep awk date; do
  real_bin="$(command -v "$tool")"
  cat > "$SHIM/$tool" <<SHIMWRAP
#!/usr/bin/env bash
printf '%s\n' "$tool" >> "$TLOG"
exec "$real_bin" "\$@"
SHIMWRAP
  chmod +x "$SHIM/$tool"
done

: > "$TLOG"
: > "$BP3_LOG"
PAR="$TMP/par"
mkdir -p "$PAR"
PIDS=()
for s in s1 s2 s3 s4 s5; do
  target_cwd="$PROJ"
  [ "$s" = "s5" ] && target_cwd="$PROJ/sub/deep"
  pay="$(printf '{"session_id":"%s","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":35.0}}' "$s" "$target_cwd")"
  (printf '%s' "$pay" | NO_COLOR=1 BP3_STATUSLINE_CACHE_TTL=60 BP3_ROOT="$PROJ" PATH="$SHIM:$PATH" "$STATUSLINE" > "$PAR/$s.out") &
  PIDS+=("$!")
done
for pid in "${PIDS[@]}"; do wait "$pid"; done

for s in s1 s2 s3 s4 s5; do
  line="$(cat "$PAR/$s.out")"
  echo "  [$s] $line"
  printf '%s' "$line" | grep -qF "bp3: demo [████░░░░] 1/2 (50%)"
  printf '%s' "$line" | grep -qF "2-second (handed_off c1)"
done
BP3_CALLS="$(grep -c . "$BP3_LOG" || true)"
GREP_CALLS="$(grep -cx 'grep' "$TLOG" || true)"
AWK_CALLS="$(grep -cx 'awk' "$TLOG" || true)"
DATE_CALLS="$(grep -cx 'date' "$TLOG" || true)"
echo "5 parallel processes combined -> bp3=$BP3_CALLS grep=$GREP_CALLS awk=$AWK_CALLS date=$DATE_CALLS"
[ "$BP3_CALLS" -eq 1 ]
[ "$GREP_CALLS" -eq 1 ]
[ "$AWK_CALLS" -eq 0 ]
[ "$DATE_CALLS" -eq 0 ]
[ ! -e "$TMP/outer/.git" ]
[ ! -e "$TMP/outer/mid/.git" ]

echo ""
echo "=== 4. Instant 0ms loose-ref invalidation + older-bp3 --fast fallback ==="
(cd "$PROJ" && BP3_ROOT="$PROJ" ./bin/bp3 q demo n node-2-second e grade --verdict ship --reason "done" >/dev/null)
PAY1="$(printf '{"session_id":"s1","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":35.0}}' "$PROJ")"
AFTER="$(printf '%s' "$PAY1" | NO_COLOR=1 BP3_STATUSLINE_CACHE_TTL=60 BP3_ROOT="$PROJ" "$STATUSLINE")"
echo "after grade --verdict ship (TTL=60s): $AFTER"
printf '%s' "$AFTER" | grep -qF "bp3: demo [████████] 2/2 (100%)"
printf '%s' "$AFTER" | grep -qF "finished (goal_fin)"

LEG="$TMP/legacy"
mkdir -p "$LEG/docs/quests/leg" "$LEG/plans" "$LEG/bin"
cp "$REPO_ROOT/plans/default.yaml" "$LEG/plans/default.yaml"
cat > "$LEG/bin/bp3" <<LEGWRAP
#!/usr/bin/env bash
for a in "\$@"; do
  if [ "\$a" = "--fast" ]; then
    printf '{"ok":false,"error":{"code":"E_USAGE","facts":{"detail":"unknown flag: --fast"},"guidance":"Fix"}}\n'
    exit 2
  fi
done
exec "$MAIN_BIN" "\$@"
LEGWRAP
chmod +x "$LEG/bin/bp3"
git -C "$LEG" init -q -b master
git -C "$LEG" config user.email "demo@bp3.local"
git -C "$LEG" config user.name "bp3 demo"
printf -- '---\nstatus: active\n---\n# leg\n' > "$LEG/docs/quests/leg/QUEST.md"
git -C "$LEG" add -A && git -C "$LEG" commit -qm "init legacy"
(cd "$LEG" && BP3_ROOT="$LEG" ./bin/bp3 q c leg >/dev/null)
(cd "$LEG" && BP3_ROOT="$LEG" ./bin/bp3 q leg c node-1 >/dev/null)
PAY_LEG="$(printf '{"cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":20.0}}' "$LEG")"
OUT_LEG="$(printf '%s' "$PAY_LEG" | NO_COLOR=1 "$STATUSLINE")"
echo "older bp3 (rejects --fast) fallback: $OUT_LEG"
printf '%s' "$OUT_LEG" | grep -qF "bp3: leg [░░░░░░░░] 0/1 (0%)"

echo ""
echo "demo ok: all assertions passed."
