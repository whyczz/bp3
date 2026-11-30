---
status: proposed
home_repo: bp3
date: 2026-11-30
bump: minor
---

# quest-maps: first-class multi-quest chains (`bp3 map`, `/map`, and `/induct-map`)

TL;DR
Ship first-class multi-quest **Maps** authored as JSON-only specs at `docs/maps/<slug>/map.json` (`version: 1`, canonical spec at [docs/designs/map-spec-v1.md](../../designs/map-spec-v1.md)), backed by a pure OCaml engine (`src/map/`, `bp3_map`), a read-only top-level CLI door (`bp3 map list|r|diagram|check|wave`) joining live `bp3 q r`, `docs/quests/`, and `docs/icebox/` state, a dedicated `/map` authoring skill (`skills/map/SKILL.md`) with `/quest` & `using-bp3` hooks, and `/induct-map` (`skills/induct-map/SKILL.md`) to launch one verified parallel wave across isolated quest desks.

ELI5
`bp3` already schedules nodes inside a single quest, but when a release spans 8 quests across 4 parallel tracks (like `predictor`'s post-v0.5.0 roadmap), humans had to maintain a hand-edited `docs/ROADMAP.md`, eyeball which quests could run in parallel without editing the same files, and manually spin up each quest desk. A **Map** turns that roadmap into one validated JSON file (`docs/maps/<slug>/map.json`) with inline `context`, `bp3 map` computes live quest status, safe parallel waves, ASCII/Mermaid diagrams, and same-wave file-ownership collisions straight from real repo state, and `/induct-map` runs one verified parallel wave across isolated quest desks and hands back a Wave Check-in Report ready for sequential `bp3 release`.

## Context

Origin: Ticket `#15` (`from_repo: predictor`, `to_repo: bp3`, claimed `2026-11-30`) — *"First-class quest chains ('map'): DAG of quests, parallel waves, and conflict checks."*

Canonical specification: [docs/designs/map-spec-v1.md](../../designs/map-spec-v1.md) (includes full `map.json` v1 schema, status derivation, glob rules, CLI exit codes, and `ROADMAP.md` -> `map.json` migration guide for `predictor`).

Reference example audited on `2026-11-30`: `predictor` commit `e8b1280:docs/ROADMAP.md` (4 tracks, 8 proposed quests including 1 manual Mac mini bring-up quest `1.0`, 6 frozen icebox entries with promotion triggers, explicit `Primary Owned Surface` matrix, and `Shared landing-time hotspots` resolved sequentially by `bp3 release`).

Owner decisions (2026-11-30):
- Dedicated `/map` skill in `core_skills` for authoring/replanning maps (separate from `/quest`).
- JSON-only source of truth with inline `tldr` + `context` (no required `MAP.md`; diagrams rendered on demand).
- Layout: `docs/maps/<slug>/map.json` (one folder per map, mirroring `docs/quests/<slug>/quest.json`).
- `CONSTRAINTS.md` surface sign-off: `"yep go with the rec"` (approving top-level `bp3 map` in `CONSTRAINTS.md` Surfaces + folder layout `docs/maps/<slug>/map.json`).
- Canonical spec + wave runner + two-stage Warden requested: `"land it, we also need a spec for this, so we can migrate the predictor quest chain onto maps and i want to start wave like a induct for a map"` + `"where we run warden, apply proposals inbetwen quests, and one e2e warden at the end for the human"`.

## Terms

- **Map (`docs/maps/<slug>/map.json`)**: An authored, version-1 declarative JSON file describing a multi-quest DAG (`id`, `title`, `tldr`, `context`, `refs`, `status`, `shared_hotspots`, `tracks`, `quests`). Never stores live quest/node status.
- **Track**: A named logical lane inside a map (`id`, `title`, `context`) grouping quests visually and conceptually.
- **Map quest entry**: One item in `quests[]` (`slug`, optional short `label`, `track`, `summary`, `depends_on`, `owns`, optional `manual` bool, `icebox`, `trigger`).
- **Derived quest status**: Live read-time status computed by `Quest_map_io`: `landed | ready_to_promote | active | blocked | proposed | planned | icebox | canceled`.
- **Wave (`waves`)**: One topological parallel layer of unfinished runnable quests (`active`, `ready_to_promote`, `proposed`, `planned`) whose dependencies are `landed` or in earlier waves.
- **Wave launch plan (`bp3 map wave`)**: Hard-gated (`Quest_map.check` must have zero errors) breakdown of Wave 1 into `launchable` (`proposed` + `manual: false`), `manual_ready` (`proposed` + `manual: true`), `in_flight`, `needs_framing` (`planned`), `waiting_promotion`, and `next_wave_preview`.
- **Owns glob (`owns`)**: A flat repo-relative path glob (`*`, `?`, `**`; trailing `/` normalized to `/**`) declaring files/dirs owned by a quest.
- **Shared hotspot (`shared_hotspots`)**: Known landing-time shared paths/globs (`README.md`, `cli.ml`, `test/suites.tsv`) excluded from same-wave `E_OWNS_OVERLAP` errors because sequential `bp3 release` resolves them cleanly.
- **`bp3_map` (`Quest_map`, `Quest_map_io`)**: New OCaml library under `src/map/` (`Quest_map` avoids shadowing `Stdlib.Map`), with a one-way dependency on `bp3_quest`.

## Inputs

| Input | Source | Precedence / Notes |
|---|---|---|
| `docs/maps/<slug>/map.json` | Repo working tree (read-only) | Single authored source of truth (schema in [docs/designs/map-spec-v1.md](../../designs/map-spec-v1.md)). |
| `<slug>` positional arg | `bp3 map r\|diagram\|check\|wave [<slug>]` | Explicit `<slug>` wins; omitted auto-selects the sole `"status": "active"` map (`E_AMBIGUOUS_MAP` if >1, `E_NOT_FOUND` if 0). |
| `--format` flag | CLI flag | `json` (default for `list`, `r`, `check`, `wave`), `table` (`list`, `r`, `check`, `wave`), `ascii` (default for `diagram`), `mermaid` (`diagram`), `json` (`diagram`). |
| Live quest & icebox truth | `Store.fold_quest` / `Render.quest_view`, `docs/quests/<slug>/`, `docs/icebox/*.md` | Joined read-only at call time. |

## Outputs

| Output | Shape |
|---|---|
| `docs/designs/map-spec-v1.md` | Canonical schema-v1 specification & `ROADMAP.md` migration guide (committed with this quest). |
| `bp3 map list [--format json\|table]` | `{"ok":true,"maps":[{"id","title","status","path","quests_total","quests_landed","quests_ready","quests_active","quests_icebox"}]}` (exit `0`). |
| `bp3 map r [<slug>] [--format json\|table]` | Live rollup JSON: `ok`, `map`, `tracks`, `quests` (live `status`, `manual`, `node_counts`), `waves`, `ready`, `in_flight`, `ready_to_promote`, `starved`, `icebox`, `warnings` (exit `0`). |
| `bp3 map diagram [<slug>] [--format ascii\|mermaid\|json]` | Generated multi-quest DAG diagram with header timestamp, tracks, live status badges, dep arrows, wave groupings, starved notes, and icebox triggers (exit `0`). |
| `bp3 map check [<slug>] [--format json\|table]` | Validation verdict `{"ok":bool,"map":slug,"errors":[...],"warnings":[...],"waves":[...]}`: exits `0` when clean, `1` on errors, `2` on usage / missing / ambiguous map. |
| `bp3 map wave [<slug>] [--format json\|table]` | Hard-gated Wave 1 launch plan `{"ok":bool,"map":slug,"wave":1,"launchable":[...],"manual_ready":[...],"in_flight":[...],"needs_framing":[...],"waiting_promotion":[...],"next_wave_preview":[...],"warnings":[...]}`: exits `0` when check clean, `1` on check errors (blocks unsafe launch), `2` on usage / missing / ambiguous map. |
| Core skills `/map` and `/induct-map` | `skills/map/SKILL.md` (author/migrate maps) and `skills/induct-map/SKILL.md` (launch one verified parallel wave across isolated quest desks), both registered in `Skills.core_skills` and installed globally via `bp3 skills install`. |

## Acceptance gates (design trace)

1. **Author & check map:** `docs/maps/2026-11-30-demo/map.json` defines Track 0 (`q-foundation` owns `src/core/**`), Track 1 (`q-ops` owns `src/ops/**`, `README.md`; `q-manual` with `manual: true` owns `MINI.md`), Track 2 (`q-data` depends on `q-foundation`, owns `src/feeds/**`), Track 3 (`q-traders` depends on `q-foundation`, owns `src/traders/**`), plus frozen `q-live` (`icebox: ["docs/icebox/2026-11-30-live.md"]`, `trigger: "2 weeks green paper"`), and `shared_hotspots: ["README.md"]`.
2. **Initial rollup & wave plan:**
   - `bp3 map r` auto-selects `2026-11-30-demo`: `waves = [["q-foundation", "q-manual", "q-ops"], ["q-data", "q-traders"]]`.
   - `bp3 map wave` exits `0` with `launchable = [q-foundation, q-ops]`, `manual_ready = [q-manual]`, `next_wave_preview = [q-data, q-traders]`.
3. **Overlap blocks launch:** Adding `src/core/types.ml` to `q-ops.owns` makes BOTH `bp3 map check` and `bp3 map wave` exit `1` with `E_OWNS_OVERLAP`.
4. **Live progression:** `q-foundation` moves `proposed -> active -> ready_to_promote` (Wave 2 stays held) -> `landed` (`q-data` and `q-traders` move into `launchable`). A `blocked` quest surfaces transitive dependents in `starved`.
5. **Skills & full gate:** `skills/map/SKILL.md` and `skills/induct-map/SKILL.md` pass `./scripts/check-skills`, install globally across harnesses via `bp3 skills install`, and `make check-full` passes 100%.

## Goal and why

- **Goal:** Give `bp3` repos a deterministic, JSON-backed multi-quest Map door (`bp3 map`), canonical schema spec (`docs/designs/map-spec-v1.md`), authoring skill (`/map`), and parallel wave runner (`/induct-map`) so multi-track roadmaps like `predictor`'s migrate off hand-maintained markdown and run verified parallel waves safely.
- **Why now:** `predictor` already has an 8-quest, 4-track roadmap waiting to migrate onto `docs/maps/<slug>/map.json` and execute Wave 1 in parallel.

## Success picture

- [docs/designs/map-spec-v1.md](../../designs/map-spec-v1.md) cleanly specifies `map.json` v1 and how to migrate `docs/ROADMAP.md`.
- `bp3 map list|r|diagram|check|wave` ships in the single compiled `bp3` binary with zero new libraries and zero state mutation.
- `/map` and `/induct-map` ship in `Skills.core_skills`, and `/quest` + `using-bp3` carry concise hooks.
- `make check` and `make check-full` pass 100% including `test_map.ml` (OUnit2 + QCheck2) and `test/map.sh`.

## Scope

| In | Out |
|---|---|
| `docs/designs/map-spec-v1.md` + `docs/maps/<slug>/map.json` schema `version: 1` | Required `MAP.md` prose file |
| Pure OCaml `bp3_map` (`Quest_map`) + read-only `Quest_map_io` | Mutator CLI (`bp3 map c/u/d`), SQLite map tables, map state branches |
| Top-level CLI `bp3 map list\|r\|diagram\|check\|wave` + zsh completions + `CONSTRAINTS.md` sign-off | Background fleet daemon or auto-promoting across waves (`bp3 release` stays owner-only) |
| Core skills `/map` (author/migrate) and `/induct-map` (launch one verified wave across isolated quest desks) + small hooks in `/quest` & `using-bp3` | Cross-repo maps or AST-level merge conflict prediction |

## Human touchpoints

None during build. Owner already signed off `CONSTRAINTS.md` surface addition (`bp3 map`), layout (`docs/maps/<slug>/map.json`), spec doc, and `/induct-map` wave launcher on 2026-11-30. Owner promotes the landed quest via `bp3 release` and closes Ticket `#15`.

## Nodes

### Milestone: map

| Node | Display name | Kind | Lane | Depends on | Summary | Record |
|---|---|---|---|---|---|---|
| `node-map-1-core-map-engine` | `map.1 - core-map-engine` | `code` | `standard` | none | Pure `bp3_map` library (`src/map/quest_map.ml`): schema v1 parser/validator (`manual` flag), wave & starved evaluator, Wave 1 `wave_plan` partitioning, glob overlap + `shared_hotspots`, `check` diagnostics, ASCII/Mermaid/table renderers, OUnit2 + QCheck2 tests | [NODE.md](nodes/node-map-1-core-map-engine/NODE.md) |
| `node-map-2-cli-and-live-join` | `map.2 - cli-and-live-join` | `code` | `standard` | `map.1 - core-map-engine` | Read-only `Quest_map_io` joining `docs/maps/`, `bp3 q r`, `docs/quests/`, `docs/icebox/`; wire `bp3 map list\|r\|diagram\|check\|wave` into `main.ml` & `completions/_bp3`; update `CONSTRAINTS.md` (with owner sign-off) & `AGENTS.md`; add `test/map.sh` in `test/suites.tsv` | [NODE.md](nodes/node-map-2-cli-and-live-join/NODE.md) |
| `node-map-3-map-skill-and-hooks` | `map.3 - map-skill-and-hooks` | `code` | `standard` | `map.2 - cli-and-live-join` | Author `skills/map/SKILL.md` (with inline schema v1 + `ROADMAP.md` migration guide), register `"map"` in `Skills.core_skills`, add small hooks in `skills/quest/SKILL.md` & `skills/using-bp3/SKILL.md`, refresh dev skill renders, update `test_skills.ml` & `test/skills.sh` | [NODE.md](nodes/node-map-3-map-skill-and-hooks/NODE.md) |
| `node-map-4-induct-map-wave-skill` | `map.4 - induct-map-wave-skill` | `code` | `standard` | `map.3 - map-skill-and-hooks` | Author `skills/induct-map/SKILL.md` to start one verified ready wave across isolated quest desks with two-stage Warden (per-quest `/warden` + bounded `owns`-scoped in-between proposal application after each quest, then one unified E2E Wave Warden report with `<= 3` deduplicated proposals & sequential `bp3 release` commands for the human), register `"induct-map"` in `Skills.core_skills`, update skill tests | [NODE.md](nodes/node-map-4-induct-map-wave-skill/NODE.md) |

## Scorecard

| Metric | Baseline (2026-11-30) | Target |
|---|---|---|
| Multi-quest DAG, wave & conflict CLI | None (hand-maintained `ROADMAP.md`) | `bp3 map list\|r\|diagram\|check\|wave` in single binary |
| Same-wave `owns` overlap detection | Manual eyeball | Deterministic pure OCaml glob overlap check with `shared_hotspots` |
| Unit & property coverage for `bp3_map` | 0 tests | OUnit2 cases + QCheck2 laws in `test/unit/test_map.ml` |
| Fixture suite coverage | 25 suites in `test/suites.tsv` | 26 suites (`map` fixture suite green in `make check-full`) |
| Core skill roster | 7 core skills | 9 core skills (`map` + `induct-map`, `check-skills` + `test/skills.sh` green) |

## Risks and red chair

### Constraints pass (`CONSTRAINTS.md`)
- **Languages & libraries:** Zero new languages, zero new libraries (pure OCaml stdlib + `yojson` + `unix`, Bash for `test/map.sh`, Zsh in existing `completions/_bp3`, Markdown for skills).
- **Surfaces:** Adds top-level `bp3 map` to `bp3 CLI` row in `CONSTRAINTS.md`. `/teach` pitch presented and approved by owner on 2026-11-30 (`"yep go with the rec"`). `map.2` records the Sign-off log row and passes `--allow-protected` on `handoff`.

### Common-sense pass (`CONTEXT.md`)
- Grounded in `CONTEXT.md` (all claims checked `2026-11-19`, `< 90 days` old):
  - Deterministic checks over LLM judgment (`CONTEXT.md` Q1, firstmate): wave ordering, `owns` glob overlap, and launch gating run in pure OCaml, never LLM prose.
  - One writer per feature/quest, isolated worktrees (`CONTEXT.md` Q1/Q3, Cognition/Claude Code): `/induct-map` runs one subagent per disjoint quest in its own prepared quest desk.
  - JSON over Markdown for structured agent-edited specs (`CONTEXT.md` Q2, Anthropic): `docs/maps/<slug>/map.json` holds both topology and `context`; views render on demand.
  - Owner-gated promotion (`CONTEXT.md` Q3, bp3 rule): `/induct-map` stops after one wave at `ready_to_promote` and prints sequential `bp3 release` commands for the owner.

### Source & design red-chair attacks (all settled in design)

| Attack (source / design) | Severity | Resolution (settled in design) |
|---|---|---|
| **Ticket #15 proposed storing live status in map JSON** — drifts immediately and causes merge conflicts on every landing. | Critical | Settled: `map.json` stores zero live quest status; `Quest_map_io` derives status at read time. |
| **Unpromoted quest (`rollup = landed` on `quest/*`) unlocking Wave 2 on `master`** — Wave 2 worktrees would miss Wave 1's code. | Major | Settled: distinguish `ready_to_promote` from `landed`; only `landed` satisfies downstream deps. |
| **Omitting `active` quests from Wave 1 hides live `owns` collisions** with newly starting siblings. | Major | Settled: `waves` keeps `active`/`ready_to_promote`/`proposed`/`planned` together so `E_OWNS_OVERLAP` guards running desks too. |
| **Shared landing-time files (`README.md`, `cli.ml`) cause false-positive `E_OWNS_OVERLAP` noise.** | Major | Settled: map-level `shared_hotspots` suppresses expected sequential-release files without silencing broad wildcards (`**`). |
| **Unwrapped OCaml `map.ml` shadows `Stdlib.Map`.** | Major | Settled: name modules `Quest_map` and `Quest_map_io` inside `bp3_map`. |
| **Concurrent `git worktree add` from parallel `/induct-map` subagents races on `.git` locks.** | Major | Settled: `/induct-map` coordinator runs `bp3 harness desk prepare <quest>` serially for each `launchable` quest BEFORE fanning out parallel subagents. |
| **Manual/hardware quests (`1.0 mini-remote-ops`) auto-launched under `/induct-map --yolo`.** | Major | Settled: optional `"manual": true` flag on map quest entries routes them to `manual_ready` in `bp3 map wave`, excluding them from unattended `launchable` fan-out. |
| **External pre-map dependencies (`Q4`) rejected by map validator.** | Major | Settled: `Quest_map_io` resolves external `depends_on` slugs against `docs/quests/` and `Store.fold_quest`. |

## Open questions

None — schema, CLI, wave launcher, skill boundaries, module naming, and `CONSTRAINTS.md` surface sign-off are settled.

## Node diagram

```text
  [map.1 - core-map-engine]          (src/map/quest_map.ml + test_map.ml)
              │
              ▼
  [map.2 - cli-and-live-join]        (src/map/quest_map_io.ml + main.ml + CONSTRAINTS.md + test/map.sh)
              │
              ▼
  [map.3 - map-skill-and-hooks]      (skills/map/SKILL.md + Skills.core_skills + /quest & using-bp3 hooks)
              │
              ▼
  [map.4 - induct-map-wave-skill]    (skills/induct-map/SKILL.md + Skills.core_skills + skill tests)
```
