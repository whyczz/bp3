#!/usr/bin/env bash
# Runnable demo for quest 2026-12-18-pi-metrics-scrape-fidelity
# Exercises Tickets #108, #109, #110, #113, and #114 in an isolated scratch sandbox.
set -euo pipefail

repo_root=$(cd "$(dirname "$0")/../../../.." && pwd)
bin_exe="$repo_root/_build/default/src/quest/main.exe"
[ -x "$bin_exe" ] || { echo "Build first: dune build src/quest/main.exe" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/repo/bin" "$work/repo/plans" "$work/home" "$work/desks" "$work/pi-sessions"
cp "$repo_root/bin/bp3" "$work/repo/bin/"
cp "$repo_root"/plans/*.yaml "$work/repo/plans/"
cd "$work/repo"

git init -q -b master
git config user.email demo@bp3.local
git config user.name "bp3 demo"
cat > backpack.json <<'EOF'
{
  "version": 1,
  "repo": "demo-metrics-fidelity",
  "lifecycle": "alpha",
  "execution": {
    "graders": {
      "standard": {
        "correctness": "flash",
        "craft": "flash"
      },
      "mechanical_delta": {
        "correctness": "flash"
      }
    }
  }
}
EOF
mkdir -p docs/quests/2026-12-18-demo
cat > docs/quests/2026-12-18-demo/quest.json <<'EOF'
{
  "version": 1,
  "quest": "2026-12-18-demo",
  "title": "Demo Metrics Fidelity",
  "tldr": "Exercise standard c1 partial coverage and mechanical_delta c2.",
  "status": "proposed",
  "date": "2026-12-18",
  "bump": "patch",
  "chapters": {
    "nodes": [
      {
        "id": "n1",
        "title": "demo-node",
        "tldr": "Standard lane node",
        "kind": "code",
        "lane": "standard",
        "depends_on": [],
        "intent": "Demonstrate cycle-aware rosters and partial coverage.",
        "output": "app.txt",
        "acceptance": {
          "objective": "Demo cycle-aware rosters and partial coverage",
          "prove_by": ["make check"],
          "done_when": "ok"
        }
      }
    ]
  }
}
EOF
echo "init" > app.txt
git add .
git commit -qm "init repo"

export BP3_DB="$work/bp3.sqlite"
export HOME="$work/home"
export BP3_DESKS_DIR="$work/desks"
export BP3_Q_BIN="$bin_exe"
export BP3_HARNESS=pi
export BP3_MODEL=claude-sonnet-4-6

bp() { ./bin/bp3 "$@"; }
now_iso() { date -u +"%Y-%m-%dT%H:%M:%S.000Z"; }

echo "=== 1. Setup quest (standard lane node) ==="
bp q c 2026-12-18-demo --type default >/dev/null
bp q 2026-12-18-demo c n1 --kind code >/dev/null
t0=$(now_iso)
sleep 1

echo "c1" >> app.txt; git add app.txt; git commit -qm "c1"
sha1=$(git rev-parse HEAD)
short1=$(git rev-parse --short=7 HEAD)
t_a1=$(now_iso)
# Bind PI_SESSION_ID on handoff (#110) — opaque codemode helper needs no regex match
PI_SESSION_ID="pi-demo-author" bp q 2026-12-18-demo n n1 e handoff --commit "$sha1" --reason "c1 handoff" >/dev/null
t_h1=$(now_iso)
sleep 1
t_g1=$(now_iso)
bp q 2026-12-18-demo n n1 e grade --verdict needs_fix --mechanical --reason "c1 mechanical fix" >/dev/null
sleep 1

echo "c2" >> app.txt; git add app.txt; git commit -qm "c2"
sha2=$(git rev-parse HEAD)
short2=$(git rev-parse --short=7 HEAD)
t_a2=$(now_iso)
PI_SESSION_ID="pi-demo-author" bp q 2026-12-18-demo n n1 e handoff --commit "$sha2" --reason "c2 mechanical fix" >/dev/null
t_h2=$(now_iso)
sleep 1
t_g2=$(now_iso)
bp q 2026-12-18-demo n n1 e grade --verdict ship --reason "c2 ship" >/dev/null

# Author session with opaque codemode helper calls (no bp3 command text, no receipt) (#110)
cat > "$work/pi-sessions/2026-12-18T10-00-00-000Z_pi-demo-author.jsonl" <<EOF
{"type":"session","id":"pi-demo-author","cwd":"$work/repo"}
{"type":"message","id":"u1","timestamp":"$t0","message":{"role":"user","content":"run 2026-12-18-demo"}}
{"type":"message","id":"a1","timestamp":"$t_a1","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"cm1","name":"codemode","arguments":{"code":"await submitNode(1);"}}],"usage":{"input":120,"output":25,"cacheRead":0,"cacheWrite":0,"totalTokens":145}}}
{"type":"message","id":"r1","timestamp":"$t_a1","message":{"role":"toolResult","toolCallId":"cm1","toolName":"codemode","content":[{"type":"text","text":"ok"}],"isError":false}}
{"type":"message","id":"a2","timestamp":"$t_a2","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"cm2","name":"codemode","arguments":{"code":"await submitNode(2);"}}],"usage":{"input":90,"output":20,"cacheRead":0,"cacheWrite":0,"totalTokens":110}}}
{"type":"message","id":"r2","timestamp":"$t_a2","message":{"role":"toolResult","toolCallId":"cm2","toolName":"codemode","content":[{"type":"text","text":"ok"}],"isError":false}}
EOF

# Cycle 1: ONLY correctness graded (craft missing -> partial specialist coverage #113)
cat > "$work/pi-sessions/2026-12-18T10-00-01-000Z_g-c1-corr.jsonl" <<EOF
{"type":"session","id":"g-c1-corr","cwd":"$work/repo"}
{"type":"message","id":"u1","timestamp":"$t_h1","message":{"role":"user","content":"Grade n1 [correctness] at $short1 (full SHA $sha1) in quest 2026-12-18-demo, cycle 1."}}
{"type":"message","id":"a1","timestamp":"$t_g1","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"text","text":"VERDICT: needs_fix\nMECHANICAL: yes"}],"usage":{"input":100,"output":15,"cacheRead":0,"cacheWrite":0,"totalTokens":115}}}
EOF

# Cycle 2 (mechanical_delta -> expects correctness ONLY #108):
# First inject a CORRUPT empty run (unpaired toolCall) -> must fail mismatched exit 1 (#109, #114)
cat > "$work/pi-sessions/2026-12-18T10-00-02-000Z_g-c2-corrupt.jsonl" <<EOF
{"type":"session","id":"g-c2-corrupt","cwd":"$work/repo"}
{"type":"message","id":"u1","timestamp":"$t_h2","message":{"role":"user","content":"Grade n1 [correctness] at $short2 (full SHA $sha2) in quest 2026-12-18-demo, cycle 2.\nBrief file: /tmp/briefs/c2-a1-correctness.md | Desk: /tmp/d | Digest: 0123456789abcdef0123456789abcdef"}}
{"type":"message","id":"a1","timestamp":"$t_g2","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"unpaired-1","name":"bash","arguments":{"command":"echo hi"}}],"usage":{"input":50,"output":5,"cacheRead":0,"cacheWrite":0,"totalTokens":55}}}
EOF

echo ""
echo "=== 2. Refusal path: corrupt empty Pi run fails exit 1 with exact reason (#109, #114) ==="
set +e
corrupt_out=$(bp q 2026-12-18-demo metrics scrape --pi-dir "$work/pi-sessions")
corrupt_rc=$?
set -e
echo "scrape exit=$corrupt_rc"
jq '{ok, n1: {mismatched: .nodes.n1.mismatched, role_joins: .nodes.n1.role_joins}}' <<< "$corrupt_out"
[ "$corrupt_rc" -eq 1 ]

echo ""
echo "=== 3. Recovery path: clean empty a1 + fresh a2 ship joins cleanly on mechanical_delta c2 (#108, #114) ==="
rm -f "$work/pi-sessions/2026-12-18T10-00-02-000Z_g-c2-corrupt.jsonl"
# Clean empty exit-0 run (paired toolCall+toolResult, zero assistant text) -> status: empty_verdict
cat > "$work/pi-sessions/2026-12-18T10-00-02-000Z_g-c2-empty.jsonl" <<EOF
{"type":"session","id":"g-c2-empty","cwd":"$work/repo"}
{"type":"message","id":"u1","timestamp":"$t_h2","message":{"role":"user","content":"Grade n1 [correctness] at $short2 (full SHA $sha2) in quest 2026-12-18-demo, cycle 2."}}
{"type":"message","id":"a1","timestamp":"$t_g2","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"t1","name":"bash","arguments":{"command":"true"}}],"usage":{"input":40,"output":5,"cacheRead":0,"cacheWrite":0,"totalTokens":45}}}
{"type":"message","id":"r1","timestamp":"$t_g2","message":{"role":"toolResult","toolCallId":"t1","toolName":"bash","content":[{"type":"text","text":"ok"}],"isError":false}}
EOF
# Fresh a2 ship
cat > "$work/pi-sessions/2026-12-18T10-00-03-000Z_g-c2-ship.jsonl" <<EOF
{"type":"session","id":"g-c2-ship","cwd":"$work/repo"}
{"type":"message","id":"u1","timestamp":"$t_h2","message":{"role":"user","content":"Grade n1 [correctness] at $short2 (full SHA $sha2) in quest 2026-12-18-demo, cycle 2."}}
{"type":"message","id":"a1","timestamp":"$t_g2","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"text","text":"VERDICT: ship\nMECHANICAL: no"}],"usage":{"input":110,"output":15,"cacheRead":0,"cacheWrite":0,"totalTokens":125}}}
EOF

ok_out=$(bp q 2026-12-18-demo metrics scrape --pi-dir "$work/pi-sessions")
jq '{ok, n1: {grades: .nodes.n1.grades, self_checked: .nodes.n1.self_checked, authored: .nodes.n1.authored, author_missing: .nodes.n1.author_missing, role_joins: .nodes.n1.role_joins}}' <<< "$ok_out"

echo ""
echo "=== 4. metrics r: c1 partial coverage (missing craft), c2 mechanical_delta complete (#108, #113, #110) ==="
read_out=$(bp q 2026-12-18-demo metrics r)
jq '{partial_grades: .rollup.partial_grades, c1_coverage: .nodes.n1.cycles["1"].coverage, c2_coverage: .nodes.n1.cycles["2"].coverage, c1_author_run: .nodes.n1.cycles["1"].author.run, c2_author_run: .nodes.n1.cycles["2"].author.run}' <<< "$read_out"

echo ""
echo "=== 5. bp3 warden: flags partial coverage_gap on c1 naming craft, 0 spurious findings on c2 ==="
warden_out=$(bp warden 2026-12-18-demo --no-sessions --format json)
jq '{ok, coverage_findings: [.findings[] | select(.rule == "coverage_gap") | {cycle, summary}]}' <<< "$warden_out"

echo ""
echo "=== 6. Invalid PI_SESSION_ID does not block handoff (#110) ==="
bp q c q-bad-sid --type default >/dev/null
bp q q-bad-sid c n1 --kind direct >/dev/null
PI_SESSION_ID="../bad id" bp q q-bad-sid n n1 e handoff --commit "$sha2" --reason "invalid sid ignored" | jq '{ok, state, fin}'

echo ""
echo "Demo passed cleanly!"
