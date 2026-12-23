#!/usr/bin/env bash
# Runnable demo for 2026-12-22-release-freshness-and-progress (#151 & #153).
# Runs strictly in an isolated mktemp sandbox; never touches the real repo or ~/.local.
set -euo pipefail

repo=$(cd "$(dirname "$0")/../../../.." && pwd)
qbin="$repo/_build/default/src/quest/main.exe"
[ -x "$qbin" ] || { echo "Build first: make check" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-demo-release-fresh.XXXXXX")
work=$(cd "$work" && pwd -P)
trap 'rm -rf -- "$work"' EXIT

export BP3_Q_BIN="$qbin"
export BP3_DB="$work/bp3.sqlite"
export BP3_GLOBAL_HOME="$work/home"
export BP3_TOOL_BIN_DIR="$work/bin"
export BP3_TOOL_PI_EXT_DIR="$work/pi-ext"
export BP3_DESKS_DIR="$work/desks"
export BP3_HARNESS="pi" BP3_MODEL="demo-model"
mkdir -p "$BP3_GLOBAL_HOME" "$BP3_TOOL_BIN_DIR" "$BP3_TOOL_PI_EXT_DIR" "$BP3_DESKS_DIR"

echo "=== Demo 1 (#151): Stale tool binary rejected before linking/skills; fresh build succeeds ==="
cap="$work/cap-demo"
mkdir -p "$cap/bin"
cat > "$cap/bin/cap-demo" <<'BIN'
#!/bin/sh
case "$1" in
  health) printf '{"ok":true,"status":200,"data":{"status":"ok","version":"0.1.0","binary":"cap-demo"}}\n' ;;
  schema) printf '{"ok":true,"status":200,"data":{"version":"0.1.0","verbs":["health","schema","old-verb"],"error_codes":["E_USAGE"],"exit_codes":{"ok":0,"caller":2}}}\n' ;;
  *) exit 2 ;;
esac
BIN
chmod +x "$cap/bin/cap-demo"
printf '0.1.0\n' > "$cap/VERSION"
cat > "$cap/context.json" <<'JSON'
{"version":1,"repo":"cap-demo","summary":"Demo llm-tool","chapters":{"terms":{"terms":[{"name":"item","definition":"item"}]},"rules":{"languages":[{"name":"bash","ext":[".sh"],"files":[],"shebang":["sh"],"runs_in":[],"libs":[]}],"data":{"ext":[".json"],"files":[]},"surfaces":{"bp3_cli":[],"skills":"md","driven_harnesses":[],"forbidden_without_signoff":[]},"rules":[{"id":"r1","severity":"major","scope":"stack","enforcement":"owner_signoff","text":"ok"}],"signoffs":[{"date":"2026-12-22","who":"owner","owner_words":"ok","signed":"ok"}]}}}
JSON
cat > "$cap/backpack.json" <<'JSON'
{"version":1,"repo":"cap-demo","lifecycle":"alpha","domain":"llm-tool","tool":{"bin":"cap-demo"}}
JSON
git -C "$cap" init -q -b master
git -C "$cap" config user.email demo@local && git -C "$cap" config user.name demo
git -C "$cap" add . && git -C "$cap" commit -qm "init v0.1.0"
git -C "$cap" tag -a v0.1.0 -m "v0.1.0"
"$qbin" repo add "$cap" --name cap-demo >/dev/null

echo "$ BP3_DECIDER=human bp3 release --commit HEAD --bump minor --no-gh  # stale v0.1.0 binary"
rc=0
stale_out=$(cd "$cap" && BP3_ROOT="$cap" BP3_DECIDER=human "$qbin" release --commit HEAD --bump minor --no-gh) || rc=$?
[ "$rc" -eq 1 ]
echo "$stale_out" | jq -c '{ok, code: .error.code, tag, deploy_status, built: .deployments[0].built, retry: .retry_commands}'
[ ! -e "$BP3_TOOL_BIN_DIR/cap-demo" ]
[ ! -e "$BP3_GLOBAL_HOME/.pi/agent/skills/cap-demo/SKILL.md" ]
echo "-> Confirmed: zero stale symlink or SKILL.md written."

cat > "$cap/build.sh" <<'EOF'
#!/bin/sh
set -e
ver=$(tr -d ' \t\r\n' < VERSION)
cat > bin/cap-demo <<BIN
#!/bin/sh
case "\$1" in
  health) printf '{"ok":true,"status":200,"data":{"status":"ok","version":"$ver","binary":"cap-demo"}}\n' ;;
  schema) printf '{"ok":true,"status":200,"data":{"version":"$ver","verbs":["health","schema","fresh-verb"],"error_codes":["E_USAGE"],"exit_codes":{"ok":0,"caller":2}}}\n' ;;
  *) exit 2 ;;
esac
BIN
chmod +x bin/cap-demo
EOF
chmod +x "$cap/build.sh"
cat > "$cap/backpack.json" <<'JSON'
{"version":1,"repo":"cap-demo","lifecycle":"alpha","domain":"llm-tool","tool":{"bin":"cap-demo","build":["./build.sh"]}}
JSON
git -C "$cap" add build.sh backpack.json && git -C "$cap" commit -qm "add tool.build"
echo "$ BP3_DECIDER=human bp3 release --commit HEAD --bump patch --no-gh  # rebuilt v0.2.1"
fresh_out=$(cd "$cap" && BP3_ROOT="$cap" BP3_DECIDER=human "$qbin" release --commit HEAD --bump patch --no-gh)
echo "$fresh_out" | jq -c '{ok, tag, deploy_status, built: .deployments[0].built}'
grep -qF "v0.2.1" "$BP3_GLOBAL_HOME/.pi/agent/skills/cap-demo/SKILL.md"
grep -qF "fresh-verb" "$BP3_GLOBAL_HOME/.pi/agent/skills/cap-demo/SKILL.md"
echo "-> Confirmed: fresh v0.2.1 binary linked and v0.2.1 skill installed."

echo
echo "=== Demo 2 (#153): Piped non-TTY bp3 release --progress streams live heartbeat ==="
hb="$work/hb-demo"
mkdir -p "$hb/plans"
cp "$repo"/plans/*.yaml "$hb/plans/"
printf '{"version":1,"repo":"hb-demo","lifecycle":"alpha"}\n' > "$hb/backpack.json"
echo base > "$hb/a.txt"
git -C "$hb" init -q -b master
git -C "$hb" config user.email demo@local && git -C "$hb" config user.name demo
git -C "$hb" add . && git -C "$hb" commit -qm "base"
base_sha=$(git -C "$hb" rev-parse master)
git -C "$hb" checkout -q -b quest/q-demo "$base_sha"
mkdir -p "$hb/docs/quests/q-demo"
cat > "$hb/docs/quests/q-demo/quest.json" <<'JSON'
{"version":1,"quest":"q-demo","status":"proposed","date":"2026-12-22","title":"Demo","tldr":"Demo quest.","bump":"patch","chapters":{"nodes":[{"id":"node-demo-1-sample","node":"demo.1","title":"sample","tldr":"Demo direct node for piped heartbeat.","kind":"direct","intent":"demo","output":"q.txt","acceptance":{"objective":"ok","prove_by":["true"],"done_when":"ok"}}]}}
JSON
git -C "$hb" add docs/quests/q-demo/quest.json && git -C "$hb" commit -qm "docs: frame q-demo"
BP3_ROOT="$hb" "$qbin" q c q-demo --file "$hb/docs/quests/q-demo/quest.json" >/dev/null
echo feat > "$hb/q.txt"
git -C "$hb" add q.txt && git -C "$hb" commit -qm "feat: demo"
q_sha=$(git -C "$hb" rev-parse HEAD)
BP3_ROOT="$hb" "$qbin" q q-demo n node-demo-1-sample e handoff --commit "$q_sha" --reason "demo" >/dev/null
git -C "$hb" checkout -q master
echo drift > "$hb/drift.txt"
git -C "$hb" add drift.txt && git -C "$hb" commit -qm "chore: drift"

echo "$ BP3_DECIDER=human bp3 release q-demo --no-gh --no-deploy --progress  (piped non-TTY)"
(cd "$hb" && BP3_ROOT="$hb" BP3_DECIDER=human BP3_RELEASE_HEARTBEAT_S=0.2 \
  BP3_RELEASE_VERIFY_CMD="sleep 0.55" \
  "$qbin" release q-demo --no-gh --no-deploy --progress >"$work/hb.out" 2>"$work/hb.err" </dev/null)
echo "--- stderr (flushed progress + heartbeat) ---"
cat "$work/hb.err"
echo "--- stdout (single JSON verdict) ---"
jq -c '{ok, tag, strategy, verified_merged}' "$work/hb.out"
grep -qE "bp3 release: verify: custom still running, elapsed [0-9]+s" "$work/hb.err"
echo "demo: ok"
