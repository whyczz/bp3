#!/usr/bin/env bash
# Runnable end-to-end demo for 2026-11-30-quest-maps (scratch sandbox only).
# Exercises: human-actor refusal/approval, bp3 map check overlap refusal/recovery,
# map/<slug> & --base desks, live landed_in_map unlocking Wave 2, and
# bp3 release --map [--partial] refusal + partial + full promotion.
set -euo pipefail

repo_root=$(cd "$(dirname "$0")/../../../.." && pwd)
bin="$repo_root/_build/default/src/quest/main.exe"
[ -x "$bin" ] || { echo "build first: dune build src/quest/main.exe" >&2; exit 2; }

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
repo="$work/repo"
desks="$work/desks"
mkdir -p "$repo/plans" "$repo/docs/maps/demo" "$repo/docs/icebox" "$desks"
cp "$repo_root/plans/default.yaml" "$repo/plans/"
printf 'version = 1\nrepo = "map-demo"\n' > "$repo/backpack.toml"
printf '0.0.0\n' > "$repo/VERSION"

git -C "$repo" init -q -b master
git -C "$repo" config user.email "demo@example.com"
git -C "$repo" config user.name "Demo"

bp3() {
  (cd "$repo" && BP3_ROOT="$repo" BP3_DESKS_DIR="$desks" BP3_DB="$work/bp3.sqlite" "$bin" "$@")
}

mkdir -p "$repo/docs/quests/q1" "$repo/docs/quests/q-av" "$repo/docs/quests/q2"
printf -- '---\nstatus: proposed\nhome_repo: map-demo\ndate: 2026-11-30\nbump: minor\n---\n# q1\n' > "$repo/docs/quests/q1/QUEST.md"
printf -- '---\nstatus: proposed\nhome_repo: map-demo\ndate: 2026-11-30\nbump: none\n---\n# q-av\n' > "$repo/docs/quests/q-av/QUEST.md"
printf -- '---\nstatus: proposed\nhome_repo: map-demo\ndate: 2026-11-30\nbump: patch\n---\n# q2\n' > "$repo/docs/quests/q2/QUEST.md"
printf -- '---\nstatus: frozen\ndate: 2026-11-30\npromoted: null\n---\n# future\n' > "$repo/docs/icebox/2026-11-30-future.md"

cat > "$repo/docs/maps/demo/map.json" <<'EOF'
{
  "version": 1,
  "id": "demo",
  "title": "Quest Maps Demo",
  "tldr": "Demonstrate human-actor, waves, overlap_files, map/<slug>, and release --map.",
  "context": "Self-contained scratch fixture.",
  "status": "active",
  "overlap_files": [],
  "tracks": [
    {"id": "core", "title": "Core"},
    {"id": "ops", "title": "Ops"}
  ],
  "quests": [
    {"slug": "q1", "label": "1.1", "track": "core", "summary": "Core feature", "depends_on": [], "owns": ["src/core/**", "README.md"]},
    {"slug": "q-av", "label": "1.2", "track": "ops", "summary": "Physical AV checkoff", "depends_on": [], "owns": ["README.md"]},
    {"slug": "q2", "label": "2.1", "track": "core", "summary": "Wave 2 follow-on", "depends_on": ["q1", "q-av"], "owns": ["src/app/**"]},
    {"slug": "q-ice", "label": "9.0", "track": "ops", "summary": "Frozen slot", "depends_on": ["q2"], "owns": [], "icebox": ["docs/icebox/2026-11-30-future.md"], "trigger": "later"}
  ]
}
EOF
git -C "$repo" add -A && git -C "$repo" commit -qm "init demo"

echo "=== 1. Same-wave owns overlap refusal (E_OWNS_OVERLAP) ==="
rc=0; out=$(bp3 map check demo 2>&1) || rc=$?
echo "exit=$rc $(echo "$out" | jq -c '{ok, code: .errors[0].code, msg: .errors[0].message}')"
[ "$rc" -eq 1 ]

echo "=== 2. Recovery: declare README.md in overlap_files -> check & diagram ==="
jq '.overlap_files = ["README.md"]' "$repo/docs/maps/demo/map.json" > "$repo/docs/maps/demo/map.json.tmp"
mv "$repo/docs/maps/demo/map.json.tmp" "$repo/docs/maps/demo/map.json"
git -C "$repo" add docs/maps/demo/map.json && git -C "$repo" commit -qm "allow README.md overlap"
bp3 map check demo | jq -c '{ok, errors, warnings}'
bp3 map diagram demo --format ascii

echo "=== 3. human-actor refusal (yolo) -> recovery (BP3_DECIDER=human) ==="
bp3 q c q-av >/dev/null
bp3 q q-av c av1 --kind human-actor >/dev/null
rc=0; out=$(BP3_DECIDER=human-approved-llm-yolo bp3 q q-av n av1 e approve --reason "try yolo" 2>&1) || rc=$?
echo "yolo exit=$rc $(echo "$out" | jq -c '{ok, code: .error.code}')"
[ "$rc" -eq 1 ]
BP3_DECIDER=human bp3 q q-av n av1 e approve --reason "verified AV in person" | jq -c '{ok, state, fin}'

echo "=== 4. Stage Wave 1 on map/demo -> q1 + q-av landed_in_map unlocks q2 ==="
MDESK=$(bp3 harness desk prepare --map demo | jq -r .path)
bp3 q c q1 >/dev/null && bp3 q q1 c n1 --kind direct >/dev/null
Q1DESK=$(bp3 harness desk prepare --quest q1 --base map/demo | jq -r .path)
mkdir -p "$Q1DESK/src/core" && printf 'let v = 1\n' > "$Q1DESK/src/core/v.ml"
git -C "$Q1DESK" add -A && git -C "$Q1DESK" commit -qm "q1 impl"
Q1SHA=$(git -C "$Q1DESK" rev-parse HEAD)
(cd "$Q1DESK" && BP3_ROOT="$Q1DESK" BP3_DESKS_DIR="$desks" BP3_DB="$work/bp3.sqlite" "$bin" q q1 n n1 e handoff --commit "$Q1SHA" --reason "q1 done" >/dev/null)
git -C "$MDESK" merge --no-ff -qm "merge q1" quest/q1
bp3 harness desk release --quest q1 >/dev/null
bp3 map wave demo | jq -c '{ok, landed_in_map, launchable: [.launchable[].slug]}'

echo "=== 5. bp3 release --map refusal (E_MAP_INCOMPLETE) -> --partial -> full ==="
rc=0; out=$(BP3_DECIDER=human bp3 release --map demo --no-gh 2>&1) || rc=$?
echo "incomplete exit=$rc $(echo "$out" | jq -c '{ok, code: .error.code, unfinished: .error.facts.unfinished}')"
[ "$rc" -eq 1 ]
BP3_DECIDER=human bp3 release --map demo --partial --no-gh | jq -c '{ok, partial, bump, tag, map_status, promoted_quests, branch_deleted}'

bp3 q c q2 >/dev/null && bp3 q q2 c n1 --kind direct >/dev/null
Q2DESK=$(bp3 harness desk prepare --quest q2 --base map/demo | jq -r .path)
mkdir -p "$Q2DESK/src/app" && printf 'let a = 2\n' > "$Q2DESK/src/app/a.ml"
git -C "$Q2DESK" add -A && git -C "$Q2DESK" commit -qm "q2 impl"
Q2SHA=$(git -C "$Q2DESK" rev-parse HEAD)
(cd "$Q2DESK" && BP3_ROOT="$Q2DESK" BP3_DESKS_DIR="$desks" BP3_DB="$work/bp3.sqlite" "$bin" q q2 n n1 e handoff --commit "$Q2SHA" --reason "q2 done" >/dev/null)
git -C "$MDESK" merge --no-ff -qm "merge q2" quest/q2
bp3 harness desk release --quest q2 >/dev/null

BP3_DECIDER=human bp3 release --map demo --no-gh | jq -c '{ok, partial, bump, tag, map_status, promoted_quests, branch_deleted}'
echo "final map.json status: $(jq -r .status "$repo/docs/maps/demo/map.json") | VERSION: $(cat "$repo/VERSION")"
echo "demo: ok"
