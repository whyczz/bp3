---
node: map.4
id: node-map-4-induct-map-wave-skill
kind: code
lane: standard
depends_on:
  - node-map-3-map-skill-and-hooks
---

# map.4 - induct-map-wave-skill

TL;DR
Author the dedicated `/induct-map` core skill (`skills/induct-map/SKILL.md`) to start one verified ready wave of a map in parallel across isolated quest desks (like `/induct` / `/induct-yolo` for a map wave), register `"induct-map"` in `Skills.core_skills` (`src/skills/skills.ml`), and update `test/skills.sh` and `test/unit/test_skills.ml`.

## Acceptance gates

### Design trace

1. Author `skills/induct-map/SKILL.md` (valid YAML frontmatter `name: induct-map`, single-sentence `description`, concise house shape):
   - Accepts `/induct-map [<map-slug>] [--yolo] [budget]`.
   - Step 1 (hard gate): run `bp3 map wave [<map-slug>]`. If `ok == false` (any `E_OWNS_OVERLAP`, `E_CYCLE`, `E_INVALID_SPEC`, etc.), STOP immediately and report the errors — never launch an unchecked or colliding wave.
   - Step 2 (empty launchable): if `launchable == []`, report `in_flight`, `waiting_promotion` (with exact `bp3 release <slug>` commands), `manual_ready`, and `needs_framing`, then stop.
   - Step 3 (owner confirm unless `--yolo`): show the exact `launchable` wave quests, `manual_ready` exclusions, and `needs_framing` skips; proceed on confirm (or directly under `--yolo`).
   - Step 4 (serial desk prepare — zero git worktree lock race): for each quest `q` in `launchable`, run `bp3 harness desk prepare <q>` **serially** in the coordinator BEFORE spawning subagents, capturing each quest's isolated desk path.
   - Step 5 (parallel wave fan-out): spawn one fresh subagent (`invoke_subagent`) per quest in `launchable`, each scoped strictly to its prepared desk path and running `/induct-yolo <q> [budget]` (or `/induct <q>` if single-quest interactive). Never edit the main repo checkout from wave runners.
   - Step 6 (reactive wait, no polling): wait for all wave subagents to report back.
   - Step 7 (truth-backed Wave Check-in Report): re-read `bp3 map r [<slug>]`, `bp3 map wave [<slug>]`, and `bp3 harness desk list` (never memory), then report:
     - Per-quest outcome (`ready_to_promote` / `blocked` / `active` / `parked`), rounds, and `yolo_approvals`
     - `manual_ready` and `needs_framing` quests untouched by the wave
     - Exact sequential promotion commands (`bp3 release <q1>`, `bp3 release <q2>`, ...) for the owner (iron rule: **never** set `BP3_DECIDER=human`, **never** promote or push, **never** auto-start Wave 2)
     - `next_wave_preview` unlocked once Wave 1 is promoted.
2. Add `"induct-map"` to `Skills.core_skills` in `src/skills/skills.ml`.
3. Update `test/skills.sh` (`core` list + assertions checking `skills/induct-map/SKILL.md` enforces `bp3 map wave`, serial `bp3 harness desk prepare`, `manual_ready` exclusion, and no auto-promote) and verify `test/unit/test_skills.ml`.
4. Run `./scripts/check-skills`, `make check`, `bash test/skills.sh`, and `make check-full` -> 100% green.

### Runnable goal block

- **Objective:** `/induct-map` ships as a validated `bp3` core skill installed user-globally across all harnesses, enforcing `bp3 map wave` gating, serial desk preparation, parallel per-quest subagents in isolated desks, manual-quest exclusion, and owner-gated promotion reporting.
- **Prove by:**
  - `./scripts/check-skills skills .pi/skills .agents/skills .claude/skills`
  - `make check` (`dune test` including `test_skills.ml` `core_skills` XOR `dev_skills` check)
  - `bash test/skills.sh`
  - `make check-full`
- **Done when:** `skills/induct-map/SKILL.md` passes `check-skills`, `Skills.core_skills` includes `"induct-map"`, `test/skills.sh` verifies global install and core safety rails, and `make check-full` passes 100%.

## Diagram

```text
  /induct-map [<slug>] [--yolo] [budget]
              │
              ▼
     bp3 map wave [<slug>]  ──(exit 1: E_OWNS_OVERLAP / E_CYCLE)──► STOP & report
              │ (exit 0, launchable = [q1, q2, ...])
              ▼
     serial: bp3 harness desk prepare q1, q2, ...  (zero .git worktree lock race)
              │
              ├───────────────────────┐
              ▼                       ▼
     subagent(q1 in desk1)   subagent(q2 in desk2)   [manual_ready: skipped for owner]
       /induct-yolo q1         /induct-yolo q2
              │                       │
              └───────────┬───────────┘
                          ▼
     re-read `bp3 map r` + `bp3 harness desk list`
                          │
                          ▼
     Wave Check-in Report + sequential `bp3 release <q>` list (owner promotes!)
```

## Mechanism (Python pseudocode)

```python
def induct_map(slug: str | None = None, yolo: bool = False, budget: str | None = None):
    plan = run_json(f"bp3 map wave {slug or ''}")
    if not plan["ok"]:
        return report_blocked_by_check(plan["errors"])
    if not plan["launchable"]:
        return report_no_launchable(plan)       # surface waiting_promotion / manual_ready / needs_framing

    if not yolo:
        ask_owner_confirm(plan["launchable"], plan["manual_ready"], plan["needs_framing"])

    # Prepare desks serially so concurrent git worktree adds never race on .git locks
    desks = {}
    for q in plan["launchable"]:
        desks[q["slug"]] = run_json(f"bp3 harness desk prepare {q['slug']}")["path"]

    # Fan out one subagent per disjoint quest in its own desk
    runners = [
        invoke_subagent(
            role=f"Wave Quest {q['slug']}",
            prompt=quest_runner_prompt(q["slug"], desk=desks[q["slug"]], yolo=yolo, budget=budget),
        )
        for q in plan["launchable"]
    ]
    results = await_all(runners)

    # Report from live truth, never memory; never auto-promote or auto-start Wave 2
    rollup = run_json(f"bp3 map r {slug or ''}")
    return wave_checkin_report(rollup, plan, results)
```

## Tables

| Field | Value |
|---|---|
| Intent | Add `/induct-map` core skill, register in `Skills.core_skills`, and verify with skill tests |
| Kind | `code` |
| Lane | `standard` |
| Output | `skills/induct-map/SKILL.md`, `src/skills/skills.ml`, `test/skills.sh`, `test/unit/test_skills.ml` |
| Acceptance | `make check`, `bash test/skills.sh`, and `make check-full` all green |
| Depends on | `map.3 - map-skill-and-hooks` |

### Trigger & near-miss matrix (to include in `skills/induct-map/SKILL.md`)

| Case | Fire |
|---|---|
| `/induct-map`, "start the next wave of the map", "run wave 1 in parallel", "induct the map" | `induct-map` |
| Planning, authoring, or editing `docs/maps/<slug>/map.json` | `map` |
| Running a single quest | `induct` / `induct-yolo` |
| Promoting finished quests onto `master` | owner runs `bp3 release <quest>` (`warden` / owner gate) |
| Inspecting map state without launching work | `bp3 map r` / `bp3 map diagram` / `bp3 map wave` |

## Context & edge cases

- **No-human rails inherited from `induct-yolo`:** Under `--yolo`, per-quest subagents inherit `induct-yolo` rails (`BP3_DECIDER=human-approved-llm-yolo` only on `human-gate` nodes, never `BP3_DECIDER=human`, never `resume`/`delete`/`bp3 release`/`git push`).
- **One wave per invocation:** `/induct-map` runs the current verified Wave 1 to `ready_to_promote` and stops. Wave 2 only unlocks after the owner promotes Wave 1 onto `master` via sequential `bp3 release <slug>` calls (which cleanly resolve declared `shared_hotspots`).
- **No subagent tool fallback:** If the active harness cannot spawn parallel subagents, `/induct-map` prepares desks serially and prints the exact per-desk launch commands instead of running quests serially in one dirty tree.
- **Core skill placement:** `"induct-map"` belongs in `Skills.core_skills` (installed user-globally for downstream repos like `predictor`), NOT in `dev_skills`.
