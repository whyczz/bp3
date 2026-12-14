#!/usr/bin/env bash
set -euo pipefail

# Runnable scratch demo for 2026-12-13-warden-layer1-classifiers (Tickets #98, #101).
# Runs strictly inside a temporary git repo + isolated BP3_DB (never touches this repo).

REPO_ROOT="$(cd "$(dirname "$0")/../../../.." && pwd)"
BP3="$REPO_ROOT/_build/default/src/quest/main.exe"
[ -x "$BP3" ] || BP3="$REPO_ROOT/bin/bp3"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export BP3_DB="$TMP/bp3.sqlite"
export BP3_DESKS_DIR="$TMP/desks"

echo "==> Creating scratch repo in $TMP/repo"
mkdir -p "$TMP/repo/test"
cp -R "$REPO_ROOT/plans" "$TMP/repo/plans"
cd "$TMP/repo"
git init -q -b master
git config user.email "demo@bp3.local"
git config user.name "bp3-demo"
cat > backpack.json <<'EOF'
{"version":1,"repo":"demo","lifecycle":"alpha","execution":{"gate":"true"}}
EOF
printf 'hello\n' > app.ml
printf 'let check () =\n  let expected = [\n    "--topic";\n  ] in\n  assert_equal 2 (List.length expected)\n' > test/test_demo.ml
git add backpack.json plans app.ml test/test_demo.ml
git commit -qm "init demo repo"

echo ""
echo "==> 1. Ticket #98: fixture-blocked mutant suite (0 vacuous_test_bounce) vs survived mutant (Major)"
mkdir -p docs/quests/2026-12-13-demo-98
cat > docs/quests/2026-12-13-demo-98/quest.json <<'EOF'
{"version":1,"quest":"2026-12-13-demo-98","status":"proposed","date":"2026-12-13","title":"Demo98","tldr":"Mutant fixture vs survival demo.","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"node-blocked","title":"Blocked","tldr":"Mutant suite blocked by stale fixture.","kind":"code","lane":"micro","intent":"i","output":"app.ml","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}},{"id":"node-survived","title":"Survived","tldr":"Mutant survived weak test.","kind":"code","lane":"micro","intent":"i","output":"app.ml","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
git add docs/quests/2026-12-13-demo-98/quest.json && git commit -qm "docs: frame demo-98"
"$BP3" q c 2026-12-13-demo-98 --file docs/quests/2026-12-13-demo-98/quest.json >/dev/null

echo b1 >> app.ml && git add app.ml && git commit -qm "blocked c1"
"$BP3" q 2026-12-13-demo-98 n node-blocked e handoff --commit "$(git rev-parse HEAD)" --reason "c1" >/dev/null
"$BP3" q 2026-12-13-demo-98 n node-blocked e grade --verdict needs_fix --reason "$(printf 'FINDINGS:\n1. [major] old fixtures preventing the existing frontier mutant tests from running.')" >/dev/null
echo b2 >> app.ml && git add app.ml && git commit -qm "blocked c2"
"$BP3" q 2026-12-13-demo-98 n node-blocked e handoff --commit "$(git rev-parse HEAD)" --reason "c2" >/dev/null
"$BP3" q 2026-12-13-demo-98 n node-blocked e grade --verdict ship --reason "clean" >/dev/null

echo s1 >> app.ml && git add app.ml && git commit -qm "survived c1"
"$BP3" q 2026-12-13-demo-98 n node-survived e handoff --commit "$(git rev-parse HEAD)" --reason "c1" >/dev/null
"$BP3" q 2026-12-13-demo-98 n node-survived e grade --verdict needs_fix --reason "$(printf 'FINDINGS:\n1. [major] frontier mutant survived when assertion only checked length.')" >/dev/null
echo s2 >> app.ml && git add app.ml && git commit -qm "survived c2"
"$BP3" q 2026-12-13-demo-98 n node-survived e handoff --commit "$(git rev-parse HEAD)" --reason "c2" >/dev/null
"$BP3" q 2026-12-13-demo-98 n node-survived e grade --verdict ship --reason "clean" >/dev/null

out98=$("$BP3" warden 2026-12-13-demo-98 --no-sessions)
echo "$out98" | jq '{quest: .quests[0], findings: [.findings[] | {rule, severity, node, observed}]}'
echo "$out98" | jq -e 'all(.findings[]; .rule != "vacuous_test_bounce" or .node != "node-blocked")' >/dev/null
echo "$out98" | jq -e 'any(.findings[]; .rule == "vacuous_test_bounce" and .severity == "major" and .node == "node-survived")' >/dev/null

echo ""
echo "==> 2. Ticket #101: +4/-1 test strengthening (Minor) vs assertion-deletion weakening (Major)"
git checkout -q -b quest/2026-12-13-demo-101
mkdir -p docs/quests/2026-12-13-demo-101
cat > docs/quests/2026-12-13-demo-101/quest.json <<'EOF'
{"version":1,"quest":"2026-12-13-demo-101","status":"proposed","date":"2026-12-13","title":"Demo101","tldr":"Post-land test strengthening demo.","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"node-base","title":"Base","tldr":"Land base feature.","kind":"code","lane":"micro","intent":"i","output":"app.ml","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
EOF
git add docs/quests/2026-12-13-demo-101/quest.json && git commit -qm "docs: frame demo-101"
"$BP3" q c 2026-12-13-demo-101 --file docs/quests/2026-12-13-demo-101/quest.json >/dev/null
echo base >> app.ml && git add app.ml && git commit -qm "feat: base"
"$BP3" q 2026-12-13-demo-101 n node-base e handoff --commit "$(git rev-parse HEAD)" --reason "base" >/dev/null
"$BP3" q 2026-12-13-demo-101 n node-base e grade --verdict ship --reason "clean" >/dev/null

printf 'let check () =\n  let expected = [\n    (if true then\n       "be --json sessions search Jacobian --topic ml/karpathy"\n     else\n       "be --json quiz due --topic ml/karpathy");\n  ] in\n  assert_equal 2 (List.length expected)\n' > test/test_demo.ml
git add test/test_demo.ml && git commit -qm "test: strengthen expected CLI examples (+4/-1)"
out101_a=$("$BP3" warden 2026-12-13-demo-101 --no-sessions)
echo "After +4/-1 strengthening commit:"
echo "$out101_a" | jq '[.findings[] | {rule, severity, observed}]'
echo "$out101_a" | jq -e 'any(.findings[]; .rule == "post_land_test_coverage" and .severity == "minor") and all(.findings[]; .rule != "post_land_bugfix")' >/dev/null

printf 'let check () =\n  let expected = [\n    (if true then\n       "be --json sessions search Jacobian --topic ml/karpathy"\n     else\n       "be --json quiz due --topic ml/karpathy");\n  ] in\n  let _ = expected in\n  let _ = 1 in\n  ()\n' > test/test_demo.ml
git add test/test_demo.ml && git commit -qm "test: drop assertion (+3/-1 weakening)"
out101_b=$("$BP3" warden 2026-12-13-demo-101 --no-sessions)
echo "After assertion-deletion weakening commit:"
echo "$out101_b" | jq '[.findings[] | {rule, severity, observed}]'
echo "$out101_b" | jq -e 'any(.findings[]; .rule == "post_land_test_coverage" and .severity == "minor") and any(.findings[]; .rule == "post_land_bugfix" and .severity == "major")' >/dev/null

echo ""
echo "demo: ok"
