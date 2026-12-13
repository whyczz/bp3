#!/usr/bin/env bash
# Runnable sandbox demo for 2026-12-13-pi-codemode-metrics-and-test-only-warden (#89, #90).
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
export BP3_HARNESS=pi
export BP3_MODEL=claude-sonnet-4-6
mkdir -p "$work/home" "$work/desks" "$work/pi-sessions" "$work/empty"

repo="$work/demo-repo"
mkdir -p "$repo/plans" "$repo/test"
cp "$root"/plans/*.yaml "$repo/plans/"
git -C "$repo" init -q -b master
git -C "$repo" config user.email demo@bp3.local
git -C "$repo" config user.name demo
printf '{"version":1,"repo":"demo-repo","lifecycle":"alpha"}\n' > "$repo/backpack.json"
echo base > "$repo/app.ml"
git -C "$repo" add . && git -C "$repo" commit -qm "init"

now_iso() { date -u +"%Y-%m-%dT%H:%M:%S.000Z"; }

echo "== 1. Ticket #89: Helper-composed Pi codemode handoff attribution =="
(
  cd "$repo"
  "$bp3_bin" q c q-cm --type default >/dev/null
  "$bp3_bin" q q-cm c n1 --kind code >/dev/null
  "$bp3_bin" q q-cm c n2 --kind code >/dev/null
  t0=$(now_iso); sleep 1

  echo v1 >> app.ml && git add app.ml && git commit -qm "n1: work"
  sha1=$(git rev-parse HEAD)
  t1=$(now_iso)
  ho_json=$("$bp3_bin" q q-cm n n1 e handoff --commit "$sha1" --reason "helper handoff")
  sleep 1
  "$bp3_bin" q q-cm n n1 e grade --verdict ship --reason "ok" >/dev/null
  sleep 1

  echo v2 >> app.ml && git add app.ml && git commit -qm "n2: work"
  sha2=$(git rev-parse HEAD)
  t2=$(now_iso)
  "$bp3_bin" q q-cm n n2 e handoff --commit "$sha2" --reason "external" >/dev/null
  read_json=$("$bp3_bin" q q-cm n n2 r)
  sleep 1
  grade_json=$("$bp3_bin" q q-cm n n2 e grade --verdict ship --reason "ok")

  ho_esc=$(jq -Rs . <<< "$ho_json")
  rd_esc=$(jq -Rs . <<< "$read_json")
  gr_esc=$(jq -Rs . <<< "$grade_json")

  cat > "$work/pi-sessions/2026-12-13T10-00-00-000Z_pi-cm-demo.jsonl" <<EOF
{"type":"session","id":"pi-cm-demo","cwd":"$repo"}
{"type":"message","id":"u1","timestamp":"$t0","message":{"role":"user","content":"run q-cm"}}
{"type":"message","id":"a1","timestamp":"$t1","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"c1","name":"codemode","arguments":{"code":"await handoffNode(node, sha);"}}],"usage":{"input":120,"output":30,"cacheRead":0,"cacheWrite":0,"totalTokens":150}}}
{"type":"message","id":"r1","timestamp":"$t1","message":{"role":"toolResult","toolCallId":"c1","toolName":"codemode","content":[{"type":"text","text":$ho_esc}],"isError":false}}
{"type":"message","id":"a2","timestamp":"$t2","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"c2","name":"codemode","arguments":{"code":"await readNode(node);"}}],"usage":{"input":80,"output":10,"cacheRead":0,"cacheWrite":0,"totalTokens":90}}}
{"type":"message","id":"r2","timestamp":"$t2","message":{"role":"toolResult","toolCallId":"c2","toolName":"codemode","content":[{"type":"text","text":$rd_esc}],"isError":false}}
{"type":"message","id":"a3","timestamp":"$t2","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"c3","name":"codemode","arguments":{"code":"await gradeNode(node, 'ship');"}}],"usage":{"input":80,"output":10,"cacheRead":0,"cacheWrite":0,"totalTokens":90}}}
{"type":"message","id":"r3","timestamp":"$t2","message":{"role":"toolResult","toolCallId":"c3","toolName":"codemode","content":[{"type":"text","text":$gr_esc}],"isError":false}}
EOF

  scrape=$("$bp3_bin" q q-cm metrics scrape --pi-dir "$work/pi-sessions")
  echo "$scrape" | jq '{n1: .nodes.n1 | {authored, author_missing}, n2: .nodes.n2 | {authored, author_missing}}'
  jq -e '.nodes.n1.authored == 1 and .nodes.n1.author_missing == 0 and .nodes.n2.authored == 0 and .nodes.n2.author_missing == 1' <<< "$scrape" >/dev/null
)

echo ""
echo "== 2. Ticket #90: Strictly additive test-only post-land split in Warden =="
(
  cd "$repo"
  git checkout -q -b quest/2026-12-13-qdemo
  mkdir -p docs/quests/2026-12-13-qdemo
  cat > docs/quests/2026-12-13-qdemo/quest.json <<'EOF'
{"version":1,"quest":"2026-12-13-qdemo","status":"proposed","date":"2026-12-13","title":"Demo","tldr":"Post-land test coverage split.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","success_picture":["s"]},"scope":{"in":["i"],"out":["o"]},"nodes":[{"id":"node-1","title":"Base","tldr":"Land base code.","kind":"code","lane":"micro","intent":"i","output":"app.ml","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
  git add docs/quests/2026-12-13-qdemo/quest.json && git commit -qm "docs: frame qdemo"
  "$bp3_bin" q c 2026-12-13-qdemo --file docs/quests/2026-12-13-qdemo/quest.json >/dev/null
  echo base_feat >> app.ml && git add app.ml && git commit -qm "feat: base"
  s1=$(git rev-parse HEAD)
  "$bp3_bin" q 2026-12-13-qdemo n node-1 e handoff --commit "$s1" --reason "base" >/dev/null
  "$bp3_bin" q 2026-12-13-qdemo n node-1 e grade --verdict ship --reason "ok" >/dev/null

  echo "-- 2a. Strictly additive test-only commit (+3 -0) -> Minor post_land_test_coverage, 0 Major --"
  printf 'let t1 = true\nlet t2 = true\n' > test/test_materials.ml
  printf 'export const ok = true;\n' > extension.test.mjs
  git add test/test_materials.ml extension.test.mjs && git commit -qm "test: add extra coverage"
  w1=$("$bp3_bin" warden 2026-12-13-qdemo --no-sessions)
  echo "$w1" | jq '[.findings[] | {rule, severity, observed}]'
  jq -e 'any(.findings[]; .rule == "post_land_test_coverage" and .severity == "minor" and .observed == "1 commits") and all(.findings[]; .rule != "post_land_bugfix")' <<< "$w1" >/dev/null

  echo "-- 2b. Weakening an existing test line (+1 -1) -> fails closed to Major post_land_bugfix --"
  printf 'let t1 = true\nlet t2 = false\n' > test/test_materials.ml
  git add test/test_materials.ml && git commit -qm "test: edit existing assertion"
  w2=$("$bp3_bin" warden 2026-12-13-qdemo --no-sessions)
  echo "$w2" | jq '[.findings[] | {rule, severity, observed}]'
  jq -e 'any(.findings[]; .rule == "post_land_bugfix" and .severity == "major" and .observed == "1 commits")' <<< "$w2" >/dev/null
)

echo ""
echo "demo: ok"
