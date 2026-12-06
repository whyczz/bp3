#!/usr/bin/env bash
set -euo pipefail

# Scratch sandbox demo for 2026-12-05-sqlite-quest-store.
# Uses an isolated temp repo, temp BP3_DB, and temp backup dir — never touches
# this repository's git state or ~/.local/share/bp3/bp3.sqlite.

REPO_ROOT="$(cd "$(dirname "$0")/../../../.." && pwd)"
BP3="$REPO_ROOT/bin/bp3"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/bp3-sqlite-demo.XXXXXX")"
trap 'rm -rf -- "$WORK"' EXIT

export BP3_DB="$WORK/state/bp3.sqlite"
export BP3_GLOBAL_HOME="$WORK/home"
export BP3_COMPLETIONS_DIR="$WORK/completions"
BACKUP_DIR="$WORK/backups"

step() {
  printf '\n==> %s\n' "$1"
}

assert_eq() {
  local label="$1" got="$2" want="$3"
  if [ "$got" != "$want" ]; then
    printf 'FAIL [%s]: got=%s want=%s\n' "$label" "$got" "$want" >&2
    exit 1
  fi
  printf '  ok: %s (%s)\n' "$label" "$got"
}

step "1. Setup isolated scratch git repo (BP3_DB=$BP3_DB)"
mkdir -p "$WORK/repo/docs/quests/2026-12-05-demo" "$WORK/repo/plans" "$BACKUP_DIR"
cp "$REPO_ROOT/plans/default.yaml" "$WORK/repo/plans/default.yaml"
cat > "$WORK/repo/backpack.json" <<'JSON'
{
  "version": 1,
  "repo": "demo",
  "lifecycle": "alpha",
  "lifecycle_note": "scratch demo",
  "grade": { "gate": "true", "roles": { "micro": { "correctness": "flash" } } }
}
JSON
cat > "$WORK/repo/docs/quests/2026-12-05-demo/quest.json" <<'JSON'
{
  "version": 1,
  "quest": "2026-12-05-demo",
  "status": "proposed",
  "date": "2026-12-05",
  "title": "SQLite store demo quest",
  "tldr": "Exercise bp3.sqlite quest/node lifecycle with zero hidden git refs.",
  "bump": "none",
  "chapters": {
    "nodes": [
      {
        "id": "node-demo-1-hello",
        "node": "demo.1",
        "title": "hello",
        "kind": "code",
        "lane": "micro",
        "depends_on": [],
        "intent": "Add hello.txt",
        "output": "hello.txt",
        "acceptance": { "objective": "hello.txt exists", "prove_by": ["test -f hello.txt"], "done_when": "hello.txt committed" }
      }
    ],
    "shape": { "summary": "Demo", "non_goals": [], "success_picture": ["Zero refs/heads/bp3/*"] },
    "scope": { "in_scope": ["hello.txt"], "out_of_scope": [], "blast_radius": "micro" },
    "contract": { "inputs": [], "outputs": ["hello.txt"], "error_codes": [] },
    "design": { "summary": "Demo", "architecture": "SQLite", "data_models": [], "alternatives": [], "failure_modes": [] },
    "decisions": [],
    "red_chair": { "findings": [], "open_questions": [] }
  }
}
JSON

cd "$WORK/repo"
git init -q -b master
git config user.email "demo@bp3.local"
git config user.name "bp3 demo"
git add backpack.json plans/default.yaml docs/quests/2026-12-05-demo/quest.json
git commit -q -m "init demo repo"

step "2. Happy path: bp3 db check + kv_config + VACUUM INTO bp3 db backup"
check_json="$("$BP3" db check)"
printf '%s\n' "$check_json" | jq '{ok, schema_version, integrity, foreign_keys, warnings}'
assert_eq "schema_version" "$(printf '%s' "$check_json" | jq -r '.schema_version')" "2"
assert_eq "integrity" "$(printf '%s' "$check_json" | jq -r '.integrity')" "ok"
assert_eq "foreign_keys" "$(printf '%s' "$check_json" | jq -r '.foreign_keys')" "ok"

"$BP3" db config set backup_dir "$BACKUP_DIR" | jq '{ok, key, value}'
backup_json="$("$BP3" db backup --keep 3)"
printf '%s\n' "$backup_json" | jq '{ok, integrity, bytes, pruned}'
assert_eq "backup integrity" "$(printf '%s' "$backup_json" | jq -r '.integrity')" "ok"

step "3. Refusal path: unknown kv_config key -> E_USAGE; cloud-sync DB path -> W_DB_IN_CLOUD_SYNC"
set +e
bad_cfg="$("$BP3" db config set bogus_key 123 2>&1)"
bad_rc=$?
set -e
printf '%s\n' "$bad_cfg" | jq '{ok, error: .error.code}'
assert_eq "unknown key exit" "$bad_rc" "2"
assert_eq "unknown key code" "$(printf '%s' "$bad_cfg" | jq -r '.error.code')" "E_USAGE"

cloud_check="$(BP3_DB="$WORK/CloudDocs/bp3.sqlite" "$BP3" db check)"
printf '%s\n' "$cloud_check" | jq '{ok, warnings}'
assert_eq "cloud sync warning" "$(printf '%s' "$cloud_check" | jq -r '.warnings | index("W_DB_IN_CLOUD_SYNC") != null')" "true"

step "4. Happy path: SQLite quest lifecycle (zero refs/heads/bp3/* + status-immutable quest.json)"
"$BP3" q c 2026-12-05-demo --file docs/quests/2026-12-05-demo/quest.json | jq '{ok, quest, nodes: (.nodes | length)}'
printf 'hello sqlite\n' > hello.txt
git add hello.txt
git commit -q -m "feat: add hello.txt"
sha="$(git rev-parse HEAD)"

"$BP3" q 2026-12-05-demo n node-demo-1-hello e handoff --commit "$sha" --reason "demo handoff" | jq '{ok, state, commit}'
"$BP3" q 2026-12-05-demo n node-demo-1-hello e grade --verdict ship --reason "demo ship" | jq '{ok, state, fin}'
rollup="$("$BP3" q r 2026-12-05-demo)"
printf '%s\n' "$rollup" | jq '{ok, quest, state, rollup, fin}'

bp3_refs="$(git for-each-ref refs/heads/bp3/)"
quest_diff="$(git diff -- docs/quests/2026-12-05-demo/quest.json)"
quest_status="$(jq -r '.status' docs/quests/2026-12-05-demo/quest.json)"
assert_eq "hidden refs/heads/bp3/* count" "$(printf '%s' "$bp3_refs" | wc -l | tr -d ' ')" "0"
assert_eq "quest.json git diff empty" "${#quest_diff}" "0"
assert_eq "quest.json stays proposed" "$quest_status" "proposed"
assert_eq "rollup fin" "$(printf '%s' "$rollup" | jq -r '.fin')" "goal_fin"

step "5. Abort path: bp3 q d cancels active quest in SQLite without dirtying git tree"
"$BP3" q c 2026-12-05-cancel-me --type default | jq '{ok, quest, state}'
cancel_json="$("$BP3" q d 2026-12-05-cancel-me --reason "demo abort")"
printf '%s\n' "$cancel_json" | jq '{ok, quest, state}'
assert_eq "canceled state" "$(printf '%s' "$cancel_json" | jq -r '.state')" "deleted"
assert_eq "git tree clean after cancel" "$(git status --short | wc -l | tr -d ' ')" "0"

step "6. Recovery check: bp3 db check confirms integrity after full lifecycle + refusals"
post_check="$("$BP3" db check)"
printf '%s\n' "$post_check" | jq '{ok, integrity, foreign_keys, counts}'
assert_eq "post-lifecycle integrity" "$(printf '%s' "$post_check" | jq -r '.integrity')" "ok"
assert_eq "quests recorded in SQLite" "$(printf '%s' "$post_check" | jq -r '.counts.quests')" "2"

printf '\nDEMO PASSED: bp3.sqlite schema v2, backups, checks, zero refs/heads/bp3/*, and status-immutable quest.json verified.\n'
