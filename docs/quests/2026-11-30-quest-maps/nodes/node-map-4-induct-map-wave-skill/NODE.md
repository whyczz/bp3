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
Author the dedicated `/induct-map` core skill (`skills/induct-map/SKILL.md`) to start one verified ready wave of a map across isolated quest desks with **two-stage Warden**: run per-quest `/warden` and apply bounded, `owns`-scoped proposals in-between quests, then run **one unified E2E Wave Warden** at the end for the human (deduplicated `<= 3` wave-level proposals, `bp3 release --dry-run`, and sequential `bp3 release` commands — never auto-promoting). Register `"induct-map"` in `Skills.core_skills` (`src/skills/skills.ml`) and update `test/skills.sh` and `test/unit/test_skills.ml`.

## Acceptance gates

### Design trace

1. Author `skills/induct-map/SKILL.md` (valid YAML frontmatter `name: induct-map`, single-sentence `description`, concise house shape):
   - Accepts `/induct-map [<map-slug>] [--yolo] [budget]`.
   - **Step 1 (hard gate):** run `bp3 map wave [<map-slug>]`. If `ok == false` (any `E_OWNS_OVERLAP`, `E_CYCLE`, `E_INVALID_SPEC`, etc.), STOP immediately and report the errors — never launch an unchecked or colliding wave.
   - **Step 2 (empty launchable):** if `launchable == []`, report `in_flight`, `waiting_promotion` (with exact `bp3 release <slug>` commands), `manual_ready`, and `needs_framing`, then stop.
   - **Step 3 (owner confirm unless `--yolo`):** show the exact `launchable` wave quests, `manual_ready` exclusions, and `needs_framing` skips; proceed on confirm (or directly under `--yolo`).
   - **Step 4 (serial desk prepare — zero git worktree lock race):** for each quest `q` in `launchable`, run `bp3 harness desk prepare <q>` **serially** in the coordinator BEFORE spawning subagents, capturing each quest's isolated desk path.
   - **Step 5 (parallel wave fan-out + Stage A per-quest Warden & bounded in-between apply):** spawn one fresh subagent (`invoke_subagent`) per quest in `launchable`, each scoped strictly to its prepared desk path:
     - Run `/induct-yolo <q> [budget]` (or `/induct <q>` if single-quest interactive) until `goal_fin` or parked.
     - On `goal_fin`, run **Stage A per-quest `/warden <q>`** inside that quest's desk: diligence gate, `bp3 warden <q>`, `demo/demo.sh`, `FEEDBACK.md`, `<= 3` ranked proposals.
     - **Bounded in-between proposal application:**
       - *Auto-apply inside `quest/<q>` desk* ONLY when a proposal is small (`<= 2` files), deterministic, **strictly inside `<q>`'s own `owns` globs or tests** (never touching another wave quest's files or protected governance files), verified with `make check-full`, committed cleanly on `quest/<q>`, and recorded in `FEEDBACK.md` as `applied <sha> (wave-auto)`.
       - *Cross-repo `bp3` bugs/features (host mode):* file immediately via `bp3 ticket add --to bp3 ...` and record `ticket #<id>` in `FEEDBACK.md`.
       - *Strictly park for the end-of-wave human E2E Warden* (`pending-owner` in `FEEDBACK.md`): any edit to protected/governance files (`CONSTRAINTS.md`, `GRADING.md`, `AGENTS.md`, `CLAUDE.md`, `skills/*`), any file outside `<q>`'s `owns` globs (including `shared_hotspots`), or any multi-file / architectural change.
   - **Step 6 (reactive wait, no polling):** wait for all wave subagents to finish and report back.
   - **Step 7 (Stage B — one unified E2E Wave Warden for the human):** re-read `bp3 map r [<slug>]`, `bp3 map wave [<slug>]`, `bp3 map check [<slug>]`, and `bp3 harness desk list` (never memory), run `bp3 release <q> --dry-run` for each `ready_to_promote` quest, and present ONE unified **E2E Wave Warden Report**:
     - Per-quest table: outcome (`ready_to_promote` / `blocked` / `active` / `parked`), diligence gate, `bp3 warden` counts, `yolo_approvals`, `demo.sh` result, and in-between `applied <sha> (wave-auto)` + filed tickets
     - `manual_ready` and `needs_framing` quests untouched by the wave
     - **At most 3 deduplicated wave-level proposals** (merging parked `pending-owner` / cross-cutting / governance proposals across all quests in the wave) for a single owner disposal pass
     - Exact sequential promotion commands (`bp3 release <q1>`, `bp3 release <q2>`, ...) for the owner (iron rule: **never** set `BP3_DECIDER=human`, **never** promote or push, **never** auto-start Wave 2)
     - `next_wave_preview` unlocked once Wave 1 is promoted.
2. Add `"induct-map"` to `Skills.core_skills` in `src/skills/skills.ml`.
3. Update `test/skills.sh` (`core` list + assertions checking `skills/induct-map/SKILL.md` enforces `bp3 map wave`, serial `bp3 harness desk prepare`, Stage A per-quest `/warden` + `owns`-scoped in-between proposal apply rail, Stage B unified E2E Wave Warden report, `manual_ready` exclusion, and no auto-promote) and verify `test/unit/test_skills.ml`.
4. Run `./scripts/check-skills`, `make check`, `bash test/skills.sh`, and `make check-full` -> 100% green.

### Runnable goal block

- **Objective:** `/induct-map` ships as a validated `bp3` core skill installed user-globally across all harnesses, enforcing `bp3 map wave` gating, serial desk preparation, parallel per-quest subagents with Stage A per-quest `/warden` + `owns`-scoped in-between proposal application, Stage B single E2E Wave Warden report for the human, manual-quest exclusion, and owner-gated promotion reporting.
- **Prove by:**
  - `./scripts/check-skills skills .pi/skills .agents/skills .claude/skills`
  - `make check` (`dune test` including `test_skills.ml` `core_skills` XOR `dev_skills` check)
  - `bash test/skills.sh`
  - `make check-full`
- **Done when:** `skills/induct-map/SKILL.md` passes `check-skills`, `Skills.core_skills` includes `"induct-map"`, `test/skills.sh` verifies global install and all wave/warden safety rails, and `make check-full` passes 100%.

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
