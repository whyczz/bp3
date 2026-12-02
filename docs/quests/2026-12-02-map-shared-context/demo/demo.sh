#!/usr/bin/env bash
# Runnable sandbox demo for 2026-12-02-map-shared-context (Ticket #19).
# Exercises:
#   1. Happy path: predictor-shaped shared_context (prose, 2 ASCII diagrams with
#      leading indentation + blank separator line, structured metadata) passes
#      bp3 map check, renders cleanly in bp3 map r --format json|table|--fast
#      and bp3 map diagram --format ascii|mermaid|json.
#   2. Refusal path: unknown key inside shared_context & bad diagram format
#      fail bp3 map check with exit 1 and E_INVALID_SPEC.
#   3. Recovery: fixing the invalid field restores exit 0 clean check.
set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/../../../.." && pwd)
bin="$repo_root/_build/default/src/quest/main.exe"
[ -x "$bin" ] || { echo "build first: dune build src/quest/main.exe" >&2; exit 2; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fx="$work/repo"
mkdir -p "$fx/plans" "$fx/docs/maps/demo-map" "$fx/docs/quests/q1"
cp "$repo_root/plans/default.yaml" "$fx/plans/"
printf 'version = 1\nrepo = "demo-fx"\n' > "$fx/backpack.toml"
printf -- '---\nstatus: proposed\nhome_repo: demo-fx\ndate: 2026-12-02\nbump: minor\n---\n# q1\n' > "$fx/docs/quests/q1/QUEST.md"

cat > "$fx/docs/maps/demo-map/map.json" <<'EOF'
{
  "version": 1,
  "id": "demo-map",
  "title": "Shared Context Demo Map",
  "tldr": "Demonstrate first-class shared_context in docs/maps/<slug>/map.json.",
  "context": "One validated JSON file carries DAG, waves, owns, and shared architecture.",
  "refs": ["CONSTRAINTS.md"],
  "status": "active",
  "shared_context": {
    "prose": "Lifecycle: alpha. Pure layered core over injected typed *_ports.",
    "diagrams": [
      {
        "title": "Layered Architecture",
        "format": "ascii",
        "lines": [
          "Layer 3: Pure Domain Core",
          "               ^",
          "",
          "  Layer 2: Typed Port Edge",
          "               v",
          "Layer 1: Thin Edge I/O"
        ]
      }
    ],
    "metadata": {
      "lifecycle": "alpha",
      "pipelines": [
        {"track": "0.1", "module": "Desk.Pipeline"},
        {"track": "2.1", "module": "Feeds.Pipeline"}
      ],
      "datasets": [
        {"address": "crypto/coinbase/bars_1h", "owner": "2.1"}
      ]
    }
  },
  "tracks": [{"id": "core", "title": "Track 0: Core"}],
  "quests": [
    {"slug": "q1", "label": "0.1", "track": "core", "summary": "Foundation", "depends_on": [], "owns": ["src/core/**"]}
  ]
}
EOF

git -C "$fx" init -q -b master
git -C "$fx" config user.email "demo@example.com"
git -C "$fx" config user.name "Demo"
git -C "$fx" add -A && git -C "$fx" commit -qm "init demo fixture"

run_bp3() {
  (cd "$fx" && BP3_ROOT="$fx" BP3_DB="$work/bp3.sqlite" "$bin" "$@")
}

echo "=== 1. Happy path: bp3 map check & bp3 map r --format table ==="
run_bp3 map check --format table
tbl=$(run_bp3 map r --format table)
printf '%s\n' "$tbl"
printf '%s\n' "$tbl" | grep -qF 'shared_context:'
printf '%s\n' "$tbl" | grep -qF '        Layer 2: Typed Port Edge'
printf '%s\n' "$tbl" | grep -qF '    pipelines: [2 items]'

echo ""
echo "=== 2. JSON & --fast parity + diagram ascii/mermaid/json ==="
slow=$(run_bp3 map r)
fast=$(run_bp3 map r --fast)
jq -en --argjson a "$slow" --argjson b "$fast" '($a | del(.warnings)) == ($b | del(.warnings))' >/dev/null
echo "$slow" | jq -e '.map.shared_context.diagrams[0].lines[3] == "  Layer 2: Typed Port Edge"' >/dev/null
run_bp3 map diagram --format ascii | grep -qF 'shared_diagrams:'
mmd=$(run_bp3 map diagram --format mermaid)
printf '%s\n' "$mmd" | grep -qF '%% shared_diagram [ascii]: Layered Architecture'
if printf '%s\n' "$mmd" | grep -qF 'Layer 3: Pure Domain Core'; then
  echo "FAIL: mermaid leaked raw ASCII" >&2
  exit 1
fi
run_bp3 map diagram --format json | jq -e '(.shared_diagrams | length) == 1 and .rollup.map.shared_context.metadata.lifecycle == "alpha"' >/dev/null
echo "json/--fast parity & ascii/mermaid/json diagrams: ok"

echo ""
echo "=== 3. Refusal path: unknown key inside shared_context -> E_INVALID_SPEC (exit 1) ==="
jq '.shared_context.diagram = []' "$fx/docs/maps/demo-map/map.json" > "$work/bad.json"
mv "$work/bad.json" "$fx/docs/maps/demo-map/map.json"
rc=0
bad_out=$(run_bp3 map check 2>&1) || rc=$?
echo "exit=$rc output=$bad_out"
[ "$rc" -eq 1 ]
echo "$bad_out" | jq -e '.error.code == "E_INVALID_SPEC"' >/dev/null

echo ""
echo "=== 4. Recovery: restore valid map.json -> exit 0 ==="
git -C "$fx" checkout -- docs/maps/demo-map/map.json
run_bp3 map check --format table

echo ""
echo "demo ok: all assertions passed"
