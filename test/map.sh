#!/usr/bin/env bash
# End-to-end fixture suite for bp3 map CLI, map/<slug> & --base desks,
# live quest/icebox joins, overlap_files vs E_OWNS_OVERLAP, and diagrams
# (quest-maps map.2).
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
bin="$root/_build/default/src/quest/main.exe"
[ -x "$bin" ] || { echo "build first: dune build src/quest/main.exe" >&2; exit 2; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

repo="$work/repo"
desks="$work/desks"
mkdir -p "$repo/plans" "$repo/docs/maps/demo" "$repo/docs/icebox" "$desks"
cp "$root/plans/default.yaml" "$repo/plans/"
printf 'version = 1\nrepo = "map-fx"\n' > "$repo/backpack.toml"

git -C "$repo" init -q -b master
git -C "$repo" config user.email "t@example.com"
git -C "$repo" config user.name "Tester"

bp3_cmd() {
  (cd "$repo" && BP3_ROOT="$repo" BP3_DESKS_DIR="$desks" BP3_DB="$work/bp3.sqlite" "$bin" "$@")
}

# Create quests: q-ext (landed external prereq), q1, q2, q-manual, q-human, q3
mkdir -p "$repo/docs/quests/q-ext" "$repo/docs/quests/q1" "$repo/docs/quests/q2" \
         "$repo/docs/quests/q-manual" "$repo/docs/quests/q-human" "$repo/docs/quests/q3"
printf -- '---\nstatus: landed\nhome_repo: map-fx\ndate: 2026-11-29\nbump: minor\n---\n# q-ext\n' > "$repo/docs/quests/q-ext/QUEST.md"
printf -- '---\nstatus: proposed\nhome_repo: map-fx\ndate: 2026-11-30\nbump: minor\n---\n# q1\n' > "$repo/docs/quests/q1/QUEST.md"
printf '{"version":1,"quest":"q1","title":"Q1","tldr":"t","bump":"minor","nodes":[{"id":"n1","title":"n1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}\n' > "$repo/docs/quests/q1/quest.json"
printf -- '---\nstatus: proposed\nhome_repo: map-fx\ndate: 2026-11-30\nbump: patch\n---\n# q2\n' > "$repo/docs/quests/q2/QUEST.md"
printf -- '---\nstatus: proposed\nhome_repo: map-fx\ndate: 2026-11-30\nbump: none\n---\n# q-manual\n' > "$repo/docs/quests/q-manual/QUEST.md"
printf -- '---\nstatus: proposed\nhome_repo: map-fx\ndate: 2026-11-30\nbump: none\n---\n# q-human\n' > "$repo/docs/quests/q-human/QUEST.md"
printf -- '---\nstatus: proposed\nhome_repo: map-fx\ndate: 2026-11-30\nbump: minor\n---\n# q3\n' > "$repo/docs/quests/q3/QUEST.md"

printf -- '---\nstatus: frozen\ndate: 2026-11-30\npromoted: null\n---\n# ice\n' > "$repo/docs/icebox/2026-11-30-ice.md"

cat > "$repo/docs/maps/demo/map.json" <<'EOF'
{
  "version": 1,
  "id": "demo",
  "title": "Demo Map",
  "tldr": "Two waves plus manual, human-actor, planned, and icebox slots.",
  "context": "Verifies end-to-end map CLI, map/<slug> desks, and overlap_files.",
  "status": "active",
  "overlap_files": ["README.md"],
  "tracks": [
    {"id": "core", "title": "Track 0: Core"},
    {"id": "ops", "title": "Track 1: Ops"}
  ],
  "quests": [
    {"slug": "q1", "label": "0.1", "track": "core", "summary": "Core base", "depends_on": ["q-ext"], "owns": ["src/core/**", "README.md"]},
    {"slug": "q2", "label": "1.1", "track": "ops", "summary": "Ops alerts", "depends_on": [], "owns": ["src/ops/**", "README.md"]},
    {"slug": "q-manual", "label": "1.0", "track": "ops", "manual": true, "summary": "Hardware setup", "depends_on": [], "owns": ["MINI.md"]},
    {"slug": "q-human", "label": "1.2", "track": "ops", "summary": "AV checkoff", "depends_on": [], "owns": ["AV.md"]},
    {"slug": "q-planned", "label": "1.3", "track": "ops", "summary": "Unframed future quest", "depends_on": [], "owns": ["src/future/**"]},
    {"slug": "q3", "label": "0.2", "track": "core", "summary": "Follow-on", "depends_on": ["q1", "q-human"], "owns": ["src/app/**"]},
    {"slug": "q-ice", "label": "2.0", "track": "ops", "summary": "Frozen item", "depends_on": ["q3"], "owns": [], "icebox": ["docs/icebox/2026-11-30-ice.md"], "trigger": "disk > 10GB"}
  ]
}
EOF

git -C "$repo" add -A && git -C "$repo" commit -qm "init fixture"

# 1. list & ls aliases + table format
out=$(bp3_cmd map list)
echo "$out" | jq -e '.ok == true and (.maps | length) == 1 and .maps[0].id == "demo" and .maps[0].status == "active" and .maps[0].quests_icebox == 1' >/dev/null || fail "map list: $out"
out_ls=$(bp3_cmd map ls)
echo "$out_ls" | jq -e '.ok == true and .maps[0].id == "demo"' >/dev/null || fail "map ls: $out_ls"
bp3_cmd map list --format table | grep -q "demo" || fail "map list table"

# 2. r & read aliases (auto-select sole active map)
out=$(bp3_cmd map r)
echo "$out" | jq -e '.ok == true and .map.id == "demo" and (.waves[0] | index("q1") != null) and (.waves[1] == ["q3"]) and (.icebox | length == 1)' >/dev/null || fail "map r: $out"
out_read=$(bp3_cmd map read)
echo "$out_read" | jq -e '.ok == true and .map.id == "demo"' >/dev/null || fail "map read: $out_read"
bp3_cmd map r --format table | grep -q "q1" || fail "map r table"

# 3. Explicit missing --branch fails loud with exit 2 (E_NOT_FOUND)
rc=0; out=$(bp3_cmd map r demo --branch no-such-branch 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "missing --branch rc=$rc: $out"
echo "$out" | jq -e '.error.code == "E_NOT_FOUND"' >/dev/null || fail "missing --branch code: $out"

# 4. check & wave pass with README.md in overlap_files; wave partitions manual_ready & needs_framing
out=$(bp3_cmd map check)
echo "$out" | jq -e '.ok == true and (.errors | length) == 0' >/dev/null || fail "map check clean: $out"
out=$(bp3_cmd map wave)
echo "$out" | jq -e '.ok == true and ([.launchable[].slug] == ["q-human","q1","q2"]) and ([.manual_ready[].slug] == ["q-manual"]) and (.needs_framing == ["q-planned"]) and (.next_wave_preview == ["q3"]) and (.launchable[] | select(.slug=="q1") | .has_quest_json == true)' >/dev/null || fail "map wave initial: $out"

# 5. Ambiguous active maps -> exit 2 (E_AMBIGUOUS_MAP), explicit slug still works
mkdir -p "$repo/docs/maps/demo2"
sed 's/"id": "demo"/"id": "demo2"/' "$repo/docs/maps/demo/map.json" > "$repo/docs/maps/demo2/map.json"
rc=0; out=$(bp3_cmd map r 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "ambiguous map rc=$rc: $out"
echo "$out" | jq -e '.error.code == "E_AMBIGUOUS_MAP"' >/dev/null || fail "ambiguous map code: $out"
bp3_cmd map r demo | jq -e '.ok == true and .map.id == "demo"' >/dev/null || fail "explicit slug with 2 active maps"
rm -rf "$repo/docs/maps/demo2"

# 6. Same-wave owns overlap outside overlap_files -> exit 1 on BOTH check and wave
jq '(.quests[] | select(.slug=="q2") | .owns) += ["src/core/types.ml"]' "$repo/docs/maps/demo/map.json" > "$work/ov.json"
mv "$work/ov.json" "$repo/docs/maps/demo/map.json"
rc=0; out=$(bp3_cmd map check demo 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "overlap check rc=$rc: $out"
echo "$out" | jq -e '.ok == false and any(.errors[]; .code == "E_OWNS_OVERLAP")' >/dev/null || fail "overlap check json: $out"
rc=0; out=$(bp3_cmd map wave demo 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "overlap wave rc=$rc: $out"
echo "$out" | jq -e '.ok == false and any(.errors[]; .code == "E_OWNS_OVERLAP")' >/dev/null || fail "overlap wave json: $out"
git -C "$repo" checkout -- docs/maps/demo/map.json

# 7. desk prepare --map demo + --quest q1 --base map/demo + invalid --base refusal
rc=0; out=$(bp3_cmd harness desk prepare --quest q1 --base bogus-ref 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "invalid --base rc=$rc: $out"
echo "$out" | jq -e '.error.code == "E_NOT_FOUND"' >/dev/null || fail "invalid --base code: $out"

MDESK=$(bp3_cmd harness desk prepare --map demo | jq -r .path)
[ -d "$MDESK" ] || fail "map desk missing: $MDESK"
[ "$(git -C "$MDESK" rev-parse --abbrev-ref HEAD)" = "map/demo" ] || fail "map desk branch wrong"
# Add a marker commit on map/demo to prove --base map/demo starts from map/demo, not master
printf 'map-base\n' > "$MDESK/map-marker.txt"
git -C "$MDESK" add map-marker.txt && git -C "$MDESK" commit -qm "map marker"

QDESK=$(bp3_cmd harness desk prepare --quest q1 --base map/demo | jq -r .path)
[ -f "$QDESK/map-marker.txt" ] || fail "quest desk did not branch from map/demo"

# 8. Live transitions: active -> blocked (starves q3) -> ready_to_promote (holds Wave 2) -> merged into map/demo -> landed_in_map (unlocks q3!)
bp3_cmd q c --file docs/quests/q1/quest.json >/dev/null
bp3_cmd map r demo | jq -e '.map.map_branch == "map/demo" and (.in_flight == ["q1"])' >/dev/null || fail "q1 active in_flight"
bp3_cmd q q1 n n1 e block --reason "wait" >/dev/null
bp3_cmd map r demo | jq -e '.starved == [{"blocked":"q1","starved":["q3"]}]' >/dev/null || fail "blocked q1 starves q3"
BP3_DECIDER=human bp3_cmd q q1 n n1 e resume --reason "go" >/dev/null

mkdir -p "$QDESK/src/core"
printf 'let x = 1\n' > "$QDESK/src/core/x.ml"
git -C "$QDESK" add src/core/x.ml && git -C "$QDESK" commit -qm "q1 work"
Q1_SHA=$(git -C "$QDESK" rev-parse HEAD)
(cd "$QDESK" && BP3_ROOT="$QDESK" BP3_DESKS_DIR="$desks" "$bin" q q1 n n1 e handoff --commit "$Q1_SHA" --reason "done" >/dev/null)

# All nodes landed, not merged into map/demo yet -> ready_to_promote (holds q3!)
bp3_cmd map r demo | jq -e '.ready_to_promote == ["q1"] and (.landed_in_map == []) and (.ready | index("q3") == null)' >/dev/null || fail "q1 ready_to_promote holds q3"

# Merge quest/q1 into map/demo -> q1 flips to landed_in_map!
git -C "$MDESK" merge --no-ff -qm "merge q1" quest/q1
bp3_cmd map r demo | jq -e '.landed_in_map == ["q1"]' >/dev/null || fail "q1 landed_in_map"

# Commit-less human-actor quest q-human approved via BP3_DECIDER=human -> immediately landed_in_map, unlocking q3!
bp3_cmd q c q-human >/dev/null
bp3_cmd q q-human c av1 --kind human-actor >/dev/null
BP3_DECIDER=human bp3_cmd q q-human n av1 e approve --reason "ran AV" >/dev/null
bp3_cmd map r demo | jq -e '(.landed_in_map | sort) == ["q-human","q1"] and (.ready | index("q3") != null)' >/dev/null || fail "q-human landed_in_map unlocks q3"
bp3_cmd map wave demo | jq -e '.ok == true and (.launchable[] | select(.slug=="q3") | .desk_cmd == "bp3 harness desk prepare --quest q3 --base map/demo")' >/dev/null || fail "wave desk_cmd includes --base map/demo"

# 9. Diagrams: ascii, mermaid, json
bp3_cmd map diagram demo --format ascii | grep -q "map demo diagram" || fail "diagram ascii"
bp3_cmd map diagram demo --format mermaid | grep -q "graph LR" || fail "diagram mermaid"
bp3_cmd map diagram demo --format json | jq -e '.ok == true and .map == "demo" and (.ascii | length > 0) and (.mermaid | length > 0)' >/dev/null || fail "diagram json"

# 10. W_ICEBOX_PROMOTED warning when icebox file has promoted: set
printf -- '---\nstatus: promoted\ndate: 2026-11-30\npromoted: docs/quests/q-ice\n---\n# ice\n' > "$repo/docs/icebox/2026-11-30-ice.md"
bp3_cmd map check demo | jq -e '.ok == true and any(.warnings[]; .code == "W_ICEBOX_PROMOTED")' >/dev/null || fail "W_ICEBOX_PROMOTED"
git -C "$repo" checkout -- docs/icebox/2026-11-30-ice.md

# 11. Read-only guarantee on main repo checkout
[ -z "$(git -C "$repo" status --porcelain)" ] || fail "bp3 map mutated main working tree"

# Release desks cleanly
bp3_cmd harness desk release --quest q1 >/dev/null
bp3_cmd harness desk release --map demo >/dev/null

echo "map suite: ok"
