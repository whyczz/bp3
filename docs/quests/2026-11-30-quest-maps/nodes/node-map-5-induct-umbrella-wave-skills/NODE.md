---
node: map.5
id: node-map-5-induct-umbrella-wave-skills
kind: code
lane: standard
depends_on:
  - node-map-4-map-skill-and-hooks
---

# map.5 - induct-umbrella-wave-skills

TL;DR
Ship the 6-skill `induct` umbrella: turn `skills/induct/SKILL.md` and `skills/induct-yolo/SKILL.md` into thin (~25-line) umbrella routers dispatching to `induct-quest` / `induct-quest-yolo` (moved single-quest runners + `human-actor` park rail) or `induct-map` / `induct-map-yolo` (always **1 wave at a time** onto `map/<slug>` via `bp3 harness desk prepare --map <slug>`, hard-gated on `bp3 map wave`, serial `bp3 harness desk prepare --quest <q> --base map/<slug>`, Stage A per-quest `/warden` with bounded `owns`-scoped `<= 2`-file auto-apply under yolo, park blocked/`human-actor` tracks while siblings keep moving, serial `git merge --no-ff` into `map/<slug>` + `make check-full`, and Stage B ONE unified E2E Wave Warden report with `<= 3` deduplicated proposals and `bp3 release --map <slug> [--partial]` for owner disposal); register all 6 in `Skills.core_skills` and update `test/skills.sh` & `test/unit/test_skills.ml`.

## Acceptance gates

### Design trace

1. Move single-quest procedures verbatim:
   - `skills/induct/SKILL.md` -> `skills/induct-quest/SKILL.md` (`name: induct-quest`, adds `--kind human-actor` row: stop for `BP3_DECIDER=human e approve`, never `e block`).
   - `skills/induct-yolo/SKILL.md` -> `skills/induct-quest-yolo/SKILL.md` (`name: induct-quest-yolo`, overlay over `induct-quest`, adds `human-actor` rail: ALWAYS park in `todo` for human, NEVER `human-approved-llm-yolo`, NEVER `e block`; `human-gate` keeps `human-approved-llm-yolo`).
2. Replace `skills/induct/SKILL.md` and `skills/induct-yolo/SKILL.md` with thin (~25-line) umbrella routers:
   - Check `docs/maps/<target>/map.json` (or sole active map if no target) -> load & follow `induct-map` / `induct-map-yolo`.
   - Check `docs/quests/<target>/` or `bp3 q r <target>` -> load & follow `induct-quest` / `induct-quest-yolo`.
   - Missing or ambiguous -> ask the human cleanly.
3. Author `skills/induct-map/SKILL.md` (`name: induct-map`) and thin (~35-line) no-human overlay `skills/induct-map-yolo/SKILL.md` (`name: induct-map-yolo`):
   - **Always one wave at a time** (no `--all-waves` multi-wave loop).
   - **Step 1:** ensure `map/<slug>` desk via `bp3 harness desk prepare --map <slug>` (if `master` moved ahead after a prior `--partial` release, `git merge master` cleanly inside the map desk); run `bp3 map wave <slug>` (hard gate — stop on `ok == false`).
   - **Step 2:** if `launchable == []`, skip to Stage B E2E Wave Warden reporting `landed_in_map`, `waiting_promotion`, `manual_ready`, `needs_framing`.
   - **Step 3:** confirm wave set with owner (skipped in `induct-map-yolo`).
   - **Step 4:** prepare each `launchable` quest desk **serially** (`bp3 harness desk prepare --quest <q> --base map/<slug>`) before spawning subagents.
   - **Step 5:** fan out one subagent per `launchable` quest in its own desk -> run `induct-quest` (or `induct-quest-yolo`) + **Stage A per-quest `/warden <q>`**. Under `induct-map-yolo`, Stage A auto-applies ONLY small deterministic fixes (`<= 2` files strictly inside `q.owns` or tests, never touching `overlap_files` or governance paths `CONSTRAINTS.md`/`GRADING.md`/`AGENTS.md`/`CLAUDE.md`/`skills/*`, verified with `make check-full`, recorded as `applied <sha> (wave-auto)` in `FEEDBACK.md`) + files cross-repo `bp3` tickets; parks governance/shared/multi-file proposals as `pending-owner`. If a quest blocks or hits `human-actor`, park that track while siblings keep moving.
   - **Step 6:** wait reactively; serially `git merge --no-ff quest/<q>` for each `ready_to_promote` quest into `map/<slug>` (NEVER `rebase`), run `make check-full` once on `map/<slug>`, release merged quest desks (`bp3 harness desk release --run quest-<q>`).
   - **Step 7 (Stage B — ONE unified E2E Wave Warden for the human):** re-read `bp3 map r|check|wave`, `bp3 harness desk list`, and `bp3 release --map <slug> --dry-run` (or `--partial --dry-run`), roll up per-quest diligence/demos/`yolo_approvals`/parked `human-actor` actions/wave-auto SHAs, deduplicate parked proposals to `<= 3` wave-level items, and give the owner next steps (re-invoke `/induct-yolo <map>` for next wave after disposing proposals on `map/<slug>`, or promote via `BP3_DECIDER=human bp3 release --map <slug> [--partial]` — NEVER auto-promote or touch `master`!).
4. Register all 6 `induct*` skills in `Skills.core_skills` (`src/skills/skills.ml`) and update `test/skills.sh` & `test/unit/test_skills.ml`.

### Runnable goal block

- **Objective:** The 6-skill `induct` umbrella ships as validated core skills installed user-globally across harnesses with zero duplicated procedures, 1-wave-at-a-time execution on `map/<slug>`, `human-actor` park rail, Stage A owns-scoped Warden apply, and Stage B unified E2E Wave Warden reporting.
- **Prove by:**
  - `./scripts/check-skills skills .pi/skills .agents/skills .claude/skills`
  - `make check` (`test_skills.ml` `core_skills` XOR `dev_skills`)
  - `bash test/skills.sh` and `make check-full`
- **Done when:** All 6 `induct*` skills pass `check-skills`, `Skills.core_skills` includes all 6, `test/skills.sh` passes every router/quest/map/human-actor/warden rail assertion, and `make check-full` passes 100%.

## Diagram

```text
  /induct[ -yolo ] [target]   (~25-line router)
        ├── docs/quests/<t> ──► induct-quest[ -yolo ]      (parks human-actor in todo; yolo OK on human-gate)
        └── docs/maps/<t>   ──► induct-map[ -yolo ]        (ALWAYS 1 wave at a time onto map/<slug>)
                                  ├── bp3 harness desk prepare --map <slug>
                                  ├── bp3 map wave <slug>  ──(exit 1)──► STOP
                                  ├── serial: desk prepare --quest <q> --base map/<slug>
                                  ├── parallel subagents: induct-quest* + Stage A /warden (owns-scoped apply)
                                  ├── serial: git merge --no-ff quest/<q> into map/<slug> + make check-full
                                  └── Stage B: ONE E2E Wave Warden (<=3 proposals + bp3 release --map <slug>)
```

## Mechanism (Python pseudocode)

```python
def route_induct(target: str | None, yolo: bool) -> str:
    suf = "-yolo" if yolo else ""
    if target is None:
        return f"induct-map{suf}" if sole_active_map_exists() else "ask"
    is_map = exists(f"docs/maps/{target}/map.json")
    is_quest = exists(f"docs/quests/{target}") or bp3_quest_exists(target)
    if is_map and not is_quest: return f"induct-map{suf}"
    if is_quest and not is_map: return f"induct-quest{suf}"
    return "ask"
```

## Tables

| Field | Value |
|---|---|
| Intent | Ship 6-skill `induct` umbrella (`induct{,-yolo}`, `induct-quest{,-yolo}`, `induct-map{,-yolo}`), register in `Skills.core_skills`, update skill tests |
| Kind | `code` |
| Lane | `standard` |
| Output | `skills/{induct,induct-yolo,induct-quest,induct-quest-yolo,induct-map,induct-map-yolo}/SKILL.md`, `src/skills/skills.ml`, `test/skills.sh`, `test/unit/test_skills.ml` |
| Acceptance | `make check`, `bash test/skills.sh`, `make check-full` all green |
| Depends on | `map.4 - map-skill-and-hooks` |

## Context & edge cases

- **No-human rails:** Under `induct-map-yolo`, never set `BP3_DECIDER=human`, never auto-approve `human-actor`, never promote or touch `master`, never auto-edit governance files or `overlap_files`.
- **Test split:** Known assertions (`check-skills`, `test_skills.ml`, `test/skills.sh` covering all 6 skills and rails). Property-based tests omitted (static markdown instructions).
