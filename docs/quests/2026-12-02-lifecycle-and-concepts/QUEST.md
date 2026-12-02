---
status: proposed
home_repo: bp3
date: 2026-12-02
bump: minor
lifecycle: alpha
ticket: 16
---

# Project Lifecycle, Blast-Radius Discipline, `backpack.json`, and Typed `docs/concepts.json`

## TL;DR

Migrate `backpack.toml` -> `backpack.json` (deleting ~180 LOC of custom TOML parsing and unifying every `bp3` spec on JSON), make explicit lifecycle (`alpha` | `beta` | `prod`, zero implicit defaults) first-class across `backpack.json`, `map.json`, `quest.json`, `bp3 config`, `bp3 q brief`, `bp3 map`, `bp3 release`, and `bp3` skills (`/quest`, `/map`, `/red-ink`, `/using-bp3`); gate `blast_radius` by effective stage (`alpha`: skip, `beta`: surfaces + backwards compat, `prod`: + rollback); soft-clamp pre-prod `major -> minor` releases (`W_PRE_PROD_MAJOR_CLAMPED`); and ship typed `docs/concepts.json` (schema v1) validated by `bp3 config` and `make lint` with zero new top-level CLI verbs.

## ELI5

Today, coding agents treat a 0-user alpha prototype like a live banking core — refusing clean renames to preserve fake backwards compatibility — and then treat a live prod repo too casually because nothing in `bp3` tells them what stage the code is in. Worse, `backpack.toml` was the only `.toml` file left in `bp3` (requiring two hand-rolled TOML parsers), and a repo's domain vocabulary lives in prose `CONCEPTS.md` files that drift and aren't machine-checked.

This quest unifies the root manifest onto `backpack.json`, gives every repo an explicit stage (`alpha`, `beta`, or `prod`, never silently defaulted), lets individual maps or quests override it (e.g., an `alpha` feature map inside a `prod` repo, paving the road to feature flags), requires a typed `blast_radius` section only once you leave `alpha`, keeps `alpha`/`beta` releases on `minor` bumps unless you explicitly pass `--bump major`, and replaces prose-only concept docs with typed `docs/concepts.json` read straight by `bp3 config`, cold graders, and skills.

## Terms

- `backpack.json` — committed repo-root JSON manifest (`Layout.manifest_file`, replacing `backpack.toml`), parsed with `Yojson.Safe` and `jq`, carrying `version`, `repo`, required `lifecycle`, optional `lifecycle_note`, and optional `grade`/`warden`/`release` objects.
- `lifecycle` — explicit stage enum: `"alpha" | "beta" | "prod"` (`Backpack.lifecycle = Alpha | Beta | Prod`). Required in `backpack.json` and on `bp3 init-repo --lifecycle`; zero implicit defaults.
  - `alpha` — cheapest code ("Wright Brothers bicycle shop"): free renames, hard rewrites, zero backwards-compat burden; `blast_radius` skipped; `bp3 release` soft-clamps `major -> minor`.
  - `beta` — self/friends dogfooding: rewrites still fine, no strict backwards compat, may keep a trailing version; `blast_radius` required (`surfaces` + `backwards_compat`); `bp3 release` soft-clamps `major -> minor`.
  - `prod` — live users or real capital: strict backwards compat, migrations, and rollback discipline; `blast_radius` required & emphasized (`surfaces` + `backwards_compat` + `rollback`); `bp3 release` honors `major` (`M+1.0.0`).
- `lifecycle_note` — optional 1-line cost-of-change note in `backpack.json`, surfaced alongside `lifecycle` in `bp3 config`, `bp3 q brief`, and `bp3 map r`.
- `effective_lifecycle` — resolved lifecycle with strict precedence `quest.json.lifecycle > map.json.lifecycle > backpack.json.lifecycle`, paired with `lifecycle_source` (`"quest" | "map" | "repo"`). Never silently defaults when unset.
- `blast_radius` — typed object in `quest.json` (`{surfaces: string[], backwards_compat: string, rollback?: string}`) and companion section in `QUEST.md`: skipped in `alpha`, required (`surfaces` + `backwards_compat`) in `beta`, required with non-empty `rollback` in `prod`.
- `W_PRE_PROD_MAJOR_CLAMPED` — warning code emitted by `bp3 release <quest>` and `bp3 release --map <slug>` when `effective_lifecycle` is `alpha` or `beta`, declared bump is `major`, and caller did not pass explicit `--bump major`; effective bump clamps to `minor`.
- `E_LIFECYCLE_MISSING` — error code emitted by `bp3 q c --file` (and `bp3 map check` when validating a quest) when neither `quest.json`, enclosing `map.json`, nor `backpack.json` supplies an explicit `lifecycle`.
- `E_INVALID_CONCEPTS` — error code emitted by `bp3 config` (exit `1`) when `docs/concepts.json` is malformed, violates schema v1, duplicates `lifecycle`, or disagrees with `backpack.json`'s `repo`.
- `docs/concepts.json` — optional committed schema-v1 JSON file (`Layout.concepts_file`) holding canonical repo `terms[]`, `namespaces[]`, and `invariants[]`. Never duplicates `lifecycle` (single source of truth stays in `backpack.json`).

## Blast radius (skipped — lifecycle: `alpha`)

Skipped per `alpha` lifecycle rules (`bp3` is in `alpha`, owner 2026-12-02: `"bp3 -> alpha"`). Existing host repos (e.g., `predictor`) swap `backpack.toml` -> `backpack.json` with explicit `"lifecycle"` once when upgrading; historical landed `quest.json` files stay readable and `docs/concepts.json` remains optional.

## Inputs

| Input | Source | Precedence / rule |
|---|---|---|
| Repo manifest, lifecycle & note | `backpack.json` (`lifecycle`, optional `lifecycle_note`, `grade`/`warden`/`release`) | Required whenever `backpack.json` exists; lowest in effective-lifecycle precedence |
| Map lifecycle override | `docs/maps/<slug>/map.json` (`lifecycle`, optional) | Overrides `backpack.json.lifecycle` for the map and its quests (e.g., `alpha` feature map in a `prod` repo) |
| Quest lifecycle override | `docs/quests/<slug>/quest.json` (`lifecycle`, optional) | Highest precedence: `quest > map > repo` |
| Quest blast radius | `docs/quests/<slug>/quest.json` (`blast_radius`, optional in `alpha`, required in `beta`/`prod`) | Validated by `Quest_spec.validate_for_lifecycle` on `bp3 q c --file`, `bp3 map check`, and forward-only `scripts/check-bump` |
| Repo vocabulary & invariants | `docs/concepts.json` (optional, schema `version: 1`) | Loaded read-only by `bp3 config`, linked by `bp3 q brief` from bound commit, validated by `scripts/check-concepts` |
| Init flag | `bp3 init-repo --lifecycle alpha\|beta\|prod [--lifecycle-note "..."]` | Required when creating `backpack.json`; zero default |
| Explicit release bump | `bp3 release ... --bump major\|minor\|patch\|none` | Explicit `--bump major` overrides pre-prod soft-clamp (e.g., cutting `v1.0.0` at `prod` launch) |

## Outputs

| Output | Shape |
|---|---|
| `bp3 config` JSON | `repo_config` (from `backpack.json` with `lifecycle` + `lifecycle_note`) plus `concepts` (parsed `docs/concepts.json` object or `null`); exit `1` `E_INVALID_CONFIG` or `E_INVALID_CONCEPTS` on invalid files |
| `bp3 q c --file` verdict | Refuses `E_LIFECYCLE_MISSING` (exit `1`) if unresolved, `E_AMBIGUOUS_MAP` if >1 non-canceled maps disagree, or `E_INVALID_SPEC` (exit `1`) if `blast_radius` violates stage rules; emits `lifecycle` + `lifecycle_source` on success |
| `bp3 q <q> n <n> brief` | Deterministically renders `Lifecycle: <stage> (source: <quest\|map\|repo>)` (+ note/posture), `Blast radius:` (when `beta`/`prod`), `Repo gate (backpack.json):`, and `docs/concepts.json` in `Read first:` strictly from bound `commit` |
| `bp3 map r\|check\|wave\|diagram` | Surfaces `effective_lifecycle` and `lifecycle_source` at map and quest level; `bp3 map check` fails (`E_INVALID_SPEC` / `E_LIFECYCLE_MISSING`) on `beta`/`prod` quests missing required `blast_radius` |
| `bp3 release <quest>\|--map <slug>` | Adds `lifecycle`, `lifecycle_source`, `declared_bump`, `bump`; soft-clamps `alpha`/`beta` declared `major -> minor` with `warnings: [W_PRE_PROD_MAJOR_CLAMPED]` unless explicit `--bump major` |
| `make lint` (`scripts/check-concepts`, `scripts/check-bump`) | Validates `docs/concepts.json` (when present, cross-checking `backpack.json` via `jq`) and forward-only `quest.json` lifecycle/`blast_radius` (`date > 2026-12-02`) |

## Acceptance gates (design trace)

```text
# 0. backpack.json replaces backpack.toml
$ test -f backpack.json && test ! -e backpack.toml   -> exit 0 (Yojson.Safe + jq everywhere)

# 1. Explicit lifecycle (no defaults)
$ bp3 init-repo                            -> exit 2, E_USAGE (--lifecycle alpha|beta|prod required)
$ bp3 init-repo --lifecycle alpha          -> exit 0, creates backpack.json (<=15 lines) with "lifecycle": "alpha"
$ bp3 config | jq '.repo_config.lifecycle' -> "alpha"

# 2. Typed docs/concepts.json (single source of truth)
$ ./scripts/check-concepts                 -> check-concepts: ok (validates bp3's own docs/concepts.json)
$ bp3 config | jq '.concepts.repo'         -> "bp3" (errors E_INVALID_CONCEPTS on drift or duplicate lifecycle key)

# 3. Scoped precedence (quest > map > repo) & blast_radius gating
$ bp3 q c --file beta-missing-br.json      -> exit 1, E_INVALID_SPEC (blast_radius required for beta)
$ bp3 q c --file prod-missing-rb.json      -> exit 1, E_INVALID_SPEC (blast_radius.rollback required for prod)
$ bp3 q c --file alpha-override.json       -> exit 0 (quest.lifecycle="alpha" overrides prod repo, skips blast_radius)
$ bp3 q <q> n <n> brief                    -> renders Lifecycle:, Blast radius:, and docs/concepts.json from bound commit

# 4. Pre-prod release soft-clamp + explicit override
$ bp3 release alpha-major-quest --dry-run                -> bump: "minor", warnings: [W_PRE_PROD_MAJOR_CLAMPED]
$ bp3 release beta-v1-launch --bump major --dry-run      -> bump: "major", tag: "v1.0.0", warnings: []
$ bp3 release prod-breaking-quest --dry-run              -> bump: "major", tag: "v2.0.0", warnings: []

# 5. Lifecycle-aware skills & docs
$ make check-full                          -> 100% green (all OCaml unit/QCheck2 + all suites + check-concepts + check-skills)
```

## Goal and why

Closes **Ticket #16** (`from_repo: predictor`, `to_repo: bp3`) and encodes the owner's lifecycle + blast-radius + JSON-manifest discipline (2026-12-02):
- `backpack.toml` was the sole `.toml` file left in `bp3`, requiring two custom TOML parsers while every other spec (`quest.json`, `map.json`, `docs/concepts.json`) is JSON; migrating to `backpack.json` in `alpha` deletes ~180 LOC and prepares cleanly for future nested feature flags.
- In `alpha`, refactors and renames are the cheapest they will ever be ("Wright Brothers bicycle shop"). Agents must stop inventing backwards-compat shackles.
- In `beta`, dogfooding with self/friends begins: rewrites are still fine, backwards compat is not mandatory, trailing versions may matter, and quests start tracking `blast_radius`.
- In `prod`, real users or capital are at risk: backwards compat, migrations, and rollback discipline are mandatory, and breaking changes bump `major`.
- A `prod` repo must still be able to launch a brand-new `alpha` feature map (or quest) without paying prod ceremony on unshipped code — laying the clean foundation for future feature-flag mapping.
- Replacing prose-only `CONCEPTS.md` with typed `docs/concepts.json` gives both LLMs and `bp3` CLI one machine-checked repo vocabulary with zero new CLI doors.

## Success picture

1. `backpack.json` replaces `backpack.toml` across `bp3` (`Yojson.Safe` + `jq`, zero hand-rolled TOML parsers).
2. Every `backpack.json` explicitly states `"lifecycle": "alpha" | "beta" | "prod"` (zero silent defaults anywhere in `bp3`).
3. `bp3` dogfoods `"lifecycle": "alpha"` in its own `backpack.json` and ships its own validated `docs/concepts.json`.
4. `bp3 q c --file`, `bp3 map check`, `bp3 q brief`, `bp3 map r|wave|diagram`, `bp3 release`, and `make lint` all honor `quest > map > repo` lifecycle resolution, stage-appropriate `blast_radius`, and pre-prod `major -> minor` soft-clamping.
5. `/quest`, `/map`, `/red-ink`, `/using-bp3`, and all core skills reference `backpack.json` and calibrate design/review/planning posture to effective lifecycle + `docs/concepts.json`.
6. `make check-full` passes 100% with zero new `CONSTRAINTS.md` languages, libraries, or top-level CLI surfaces.

## Scope

| In | Out |
|---|---|
| Migrate `backpack.toml` -> `backpack.json` (`Yojson.Safe`, `jq` in `scripts/receipt`, fixtures, skills/docs) | Editing `CONSTRAINTS.md` to remove `.toml` (optional future 1-line owner-signed cleanup) |
| Required `lifecycle` + optional `lifecycle_note` in `backpack.json` and `bp3 init-repo --lifecycle` | Runtime feature-flag SDKs or env flag evaluation (future quest once lifecycle settles) |
| Typed `docs/concepts.json` (schema v1), `src/quest/concepts.ml`, `bp3 config`, `scripts/check-concepts`, `bp3`'s own `docs/concepts.json` | New top-level `bp3 concepts` CLI verb (rejected to keep `CONSTRAINTS.md` surface lean) |
| Optional `lifecycle` override on `quest.json` and `map.json`; typed `blast_radius` on `quest.json`; `quest > map > repo` resolution | Retroactively rewriting historical landed `docs/quests/*/quest.json` files or retiring `QUEST.md` (separate future quest) |
| `bp3 q brief`, `bp3 map r\|check\|wave\|diagram`, and `bp3 release <quest>\|--map` lifecycle integration + `W_PRE_PROD_MAJOR_CLAMPED` | Editing `predictor`'s manifest or migrating `predictor`'s `docs/CONCEPTS.md` (done in `predictor` after `bp3` releases) |
| `bp3` skills (`skills/*/SKILL.md`), `AGENTS.md`/`CLAUDE.md`, `RELEASING.md`, `docs/designs/map-spec-v1.md` | `bp3-yap-skills` (`/code-reviewer`) — separate repo; file a follow-up ticket after landing |

## Human touchpoints

1. **Quest approval (before `/induct`):** Owner approved this quest spec (`bp3` lifecycle = `"alpha"`, `backpack.json` folded in as `manifest.1`, 2026-12-02).
2. **Release / promotion (after `/warden`):** Owner disposes Warden proposals and runs `BP3_DECIDER=human bp3 release 2026-12-02-lifecycle-and-concepts`.

Zero mid-build human-actor nodes required: all 6 nodes are pure OCaml, bash lint, skill markdown, and automated unit/fixture tests.

## Nodes

### Milestone: manifest

| Node | Kind | Lane | TL;DR | Record |
|---|---|---|---|---|
| `manifest.1 - backpack-json-migration` | `code` | `standard` | Replace `backpack.toml` with `backpack.json` (`Yojson.Safe` in `src/quest/backpack.ml`, `jq` in `scripts/receipt`, root manifest, OCaml/shell fixtures) | [NODE.md](nodes/node-manifest-1-backpack-json-migration/NODE.md) |

### Milestone: core

| Node | Kind | Lane | TL;DR | Record |
|---|---|---|---|---|
| `core.1 - backpack-lifecycle-and-init` | `code` | `standard` | Required `lifecycle` + optional `lifecycle_note` in `backpack.json`, required `--lifecycle` in `bp3 init-repo`, `bp3 config`, `bp3`'s `backpack.json` (`alpha`), completions & fixtures | [NODE.md](nodes/node-core-1-backpack-lifecycle-and-init/NODE.md) |

### Milestone: concepts

| Node | Kind | Lane | TL;DR | Record |
|---|---|---|---|---|
| `concepts.1 - typed-concepts-json-and-lint` | `code` | `standard` | Pure OCaml `Concepts` parser (`docs/concepts.json` v1), `bp3 config` integration (`E_INVALID_CONCEPTS`), `scripts/check-concepts` + `Makefile`/`check-gates`, and `bp3`'s own `docs/concepts.json` | [NODE.md](nodes/node-concepts-1-typed-concepts-json-and-lint/NODE.md) |

### Milestone: spec

| Node | Kind | Lane | TL;DR | Record |
|---|---|---|---|---|
| `spec.1 - quest-map-lifecycle-blast-radius-and-brief` | `code` | `standard` | `quest > map > repo` lifecycle resolution (zero defaults), stage-gated `blast_radius` in `quest.json` / `bp3 q c --file` / `bp3 map check` / forward-only `check-bump`, deterministic `Brief.render` + `bp3 map` rollups | [NODE.md](nodes/node-spec-1-quest-map-lifecycle-blast-radius-and-brief/NODE.md) |

### Milestone: release

| Node | Kind | Lane | TL;DR | Record |
|---|---|---|---|---|
| `release.1 - lifecycle-aware-semver-clamp` | `code` | `standard` | Pure `Release.resolve_bump` soft-clamping pre-prod `major -> minor` (`W_PRE_PROD_MAJOR_CLAMPED`) unless explicit `--bump major`, wired into `bp3 release <quest>` and `bp3 release --map` | [NODE.md](nodes/node-release-1-lifecycle-aware-semver-clamp/NODE.md) |

### Milestone: skills

| Node | Kind | Lane | TL;DR | Record |
|---|---|---|---|---|
| `skills.1 - lifecycle-and-concepts-skills` | `code` | `standard` | Migrate skill refs `backpack.toml` -> `backpack.json` and wire lifecycle + `blast_radius` + `docs/concepts.json` across `/quest`, `/map`, `/red-ink`, `/using-bp3` (+ `DEV_SKILLS`), `AGENTS.md`/`CLAUDE.md`, `RELEASING.md`, `map-spec-v1.md`, and `test/skills.sh` | [NODE.md](nodes/node-skills-1-lifecycle-and-concepts-skills/NODE.md) |

## Scorecard

| Metric | Target |
|---|---|
| `CONSTRAINTS.md` additions | `0` languages, `0` libraries, `0` new top-level CLI surfaces |
| Hand-rolled TOML parsers remaining | `0` (`src/quest/backpack.ml` uses `Yojson.Safe`; `scripts/receipt` uses `jq`) |
| `backpack.json` rendered length | `<= 15` lines (verified by QCheck2 in `test_backpack.ml`) |
| `make check-full` pass rate | `100%` (all OCaml unit/QCheck2 suites + all `test/suites.tsv` suites) |
| Silent lifecycle defaults | `0` (verified by negative tests across `Backpack.parse`, `bp3 init-repo`, `bp3 q c --file`, `bp3 map check`) |

## Risks and red chair

### Constraints pass (`CONSTRAINTS.md`)
- **Result:** Clean — **zero** new languages, libraries, or top-level CLI surfaces. Pure OCaml (`stdlib`, `yojson`, `unix`, `str`, `ounit2`, `qcheck-core`, `qcheck-ounit`) and Bash (`posix`, `jq`). Both `backpack.json` and `docs/concepts.json` use `.json` (already in `data ext`), and `.toml` stays untouched in `CONSTRAINTS.md` until an explicit removal sign-off.

### Common-sense pass (`CONTEXT.md`)
- Checked claims (`2026-11-19`, 13 days old, well inside the 90-day refresh window):
  - **Q2 Storage (Anthropic long-running harnesses):** Agents are less likely to inappropriately alter JSON than Markdown -> directly motivates unifying on `backpack.json` and replacing prose `CONCEPTS.md` with typed `docs/concepts.json`.
  - **Q5 Learning (Vercel / tinygrad):** Always-loaded context beats triggered skills, and invariants that must hold belong in lint/CLI, not prose -> directly motivates putting lifecycle + `blast_radius` + `docs/concepts.json` in `bp3 q brief`, `bp3 config`, `bp3 q c --file`, `bp3 map check`, `bp3 release`, and `make lint` rather than skills alone.

### Adversarial red-chair pass (design + source prompt/Ticket #16)
Every critical/major concern was settled directly in the design before drafting:

| Severity | Attack | Settlement |
|---|---|---|
| **Major** | Deleting `backpack.toml` in `manifest.1` while `skills/*/SKILL.md` edits wait for `skills.1` could trip `test/skills.sh` lines 20 & 28 in `make check-full`. | `manifest.1` switches `test/skills.sh` line 20 to `test -f "$repo/backpack.json"` while keeping line 28 (`grep backpack.toml` on `skills/$core/SKILL.md`) intact until `skills.1` updates all skills and line 28 atomically. Every intermediate commit passes `make check-full`. |
| **Major** | Requiring `blast_radius` inside `Quest_spec.parse_string` breaks parsing historical landed `quest.json` files and sibling quests framed earlier on `2026-12-02` (e.g. `2026-12-02-statusline-red-ink-and-maps`). | Split pure parsing (`Quest_spec.parse_string`, optional `lifecycle`/`blast_radius`) from lifecycle enforcement (`Quest_spec.validate_for_lifecycle`), invoked at `bp3 q c --file`, `bp3 map check`, and forward-only `scripts/check-bump` (`date > 2026-12-02`). Settled in `spec.1`. |
| **Major** | Reading live disk `docs/maps/*/map.json` inside `Brief.inputs` would break `Brief.is_verbatim` determinism when `metrics scrape` re-renders an old bound commit later. | `Brief.inputs` reads `backpack.json`, `docs/maps/*/map.json` (via `git ls-tree` + `git_show`), `quest.json`, and `docs/concepts.json` strictly from the bound `commit` tree. Settled in `spec.1`. |
| **Major** | Ticket #16 originally proposed storing `lifecycle` inside both `backpack.json` and `CONCEPTS.json`, guaranteeing drift and colliding with scoped map/quest overrides. | `backpack.json` is the sole repo-level source of truth for `lifecycle`; `Concepts.parse_string` and `scripts/check-concepts` explicitly reject a `lifecycle` key in `docs/concepts.json`, and `bp3 config` composes both into one verdict. Settled in `concepts.1`. |
| **Major** | Uninitialized repos without `backpack.json` are allowed on read-only commands (`W_NO_REPO_CONFIG`), which could clash with "no silent defaults". | Zero silent defaults everywhere: existing `backpack.json` without `lifecycle` -> `E_INVALID_CONFIG`; `bp3 init-repo` without `--lifecycle` -> `E_USAGE`; `bp3 q c --file` with unresolved lifecycle -> `E_LIFECYCLE_MISSING`; read-only `bp3 config` / `bp3 map r` / `bp3 release` without `backpack.json` report `lifecycle: null` + `W_NO_REPO_CONFIG` (never inventing `"alpha"` or `"beta"`). Settled in `core.1`, `spec.1`, `release.1`. |
| **Major** | Ticket #16 mentions `/code-reviewer`, which lives in `bp3-yap-skills`, not `bp3`. | Explicitly scoped out of this repo to avoid cross-repo side effects; file a clean follow-up ticket to `bp3-yap-skills` after landing. |

## Open questions

None — all design decisions settled (`bp3` lifecycle = `"alpha"`, `backpack.json` folded in as `manifest.1`, owner 2026-12-02).

## Node diagram

```text
[manifest.1] backpack-json-migration
    |
    v
[core.1] backpack-lifecycle-and-init
    |
    v
[concepts.1] typed-concepts-json-and-lint
    |
    v
[spec.1] quest-map-lifecycle-blast-radius-and-brief
    |
    v
[release.1] lifecycle-aware-semver-clamp
    |
    v
[skills.1] lifecycle-and-concepts-skills
```
