#!/usr/bin/env bash
# Sandboxed runnable demo for 2026-11-30-quest-scratchpad (Ticket #13).
# Exercises:
#   1. Per-quest add, keyed upsert across a linked worktree, compaction-reload md, clean git status
#   2. Refusal paths (bad slug E_USAGE, unknown key E_NOT_FOUND) and recovery resolve
#   3. 16 concurrent writers under Unix.lockf, Warden read-only scratchpad_gotchas, and byte-identical cold-grader brief
set -euo pipefail

repo=$(cd "$(dirname "$0")/../../../.." && pwd)
bin="${BP3_Q_BIN:-$repo/_build/default/src/quest/main.exe}"
if [ ! -x "$bin" ]; then
  echo "missing binary: $bin (run: dune build src/quest/main.exe)" >&2
  exit 1
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/bp3-demo-scratchpad.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

scratch="$work/repo"
wt="$work/wt"
mkdir -p "$scratch"
git -C "$scratch" init -q -b master
git -C "$scratch" config user.email demo@example.com
git -C "$scratch" config user.name demo
cat > "$scratch/backpack.toml" <<'EOF'
version = 1
repo = "demo"
EOF
mkdir -p "$scratch/plans" "$scratch/docs/quests/2026-11-30-qdemo/nodes/n1"
cp "$repo/plans/default.yaml" "$scratch/plans/default.yaml"
printf -- '---\nstatus: active\nhome_repo: demo\ndate: 2026-11-30\nbump: minor\n---\n# qdemo\n' > "$scratch/docs/quests/2026-11-30-qdemo/QUEST.md"
printf -- '---\nnode: n1\nkind: code\n---\n# n1\n\n## Acceptance\n- pass\n' > "$scratch/docs/quests/2026-11-30-qdemo/nodes/n1/NODE.md"
printf '# Grading\nRun tests.\n' > "$scratch/GRADING.md"
printf 'hello\n' > "$scratch/a.txt"
git -C "$scratch" add -A && git -C "$scratch" commit -qm "init"
git -C "$scratch" worktree add -q -b wt-branch "$wt"

bp() { (cd "$scratch" && BP3_ROOT="$scratch" "$bin" "$@"); }
bp_wt() { (cd "$wt" && BP3_ROOT="$wt" "$bin" "$@"); }
say() { printf '\n==> %s\n' "$1"; }

bp q c 2026-11-30-qdemo --type default >/dev/null
bp q 2026-11-30-qdemo c n1 --target "n1" >/dev/null
echo change >> "$scratch/a.txt" && git -C "$scratch" add a.txt && git -C "$scratch" commit -qm "n1 commit"
sha_n1=$(git -C "$scratch" rev-parse HEAD)
bp q 2026-11-30-qdemo n n1 e handoff --commit "$sha_n1" --reason "demo handoff" >/dev/null

say "Scenario 1: add, worktree upsert, compaction-reload markdown, clean git"
bp q 2026-11-30-qdemo scratchpad add --node n1 --kind gotcha --key mac-sym --refs src/quest/hooks.ml --body "use canon_path_deep (v1)" | jq -c '{ok, id: .entry.id, key: .entry.key, body: .entry.body}'
bp_wt q 2026-11-30-qdemo scratchpad add --node n1 --kind gotcha --key mac-sym --refs src/quest/hooks.ml --body "use canon_path_deep for /var -> /private/var (v2)" | jq -c '{ok, id: .entry.id, key: .entry.key, body: .entry.body}'
bp q 2026-11-30-qdemo scratchpad read --active --format md
dirty=$(git -C "$scratch" status --short)
[ -z "$dirty" ]
echo "git status --short: <clean>"

say "Scenario 2: refusals (path traversal E_USAGE, missing resolve key E_NOT_FOUND) + recovery"
rc=0
err_slug=$(bp q ../evil scratchpad add --body "nope" 2>&1) || rc=$?
echo "bad slug rc=$rc output=$err_slug"
[ "$rc" -eq 2 ] && jq -e '.error.code == "E_USAGE"' <<< "$err_slug" >/dev/null

rc=0
err_nf=$(bp q 2026-11-30-qdemo scratchpad resolve --key missing-key 2>&1) || rc=$?
echo "missing key rc=$rc output=$err_nf"
[ "$rc" -eq 2 ] && jq -e '.error.code == "E_NOT_FOUND"' <<< "$err_nf" >/dev/null

res_ok=$(bp q 2026-11-30-qdemo scratchpad resolve --key mac-sym --reason "fixed in hooks.ml")
echo "recovered resolve: $(echo "$res_ok" | jq -c '{ok, id: .entry.id, active: .entry.active, resolution: .entry.resolution}')"
jq -e '.ok == true and .entry.active == false' <<< "$res_ok" >/dev/null

say "Scenario 3: cold-grader brief isolation + 16 concurrent writers + Warden read-only scratchpad_gotchas"
bp q 2026-11-30-qdemo n n1 brief > "$work/brief.before.json"
bp q 2026-11-30-qdemo scratchpad add --node n1 --kind handoff --body "SECRET AUTHOR HINT DO NOT LEAK" >/dev/null
bp q 2026-11-30-qdemo n n1 brief > "$work/brief.after.json"
cmp -s "$work/brief.before.json" "$work/brief.after.json"
echo "cold-grader brief byte-identical before & after scratchpad write: OK"

bp q 2026-11-30-qdemo n n1 e grade --verdict ship --reason "demo ship" >/dev/null
base_cnt=$(bp warden 2026-11-30-qdemo --no-sessions | jq '.counts.total')
bp q 2026-11-30-qdemo scratchpad add --node n1 --kind gotcha --key mac-sym --body "reopened gotcha" >/dev/null
pids=()
for i in $(seq 1 16); do
  bp q 2026-11-30-qdemo scratchpad add --node n1 --kind fact --body "parallel-note-$i" >/dev/null &
  pids+=($!)
done
for pid in "${pids[@]}"; do wait "$pid"; done
cnt_facts=$(bp q 2026-11-30-qdemo scratchpad read --active --kind fact | jq '.count')
echo "16 parallel writers -> active fact count=$cnt_facts"
[ "$cnt_facts" -eq 16 ]

w_open=$(bp warden 2026-11-30-qdemo --no-sessions)
echo "warden open gotchas (baseline findings=$base_cnt): $(echo "$w_open" | jq -c '{counts_total: .counts.total, gotchas: [.scratchpad_gotchas[] | {key, body}]}')"
jq -e --argjson b "$base_cnt" '.counts.total == $b and (.scratchpad_gotchas | length) == 1' <<< "$w_open" >/dev/null
bp warden 2026-11-30-qdemo --no-sessions --format table

bp q 2026-11-30-qdemo scratchpad resolve --key mac-sym --reason "settled" >/dev/null
w_closed=$(bp warden 2026-11-30-qdemo --no-sessions)
echo "warden after resolve: $(echo "$w_closed" | jq -c '{counts_total: .counts.total, gotchas: .scratchpad_gotchas}')"
jq -e --argjson b "$base_cnt" '.counts.total == $b and (.scratchpad_gotchas | length) == 0' <<< "$w_closed" >/dev/null

printf '\nDEMO OK: all 3 quest-scratchpad scenarios passed.\n'
