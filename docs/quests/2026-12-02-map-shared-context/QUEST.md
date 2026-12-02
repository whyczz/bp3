---
status: proposed
home_repo: bp3
date: 2026-12-02
bump: minor
---

# map-shared-context: first-class `shared_context` (`prose`, `diagrams`, `metadata`) in `docs/maps/<slug>/map.json`

TL;DR
Extend `docs/maps/<slug>/map.json` (schema `version: 1`, strictly additive) with an optional typed `shared_context` block (`prose`, `diagrams: [{title, format: "ascii"|"mermaid", lines[]}]`, `metadata: {...}`), validate it strictly in `Quest_map.parse_json` / `bp3 map check`, emit it verbatim in `bp3 map r --format json` (default & `--fast`) and `bp3 map diagram --format json`, render readable prose/diagrams/metadata summaries in `bp3 map r --format table` and `bp3 map diagram --format ascii` (with safe `%%` comments in `--format mermaid`), update [docs/designs/map-spec-v1.md](../../designs/map-spec-v1.md), and update `/map` and `/induct-map` skills so parallel wave subagents receive `shared_context` automatically.

ELI5
Multi-quest roadmaps share cross-cutting architecture contracts — like `predictor`'s 7-track OSI pipeline diagram and 10 canonical `past/datasets/<domain>/<source>/<kind>/` addresses — that belong to the whole map rather than any single quest. Today `map.json` only surfaces a one-line `context` string and external `refs[]` in `bp3 map r`, silently dropping any extra JSON keys. Adding a first-class `shared_context` block right inside `map.json` (using `lines: string[]` so ASCII/Mermaid diagrams never need `\n` escaping) makes `map.json` one self-contained, validated, human-renderable source of truth that `/induct-map` automatically hands to every parallel quest desk.

## Context

- **Origin:** Ticket `#19` (`from_repo: predictor`, `to_repo: bp3`, superseding dismissed Ticket `#17`), surfaced during `predictor` map migration (`b2802c8a-1c21-46fb-a54e-0d475d561f6c`, 2026-12-02) where the owner explicitly chose JSON-native `shared_context` (`prose`, `diagrams[].lines`, `metadata`) inside `map.json` over a second companion `CONTEXT.md` file: *"can we put that in the json file? diagrams? prose? metadata?"* -> *"yep ammend the ticket, i like the mapdiagram and a shared context"*.
- **Live dogfood fixture:** `predictor/docs/maps/2026-11-30-post-v050/map.json` (lines 13–103) already carries the exact shape (`prose`, 2 ASCII `diagrams[].lines`, and `metadata` with `lifecycle`, 7 `pipelines[]`, and 10 `datasets[]`).
- **Canonical spec:** [docs/designs/map-spec-v1.md](../../designs/map-spec-v1.md).
- **Stack & landscape:** Audited against [CONSTRAINTS.md](../../../CONSTRAINTS.md) (zero new languages, libraries, or surfaces) and [CONTEXT.md](../../../CONTEXT.md) (all cited claims checked 2026-11-19/20, `< 90` days old).
- **Ticket closure:** Resolve Ticket `#19` (`bp3 ticket done 19`) upon final release/promotion (never during quest build).

## Terms

- **`shared_context`**: Optional top-level JSON object (or `null`) on `docs/maps/<slug>/map.json` carrying cross-cutting map context (`prose`, `diagrams`, `metadata`). OCaml record `Quest_map.shared_context` (`sc_prose`, `sc_diagrams`, `sc_metadata`); `t.shared_context : shared_context option`.
- **`map_diagram` (`diagrams[]`)**: Typed architecture diagram inside `shared_context.diagrams`: `{title: string, format: "ascii" | "mermaid", lines: string[]}`. OCaml record `Quest_map.map_diagram` (`md_title`, `md_format`, `md_lines`) with closed variant `diagram_format = Diagram_ascii | Diagram_mermaid`.
- **`lines` (`string[]`)**: Ordered array of diagram lines preserved verbatim (leading indentation and empty separator lines kept intact; requires at least one non-whitespace line) to avoid escaped `\n` walls in JSON.
- **`metadata` (`dict[str, Any]`)**: Optional open JSON object inside `shared_context` for repo-specific structured tables and registries (e.g. `lifecycle`, `pipelines[]`, `datasets[]`). Stored as `(string * Yojson.Safe.t) list`, emitted verbatim in JSON and summarized 1-line-per-key in `--format table`.
- **`shared_diagrams`**: Top-level JSON array emitted by `bp3 map diagram --format json` (mirroring `shared_context.diagrams`, or `[]` when absent) and ASCII section header printed by `bp3 map diagram --format ascii` when diagrams exist.

## Inputs

| Input | Source | Precedence / Rules |
|---|---|---|
| `shared_context` | `docs/maps/<slug>/map.json` root | Optional (`None` if omitted or `null`). If present, must be a JSON object with only keys `prose`, `diagrams`, `metadata` (unknown keys -> `E_INVALID_SPEC`). |
| `shared_context.prose` | Inside `shared_context` | Optional string (or `null` -> `""`); trimmed; non-string -> `E_INVALID_SPEC`. |
| `shared_context.diagrams` | Inside `shared_context` | Optional array of objects (or `null` -> `[]`). Each item accepts only keys `title` (required non-empty string), `format` (required `"ascii" \| "mermaid"`), `lines` (required non-empty array of strings with `>= 1` non-whitespace line; leading spaces & blank lines preserved verbatim). |
| `shared_context.metadata` | Inside `shared_context` | Optional JSON object (or `null` -> `{}`); non-object -> `E_INVALID_SPEC`. Arbitrary keys/values inside `metadata` are preserved verbatim. |

## Outputs

| Output | Shape |
|---|---|
| `bp3 map r\|read [<slug>] [--branch <ref>] [--format json] [--fast]` | `.map.shared_context` is `null` when absent, or `{"prose": "...", "diagrams": [{"title": "...", "format": "ascii"\|"mermaid", "lines": [...]}], "metadata": {...}}`. Identical under `--fast` (modulo `.warnings`). |
| `bp3 map r\|read [<slug>] [--branch <ref>] --format table` | Existing rollup header + quest table, followed by a `shared_context:` section (only when present and non-empty) rendering `prose`, each `[format] title` + verbatim `lines`, and a compact 1-line-per-key `metadata` summary. |
| `bp3 map diagram [<slug>] [--branch <ref>] --format ascii` | Existing live DAG diagram, followed by a `shared_diagrams:` section only when `shared_context.diagrams <> []` (zero-diagram maps remain byte-for-byte identical). |
| `bp3 map diagram [<slug>] [--branch <ref>] --format mermaid` | Valid `graph LR` Mermaid diagram with safe `%% shared_diagram [<format>]: <title>` comment lines when `diagrams <> []` (never injects raw ASCII or nested graphs). |
| `bp3 map diagram [<slug>] [--branch <ref>] --format json` | Existing keys (`ok`, `map`, `generated_at`, `ascii`, `mermaid`, `rollup` with `.rollup.map.shared_context`) plus top-level `"shared_diagrams": [...]`. |
| `bp3 map check [<slug>]` | Exit `0` on valid `shared_context`; exit `1` with `E_INVALID_SPEC` listing every field error on malformed `shared_context`. |
| `bp3 release --map <slug>` | `Quest_map.rewrite_map_status_json` rewrites only `"status"` and preserves `shared_context` verbatim. |
| Core skills (`skills/map/SKILL.md`, `skills/induct-map/SKILL.md`) | `/map` documents authoring/migrating `shared_context`; `/induct-map` (and inherited `/induct-map-yolo`) fetches `bp3 map r <slug>` once and injects `map.shared_context` + `map.refs` into every Wave 1 quest subagent brief. |

## Acceptance gates (design trace)

1. **Backwards compatibility:** Existing `map.json` without `shared_context` -> `bp3 map check` exits `0`, `bp3 map r` emits `.map.shared_context == null`, `bp3 map diagram --format json` emits `.shared_diagrams == []`, and table/ASCII/Mermaid outputs are unchanged.
2. **Real-world `predictor` shape:** `map.json` carrying `shared_context` (`prose`, 2 indented ASCII `diagrams[].lines`, and `metadata` with `lifecycle`, `pipelines[]`, `datasets[]`) -> `bp3 map check` exits `0`; `bp3 map r` and `bp3 map r --fast` preserve `.map.shared_context` identically (and `scripts/agy-statusline` stays green); `bp3 map r --format table` renders prose, verbatim indented diagram lines, and 1-line metadata key summaries; `bp3 map diagram --format ascii` prints `shared_diagrams:`; `--format mermaid` prints `%% shared_diagram` comments only; `--format json` exposes `.shared_diagrams` and `.rollup.map.shared_context`.
3. **Strict validation:** Unknown keys inside `shared_context` (e.g. `"diagram"`) or `diagrams[i]` (e.g. `"body"`), invalid `format` (`"svg"`), non-object `metadata` (`[]`), empty `title`, empty `lines: []`, or all-whitespace `lines: ["   "]` -> `bp3 map check` exits `1` with `E_INVALID_SPEC`.
4. **Release preservation:** `Quest_map.rewrite_map_status_json ~new_status:Map_landed` keeps `shared_context` JSON value equal (`Yojson.Safe.equal`).
5. **Skill gates & full suite:** `skills/map/SKILL.md` and `skills/induct-map/SKILL.md` pass `./scripts/check-skills`, `bash test/skills.sh`, and `make check-full` (100% green).

## Goal and why

- **Goal:** Make cross-cutting architectural prose, ASCII/Mermaid diagrams, and structured metadata registries first-class, validated, renderable, and wave-brief-injected citizens of `docs/maps/<slug>/map.json`.
- **Why now:** `predictor`'s live active map (`docs/maps/2026-11-30-post-v050/map.json`) already embeds `shared_context` to replace `docs/ROADMAP.md`, and today `bp3 map r` silently drops it while `bp3 map check` does not validate its shape.

## Success picture

- `Quest_map` (`src/map/quest_map.ml`) parses, strictly validates, round-trips, and renders `shared_context` with zero new dependencies.
- `bp3 map r|read|diagram|check` surface `shared_context` consistently across JSON, table, ASCII, Mermaid, and `--fast` modes.
- [docs/designs/map-spec-v1.md](../../designs/map-spec-v1.md), [skills/map/SKILL.md](../../../skills/map/SKILL.md), and [skills/induct-map/SKILL.md](../../../skills/induct-map/SKILL.md) match the exact implementation.
- `make check` and `make check-full` (including OUnit2 + QCheck2 unit tests, `test/map.sh`, `test/agy-statusline.sh`, and `test/skills.sh`) pass 100%.

## Scope

| In | Out |
|---|---|
| Optional `shared_context` (`prose`, `diagrams[]`, `metadata`) in `map.json` schema `v1` | Bumping map schema to `version: 2` (this change is strictly additive) |
| Strict validation inside `shared_context` and `diagrams[]` (`E_INVALID_SPEC`) | Changing root unknown-key handling or adding disk-existence checks on `refs[]` |
| `bp3 map r\|read` (JSON, table, `--fast`) and `bp3 map diagram` (ASCII, Mermaid comments, JSON) | Injecting map context into `bp3 q <quest> n <node> brief` (`bp3_quest` stays independent of `bp3_map` to keep `Brief.is_verbatim` & one-way dune deps intact) |
| Updating `docs/designs/map-spec-v1.md`, `skills/map/SKILL.md`, `skills/induct-map/SKILL.md`, and tests | Editing other repos (e.g. `predictor`'s `map.json` already uses this exact shape) |

## Human touchpoints

- **Quest approval:** Owner LGTM on this framed quest (before landing the draft desk onto `master`).
- **Release & ticket closure:** Explicit `BP3_DECIDER=human ./bin/bp3 release 2026-12-02-map-shared-context` and `bp3 ticket done 19` after `/warden`.
- Zero human-actor nodes during build; every verification check is automated in `make check-full`.

## Nodes

### Milestone: map

### map.1 - shared-context-schema-and-render
- **TL;DR:** Add typed `shared_context` (`prose`, `diagrams[]`, `metadata`) parsing, strict validation, JSON/table/ASCII/Mermaid rendering, and `map-spec-v1.md` + OUnit2/QCheck2/`test/map.sh` coverage.
- **Record:** [nodes/node-map-1-shared-context-schema-and-render/NODE.md](nodes/node-map-1-shared-context-schema-and-render/NODE.md)

### Milestone: skills

### skills.1 - map-and-induct-map-shared-context
- **TL;DR:** Update `skills/map/SKILL.md` (authoring/migrating `shared_context`) and `skills/induct-map/SKILL.md` (injecting `map.shared_context` + `map.refs` into Wave 1 quest subagent briefs) with `test/skills.sh` and `make check-full` gates.
- **Record:** [nodes/node-skills-1-map-and-induct-map-shared-context/NODE.md](nodes/node-skills-1-map-and-induct-map-shared-context/NODE.md)

## Scorecard

| Metric | Target |
|---|---|
| New dependencies outside `CONSTRAINTS.md` | `0` |
| Backwards-compat regressions on existing `map.json` / `test/map.sh` / `test/agy-statusline.sh` | `0` |
| `make check-full` suites passing | `100%` |
| `predictor` `shared_context` fixture round-trip fidelity | Exact (`Yojson.Safe.equal`) |

## Risks and red chair

### Constraints pass (`CONSTRAINTS.md`)
- **Result:** None. Pure OCaml (`stdlib`, `yojson`, `ounit2`, `qcheck-core`, `qcheck-ounit`), existing `bp3 map` CLI surface (signed 2026-11-30), and existing core skills (`map`, `induct-map`). Zero new languages, libraries, or surfaces.

### Common-sense pass (`CONTEXT.md`)
- **Boring alternative:** Keep a separate `docs/maps/<slug>/CONTEXT.md` listed in `refs[]` and ask `/induct-map` to read every file in `refs[]`.
- **Why we differ:** Grounded in `CONTEXT.md` Q2 (Anthropic, 2026-11-19: agents are less likely to inappropriately overwrite JSON than Markdown) and Q5 (always-loaded context beats triggered skills) plus the owner's 2026-12-02 call (Ticket `#19` superseding `#17`): structured tables like `pipelines[]` and `datasets[]` belong in typed JSON queryable via `jq` / `bp3 map r`, and `lines: string[]` keeps ASCII/Mermaid diagrams clean inside one self-contained `map.json`. External markdown docs remain supported anytime via `refs[]`.

### Adversarial red-chair findings (all settled in design)

| Severity | Attack | Settlement |
|---|---|---|
| Major | Silently ignoring unknown keys inside `shared_context` or `diagrams[i]` hides typos (`"diagram"`, `"body"`). | `parse_shared_context` and `parse_map_diagram` explicitly reject unknown keys with `E_INVALID_SPEC`, while keeping `metadata` open for arbitrary repo keys. |
| Major | Reusing `parse_string_list` for `diagrams[].lines` would `String.trim` leading spaces and reject blank lines, ruining ASCII art. | Dedicated `parse_diagram_lines` preserves each line string verbatim (allowing blank separator lines) while requiring a non-empty array with `>= 1` non-whitespace line. |
| Major | Embedding raw ASCII or nested Mermaid blocks inside `bp3 map diagram --format mermaid` corrupts valid `graph LR` syntax. | `--format mermaid` emits only safe `%% shared_diagram [<format>]: <title>` comments; `--format ascii` renders full `shared_diagrams:`; `--format json` exposes both `.shared_diagrams` and `.rollup.map.shared_context`. |
| Major | Dumping large `metadata` tables raw into `bp3 map r --format table` floods terminal scans. | `--format table` prints concise 1-line-per-key summaries (`[N items]` / `{N keys}` / inline scalars), while `--format json` emits full verbatim `metadata`. |
| Major | Modifying `bp3 map r` JSON could drift `--fast` parity or break `scripts/agy-statusline`. | Both default and `--fast` share `rollup_json`; `test/map.sh` asserts `($slow \| del(.warnings)) == ($fast \| del(.warnings))` and `test/agy-statusline.sh` runs in `map.1` acceptance. |
| Major | Coupling `bp3_quest` (`Brief.render`) to `bp3_map` would create a circular dune dependency and break `Brief.is_verbatim` cold-grader determinism. | Keep `bp3_map -> bp3_quest` strictly one-way; inject `shared_context` at the `/induct-map` wave-coordinator boundary (`skills.1`) where parallel quest desks are briefed. |

## Open questions

None — design is settled and ready for owner LGTM.

## Node diagram

```text
Wave 1:  map.1 (shared-context-schema-and-render)
             │
             ▼
Wave 2:  skills.1 (map-and-induct-map-shared-context)
```
