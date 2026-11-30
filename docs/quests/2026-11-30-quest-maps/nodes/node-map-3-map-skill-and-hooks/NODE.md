---
node: map.3
id: node-map-3-map-skill-and-hooks
kind: code
lane: standard
depends_on:
  - node-map-2-cli-and-live-join
---

# map.3 - map-skill-and-hooks

TL;DR
Author the dedicated `/map` core skill (`skills/map/SKILL.md`) for planning and updating `docs/maps/<slug>/map.json` on a draft desk, register `"map"` in `Skills.core_skills` (`src/skills/skills.ml`), add concise repo-map hooks in `skills/quest/SKILL.md` and `skills/using-bp3/SKILL.md`, re-render repo-local dev skills, and update `test/unit/test_skills.ml` and `test/skills.sh`.

## Acceptance gates

### Design trace

1. Author `skills/map/SKILL.md` (valid YAML frontmatter `name: map`, single-sentence `description`, concise house shape: ASCII flow, typed Python pseudocode, triggers/near-misses table, inline compact schema-v1 field summary + `ROADMAP.md` -> `docs/maps/<slug>/map.json` migration steps matching `docs/designs/map-spec-v1.md`, step-by-step procedure with draft desk `bp3 harness desk prepare --draft map-<slug>`, `bp3 map check` + `bp3 map diagram` gates, and explicit scope boundary pointing wave execution to `/induct-map`).
2. Add `"map"` to `Skills.core_skills` in `src/skills/skills.ml`.
3. Add compact 2-4 line hooks to:
   - `skills/quest/SKILL.md` (step 2/5: check if an active map exists via `bp3 map r` and keep quest slug / `owns` / `depends_on` in sync when framing a quest that belongs to a map).
   - `skills/using-bp3/SKILL.md` (add `bp3 map list|r|diagram|check` to Procedure for reading multi-quest waves and verifying same-wave `owns` safety before spawning parallel desks).
4. Run `./bin/bp3 skills install --harness=all` (or build + install local dev skills) so `.agents/skills/using-bp3/SKILL.md`, `.claude/skills/using-bp3/SKILL.md`, and `.pi/skills/using-bp3/SKILL.md` stay fresh (remembering core skills install user-globally, not repo-locally!).
5. Update `test/skills.sh` (`core` list on line 27 + assertions for `skills/map/SKILL.md` and `/quest` + `using-bp3` map hooks) and `test/unit/test_skills.ml` if needed.
6. Run `./scripts/check-skills`, `make check`, `bash test/skills.sh`, and `make check-full` -> 100% green.

### Runnable goal block

- **Objective:** `/map` ships as a validated `bp3` core skill installed user-globally across all harnesses, `/quest` and `using-bp3` carry concise `bp3 map` hooks, local dev renders are fresh, and all skill + full suites pass.
- **Prove by:**
  - `./scripts/check-skills skills .pi/skills .agents/skills .claude/skills`
  - `make check` (`dune test` including `test_skills.ml` `core_skills` XOR `dev_skills` check)
  - `bash test/skills.sh`
  - `make check-full`
- **Done when:** `skills/map/SKILL.md` passes `check-skills`, `Skills.core_skills` contains `"map"`, `test/skills.sh` verifies global install of `map` and hooks in `quest` & `using-bp3`, and `make check-full` passes 100%.

## Diagram

```text
  skills/map/SKILL.md  ──► Skills.core_skills ──► bp3 skills install ──► global harness dirs
                                                                          (~/.gemini, ~/.claude,
                                                                           ~/.pi, ~/.codex, ~/.muse)
  skills/quest/SKILL.md (small hook)     ──► global core skill update
  skills/using-bp3/SKILL.md (small hook) ──► repo-local dev renders (.agents/, .claude/, .pi/)
```

## Mechanism (Python pseudocode)

```python
def map_skill_procedure(direction: str) -> MapPath:
    # 0. Clean-runway guard: never author multi-turn maps directly on master
    ensure_draft_desk("map-<slug>")
    # 1. Research: existing docs/maps/, docs/quests/, docs/icebox/, bp3 ticket list, repo dirs
    ground = research_repo_and_backlog()
    # 2. Decompose into tracks + quests (slugs, depends_on, owns globs, shared_hotspots, icebox triggers)
    draft = design_map_spec(direction, ground)
    # 3. Red-chair: attack fake parallelism, hidden coupling, missing shared_hotspots, stale icebox triggers
    draft = red_chair_waves(draft)
    # 4. Write docs/maps/<slug>/map.json (version: 1, inline tldr + context, zero live status)
    write_json(f"docs/maps/{draft.id}/map.json", draft)
    # 5. Deterministic verification gate before human sign-off
    assert run("bp3 map check", draft.id).ok
    diagram = run("bp3 map diagram --format ascii", draft.id)
    # 6. Present diagram + waves + open trade-offs for owner approval; land draft desk on approval
    return present_for_approval(draft, diagram)
```

## Tables

| Field | Value |
|---|---|
| Intent | Add `/map` core skill, register in `Skills.core_skills`, add small `/quest` & `using-bp3` hooks, refresh dev skill renders, and update skill tests |
| Kind | `code` |
| Lane | `standard` |
| Output | `skills/map/SKILL.md`, `src/skills/skills.ml`, `skills/quest/SKILL.md`, `skills/using-bp3/SKILL.md`, rendered `using-bp3` dev copies, `test/skills.sh`, `test/unit/test_skills.ml` |
| Acceptance | `make check`, `bash test/skills.sh`, and `make check-full` all green |
| Depends on | `map.2 - cli-and-live-join` |

### Trigger & near-miss matrix (to include in `skills/map/SKILL.md`)

| Case | Fire |
|---|---|
| `/map`, "plan a multi-quest roadmap", "create a map of quest chains", "replan our parallel tracks" | `map` |
| Framing a single quest (`quest.json` + nodes) | `quest` |
| Shelving one future idea without a track plan | `icebox` |
| Running one quest node-by-node | `induct` / `induct-yolo` |
| Starting a parallel wave of an existing map | `induct-map` |
| Checking live wave readiness on an existing map | run `bp3 map r` / `bp3 map check` / `bp3 map wave` directly (`using-bp3`) |

## Context & edge cases

- **Core vs dev skill placement:** `map` belongs in `Skills.core_skills` (installed user-globally for every downstream repo like `predictor` and `esc3`), NOT in `dev_skills` (do NOT render `map` into repo-local `.agents/skills/`, `.claude/skills/`, or `.pi/skills/`!).
- **Rendered dev skills freshness:** Editing `skills/using-bp3/SKILL.md` (which IS a dev skill) requires re-rendering `.agents/skills/using-bp3/SKILL.md`, `.claude/skills/using-bp3/SKILL.md`, and `.pi/skills/using-bp3/SKILL.md` so `bp3 skills check` and `test/skills.sh` stay green — without touching the user's real `$HOME` global skills during tests (run `bp3 skills install` or check how `test/skills.sh` handles self-mode dev renders; note `./bin/bp3 skills install --harness=all` updates global skills AND repo-local dev renders in self mode, or verify exact freshness with `./bin/bp3 skills check`).
- **Keep `/map` concise:** Target ~100-140 lines — short enough to fit cleanly in a session budget while carrying the compact `map.json` v1 schema + `ROADMAP.md` migration steps for downstream repos, with explicit scope rail (`backpack.toml` repo scope, zero runtime state in the skill; wave execution lives in `/induct-map`).
- **Do not break existing `test/skills.sh` assertions:** Preserve all existing grep checks on `skills/quest/SKILL.md` (e.g. icebox copy & delete wording, `warden` reference).
