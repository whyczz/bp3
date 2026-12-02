---
node: skills.1
---

# skills.1 - json-and-chapters-skills-docs

TL;DR
Perform ONE unified pass updating all 9 bp3 skills, `AGENTS.md`, `CLAUDE.md`, `docs/icebox/README.md`, repo-local DEV_SKILLS renders, and `test/skills.sh` for the two-book JSON architecture (Repo Book `context.json` with `chapters: { terms, rules, grading, claims }`; Quest Book `quest.json` with `chapters` + `nodes[]`; `quest.red-ink.json`, `docs/icebox/*.json`, `log.json`, `feedback.json`) and the **`Chapter`** pipeline — explicitly encoding the owner's mandatory per-chapter `/red-ink` sanity-check + red-chair invariant.

## Acceptance gates

Design trace:

```text
$ ./scripts/check-skills skills .pi/skills .agents/skills .claude/skills -> skills check: ok
$ bash test/skills.sh -> verifies JSON-only authoring, Chapter pipeline (`bp3 q check`), mandatory per-slice /red-ink rule, and local DEV_SKILLS sync
$ make check-full -> 100% green across every unit test, lint, shellcheck, check-skills, and fixture suite
```

Runnable goal block:
- **objective:** Every bp3 skill, repo doc, and local DEV_SKILLS render teaches JSON-only authoring and the unified `Chapter` pipeline (including mandatory per-slice `/red-ink` sanity check + red chair regardless of green checks) and passes `make check-full` 100%.
- **prove by:** `make check-full`; `bash test/skills.sh` (asserts `skills/{quest,red-ink,warden,using-bp3,icebox,map,induct-quest,induct-map,induct-map-yolo}/SKILL.md` and `AGENTS.md`/`CLAUDE.md` name `quest.json`, `quest.red-ink.json`, `docs/icebox/*.json`, `log.json`, `feedback.json`, `constraints.json`, `context.json`, `grading.json`, `bp3 q check`, the mandatory per-slice `/red-ink` sanity-check + red-chair invariant, and asserts local `.{agents,claude,pi}/skills/using-bp3/SKILL.md` match `skills/using-bp3/SKILL.md`).
- **done when:** `make check-full` exits 0, all 9 skills and repo docs agree on JSON-only authoring and the `Chapter` pipeline, and local DEV_SKILLS renders have zero drift.

## Diagram

```text
  skills/quest/SKILL.md       -> author single quest.json (RFC slots + red_chair.findings[]); run `bp3 q check`
  skills/red-ink/SKILL.md     -> run `bp3 q check` as pre-flight ONLY; copy quest.json -> quest.red-ink.json;
                                 ALWAYS sanity-check & red-chair EVERY slice no matter what -> mv adopt
  skills/warden/SKILL.md      -> audit quest.json + Warden Chapters; write feedback.json + log.json
  skills/icebox/SKILL.md      -> author docs/icebox/YYYY-MM-DD-<slug>.json; promote verbatim to icebox.json
  skills/map/SKILL.md         -> read constraints.json & JSON quests/icebox
  skills/induct-*/SKILL.md    -> run from quest.json; brief from grading.json; pass --rule-ids on e grade
  skills/using-bp3/SKILL.md   -> sync all rules + re-render .{agents,claude,pi}/skills/using-bp3/SKILL.md
  AGENTS.md, CLAUDE.md, docs/icebox/README.md -> synced layout, commands, & governance JSON links
```

## Pseudocode

```python
# Hard owner invariant baked into skills/red-ink/SKILL.md (2026-12-02):
#   "we need to sanity check, red chair every section no matter what"
#   "that forces me to understand each section"
def red_ink_contract(quest: QuestSpec):
    pre_flight = bp3_q_check(quest)            # Layer 1 Chapters seed Observe — NEVER waive a slice!
    for slice in ALL_SLICES:
        observe(slice, findings_for(pre_flight, slice))
        sanity_check_and_red_chair(slice)      # mandatory on every slice even when pre_flight == []
        interview_until_100pct_clear(slice)
    closing_red_chair(quest)
```

## Tables

| Field | Value |
|---|---|
| Intent | Update all 9 bp3 skills, repo docs, local DEV_SKILLS renders, and `test/skills.sh` in ONE clean pass. |
| Kind | `code` |
| Lane | `standard` |
| Output | `skills/{quest,red-ink,warden,using-bp3,icebox,map,induct-quest,induct-map,induct-map-yolo}/SKILL.md`, `.{agents,claude,pi}/skills/using-bp3/SKILL.md`, `AGENTS.md`, `CLAUDE.md`, `docs/icebox/README.md`, `test/skills.sh` |
| Depends on | `release.1 - json-first-release-map-prune`, `status.1 - hooks-statusline-check-bump`, `warden.1 - json-discovery-and-warden-chapters` |

## Prose

- Dedicated skill-change node per `/quest` Step 6.6, executed once instead of 3 times across separate quests.
- Prunes retired `QUEST.md`/`NODE.md` boilerplate templates in `skills/quest/SKILL.md` so the skill gets shorter and sharper.
- Global user-home installs refresh automatically on self-mode `bp3 release`, never mutated during node execution.
