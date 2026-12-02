---
status: proposed
home_repo: bp3
date: 2026-12-02
bump: minor
ticket: 18
depends_on:
  - 2026-12-02-lifecycle-and-concepts
  - 2026-12-02-statusline-red-ink-and-maps
---

# JSONify Operational & Governance `.md` Files and DRY with Chapter Pipelines

TL;DR
Unify all bp3-owned operational and governance docs onto **two Chapter-based JSON books** — Repo Book **`context.json`** (`chapters: { terms, rules, grading, claims }`, superseding `CONSTRAINTS.md`, `CONTEXT.md`, `GRADING.md`, and `docs/concepts.json` alongside tiny `backpack.json`) and Quest Book **`quest.json`** (`chapters: { shape, scope, contract, design, decisions, red_chair }` + top-level `nodes[]`), plus `log.json`, `feedback.json`, `quest.red-ink.json`, and `docs/icebox/*.json` (keeping harness-owned `AGENTS.md`/`CLAUDE.md`/`SKILL.md`/`readme.md` and research docs as markdown, with legacy `.md` read-only fallback) — and DRY design-time `bp3 q check`, pre-grade checks/surgical briefs, and Warden audits onto one shared **`Chapter`** pipeline.

ELI5
Instead of juggling 5 separate root/docs governance files plus 20 KB markdown quest plans and N duplicate `NODE.md`s, every bp3 repo has just **two root JSON files** (`backpack.json` for 12-line machine config, and `context.json` as the repo's book of Chapters: `terms`, `rules`, `grading`, `claims`) and every quest has **one JSON file** (`quest.json`, composed of 7 Chapters). One pure OCaml `Chapter` engine checks designs (`bp3 q check`), slices surgical briefs for cold graders, and audits landed quests in Warden — while `/red-ink` always walks, sanity-checks, and red-chairs every chapter with the owner no matter what.

## Terms

| Term | Meaning |
|---|---|
| `context.json` (Repo Book) | Single root JSON file (`version: 1`, `repo`, `summary`, `chapters: { terms, rules, grading, claims }`) superseding `CONSTRAINTS.md`, `CONTEXT.md`, `GRADING.md`, and `docs/concepts.json`. Section-level `E_PROTECTED_FILE` locks `chapters.rules` and `chapters.grading` while keeping `chapters.terms` and `chapters.claims` writable. |
| `quest.json` (Quest Book) | Sole authored quest spec (`version: 1` additive): top-level header (`version`, `quest`, `status`, `date`, `title`, `tldr`, `bump`, `lifecycle`, `blast_radius`, `depends_on`), optional nested `"chapters": { shape, scope, contract, design, decisions, red_chair }`, and top-level `"nodes": [...]` (with optional `design`/`pseudocode[]`/`notes`). |
| `Chapter` (`src/quest/chapter.ml`) | A named section of a book — for quests: `shape`, `scope`, `contract`, `design`, `decisions`, `red_chair`, `nodes`, modeled as `Chapter_spec` (`id`, `required_for lifecycle lane`, `check Repo_ctx -> Finding list`). Owner-chosen text vocabulary replacing Phoenix "plug". |
| `Rule` (`src/quest/governance.ml`) | Shared rule shape (`id`, `severity`, `scope`, `enforcement: deterministic|grader|owner_signoff`, `text`, `owner_class`) used by both `context.json#chapters.rules` (owner-signed stack + repo rules) and `context.json#chapters.grading` (grader rules cited via `e grade --rule-ids`). |
| `Term` (`context.json#chapters.terms`) | Canonical repo vocabulary entry (`name`, `meaning`, `aliases_avoid[]`) paired with optional `namespaces[]` and `invariants[]`. |
| `Claim` (`context.json#chapters.claims`) | Sourced, dated external harness-landscape fact (`id`, `topic`, `claim`, `bp3_diff`, `sources[]`, `checked`) paired with `lessons[]` and a pure 90-day refresh check (surfaced read-only in `bp3 config` and cited-only in `bp3 q check`, never time-bombing CI). |
| `Repo_ctx` | Lazy read-only loader aggregating `backpack.json`, `context.json` (fallback `docs/concepts.json` / legacy `.md`), `quest.json`, `map.json`, and folded `ledger.jsonl`. |
| `Finding` | Unified finding shape (`chapter`, `rule_id`, `phase`, `layer`, `severity`, `target`, `evidence_ref`, `summary`, `disposition`, `resolution`) shared across `bp3 q check`, pre-grade `handoff`, and Warden. |
| `status` precedence | `quest.json` `.status` (when present & non-empty) > `QUEST.md` frontmatter `status:` > `None`. Existing hybrid `quest.json` files omitting `.status` fall through cleanly to `QUEST.md`. |
| `quest.red-ink.json` / `quest.2b-reviewed.json` | Working-copy filenames for `/red-ink` and `/diff` over JSON-only quests (legacy `QUEST.red-ink.md` / `QUEST.2b-reviewed.md` remain recognized). |
| `log.json` / `feedback.json` | Structured quest build journal (`log.json`) and post-quest Warden review + owner dispositions (`feedback.json`) replacing `LOG.md` / `FEEDBACK.md` for new quests (legacy `.md` stays read-only compatible). |
| `docs/icebox/<date>-<slug>.json` | JSON frozen-idea sketch (`version: 1`) replacing `docs/icebox/*.md` for new entries; verbatim promoted copy inside a quest folder is `icebox.json` (legacy `*.md` / `ICEBOX.md` stays read-only compatible). |

## Inputs

| Input | Source | Precedence / Notes |
|---|---|---|
| `context.json` | Repo root (or bound commit in `Brief.inputs`) | Primary Repo Book (`chapters: { terms, rules, grading, claims }`); falls back to legacy `CONSTRAINTS.md`, `GRADING.md`, and `docs/concepts.json` for older host repos and historical commits. |
| `docs/quests/<q>/quest.json` | Worktree / `HEAD` / `map/<slug>` / `master` | Primary Quest Book (`status`, `bump`, `title`, `tldr`, `chapters`, `nodes[]`); falls back per-field to legacy `QUEST.md` when absent or omitted. |
| `docs/quests/<q>/quest.red-ink.json`, `quest.2b-reviewed.json`, `log.json`, `feedback.json` | Quest folder / draft desk | Primary alongside legacy `QUEST.red-ink.md`, `QUEST.2b-reviewed.md`, `LOG.md`, `FEEDBACK.md`. |
| `docs/icebox/*.json` | Repo icebox dir | Primary alongside legacy `docs/icebox/*.md` (`.json` wins on duplicate stem). |

## Outputs

| Output | Shape |
|---|---|
| `src/quest/quest_spec.ml`, `layout.ml`, `store.ml` | Additive `quest.json` v1 schema (`chapters` + `nodes[]`), pure `extract_status_from_raw`/`resolve_status`/`rewrite_quest_status_json`/`is_status_only_json_diff`, JSON icebox parser, zero synthetic `QUEST.md` on `bp3 q c --file`. |
| `src/quest/governance.ml` + `scripts/check-constraints` + root `context.json` | Pure OCaml Repo Book parser/validator + shared `Rule` + pure 90-day `stale_context_claims` + section-level `context_diff_violations` (`E_PROTECTED_FILE` on `chapters.rules` & `chapters.grading`; `terms`/`claims` writable); `jq`-backed `scripts/check-constraints` (zero `scripts/check-gates` edit); bp3 root migrated from `CONSTRAINTS.md`/`CONTEXT.md`/`GRADING.md`/`docs/concepts.json` -> `context.json`. |
| `release_io.ml`, `map_release_io.ml`, `quest_map_io.ml`, `worktree.ml` | JSON-first metadata/status + atomic `status -> "landed"` rewrites (flipping both `quest.json` and `QUEST.md` when both exist) + JSON-only `desk prune`. |
| `hooks.ml`, `scripts/agy-statusline`, `scripts/check-bump` | `quest.red-ink.json` / `log.json` / `feedback.json` hooks, single-`jq` O(1) active-quest scan & landed drop-to-idle in `agy-statusline`, `status` enum + JSON-only required-`status` check in `check-bump`. |
| `src/quest/chapter.ml` + `bp3 q check <quest> [--chapter <id>]` + `Brief` + `bp3 config` + `e grade --rule-ids` | Shared `Repo_ctx` + `Finding` + 7-chapter registry (`check_chapter`, `check_quest`, `check_pre_grade`), lean `bp3 q check <quest> [--chapter <id>]` (0 new top-level CLI surfaces), surgical JSON `Brief.render` (historical `Brief.is_verbatim` preserved), `bp3 config` `.context`, ledger `rule_ids`. |
| `warden_io.ml`, `warden.ml`, `main.ml` | JSON-only quest discovery, `feedback.json`, `log.json`, status-only `quest.json` post-land filter, Warden Chapters (`design_followup_unlanded`, `open_questions_survived`, cross-quest `feedback.json` rollups & `rule_ids` telemetry). |
| Synced skills & docs (ONE pass) | `skills/{quest,red-ink,warden,using-bp3,icebox,map,induct-quest,induct-map,induct-map-yolo}/SKILL.md`, local DEV_SKILLS renders, `AGENTS.md`, `CLAUDE.md`, `docs/icebox/README.md`, `test/skills.sh`. |

## Acceptance gates (design trace)

```text
1. Repo root holds ONLY backpack.json + context.json (chapters: {terms, rules, grading, claims}); CONSTRAINTS.md, CONTEXT.md, GRADING.md, docs/concepts.json retired in bp3
   -> ./scripts/check-constraints validates context.json#chapters.rules stack + all 4 chapters (no wall-clock CI time-bomb on >90d claims)
   -> handoff editing context.json#chapters.terms or chapters.claims -> OK; editing chapters.rules or chapters.grading -> E_PROTECTED_FILE
2. Author docs/quests/2026-12-03-demo/quest.json (status: "proposed", bump: "minor", chapters: {...}, nodes[]) — ZERO QUEST.md / NODE.md
   -> ./scripts/check-bump passes
   -> bp3 q check 2026-12-03-demo [--chapter red_chair] fails exit 1 if open critical/major red_chair finding, open_question, or cited >90d claim exists; exits 0 once disposed
3. /red-ink runs `bp3 q check` as pre-flight ammunition, copies quest.json -> quest.red-ink.json in draft desk, and ALWAYS walks, sanity-checks, and red-chairs EVERY chapter no matter what
   -> hooks.ml binds session-to-statusline/<sid>.json (mode="red-ink"); scripts/agy-statusline prints "bp3: 2026-12-03-demo [red-ink]"
4. /induct runs bp3 q c --file -> commits quest.json + ledger.jsonl ONLY (zero synthetic QUEST.md)
   -> handoff runs check_pre_grade (0-token deterministic filter); bp3 q brief renders surgical JSON brief (node + chapters.decisions[] + context.json#chapters.grading rules) while historical GRADING.md commits remain byte-identical (Brief.is_verbatim == true)
   -> e grade --rule-ids stamps rule_ids onto ledger.jsonl
5. /warden audits JSON-only quest, verifies red_chair followup_nodes landed + cross-quest feedback.json rollups, writes feedback.json & log.json (0 post_land_bugfix FPs)
6. BP3_DECIDER=human bp3 release 2026-12-03-demo -> flips quest.json status -> "landed" (preserving all chapters/unknown keys), notes cite quest.json, bound agy-statusline drops to idle, desk prune detects JSON-only terminal quests
7. docs/icebox/2026-12-03-idea.json works across bp3 q icebox r and bp3 map check alongside legacy *.md
```

Full gate: `make check-full` passes 100% across unit tests, QCheck2 laws, `check-gates`, `check-constraints`, `check-bump`, `check-skills`, `shellcheck`, and every suite in `test/suites.tsv`.

## Goal and why

Owner request (Ticket `#18` + design session 2026-12-02):
- Owner rarely opens raw `.md` files directly, preferring `/red-ink` in chat; `map.json` and `backpack.json` already moved to JSON.
- Unifying repo knowledge into ONE Repo Book (`context.json`: `terms`, `rules`, `grading`, `claims`) and quest specs into ONE Quest Book (`quest.json`: `chapters` + `nodes[]`) eliminates duplicate markdown boilerplate and gives `/red-ink`, cold graders, and Warden one typed, composable **`Chapter`** model.

## Settled Owner Decisions (2026-12-02)

| Decision | Settled choice (owner words) |
|---|---|
| Two-book Chapter architecture | Repo Book `context.json` (`chapters: { terms, rules, grading, claims }`, superseding `CONSTRAINTS.md`, `CONTEXT.md`, `GRADING.md`, and `docs/concepts.json`) + Quest Book `quest.json` (`chapters: { shape, scope, contract, design, decisions, red_chair }` + top-level header & `nodes[]`). |
| Pipeline vocabulary | Use **`Chapter`** (not Phoenix "plug"): *"don't use plug the phoenix term, use the term chapter since is text"*. |
| Domain ontology & shared `Rule` | Quest = `Chapters` (7 sections); `context.json#chapters.terms` = `Terms`; `context.json#chapters.rules` & `chapters.grading` = shared `Rule` shape (`id`, `severity`, `scope`, `enforcement`, `text`, `owner_class`); `context.json#chapters.claims` = `Claims` + `Lessons`. |
| Chapter CLI surface | Lean `bp3 q check <quest> [--chapter <id>] [--format json|table]` under existing `bp3 q` door (0 new top-level CLI surfaces). |
| `/red-ink` working copies & mandatory walk | Support `quest.red-ink.json` & `quest.2b-reviewed.json`; `bp3 q check` seeds Layer 1 findings into Observe and **NEVER skips a chapter**: *"we need to sanity check, red chair every section no matter what"* / *"that forces me to understand each section"*. |
| `icebox` / `LOG` / `FEEDBACK` | Convert all three to JSON (`docs/icebox/*.json`, `log.json`, `feedback.json`) with read-only legacy `.md` fallback; keep harness-owned `AGENTS.md`, `CLAUDE.md`, `SKILL.md`, `readme.md` and research docs as markdown. |
| Scope & sequencing | Condense into one 7-node quest (`2026-12-02-jsonify-md-files-and-dry-with-pipelines`), `depends_on: ["2026-12-02-lifecycle-and-concepts", "2026-12-02-statusline-red-ink-and-maps"]`; `gov.1` supersedes `docs/concepts.json` cleanly in alpha without touching the other quest's draft. |

## Success picture

1. Every bp3 repo needs only **two** root JSON files (`backpack.json` + `context.json`) and every new quest needs only **one** spec file (`quest.json`), plus JSON `log.json`, `feedback.json`, `quest.red-ink.json`, and `docs/icebox/*.json`.
2. Section-level `E_PROTECTED_FILE` locks `context.json#chapters.rules` and `chapters.grading` while keeping `chapters.terms` and `chapters.claims` writable.
3. One DRY `Chapter` engine (`src/quest/chapter.ml`) drives `bp3 q check <quest> [--chapter <id>]`, pre-grade `handoff` checks, surgical JSON `Brief` rendering, and Warden design-vs-ledger + cross-quest `feedback.json` rollups.
4. Legacy `.md` quests, icebox entries, host-repo `CONSTRAINTS.md`/`docs/concepts.json`, and historical `GRADING.md` commits (`Brief.is_verbatim`) remain 100% read-only compatible.
5. `make check-full` passes 100%.

## Scope

| In | Out |
|---|---|
| Quest Book `quest.json` (`chapters` + `nodes[]`) + `log.json` + `feedback.json` + `quest.red-ink.json` + `docs/icebox/*.json` | Retroactively converting historical landed `docs/quests/*` or `docs/icebox/*.md` |
| Repo Book `context.json` (`chapters: { terms, rules, grading, claims }`) + section-level `E_PROTECTED_FILE` + `jq` `scripts/check-constraints` (superseding `CONSTRAINTS.md`, `CONTEXT.md`, `GRADING.md`, `docs/concepts.json`) | Converting harness-owned `.md` (`AGENTS.md`, `CLAUDE.md`, `skills/*/SKILL.md`, `readme.md`), `RELEASING.md`, or research docs (`docs/dossiers/`, `docs/designs/`, `research_notes/`) |
| Shared `Chapter` module (`src/quest/chapter.ml`), `bp3 q check <quest> [--chapter <id>]`, pre-grade checks, surgical JSON `Brief`, `e grade --rule-ids`, `bp3 config` `.context`, Warden Chapters | Adding any new top-level CLI door (`bp3 q check` reuses existing `bp3 q` door) or external libraries outside `CONSTRAINTS.md` |
| JSON-first release, map, desk prune, hooks, O(1) `agy-statusline`, `check-bump`, and ONE unified skills + docs pass | Adding new `Makefile` / `scripts/check-gates` steps |

## Human touchpoints

**Owner sign-off required before migrating `CONSTRAINTS.md` -> `context.json#chapters.rules`:** per `CONSTRAINTS.md` ("How to change"), migrating the signed stack into `context.json#chapters.rules` requires the owner's explicit words recorded in `context.json#chapters.rules.signoffs[]` (zero new languages, libraries, or CLI surfaces are added). Owner reviews this plan (optional `/red-ink`), runs `/warden` at `goal_fin`, and gives the final `BP3_DECIDER=human bp3 release` go.

## Nodes

### Milestone: schema

| Node | Kind | Depends on | TL;DR |
|---|---|---|---|
| [schema.1 - quest-json-and-icebox-core](nodes/node-schema-1-quest-json-and-icebox-core/NODE.md) | `code` | none | `Layout` JSON constants, `Store` `docs/icebox/*.json` parser, additive `Quest_spec` nested `chapters` + `red_chair.findings[]` + status helpers/rewriter, zero synthetic `QUEST.md` on `bp3 q c --file`. |

### Milestone: gov

| Node | Kind | Depends on | TL;DR |
|---|---|---|---|
| [gov.1 - repo-context-json-and-lint](nodes/node-gov-1-repo-context-json-and-lint/NODE.md) | `code` | `schema.1 - quest-json-and-icebox-core` | Pure OCaml `Governance` for unified Repo Book `context.json` (`chapters: {terms, rules, grading, claims}`), shared `Rule`, pure 90d `stale_context_claims`, section-level `E_PROTECTED_FILE` on `rules` & `grading`, `jq`-backed `scripts/check-constraints`, migrate bp3's `CONSTRAINTS.md`/`CONTEXT.md`/`GRADING.md`/`docs/concepts.json` -> `context.json`. |

### Milestone: release

| Node | Kind | Depends on | TL;DR |
|---|---|---|---|
| [release.1 - json-first-release-map-prune](nodes/node-release-1-json-first-release-map-prune/NODE.md) | `code` | `schema.1 - quest-json-and-icebox-core` | JSON-first status/bump/title/tldr and `status -> "landed"` rewrites (flipping both files on hybrids) in `release_io.ml`, `map_release_io.ml`, `quest_map_io.ml`, and `worktree.ml` (`desk prune`). |

### Milestone: status

| Node | Kind | Depends on | TL;DR |
|---|---|---|---|
| [status.1 - hooks-statusline-check-bump](nodes/node-status-1-hooks-statusline-check-bump/NODE.md) | `code` | `schema.1 - quest-json-and-icebox-core` | `quest.red-ink.json` / `log.json` / `feedback.json` in `hooks.ml`, single-`jq` O(1) active-quest scan & landed drop-to-idle in `scripts/agy-statusline`, `status` validation in `scripts/check-bump`. |

### Milestone: chapters

| Node | Kind | Depends on | TL;DR |
|---|---|---|---|
| [chapters.1 - chapter-pipeline-brief-check](nodes/node-chapters-1-chapter-pipeline-brief-check/NODE.md) | `code` | `gov.1 - repo-context-json-and-lint` | Shared `src/quest/chapter.ml` (7-chapter registry, `Repo_ctx`, `Finding`, `check_chapter`, `check_quest`, `check_pre_grade`), `bp3 q check <quest> [--chapter <id>]`, surgical JSON `Brief` from `context.json` & `quest.json` (historical `is_verbatim` preserved), `e grade --rule-ids`, `bp3 config` `.context`. |

### Milestone: warden

| Node | Kind | Depends on | TL;DR |
|---|---|---|---|
| [warden.1 - json-discovery-and-warden-chapters](nodes/node-warden-1-json-discovery-and-warden-chapters/NODE.md) | `code` | `chapters.1 - chapter-pipeline-brief-check` | JSON-only quest discovery, `feedback.json`, `log.json`, status-only `quest.json` post-land filter, and Warden Chapters (`design_followup_unlanded`, `open_questions_survived`, cross-quest `feedback.json` rollups & `rule_ids` telemetry). |

### Milestone: skills

| Node | Kind | Depends on | TL;DR |
|---|---|---|---|
| [skills.1 - json-and-chapters-skills-docs](nodes/node-skills-1-json-and-chapters-skills-docs/NODE.md) | `code` | `release.1`, `status.1`, `warden.1` | ONE unified pass updating all 9 skills (two-book `context.json` + `quest.json` + mandatory per-chapter `/red-ink` sanity check + red chair), `AGENTS.md`, `CLAUDE.md`, `docs/icebox/README.md`, local DEV_SKILLS renders, and `test/skills.sh`. |

## Scorecard

| Metric | Target |
|---|---|
| `make check-full` | 100% green |
| Root bp3 JSON files | 2 (`backpack.json` + `context.json`) |
| New quest / icebox / log / feedback `.md` boilerplate | 0 files |
| `scripts/agy-statusline` cold active-quest scan | <= 1 `jq` process across N `quest.json` files |
| Historical `Brief.is_verbatim` & legacy `.md` regressions | 0 |
| Wall-clock CI time-bombs from >90d `context.json` claims | 0 (read-only / cited-only) |
| New languages / libraries / top-level CLI doors | 0 (`CONSTRAINTS.md` stack unchanged) |

## Risks and red chair

Red chair across Ticket `#18`, unified `context.json`, and the `Chapter` pipeline (2026-12-02, Engineering + Product + Security lenses) — every critical/major concern settled in the 7 nodes above:

1. **[critical] All 7 existing `quest.json` files omit `"status"`** -> **Settled (`schema.1`, `release.1`):** `status` optional on parse; `resolve_status` falls through to `QUEST.md` when `quest.json` omits `status`; `rewrite_quest_status_json` preserves all other keys; hybrid releases flip BOTH files.
2. **[critical] Wall-clock CI time-bomb if `make lint` fails on >90d `context.json` claims** -> **Settled (`gov.1`, `chapters.1`):** `scripts/check-constraints` validates structure/dates only; 90-day staleness is pure read-only in `bp3 config` and only fires in `bp3 q check` when a quest *cites* a stale claim.
3. **[critical] Combining writable `terms`/`claims` with locked `rules`/`grading` inside one `context.json` weakens `E_PROTECTED_FILE`** -> **Settled (`gov.1`):** JSON section-level diff guard (`Governance.context_diff_violations`, identical pattern to `Quest_spec.json_diff_violations`) allows edits to `chapters.terms` & `chapters.claims` while refusing edits to `chapters.rules` or `chapters.grading` unless `--allow-protected`.
4. **[major] Five missed `QUEST.md`-only sites (`worktree.ml:quest_is_terminal`, `main.ml` synthetic `QUEST.md` & `has_quest_md`, `warden_io.ml` post-land/retro-phase, `hooks.ml` red-ink, `release_io.ml` silent skip)** -> **Settled (`schema.1`, `release.1`, `status.1`, `warden.1`).**
5. **[major] Overlap with `2026-12-02-lifecycle-and-concepts` (`docs/concepts.json`) and `2026-12-02-statusline-red-ink-and-maps`** -> **Settled:** explicit `depends_on` on both quests; `gov.1` cleanly supersedes `docs/concepts.json` -> `context.json#chapters.terms` in alpha without touching the other quest's draft; zero `Makefile`/`scripts/check-gates` churn.
6. **[major] Green `bp3 q check` Chapters could trick `/red-ink` into skipping slices** -> **Settled (`skills.1` + owner invariant):** `bp3 q check` seeds Layer 1 findings into Observe and NEVER skips walking, sanity-checking, or red-chairing every chapter.
7. **[major] Breaking `Brief.is_verbatim` on historical `GRADING.md` commits** -> **Settled (`chapters.1`):** `Brief.inputs` checks `context.json#chapters.grading` first and falls back byte-identically to `GRADING.md` / `CONSTRAINTS.md` / `docs/concepts.json` on historical commits.
8. **[major] `scripts/agy-statusline` O(N) `jq` subprocess storm** -> **Settled (`status.1`):** single multi-file `jq -rn` inside existing TTL + single-flight lock.
9. **[major] Migrating `CONSTRAINTS.md` without owner sign-off violates its own rule** -> **Settled (`gov.1` + Human touchpoints):** preserves all 10 existing sign-off rows verbatim + adds owner migration sign-off row in `context.json#chapters.rules.signoffs[]`.

Fixed passes:
- **Constraints pass (`CONSTRAINTS.md`):** Zero new languages, zero new libraries (`yojson`, `jq` already signed), zero new top-level CLI surfaces (`bp3 q check` lives under existing `bp3 q` door).
- **Common-sense pass (`CONTEXT.md`):** Aligned with Q2 (Anthropic: JSON beats Markdown for agent reliability), Q4 (owner quotes in `decisions[]`), Q5 (deterministic lint + rule pruning via `rule_ids` telemetry), and Q6 (DRY knowledge; anti-Goodhart structural checks, never word counts).

## Open questions

None — all design, two-book (`context.json` + `quest.json`), naming (`Chapter`), and sequencing calls are settled; only the owner's sign-off quote for migrating `CONSTRAINTS.md` -> `context.json#chapters.rules` is needed before `gov.1` runs.

## Node diagram

```text
  [depends_on: 2026-12-02-lifecycle-and-concepts, 2026-12-02-statusline-red-ink-and-maps]
                                         |
                                         v
                      +-------------------------------------+
                      | schema.1                            |
                      | quest.json (chapters) + icebox JSON |
                      +-------------------------------------+
                         /               |                 \
                        v                v                  v
             +-----------+        +--------------+     +-----------+
             | release.1 |        | gov.1        |     | status.1  |
             | release,  |        | context.json |     | hooks,    |
             | map,      |        | (4 chapters) |     | statusln, |
             | desk prune|        | + section    |     | check-bmp |
             +-----------+        | guard + lint |     +-----------+
                  |               +--------------+           |
                  |                      |                   |
                  |                      v                   |
                  |        +---------------------------+     |
                  |        | chapters.1                |     |
                  |        | Chapter engine, q check,  |     |
                  |        | surgical Brief, pre-grade |     |
                  |        +---------------------------+     |
                  |                      |                   |
                  |                      v                   |
                  |        +---------------------------+     |
                  |        | warden.1                  |     |
                  |        | JSON discovery, feedback  |     |
                  |        | & Warden Chapters         |     |
                  |        +---------------------------+     |
                  \                      |                  /
                   \                     |                 /
                    v                    v                v
                      +-------------------------------------+
                      | skills.1                            |
                      | ONE pass over all 9 skills & docs   |
                      +-------------------------------------+
```
