#!/usr/bin/env bash
# Sandboxed runnable demo for quest 2026-11-27-single-cli.
# Uses a scratch mktemp directory and never mutates the real repository or $HOME.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../../.." && pwd)"
MAIN_BIN="${BP3_BIN:-$REPO_ROOT/_build/default/src/quest/main.exe}"
if [ ! -x "$MAIN_BIN" ]; then
  echo "error: build main.exe first (dune build src/quest/main.exe): $MAIN_BIN" >&2
  exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PREFIX_DIR="$TMP/prefix"
HOME_DIR="$TMP/home"
AGY_CFG="$TMP/agy/settings.json"
HOST_REPO="$TMP/host"
export BP3_DB="$TMP/bp3.sqlite"

VERSION="$(sed -n 's/.*bp3_version = "\(.*\)".*/\1/p' "$REPO_ROOT/src/quest/gitx.ml" | head -1)"
OS="$(uname -s | tr '[:upper:]' '[:lower:]')"
ARCH="$(uname -m)"
mkdir -p "$TMP/dist" "$PREFIX_DIR/bin" "$HOME_DIR" "$TMP/agy"
ART="$TMP/dist/bp3-v$VERSION-$OS-$ARCH"
cp "$MAIN_BIN" "$ART"
(cd "$TMP/dist" && shasum -a 256 "$(basename "$ART")" > "$(basename "$ART").sha256")

echo "=== 1. Single-binary install + legacy bp3-q cleanup ==="
printf '#!/usr/bin/env bash\necho 0.13.0\n' > "$PREFIX_DIR/bin/bp3-q"
printf '#!/usr/bin/env bash\nexit 2\n' > "$PREFIX_DIR/bin/bp3"
chmod +x "$PREFIX_DIR/bin/bp3-q" "$PREFIX_DIR/bin/bp3"
printf '{"keepMe":true}\n' > "$AGY_CFG"

OUT_INST="$(PREFIX="$PREFIX_DIR" BP3_GLOBAL_HOME="$HOME_DIR" BP3_AGY_SETTINGS="$AGY_CFG" "$REPO_ROOT/scripts/install-bp3.sh" "$ART")"
echo "$OUT_INST"
echo "$OUT_INST" | grep -q "installed bp3 $VERSION -> $PREFIX_DIR/bin/bp3 (was: 0.13.0)"
[ -x "$PREFIX_DIR/bin/bp3" ]
[ ! -e "$PREFIX_DIR/bin/bp3-q" ]
! head -c 2 "$PREFIX_DIR/bin/bp3" | grep -q '^#!'
echo "verified: $PREFIX_DIR/bin/bp3 is compiled binary; stale bp3-q deleted."

echo ""
echo "=== 2. Host-repo dogfood from nested subdir (ONLY single bp3 on PATH, zero bp3-q) ==="
mkdir -p "$HOST_REPO/sub/deep"
git -C "$HOST_REPO" init -q -b master
git -C "$HOST_REPO" config user.email "demo@bp3.local"
git -C "$HOST_REPO" config user.name "bp3 demo"
echo "hello" > "$HOST_REPO/README.md"
git -C "$HOST_REPO" add README.md
git -C "$HOST_REPO" commit -q -m "chore: init host repo"

VER_OUT="$(cd "$HOST_REPO/sub/deep" && env -u BP3_ROOT PATH="$PREFIX_DIR/bin:/usr/bin:/bin" bp3 --version)"
echo "bp3 --version -> $VER_OUT"
[ "$VER_OUT" = "$VERSION" ]

INIT_OUT="$(cd "$HOST_REPO/sub/deep" && env -u BP3_ROOT PATH="$PREFIX_DIR/bin:/usr/bin:/bin" bp3 init-repo)"
echo "bp3 init-repo -> $INIT_OUT"
echo "$INIT_OUT" | grep -q '"ok":true'
[ -f "$HOST_REPO/backpack.toml" ]

CFG_OUT="$(cd "$HOST_REPO/sub/deep" && env -u BP3_ROOT PATH="$PREFIX_DIR/bin:/usr/bin:/bin" bp3 config)"
echo "bp3 config (from sub/deep) -> $CFG_OUT"
echo "$CFG_OUT" | grep -q '"mode":"host"'
echo "$CFG_OUT" | grep -q '"repo":"host"'

Q_OUT="$(cd "$HOST_REPO/sub/deep" && env -u BP3_ROOT PATH="$PREFIX_DIR/bin:/usr/bin:/bin" bp3 q c demo-q)"
echo "bp3 q c demo-q -> $Q_OUT"
echo "$Q_OUT" | grep -q '"ok":true'

CHK_OUT="$(cd "$HOST_REPO/sub/deep" && env -u BP3_ROOT BP3_GLOBAL_HOME="$HOME_DIR" PATH="$PREFIX_DIR/bin:/usr/bin:/bin" bp3 skills check)"
echo "bp3 skills check -> $CHK_OUT"
echo "$CHK_OUT" | grep -q '"ok":true'

echo ""
echo "=== 3. Self dev stub hygiene, fail-open hooks, and refusals ==="
LINES="$(wc -l < "$REPO_ROOT/bin/bp3" | tr -d ' ')"
echo "bin/bp3 line count: $LINES (<= 35), bp3-q refs: $(grep -c 'bp3-q' "$REPO_ROOT/bin/bp3" || true)"
[ "$LINES" -le 35 ]
[ "$(grep -c 'bp3-q' "$REPO_ROOT/bin/bp3" || true)" -eq 0 ]
[ ! -e "$REPO_ROOT/scripts/bp3-shim" ]

# Cold clone fail-open hook when _build/ is absent
printf '{}' | BP3_Q_BIN="$TMP/nonexistent" "$REPO_ROOT/bin/bp3" q hooks 2>"$TMP/hook.err"
echo "cold q hooks (exit 0): $(cat "$TMP/hook.err")"

# Refusal: missing binary on non-hook command -> exit 2
set +e
BP3_Q_BIN="$TMP/nonexistent" "$REPO_ROOT/bin/bp3" q r </dev/null >/dev/null 2>"$TMP/nobin.err"
RC_NOBIN=$?
# Refusal: --mode flag rejected on skills install -> exit 2
BP3_GLOBAL_HOME="$HOME_DIR" PATH="$PREFIX_DIR/bin:/usr/bin:/bin" bp3 skills install --mode host >/dev/null 2>"$TMP/mode.err"
RC_MODE=$?
set -e
echo "missing binary non-hook (exit $RC_NOBIN): $(cat "$TMP/nobin.err")"
echo "skills install --mode host (exit $RC_MODE): $(cat "$TMP/mode.err")"
[ "$RC_NOBIN" -eq 2 ]
[ "$RC_MODE" -eq 2 ]
grep -q "derived from the repo" "$TMP/mode.err"

echo ""
echo "DEMO PASS: all 3 single-cli scenarios verified in scratch sandbox."
