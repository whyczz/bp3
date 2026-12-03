#!/usr/bin/env bash
# Runnable demo for 2026-12-02-retire-legacy-md-and-convert-to-json.
# Runs strictly inside a scratch mktemp -d sandbox; never touches bp3 repo state.
set -euo pipefail

repo="$(cd "$(dirname "$0")/../../../.." && pwd)"
bp3_bin="$repo/_build/default/src/quest/main.exe"
mig_bin="$repo/_build/default/src/quest/migrate_md_cli.exe"
if [ ! -x "$bp3_bin" ] || [ ! -x "$mig_bin" ]; then
  (cd "$repo" && dune build src/quest/main.exe src/quest/migrate_md_cli.exe >/dev/null)
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/bp3-retire-md-demo.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT

step() { printf '\n=== %s ===\n' "$1"; }

# ---------------------------------------------------------------------------
# 1. Happy path: lossless legacy .md -> .json migration + JSON-only bp3 flow
# ---------------------------------------------------------------------------
step "1. Seed legacy markdown repo in scratch sandbox"
s1="$work/legacy-repo"
mkdir -p "$s1/docs/quests/demo-q/nodes/node-1-demo" "$s1/docs/icebox" "$s1/plans" "$s1/scripts"
cp "$repo/plans/default.yaml" "$s1/plans/default.yaml"
printf '{"version":1,"repo":"demo-repo","lifecycle":"alpha"}\n' > "$s1/backpack.json"
cat > "$s1/docs/quests/demo-q/QUEST.md" <<'EOF'
---
status: active
date: 2026-12-02
bump: minor
---

# Demo Quest

TL;DR
Prove lossless markdown-to-JSON conversion and strictly JSON-only bp3 operation.
EOF
cat > "$s1/docs/quests/demo-q/nodes/node-1-demo/NODE.md" <<'EOF'
# 1.1 - demo-node

## Acceptance gates

- **objective:** JSON-only brief renders without NODE.md
- **prove by:** make check
- **done when:** brief prints JSON acceptance gates
EOF
printf '# Run Log\n\n- 2026-12-02: seeded demo\n' > "$s1/docs/quests/demo-q/LOG.md"
printf '# Feedback\n\nAll good.\n' > "$s1/docs/quests/demo-q/FEEDBACK.md"
cat > "$s1/docs/icebox/2026-11-01-idea.md" <<'EOF'
---
status: frozen
date: 2026-11-01
promoted: null
---

# Future Idea

Frozen context that must survive lossless migration.
EOF
cp "$repo/context.json" "$s1/context.json"
git -C "$s1" init -q -b master
git -C "$s1" config user.email demo@bp3
git -C "$s1" config user.name demo
git -C "$s1" add -A && git -C "$s1" commit -qm "chore: seed legacy md repo"
echo "Before migration: $(find "$s1/docs" -name '*.md' | wc -l | tr -d ' ') legacy .md files"

step "2. Convert losslessly via migrate-md-to-json --delete-md"
echo "$ migrate_md_cli.exe $s1 --delete-md"
"$mig_bin" "$s1" --delete-md | jq -c '{ok, counts: {quests_converted: .counts.quests_converted, logs_converted: .counts.logs_converted, feedbacks_converted: .counts.feedbacks_converted, icebox_entries_converted: .counts.icebox_entries_converted, files_written: .counts.files_written, files_deleted: .counts.files_deleted}}'
remaining="$(find "$s1/docs" -name '*.md' | wc -l | tr -d ' ')"
echo "After migration: $remaining legacy .md files remaining"
[ "$remaining" -eq 0 ] || { echo "FAIL: legacy .md files remain"; exit 1; }
jq -e '.chapters.shape.legacy_markdown != null and (.nodes | length) == 1 and .nodes[0].legacy_markdown != null' "$s1/docs/quests/demo-q/quest.json" >/dev/null
jq -e '.legacy_markdown != null' "$s1/docs/icebox/2026-11-01-idea.json" >/dev/null
echo "Verified: quest.json + icebox JSON preserve legacy_markdown losslessly."

step "3. Run strictly JSON-only bp3 init, handoff, brief, and statusline"
git -C "$s1" add -A && git -C "$s1" commit -qm "chore: migrate legacy md to json"
echo "$ bp3 q c demo-q --file docs/quests/demo-q/quest.json"
(cd "$s1" && BP3_ROOT="$s1" "$bp3_bin" q c demo-q --file docs/quests/demo-q/quest.json | jq -c '{ok, quest, nodes, lifecycle}')
echo "demo work" > "$s1/work.txt"
git -C "$s1" add work.txt && git -C "$s1" commit -qm "feat: demo work"
sha="$(git -C "$s1" rev-parse HEAD)"
(cd "$s1" && BP3_ROOT="$s1" "$bp3_bin" q demo-q n node-1-demo e handoff --commit "$sha" --reason "demo handoff" | jq -c '{ok, state, cycle}')
brief_line="$(cd "$s1" && BP3_ROOT="$s1" "$bp3_bin" q demo-q n node-1-demo brief | jq -r '.brief' | grep -E 'Acceptance gates \(quest\.json|Repo grading rules \(context\.json')"
printf '%s\n' "$brief_line"
printf '%s\n' "$brief_line" | grep -q 'Acceptance gates (quest.json at'
printf '%s\n' "$brief_line" | grep -q 'Repo grading rules (context.json#chapters.grading at'
st_out="$(printf '{"cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":15.0}}' "$s1" | NO_COLOR=1 BP3_ROOT="$s1" BP3_Q_BIN="$bp3_bin" "$repo/scripts/agy-statusline")"
echo "statusline: $st_out"
printf '%s' "$st_out" | grep -q 'bp3: demo-q'

# ---------------------------------------------------------------------------
# 2. Refusal paths & recovery
# ---------------------------------------------------------------------------
step "4. Refusal: removed --scaffold flag rejected with E_USAGE"
set +e
scaf_out="$(cd "$s1" && BP3_ROOT="$s1" "$bp3_bin" q c demo-q --file docs/quests/demo-q/quest.json --scaffold 2>&1)"
scaf_rc=$?
set -e
echo "rc=$scaf_rc output=$scaf_out"
[ "$scaf_rc" -eq 2 ] || { echo "FAIL: expected rc=2 for --scaffold"; exit 1; }
printf '%s' "$scaf_out" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null

step "5. Refusal + Recovery: check-constraints requires context.json (no CONSTRAINTS.md fallback)"
s2="$work/no-context"
mkdir -p "$s2/scripts"
cp "$repo/scripts/check-constraints" "$s2/scripts/check-constraints"
printf '# Legacy constraints\n' > "$s2/CONSTRAINTS.md"
git -C "$s2" init -q -b master
git -C "$s2" config user.email demo@bp3
git -C "$s2" config user.name demo
git -C "$s2" add -A && git -C "$s2" commit -qm "seed legacy CONSTRAINTS.md only"
set +e
cc_out="$(cd "$s2" && ./scripts/check-constraints 2>&1)"
cc_rc=$?
set -e
echo "Without context.json -> rc=$cc_rc: $cc_out"
[ "$cc_rc" -eq 2 ] || { echo "FAIL: expected rc=2 without context.json"; exit 1; }

echo "Recovery: install valid context.json and remove legacy CONSTRAINTS.md"
cp "$repo/context.json" "$s2/context.json"
rm -f "$s2/CONSTRAINTS.md"
git -C "$s2" add -A && git -C "$s2" commit -qm "migrate to context.json"
cc_ok="$(cd "$s2" && ./scripts/check-constraints)"
echo "With context.json -> rc=0: $cc_ok"
printf '%s' "$cc_ok" | grep -q 'check-constraints: ok'

printf '\nDEMO OK: happy path, refusals (--scaffold E_USAGE, missing context.json rc=2), and recovery verified.\n'
