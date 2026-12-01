---
status: proposed
home_repo: bp3
date: 2026-11-30
bump: minor
---

# quest-maps: first-class multi-quest chains (`human-actor`, `bp3 map`, `bp3 release --map`, `/map`, and `induct` umbrella)

TL;DR
Ship `--kind human-actor` (irreducible physical/AV/secret actions strictly requiring `BP3_DECIDER=human`), first-class JSON-only multi-quest **Maps** at `docs/maps/<slug>/map.json` (`version: 1`, `status: proposed|active|landed|canceled`, `overlap_files`, zero duplicated live state, canonical spec at [docs/designs/map-spec-v1.md](../../designs/map-spec-v1.md)), pure OCaml engine (`src/map/`, `bp3_map`), read-only top-level `bp3 map list|ls|r|read|diagram|check|wave` with `map/<slug>` integration desk primitives (`desk prepare --map` / `--base`), atomic `bp3 release --map <slug> [--partial]`, dedicated `/map` core skill, and the 6-skill `induct` umbrella (`induct`/`induct-yolo` thin routers -> `induct-quest{,-yolo}` / `induct-map{,-yolo}` running strictly 1 wave at a time onto `map/<slug>` with two-stage Warden).

ELI5
`bp3` already schedules nodes inside a single quest, but when a release spans 8 quests across 4 parallel tracks (like `predictor`'s post-v0.5.0 roadmap), humans had to maintain a hand-edited `docs/ROADMAP.md`, eyeball which quests could run in parallel without editing the same files, and manually manage worktrees and releases. A **Map** turns that roadmap into one validated JSON file (`docs/maps/<slug>/map.json`) with inline `context`; `bp3 map` computes live quest status, safe parallel waves, ASCII/Mermaid diagrams, and same-wave file-ownership collisions straight from real repo state; `/induct` and `/induct-yolo` route cleanly to run one wave at a time onto a `map/<slug>` branch (with Stage A per-quest Warden and Stage B unified E2E Wave Warden); and `bp3 release --map <slug>` promotes `map/<slug>` atomically onto `master`.

## Context

Origin: Ticket `#15` (`from_repo: predictor`, `to_repo: bp3`, claimed `2026-11-30`) — *"First-class quest chains ('map'): DAG of quests, parallel waves, and conflict checks."*

Canonical specification: [docs/designs/map-spec-v1.md](../../designs/map-spec-v1.md) (full `map.json` v1 schema, status derivation, glob rules, `overlap_files`, CLI exit codes, `bp3 release --map`, and `ROADMAP.md` -> `map.json` migration guide for `predictor`).

Reference example audited on `2026-11-30`: `predictor` commit `e8b1280:docs/ROADMAP.md` (4 tracks, 8 proposed quests including 1 manual Mac mini bring-up quest `1.0`, 6 frozen icebox entries with promotion triggers, explicit `Primary Owned Surface` matrix, and shared landing-time files resolved sequentially on merge).

Icebox consulted during `/red-ink`: [docs/icebox/2026-11-18-yolo-mode.md](../../icebox/2026-11-18-yolo-mode.md), [docs/icebox/2026-11-17-mini-warden-run-budgets.md](../../icebox/2026-11-17-mini-warden-run-budgets.md). Deferred to icebox during `/red-ink`: [docs/icebox/2026-11-30-dynamic-map-relaxing.md](../../icebox/2026-11-30-dynamic-map-relaxing.md).

### `/red-ink` Decision Record (settled 2026-11-30 – 2026-12-01)

| Round | Topic | Before -> After |
|---|---|---|
| Framing | Map layout & surface | Flat/ambiguous -> `docs/maps/<slug>/map.json` (JSON-only with inline `tldr` + `context`); top-level `bp3 map` signed for `CONSTRAINTS.md` (`"yep go with the rec"`). |
| Shape R1 | Map -> `master` promotion | Ad-hoc `bp3 release --commit <map_tip>` (left quest ledgers & `QUEST.md` unpromoted) -> first-class **`bp3 release --map <slug>`** (CAS merge `map/<slug>` -> `master`, flips `QUEST.md` + `map.json` to `landed`, records ledger `promote`, tags, deletes `map/<slug>` desk & branch). |
| Shape R1 | Partial failure inside wave | Unspecified -> **park blocked track, keep independent tracks moving** (blocked + `starved` surfaced in Stage B E2E Wave Warden). |
| Shape R2–R3 | Wave execution & spend brake | Multi-wave `--all-waves` loop -> **always one wave at a time** onto `map/<slug>` (batch wave barrier; re-invoke for next wave; dynamic Dijkstra/Kahn relaxing frozen to `docs/icebox/2026-11-30-dynamic-map-relaxing.md`). |
| Output R1 | Verb aliases (`expert-cli`) | Single spelling -> **`list\|ls`**, **`r\|read`**, `diagram`, `check`, `wave` (both aliases tested). |
| Output R1 | Partial map release | Unspecified -> **`E_MAP_INCOMPLETE` (exit 1)** when non-icebox/non-canceled quests remain unfinished, unless **`--partial`** is passed (always allows frozen `icebox` & `canceled`). |
| Output R1 | Map semver bump | Unspecified -> **auto max bump** across promoted `landed_in_map` quests (`major > minor > patch > none`, default `minor`), overridable via `--bump`. |
| Inputs R1 | Missing explicit `--branch` & reserved slugs | Unspecified -> explicit `--branch <ref>` fails loud **`E_NOT_FOUND` (exit 2)**; `map.id` & `quest.slug` reject `bp3 map` verbs. |
| Data & State R1–R2 | Map `status` vocabulary | `"active" \| "archived"` -> exact `QUEST.md` vocabulary **`"proposed" \| "active" \| "landed" \| "canceled"`** (full `bp3 release --map` flips `"active"` -> `"landed"`; `--partial` keeps `"active"`). |
| Data & State R3 | Human actions vs. judgment calls | Only `human-gate` + `manual: true` -> added **`--kind human-actor`** enforced in OCaml (`E_HUMAN_REQUIRED` on yolo, manual owner checkoff via `BP3_DECIDER=human e approve`, Warden `planned_gates` with `0` `human_steer`); `human-gate` keeps `human-approved-llm-yolo` under yolo. |
| Names R1 | Shared landing-time files field | `shared_hotspots` -> **`overlap_files`** everywhere (JSON, OCaml, docs). |
| Plan & Closing Red Chair | Node split & `map.3` safety | 4 nodes -> **6 clean nodes** (`map.0` `human-actor`, `map.1` pure `bp3_map`, `map.2` CLI/desks/live-join, `map.3` `bp3 release --map` reading `map.json` from `map/<slug>` + checking clean map desk, `map.4` `/map` skill, `map.5` 6-skill `induct` umbrella). |

## Terms

- **Map (`docs/maps/<slug>/map.json`)**: Version-1 declarative JSON file describing a multi-quest DAG (`id`, `title`, `tldr`, `context`, `refs`, `status`, `overlap_files`, `tracks`, `quests`). Never stores live quest/node status.
- **Track**: Named logical lane inside a map (`id`, `title`, `context`).
- **Derived quest status**: Live read-time status computed by `Quest_map_io`: `landed | landed_in_map | ready_to_promote | active | blocked | proposed | planned | icebox | canceled`.
- **`landed_in_map`**: Quest whose `bp3 q` rollup is `landed` and whose landed node commits (if any) are ancestors of `map/<slug>`; unlocks the next wave on `map/<slug>` without touching `master`.
- **Wave (`waves`)**: One Kahn/topological parallel layer of unfinished runnable quests (`active`, `ready_to_promote`, `proposed`, `planned`).
- **`overlap_files`**: Map-level list of known shared landing-time files/globs (e.g. `README.md`, `cli.ml`, `test/suites.tsv`) excluded from same-wave `E_OWNS_OVERLAP` errors.
- **`human-gate` vs. `human-actor`**: `human-gate` is a judgment/design choice (LLM may approve via `BP3_DECIDER=human-approved-llm-yolo` under yolo); `human-actor` is an irreducible physical/AV/secret/money action strictly requiring `BP3_DECIDER=human` (`E_HUMAN_REQUIRED` on yolo).
- **`bp3_map` (`Quest_map`, `Quest_map_io`)**: New OCaml library under `src/map/` (`Quest_map` avoids shadowing `Stdlib.Map`), with a one-way dependency on `bp3_quest`.

## Inputs

| Input | Source | Precedence / Notes |
|---|---|---|
| `docs/maps/<slug>/map.json` | `Gitx.current_root ()` (or `map/<slug>` during `bp3 release --map`) | Single authored source of truth (schema in [docs/designs/map-spec-v1.md](../../designs/map-spec-v1.md)). |
| `<slug>` positional arg | `bp3 map r\|read\|diagram\|check\|wave [<slug>]` | Explicit `<slug>` wins; omitted auto-selects sole `"status": "active"` map (`E_AMBIGUOUS_MAP` exit `2` if `>1`, `E_NOT_FOUND` exit `2` if `0`). |
| `--branch <ref>` | `bp3 map r\|read\|diagram\|check\|wave` | Explicit `<ref>` fails loud (`E_NOT_FOUND` exit `2`) if missing; omitted auto-detects `refs/heads/map/<slug>`. |
| `--base <ref>` | `bp3 harness desk prepare --quest\|--map` | Explicit `<ref>` fails loud (`E_NOT_FOUND`) if unresolvable; omitted defaults to `HEAD`. |
| `--partial`, `--bump`, `--dry-run`, `--no-gh` | `bp3 release --map <slug>` | Requires `BP3_DECIDER=human` (non-dry-run); `--map` is mutually exclusive with `<quest>` / `--commit`. |
| `--kind human-actor` | `bp3 q <quest> c <node>` / `quest.json` | Strictly requires `BP3_DECIDER=human` on `e approve`. |

## Outputs

| Output | Shape |
|---|---|
| `docs/designs/map-spec-v1.md` | Canonical schema-v1 specification & `ROADMAP.md` migration guide. |
| `bp3 map list\|ls [--format json\|table]` | `{"ok":true,"maps":[...]}` (exit `0`). |
| `bp3 map r\|read [<slug>] [--branch <ref>] [--format json\|table]` | Live rollup JSON (`map`, `tracks`, `quests`, `waves`, `ready`, `in_flight`, `ready_to_promote`, `landed_in_map`, `landed`, `canceled`, `starved`, `icebox`, `warnings`; exit `0`). |
| `bp3 map diagram [<slug>] [--branch <ref>] [--format ascii\|mermaid\|json]` | Generated multi-quest DAG diagram with live statuses, tracks, waves, starved notes, icebox triggers (exit `0`). |
| `bp3 map check [<slug>] [--branch <ref>] [--format json\|table]` | `{"ok":bool,"map":slug,"errors":[...],"warnings":[...],"waves":[...]}` (exit `0` clean, `1` errors, `2` usage/not-found/ambiguous). |
| `bp3 map wave [<slug>] [--branch <ref>] [--format json\|table]` | Hard-gated Wave 1 launch plan (`launchable`, `manual_ready`, `in_flight`, `needs_framing`, `waiting_promotion`, `landed_in_map`, `next_wave_preview`; exit `0` clean, `1` check errors). |
| `bp3 release --map <slug> [--partial]` | Atomic CAS release verdict (`mode: "map"`, `promoted_quests`, `map_branch_deleted`, semver tag; exit `0` ok, `1` refusal, `2` usage/not-found). |
| Core skills (`/map`, 6-skill `induct` umbrella) | `map`, `induct`, `induct-yolo`, `induct-quest`, `induct-quest-yolo`, `induct-map`, `induct-map-yolo` in `Skills.core_skills`, installed user-globally across all 5 harnesses. |

## Acceptance gates (design trace)

1. **Human-actor enforcement:** `bp3 q demo c gate-av --kind human-actor` -> `BP3_DECIDER=human-approved-llm-yolo bp3 q demo n gate-av e approve` fails `E_HUMAN_REQUIRED`; `BP3_DECIDER=human` succeeds -> `bp3 warden demo` reports it in `planned_gates` (`0` `human_steer`).
2. **Map branch & Wave 1:** `bp3 harness desk prepare --map demo` creates `map/demo` off `master`; `bp3 map wave` exits `0` with `launchable = [q-a, q-b]`, `manual_ready = [q-manual]`, `next_wave_preview = [q-c]`; adding a conflicting path outside `overlap_files` makes `check` and `wave` exit `1` (`E_OWNS_OVERLAP`).
3. **Wave chaining on `map/demo`:** `q-a` and `q-b` branch via `--quest <q> --base map/demo`, land nodes, and `git merge --no-ff` into `map/demo` -> `bp3 map r` flips both to `landed_in_map` and unlocks `q-c` into Wave 1 `launchable` (`master` untouched!).
4. **Atomic map release:** `bp3 release --map demo` refuses `E_MAP_INCOMPLETE` while `q-c` is `proposed`; `bp3 release --map demo --partial` lands `q-a`/`q-b` onto `master` keeping `map/demo` & `map.json` `active`; once `q-c` merges into `map/demo`, full `BP3_DECIDER=human bp3 release --map demo` flips all promoted `QUEST.md`s + `map.json` to `landed`, appends ledger `promote` edges, tags max semver bump, and deletes `map/demo` desk & branch.
5. **Skills & full gate:** All 12 core skills (including `map` and the 6-skill `induct` umbrella) pass `./scripts/check-skills`, install globally via `bp3 skills install`, and `make check-full` passes 100%.

## Goal and why

- **Goal:** Give `bp3` repos first-class multi-quest Maps (`bp3 map`, `bp3 release --map`, `docs/designs/map-spec-v1.md`, `/map`, and the 6-skill `induct` umbrella) plus OCaml-enforced `--kind human-actor` so multi-track roadmaps like `predictor`'s migrate off hand-maintained prose and execute verified parallel waves safely one wave at a time onto `map/<slug>`.
- **Why now:** `predictor` already has an 8-quest, 4-track roadmap (including a 4-node hardware/AV bring-up quest `1.0 mini-remote-ops`) ready to migrate onto `docs/maps/<slug>/map.json`.

## Success picture

- `--kind human-actor` is enforced in `bp3 q`, `Quest_spec`, and `Warden`.
- `bp3 map list|ls|r|read|diagram|check|wave`, `bp3 harness desk prepare --map/--base`, and `bp3 release --map [--partial]` ship in the single compiled `bp3` binary with zero new libraries.
- `/map` and the 6-skill `induct` umbrella ship in `Skills.core_skills` with crisp `/quest` & `using-bp3` hooks.
- `make check` and `make check-full` pass 100% including OUnit2 + QCheck2 tests (`test_map.ml`, `test_release.ml`) and fixture suite `test/map.sh`.

## Scope

| In | Out |
|---|---|
| `--kind human-actor` across `bp3 q`, `Quest_spec`, `Warden`, completions, skills | Changing `human-gate`'s existing `human-approved-llm-yolo` contract |
| `docs/designs/map-spec-v1.md` + `docs/maps/<slug>/map.json` schema v1 (`proposed\|active\|landed\|canceled`, `overlap_files`) | Required `MAP.md` prose file |
| Pure OCaml `bp3_map` (`Quest_map`) + read-only `Quest_map_io` + `bp3 map list\|ls\|r\|read\|diagram\|check\|wave` | Mutator CLI (`bp3 map c/u/d`), SQLite map tables, or map state branches |
| `bp3 harness desk prepare --map <slug> [--base <ref>]` + `--quest <q> --base <ref>` + `bp3 release --map <slug> [--partial]` | Multi-wave unattended `--all-waves` looping (always 1 wave at a time in v1) |
| `/map` core skill + 6-skill `induct` umbrella (`induct{,-yolo}`, `induct-quest{,-yolo}`, `induct-map{,-yolo}`) + `/quest` & `using-bp3` hooks | Dynamic Dijkstra/Kahn quest-by-quest relaxing (frozen in [docs/icebox/2026-11-30-dynamic-map-relaxing.md](../../icebox/2026-11-30-dynamic-map-relaxing.md)) |

## Human touchpoints

None during build. Owner signed off `CONSTRAINTS.md` surface (`bp3 map`), layout (`docs/maps/<slug>/map.json`), `human-actor`, `bp3 release --map`, `overlap_files`, 1-wave-at-a-time rhythm, and 6-skill `induct` umbrella during `/red-ink` (2026-11-30 – 2026-12-01). Owner promotes the landed quest via `bp3 release` and closes Ticket `#15`.

## Nodes

### Milestone: map

| Node | Display name | Kind | Lane | Depends on | Summary | Record |
|---|---|---|---|---|---|---|
| `node-map-0-human-actor-kind` | `map.0 - human-actor-kind` | `code` | `standard` | none | Add `Store.Human_actor` (`"human-actor"`): strictly requires `BP3_DECIDER=human`, refuses `human-approved-llm-yolo` (`E_HUMAN_REQUIRED`), Warden `planned_gates` (`0` `human_steer`), completions, unit + `g.sh` tests | [NODE.md](nodes/node-map-0-human-actor-kind/NODE.md) |
| `node-map-1-core-map-engine` | `map.1 - core-map-engine` | `code` | `standard` | none | Pure `bp3_map` library (`src/map/quest_map.ml`): schema v1 (`proposed\|active\|landed\|canceled`, `manual`, `overlap_files`), reserved map-verb slugs, glob DP, cycles, `evaluate` (`landed_in_map`), `check`, `wave_plan`, `rewrite_map_status_json`, ASCII/Mermaid/table renderers, OUnit2 + QCheck2 tests | [NODE.md](nodes/node-map-1-core-map-engine/NODE.md) |
| `node-map-2-cli-desks-and-live-join` | `map.2 - cli-desks-and-live-join` | `code` | `standard` | `map.0`, `map.1` | `desk prepare --map` & `--base` (`layout.ml`, `worktree.ml`), read-only `src/map/quest_map_io.ml`, `bp3 map list\|ls\|r\|read\|diagram\|check\|wave`, `CONSTRAINTS.md` sign-off (`--allow-protected`), `AGENTS.md`, `completions/_bp3`, `test/map.sh` in `test/suites.tsv` | [NODE.md](nodes/node-map-2-cli-desks-and-live-join/NODE.md) |
| `node-map-3-release-map-door` | `map.3 - release-map-door` | `code` | `standard` | `map.2` | `bp3 release --map <slug> [--partial]` (`release.ml`, `release_io.ml`): clean map desk check, reads `map.json` from `map/<slug>`, `E_NOT_READY` / `E_MAP_INCOMPLETE`, max-bump rollup, CAS merge `map/<slug>` -> `master`, `QUEST.md` & `map.json` -> `landed`, ledger `promote` edges, map desk/branch cleanup, `test_release.ml` + `test/map.sh` | [NODE.md](nodes/node-map-3-release-map-door/NODE.md) |
| `node-map-4-map-skill-and-hooks` | `map.4 - map-skill-and-hooks` | `code` | `standard` | `map.3` | Author `skills/map/SKILL.md` (with inline schema v1 + `ROADMAP.md` migration guide), register `"map"` in `Skills.core_skills`, add hooks in `skills/quest/SKILL.md` & `skills/using-bp3/SKILL.md` (map + `human-actor`), refresh dev renders, update `test_skills.ml` & `test/skills.sh` | [NODE.md](nodes/node-map-4-map-skill-and-hooks/NODE.md) |
| `node-map-5-induct-umbrella-wave-skills` | `map.5 - induct-umbrella-wave-skills` | `code` | `standard` | `map.4` | Ship 6-skill `induct` umbrella (`induct{,-yolo}` thin routers + `induct-quest{,-yolo}` with `human-actor` park rail + `induct-map{,-yolo}` 1-wave-at-a-time on `map/<slug>` with Stage A owns-scoped Warden & Stage B unified E2E Wave Warden + `bp3 release --map`), update `Skills.core_skills`, `test_skills.ml`, `test/skills.sh` | [NODE.md](nodes/node-map-5-induct-umbrella-wave-skills/NODE.md) |

## Scorecard

| Metric | Baseline (2026-11-30) | Target |
|---|---|---|
| Irreducible human action enforcement | `human-gate` only (yolo-approvable) | `--kind human-actor` enforced in OCaml (`E_HUMAN_REQUIRED` on yolo, Warden `planned_gates`) |
| Multi-quest DAG, wave & conflict CLI | None (hand-maintained `ROADMAP.md`) | `bp3 map list\|ls\|r\|read\|diagram\|check\|wave` + `bp3 release --map [--partial]` |
| Same-wave `owns` overlap detection | Manual eyeball | Pure OCaml memoized glob DP respecting `overlap_files` |
| Unit & property coverage | 0 map tests | OUnit2 + QCheck2 laws in `test_map.ml` & `test_release.ml` |
| Fixture suite coverage | 25 suites in `test/suites.tsv` | 26 suites (`map` fixture suite green in `make check-full`) |
| Core skill roster | 7 core skills | 12 core skills (`map` + 6-skill `induct` umbrella, `check-skills` + `test/skills.sh` green) |

## Risks and red chair

### Closing red chair of settled design (2026-12-01)
- **Constraints pass (`CONSTRAINTS.md`):** Zero new languages, zero new libraries; top-level `bp3 map` pitched and signed off by owner (`"yep go with the rec"`, 2026-11-30). `map.2` records the Sign-off log row (`--allow-protected`).
- **Common-sense pass (`CONTEXT.md`, claims checked 2026-11-19):** Deterministic checks in OCaml (Q1), JSON over Markdown for structured agent-edited specs (Q2), 1-wave-at-a-time barrier + `--partial` release keeps review batches manageable (Q3/Q6).
- **Closing findings settled into nodes:**
  - *Major — dirty `map/<slug>` desk during `bp3 release --map`:* settled in `map.3` (`check_clean_dir` enforced on `map/<slug>` worktree before merge/cleanup).
  - *Major — `map.json` edited on `map/<slug>` diverging from `master`:* settled in `map.3` (`bp3 release --map` reads `map.json` from `map/<slug>` when checking `landed_in_map` and rewriting `"status": "landed"`).
  - *Minor (Deliberately open):* After `--partial` release, syncing `master` back into `map/<slug>` uses `git merge master` inside the `map/<slug>` desk (documented in `induct-map` Step 1, `map.5`).
- **What survived:** Zero live status duplication in `map.json`, OCaml-enforced `human-actor`, `overlap_files` opt-out without silencing `**`, 1-wave-at-a-time rhythm, 6-skill `induct` umbrella.

## Open questions

None — all design, CLI, release, naming, `human-actor`, and skill decisions are settled. Deferred: dynamic Dijkstra/Kahn quest-by-quest relaxing ([docs/icebox/2026-11-30-dynamic-map-relaxing.md](../../icebox/2026-11-30-dynamic-map-relaxing.md)).

## Quest-level functional tests (`test/map.sh`, fixture repo)

1. **Happy path E2E (fixture):** `desk prepare --map demo` -> `desk prepare --quest q1 --base map/demo` + `q2` + commit-less `q-human` (`--kind human-actor` approved via `BP3_DECIDER=human`) -> `git merge --no-ff` into `map/demo` -> `bp3 map r|read|wave` flips Wave 1 to `landed_in_map` & unlocks Wave 2 -> `bp3 release --map demo --partial` lands Wave 1 keeping `map/demo` active -> Wave 2 merges -> full `bp3 release --map demo` flips `QUEST.md` & `map.json` to `landed`, appends ledger `promote`, tags semver, deletes `map/demo` desk & branch.
2. **Refusal paths (state unchanged):** `E_OWNS_OVERLAP` exits `1` on `check` & `wave`, `human-actor` refuses `human-approved-llm-yolo` (`E_HUMAN_REQUIRED`), `bp3 release --map` without `--partial` refuses `E_MAP_INCOMPLETE`, explicit missing `--branch` exits `2` (`E_NOT_FOUND`).
3. **Cross-surface consistency:** `bp3 map r`, `diagram --format ascii|mermaid|json`, `wave`, and `bp3 q r` agree before and after release.
*(True multi-subagent `/induct-map` live harness execution is validated on first real dogfood in `predictor`.)*

## Node diagram

```text
  [map.0 - human-actor-kind]            [map.1 - core-map-engine]
              │                                     │
              └──────────────────┬──────────────────┘
                                 ▼
                [map.2 - cli-desks-and-live-join]
                                 │
                                 ▼
                   [map.3 - release-map-door]
                                 │
                                 ▼
                  [map.4 - map-skill-and-hooks]
                                 │
                                 ▼
             [map.5 - induct-umbrella-wave-skills]
```
