#!/usr/bin/env bash
# Runnable sandbox demo for quest 2026-12-18-owner-approvals-and-release-ack
# Exercises Tickets #121 (compact bp3 q approve + CAS), #122 (dry-run worktree_blockers
# + preview_digest + chat-LGTM acked release + replay guard), and #131 (paste-safe
# fenced Bash blocks in skills) in an isolated temp repo, HOME, and SQLite v6 DB.
set -euo pipefail

repo_root=$(cd "$(dirname "$0")/../../../.." && pwd)
bp3_bin="${BP3_Q_BIN:-$repo_root/_build/default/src/quest/main.exe}"
if [ ! -x "$bp3_bin" ]; then
  bp3_bin="$repo_root/bin/bp3"
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-demo-owner-approvals.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

export HOME="$work/home"
export BP3_DB="$work/bp3.sqlite"

step() { printf '\n=== %s ===\n' "$1"; }
check() {
  local desc="$1"; shift
  if ! "$@" >/dev/null; then
    printf 'FAIL: %s\n' "$desc" >&2
    exit 1
  fi
  printf 'OK: %s\n' "$desc"
}

# Create a scratch git repo with backpack.json, context.json, and plans/
demo_repo="$work/repo"
mkdir -p "$demo_repo/plans" "$demo_repo/docs/quests/2026-12-18-demo-q"
cp "$repo_root/plans/default.yaml" "$demo_repo/plans/default.yaml"
cat > "$demo_repo/backpack.json" <<'JSON'
{
  "version": 1,
  "repo": "demo-approvals",
  "lifecycle": "alpha",
  "lifecycle_note": "isolated demo",
  "execution": { "gate": "true" }
}
JSON
cat > "$demo_repo/docs/quests/2026-12-18-demo-q/quest.json" <<'JSON'
{
  "version": 1,
  "id": "2026-12-18-demo-q",
  "title": "Demo Quest",
  "tldr": "Demonstrate compact approvals and chat-LGTM releases.",
  "date": "2026-12-18",
  "status": "proposed",
  "goal_type": "default",
  "bump": "minor",
  "lifecycle": "alpha",
  "chapters": {
    "nodes": [
      {
        "id": "node-human-1-wire-token",
        "node": "human.1",
        "title": "wire-token",
        "tldr": "Owner pastes external webhook token on host.",
        "kind": "human-actor",
        "depends_on": []
      }
    ]
  }
}
JSON

git -C "$demo_repo" init -q -b master
git -C "$demo_repo" config user.email demo@example.com
git -C "$demo_repo" config user.name Demo
git -C "$demo_repo" add .
git -C "$demo_repo" commit -q -m "chore: init demo repo"
git -C "$demo_repo" tag -a v0.1.0 -m "v0.1.0"

cd "$demo_repo"

step "1. Ticket #121 — Compact bp3 q approve --show, refusals, and CAS approval"
"$bp3_bin" q c 2026-12-18-demo-q --type default >/dev/null
"$bp3_bin" q 2026-12-18-demo-q c node-human-1-wire-token --kind human-actor >/dev/null
git checkout -q -b quest/2026-12-18-demo-q
echo "feature" > feature.txt
git add feature.txt
git commit -q -m "feat: add demo feature"

show_json=$("$bp3_bin" q approve --show)
printf '%s\n' "$show_json"
seq=$(printf '%s' "$show_json" | jq -r '.seq')
sha=$(printf '%s' "$show_json" | jq -r '.head_commit')
short_sha="${sha:0:7}"
check "sole pending human-actor resolved by --show" \
  jq -e '.ok == true and .node == "node-human-1-wire-token" and .kind == "human-actor"' <<< "$show_json"

# Refusal 1: yolo/agent cannot approve human-actor
rc=0
out=$(BP3_DECIDER=human-approved-llm-yolo "$bp3_bin" q approve --expect-seq "$seq" --commit "$short_sha" --reason "yolo" 2>&1) || rc=$?
check "human-actor refuses yolo (E_HUMAN_REQUIRED)" test "$rc" -eq 1
check "error code E_HUMAN_REQUIRED" jq -e '.error.code == "E_HUMAN_REQUIRED"' <<< "$out"

# Refusal 2: stale --expect-seq fails E_STALE_WORLD
rc=0
out=$(BP3_DECIDER=human "$bp3_bin" q approve --expect-seq $((seq + 99)) --commit "$short_sha" --reason "stale" 2>&1) || rc=$?
check "stale seq refused (E_STALE_WORLD)" test "$rc" -eq 1
check "error code E_STALE_WORLD" jq -e '.error.code == "E_STALE_WORLD"' <<< "$out"

# Happy path: compact human approve with short SHA + exact seq
app_json=$(BP3_DECIDER=human "$bp3_bin" q approve --expect-seq "$seq" --commit "$short_sha" --reason "configured host token")
printf '%s\n' "$app_json"
check "compact human approve lands node" jq -e '.ok == true and .state == "landed"' <<< "$app_json"

step "2. Ticket #122 — Dry-run worktree_blockers, preview_digest, chat-LGTM release, and replay guard"
echo "dirty" > dirty.tmp
dirty_dry=$("$bp3_bin" release 2026-12-18-demo-q --dry-run --no-gh --no-deploy)
printf '%s\n' "$dirty_dry"
check "dirty tree surfaces ready_to_release=false + worktree_blockers" \
  jq -e '.ok == true and .ready_to_release == false and (.worktree_blockers | length) >= 1' <<< "$dirty_dry"
rm -f dirty.tmp

clean_dry=$("$bp3_bin" release 2026-12-18-demo-q --dry-run --no-gh --no-deploy)
digest=$(printf '%s' "$clean_dry" | jq -r '.preview_digest')
tag=$(printf '%s' "$clean_dry" | jq -r '.tag')
printf 'clean dry-run: ready_to_release=%s tag=%s preview_digest=%s\n' \
  "$(printf '%s' "$clean_dry" | jq -r '.ready_to_release')" "$tag" "$digest"
check "clean dry-run returns ready_to_release=true and 32-char preview_digest" \
  jq -e '.ok == true and .ready_to_release == true and (.preview_digest | length) == 32' <<< "$clean_dry"

# Build a scratch Pi transcript under the repo's session dir with
# (a) generic earlier LGTM and (b) release preview + owner LGTM
real_repo=$(pwd -P)
pi_sess_dir="$HOME/.pi/agent/sessions/-${real_repo//\//-}--"
mkdir -p "$pi_sess_dir"
now_ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
sid="demo-sess-001"
cat > "$pi_sess_dir/2026-12-18_${sid}.jsonl" <<JSONL
{"type":"message","timestamp":"${now_ts}","message":{"role":"assistant","content":[{"type":"text","text":"How does the slice shape look?"}]}}
{"type":"message","timestamp":"${now_ts}","message":{"role":"user","content":[{"type":"text","text":"lgtm"}]}}
{"type":"message","timestamp":"${now_ts}","message":{"role":"assistant","content":[{"type":"text","text":"Release preview for 2026-12-18-demo-q (${tag}), preview_digest=${digest}. Ready to release?"}]}}
{"type":"message","timestamp":"${now_ts}","message":{"role":"user","content":[{"type":"text","text":"LGTM, ship it"}]}}
JSONL

# Refusal 1: --ack-session latest rejected
rc=0
out=$("$bp3_bin" release 2026-12-18-demo-q --no-gh --no-deploy --ack-session latest --ack-step 4 --preview-digest "$digest" 2>&1) || rc=$?
check "--ack-session latest rejected (E_USAGE)" jq -e '.error.code == "E_USAGE"' <<< "$out"

# Refusal 2: generic earlier LGTM (step 2, no release preview) rejected
rc=0
out=$("$bp3_bin" release 2026-12-18-demo-q --no-gh --no-deploy --ack-session "$sid" --ack-step 2 --preview-digest "$digest" 2>&1) || rc=$?
check "generic earlier LGTM rejected (E_ACK_INVALID)" jq -e '.error.code == "E_ACK_INVALID"' <<< "$out"

# Happy path: agent executes verified chat-LGTM release WITHOUT BP3_DECIDER=human
rel_json=$("$bp3_bin" release 2026-12-18-demo-q --no-gh --no-deploy --ack-session "$sid" --ack-step 4 --preview-digest "$digest")
printf '%s\n' "$rel_json"
check "chat-LGTM release promotes with separate approver=human and executor!=human" \
  jq -e '.ok == true and .approver == "human" and .executor.decider != "human" and .ack.turn_step == 4' <<< "$rel_json"

# Refusal 3: replaying consumed ack fails E_ACK_REPLAY
rc=0
out=$("$bp3_bin" release 2026-12-18-demo-q --no-gh --no-deploy --ack-session "$sid" --ack-step 4 --preview-digest "$digest" 2>&1) || rc=$?
check "duplicate release ack rejected (E_ACK_REPLAY)" jq -e '.error.code == "E_ACK_REPLAY"' <<< "$out"

step "3. Ticket #131 — Paste-safe fenced Bash blocks verified in skills"
for sk in induct-quest induct-map induct-human-in-loop warden using-bp3; do
  check "skills/$sk/SKILL.md carries paste-safe fenced bash block" \
    grep -q '^```bash$' "$repo_root/skills/$sk/SKILL.md"
done

printf '\ndemo: all checks passed!\n'
