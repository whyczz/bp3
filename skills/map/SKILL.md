---
name: map
description: "Author or migrate a multi-quest bp3 map at docs/maps/<slug>/map.json via the uniform Pass Sandwich (3-agent Entry Pass, tracks/owns/typed chapters, 2-agent Cold Exit Pass, wave validation, and recursive `bp3 red-ink --map` handoff)."
---

# Map

```text
direction or docs/ROADMAP.md
  |
  +-> ENTRY PASS (`bp3 pass render map --stage entry --intent "..."`): [codebase-spirit] || [external-sota] || [simplifier] (+ custom)
  v
  draft desk -> tracks, flat owns, overlap_files, typed chapters -> docs/maps/<slug>/map.json
  |
  +-> EXIT PASS (`bp3 pass render map --stage exit --map <slug>`): [red-chair] || [simplifier] (+ custom)
  v
  bp3 map check + bp3 map diagram -> [POST PASS: auto-warden-hci] -> /red-ink --map or /induct-map
```

```python
def map_skill(direction: str) -> str:
    prepare_draft_desk("map-<slug>")              # keep master clean
    pf_passes = run("bp3 pass render map --stage entry --intent ...")
    pf = parallel([invoke_subagent(p.model, p.prompt_stub) for p in pf_passes.passes if not p.skipped])  # Pi: bp3_subagent(action="run", ...)
    spec = build_map_v1(direction, pf)            # tracks, flat owns, overlap_files, typed chapters, manual
    write_json(f"docs/maps/{spec['id']}/map.json", spec)
    ex_passes = run(f"bp3 pass render map --stage exit --map {spec['id']}")
    findings = parallel([invoke_subagent(p.model, p.prompt_stub) for p in ex_passes.passes if not p.skipped])
    spec = apply_cuts_and_record(spec, findings)  # chapters.red_chair.findings[]
    write_json(f"docs/maps/{spec['id']}/map.json", spec)
    assert run(f"bp3 map check {spec['id']}").ok  # hard gate: cycles, deps, owns overlaps, chapters
    diagram = run(f"bp3 map diagram {spec['id']} --format ascii")
    return present_for_owner_approval(spec, diagram)
```

One output: a validated `docs/maps/<slug>/map.json` governing multi-quest waves (and ready for recursive `bp3 red-ink start --map <slug>`). Wave execution lives in `/induct-map` (or `/induct` unattended by default; `/induct-human-in-loop` for interactive pauses).

Scope: active in git repos with `backpack.json` at root; stay dormant in non-bp3 repos.

## When this fires

| Case | Fire |
|---|---|
| "plan a roadmap / multi-quest map", "migrate ROADMAP.md", `/map` | this skill |
| single quest spec with nodes and acceptance gates | `quest` |
| interactive slice-by-slice review of a map + its proposed quests | `red-ink` (`bp3 red-ink start --map <slug>`) |
| shelving one unready idea / executing Wave 1 | `icebox` / `induct` (`induct-map` / `induct-human-in-loop`) |

## Uniform middleware pass sandwich

| Stage | Middleware passes | Output / gate |
|---|---|---|
| **Entry Pass** | `bp3 pass render map --stage entry --intent "<direction>"` (`backpack.json#planning.passes.entry`; fan out returned 3-line `prompt_stub`s verbatim in parallel) | Grounds repo state, `context.json`, prior quests/maps/icebox, and SOTA; populates `chapters.shape.preflight_research` (allowing child quests to inherit via `mode: "waived", from_map: "<slug>"`) and challenges stale constraints (`craft.challenge-stale-constraints`). |
| **Core Work** | Tracks, flat `owns`, `overlap_files`, and unified typed `chapters` | Authors `map.json` v1 with typed `chapters: { shape?, contract?, design?, decisions?, red_chair? }` reusing `Quest_spec` decoders (never duplicating contract/design/decisions inside untyped `shared_context.metadata`). |
| **Exit Pass** | `bp3 pass render map --stage exit --map <slug>` (`backpack.json#planning.passes.exit`; fan out returned 3-line `prompt_stub`s verbatim in parallel) | Attacks same-wave hidden conflicts, unnecessary serial deps, and complected layers (`craft.simple-made-easy-density`); records cuts in `chapters.red_chair.findings[]` (`simplifier.*`); verified by `bp3 map check <slug>`. |
| **Post Pass** | `[auto-warden-hci]` (if multi-turn) | Run `bp3 warden human-log --session latest` to capture planning friction; hand off to `/red-ink` (`bp3 red-ink start --map <slug>`) for recursive map + child quest review. |

## Procedure

| # | Step | Gate before moving on |
|---|---|---|
| 0 | Clean-runway guard: if on `master`/`main`, run `bp3 harness desk prepare --draft map-<slug>` before writing any file (skip if already in a non-master worktree) | draft desk active; on owner approval, commit cleanly and run `bp3 harness desk land --draft map-<slug>` |
| 1 | Entry Pass: run `bp3 pass render map --stage entry --intent "<direction>"` and fan out returned `prompt_stub`s verbatim in parallel; inspect `bp3 config` (`lifecycle`, `repo_config.planning.passes`, Repo Book `context.json` — `chapters.terms`, `chapters.rules`, `chapters.grading`, `chapters.craft`, `chapters.claims`), `docs/quests/*/quest.json`, `docs/icebox/*.json`, `docs/maps/`, `bp3 ticket list`, any `docs/ROADMAP.md`, and SOTA | every referenced slug, external prereq, and icebox path exists or is planned; `chapters.shape.preflight_research` grounded |
| 2 | Partition tracks & quests: group quests into tracks, declare `depends_on` (map-local or external landed quests), set optional root `"lifecycle": "alpha" \| "beta" \| "prod"` when overriding the repo stage, expand owned surfaces into flat `owns` globs (`*`, `?`, `**`; no `{a,b}` braces), list shared landing files in `overlap_files`, set `"manual": true` on owner/hardware quests, and author typed `chapters: { shape?, contract?, design?, decisions?, red_chair? }` | zero brace globs; every quest slug is valid (not a `bp3 map` verb); zero duplicate contract/design/decisions in `shared_context.metadata` |
| 3 | Exit Pass: write draft `map.json`, run `bp3 pass render map --stage exit --map <slug>`, and fan out returned `prompt_stub`s verbatim in parallel (`red-chair` \|\| `simplifier` + any custom passes); attack same-wave hidden conflicts, unnecessary serial deps, and complected abstractions; record in `chapters.red_chair` | every critical/major overlap resolved via `depends_on`, split `owns`, or `overlap_files`; zero unresolved critical/major `chapters.red_chair` findings |
| 4 | Write `docs/maps/<slug>/map.json` (schema `version: 1` below) with `id == <slug>` and `status: "proposed"` (`map.json` stays read-only `proposed` in git; `bp3 map start <slug>` activates it in `bp3.sqlite`) | valid JSON matching folder slug |
| 5 | Validate & visualize: run `bp3 map check <slug>` (or `--file docs/maps/<slug>/map.red-ink.json` for an uncommitted working copy, or fail-closed `--branch <ref>` reading `map.json`/quests/icebox strictly from `<ref>`; mutually exclusive), `bp3 map diagram <slug> --format ascii`, and `bp3 map wave <slug>` | `bp3 map check` exits `0` with canonical `graph_digest` + `source` and zero errors (`E_CYCLE`, `E_UNKNOWN_DEP`, `E_OWNS_OVERLAP`, `E_LIFECYCLE_MISSING`, or `E_INVALID_SPEC` on invalid `chapters` or missing quest `blast_radius` under `quest > map > repo` lifecycle) |
| 6 | Hand to owner for approval (or recursive `bp3 red-ink start --map <slug>` review) with the ASCII diagram, effective lifecycle, Wave 1 launch plan (`launchable`, `manual_ready`, `needs_framing`), and `overlap_files` rationale; on approval, land the draft desk onto `master` | owner LGTM; wave execution starts only on `/induct` (or `/induct-human-in-loop`) |

## Schema v1 (`docs/maps/<slug>/map.json`)

```json
{
  "version": 1,
  "id": "2026-11-30-post-v050",
  "title": "Post-v0.5.0 Multi-Quest Map",
  "tldr": "One-line strategic outcome for this map.",
  "context": "Invariants, architecture boundaries, and non-goals.",
  "refs": ["docs/dossiers/example.md"],
  "shared_context": {
    "prose": "Shared cross-track architecture invariants and lifecycle posture.",
    "diagrams": [
      {
        "title": "Layered Architecture",
        "format": "ascii",
        "lines": ["Layer 2: Pure Domain Core", "         ^", "Layer 1: Thin Edge I/O"]
      }
    ],
    "metadata": {
      "lifecycle": "alpha",
      "pipelines": [{"track": "0.1", "module": "Core.Pipeline"}]
    }
  },
  "chapters": {
    "shape": {
      "problem": "...", "goal": "...", "success_picture": ["..."],
      "preflight_research": { "mode": "full", "summary": "...", "files_read": ["src/..."], "sota_refs": [{ "source": "https://...", "takeaway": "..." }] }
    },
    "contract": { "inputs": ["..."], "outputs": ["..."], "error_codes": ["..."] },
    "design": { "summary": "...", "data_models": ["..."], "state_machine": ["..."], "functions": ["..."] },
    "decisions": [{ "topic": "...", "before": "...", "after": "...", "owner_words": "...", "date": "YYYY-MM-DD" }],
    "red_chair": { "findings": [], "open_questions": [], "context_citations": [] }
  },
  "status": "proposed",
  "lifecycle": "alpha",
  "overlap_files": ["README.md", "test/suites.tsv"],
  "tracks": [
    {"id": "core", "title": "Track 0: Core", "context": "Foundational contracts"}
  ],
  "quests": [
    {
      "slug": "2026-11-30-foundation",
      "label": "0.1",
      "track": "core",
      "summary": "Core contracts and types.",
      "depends_on": ["2026-11-24-already-landed-prereq"],
      "owns": ["src/core/**"],
      "manual": false
    },
    {
      "slug": "future-backlog-slot",
      "label": "2.0",
      "track": "core",
      "summary": "Frozen until trigger fires.",
      "depends_on": ["2026-11-30-foundation"],
      "owns": [],
      "icebox": ["docs/icebox/2026-11-24-future.json"],
      "trigger": "Disk usage > 10 GB"
    }
  ]
}
```

### Field rules

| Field | Rule |
|---|---|
| `version` | Must be `1`. |
| `id` | Valid bp3 slug (cannot be `list\|ls\|r\|read\|diagram\|check\|wave\|start\|unlock\|merged\|wave-pass\|cancel`); must match folder `docs/maps/<id>/map.json`. |
| `status` | `proposed \| active \| landed \| canceled` (exact `quest.json` vocabulary). `map.json` stays read-only `"proposed"` during execution while live `"active"` / `"canceled"` state lives in `bp3.sqlite` (`bp3 map start <slug>` / `bp3 map cancel <slug>`). Omitting `<slug>` on `bp3 map r\|diagram\|check\|wave` auto-selects the sole SQLite `"active"` map (`E_AMBIGUOUS_MAP` if >1). `bp3 release --map <slug>` promotes once and stamps `map.json` `"landed"`. |
| `lifecycle` | Optional `"alpha" \| "beta" \| "prod"` override (inherits `backpack.json` `lifecycle`; zero implicit defaults). `bp3 map check` enforces quest `blast_radius` under `quest > map > repo` lifecycle; `bp3 release --map` soft-clamps pre-prod `major -> minor` (`W_PRE_PROD_MAJOR_CLAMPED`) unless `--bump major` is passed. |
| `chapters` | Optional typed chapters (`shape?`, `contract?`, `design?`, `decisions?`, `red_chair?`) reusing `Quest_spec` decoders. Validated by `bp3 map check` (blocks unresolved critical/major `red_chair` findings and open questions) and walked recursively by `bp3 red-ink start --map <slug>`. |
| `shared_context` | Optional structured cross-track context (`prose`, `diagrams` with `diagrams[].lines`, `metadata`; unknown keys fail `E_INVALID_SPEC`). Keep `metadata` for non-chapter tables/registries — put contract/design/decisions in typed `chapters`. |
| `overlap_files` / `owns` | `overlap_files` excludes shared landing-time hotspots from same-wave `E_OWNS_OVERLAP` (never broad `**`). `owns` uses flat repo-relative globs (`*`, `?`, `**`; no `{a,b}` braces). |
| `manual` / `icebox` | `manual: true` routes Wave 1 ready quests to `manual_ready`. `icebox` / `trigger` marks frozen backlog slots skipped by wave execution and recursive `bp3 red-ink --map`. |

## Migrating a `docs/ROADMAP.md`

1. Open a draft desk (`bp3 harness desk prepare --draft map-<slug>`) and `mkdir -p docs/maps/<slug>`.
2. Translate 1:1: overview/invariants -> `tldr`, `context`, `refs`, `shared_context` (`prose`, `diagrams[].lines`, `metadata`) and typed `chapters`; track sections -> `tracks[]`; quest rows -> `quests[]` with flat `owns[]` (expand `{a,b}` braces), `overlap_files[]`, `"manual": true`, and `icebox`/`trigger`.
3. Validate with `bp3 map check <slug>`, `bp3 map diagram <slug> --format ascii`, and `bp3 map wave <slug>`, then retire `docs/ROADMAP.md`.

## Traps

| Case | Move |
|---|---|
| `{a,b}` brace syntax inside `owns` | Expand to flat entries (`a/**`, `b/**`); `bp3 map check` rejects braces |
| Duplicating contract/design/decisions in `shared_context.metadata` | Move into typed `map.json#chapters` and delete the legacy metadata keys |
| Two `"active"` maps at once | Finish (`bp3 release --map <slug>`) or cancel (`bp3 map cancel <slug> --reason "..."`), or pass `<slug>` explicitly |
| Trying to execute waves inside `/map` | Stop after approval & draft-desk land; run `/red-ink --map` to review or `/induct` (or `/induct-human-in-loop`) to execute Wave 1 |
