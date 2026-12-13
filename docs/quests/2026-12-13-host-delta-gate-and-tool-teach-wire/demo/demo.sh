#!/usr/bin/env bash
# Runnable sandbox demo for 2026-12-13-host-delta-gate-and-tool-teach-wire (#88, #93).
# Uses an isolated temp directory and scratch BP3_DB; never mutates the repo or global DB.
set -euo pipefail

root=$(cd "$(dirname "$0")/../../../.." && pwd)
bp3_bin="$root/_build/default/src/quest/main.exe"
if [ ! -x "$bp3_bin" ]; then
  bp3_bin="$root/bin/bp3"
fi
[ -x "$bp3_bin" ] || { echo "FAIL: bp3 binary not found" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export BP3_DB="$work/bp3.sqlite"
export BP3_GLOBAL_HOME="$work/home"
export BP3_DESKS_DIR="$work/desks"
mkdir -p "$work/home" "$work/desks"

echo "== 1. Ticket #88: Cycle-2 delta brief on a no-receipt host repo =="
host="$work/host-repo"
mkdir -p "$host"
git -C "$host" init -q -b master
git -C "$host" config user.email demo@bp3.local
git -C "$host" config user.name demo
printf '{"version":1,"repo":"book-eater","lifecycle":"alpha","execution":{"gate":"make check-full"}}\n' > "$host/backpack.json"
mkdir -p "$host/plans"
cp "$root/plans/default.yaml" "$host/plans/default.yaml"
git -C "$host" add backpack.json plans/default.yaml && git -C "$host" commit -qm "init host repo"
"$bp3_bin" repo add "$host" --name book-eater >/dev/null
(
  cd "$host"
  "$bp3_bin" q c host-demo >/dev/null
  "$bp3_bin" q host-demo c n1 >/dev/null
  echo v1 > app.txt && git add app.txt && git commit -qm "v1"
  c1=$(git rev-parse HEAD)
  "$bp3_bin" q host-demo n n1 e handoff --commit "$c1" --reason "c1" >/dev/null
  "$bp3_bin" q host-demo n n1 e grade --verdict needs_fix --mechanical --reason "retry" >/dev/null
  echo v2 > app.txt && git add app.txt && git commit -qm "v2"
  c2=$(git rev-parse HEAD)
  "$bp3_bin" q host-demo n n1 e handoff --commit "$c2" --reason "c2" >/dev/null
  brief=$("$bp3_bin" q host-demo n n1 brief | jq -r .brief)
  echo "$brief" | grep -F "Previous round:"
  echo "$brief" | grep -qF "Delta re-grade: run \`make check-full\`"
  if echo "$brief" | grep -qF "./scripts/receipt"; then
    echo "FAIL: hardcoded ./scripts/receipt leaked into host delta brief" >&2
    exit 1
  fi
)

echo ""
echo "== 2. Ticket #93: Mixed-envelope tool check (4/4) & discovery-scoped teach card =="
mix="$work/esc3-mock"
mkdir -p "$mix/bin"
git -C "$mix" init -q -b master
git -C "$mix" config user.email demo@bp3.local
git -C "$mix" config user.name demo
echo "# esc3-mock" > "$mix/README.md"
git -C "$mix" add README.md && git -C "$mix" commit -qm "init"
(cd "$mix" && "$bp3_bin" init-repo --lifecycle alpha --domain llm-tool >/dev/null)
cat > "$mix/bin/esc3-mock" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in
  health)
    printf '%s\n' '{"ok":true,"status":200,"data":{"status":"ok","version":"0.9.0","binary":"esc3-mock"}}'
    exit 0 ;;
  schema)
    printf '%s\n' '{"ok":true,"status":200,"data":{"version":"0.9.0","verbs":["health","schema","plan"],"verb_docs":[{"name":"plan","summary":"Plan the day","usage":"esc3-mock plan"}],"error_codes":["E_USAGE","E_CONFLICT"],"exit_codes":{"ok":0,"usage":2,"internal":1},"data_wire_format":["ok: {\"ok\":true,\"data\":...}","err: {\"ok\":false,\"error\":{\"code\":\"E_*\",\"message\":\"...\",\"facts\":{},\"hint\":\"...\"}}"]}}'
    exit 0 ;;
  *)
    printf '%s\n' '{"ok":true,"data":{"planned":true}}'
    exit 0 ;;
esac
SH
chmod +x "$mix/bin/esc3-mock"
"$bp3_bin" repo add "$mix" --name esc3-mock >/dev/null

"$bp3_bin" tool check esc3-mock --format table
card=$("$bp3_bin" tool teach esc3-mock)
echo "$card"
echo "$card" | grep -qF "## Discovery probe wire contract (health & schema — Dewey 4-class HTTP JSON)"
echo "$card" | grep -qF "## Data wire contract"
echo "$card" | grep -qF "## Exit codes"
[ "$(printf '%s' "$card" | wc -c | tr -d ' ')" -le 4096 ]

echo ""
echo "== 3. Offline fallback omits unverified Dewey probe wire section =="
off=$("$bp3_bin" tool teach esc3-mock --offline)
echo "$off"
if echo "$off" | grep -qF "Dewey 4-class HTTP JSON"; then
  echo "FAIL: offline teach card claimed unverified Dewey wire contract" >&2
  exit 1
fi

echo ""
echo "== 4. Refusal path: malformed data_wire_format fails closed =="
bad="$work/bad-wire"
mkdir -p "$bad/bin"
git -C "$bad" init -q -b master
git -C "$bad" config user.email demo@bp3.local
git -C "$bad" config user.name demo
echo "# bad-wire" > "$bad/README.md"
git -C "$bad" add README.md && git -C "$bad" commit -qm "init"
(cd "$bad" && "$bp3_bin" init-repo --lifecycle alpha --domain llm-tool >/dev/null)
cat > "$bad/bin/bad-wire" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in
  health) printf '%s\n' '{"ok":true,"status":200,"data":{"status":"ok","version":"0.1.0","binary":"bad-wire"}}'; exit 0 ;;
  schema) printf '%s\n' '{"ok":true,"status":200,"data":{"version":"0.1.0","verbs":["health","schema"],"error_codes":["E_USAGE"],"exit_codes":{"ok":0},"data_wire_format":123}}'; exit 0 ;;
esac
SH
chmod +x "$bad/bin/bad-wire"
"$bp3_bin" repo add "$bad" --name bad-wire >/dev/null
rc=0
bad_out=$("$bp3_bin" tool check bad-wire --format json) || rc=$?
echo "bad-wire check rc=$rc: $bad_out"
[ "$rc" -eq 1 ]
echo "$bad_out" | jq -e '.ok == false and (.results[0].checks[] | select(.name == "schema") | .ok == false and (.detail | contains("data_wire_format")))' >/dev/null

echo ""
echo "demo: ok"
