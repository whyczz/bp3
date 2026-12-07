#!/usr/bin/env bash
# Fixture test for scripts/migrate-md-to-json (retire-legacy-md migrate.1):
# proves --dry-run makes zero writes, --include-root --delete-md losslessly
# converts legacy QUEST.md/NODE.md/LOG.md/FEEDBACK.md/ICEBOX.md/docs/icebox/*.md
# and CONSTRAINTS.md/GRADING.md/CONTEXT.md/docs/concepts.json -> valid JSON
# that passes jq and bp3 config, and second run is a byte-identical no-op.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
script="$root/scripts/migrate-md-to-json"
bp3="$root/bin/bp3"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export BP3_DB="${BP3_DB:-$tmp/bp3.sqlite}"

repo="$tmp/sample"
mkdir -p "$repo/docs/quests/2026-11-20-alpha/nodes/node-core-1"
mkdir -p "$repo/docs/quests/2026-11-25-hybrid/nodes/node-h-1"
mkdir -p "$repo/docs/icebox"

git -C "$repo" init -q
git -C "$repo" config user.email "test@example.com"
git -C "$repo" config user.name "Test"

cat > "$repo/backpack.json" <<'EOF'
{
  "version": 1,
  "repo": "sample",
  "lifecycle": "alpha",
  "execution": { "gate": "make check-full" }
}
EOF

cat > "$repo/CONSTRAINTS.md" <<'EOF'
# Constraints

OCaml and Bash only for sample repo.

| 2026-11-20 | owner | keep stack small | stack: OCaml + Bash |
EOF

cat > "$repo/GRADING.md" <<'EOF'
# Grading gate

Run tests:

```sh
make check-full
```

1. Zero flaky tests.
2. Clean git tree.
EOF

cat > "$repo/CONTEXT.md" <<'EOF'
# Context

Dated external notes.
EOF

cat > "$repo/docs/concepts.json" <<'EOF'
{
  "version": 1,
  "repo": "sample",
  "summary": "Sample repo domain glossary.",
  "terms": [
    { "name": "widget", "definition": "A sample domain entity." }
  ]
}
EOF

cat > "$repo/docs/quests/2026-11-20-alpha/QUEST.md" <<'EOF'
---
status: landed
date: 2026-11-20
bump: minor
---

# Alpha Quest

**TL;DR**
Ship alpha feature.

## Notes
Preserved verbatim prose.
EOF

cat > "$repo/docs/quests/2026-11-20-alpha/nodes/node-core-1/NODE.md" <<'EOF'
---
node: core.1
kind: code
lane: standard
---

# core.1 - alpha core

## TL;DR
Build alpha core.

## Acceptance gates
- make check passes
EOF

cat > "$repo/docs/quests/2026-11-20-alpha/LOG.md" <<'EOF'
# Log

## 2026-11-20
Implemented alpha core.
EOF

cat > "$repo/docs/quests/2026-11-20-alpha/FEEDBACK.md" <<'EOF'
---
date: 2026-11-21
---

# Feedback
Clean run.
EOF

cat > "$repo/docs/quests/2026-11-20-alpha/ICEBOX.md" <<'EOF'
---
status: promoted
date: 2026-11-19
---

# Alpha Idea
Frozen earlier.
EOF

cat > "$repo/docs/quests/2026-11-25-hybrid/quest.json" <<'EOF'
{
  "version": 1,
  "quest": "2026-11-25-hybrid",
  "title": "Hybrid JSON Title",
  "tldr": "Keep hand-authored JSON fields.",
  "bump": "patch",
  "chapters": {
    "nodes": [
      {
        "id": "node-h-1",
        "node": "h.1",
        "title": "Keep Node Title",
        "kind": "code",
        "lane": "standard",
        "depends_on": [],
        "intent": "Keep intent.",
        "output": "src/h.ml",
        "acceptance": {
          "objective": "Keep obj",
          "prove_by": ["make check"],
          "done_when": "Green"
        }
      }
    ]
  }
}
EOF

cat > "$repo/docs/quests/2026-11-25-hybrid/QUEST.md" <<'EOF'
---
status: proposed
date: 2026-11-25
---

# Hybrid MD Title
Legacy prose to keep.
EOF

cat > "$repo/docs/quests/2026-11-25-hybrid/nodes/node-h-1/NODE.md" <<'EOF'
# Node MD
Legacy node prose.
EOF

cat > "$repo/docs/icebox/README.md" <<'EOF'
# Icebox
Keep README.md untouched.
EOF

cat > "$repo/docs/icebox/2026-11-18-future.md" <<'EOF'
---
status: frozen
date: 2026-11-18
promoted: null
---

# Future Idea
Wait for v2.
EOF

# 1. --dry-run writes 0 files and deletes 0 files
dry_out=$("$script" "$repo" --include-root --delete-md --dry-run)
printf '%s\n' "$dry_out" | jq -e '.ok == true and .dry_run == true and .counts.quests_converted == 1 and .counts.quests_merged == 1 and .counts.icebox_entries_converted == 1 and .counts.root_context_converted == 1' >/dev/null
test ! -f "$repo/context.json"
test ! -f "$repo/docs/quests/2026-11-20-alpha/quest.json"
test -f "$repo/CONSTRAINTS.md"

# 2. Real run with --include-root --delete-md
run_out=$("$script" "$repo" --include-root --delete-md)
printf '%s\n' "$run_out" | jq -e '.ok == true and .counts.files_written > 0 and .counts.files_deleted > 0' >/dev/null

# Verify legacy .md files deleted, README.md kept
test ! -e "$repo/CONSTRAINTS.md"
test ! -e "$repo/GRADING.md"
test ! -e "$repo/CONTEXT.md"
test ! -e "$repo/docs/concepts.json"
test ! -e "$repo/docs/quests/2026-11-20-alpha/QUEST.md"
test ! -e "$repo/docs/quests/2026-11-20-alpha/nodes/node-core-1/NODE.md"
test ! -e "$repo/docs/quests/2026-11-20-alpha/LOG.md"
test ! -e "$repo/docs/quests/2026-11-20-alpha/FEEDBACK.md"
test ! -e "$repo/docs/quests/2026-11-20-alpha/ICEBOX.md"
test ! -e "$repo/docs/quests/2026-11-25-hybrid/QUEST.md"
test ! -e "$repo/docs/icebox/2026-11-18-future.md"
test -f "$repo/docs/icebox/README.md"

# Verify valid JSON & lossless prose preservation
jq empty \
  "$repo/context.json" \
  "$repo/docs/quests/2026-11-20-alpha/quest.json" \
  "$repo/docs/quests/2026-11-20-alpha/log.json" \
  "$repo/docs/quests/2026-11-20-alpha/feedback.json" \
  "$repo/docs/quests/2026-11-20-alpha/icebox.json" \
  "$repo/docs/quests/2026-11-25-hybrid/quest.json" \
  "$repo/docs/icebox/2026-11-18-future.json"

jq -e '.chapters.shape.legacy_markdown | contains("Preserved verbatim prose.")' "$repo/docs/quests/2026-11-20-alpha/quest.json" >/dev/null
jq -e '.title == "Hybrid JSON Title" and .status == "proposed" and (.chapters.shape.legacy_markdown | contains("Legacy prose to keep.")) and (.chapters.nodes[0].legacy_markdown | contains("Legacy node prose."))' "$repo/docs/quests/2026-11-25-hybrid/quest.json" >/dev/null
jq -e '.repo == "sample" and .chapters.terms.terms[0].name == "widget" and (.chapters.rules.legacy_markdown | contains("OCaml and Bash only")) and (.chapters.grading.legacy_markdown | contains("Zero flaky tests")) and (.chapters.claims.legacy_markdown | contains("Dated external notes"))' "$repo/context.json" >/dev/null

# Verify bp3 config validates the migrated context.json cleanly
(cd "$repo" && "$bp3" config | jq -e '.ok == true and .context.present == true and .context.repo == "sample" and .context.terms == 1') >/dev/null

# 3. Second run is a byte-identical no-op
run2_out=$("$script" "$repo" --include-root --delete-md)
printf '%s\n' "$run2_out" | jq -e '.ok == true and .counts.files_written == 0 and .counts.files_deleted == 0' >/dev/null

# 4. Two-step --include-root (write) followed by --include-root --delete-md (clean legacy root)
repo2="$tmp/two-step"
mkdir -p "$repo2"
cat > "$repo2/backpack.json" <<'EOF'
{ "version": 1, "repo": "twostep", "lifecycle": "alpha" }
EOF
cat > "$repo2/CONSTRAINTS.md" <<'EOF'
# Constraints
Two-step root migration fixture.
EOF
step1_out=$("$script" "$repo2" --include-root)
printf '%s\n' "$step1_out" | jq -e '.ok == true and .counts.root_context_converted == 1 and .counts.files_deleted == 0' >/dev/null
test -f "$repo2/context.json"
test -f "$repo2/CONSTRAINTS.md"
step2_out=$("$script" "$repo2" --include-root --delete-md)
printf '%s\n' "$step2_out" | jq -e '.ok == true and .counts.files_written == 0 and .counts.files_deleted == 1' >/dev/null
test ! -e "$repo2/CONSTRAINTS.md"

echo "migrate-md: PASS"
