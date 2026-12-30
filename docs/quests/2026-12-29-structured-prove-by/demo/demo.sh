#!/usr/bin/env bash
# Runnable scratch demo for 2026-12-29-structured-prove-by (Ticket #173).
# Runs entirely in an isolated mktemp sandbox; never mutates repo or ~/.local/share/bp3.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
bp3="$root/_build/default/src/quest/main.exe"
[ -x "$bp3" ] || { echo "missing built binary: $bp3 (run make check first)" >&2; exit 2; }

w="$(mktemp -d)"
trap 'rm -rf "$w"' EXIT
export BP3_DB="$w/demo.sqlite"
export BP3_DESKS_DIR="$w/desks"
export BP3_ROOT="$w/repo"
export BP3_HARNESS=pi
export BP3_MODEL=demo
export HOME="$w"

mkdir -p "$w/repo/plans" "$w/repo/docs/quests/q-ok" "$w/repo/docs/quests/q-bad" "$w/repo/docs/quests/q-landed"
cd "$w/repo"
cp "$root/plans/default.yaml" plans/
git init -q -b master
git config user.email demo@example.com
git config user.name demo

printf '{"version":1,"repo":"demo-pb","lifecycle":"alpha","execution":{"gate":"./demo-gate"}}\n' > backpack.json
printf '#!/bin/sh\nexit 0\n' > demo-gate
chmod +x demo-gate

cat > docs/quests/q-ok/quest.json <<'JSON'
{
  "version": 1, "quest": "q-ok", "status": "proposed", "date": "2026-12-29",
  "title": "Structured prove_by demo", "tldr": "Canonical cmds + checks and gate-only code node.",
  "bump": "minor", "lifecycle": "alpha",
  "chapters": {
    "shape": { "preflight_research": { "mode": "waived", "reason": "demo fixture" } },
    "nodes": [
      {
        "id": "node-core-1-cmd", "node": "core.1", "title": "core-cmd",
        "tldr": "Verify explicit shell command in prove_by.cmds.",
        "kind": "code", "lane": "micro", "intent": "Create core.txt.", "output": "core.txt",
        "acceptance": {
          "objective": "core.txt exists",
          "prove_by": { "cmds": ["test -f core.txt"], "checks": ["Verify prose check is ignored by OCaml matching."] },
          "done_when": "core.txt present"
        }
      },
      {
        "id": "node-gate-1-only", "node": "gate.1", "title": "gate-only",
        "tldr": "Verify gate-only code node with empty prove_by.cmds.",
        "kind": "code", "lane": "micro", "intent": "Create gate.txt.", "output": "gate.txt",
        "acceptance": {
          "objective": "gate-only ships cleanly",
          "prove_by": { "cmds": [], "checks": ["Verify behavior via execution.gate and cold probe."] },
          "done_when": "gate.txt present"
        }
      }
    ]
  }
}
JSON

cat > docs/quests/q-bad/quest.json <<'JSON'
{
  "version": 1, "quest": "q-bad", "status": "proposed", "date": "2026-12-29",
  "title": "Legacy + malformed cmds demo", "tldr": "Should fail bp3 q check with Major lints.",
  "bump": "patch", "lifecycle": "alpha",
  "chapters": {
    "shape": { "preflight_research": { "mode": "waived", "reason": "demo fixture" } },
    "nodes": [
      {
        "id": "node-leg-1-old", "node": "leg.1", "title": "legacy-node",
        "tldr": "Uses legacy flat prove_by array on a proposed quest.",
        "kind": "code", "lane": "micro", "intent": "i", "output": "a.txt",
        "acceptance": { "objective": "o", "prove_by": ["true"], "done_when": "d" }
      },
      {
        "id": "node-cmd-1-bad", "node": "cmd.1", "title": "malformed-cmds",
        "tldr": "Uses outer whitespace and duplicate entries in prove_by.cmds.",
        "kind": "code", "lane": "micro", "intent": "i", "output": "b.txt",
        "acceptance": { "objective": "o", "prove_by": { "cmds": [" true ", "make check", "make check"] }, "done_when": "d" }
      }
    ]
  }
}
JSON

cat > docs/quests/q-landed/quest.json <<'JSON'
{
  "version": 1, "quest": "q-landed", "status": "landed", "date": "2026-12-29",
  "title": "Historical landed quest", "tldr": "Legacy array remains readable and exempt.",
  "bump": "patch", "lifecycle": "alpha",
  "chapters": {
    "nodes": [
      {
        "id": "node-hist-1-old", "node": "hist.1", "title": "historical",
        "tldr": "Legacy array on landed quest stays green.",
        "kind": "code", "lane": "micro", "intent": "i", "output": "h.txt",
        "acceptance": { "objective": "o", "prove_by": ["Verify prose from v0.74"], "done_when": "d" }
      }
    ]
  }
}
JSON

git add .
git commit -qm "demo: seed structured, legacy/malformed, and landed fixtures"

echo "=== 1. Structured prove_by.{cmds, checks} passes bp3 q check (0/0/0) ==="
"$bp3" q check q-ok --format json | jq '{ok, counts}'
"$bp3" q check q-ok --format json | jq -e '.ok == true and .counts == {critical:0,major:0,minor:0}' >/dev/null

echo ""
echo "=== 2. Forward-only bp3 q check flags legacy array & malformed cmds (landed stays exempt) ==="
rc=0
"$bp3" q check q-bad --format json > "$w/bad.json" || rc=$?
[ "$rc" -eq 1 ]
jq '{ok, counts, rules: [.findings[] | {rule_id, severity, evidence}]}' "$w/bad.json"
jq -e '.ok == false and ([.findings[].rule_id] | index("chapter.legacy_prove_by") != null and index("chapter.invalid_prove_by_cmd") != null)' "$w/bad.json" >/dev/null
"$bp3" q check q-landed --format json | jq '{quest, ok, counts}'
"$bp3" q check q-landed --format json | jq -e '.ok == true' >/dev/null

echo ""
echo "=== 3. Grade_evidence names exact missing prove_by.cmds, then ships cmd & gate-only nodes ==="
"$bp3" q c --file docs/quests/q-ok/quest.json >/dev/null
echo "ok" > core.txt
echo "gate" > gate.txt
git add core.txt gate.txt
git commit -qm "demo: add core.txt and gate.txt"

seal_packet() {
  local binding="$1" include_cmd="$2"
  local dir desk head id digest
  dir="$(jq -er .directory <<<"$binding")"
  desk="$(jq -er .desk <<<"$binding")"
  id="$(jq -er .id <<<"$binding")"
  head="$(git -C "$desk" rev-parse HEAD)"
  digest="$(jq -er '.roles[0].brief_digest' <<<"$binding")"
  jq -n --arg id "$id" --arg d "$digest" '{binding:$id,launches:[{role:"correctness",model:"flash",brief_digest:$d,child_id:("demo-c-"+$d)}]}' > "$dir/dispatch.json"
  local line
  line="$(head -n 1 "$desk/backpack.json")"
  jq -n --arg desk "$desk" --arg line "$line" '{role:"correctness",binding:$desk,verdict:"ship",findings:[],assumption:"a",probe:"p",observation:"o",proof:{kind:"source",path:"backpack.json",first:1,last:1,excerpt:$line},uncertainty:"none"}' > "$dir/correctness.json"
  if [ "$include_cmd" = "yes" ]; then
    jq -n --arg id "$id" --arg c "demo-c-$digest" --arg h "$head" '{binding:$id,child_id:$c,head:$h,receipt_override:null,runs:[{command:"./demo-gate",exit:0,output:"",checks:[],probe:false},{command:"test -f core.txt",exit:0,output:"",checks:["test -f core.txt"],probe:false},{command:"git rev-parse HEAD",exit:0,output:$h,checks:[],probe:true}]}' > "$dir/captures.json"
  else
    jq -n --arg id "$id" --arg c "demo-c-$digest" --arg h "$head" '{binding:$id,child_id:$c,head:$h,receipt_override:null,runs:[{command:"./demo-gate",exit:0,output:"",checks:[],probe:false},{command:"git rev-parse HEAD",exit:0,output:$h,checks:[],probe:true}]}' > "$dir/captures.json"
  fi
  (cd "$dir" && shasum -a 256 dispatch.json captures.json correctness.json | jq -Rn --arg id "$id" '{binding:$id,files:([inputs|split("  ")|{key:.[1],value:.[0]}]|from_entries)}' > retained.json)
  jq -n --arg id "$id" --arg h "$head" '{version:1,binding:$id,commit:$h,results:["correctness.json"],captures:"captures.json"}' > "$dir/evidence.json"
  echo "$dir/evidence.json"
}

b1="$("$bp3" q q-ok n node-core-1-cmd e handoff --commit HEAD --prepare-grades --reason "demo cmd" | jq -ec .grade_prep.binding)"
pkt_missing="$(seal_packet "$b1" no)"
rc=0
"$bp3" q q-ok n node-core-1-cmd e grade --evidence "$pkt_missing" --reason "missing cmd" > "$w/missing.json" 2>&1 || rc=$?
[ "$rc" -eq 1 ]
jq '{ok, code: .error.code, reason: .error.facts.reason, details: .error.facts.details}' "$w/missing.json"
jq -e '.error.code == "E_INVALID_SPEC" and .error.facts.reason == "invalid_proof" and .error.facts.details == ["missing acceptance: test -f core.txt"]' "$w/missing.json" >/dev/null

b2="$("$bp3" q q-ok n node-core-1-cmd prepare-grades --attempt 2 | jq -ec .grade_prep.binding)"
pkt_ok="$(seal_packet "$b2" yes)"
"$bp3" q q-ok n node-core-1-cmd e grade --evidence "$pkt_ok" --release-desk "$(jq -er .run_id <<<"$b2")" --reason "ship cmd" | jq '{node, state, verdict}'

b3="$("$bp3" q q-ok n node-gate-1-only e handoff --commit HEAD --prepare-grades --reason "demo gate-only" | jq -ec .grade_prep.binding)"
pkt_go="$(seal_packet "$b3" no)"
"$bp3" q q-ok n node-gate-1-only e grade --evidence "$pkt_go" --release-desk "$(jq -er .run_id <<<"$b3")" --reason "ship gate-only" | jq '{node, state, verdict, quest_fin}'

echo ""
echo "DEMO PASSED: structured prove_by.{cmds, checks}, forward-only lints, and actionable Grade_evidence diagnostics verified."
