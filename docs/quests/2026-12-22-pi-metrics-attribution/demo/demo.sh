#!/usr/bin/env bash
# Runnable demo for 2026-12-22-pi-metrics-attribution (#149, #150, #152).
# Exercises cross-directory bound Pi author attribution, micro-lane grader
# diagnostics, and Pi missing_tool_result step/tool_call_id/session reporting
# inside an isolated scratch sandbox (zero writes to real bp3.sqlite).
set -euo pipefail

root=$(cd "$(dirname "$0")/../../../.." && pwd)
bin="$root/_build/default/src/quest/main.exe"
[ -x "$bin" ] || { echo "Build first: dune build src/quest/main.exe" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/repo/bin" "$work/repo/plans" "$work/home"
cp "$root/bin/bp3" "$work/repo/bin/"
cp "$bin" "$work/g-bin"
cp "$root"/plans/*.yaml "$work/repo/plans/"

cd "$work/repo"
git init -q -b master
git config user.email demo@example.com
git config user.name demo
printf '{"version":1,"repo":"pi-demo","lifecycle":"alpha"}\n' > backpack.json
echo init > app.txt
git add .
git commit -qm "init"

export HOME="$work/home"
export BP3_DB="$work/bp3.sqlite"
export BP3_DESKS_DIR="$work/desks"
export BP3_HARNESS=pi
export BP3_MODEL=claude-sonnet-4-6
bp() { BP3_Q_BIN="$work/g-bin" ./bin/bp3 "$@"; }
now_iso() { date -u +"%Y-%m-%dT%H:%M:%S.000Z"; }

echo "=== Demo 1 (#149): Cross-directory bound Pi author attribution ==="
repo_real=$(pwd -P)
repo_slug="--$(printf '%s' "${repo_real#/}" | tr '/\\:' '---')--"
mkdir -p "$HOME/.pi/agent/sessions/$repo_slug" "$HOME/.pi/agent/sessions/--outside-launch-dir--" "$work/empty-pi"
printf '{"type":"session","id":"unrelated-repo","cwd":"%s"}\n' "$repo_real" \
  > "$HOME/.pi/agent/sessions/$repo_slug/2026-12-22T09-00-00-000Z_unrelated-repo.jsonl"

bp q c q-xdir --type default >/dev/null
bp q q-xdir c n1 --kind code >/dev/null
t0=$(now_iso); sleep 1
echo xdir >> app.txt; git add app.txt; git commit -qm xdir
sha_x=$(git rev-parse HEAD)
t1=$(now_iso)
PI_SESSION_ID=pi-xdir-demo bp q q-xdir n n1 e handoff --commit "$sha_x" --reason "xdir demo" >/dev/null
sleep 1
bp q q-xdir n n1 e grade --verdict ship --reason "ok" >/dev/null

cat > "$HOME/.pi/agent/sessions/--outside-launch-dir--/2026-12-22T18-00-00-000Z_pi-xdir-demo.jsonl" <<EOF
{"type":"session","id":"pi-xdir-demo","cwd":"/tmp/outside-launch"}
{"type":"message","id":"u1","timestamp":"$t0","message":{"role":"user","content":"cd repo && work"}}
{"type":"message","id":"a1","timestamp":"$t1","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"c1","name":"codemode","arguments":{"code":"await handoff();"}}],"usage":{"input":180,"output":25,"cacheRead":0,"cacheWrite":0,"totalTokens":205}}}
{"type":"message","id":"r1","timestamp":"$t1","message":{"role":"toolResult","toolCallId":"c1","toolName":"codemode","content":[{"type":"text","text":"done"}],"isError":false}}
EOF

out_x=$(bp q q-xdir metrics scrape)
echo "default scrape: $(jq -c '{ok, authored: .nodes.n1.authored, author_missing: .nodes.n1.author_missing, has_author_joins: (.nodes.n1 | has("author_joins"))}' <<< "$out_x")"
out_iso=$(bp q q-xdir metrics scrape --pi-dir "$work/empty-pi")
echo "explicit --pi-dir: $(jq -c '{ok, authored: .nodes.n1.authored, author_joins: .nodes.n1.author_joins}' <<< "$out_iso")"
hlog_x=$(bp warden human-log --session pi-xdir-demo --format json)
echo "warden human-log: $(jq -c '{ok, session_id}' <<< "$hlog_x")"

echo "=== Demo 2 (#150): Micro-lane delayed completion vs time_window vs missing_transcript ==="
mkdir -p "$work/pi-micro" docs/quests/q-micro
cat > docs/quests/q-micro/quest.json <<'JSON'
{
  "version": 1,
  "quest": "q-micro",
  "status": "proposed",
  "title": "Micro Lane Demo",
  "tldr": "Demonstrate micro-lane delayed completion and unmeasured diagnostics.",
  "bump": "patch",
  "chapters": {
    "nodes": [
      {"id": "n-delay", "title": "n-delay", "lane": "micro", "intent": "in-window", "output": "a", "acceptance": {"objective": "a", "prove_by": ["make check"], "done_when": "ok"}},
      {"id": "n-late", "title": "n-late", "lane": "micro", "intent": "late flush", "output": "b", "acceptance": {"objective": "b", "prove_by": ["make check"], "done_when": "ok"}},
      {"id": "n-absent", "title": "n-absent", "lane": "micro", "intent": "absent", "output": "c", "acceptance": {"objective": "c", "prove_by": ["make check"], "done_when": "ok"}}
    ]
  }
}
JSON
git add docs/quests/q-micro/quest.json; git commit -qm "micro spec"
bp q c q-micro --type default >/dev/null
for nd in n-delay n-late n-absent; do bp q q-micro c "$nd" --kind code >/dev/null; done
echo m1 >> app.txt; git add app.txt; git commit -qm m1; sha_m1=$(git rev-parse HEAD)
echo m2 >> app.txt; git add app.txt; git commit -qm m2; sha_m2=$(git rev-parse HEAD)
echo m3 >> app.txt; git add app.txt; git commit -qm m3; sha_m3=$(git rev-parse HEAD)
bp q q-micro n n-delay e handoff --commit "$sha_m1" --reason "m1" >/dev/null
bp q q-micro n n-late e handoff --commit "$sha_m2" --reason "m2" >/dev/null
bp q q-micro n n-absent e handoff --commit "$sha_m3" --reason "m3" >/dev/null
tm0=$(now_iso); sleep 1; tm1=$(now_iso)
cat > "$work/pi-micro/2026-12-22T18-05-00-000Z_pi-demo-delay.jsonl" <<EOF
{"type":"session","id":"pi-demo-delay","cwd":"$work/repo"}
{"type":"message","id":"u1","timestamp":"$tm0","message":{"role":"user","content":"Grade n-delay [correctness] at ${sha_m1:0:7} in quest q-micro, cycle 1."}}
{"type":"message","id":"a1","timestamp":"$tm1","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"text","text":"VERDICT: ship"}],"usage":{"input":100,"output":15,"cacheRead":0,"cacheWrite":0,"totalTokens":115}}}
EOF
for nd in n-delay n-late n-absent; do bp q q-micro n "$nd" e grade --verdict ship --reason "ok" >/dev/null; done
sleep 2; tm2=$(now_iso)
cat > "$work/pi-micro/2026-12-22T18-05-00-000Z_pi-demo-late.jsonl" <<EOF
{"type":"session","id":"pi-demo-late","cwd":"$work/repo"}
{"type":"message","id":"u1","timestamp":"$tm0","message":{"role":"user","content":"Grade n-late [correctness] at ${sha_m2:0:7} in quest q-micro, cycle 1."}}
{"type":"message","id":"a1","timestamp":"$tm2","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"text","text":"VERDICT: ship"}],"usage":{"input":100,"output":15,"cacheRead":0,"cacheWrite":0,"totalTokens":115}}}
EOF
out_m=$(bp q q-micro metrics scrape --pi-dir "$work/pi-micro")
echo "micro scrape: $(jq -c '{ok, delay: .nodes["n-delay"].self_checked, late: .nodes["n-late"].role_joins, absent: .nodes["n-absent"].role_joins}' <<< "$out_m")"

echo "=== Demo 3 (#152): Interrupted codemode wait reports session_id + step + tool_call_id ==="
mkdir -p "$work/pi-mtr"
bp q c q-mtr --type default >/dev/null
bp q q-mtr c n1 --kind code >/dev/null
echo mtr >> app.txt; git add app.txt; git commit -qm mtr; sha_mtr=$(git rev-parse HEAD)
bp q q-mtr n n1 e handoff --commit "$sha_mtr" --reason "mtr" >/dev/null
t_i0=$(now_iso); sleep 1; t_i1=$(now_iso)
cat > "$work/pi-mtr/2026-12-22T18-10-00-000Z_pi-demo-interrupted.jsonl" <<EOF
{"type":"session","id":"pi-demo-interrupted","cwd":"$work/repo"}
{"type":"message","id":"u1","timestamp":"$t_i0","message":{"role":"user","content":"Grade n1 [correctness] at ${sha_mtr:0:7} in quest q-mtr, cycle 1."}}
{"type":"message","id":"a1","timestamp":"$t_i0","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"call_demo_wait_1","name":"codemode","arguments":{"code":"await waitForReceipt();"}}],"usage":{"input":110,"output":20,"cacheRead":0,"cacheWrite":0,"totalTokens":130}}}
{"type":"message","id":"a2","timestamp":"$t_i1","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"text","text":"VERDICT: ship"}],"usage":{"input":120,"output":15,"cacheRead":0,"cacheWrite":0,"totalTokens":135}}}
EOF
bp q q-mtr n n1 e grade --verdict ship --reason "ok" >/dev/null
rc=0
out_i=$(bp q q-mtr metrics scrape --pi-dir "$work/pi-mtr") || rc=$?
echo "interrupted scrape (exit=$rc): $(jq -c '{ok, mismatched: .nodes.n1.mismatched, role_joins: .nodes.n1.role_joins}' <<< "$out_i")"
[ "$rc" -eq 1 ]

echo "demo: ok"
