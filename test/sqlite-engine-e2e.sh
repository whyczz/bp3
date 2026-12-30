#!/usr/bin/env bash
# shellcheck disable=SC2016 # Literal jq expressions using $vars.
# Multi-repo E2E dogfood suite for the full SQLite engine (schema v3):
#   - 2 isolated temp repos (fake-bp3, fake-app) sharing one temp BP3_DB
#   - Full 2-wave map FSM (start -> wave -> auto quest_started -> scratchpad ->
#     handoff/grade -> merged -> wave-pass -> human-gated manual unlock ->
#     cross-repo desk list --all -> release --map -> db check & VACUUM INTO backup)
#   - Proves map.json & quest.json stay strictly read-only ("proposed") until
#     bp3 release --map stamps "landed" once
#   - Proves zero refs/heads/bp3/*, zero .git/bp3/scratchpad, zero
#     .git/bp3/quest-sessions, zero .meta/*.json, 0-fork agy-statusline,
#     and real ~/.local/share/bp3/bp3.sqlite untouched.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
bin="$root/_build/default/src/quest/main.exe"
[ -x "$bin" ] || { echo "build first: dune build src/quest/main.exe" >&2; exit 1; }

# Capture real host DB mtime BEFORE isolating HOME so we can prove zero pollution.
real_host_db="${HOME}/.local/share/bp3/bp3.sqlite"
stat_mtime() {
  if [ -e "$1" ]; then
    stat -f "%m" "$1" 2>/dev/null || stat -c "%Y" "$1"
  else
    echo "ABSENT"
  fi
}
host_db_mtime_before=$(stat_mtime "$real_host_db")

# shellcheck source=/dev/null
source "$root/test/grade-evidence.sh"
work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-sqlite-e2e.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

export HOME="$work/home"
export BP3_DB="$work/bp3.sqlite"
export BP3_DESKS_DIR="$work/desks"
export BP3_Q_BIN="$bin"
export BP3_HARNESS="agy"
export BP3_MODEL="gemini-3-flash"
unset AGY_CONVERSATION_ID CLAUDE_SESSION_ID BP3_DECIDER BP3_BACKUP_DIR
mkdir -p "$HOME" "$BP3_DESKS_DIR"

checks=0
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
assert() { "$@" || fail "$*"; checks=$((checks + 1)); }

# ---------- Helper: scaffold a minimal git repo with bp3 ----------
init_repo() {
  local dir="$1" name="$2"
  mkdir -p "$dir/bin" "$dir/plans"
  cp "$root/bin/bp3" "$dir/bin/bp3"
  chmod +x "$dir/bin/bp3"
  cp "$root/plans/default.yaml" "$dir/plans/default.yaml"
  printf '{"version":1,"repo":"%s","lifecycle":"alpha","execution":{"gate":"true"}}\n' "$name" > "$dir/backpack.json"
  git -C "$dir" init -q -b master
  git -C "$dir" config user.email "e2e@bp3.local"
  git -C "$dir" config user.name "E2E Tester"
}

bp_in() {
  local dir="$1"; shift
  (cd "$dir" && BP3_ROOT="$dir" "$dir/bin/bp3" "$@")
}

desk_q() { bp_in "$PWD" q "$@"; }
assert_wave_grade() {
  local readback
  readback=$(bp_in "$1" q "$2" n "$3" r)
  assert jq -e --arg binding "$(jq -er .consumed <<< "$4")" '
    .state=="landed" and (.grades|length)==1 and .evidence[0].status=="verified" and
    .evidence[0].proof.binding.id==$binding and .evidence[0].proof.binding.gate_command=="true"
    and .evidence[0].proof.gate_passed' <<< "$readback" >/dev/null
}

# ---------- 1. Setup fake-bp3 (2-wave map) & fake-app (sibling repo) ----------
fake_bp3="$work/fake-bp3"
fake_app="$work/fake-app"
init_repo "$fake_bp3" "fake-bp3"
init_repo "$fake_app" "fake-app"

mkdir -p "$fake_bp3/docs/maps/demo-map" \
         "$fake_bp3/docs/quests/q1-auto" \
         "$fake_bp3/docs/quests/q2-manual"

cat > "$fake_bp3/docs/quests/q1-auto/quest.json" <<'EOF'
{
  "version": 1,
  "quest": "q1-auto",
  "status": "proposed",
  "title": "Wave 1 Auto Quest",
  "tldr": "First wave quest in E2E map.",
  "bump": "minor",
  "lifecycle": "alpha",
  "chapters": {
    "nodes": [
      {
        "id": "n1",
        "title": "wave1-work",
        "kind": "code",
        "intent": "Add wave 1 file",
        "output": "src/w1.txt",
        "acceptance": {
          "objective": "Create wave 1 file",
          "prove_by": ["true"],
          "done_when": "src/w1.txt exists"
        }
      }
    ]
  }
}
EOF

cat > "$fake_bp3/docs/quests/q2-manual/quest.json" <<'EOF'
{
  "version": 1,
  "quest": "q2-manual",
  "status": "proposed",
  "title": "Wave 2 Manual Quest",
  "tldr": "Manual-gated second wave quest in E2E map.",
  "bump": "patch",
  "lifecycle": "alpha",
  "chapters": {
    "nodes": [
      {
        "id": "n2",
        "title": "wave2-work",
        "kind": "code",
        "intent": "Add wave 2 file",
        "output": "src/w2.txt",
        "acceptance": {
          "objective": "Create wave 2 file",
          "prove_by": ["true"],
          "done_when": "src/w2.txt exists"
        }
      }
    ]
  }
}
EOF

cat > "$fake_bp3/docs/maps/demo-map/map.json" <<'EOF'
{
  "version": 1,
  "id": "demo-map",
  "title": "SQLite Engine E2E Map",
  "tldr": "2-wave map verifying full SQLite runtime and map FSM.",
  "context": "Automated multi-repo dogfood test.",
  "status": "proposed",
  "lifecycle": "alpha",
  "tracks": [
    {"id": "core", "title": "Core"}
  ],
  "quests": [
    {
      "slug": "q1-auto",
      "track": "core",
      "summary": "Wave 1 auto quest",
      "depends_on": [],
      "owns": ["src/w1.txt"]
    },
    {
      "slug": "q2-manual",
      "track": "core",
      "summary": "Wave 2 manual-gated quest",
      "depends_on": ["q1-auto"],
      "manual": true,
      "owns": ["src/w2.txt"]
    }
  ]
}
EOF

printf 'base\n' > "$fake_bp3/README.md"
git -C "$fake_bp3" add -A
git -C "$fake_bp3" commit -qm "init fake-bp3"
git -C "$fake_bp3" tag -a v0.1.0 -m "v0.1.0"

mkdir -p "$fake_app/docs/quests/app-q1"
cat > "$fake_app/docs/quests/app-q1/quest.json" <<'EOF'
{
  "version": 1,
  "quest": "app-q1",
  "status": "proposed",
  "title": "App Quest 1",
  "tldr": "Sibling repo quest for cross-repo desk list --all.",
  "bump": "patch",
  "lifecycle": "alpha",
  "chapters": {
    "nodes": [
      {
        "id": "a1",
        "title": "app-work",
        "kind": "code",
        "intent": "App task",
        "output": "app.txt",
        "acceptance": {
          "objective": "App task",
          "prove_by": ["true"],
          "done_when": "done"
        }
      }
    ]
  }
}
EOF
printf 'app\n' > "$fake_app/README.md"
git -C "$fake_app" add -A
git -C "$fake_app" commit -qm "init fake-app"

# ---------- 2. Register repos & start map in SQLite (map.json stays read-only) ----------
out_r1=$(bp_in "$fake_bp3" repo add "$fake_bp3")
assert jq -e '.ok == true and .repo.name == "fake-bp3"' <<< "$out_r1" >/dev/null
out_r2=$(bp_in "$fake_app" repo add "$fake_app")
assert jq -e '.ok == true and .repo.name == "fake-app"' <<< "$out_r2" >/dev/null

out_start=$(bp_in "$fake_bp3" map start demo-map)
assert jq -e '.ok == true and .map == "demo-map" and .status == "active" and .event == "start" and .wave == 1' <<< "$out_start" >/dev/null
# map.json MUST stay strictly untouched ("proposed")
assert test -z "$(git -C "$fake_bp3" diff docs/maps/demo-map/map.json)"
assert jq -e '.status == "proposed"' "$fake_bp3/docs/maps/demo-map/map.json" >/dev/null

# Zero-arg `bp3 map r` resolves sole active map from SQLite
out_mr=$(bp_in "$fake_bp3" map r)
assert jq -e '.ok == true and .map.id == "demo-map" and .map.status == "active"' <<< "$out_mr" >/dev/null

# Prepare isolated map integration desk
map_desk=$(bp_in "$fake_bp3" harness desk prepare --map demo-map | jq -r .path)
assert test -d "$map_desk"

# Wave 1 shows q1-auto launchable, q2-manual waiting in next_wave_preview
out_w1=$(bp_in "$fake_bp3" map wave demo-map)
assert jq -e '.ok == true and ([.launchable[].slug] == ["q1-auto"]) and (.next_wave_preview == ["q2-manual"])' <<< "$out_w1" >/dev/null

# ---------- 3. Wave 1: q1-auto init + desk + scratchpad + handoff/grade + merge + wave-pass ----------
out_q1c=$(bp_in "$fake_bp3" q c q1-auto --file docs/quests/q1-auto/quest.json --prepare-desk --base map/demo-map)
assert jq -e '.ok == true and .quest == "q1-auto" and (.ready == ["n1"])' <<< "$out_q1c" >/dev/null
q1_desk=$(jq -r '.desk' <<< "$out_q1c")
assert test -d "$q1_desk"
# quest.json stays read-only "proposed"
assert test -z "$(git -C "$fake_bp3" diff docs/quests/q1-auto/quest.json)"
assert jq -e '.status == "proposed"' "$fake_bp3/docs/quests/q1-auto/quest.json" >/dev/null
# Auto quest_started event recorded in SQLite map_events
qs_cnt=$(sqlite3 "$BP3_DB" "SELECT COUNT(*) FROM map_events WHERE map_slug='demo-map' AND edge='quest_started' AND quest='q1-auto';")
assert test "$qs_cnt" -eq 1

# Scratchpad add + resolve in SQLite (zero .git/bp3/scratchpad files)
out_sp1=$(bp_in "$q1_desk" q q1-auto scratchpad add --node n1 --kind gotcha --key wal-check --body "keep WAL clean")
assert jq -e '.ok == true and .entry.id == "sp-1" and .entry.active == true' <<< "$out_sp1" >/dev/null
out_sp2=$(bp_in "$q1_desk" q q1-auto scratchpad resolve --key wal-check --reason "verified")
assert jq -e '.ok == true and .entry.active == false' <<< "$out_sp2" >/dev/null
out_spr=$(bp_in "$fake_bp3" q q1-auto scratchpad read --active)
assert jq -e '.ok == true and .active_count == 0' <<< "$out_spr" >/dev/null
assert test ! -e "$fake_bp3/.git/bp3/scratchpad"

# Commit, handoff, grade ship on q1-auto
mkdir -p "$q1_desk/src"
printf 'wave1\n' > "$q1_desk/src/w1.txt"
git -C "$q1_desk" add src/w1.txt
git -C "$q1_desk" commit -qm "feat(q1): add wave 1 output"
q1_sha=$(git -C "$q1_desk" rev-parse HEAD)
out_h1=$(bp_in "$q1_desk" q q1-auto n n1 e handoff --commit "$q1_sha" --reason "ready")
assert jq -e '.ok == true and .state == "handed_off"' <<< "$out_h1" >/dev/null
out_g1=$(cd "$q1_desk" && fixture_grade desk_q q1-auto n n1 e grade --verdict ship --reason "ship w1")
assert jq -e '.ok == true and .fin == "node_fin" and .consumed and .released' <<< "$out_g1" >/dev/null

assert_wave_grade "$q1_desk" q1-auto n1 "$out_g1"

# Merge q1-auto onto map/demo-map, release quest desk, record merged + wave-pass
git -C "$map_desk" merge --no-ff -qm "merge q1-auto into map/demo-map" quest/q1-auto
q1_merge_sha=$(git -C "$map_desk" rev-parse HEAD)
out_rel_q1=$(bp_in "$fake_bp3" harness desk release --quest q1-auto)
assert jq -e '.ok == true and .released == true' <<< "$out_rel_q1" >/dev/null
# Restart after git merge, then again after recording: neither admits wave 2.
bp_in "$map_desk" map wave | jq -e '.members==["q1-auto"] and .unrecorded==["q1-auto"] and .manual_ready==[]' >/dev/null
out_m1=$(bp_in "$fake_bp3" map merged demo-map --quest q1-auto --commit "$q1_merge_sha" --reason "merged q1-auto")
assert jq -e '.ok == true and .event == "quest_merged"' <<< "$out_m1" >/dev/null
bp_in "$map_desk" map wave | jq -e '.ready_for_gate and .manual_ready==[] and .wave==1' >/dev/null
out_wp1=$(bp_in "$fake_bp3" map wave-pass demo-map --wave 1 --commit "$q1_merge_sha" --reason "wave 1 warden green")
assert jq -e '.ok == true and .event == "wave_pass" and .wave == 1' <<< "$out_wp1" >/dev/null

bp_in "$map_desk" map merged demo-map --quest q1-auto --commit "$q1_merge_sha" --reason retry | jq -e '.idempotent and .wave==1' >/dev/null
bp_in "$map_desk" map wave-pass demo-map --wave 1 --commit "$q1_merge_sha" --reason retry | jq -e '.idempotent and .next_wave==2' >/dev/null
bp_in "$map_desk" map r demo-map | jq -e '[.map_events[] | select(.edge=="quest_merged" or .edge=="wave_pass") | .edge]==["quest_merged","wave_pass"]' >/dev/null

# ---------- 4. Wave 2: human-gated manual unlock + cross-repo desk list --all + 0-fork statusline ----------
out_w2_locked=$(bp_in "$fake_bp3" map wave demo-map)
assert jq -e '.ok == true and (.launchable | length == 0) and ([.manual_ready[].slug] == ["q2-manual"])' <<< "$out_w2_locked" >/dev/null

# Unlock without BP3_DECIDER=human MUST fail E_HUMAN_REQUIRED (rc=1)
rc=0
err_unlock=$(bp_in "$fake_bp3" map unlock demo-map --quest q2-manual --reason "bot attempt" 2>&1) || rc=$?
assert test "$rc" -eq 1
assert jq -e '.ok == false and .error.code == "E_HUMAN_REQUIRED"' <<< "$err_unlock" >/dev/null

# Unlock with BP3_DECIDER=human succeeds and makes q2-manual launchable
out_unlock=$(BP3_DECIDER=human bp_in "$fake_bp3" map unlock demo-map --quest q2-manual --reason "owner go")
assert jq -e '.ok == true and .event == "quest_unlocked"' <<< "$out_unlock" >/dev/null
out_w2_open=$(bp_in "$fake_bp3" map wave demo-map)
assert jq -e '.ok == true and ([.launchable[].slug] == ["q2-manual"])' <<< "$out_w2_open" >/dev/null

# Open q2-manual desk in fake-bp3 AND app-q1 desk in fake-app simultaneously
out_q2c=$(bp_in "$fake_bp3" q c q2-manual --file docs/quests/q2-manual/quest.json --prepare-desk --base map/demo-map)
assert jq -e '.ok == true and .quest == "q2-manual"' <<< "$out_q2c" >/dev/null
q2_desk=$(jq -r '.desk' <<< "$out_q2c")
out_appc=$(bp_in "$fake_app" q c app-q1 --file docs/quests/app-q1/quest.json --prepare-desk)
assert jq -e '.ok == true and .quest == "app-q1"' <<< "$out_appc" >/dev/null

# Cross-repo `bp3 harness desk list --all` sees desks across BOTH repos with live git state
out_all=$(bp_in "$fake_bp3" harness desk list --all)
assert jq -e '.ok == true and .all == true
  and ([.worktrees[] | select(.repo == "fake-bp3" and .run_id == "map-demo-map" and .missing == false)] | length == 1)
  and ([.worktrees[] | select(.repo == "fake-bp3" and .run_id == "quest-q2-manual" and .missing == false)] | length == 1)
  and ([.worktrees[] | select(.repo == "fake-app" and .run_id == "quest-app-q1" and .missing == false)] | length == 1)' <<< "$out_all" >/dev/null

# Fire hook for q2-manual: quest_sessions goes to SQLite, session-to-statusline stays flat for 0-fork agy-statusline
hook_ev=$(printf '{"hookEventName":"PostToolUse","conversationId":"conv-e2e","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"bp3 q q2-manual r"}}}' "$fake_bp3")
printf '%s' "$hook_ev" | bp_in "$fake_bp3" q hooks >/dev/null
assert test ! -e "$fake_bp3/.git/bp3/quest-sessions"
assert test -f "$fake_bp3/.git/bp3/session-to-statusline/conv-e2e.json"
q2_sess_cnt=$(sqlite3 "$BP3_DB" "SELECT COUNT(*) FROM quest_sessions WHERE quest='q2-manual' AND session_id='conv-e2e';")
assert test "$q2_sess_cnt" -eq 1

# Verify scripts/agy-statusline renders cleanly from flat session file without touching SQLite
sl_payload=$(printf '{"cwd":"%s","context_window":{"context_window_size":1048576,"used_percentage":10.0}}' "$fake_bp3")
sl_out=$(BP3_DB="$work/statusline-must-not-touch.sqlite" AGY_CONVERSATION_ID="conv-e2e" BP3_STATUSLINE_WIDTH=0 "$root/scripts/agy-statusline" <<< "$sl_payload")
assert grep -qF "q2-manual" <<< "$sl_out"
assert test ! -e "$work/statusline-must-not-touch.sqlite"

# Complete q2-manual, merge into map/demo-map, release desk, record merged + wave-pass
mkdir -p "$q2_desk/src"
printf 'wave2\n' > "$q2_desk/src/w2.txt"
git -C "$q2_desk" add src/w2.txt
git -C "$q2_desk" commit -qm "feat(q2): add wave 2 output"
q2_sha=$(git -C "$q2_desk" rev-parse HEAD)
bp_in "$q2_desk" q q2-manual n n2 e handoff --commit "$q2_sha" --reason "ready" >/dev/null
out_g2=$(cd "$q2_desk" && fixture_grade desk_q q2-manual n n2 e grade --verdict ship --reason "ship w2")
assert jq -e '.ok and .fin=="node_fin" and .consumed and .released' <<< "$out_g2" >/dev/null
assert_wave_grade "$q2_desk" q2-manual n2 "$out_g2"
git -C "$map_desk" merge --no-ff -qm "merge q2-manual into map/demo-map" quest/q2-manual
q2_merge_sha=$(git -C "$map_desk" rev-parse HEAD)
bp_in "$fake_bp3" harness desk release --quest q2-manual >/dev/null
bp_in "$fake_bp3" map merged demo-map --quest q2-manual --commit "$q2_merge_sha" --reason "merged q2-manual" >/dev/null
bp_in "$fake_bp3" map wave-pass demo-map --wave 2 --commit "$q2_merge_sha" --reason "wave 2 warden green" >/dev/null

bp_in "$map_desk" map wave demo-map | jq -e '.members==[] and (.ready_for_gate|not) and .wave==3' >/dev/null
bp_in "$map_desk" release --map demo-map --dry-run --no-gh | jq -e '.ready_to_release and .dry_run' >/dev/null

# ---------- 5. Pre-release read-only blueprint invariant & full map promotion ----------
assert jq -e '.status == "proposed"' "$fake_bp3/docs/maps/demo-map/map.json" >/dev/null
assert jq -e '.status == "proposed"' "$fake_bp3/docs/quests/q1-auto/quest.json" >/dev/null
assert jq -e '.status == "proposed"' "$fake_bp3/docs/quests/q2-manual/quest.json" >/dev/null
assert jq -e '.status == "proposed"' "$map_desk/docs/maps/demo-map/map.json" >/dev/null

out_rel=$(BP3_DECIDER=human bp_in "$fake_bp3" release --map demo-map --no-gh)
assert jq -e '.ok == true and .map == "demo-map" and .map_status == "landed" and ((.promoted_quests | sort) == ["q1-auto","q2-manual"]) and .branch_deleted == true' <<< "$out_rel" >/dev/null

# Post-release: map.json and both quest.json files are stamped "landed" once on master
assert jq -e '.status == "landed"' "$fake_bp3/docs/maps/demo-map/map.json" >/dev/null
assert jq -e '.status == "landed"' "$fake_bp3/docs/quests/q1-auto/quest.json" >/dev/null
assert jq -e '.status == "landed"' "$fake_bp3/docs/quests/q2-manual/quest.json" >/dev/null
assert test -f "$fake_bp3/src/w1.txt"
assert test -f "$fake_bp3/src/w2.txt"

# Terminal landed map refuses re-start (E_ILLEGAL_EDGE)
rc=0
err_re=$(bp_in "$fake_bp3" map start demo-map 2>&1) || rc=$?
assert test "$rc" -ne 0
assert jq -e '.ok == false and .error.code == "E_ILLEGAL_EDGE"' <<< "$err_re" >/dev/null

# Terminal canceled map: start -> cancel keeps map.json "proposed" & refuses re-start (E_ILLEGAL_EDGE)
mkdir -p "$fake_bp3/docs/maps/cancel-map"
printf '{"version":1,"id":"cancel-map","title":"Cancel Demo","tldr":"t","context":"c","status":"proposed","lifecycle":"alpha","tracks":[{"id":"c","title":"C"}],"quests":[]}\n' \
  > "$fake_bp3/docs/maps/cancel-map/map.json"
out_cs=$(bp_in "$fake_bp3" map start cancel-map)
assert jq -e '.ok == true and .map == "cancel-map" and .status == "active" and .event == "start"' <<< "$out_cs" >/dev/null
out_cc=$(bp_in "$fake_bp3" map cancel cancel-map --reason "aborted in e2e")
assert jq -e '.ok == true and .map == "cancel-map" and .status == "canceled" and .event == "cancel"' <<< "$out_cc" >/dev/null
assert jq -e '.status == "proposed"' "$fake_bp3/docs/maps/cancel-map/map.json" >/dev/null
rc=0
err_cre=$(bp_in "$fake_bp3" map start cancel-map 2>&1) || rc=$?
assert test "$rc" -ne 0
assert jq -e '.ok == false and .error.code == "E_ILLEGAL_EDGE"' <<< "$err_cre" >/dev/null

# ---------- 6. Zero hidden refs, zero legacy files, clean db check & VACUUM INTO backup ----------
bp_in "$fake_app" harness desk release --quest app-q1 >/dev/null

assert test -z "$(git -C "$fake_bp3" for-each-ref refs/heads/bp3/)"
assert test -z "$(git -C "$fake_app" for-each-ref refs/heads/bp3/)"
assert test ! -e "$fake_bp3/.git/bp3/scratchpad"
assert test ! -e "$fake_bp3/.git/bp3/quest-sessions"
assert test ! -e "$fake_app/.git/bp3/scratchpad"
assert test ! -e "$fake_app/.git/bp3/quest-sessions"
meta_hits=$(find "$BP3_DESKS_DIR" -name '.meta' 2>/dev/null || true)
assert test -z "$meta_hits"

out_chk=$(bp_in "$fake_bp3" db check)
assert jq -e '.ok == true and .schema_version == 7 and .integrity == "ok" and .foreign_keys == "ok"' <<< "$out_chk" >/dev/null

backup_dir="$work/backups"
out_bk=$(bp_in "$fake_bp3" db backup --to "$backup_dir" --keep 2)
assert jq -e '.ok == true and .integrity == "ok" and .bytes > 0' <<< "$out_bk" >/dev/null
snap=$(jq -r '.snapshot' <<< "$out_bk")
assert test -f "$snap"
assert test ! -e "$backup_dir/bp3-latest.sqlite-wal"
assert test ! -e "$backup_dir/bp3-latest.sqlite-shm"

out_snap_chk=$(BP3_DB="$snap" bp_in "$fake_bp3" db check)
assert jq -e '.ok == true and .schema_version == 7 and .integrity == "ok" and .foreign_keys == "ok"' <<< "$out_snap_chk" >/dev/null
snap_repos=$(sqlite3 "$snap" "SELECT COUNT(*) FROM repos;")
snap_maps=$(sqlite3 "$snap" "SELECT COUNT(*) FROM maps WHERE slug='demo-map' AND status='landed';")
snap_events=$(sqlite3 "$snap" "SELECT COUNT(*) FROM map_events WHERE map_slug='demo-map';")
snap_sp=$(sqlite3 "$snap" "SELECT COUNT(*) FROM scratchpad_entries WHERE quest='q1-auto';")
assert test "$snap_repos" -eq 2
assert test "$snap_maps" -eq 1
assert test "$snap_events" -ge 7
assert test "$snap_sp" -eq 2

# Real host ~/.local/share/bp3/bp3.sqlite MUST be completely untouched
host_db_mtime_after=$(stat_mtime "$real_host_db")
assert test "$host_db_mtime_before" = "$host_db_mtime_after"

printf 'sqlite-engine-e2e tests: ok (%s assertions)\n' "$checks"
