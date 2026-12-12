#!/usr/bin/env bash
set -euo pipefail

# Scratch sandbox demo for 2026-12-12-warden-desk-and-check-fixes (#74, #75, #71, #68).
# Never touches this repo's state or ~/.local/share/bp3/bp3.sqlite.
root=$(cd "$(dirname "$0")/../../../.." && pwd)
bin="$root/_build/default/src/quest/main.exe"
[ -x "$bin" ] || { echo "build first: dune build src/quest/main.exe" >&2; exit 2; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

export BP3_DB="$work/bp3.sqlite"
export BP3_DESKS_DIR="$work/desks"
export BP3_Q_BIN="$bin"
export BP3_HARNESS=pi BP3_MODEL=demo

repo="$work/repo"
mkdir -p "$repo/bin" "$repo/plans" "$repo/src/quest"
cp "$root/bin/bp3" "$repo/bin/"
cp "$root"/plans/*.yaml "$repo/plans/"
printf '(* stub *)\n' > "$repo/src/quest/stub.ml"
cd "$repo"
git init -q -b master
git config user.email demo@example.com
git config user.name demo
echo base > a.txt
git add . && git commit -qm "init bp3-in-bp3 sandbox"

echo "=== 1. Ticket #74: Warden feedback.json applied-SHA exemption (incl. master CWD) ==="
mkdir -p docs/quests/2026-12-12-qdemo
cat > docs/quests/2026-12-12-qdemo/quest.json <<'JSON'
{"version":1,"quest":"2026-12-12-qdemo","status":"proposed","date":"2026-12-12","title":"Demo","tldr":"Demo wave-auto feedback.json SHA exemption.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"preflight_research":{"mode":"waived","reason":"demo"}},"nodes":[{"id":"node-demo-core","title":"demo-core","tldr":"Land primary demo implementation node cleanly.","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
JSON
git add docs/quests/2026-12-12-qdemo/quest.json && git commit -qm "docs: frame qdemo"
./bin/bp3 q c 2026-12-12-qdemo --file docs/quests/2026-12-12-qdemo/quest.json >/dev/null
git checkout -qb quest/2026-12-12-qdemo
echo impl >> a.txt && git add a.txt && git commit -qm "feat: impl"
sha_impl=$(git rev-parse HEAD)
./bin/bp3 q 2026-12-12-qdemo n node-demo-core e handoff --commit "$sha_impl" --reason "ready" >/dev/null
./bin/bp3 q 2026-12-12-qdemo n node-demo-core e grade --verdict ship --reason "ship" >/dev/null
echo minor_fix >> a.txt && git add a.txt && git commit -qm "fix(warden): wave-auto minor"
sha_fix=$(git rev-parse --short=7 HEAD)
cat > docs/quests/2026-12-12-qdemo/feedback.json <<JSON
{"version":1,"quest":"2026-12-12-qdemo","proposals":[{"id":"p1","disposition":"applied $sha_fix (wave-auto)"}]}
JSON
git add docs/quests/2026-12-12-qdemo/feedback.json && git commit -qm "docs(warden): feedback"
git checkout -q master
out_w=$(./bin/bp3 warden 2026-12-12-qdemo --no-sessions)
echo "master-CWD warden post_land_bugfix count: $(echo "$out_w" | jq '[.findings[] | select(.rule == "post_land_bugfix")] | length')"
echo "$out_w" | jq -e 'all(.findings[]; .rule != "post_land_bugfix")' >/dev/null

echo "=== 2. Ticket #75: desk prune protects active 0-commit map-* desk, releases landed map ==="
mkdir -p docs/maps/actmap docs/maps/donemap
printf '{"version":1,"map":"actmap","title":"Active","tldr":"Active map.","status":"proposed","tracks":[{"id":"t1","quests":[]}]}\n' > docs/maps/actmap/map.json
printf '{"version":1,"map":"donemap","title":"Done","tldr":"Done map.","status":"landed","tracks":[{"id":"t1","quests":[]}]}\n' > docs/maps/donemap/map.json
git add docs/maps/ && git commit -qm "docs: maps"
git branch quest/donemap master
./bin/bp3 harness desk prepare --map actmap >/dev/null
./bin/bp3 harness desk prepare --map donemap >/dev/null
sqlite3 "$BP3_DB" "UPDATE maps SET status='landed' WHERE slug='donemap';"
out_p=$(./bin/bp3 harness desk prune --dry-run)
echo "$out_p" | jq '{released, kept, deleted_branches}'
echo "$out_p" | jq -e '([.kept[] | select(.run_id == "map-actmap" and .reason == "active")] | length) == 1 and (.released | index("map-donemap")) != null and (.deleted_branches | index("quest/donemap")) == null' >/dev/null

echo "=== 3. Ticket #71: explicit rc_bp3_in_bp3 allows skills.ml + SKILL.md only in bp3-in-bp3 ==="
mkdir -p docs/quests/2026-12-12-qskill
cat > docs/quests/2026-12-12-qskill/quest.json <<'JSON'
{"version":1,"quest":"2026-12-12-qskill","status":"proposed","date":"2026-12-12","title":"Skill","tldr":"Verify bp3-in-bp3 skills.ml carve-out.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"preflight_research":{"mode":"waived","reason":"demo"}},"nodes":[{"id":"node-skill-reg","title":"skill-reg","tldr":"Update skill doc alongside bp3 skill registry.","kind":"code","lane":"micro","intent":"i","output":"skills/demo/SKILL.md, src/skills/skills.ml","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}
JSON
out_q=$(./bin/bp3 q check 2026-12-12-qskill --format json)
echo "bp3-in-bp3 q check ok: $(echo "$out_q" | jq '.ok') (major=$(echo "$out_q" | jq '.counts.major'))"
echo "$out_q" | jq -e '.ok == true and .counts.major == 0' >/dev/null

echo "=== 4. Ticket #68: Exit Pass red-chair brief includes external-setup human-actor gate ==="
brief_path=$(./bin/bp3 pass render quest --stage exit --quest 2026-12-12-qdemo | jq -r '.passes[] | select(.id == "red-chair") | .brief_path')
grep -F "External-setup hard-stop gate" "$brief_path"

echo "ALL 4 DEMO CHECKS PASSED"
