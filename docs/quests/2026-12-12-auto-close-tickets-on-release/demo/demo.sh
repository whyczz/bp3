#!/usr/bin/env bash
# Runnable demo for 2026-12-12-auto-close-tickets-on-release:
# Demonstrates dry-run preview and post-CAS auto-close of quest.json#closes_tickets
# in an isolated temp git repo + temp BP3_DB (zero side effects on real state).
set -euo pipefail

root=$(cd "$(dirname "$0")/../../../.." && pwd)
bin="$root/_build/default/src/quest/main.exe"
[ -x "$bin" ] || bin=$(command -v bp3)

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
repo="$work/demo-repo"
db="$work/bp3.sqlite"
desks="$work/desks"

mkdir -p "$repo/plans" "$repo/docs/quests/q-demo" "$desks"
cp "$root/plans/default.yaml" "$repo/plans/"
printf '{"version":1,"repo":"demo-repo","lifecycle":"alpha"}\n' > "$repo/backpack.json"
printf '0.0.0\n' > "$repo/VERSION"

git -C "$repo" init -q -b master
git -C "$repo" config user.email "demo@example.com"
git -C "$repo" config user.name "Demo User"
git -C "$repo" add -A && git -C "$repo" commit -qm "chore: init demo repo"

run_bp3() {
  (cd "$repo" && BP3_ROOT="$repo" BP3_DB="$db" BP3_DESKS_DIR="$desks" "$bin" "$@")
}

echo "== 1. Register temp repo and file 4 tickets (open, claimed, done, dismissed) =="
run_bp3 repo add "$repo" --name demo-repo >/dev/null
t_open=$(run_bp3 ticket add --to demo-repo --from demo-repo --kind feature --title "Wire auto-close" | jq -r .ticket.id)
t_claimed=$(run_bp3 ticket add --to demo-repo --from demo-repo --kind bug --title "Fix release preview" | jq -r .ticket.id)
run_bp3 ticket claim "$t_claimed" --by worker >/dev/null
t_done=$(run_bp3 ticket add --to demo-repo --from demo-repo --kind note --title "Already done" | jq -r .ticket.id)
run_bp3 ticket "done" "$t_done" --reason "earlier" >/dev/null
t_dism=$(run_bp3 ticket add --to demo-repo --from demo-repo --kind note --title "Dismissed" | jq -r .ticket.id)
run_bp3 ticket dismiss "$t_dism" --reason "wontfix" >/dev/null
echo "Tickets created: open=#$t_open, claimed=#$t_claimed, done=#$t_done, dismissed=#$t_dism (+ missing #99999)"

echo ""
echo "== 2. Frame & land quest declaring closes_tickets: [$t_open, $t_claimed, $t_done, $t_dism, 99999] =="
cat > "$repo/docs/quests/q-demo/quest.json" <<EOF
{
  "version": 1,
  "quest": "q-demo",
  "status": "proposed",
  "title": "Auto-Close Demo Quest",
  "tldr": "Demonstrates closes_tickets dry-run preview and post-CAS closure.",
  "bump": "minor",
  "closes_tickets": [$t_open, $t_claimed, $t_done, $t_dism, 99999],
  "chapters": {
    "nodes": [
      {
        "id": "n1",
        "title": "Demo change",
        "kind": "direct",
        "intent": "Add demo file",
        "output": "demo.txt",
        "acceptance": {"objective": "File exists", "prove_by": ["true"], "done_when": "Committed"}
      }
    ]
  }
}
EOF
git -C "$repo" add docs/quests/q-demo/ && git -C "$repo" commit -qm "docs: frame q-demo"
run_bp3 q c --file docs/quests/q-demo/quest.json >/dev/null
printf 'hello closes_tickets\n' > "$repo/demo.txt"
git -C "$repo" add demo.txt && git -C "$repo" commit -qm "feat: demo change"
sha=$(git -C "$repo" rev-parse HEAD)
run_bp3 q q-demo n n1 e handoff --commit "$sha" --reason "demo done" >/dev/null

echo ""
echo "== 3. Preview with bp3 release q-demo --dry-run --format table (read-only) =="
run_bp3 release q-demo --dry-run --no-gh --no-deploy --format table | grep -E '^(quest|tag|closed_tickets|skipped_tickets|dry_run)'
echo "Ticket #$t_open status after dry-run: $(run_bp3 ticket read "$t_open" | jq -r .ticket.status)"

echo ""
echo "== 4. Release with BP3_DECIDER=human bp3 release q-demo =="
BP3_DECIDER=human run_bp3 release q-demo --no-gh --no-deploy | jq '{ok, tag, closed_tickets, skipped_tickets}'

echo ""
echo "== 5. Verify closed tickets in bp3.sqlite =="
for tid in "$t_open" "$t_claimed"; do
  run_bp3 ticket read "$tid" | jq '{id: .ticket.id, status: .ticket.status, resolution_reason: .ticket.resolution_reason}'
done
echo "demo: ok"
