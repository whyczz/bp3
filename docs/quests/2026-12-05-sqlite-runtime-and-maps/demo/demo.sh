#!/usr/bin/env bash
# Scratch sandbox demo for 2026-12-05-sqlite-runtime-and-maps (schema v3).
# Exercises: SQLite map FSM (read-only map.json), manual unlock refusal + human unlock,
# SQLite scratchpad (zero .jsonl/.lock), cross-repo `bp3 harness desk list --all` (zero .meta),
# full `bp3 release --map --no-gh`, terminal re-start refusal, and `bp3 db check` + `bp3 db backup`.
set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/../../../.." && pwd)
bin="$repo_root/_build/default/src/quest/main.exe"
[ -x "$bin" ] || { echo "Build first: dune build src/quest/main.exe" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-demo-sqlite-runtime.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

export HOME="$work/home"
export BP3_DB="$work/bp3.sqlite"
export BP3_DESKS_DIR="$work/desks"
export BP3_Q_BIN="$bin"
export BP3_HARNESS="agy"
export BP3_MODEL="gemini-3-flash"
unset BP3_DECIDER BP3_BACKUP_DIR
mkdir -p "$HOME" "$BP3_DESKS_DIR"

step() { printf '\n==> %s\n' "$1"; }
init_repo() {
  local d="$1" name="$2"
  mkdir -p "$d/bin" "$d/plans"
  cp "$repo_root/bin/bp3" "$d/bin/bp3" && chmod +x "$d/bin/bp3"
  cp "$repo_root/plans/default.yaml" "$d/plans/default.yaml"
  printf '{"version":1,"repo":"%s","lifecycle":"alpha","grade":{"gate":"true"}}\n' "$name" > "$d/backpack.json"
  git -C "$d" init -q -b master
  git -C "$d" config user.email "demo@bp3.local"
  git -C "$d" config user.name "bp3 Demo"
}
bp_in() { local d="$1"; shift; (cd "$d" && BP3_ROOT="$d" "$d/bin/bp3" "$@"); }

# Setup two scratch repos sharing one isolated BP3_DB
r1="$work/alpha-repo"
r2="$work/beta-repo"
init_repo "$r1" "alpha-repo"
init_repo "$r2" "beta-repo"

mkdir -p "$r1/docs/maps/demo-map" "$r1/docs/quests/q1" "$r1/docs/quests/q2-manual"
cat > "$r1/docs/quests/q1/quest.json" <<'EOF'
{"version":1,"quest":"q1","status":"proposed","title":"Wave 1","tldr":"w1","bump":"minor","lifecycle":"alpha","chapters":{"nodes":[{"id":"n1","title":"n1","kind":"code","intent":"w1","output":"w1.txt","acceptance":{"objective":"w1","prove_by":["true"],"done_when":"ok"}}]}}
EOF
cat > "$r1/docs/quests/q2-manual/quest.json" <<'EOF'
{"version":1,"quest":"q2-manual","status":"proposed","title":"Wave 2 Manual","tldr":"w2","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"n2","title":"n2","kind":"code","intent":"w2","output":"w2.txt","acceptance":{"objective":"w2","prove_by":["true"],"done_when":"ok"}}]}}
EOF
cat > "$r1/docs/maps/demo-map/map.json" <<'EOF'
{"version":1,"id":"demo-map","title":"Demo Map","tldr":"2-wave demo","context":"demo","status":"proposed","lifecycle":"alpha","tracks":[{"id":"core","title":"Core"}],"quests":[{"slug":"q1","track":"core","summary":"w1","depends_on":[],"owns":["w1.txt"]},{"slug":"q2-manual","track":"core","summary":"w2","depends_on":["q1"],"manual":true,"owns":["w2.txt"]}]}
EOF
git -C "$r1" add -A && git -C "$r1" commit -qm "init alpha-repo" && git -C "$r1" tag -a v0.1.0 -m "v0.1.0"

mkdir -p "$r2/docs/quests/beta-q1"
cat > "$r2/docs/quests/beta-q1/quest.json" <<'EOF'
{"version":1,"quest":"beta-q1","status":"proposed","title":"Beta Q1","tldr":"b1","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"b1","title":"b1","kind":"code","intent":"b1","output":"b1.txt","acceptance":{"objective":"b1","prove_by":["true"],"done_when":"ok"}}]}}
EOF
git -C "$r2" add -A && git -C "$r2" commit -qm "init beta-repo"

step "1. Start map in SQLite (map.json stays read-only 'proposed')"
bp_in "$r1" map start demo-map | jq -c '{ok, map, status, event, wave}'
printf 'map.json status on disk: %s\n' "$(jq -r .status "$r1/docs/maps/demo-map/map.json")"

step "2. Prepare map desk + Wave 1 quest desk + SQLite scratchpad (zero .jsonl/.lock)"
map_desk=$(bp_in "$r1" harness desk prepare --map demo-map | jq -r .path)
q1_desk=$(bp_in "$r1" q c q1 --file docs/quests/q1/quest.json --prepare-desk --base map/demo-map | jq -r .desk)
bp_in "$q1_desk" q q1 scratchpad add --node n1 --kind gotcha --key k1 --body "WAL mode stays clean" | jq -c '{ok, id: .entry.id, active: .entry.active}'
bp_in "$q1_desk" q q1 scratchpad resolve --key k1 --reason "verified" | jq -c '{ok, id: .entry.id, active: .entry.active}'
test ! -e "$r1/.git/bp3/scratchpad" && echo "Verified: zero .git/bp3/scratchpad files"

step "3. Complete Wave 1 -> merge into map/demo-map -> record merged & wave-pass"
printf 'wave1\n' > "$q1_desk/w1.txt"
git -C "$q1_desk" add w1.txt && git -C "$q1_desk" commit -qm "feat: w1"
q1_sha=$(git -C "$q1_desk" rev-parse HEAD)
bp_in "$q1_desk" q q1 n n1 e handoff --commit "$q1_sha" --reason "ready" >/dev/null
bp_in "$q1_desk" q q1 n n1 e grade --verdict ship --reason "ship" >/dev/null
git -C "$map_desk" merge --no-ff -qm "merge q1" quest/q1
m1=$(git -C "$map_desk" rev-parse HEAD)
bp_in "$r1" harness desk release --quest q1 >/dev/null
bp_in "$r1" map merged demo-map --quest q1 --commit "$m1" --reason "w1 merged" | jq -c '{ok, event, quest}'
bp_in "$r1" map wave-pass demo-map --wave 1 --commit "$m1" --reason "w1 green" | jq -c '{ok, event, wave, next_wave}'

step "4. Refusal path: manual quest unlock requires BP3_DECIDER=human (E_HUMAN_REQUIRED)"
rc=0
err=$(bp_in "$r1" map unlock demo-map --quest q2-manual --reason "bot" 2>&1) || rc=$?
printf 'rc=%s error=%s\n' "$rc" "$(jq -r .error.code <<< "$err")"
test "$rc" -eq 1

step "5. Human unlock + cross-repo 'bp3 harness desk list --all' (zero .meta/)"
BP3_DECIDER=human bp_in "$r1" map unlock demo-map --quest q2-manual --reason "owner go" | jq -c '{ok, event, quest}'
q2_desk=$(bp_in "$r1" q c q2-manual --file docs/quests/q2-manual/quest.json --prepare-desk --base map/demo-map | jq -r .desk)
bp_in "$r2" q c beta-q1 --file docs/quests/beta-q1/quest.json --prepare-desk >/dev/null
bp_in "$r1" harness desk list --all | jq -c '{ok, all, desks: [.worktrees[] | {repo, run_id, missing}]}'
test -z "$(find "$BP3_DESKS_DIR" -name '.meta')" && echo "Verified: zero .meta/ directories"

step "6. Complete Wave 2 -> release --map stamps map.json + quest.json 'landed' once"
printf 'wave2\n' > "$q2_desk/w2.txt"
git -C "$q2_desk" add w2.txt && git -C "$q2_desk" commit -qm "feat: w2"
q2_sha=$(git -C "$q2_desk" rev-parse HEAD)
bp_in "$q2_desk" q q2-manual n n2 e handoff --commit "$q2_sha" --reason "ready" >/dev/null
bp_in "$q2_desk" q q2-manual n n2 e grade --verdict ship --reason "ship" >/dev/null
git -C "$map_desk" merge --no-ff -qm "merge q2-manual" quest/q2-manual
m2=$(git -C "$map_desk" rev-parse HEAD)
bp_in "$r1" harness desk release --quest q2-manual >/dev/null
bp_in "$r1" map merged demo-map --quest q2-manual --commit "$m2" --reason "w2 merged" >/dev/null
bp_in "$r1" map wave-pass demo-map --wave 2 --commit "$m2" --reason "w2 green" >/dev/null
BP3_DECIDER=human bp_in "$r1" release --map demo-map --no-gh | jq -c '{ok, map, map_status, promoted_quests, tag, branch_deleted}'
printf 'Post-release map.json status: %s\n' "$(jq -r .status "$r1/docs/maps/demo-map/map.json")"

step "7. Refusal path: terminal landed map refuses re-start + db check & backup"
rc=0
err_re=$(bp_in "$r1" map start demo-map 2>&1) || rc=$?
printf 're-start rc=%s error=%s\n' "$rc" "$(jq -r .error.code <<< "$err_re")"
test "$rc" -ne 0
bp_in "$r2" harness desk release --quest beta-q1 >/dev/null
bp_in "$r1" db check | jq -c '{ok, schema_version, integrity, foreign_keys}'
bp_in "$r1" db backup --to "$work/backups" --keep 2 | jq -c '{ok, integrity, bytes}'
echo "DEMO OK"
