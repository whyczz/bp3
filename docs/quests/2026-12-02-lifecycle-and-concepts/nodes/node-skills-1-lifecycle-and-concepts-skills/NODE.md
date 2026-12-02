---
node: skills.1
---

# skills.1 - lifecycle-and-concepts-skills

## TL;DR

Migrate all core and dev skill references from `backpack.toml` to `backpack.json`, wire lifecycle (`alpha | beta | prod`), `blast_radius`, `W_PRE_PROD_MAJOR_CLAMPED`, and `docs/concepts.json` into `/quest`, `/map`, `/red-ink`, and `/using-bp3` (re-rendering repo-local `DEV_SKILLS`), sync `AGENTS.md`, `CLAUDE.md` (byte-identical), `RELEASING.md`, and `docs/designs/map-spec-v1.md`, and update `test/skills.sh` (including line 28 `backpack.json` check).

## Acceptance gates

Design trace:

```text
$ ./scripts/check-skills skills .pi/skills .agents/skills .claude/skills  # -> exit 0
$ cmp -s AGENTS.md CLAUDE.md                                               # -> exit 0 (byte-identical)
$ ./test/skills.sh                                                         # -> exit 0 (asserts lifecycle, blast_radius, docs/concepts.json, W_PRE_PROD_MAJOR_CLAMPED)
$ make check-full                                                          # -> exit 0
```

Runnable goal block:
- **objective:** Make `/quest`, `/map`, `/red-ink`, `/using-bp3`, and repo guides fully aware of explicit lifecycle, stage-gated `blast_radius`, pre-prod semver clamping, and `docs/concepts.json`.
- **prove by:** `make check-full`; `./scripts/check-skills skills .pi/skills .agents/skills .claude/skills`; `cmp -s AGENTS.md CLAUDE.md`; `./test/skills.sh`.
- **done when:** `make check-full` exits `0`, `AGENTS.md` and `CLAUDE.md` are byte-identical, repo-local `DEV_SKILLS` renders match `skills/using-bp3/SKILL.md`, and `test/skills.sh` pins the new lifecycle, `blast_radius`, and `docs/concepts.json` rules across all updated skills and docs.

## Diagram

```text
bp3 config (lifecycle + docs/concepts.json)
        |
        +---> /quest    (Step 2 ground + quest.json lifecycle/blast_radius gate: alpha skip, beta req, prod +rollback)
        +---> /map      (map.json optional lifecycle override for alpha feature maps + bp3 map check blast_radius gate)
        +---> /red-ink  (Round 1 Observe calibrates refactor appetite vs compat/migration rigor to effective lifecycle)
        +---> /using-bp3 + AGENTS.md/CLAUDE.md + RELEASING.md + map-spec-v1.md
```

## Pseudocode

```python
def calibrate_posture(lifecycle: Lifecycle) -> Posture:
    match lifecycle:
        case "alpha":
            return Posture(rewrites="encourage", blast_radius="skip", release_major="clamp_to_minor")
        case "beta":
            return Posture(rewrites="allowed", blast_radius="surfaces + backwards_compat", release_major="clamp_to_minor")
        case "prod":
            return Posture(rewrites="guarded", blast_radius="surfaces + backwards_compat + rollback", release_major="major")
```

## Tables

| Field | Value |
|---|---|
| Intent | Update all relevant `bp3` skills, `DEV_SKILLS` renders, repo guides, and `test/skills.sh` for lifecycle, `blast_radius`, and `docs/concepts.json`. |
| Kind | `code` |
| Lane | `standard` |
| Output | `skills/*/SKILL.md`, `.{agents,claude,pi}/skills/using-bp3/SKILL.md`, `AGENTS.md`, `CLAUDE.md`, `RELEASING.md`, `docs/designs/map-spec-v1.md`, `test/skills.sh` |
| Acceptance | `make check-full`, `check-skills`, `cmp -s AGENTS.md CLAUDE.md`, and `test/skills.sh` all pass. |
| Depends on | `release.1 - lifecycle-aware-semver-clamp` |

## Prose

- **Skill updates:**
  - `skills/quest/SKILL.md`: Step 2 reads `bp3 config` (`lifecycle` + `docs/concepts.json`); Step 5 requires `blast_radius` in `quest.json` + `QUEST.md` for `beta` (`surfaces` + `backwards_compat`) and `prod` (`+ rollback`), explicitly skipping it for `alpha`; documents `quest > map > repo` lifecycle precedence and zero implicit defaults.
  - `skills/map/SKILL.md`: Adds optional root `"lifecycle": "alpha" | "beta" | "prod"` to Schema v1 (e.g. an `alpha` feature map inside a `prod` repo, paving the road to feature flags), notes `bp3 map check` enforcing quest `blast_radius` under resolved lifecycle, and shows effective lifecycle in Wave 1 handoff.
  - `skills/red-ink/SKILL.md`: Round 1 Observe reads `bp3 config` (`lifecycle` + `docs/concepts.json`) and states the effective lifecycle posture up front so `alpha` reviews push for bold rewrites/clean names instead of backwards-compat ceremony, `beta` weighs blast radius & trailing versions, and `prod` drills into compat, migrations, and rollback.
  - `skills/using-bp3/SKILL.md`: Documents `bp3 init-repo --lifecycle alpha|beta|prod`, explicit `lifecycle` / `blast_radius`, `docs/concepts.json`, and `W_PRE_PROD_MAJOR_CLAMPED`. Re-render repo-local `.{agents,claude,pi}/skills/using-bp3/SKILL.md` using isolated temp `BP3_GLOBAL_HOME`, `BP3_COMPLETIONS_DIR`, and `BP3_DB` so host `~/.gemini` / `~/.claude` files are untouched before release.
- **Guide & doc sync:** Update `AGENTS.md` and `CLAUDE.md` identically (`cmp -s` verified), `RELEASING.md` (document pre-prod soft-clamp `W_PRE_PROD_MAJOR_CLAMPED` + explicit `--bump major` override), and `docs/designs/map-spec-v1.md` (document root `lifecycle` field and quest `blast_radius` check).
- **Out of scope:** `/code-reviewer` lives in `bp3-yap-skills` (separate repo); never edit files outside this repo.
