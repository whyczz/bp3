---
node: map.4
id: node-map-4-map-skill-and-hooks
kind: code
lane: standard
depends_on:
  - node-map-3-release-map-door
---

# map.4 - map-skill-and-hooks

TL;DR
Author the dedicated `/map` core skill (`skills/map/SKILL.md`, carrying inline `map.json` v1 schema using `proposed|active|landed|canceled` & `overlap_files` plus `ROADMAP.md` migration steps for downstream repos), register `"map"` in `Skills.core_skills` (`src/skills/skills.ml`), add compact map and `human-actor` hooks in `skills/quest/SKILL.md` and `skills/using-bp3/SKILL.md`, refresh repo-local dev skill renders, and update `test/unit/test_skills.ml` and `test/skills.sh`.

## Acceptance gates

### Design trace

1. Author `skills/map/SKILL.md` (`name: map`, single-sentence `description`, concise house shape ~110-140 lines): draft desk `bp3 harness desk prepare --draft map-<slug>`, research repo/quests/icebox/tickets, partition tracks & flat `owns` globs, declare `overlap_files`, mark manual/hardware quests `"manual": true`, red-chair wave coupling, write `docs/maps/<slug>/map.json` (inline schema v1 + `ROADMAP.md` migration steps), verify with `bp3 map check` & `bp3 map diagram`, hand to owner for approval (wave execution lives in `/induct-map`).
2. Add `"map"` to `Skills.core_skills` in `src/skills/skills.ml`.
3. Add concise hooks in:
   - `skills/quest/SKILL.md`: note `--kind human-actor` in the Kind table (strict `BP3_DECIDER=human`, never yolo-approvable) + check active repo map via `bp3 map r` in Step 2/5.
   - `skills/using-bp3/SKILL.md`: document `bp3 map list|ls|r|read|diagram|check|wave`, `bp3 release --map <slug> [--partial]`, and `--kind human-actor`.
4. Re-render repo-local dev skill copies (`.agents/skills/using-bp3/SKILL.md`, `.claude/skills/using-bp3/SKILL.md`, `.pi/skills/using-bp3/SKILL.md`).
5. Update `test/skills.sh` (`core` list + assertions for `skills/map/SKILL.md`, `overlap_files`, `human-actor`, and `/quest` + `using-bp3` hooks) and verify `test/unit/test_skills.ml`.

### Runnable goal block

- **Objective:** `/map` ships as a validated core skill installed user-globally across harnesses with inline `map.json` v1 schema & migration guide, `/quest` and `using-bp3` carry concise `bp3 map` and `human-actor` hooks, local dev renders are fresh, and all tests pass.
- **Prove by:**
  - `./scripts/check-skills skills .pi/skills .agents/skills .claude/skills`
  - `make check` (`test_skills.ml` `core_skills` XOR `dev_skills`)
  - `bash test/skills.sh` and `make check-full`
- **Done when:** `skills/map/SKILL.md` passes `check-skills`, `Skills.core_skills` includes `"map"`, rendered dev skills are fresh, and `make check-full` passes 100%.

## Diagram

```text
  skills/map/SKILL.md        ──► Skills.core_skills ──► global harness dirs
  skills/quest/SKILL.md      ──► global core skill update (map + human-actor hook)
  skills/using-bp3/SKILL.md  ──► repo-local dev renders (.agents/, .claude/, .pi/)
```

## Mechanism (Python pseudocode)

```python
def map_skill(direction: str) -> str:
    prepare_draft_desk("map-<slug>")
    ground = inspect_repo_quests_icebox_tickets()
    spec = build_map_v1(direction, ground)      # status: active, overlap_files, flat owns, manual flags
    spec = red_chair_waves(spec)
    write_json(f"docs/maps/{spec['id']}/map.json", spec)
    assert run(f"bp3 map check {spec['id']}").ok
    diagram = run(f"bp3 map diagram {spec['id']} --format ascii")
    return present_for_owner_approval(spec, diagram)
```

## Tables

| Field | Value |
|---|---|
| Intent | Add `/map` core skill, register in `Skills.core_skills`, add `/quest` & `using-bp3` map + `human-actor` hooks, refresh dev renders, update skill tests |
| Kind | `code` |
| Lane | `standard` |
| Output | `skills/map/SKILL.md`, `src/skills/skills.ml`, `skills/{quest,using-bp3}/SKILL.md`, rendered `using-bp3` dev copies, `test/skills.sh`, `test/unit/test_skills.ml` |
| Acceptance | `make check`, `bash test/skills.sh`, `make check-full` all green |
| Depends on | `map.3 - release-map-door` |

## Context & edge cases

- **Core vs dev placement:** `"map"` is in `Skills.core_skills` (installed user-globally for downstream repos like `predictor`), NEVER rendered repo-locally.
- **Test split:** Known checks (`check-skills`, `test_skills.ml`, `test/skills.sh`). Property-based tests omitted (static markdown instructions).
