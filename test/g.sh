#!/usr/bin/env bash
# Thin real-git smoke fixture for `bp3 q` commits, handoff/grade/land,
# E_PROTECTED_FILE/E_DOC_ONLY_NODE, bound-commit briefs, 1-shot desks,
# CAS approve --commit, and historical preflight_research across git mv.
# Full CLI/SQLite/FSM/check/version/format matrices live in test/unit/test_main.ml & test_store.ml.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=/dev/null
source "$root/test/grade-evidence.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
mkdir -p "$work/repo/bin" "$work/repo/plans" "$work/repo/src/quest" "$work/repo/scripts"
cp "$root/bin/bp3" "$work/repo/bin/"
cp "$root/_build/default/src/quest/main.exe" "$work/repo/g-bin"
cp "$root"/plans/*.yaml "$work/repo/plans/"
sed 's/^max_cycles: .*/max_cycles: 1/' "$work/repo/plans/default.yaml" > "$work/repo/plans/default.yaml.tmp"
mv "$work/repo/plans/default.yaml.tmp" "$work/repo/plans/default.yaml"
cd "$work/repo"
git init -q -b master && git config user.email t@t.t && git config user.name t
printf 'base\n' > a.txt; printf 'rule v1\n' > scripts/receipt; printf 'let x = 1\n' > market_profile.ml
fixture_policy g-fx
cat > context.json <<'JSON'
{"version":1,"repo":"g-fx","summary":"fx","chapters":{"terms":{"terms":[{"name":"q","definition":"d1"}]},"rules":{"languages":[{"name":"bash","libs":["posix"]}],"data":{"ext":[".json"],"files":[]},"surfaces":{"bp3_cli":["bp3 q"],"skills":"md","driven_harnesses":["agy"],"forbidden_without_signoff":[]},"rules":[],"signoffs":[{"date":"2026-12-02","who":"owner","owner_words":"ok","signed":"init"}]},"grading":{"title":"G","gate":{"command":"./scripts/receipt","notes":""},"severity_policy":{"needs_fix_on":["critical","major"],"ship_with_followups_on":["minor"]},"rules":[{"id":"r1","severity":"major","scope":"grade","enforcement":"grader","text":"RUN-RULE-1"}]}}}
JSON
git add -A && git commit -qm base
export BP3_HARNESS=muse-code BP3_MODEL=test-model BP3_DESKS_DIR="$work/desks" BP3_DB="${BP3_DB:-$work/bp3.sqlite}"
q() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q "$@"; }
refuse() {
  local code=$1 out rc=0; shift
  out=$(q "$@" 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "$* unexpectedly passed: $out"
  echo "$out" | jq -e --arg c "$code" '.error.code == $c' >/dev/null || fail "$* expected $code: $out"
}

# 1. Real-commit handoff -> grade ship auto-land, W_STACKED_HANDOFF, --verify-verdict fail, land: manual, mechanical needs_fix, blocked + checkpoint, E_DIRTY_TREE, E_COMMIT_MISMATCH, changes[]
echo work > b.txt && git add b.txt && git commit -qm "feat: b.txt"; B=$(git rev-parse HEAD)
q c demo >/dev/null && q demo c n1 >/dev/null && q demo c n2 >/dev/null && q demo c n3 >/dev/null && q demo c nvf >/dev/null
echo dirty >> a.txt
refuse E_DIRTY_TREE demo n n1 e handoff --commit "$B" --reason dirty
git checkout -- a.txt
q demo n n1 e handoff --commit "$B" --reason c1 | jq -e '.state == "handed_off" and (((.warnings // []) | index("W_STACKED_HANDOFF")) == null)' >/dev/null || fail "handoff"
q demo n nvf e handoff --commit "$B" --reason stacked | jq -e '.state == "handed_off" and ((.warnings // []) | index("W_STACKED_HANDOFF") != null)' >/dev/null || fail "W_STACKED_HANDOFF"
echo fail > gate.input && git commit -qam "fail gate"; BFAIL=$(git rev-parse HEAD)
q demo c nvf2 >/dev/null
q demo n nvf2 e handoff --commit "$BFAIL" --reason failing | jq -e '.state == "handed_off"' >/dev/null || fail "nvf2 handoff"
fixture_grade q demo n nvf2 e grade --verdict needs_fix --verify-verdict fail --reason "receipt failed" | jq -e '.state == "blocked" and .cycle == 1' >/dev/null || fail "verify-verdict fail"
echo pass > gate.input && git commit -qam "pass gate"
refuse E_USAGE demo u nvf verify --verdict pass --verify-verdict pass --reason "retired combo"
fixture_grade q demo n nvf e grade --verdict ship --reason "clear stacked" >/dev/null
fixture_grade q demo n n1 e grade --verdict needs_fix --mechanical --rule-ids r1 --reason "tiny" | jq -e '.state == "todo" and .cycle == 2' >/dev/null || fail "mech needs_fix"
echo work2 > b2.txt && git add b2.txt && git commit -qm "fix: b2.txt"; B2=$(git rev-parse HEAD)
q demo n n1 e handoff --commit "$B2" --reason c2 | jq -e '.state == "handed_off" and (((.warnings // []) | index("W_STACKED_HANDOFF")) == null)' >/dev/null || fail "unstacked handoff"
refuse E_COMMIT_MISMATCH demo n n1 e grade --verdict ship --commit "$B" --reason stale
fixture_grade q demo n n1 e grade --verdict ship --commit "$B2" --reason ok | jq -e '.state == "landed" and .fin == "node_fin"' >/dev/null || fail "auto-land"
q demo n n1 r | jq -e '(.revisions | length) == 2 and (.grades | length) == 2 and .grades[0].rule_ids == ["r1"] and (.changes | map(.path) | index("b2.txt") != null)' >/dev/null || fail "revisions/grades/changes"
q demo n n2 e handoff --commit "$B2" --reason w >/dev/null
fixture_grade q demo n n2 e grade --verdict needs_fix --reason "cap hit" | jq -e '.state == "blocked" and .human_action_required == true' >/dev/null || fail "blocked at cap"
BP3_DECIDER=human q demo n n2 e resume --reason "go" | jq -e '.state == "todo" and .cycle == 2' >/dev/null || fail "resume"
echo wip >> a.txt; q demo n n3 e block --reason stuck >/dev/null; git checkout -- a.txt
printf 'goal_type: manual\nmax_cycles: 1\ngrade:\n  required: true\nland: manual\n' > plans/manual.yaml
git add plans/manual.yaml && git commit -qm manual-plan; B3=$(git rev-parse HEAD)
q c man --type manual >/dev/null && q man c m1 >/dev/null && q man n m1 e handoff --commit "$B3" --reason w >/dev/null
fixture_grade q man n m1 e grade --verdict ship --reason ok | jq -e '.state == "approved"' >/dev/null || fail "manual approve"
q man n m1 e land --reason ship | jq -e '.state == "landed"' >/dev/null || fail "manual land"

# 2. E_PROTECTED_FILE (edit, context.json#chapters.rules vs terms, --allow-protected) & E_DOC_ONLY_NODE (research)
q c guard >/dev/null && q guard c gc >/dev/null && q guard c gd --kind direct >/dev/null && q guard c gr --kind research >/dev/null
printf 'rule v2\n' > scripts/receipt && git add scripts/receipt && git commit -qm "edit receipt"; P_SHA=$(git rev-parse HEAD)
refuse E_PROTECTED_FILE guard n gc e handoff --commit "$P_SHA" --reason sneak
q guard n gc e handoff --commit "$P_SHA" --allow-protected --reason intentional | jq -e '.state == "handed_off"' >/dev/null || fail "allow-protected"
jq '.chapters.terms.terms[0].definition = "d2"' context.json > "$work/c.tmp" && mv "$work/c.tmp" context.json
git add context.json && git commit -qm "terms edit"; C_TERMS=$(git rev-parse HEAD)
q guard n gd e handoff --commit "$C_TERMS" --reason terms | jq -e '.state == "landed"' >/dev/null || fail "terms allowed"
jq '.chapters.rules.languages[0].libs += ["py"]' context.json > "$work/c.tmp" && mv "$work/c.tmp" context.json
git add context.json && git commit -qm "rules sneak"; C_RULES=$(git rev-parse HEAD)
q guard c gd2 --kind direct >/dev/null
refuse E_PROTECTED_FILE guard n gd2 e handoff --commit "$C_RULES" --reason sneak
git reset -q --hard HEAD~1
printf 'let y = 2\n' > src/quest/leak.ml && git add src/quest/leak.ml && git commit -qm "leak"; C_SRC=$(git rev-parse HEAD)
refuse E_DOC_ONLY_NODE guard n gr e handoff --commit "$C_SRC" --allow-protected --reason leak
mkdir -p docs/quests/guard && printf '# Report\n' > docs/quests/guard/REPORT.md && git add docs/quests/guard/REPORT.md && git commit -qm "report"; C_DOC=$(git rev-parse HEAD)
q guard n gr e handoff --commit "$C_DOC" --reason ok | jq -e '.state == "landed"' >/dev/null || fail "research doc land"

# 3. 1-shot --prepare-desk, --prepare-grades, brief (--role/--desk/--out), --release-desk, CAS approve --commit, and Ticket #97 historical files_read
mkdir -p docs/quests/os-q
cat > docs/quests/os-q/quest.json <<'JSON'
{"version":1,"quest":"os-q","status":"proposed","date":"2026-12-13","title":"OS","tldr":"One-shot + preflight reloc.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","demo":["d"],"success_picture":["s"],"preflight_research":{"mode":"full","summary":"Read market_profile.ml.","files_read":["market_profile.ml"],"sota_refs":[{"source":"https://example.com","takeaway":"t"}]}},"scope":{"in":["core"],"out":["none"]},"contract":{"inputs":["i"],"outputs":["o"]},"design":{"summary":"Add core.","layout":["core.txt"],"names":["core"],"concepts":["desk"],"alternatives_considered":[{"option":"a","why_rejected":"b"}]},"nodes":[{"id":"node-core-1-add-file","node":"a.1","title":"add-core-file","tldr":"Create core.txt and verify handoff.","kind":"code","lane":"standard","depends_on":[],"intent":"core","output":"core.txt","acceptance":{"objective":"GATE-CORE","prove_by":{"cmds":["true"]},"done_when":"ok"}},{"id":"node-act-1-confirm","node":"b.1","title":"confirm-live-check","tldr":"Approve live check after core lands.","kind":"human-actor","lane":"micro","depends_on":["node-core-1-add-file"],"intent":"verify","output":"ok.md","acceptance":{"objective":"verified","prove_by":{"checks":["live"]},"done_when":"ok"}}]}}
JSON
git add docs/quests/os-q/quest.json && git commit -qm "frame os-q"
os_init=$(q c --file docs/quests/os-q/quest.json --prepare-desk)
os_desk=$(echo "$os_init" | jq -r .desk)
[ -d "$os_desk" ] || fail "oneshot desk missing"
echo "$os_init" | jq -e '.ok and .ready == ["node-core-1-add-file"]' >/dev/null || fail "oneshot init: $os_init"
mkdir -p terminal && git mv market_profile.ml terminal/display.ml && git commit -qm "mv market_profile"
out_chk=$(q check os-q --format json) || fail "q check os-q failed: $out_chk"
echo "$out_chk" | jq -e '.ok and .counts.major == 0' >/dev/null || fail "historical files_read after git mv: $out_chk"
echo core > "$os_desk/core.txt" && git -C "$os_desk" add core.txt && git -C "$os_desk" commit -qm "feat: core"
OS_SHA=$(git -C "$os_desk" rev-parse HEAD); OS_SHORT=$(git -C "$os_desk" rev-parse --short=7 HEAD)
os_ho=$(q os-q n node-core-1-add-file e handoff --commit "$OS_SHA" --prepare-grades --reason c1)
os_run=$(echo "$os_ho" | jq -r .grade_prep.run_id); os_gdesk=$(echo "$os_ho" | jq -r .grade_prep.desk); os_bf=$(echo "$os_ho" | jq -r .grade_prep.roles[0].brief_path)
[ -f "$os_bf" ] || fail "brief file missing"
echo "$os_ho" | jq -e '(.grade_prep.roles | length) == 2 and .grade_prep.roles[0].role == "correctness"' >/dev/null || fail "prepare-grades"
q os-q n node-core-1-add-file brief --role craft --desk "$os_gdesk" --out "$work/craft.md" | jq -e '.ok and (.brief_digest | length) == 32' >/dev/null || fail "brief --out"
echo stray > "$os_gdesk/stray.txt"
refuse E_WORKTREE os-q n node-core-1-add-file e grade --verdict ship --release-desk "$os_run" --reason dirty --evidence "$(fixture_packet "$(echo "$os_ho" | jq -ec .grade_prep.binding)" ship false "")"
rm -f "$os_gdesk/stray.txt"
fixture_grade q os-q n node-core-1-add-file e grade --verdict ship --release-desk "$os_run" --reason ok | jq -e '.state == "landed" and .released == true and .quest_ready == ["node-act-1-confirm"]' >/dev/null || fail "release-desk"
[ ! -d "$os_gdesk" ] || fail "grade desk survived"
[ ! -f "$os_bf" ] || fail "brief file survived"
BP3_DECIDER=human refuse E_COMMIT_MISMATCH approve --expect-seq 1 --commit "$B" --reason "wrong sha"
BP3_DECIDER=human q approve --expect-seq 1 --commit "$OS_SHORT" --reason "live ok" | jq -e --arg s "$OS_SHA" '.ok and .state == "landed" and .approved_commit == $s' >/dev/null || fail "CAS approve --commit"
BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 harness desk release --quest os-q >/dev/null

# 4. No --file: an ad hoc gate still cannot replace a declared code node.
mkdir -p docs/quests/ca-shadow
jq '.quest="ca-shadow" | .chapters.nodes=[(.chapters.nodes[0] | .kind="code" | .id="node-shadow" | .lane="standard")]' \
  docs/quests/os-q/quest.json > docs/quests/ca-shadow/quest.json
git add docs/quests/ca-shadow/quest.json && git commit -qm "declare code obligation"
q c ca-shadow >/dev/null && q ca-shadow c node-shadow --kind human-gate >/dev/null
rc=0; out=$(BP3_DECIDER=human-approved-llm-yolo q ca-shadow approve node-shadow --reason shadow 2>&1) || rc=$?
[ "$rc" = 1 ] || fail "ad hoc approval shadowed code: $out"
jq -e '.error.code=="E_HUMAN_REQUIRED" and .error.facts.reason=="untrusted_policy"' <<<"$out" >/dev/null || fail "shadow code: $out"
q ca-shadow n node-shadow r | jq -e '.state=="todo" and .grades==[] and .revisions==[]' >/dev/null || fail "shadow mutated"

echo "g tests: ok"
