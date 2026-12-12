#!/usr/bin/env bash
set -euo pipefail

# Runnable scratch demo for 2026-12-11-llm-tool-domain.
# Runs 100% inside a fresh mktemp -d sandbox; never touches this repo or
# ~/.local/share/bp3/bp3.sqlite.

ROOT="$(cd "$(dirname "$0")/../../../.." && pwd)"
BP3_BIN="$ROOT/_build/default/src/quest/main.exe"
[ -x "$BP3_BIN" ] || { echo "Build bp3 first: dune build src/quest/main.exe" >&2; exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/bp3-demo-llm-tool.XXXXXX")"
cleanup() {
  if [ -n "${WORK:-}" ]; then
    rm -rf -- "$WORK"
  fi
}
trap cleanup EXIT

export BP3_DB="$WORK/bp3.sqlite"
export BP3_GLOBAL_HOME="$WORK/home"
export BP3_TOOL_PROBE_TIMEOUT_S=1
mkdir -p "$WORK/home" "$WORK/nogit"

bp3() { "$BP3_BIN" "$@"; }

mk_repo() {
  local dir="$1"
  mkdir -p "$dir"
  git -C "$dir" init -q -b master
  git -C "$dir" config user.email "demo@bp3.local"
  git -C "$dir" config user.name "bp3-demo"
  echo "hello" > "$dir/README.md"
  git -C "$dir" add README.md && git -C "$dir" commit -qm "init"
}

echo "=== 1. Scaffold a brand-new llm-tool repo (backpack.json + valid starter context.json) ==="
TOOL_DIR="$WORK/repos/demo-dewey"
mk_repo "$TOOL_DIR"
INIT_OUT="$(cd "$TOOL_DIR" && bp3 init-repo --lifecycle alpha --domain llm-tool)"
echo "$INIT_OUT" | jq -c '{ok, lifecycle, domain, manifest_created, context_created}'
echo "$INIT_OUT" | jq -e '.ok == true and .domain == "llm-tool" and .context_created == true' >/dev/null
git -C "$TOOL_DIR" add backpack.json context.json plans && git -C "$TOOL_DIR" commit -qm "scaffold llm-tool"
"$ROOT/scripts/check-concepts" --root "$TOOL_DIR"
(cd "$TOOL_DIR" && "$ROOT/scripts/check-constraints")

mkdir -p "$TOOL_DIR/bin"
cat > "$TOOL_DIR/bin/demo-dewey" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in
  health)
    echo "debug: opening local sqlite" >&2
    printf '%s\n' '{"ok":true,"status":200,"data":{"status":"ok","version":"0.1.0","binary":"demo-dewey"}}'
    exit 0 ;;
  schema)
    printf '%s\n' '{"ok":true,"status":200,"data":{"version":"0.1.0","verbs":["health","schema","search","cite"],"verb_docs":[{"name":"search","summary":"Full-text FTS5 search over indexed books","usage":"demo-dewey search <query>","example":"demo-dewey search hickey"}],"error_codes":["E_USAGE","E_NOT_FOUND","E_IO"],"exit_codes":{"2xx":0,"4xx":2,"424":3,"500":1},"config_lookup":"--config > ./dewey.json"}}'
    exit 0 ;;
  *)
    printf '%s\n' '{"ok":false,"status":400,"error":{"code":"E_USAGE","facts":{},"guidance":"run demo-dewey schema"}}'
    exit 2 ;;
esac
SH
chmod +x "$TOOL_DIR/bin/demo-dewey"
bp3 repo add "$TOOL_DIR" --name demo-dewey >/dev/null

# Also register a broken plugin (exit-code mismatch) and a host repo declaring uses_tools
BAD_DIR="$WORK/repos/broken-tool"
mk_repo "$BAD_DIR"
(cd "$BAD_DIR" && bp3 init-repo --lifecycle alpha --domain llm-tool >/dev/null)
mkdir -p "$BAD_DIR/bin"
cat > "$BAD_DIR/bin/broken-tool" <<'SH'
#!/usr/bin/env bash
printf '%s\n' '{"ok":true,"status":200,"data":{"status":"ok","version":"0.1.0","binary":"broken-tool"}}'
exit 1
SH
chmod +x "$BAD_DIR/bin/broken-tool"
bp3 repo add "$BAD_DIR" --name broken-tool >/dev/null

HOST_DIR="$WORK/repos/host-book-eater"
mk_repo "$HOST_DIR"
printf '{"version":1,"repo":"host-book-eater","lifecycle":"alpha","uses_tools":["demo-dewey"]}\n' > "$HOST_DIR/backpack.json"

echo ""
echo "=== 2. Live machine-local catalog works anywhere (outside git too) ==="
(cd "$WORK/nogit" && bp3 tool list --format table)

echo ""
echo "=== 3. Conformance check: happy path (exit 0) vs exit-parity refusal (exit 1) ==="
(cd "$WORK/nogit" && bp3 tool check demo-dewey --format table)
rc=0
BAD_CHK="$(cd "$WORK/nogit" && bp3 tool check broken-tool --format table)" || rc=$?
echo "$BAD_CHK"
echo "broken-tool exit code: $rc (expected 1)"
[ "$rc" -eq 1 ]

echo ""
echo "=== 4. Teach card from host repo uses_tools (live schema, <=4KB) ==="
CARD="$(cd "$HOST_DIR" && bp3 tool teach)"
echo "$CARD"
BYTES="$(printf '%s' "$CARD" | wc -c | tr -d ' ')"
echo "(teach card size: ${BYTES}B <= 4096B)"
[ "$BYTES" -le 4096 ]

echo ""
echo "=== 5. Non-clobbering global skill install, E_PROTECTED_FILE refusal, and recovery ==="
INST="$(cd "$WORK/nogit" && bp3 tool install demo-dewey --harness agy)"
echo "$INST" | jq -c '{ok, installed, skipped}'
SKILL="$WORK/home/.gemini/config/skills/demo-dewey/SKILL.md"
head -n 6 "$SKILL"

# Refusal: plant an unowned user skill -> E_PROTECTED_FILE (exit 1)
printf '# Hand-written user skill\n' > "$SKILL"
rc=0
PROT="$(cd "$WORK/nogit" && bp3 tool install demo-dewey --harness agy 2>&1)" || rc=$?
echo "unowned SKILL.md refusal (rc=$rc): $(echo "$PROT" | jq -c '.error | {code, guidance}')"
[ "$rc" -eq 1 ]
echo "$PROT" | jq -e '.error.code == "E_PROTECTED_FILE"' >/dev/null

# Recovery: remove unowned file and re-run install cleanly
rm -f "$SKILL"
RECOV="$(cd "$WORK/nogit" && bp3 tool install demo-dewey --harness agy)"
echo "recovery install: $(echo "$RECOV" | jq -c '{ok, installed}')"
echo "$RECOV" | jq -e '.ok == true and (.installed | length) == 1' >/dev/null

echo ""
echo "demo: ok"
