#!/usr/bin/env bash
# Runnable scratch-repo demo for 2026-12-29-tail-node-two-tier-gate (Ticket #176).
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../../../.." && pwd)
BIN="$ROOT/_build/default/src/quest/main.exe"
[ -x "$BIN" ] || { echo "Build bp3 first: dune build src/quest/main.exe" >&2; exit 1; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

export BP3_DB="$WORK/bp3.sqlite"
export BP3_DESKS_DIR="$WORK/desks"
export HOME="$WORK/home"
mkdir -p "$HOME" "$WORK/repo/plans" "$WORK/repo/scripts" "$WORK/repo/docs/quests/demo-two-tier" "$WORK/repo/docs/quests/demo-pinned"
cp "$ROOT/plans/default.yaml" "$WORK/repo/plans/"
cp "$ROOT/context.json" "$WORK/repo/context.json"
printf '#!/bin/sh\necho receipt\n' > "$WORK/repo/scripts/receipt"
printf '#!/bin/sh\necho red-first\n' > "$WORK/repo/scripts/red-first"
chmod +x "$WORK/repo/scripts/receipt" "$WORK/repo/scripts/red-first"

cat > "$WORK/repo/backpack.json" <<'JSON'
{
  "version": 1,
  "repo": "bp3",
  "lifecycle": "alpha",
  "execution": {
    "gate": "make check-full",
    "fast_gate": "make check"
  }
}
JSON

cat > "$WORK/repo/docs/quests/demo-two-tier/quest.json" <<'JSON'
{
  "version": 1,
  "quest": "demo-two-tier",
  "status": "proposed",
  "date": "2026-12-30",
  "title": "Demo two-tier execution gate",
  "tldr": "Intermediate code node uses fast_gate; tail code node before human-actor uses full gate.",
  "bump": "minor",
  "lifecycle": "alpha",
  "chapters": {
    "nodes": [
      {
        "id": "node-core-1-parser",
        "node": "core.1",
        "title": "Parser",
        "tldr": "Parse optional fast_gate field in manifest.",
        "kind": "code",
        "depends_on": [],
        "intent": "Add fast_gate decoding",
        "output": "src/a.ml",
        "acceptance": {
          "objective": "Decode fast_gate",
          "prove_by": { "cmds": [], "checks": ["Unit tests pass"] },
          "done_when": "green"
        }
      },
      {
        "id": "node-core-2-tail",
        "node": "core.2",
        "title": "Tail wiring",
        "tldr": "Wire fast_gate into final release surface.",
        "kind": "code",
        "depends_on": ["node-core-1-parser"],
        "intent": "Finish feature",
        "output": "src/b.ml",
        "acceptance": {
          "objective": "Verify full suite",
          "prove_by": { "cmds": ["make check-full"], "checks": ["All suites pass"] },
          "done_when": "green"
        }
      },
      {
        "id": "node-owner-1-ack",
        "node": "owner.1",
        "title": "Owner ack",
        "tldr": "Owner verifies rollout.",
        "kind": "human-actor",
        "depends_on": ["node-core-2-tail"],
        "intent": "Owner confirms",
        "output": "ledger approval",
        "acceptance": {
          "objective": "Approved",
          "prove_by": { "checks": ["Owner signs off"] },
          "done_when": "approved"
        }
      }
    ]
  }
}
JSON

cat > "$WORK/repo/docs/quests/demo-pinned/quest.json" <<'JSON'
{
  "version": 1,
  "quest": "demo-pinned",
  "status": "proposed",
  "date": "2026-12-30",
  "title": "Demo intermediate full-gate pin",
  "tldr": "Intermediate code node accidentally pins make check-full in prove_by.cmds.",
  "bump": "minor",
  "lifecycle": "alpha",
  "chapters": {
    "nodes": [
      {
        "id": "node-mid-1-pinned",
        "node": "mid.1",
        "title": "Pinned intermediate",
        "tldr": "Accidentally pins full gate in prove_by.cmds.",
        "kind": "code",
        "depends_on": [],
        "intent": "Intermediate work",
        "output": "src/a.ml",
        "acceptance": {
          "objective": "Verify intermediate",
          "prove_by": { "cmds": ["make check-full"], "checks": ["ok"] },
          "done_when": "green"
        }
      },
      {
        "id": "node-tail-1-final",
        "node": "tail.1",
        "title": "Tail node",
        "tldr": "Runs full gate at DAG tail.",
        "kind": "code",
        "depends_on": ["node-mid-1-pinned"],
        "intent": "Final work",
        "output": "src/b.ml",
        "acceptance": {
          "objective": "Verify tail",
          "prove_by": { "cmds": ["make check-full"], "checks": ["ok"] },
          "done_when": "green"
        }
      }
    ]
  }
}
JSON

cd "$WORK/repo"
git init -q -b master
git config user.email demo@example.com
git config user.name Demo
git add .
git commit -qm "demo base"

echo "=== 1. bp3 config --format json (execution.gate + execution.fast_gate) ==="
"$BIN" -C "$WORK/repo" config --format json | jq '{gate: .repo_config.execution.gate, fast_gate: .repo_config.execution.fast_gate}'

"$BIN" -C "$WORK/repo" q c --file docs/quests/demo-two-tier/quest.json >/dev/null
echo "work" > work.txt && git add work.txt && git commit -qm "work"
"$BIN" -C "$WORK/repo" q demo-two-tier n node-core-1-parser e handoff --commit HEAD --reason "demo mid" >/dev/null

echo ""
echo "=== 2. Intermediate code node brief (uses fast_gate: make check, omits ./scripts/receipt) ==="
"$BIN" -C "$WORK/repo" q demo-two-tier n node-core-1-parser brief | jq -r .brief | grep -E "Repo gate|- Command:|scripts/receipt"

BP3_DECIDER=human "$BIN" -C "$WORK/repo" q demo-two-tier d node-core-1-parser --reason "demo advance to tail" >/dev/null
echo "tail" > tail.txt && git add tail.txt && git commit -qm "tail"
"$BIN" -C "$WORK/repo" q demo-two-tier n node-core-2-tail e handoff --commit HEAD --reason "demo tail" >/dev/null

echo ""
echo "=== 3. Tail code node brief (followed by human-actor; uses full gate: ./scripts/receipt / make check-full) ==="
"$BIN" -C "$WORK/repo" q demo-two-tier n node-core-2-tail brief | jq -r .brief | grep -E "Repo gate|- Command:"

echo ""
echo "=== 4. bp3 q check flags Major chapter.intermediate_pins_full_gate ==="
("$BIN" -C "$WORK/repo" q check demo-pinned --format json || true) | jq '[.findings[] | select(.rule_id=="chapter.intermediate_pins_full_gate") | {rule_id, severity, evidence, message}]'
