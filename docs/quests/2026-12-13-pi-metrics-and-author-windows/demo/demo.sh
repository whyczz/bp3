#!/usr/bin/env bash
# Runnable scratch demo for quest 2026-12-13-pi-metrics-and-author-windows (#99, #100).
# Runs entirely inside mktemp -d with an isolated BP3_DB; never mutates repo state.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/../../../.." && pwd)
BP3_BIN="$REPO_ROOT/_build/default/src/quest/main.exe"
if [ ! -x "$BP3_BIN" ]; then
  echo "ERROR: built binary missing at $BP3_BIN; run 'dune build src/quest/main.exe' first." >&2
  exit 1
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/repo/bin" "$TMP/repo/plans" "$TMP/home" "$TMP/desks" "$TMP/empty" "$TMP/pi-cm" "$TMP/agy-roles" "$TMP/pi-w"
cp "$REPO_ROOT/bin/bp3" "$TMP/repo/bin/"
cp "$REPO_ROOT"/plans/*.yaml "$TMP/repo/plans/"

cd "$TMP/repo"
git init -q -b master
git config user.email demo@bp3.local
git config user.name "bp3 demo"
printf '{"version":1,"repo":"demo-99-100","lifecycle":"alpha"}\n' > backpack.json
echo base > app.txt
git add . && git commit -qm "init"

export HOME="$TMP/home"
export BP3_DESKS_DIR="$TMP/desks"
export BP3_DB="$TMP/bp3.sqlite"
export BP3_HARNESS=pi BP3_MODEL=claude-sonnet-4-6

bp() { BP3_Q_BIN="$BP3_BIN" ./bin/bp3 "$@"; }
now_iso() { date -u +"%Y-%m-%dT%H:%M:%S.000Z"; }

echo "=== 1. Ticket #99: Pi codemode wrapped receipt + spanning [sc_start, sc_end] ==="
t_call_before=$(now_iso)
sleep 1
bp q c q-cm --type default >/dev/null
bp q q-cm c n1 --kind code >/dev/null
bp q q-cm c n2 --kind code >/dev/null
sleep 1

echo n1 >> app.txt && git add app.txt && git commit -qm "n1"
sha1=$(git rev-parse HEAD)
t_res1=$(now_iso)
rcpt1=$(bp q q-cm n n1 e handoff --commit "$sha1" --reason "n1")
sleep 1
bp q q-cm n n1 e grade --verdict ship --reason "ok" >/dev/null
sleep 1

echo n2 >> app.txt && git add app.txt && git commit -qm "n2"
sha2=$(git rev-parse HEAD)
t_n2=$(now_iso)
bp q q-cm n n2 e handoff --commit "$sha2" --reason "n2" >/dev/null
n2_read=$(bp q q-cm n n2 r)
bp q q-cm n n2 e grade --verdict ship --reason "ok" >/dev/null

rcpt1_wrap=$(jq -cn --arg out "stdout: $rcpt1" '{stdout:$out,exitCode:0}' | jq -Rs .)
n2_read_wrap=$(jq -cn --arg out "$n2_read" '{stdout:$out,exitCode:0}' | jq -Rs .)

cat > "$TMP/pi-cm/2026-12-14T10-00-00-000Z_pi-cm-demo.jsonl" <<EOF
{"type":"session","id":"pi-cm-demo","cwd":"$TMP/repo"}
{"type":"message","id":"u1","timestamp":"$t_call_before","message":{"role":"user","content":"run q-cm"}}
{"type":"message","id":"a1","timestamp":"$t_call_before","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"c1","name":"codemode","arguments":{"code":"return await tools.bash({ command: buildHandoffCmd() });"}}],"usage":{"input":210,"output":45,"cacheRead":15,"cacheWrite":0,"totalTokens":270}}}
{"type":"message","id":"r1","timestamp":"$t_res1","message":{"role":"toolResult","toolCallId":"c1","toolName":"codemode","content":[{"type":"text","text":$rcpt1_wrap}],"isError":false}}
{"type":"message","id":"a2","timestamp":"$t_n2","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"c2","name":"codemode","arguments":{"code":"return await tools.bash({ command: 'bp3 q q-cm n n2 r' });"}}],"usage":{"input":80,"output":10,"cacheRead":0,"cacheWrite":0,"totalTokens":90}}}
{"type":"message","id":"r2","timestamp":"$t_n2","message":{"role":"toolResult","toolCallId":"c2","toolName":"codemode","content":[{"type":"text","text":$n2_read_wrap}],"isError":false}}
EOF

out_cm=$(bp q q-cm metrics scrape --claude-dir "$TMP/empty" --pi-dir "$TMP/pi-cm" --agy-dir "$TMP/empty")
echo "$out_cm" | jq '{ok, n1: .nodes.n1 | {authored, author_missing}, n2_readonly_refusal: .nodes.n2 | {authored, author_missing}}'
[ "$(jq -r '.ok' <<< "$out_cm")" = "true" ]
[ "$(jq -r '.nodes.n1.authored' <<< "$out_cm")" = "1" ]
[ "$(jq -r '.nodes.n2.author_missing' <<< "$out_cm")" = "1" ]

echo ""
echo "=== 2. Ticket #99: Partial specialist role joins + re-scrape recovery ==="
mkdir -p docs/quests/q-roles
cat > docs/quests/q-roles/quest.json <<'JSON'
{
  "version": 1,
  "quest": "q-roles",
  "status": "proposed",
  "title": "Demo Partial Specialist Joins",
  "tldr": "Demonstrate partial specialist recovery and re-scrape upgrade.",
  "bump": "patch",
  "chapters": {
    "nodes": [
      {"id": "npart", "title": "npart", "lane": "standard", "intent": "p", "output": "p", "acceptance": {"objective": "p", "prove_by": ["make check"], "done_when": "ok"}}
    ]
  }
}
JSON
git add docs/quests/q-roles/quest.json && git commit -qm "add q-roles quest.json"
bp q c q-roles --type default >/dev/null
bp q q-roles c npart --kind code >/dev/null
echo rp >> app.txt && git add app.txt && git commit -qm "npart"
sha_rp=$(git rev-parse HEAD)
bp q q-roles n npart e handoff --commit "$sha_rp" --reason "npart" >/dev/null
sec_rp=$(date -u +%Y-%m-%dT%H:%M:%S)
mkdir -p "$TMP/agy-roles/corr/.system_generated/logs"
printf '{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"%s.000Z","content":"Grade npart [correctness] at %s in quest q-roles, cycle 1."}\n{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%s.300Z","model":"gemini-4-flash","input_tokens":300,"cache_read_tokens":0,"output_tokens":20,"tool_calls":[]}\n' \
  "$sec_rp" "${sha_rp:0:7}" "$sec_rp" > "$TMP/agy-roles/corr/.system_generated/logs/transcript.jsonl"
bp q q-roles n npart e grade --verdict ship --reason "ok" >/dev/null

out_r1=$(bp q q-roles metrics scrape --claude-dir "$TMP/empty" --pi-dir "$TMP/empty" --agy-dir "$TMP/agy-roles")
echo "$out_r1" | jq '{stage: "partial (craft missing)", ok, npart: .nodes.npart | {self_checked, written, role_joins}}'
[ "$(jq -r '.ok' <<< "$out_r1")" = "true" ]
[ "$(jq -r '.nodes.npart.self_checked' <<< "$out_r1")" = "1" ]
[ "$(jq -r '.nodes.npart.role_joins[0].role + ":" + .nodes.npart.role_joins[0].status' <<< "$out_r1")" = "craft:unmeasured" ]

mkdir -p "$TMP/agy-roles/craft/.system_generated/logs"
printf '{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"%s.000Z","content":"Static craft review:\\nRead /tmp/briefs/brief-npart-c1-craft.md for npart at %s in quest q-roles."}\n{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%s.500Z","model":"gemini-4-flash","input_tokens":200,"cache_read_tokens":0,"output_tokens":30,"tool_calls":[]}\n' \
  "$sec_rp" "${sha_rp:0:7}" "$sec_rp" > "$TMP/agy-roles/craft/.system_generated/logs/transcript.jsonl"
out_r2=$(bp q q-roles metrics scrape --claude-dir "$TMP/empty" --pi-dir "$TMP/empty" --agy-dir "$TMP/agy-roles")
v_r2=$(bp q q-roles metrics r)
echo "$v_r2" | jq '{stage: "recovered (both roles, no double-count)", grade: .nodes.npart.cycles."1".grade | {tokens_in, roles}}'
[ "$(jq -r '.nodes.npart | has("role_joins")' <<< "$out_r2")" = "false" ]
[ "$(jq -r '.nodes.npart.cycles."1".grade.tokens_in' <<< "$v_r2")" = "500" ]
[ "$(jq -r '.nodes.npart.cycles."1".grade.roles' <<< "$v_r2")" = "2" ]

echo ""
echo "=== 3. Ticket #100: Exclude pre-induct & foreign turns, keep true mid-author steer ==="
bp q c 2026-12-14-q-steer --type default >/dev/null
bp q 2026-12-14-q-steer c n1 --kind code >/dev/null
t_reg=$(date -u +%Y-%m-%dT%H:%M:%S); sleep 1
t_plan=$(date -u +%Y-%m-%dT%H:%M:%S); sleep 1
t_ind=$(date -u +%Y-%m-%dT%H:%M:%S); sleep 1
echo steer >> app.txt && git add app.txt && git commit -qm "steer n1"
sha_st=$(git rev-parse HEAD)
t_ho=$(date -u +%Y-%m-%dT%H:%M:%S)
st_rcpt=$(bp q 2026-12-14-q-steer n n1 e handoff --commit "$sha_st" --reason "n1")
bp q 2026-12-14-q-steer n n1 e grade --verdict ship --reason "ok" >/dev/null
st_rcpt_esc=$(jq -Rs . <<< "$st_rcpt")

cat > "$TMP/pi-w/2026-12-14T11-00-00-000Z_pi-steer.jsonl" <<EOF
{"type":"session","id":"pi-steer","timestamp":"${t_reg}.000Z","cwd":"$TMP/repo"}
{"type":"message","id":"u1","timestamp":"${t_reg}.100Z","message":{"role":"user","content":"start"}}
{"type":"message","id":"a1","timestamp":"${t_reg}.200Z","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"c0","name":"codemode","arguments":{"code":"await tools.bash({ command: 'bp3 q c 2026-12-14-q-steer' });"}}],"usage":{"input":50,"output":10,"cacheRead":0,"cacheWrite":0,"totalTokens":60}}}
{"type":"message","id":"r0","timestamp":"${t_reg}.250Z","message":{"role":"toolResult","toolCallId":"c0","toolName":"codemode","content":[{"type":"text","text":"{\\"ok\\":true}"}],"isError":false}}
{"type":"message","id":"u2","timestamp":"${t_plan}.100Z","message":{"role":"user","content":"/auto-red-ink 2026-12-14-q-steer"}}
{"type":"message","id":"u3","timestamp":"${t_plan}.200Z","message":{"role":"user","content":"/quest 2026-12-14-foreign-q"}}
{"type":"message","id":"u4","timestamp":"${t_ind}.100Z","message":{"role":"user","content":"/induct 2026-12-14-q-steer"}}
{"type":"message","id":"u5","timestamp":"${t_ind}.500Z","message":{"role":"user","content":"stop and handle empty branch"}}
{"type":"message","id":"a2","timestamp":"${t_ho}.100Z","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"c1","name":"codemode","arguments":{"code":"await tools.bash({ command: 'bp3 q 2026-12-14-q-steer n n1 e handoff --commit $sha_st' });"}}],"usage":{"input":120,"output":25,"cacheRead":0,"cacheWrite":0,"totalTokens":145}}}
{"type":"message","id":"r2","timestamp":"${t_ho}.200Z","message":{"role":"toolResult","toolCallId":"c1","toolName":"codemode","content":[{"type":"text","text":$st_rcpt_esc}],"isError":false}}
{"type":"message","id":"u6","timestamp":"${t_ho}.900Z","message":{"role":"user","content":"/quest 2026-12-14-next-q"}}
EOF

out_w=$(bp warden 2026-12-14-q-steer --dir "$TMP/empty" --pi-dir "$TMP/pi-w" --agy-dir "$TMP/empty")
echo "$out_w" | jq '{ok, human_steers: [.findings[] | select(.rule == "human_steer") | {node, severity, evidence_ref, summary}]}'
[ "$(jq -r '[.findings[] | select(.rule == "human_steer")] | length' <<< "$out_w")" = "1" ]
jq -e '([.findings[] | select(.rule == "human_steer")][0].evidence_ref | endswith("#step:8"))' <<< "$out_w" >/dev/null

echo ""
echo "demo: ALL CHECKS PASSED"
