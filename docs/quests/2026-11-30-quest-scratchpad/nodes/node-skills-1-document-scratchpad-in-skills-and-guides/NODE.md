---
node: skills.1
title: document-scratchpad-in-skills-and-guides
kind: code
lane: micro
status: proposed
---

# `skills.1 - document-scratchpad-in-skills-and-guides`

**TL;DR**
Document `bp3 scratchpad add|resolve|read`, post-compaction reload usage, the hard cold-grader brief isolation rail, and Warden `scratchpad_gotchas` surfacing in `skills/induct/SKILL.md`, `skills/induct-yolo/SKILL.md`, `skills/warden/SKILL.md`, `skills/using-bp3/SKILL.md`, `AGENTS.md`, `CLAUDE.md`, and `test/skills.sh`.

## Acceptance gates (design trace)

```text
1. Author skills (induct, induct-yolo) & operator guide (using-bp3):
   - Document `bp3 scratchpad add <quest> ...` for persisting live invariants/gotchas/handoffs
     and `bp3 scratchpad read <quest> --active --format md` right after compaction or worker handoff.
   - Explicitly state the isolation rail: scratchpad lives in `.git/bp3/scratchpad/<quest>.jsonl`
     (never committed) and NEVER enters cold-grader briefs (`bp3 q <q> n <n> brief`).

2. Warden skill (skills/warden/SKILL.md):
   - Document checking `scratchpad_gotchas` from `bp3 warden <quest>` alongside `findings`
     and `human-log` so recurring author gotchas feed the `<= 3` harness proposals.

3. Guides & tests:
   - AGENTS.md and CLAUDE.md stay byte-identical and list `bp3 scratchpad add|resolve|read [...]`
     in `## Commands` and `src/quest/scratchpad.ml` / `.git/bp3/scratchpad/` notes concisely.
   - test/skills.sh asserts all scratchpad docs and isolation statements exist; make check-full passes.
```

Runnable goal block:
- **objective:** Skills (`induct`, `induct-yolo`, `warden`, `using-bp3`), `AGENTS.md`, and `CLAUDE.md` accurately document `bp3 scratchpad` commands, compaction reload, cold-grader isolation, and Warden `scratchpad_gotchas`, verified by `test/skills.sh` and `make check-full`.
- **prove by:** `bash test/skills.sh` (asserting scratchpad CLI commands, compaction reload, cold-grader isolation rail, and `AGENTS.md`/`CLAUDE.md` sync); `make check-full`.
- **done when:** All updated skill files and guides pass `test/skills.sh` and `make check-full` passes 100% with zero regressions.

## Diagram

```text
skills/induct/SKILL.md      --+
skills/induct-yolo/SKILL.md --+--> compaction reload + add/resolve/read + brief isolation rail
skills/using-bp3/SKILL.md   --+
skills/warden/SKILL.md      -----> inspect scratchpad_gotchas for <= 3 proposals
AGENTS.md + CLAUDE.md       -----> Commands row (byte-identical)
test/skills.sh              -----> deterministic assertions
```

## Pseudocode

```python
DOCS_TO_UPDATE = {
    "skills/induct/SKILL.md": ["bp3 scratchpad add", "bp3 scratchpad read", "never enters cold-grader briefs"],
    "skills/induct-yolo/SKILL.md": ["bp3 scratchpad read", "--active --format md"],
    "skills/warden/SKILL.md": ["scratchpad_gotchas"],
    "skills/using-bp3/SKILL.md": ["bp3 scratchpad add|resolve|read"],
    "AGENTS.md": ["bp3 scratchpad add|resolve|read"],
    "CLAUDE.md": ["bp3 scratchpad add|resolve|read"],  # byte-identical to AGENTS.md
}
```

## Spec table

| Field | Value |
|---|---|
| Intent | Sync skills, repo guides, and `test/skills.sh` with the shipped `bp3 scratchpad` command and Warden `scratchpad_gotchas` output. |
| Kind | `code` |
| Lane | `micro` |
| Output | Updated `skills/induct/SKILL.md`, `skills/induct-yolo/SKILL.md`, `skills/warden/SKILL.md`, `skills/using-bp3/SKILL.md`, `AGENTS.md`, `CLAUDE.md`, and `test/skills.sh`. |
| Depends on | `cli.1 - scratchpad-cli-completions-and-isolation`, `warden.1 - surface-scratchpad-gotchas-in-warden` |

## Context & edge cases

- **Keep prose tight (anti-bloat):** Add 1–3 crisp lines per file matching existing bullet/table style; do not duplicate full flag tables across every skill (point to `bp3 scratchpad --help`).
- **Keep `AGENTS.md` and `CLAUDE.md` identical:** Mirror the exact same edit in both files so any sync check stays green.
- **No direct edits to `~/.gemini/config/skills/` during grading:** Only edit tracked `skills/*/SKILL.md` sources inside the repo (user-global reinstall runs at promotion via `bp3 release` / `bp3 skills install`).
- **Verify with `make check-full`:** Because `skills.1` is the final integration node joining `cli.1` and `warden.1`, running `make check-full` confirms every suite (`skills`, `scratchpad`, `warden`, `completion`, `check-constraints`, `g`, etc.) passes together.
