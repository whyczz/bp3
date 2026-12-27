#!/usr/bin/env bash
# Thin real-git smoke for quest deps, E_MISSING_ANCESTOR, and cross-repo handoff.
# Full DAG/cycle/timing/manual-land/help matrices live in test/unit/test_cli_doors.ml.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=/dev/null
source "$root/test/grade-evidence.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/repo/bin" "$work/repo/plans"
cp "$root/bin/bp3" "$work/repo/bin/"
cp "$root/_build/default/src/quest/main.exe" "$work/repo/g-bin"
cp "$root"/plans/*.yaml "$work/repo/plans/"
sed 's/^max_cycles: .*/max_cycles: 1/' "$work/repo/plans/default.yaml" > "$work/repo/plans/default.yaml.tmp"
mv "$work/repo/plans/default.yaml.tmp" "$work/repo/plans/default.yaml"
cd "$work/repo"
git init -q -b master && git config user.email t@t.t && git config user.name t
fixture_policy ready-fx
echo base > a.txt && git add . && git commit -qm base
export BP3_HARNESS=muse-code BP3_MODEL=test-model BP3_DESKS_DIR="$work/desks" BP3_DB="${BP3_DB:-$work/bp3.sqlite}"
q() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

# 1. Real-git dep handoff gate + E_MISSING_ANCESTOR + git commit-tree ancestry + deleted/commitless skip
q c sched >/dev/null && q sched c na >/dev/null && q sched c nb --depends-on na >/dev/null
echo w > w.txt && git add w.txt && git commit -qm w; W=$(git rev-parse HEAD)
if out=$(q sched u nb handoff --commit "$W" --reason early 2>&1); then fail "dep-blocked handoff"; fi
echo "$out" | jq -e '.error.code == "E_DEPENDENCY" and .error.facts.blocked_by == ["na"]' >/dev/null || fail "dep gate: $out"
NA=$(printf 'na\n' | git commit-tree "$(git rev-parse 'HEAD^{tree}')" -p HEAD)
q sched u na handoff --commit "$NA" --reason work >/dev/null && fixture_grade q sched u na grade --verdict ship --reason ok >/dev/null
if out=$(q sched u nb handoff --commit "$W" --reason diverged 2>&1); then fail "diverged dep accepted"; fi
echo "$out" | jq -e --arg c "$W" --arg dep "$NA" '.error.code == "E_MISSING_ANCESTOR" and .error.facts.commit == $c and .error.facts.missing == [{"node":"na","commit":$dep}]' >/dev/null || fail "missing ancestor: $out"
NB=$(printf 'nb\n' | git commit-tree "$(git rev-parse "${NA}^{tree}")" -p "$NA")
q sched u nb handoff --commit "$NB" --reason ok | jq -e '.state == "handed_off"' >/dev/null || fail "descendant handoff"
q c anc >/dev/null && q anc c del-d >/dev/null && q anc c nc-d >/dev/null && q anc c ch --depends-on del-d,nc-d >/dev/null
q anc d del-d --reason drop >/dev/null
sqlite3 "$BP3_DB" "UPDATE nodes SET state='landed',seq=2,last_commit=NULL WHERE quest='anc' AND node='nc-d'; INSERT INTO ledger_events(repo_id,quest,node,seq,ts,edge,from_st,to_st,cycle,commit_sha,verdict,reason,harness,model,decider,bp3_version,run_id,checkpoint,extra_json) SELECT repo_id,'anc','nc-d',2,'2026-01-01T00:01:00Z','land','approved','landed',1,NULL,NULL,'g','t','t','agent','0.2.0','',NULL,'{}' FROM nodes WHERE quest='anc' AND node='nc-d';"
q anc u ch handoff --commit "$W" --reason ok | jq -e '.state == "handed_off"' >/dev/null || fail "skip deleted/commitless"

# 2. Quest-level dep + cross-repo handoff gate + zero hidden bp3/* refs
printf 'goal_type: manual\nmax_cycles: 1\ngrade:\n  required: true\nland: manual\n' > plans/manual.yaml
git add plans/manual.yaml && git commit -qm manual
q c qa --type manual >/dev/null && q qa c e1 >/dev/null && q c qb --depends-on qa >/dev/null && q qb c e1 >/dev/null
W2=$(git rev-parse HEAD)
q qa u e1 handoff --commit "$W2" --reason w >/dev/null && fixture_grade q qa u e1 grade --verdict ship --reason ok >/dev/null
if out=$(q qb u e1 handoff --commit "$W2" --reason early 2>&1); then fail "approved-not-landed accepted"; fi
echo "$out" | jq -e '.error.code == "E_DEPENDENCY" and .error.facts.blocked_by == ["qa"]' >/dev/null || fail "quest dep: $out"
q qa u e1 land --reason ok >/dev/null
q qb u e1 handoff --commit "$W2" --reason ok | jq -e '.state == "handed_off"' >/dev/null || fail "quest dep unlock"
sib="$work/exp-sib"; mkdir -p "$sib/docs/quests/sib-wip"
printf '{"version":1,"quest":"sib-wip","status":"proposed","title":"W","tldr":"W","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}\n' > "$sib/docs/quests/sib-wip/quest.json"
git -C "$sib" init -q -b master && git -C "$sib" config user.email t@t.t && git -C "$sib" config user.name t && git -C "$sib" add -A && git -C "$sib" commit -qm init
BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 repo add "$sib" --name exp-sib >/dev/null
mkdir -p docs/quests/qx
printf '{"version":1,"quest":"qx","status":"proposed","title":"Q","tldr":"Q","bump":"patch","lifecycle":"alpha","depends_on":["exp-sib:sib-wip"],"chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}\n' > docs/quests/qx/quest.json
git add docs/quests/qx && git commit -qm qx
q c --file docs/quests/qx/quest.json >/dev/null
echo work > qx.txt && git add qx.txt && git commit -qm qx-work; W3=$(git rev-parse HEAD)
if out=$(q qx n n1 e handoff --commit "$W3" --reason early 2>&1); then fail "unlanded cross-repo accepted"; fi
echo "$out" | jq -e '.error.code == "E_DEPENDENCY" and .error.facts.blocked_by == ["exp-sib:sib-wip"]' >/dev/null || fail "cross-repo: $out"
sed 's/"proposed"/"landed"/' "$sib/docs/quests/sib-wip/quest.json" > "$sib/q.tmp" && mv "$sib/q.tmp" "$sib/docs/quests/sib-wip/quest.json"
q qx n n1 e handoff --commit "$W3" --reason ok | jq -e '.state == "landed"' >/dev/null || fail "cross-repo unlock"
[ -z "$(git for-each-ref refs/heads/bp3/)" ] || fail "hidden refs"
echo "ready tests: ok"
