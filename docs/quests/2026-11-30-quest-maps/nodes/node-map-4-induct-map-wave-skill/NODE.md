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
Turn `/induct` and `/induct-yolo` into thin (~25-line) umbrella routers that inspect the target (`docs/maps/<slug>/map.json` vs `docs/quests/<slug>/` / `bp3 q`) and dispatch cleanly to `induct-quest` / `induct-quest-yolo` (single quest) or `induct-map` / `induct-map-yolo` (one verified parallel map wave with **two-stage Warden**: Stage A per-quest `/warden` + bounded `owns`-scoped in-between proposal application under yolo, then Stage B **one unified E2E Wave Warden** at the end for the human). Register all 6 `induct*` skills in `Skills.core_skills` (`src/skills/skills.ml`) and update `test/skills.sh` and `test/unit/test_skills.ml`.

## Acceptance gates

### Design trace

1. **Move single-quest runners cleanly (zero procedure loss):**
   - Move existing `skills/induct/SKILL.md` -> `skills/induct-quest/SKILL.md` (`name: induct-quest`, updating internal cross-references to `induct-quest-yolo`).
   - Move existing `skills/induct-yolo/SKILL.md` -> `skills/induct-quest-yolo/SKILL.md` (`name: induct-quest-yolo`, overlay over `induct-quest`).
2. **Author thin umbrella routers (~25 lines each, zero duplicated procedure):**
   - `skills/induct/SKILL.md` (`name: induct`): resolve `[target]` -> if `docs/maps/<target>/map.json` exists (or no target and sole active map exists) load & follow `induct-map`; if `docs/quests/<target>/` or `bp3 q r <target>` exists load & follow `induct-quest`; if missing or ambiguous ask the human.
   - `skills/induct-yolo/SKILL.md` (`name: induct-yolo`): identical target resolver routing to `induct-map-yolo` or `induct-quest-yolo` (forwarding optional `[budget]`).
3. **Author `skills/induct-map/SKILL.md` (`name: induct-map`) and thin overlay `skills/induct-map-yolo/SKILL.md` (`name: induct-map-yolo`):**
   - `induct-map` defines the multi-wave `map/<slug>` branch procedure (interactive: creates/reuses map desk via `bp3 harness desk prepare --map <slug>`, confirms each wave with owner, prepares `launchable` quest desks serially via `bp3 harness desk prepare --quest <q> --base map/<slug>`, runs per-quest `induct-quest` + Stage A `/warden <q>`, merges finished `quest/<q>` into `map/<slug>` via `git merge --no-ff` + `make check-full` so Wave `k+1` unlocks without touching `master`, and ends with Stage B ONE unified E2E Map Warden over `map/<slug>` vs `master` with `<= 3` deduplicated proposals and ONE owner promotion command to merge `map/<slug>` onto `master`).
   - `induct-map-yolo` is a thin (~35-line) no-human overlay over `induct-map` (skip wave confirm, chain waves `Wave 1 -> Wave 2 -> ...` on `map/<slug>` until no `launchable` quests remain or budget spent, run per-quest subagents under `induct-quest-yolo`, enable bounded Stage A `owns`-scoped `<= 2`-file in-between proposal auto-apply verified by `make check-full`, park governance/shared/multi-file proposals for Stage B human E2E Map Warden).
   - Both enforce:
     - **Step 1 (map branch + hard gate):** ensure integration branch desk via `bp3 harness desk prepare --map <slug>`, then run `bp3 map wave <slug>`. If `ok == false` (any `E_OWNS_OVERLAP`, `E_CYCLE`, `E_INVALID_SPEC`, etc.), STOP immediately and report errors.
     - **Step 2 (empty launchable):** if `launchable == []`, exit wave loop and proceed to Stage B E2E Map Warden (reporting `landed_in_map`, `in_flight`, `waiting_promotion`, `manual_ready`, and `needs_framing`).
     - **Step 3 (confirm unless `induct-map-yolo`):** show `launchable`, `manual_ready`, and `needs_framing` sets.
     - **Step 4 (serial desk prepare — zero git worktree lock race):** run `bp3 harness desk prepare --quest <q> --base map/<slug>` **serially** for each quest in `launchable` BEFORE spawning subagents.
     - **Step 5 (parallel wave fan-out + Stage A per-quest `/warden`):** spawn one fresh subagent per quest in `launchable`, scoped strictly to its prepared desk (`quest/<q>` branch at `~/.bp3/desks/<repo>/quests/<q>/`). Under `induct-map-yolo`, Stage A auto-applies ONLY small deterministic fixes (`<= 2` files strictly inside `q.owns` or tests, verified with `make check-full`, recorded as `applied <sha> (wave-auto)` in `FEEDBACK.md`) + files cross-repo `bp3` tickets; strictly parks governance (`CONSTRAINTS.md`, `GRADING.md`, `AGENTS.md`, `CLAUDE.md`, `skills/*`), `shared_hotspots`, outside-`owns`, and multi-file proposals as `pending-owner`.
     - **Step 6 (reactive wait + serial wave merge into `map/<slug>`):** wait for all wave subagents to report back; for each quest at `ready_to_promote`, serially `git merge --no-ff quest/<q>` into the `map/<slug>` desk (NEVER `rebase`, preserving graded commit SHAs), verify `make check-full` on `map/<slug>`, release merged quest desks (`bp3 harness desk release --run quest-<q>`), and re-run `bp3 map wave <slug>` to see if Wave `k+1` unlocked (`landed_in_map`)!
     - **Step 7 (Stage B — ONE unified E2E Map Warden for the human):** re-read `bp3 map r|check|wave` + `bp3 harness desk list` + `bp3 release --commit <map_tip> --dry-run`, aggregate per-quest diligence/`bp3 warden`/`yolo_approvals`/`demo.sh`/wave-auto SHAs across all waves, deduplicate parked proposals to `<= 3` map-level items, and present ONE owner promotion command (`BP3_DECIDER=human bp3 release --commit <map_tip> --bump <minor|patch>`) to merge `map/<slug>` onto `master` (never auto-promote or touch `master`!).
4. Register `"induct"`, `"induct-yolo"`, `"induct-quest"`, `"induct-quest-yolo"`, `"induct-map"`, `"induct-map-yolo"` in `Skills.core_skills` in `src/skills/skills.ml`.
5. Update `test/skills.sh` (`core` list + move existing single-quest rail assertions onto `induct-quest`/`induct-quest-yolo` + assert `induct`/`induct-yolo` thin routers + assert `induct-map`/`induct-map-yolo` wave-gate, serial-desk, Stage A owns-scoped apply, Stage B E2E Wave Warden, `manual_ready` exclusion, and no-auto-promote rails) and verify `test/unit/test_skills.ml`.
6. Run `./scripts/check-skills`, `make check`, `bash test/skills.sh`, and `make check-full` -> 100% green.

### Runnable goal block

- **Objective:** The 6-skill `induct` umbrella (`induct` & `induct-yolo` thin routers + `induct-quest`, `induct-quest-yolo`, `induct-map`, `induct-map-yolo`) ships as validated core skills installed user-globally across all harnesses with zero duplicated procedures and full two-stage Warden wave rails.
- **Prove by:**
  - `./scripts/check-skills skills .pi/skills .agents/skills .claude/skills`
  - `make check` (`dune test` including `test_skills.ml` `core_skills` XOR `dev_skills` check)
  - `bash test/skills.sh`
  - `make check-full`
- **Done when:** All 6 `induct*` skills pass `check-skills`, `Skills.core_skills` includes all 6, `test/skills.sh` verifies global install and router/quest/map/warden rails, and `make check-full` passes 100%.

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
              ├──────────────────────────────┐
              ▼                              ▼
     subagent(q1 in desk1)          subagent(q2 in desk2)   [manual_ready: skipped for owner]
       1) /induct-yolo q1             1) /induct-yolo q2
       2) Stage A: /warden q1         2) Stage A: /warden q2
          - auto-apply <=2-file          - auto-apply <=2-file
            fixes strictly inside          fixes strictly inside
            q1.owns + make check-full      q2.owns + make check-full
          - park governance/shared       - park governance/shared
            as pending-owner               as pending-owner
              │                              │
              └──────────────┬───────────────┘
                             ▼
     Stage B: ONE unified E2E Wave Warden for the human
       - re-read `bp3 map r|check|wave` + `bp3 release <q> --dry-run` + `desk list`
       - roll up per-quest diligence, demos, yolo_approvals, wave-auto SHAs
       - dedupe parked proposals to <= 3 wave-level items for owner disposal
       - emit sequential `bp3 release <q>` list + next_wave_preview (owner promotes!)
```

## Mechanism (Python pseudocode)

```python
@dataclass(frozen=True)
class InBetweenApplyPolicy:
    max_files: int = 2
    must_match_quest_owns: bool = True      # never touch sibling desks or shared_hotspots
    forbid_governance_paths: tuple[str, ...] = (
        "CONSTRAINTS.md", "GRADING.md", "AGENTS.md", "CLAUDE.md", "skills/",
    )
    require_check_full: bool = True         # verify before recording applied <sha> (wave-auto)

def induct_map(slug: str | None = None, yolo: bool = False, budget: str | None = None):
    plan = run_json(f"bp3 map wave {slug or ''}")
    if not plan["ok"]:
        return report_blocked_by_check(plan["errors"])
    if not plan["launchable"]:
        return report_no_launchable(plan)       # waiting_promotion / manual_ready / needs_framing

    if not yolo:
        ask_owner_confirm(plan["launchable"], plan["manual_ready"], plan["needs_framing"])

    # Prepare desks serially so concurrent git worktree adds never race on .git locks
    desks = {
        q["slug"]: run_json(f"bp3 harness desk prepare {q['slug']}")["path"]
        for q in plan["launchable"]
    }

    # Parallel fan-out: each subagent runs induct + Stage A per-quest /warden in its own desk
    runners = [
        invoke_subagent(
            role=f"Wave Quest {q['slug']}",
            prompt=quest_plus_warden_prompt(
                q, desk=desks[q["slug"]], yolo=yolo, budget=budget, policy=InBetweenApplyPolicy(),
            ),
        )
        for q in plan["launchable"]
    ]
    results = await_all(runners)

    # Stage B: one unified E2E Wave Warden for the human (truth-backed, never auto-promotes)
    rollup = run_json(f"bp3 map r {slug or ''}")
    dry_runs = {q: run_json(f"bp3 release {q} --dry-run") for q in rollup["ready_to_promote"]}
    return e2e_wave_warden_report(rollup, plan, results, dry_runs, max_proposals=3)
```

## Tables

| Field | Value |
|---|---|
| Intent | Add `/induct-map` core skill (two-stage Warden: per-quest bounded apply + unified E2E Wave Warden), register in `Skills.core_skills`, and verify with skill tests |
| Kind | `code` |
| Lane | `standard` |
| Output | `skills/induct-map/SKILL.md`, `src/skills/skills.ml`, `test/skills.sh`, `test/unit/test_skills.ml` |
| Acceptance | `make check`, `bash test/skills.sh`, and `make check-full` all green |
| Depends on | `map.3 - map-skill-and-hooks` |

### In-between proposal disposition matrix (Stage A vs Stage B)

| Proposal kind | Stage A (in-between quests) | Stage B (E2E Wave Warden for human) |
|---|---|---|
| Small deterministic fix (`<= 2` files strictly inside quest's `owns` globs or tests) | Auto-apply on `quest/<q>`, verify `make check-full`, record `applied <sha> (wave-auto)` in `FEEDBACK.md` | Listed in audit table (with commit SHA) for visibility |
| Cross-repo `bp3` bug/feature (host mode) | File via `bp3 ticket add --to bp3`, record `ticket #<id>` in `FEEDBACK.md` | Summarized in Wave Warden report |
| Governance/protected files (`CONSTRAINTS.md`, `GRADING.md`, `AGENTS.md`, `CLAUDE.md`, `skills/*`) | NEVER auto-applied; mark `pending-owner` in `FEEDBACK.md` | Deduplicated into `<= 3` wave-level proposals for owner disposal |
| Outside quest's `owns` globs (including `shared_hotspots`) or multi-file / architectural | NEVER auto-applied (prevents parallel desk conflicts); mark `pending-owner` | Deduplicated into `<= 3` wave-level proposals for owner disposal |

### Trigger & near-miss matrix (to include in `skills/induct-map/SKILL.md`)

| Case | Fire |
|---|---|
| `/induct-map`, "start the next wave of the map", "run wave 1 in parallel", "induct the map" | `induct-map` |
| Planning, authoring, or editing `docs/maps/<slug>/map.json` | `map` |
| Running a single quest | `induct` / `induct-yolo` |
| Auditing one standalone quest | `warden` |
| Promoting finished quests onto `master` | owner runs `bp3 release <quest>` |

## Context & edge cases

- **Why `owns`-scoped in-between apply is safe for parallel desks:** Because `bp3 map wave` already proved every `launchable` quest in Wave 1 has disjoint `owns` globs, a per-quest Warden fix constrained strictly inside `q.owns` (and never touching `shared_hotspots` or governance files) cannot collide with a sibling quest's desk.
- **Sequential quest / cross-wave learning:** Between Wave 1 and Wave 2, the owner disposes the Stage B E2E Wave Warden's `<= 3` cross-cutting/harness proposals and promotes Wave 1 sequentially via `bp3 release`, so every approved harness fix is live on `master` before Wave 2 branches!
- **No-human rails inherited from `induct-yolo`:** Under `--yolo`, per-quest subagents inherit `induct-yolo` rails (`BP3_DECIDER=human-approved-llm-yolo` only on `human-gate` nodes, never `BP3_DECIDER=human`, never `resume`/`delete`/`bp3 release`/`git push`).
- **One wave per invocation:** `/induct-map` finishes Wave 1 through Stage B E2E Wave Warden and stops for the owner.
- **Core skill placement:** `"induct-map"` belongs in `Skills.core_skills` (installed user-globally for downstream repos like `predictor`), NOT in `dev_skills`.
