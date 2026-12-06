---
name: map
description: "Author or migrate a multi-quest bp3 map at docs/maps/<slug>/map.json with tracks, flat owns globs, overlap_files, and wave validation."
---

# Map

```text
direction or docs/ROADMAP.md
    |
    v
draft desk -> ground -> tracks & owns -> red chair -> docs/maps/<slug>/map.json
                                                              |
                                             bp3 map check + bp3 map diagram
                                                              |
                                                       owner approves
                                                              |
                                                  /induct-map runs Wave 1
```

```python
def map_skill(direction: str) -> str:
    prepare_draft_desk("map-<slug>")              # keep master clean
    ground = inspect(repo, "docs/quests/", "docs/icebox/", "bp3 ticket list", "context.json")
    spec = build_map_v1(direction, ground)        # status, tracks, flat owns, overlap_files, manual
    spec = red_chair_waves(spec)                  # hidden file overlap & wave coupling
    write_json(f"docs/maps/{spec['id']}/map.json", spec)
    assert run(f"bp3 map check {spec['id']}").ok  # hard gate: cycles, deps, owns overlaps
    diagram = run(f"bp3 map diagram {spec['id']} --format ascii")
    return present_for_owner_approval(spec, diagram)
```

One output: a validated `docs/maps/<slug>/map.json` governing multi-quest waves. Wave execution lives in `/induct-map` (or `/induct` / `/induct-yolo`).

Scope: active in git repos with `backpack.json` at root; stay dormant in non-bp3 repos.

## When this fires

| Case | Fire |
|---|---|
| "plan a roadmap / multi-quest map", "migrate ROADMAP.md", `/map` | this skill |
| single quest spec with nodes and acceptance gates | `quest` |
| shelving one unready idea | `icebox` |
| executing Wave 1 of an approved map | `induct` / `induct-yolo` (routes to `induct-map` / `induct-map-yolo`) |

## Procedure

| # | Step | Gate before moving on |
|---|---|---|
| 0 | Clean-runway guard: if on `master`/`main`, run `bp3 harness desk prepare --draft map-<slug>` before writing any file (skip if already in a non-master worktree) | draft desk active; on owner approval, commit cleanly and run `bp3 harness desk land --draft map-<slug>` |
| 1 | Ground the repo: inspect `bp3 config` (`lifecycle` + Repo Book `context.json` — `chapters.terms`, `chapters.rules`, `chapters.grading`, `chapters.claims`), existing `docs/quests/*/quest.json`, `docs/icebox/*.json`, `docs/maps/`, `bp3 ticket list`, and any existing `docs/ROADMAP.md` | every referenced slug, external prereq, and icebox path exists or is explicitly planned; repo lifecycle is known |
| 2 | Partition tracks & quests: group quests into tracks, declare `depends_on` (map-local or external landed quests), set optional root `"lifecycle": "alpha" \| "beta" \| "prod"` when the map overrides the repo stage (e.g. an `"alpha"` feature map inside a `"prod"` repo, paving the road to feature flags), expand every owned surface into flat `owns` globs (`*`, `?`, `**`; no `{a,b}` braces), list landing-time shared files in `overlap_files`, and set `"manual": true` on owner/hardware quests | zero brace globs; every quest slug is a valid bp3 slug (not a `bp3 map` verb) |
| 3 | Red-chair wave coupling: attack same-wave hidden conflicts (shared registries, barrel files, lockfiles, tests) and unnecessary serial dependencies before writing JSON | every critical/major overlap resolved via `depends_on`, split `owns`, or `overlap_files` |
| 4 | Write `docs/maps/<slug>/map.json` (schema `version: 1` below) with `id == <slug>` and `status: "proposed"` (`map.json` stays read-only `proposed` in git; `bp3 map start <slug>` activates it in `bp3.sqlite`) | valid JSON matching folder slug |
| 5 | Validate & visualize: run `bp3 map check <slug>`, `bp3 map diagram <slug> --format ascii`, and `bp3 map wave <slug>` | `bp3 map check` exits `0` with zero errors (`E_CYCLE`, `E_UNKNOWN_DEP`, `E_OWNS_OVERLAP`, `E_LIFECYCLE_MISSING`, or `E_INVALID_SPEC` when a quest omits required `blast_radius` under its resolved `quest > map > repo` lifecycle) |
| 6 | Hand to owner for approval with the ASCII diagram, effective lifecycle (`map` vs `repo`, plus any quest overrides), Wave 1 launch plan (`launchable`, `manual_ready`, `needs_framing`), and `overlap_files` rationale; on approval, land the draft desk onto `master` | owner LGTM; wave execution starts only on `/induct` / `/induct-yolo` |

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
        "lines": [
          "Layer 2: Pure Domain Core",
          "         ^",
          "Layer 1: Thin Edge I/O"
        ]
      }
    ],
    "metadata": {
      "lifecycle": "alpha",
      "pipelines": [{"track": "0.1", "module": "Core.Pipeline"}]
    }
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
      "slug": "2026-11-30-hardware-bringup",
      "label": "1.0",
      "track": "core",
      "summary": "Physical host setup (human-actor nodes).",
      "depends_on": [],
      "owns": ["ops/HOST.md"],
      "manual": true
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
| `status` | `proposed \| active \| landed \| canceled` (exact `quest.json` vocabulary). `map.json` stays read-only `"proposed"` during execution while live `"active"` / `"canceled"` state lives in `bp3.sqlite` (`bp3 map start <slug>` / `bp3 map cancel <slug>`). Omitting `<slug>` on `bp3 map r\|diagram\|check\|wave` auto-selects the sole SQLite `"active"` map (`E_AMBIGUOUS_MAP` if >1). `bp3 release --map <slug>` promotes the completed map onto `master` once and stamps `map.json` `"landed"`. |
| `lifecycle` | Optional `"alpha" \| "beta" \| "prod"` override (inherits `backpack.json` `lifecycle` when omitted; zero implicit defaults). Lets an `"alpha"` feature map live inside a `"prod"` repo (paving the road to feature flags); `bp3 map check` enforces quest `blast_radius` against each quest's resolved `quest > map > repo` lifecycle, and `bp3 release --map` soft-clamps pre-prod `major -> minor` (`W_PRE_PROD_MAJOR_CLAMPED`) unless explicit `--bump major` is passed. |
| `shared_context` | Optional structured cross-track context object (only keys `prose`, `diagrams`, `metadata`; unknown keys fail `E_INVALID_SPEC`). Each `diagrams[]` entry accepts only `title` (non-empty), `format` (`"ascii" \| "mermaid"`), and `lines` (non-empty `string[]` preserving indentation/blank lines, `>= 1` non-whitespace line). `metadata` is an open JSON object for typed registries/tables. Surfaced in `bp3 map r`, `bp3 map diagram`, and `/induct-map` wave briefs. |
| `overlap_files` | Shared landing-time paths/globs excluded from same-wave `E_OWNS_OVERLAP`. Never use broad `**` here. |
| `owns` | Flat repo-relative globs (`*`, `?`, `**`; trailing `/` normalizes to `/**`; no `{a,b}` brace expansion). |
| `manual` | `true` routes Wave 1 ready quests to `manual_ready` instead of unattended `launchable`. |
| `icebox` / `trigger` | Frozen backlog slots; skipped by wave execution and map release completeness checks. |

## Migrating a `docs/ROADMAP.md`

1. Open a draft desk: `bp3 harness desk prepare --draft map-<slug>` and `mkdir -p docs/maps/<slug>`.
2. Translate 1:1:
   - Overview & invariants -> root `tldr`, `context`, `refs`.
   - Cross-cutting architecture prose, ASCII/Mermaid diagrams, and shared contract tables (pipelines, datasets, registries) -> root `shared_context` (`prose`, `diagrams[].lines`, `metadata`) inside `map.json` (shared architectural context lives right inside `map.json`; external long-form docs stay in `refs[]`).
   - Track sections -> `tracks[]`.
   - Quest rows -> `quests[]` (`slug` = `docs/quests/<slug>` folder, `depends_on` includes landed external prereqs).
   - Manual/hardware quests -> `"manual": true`.
   - Owned surface column -> expand brace syntax (`libs/{a,b}/`) into flat `owns[]` entries (`"libs/a/**"`, `"libs/b/**"`).
   - Shared landing-time hotspots -> `overlap_files[]`.
   - Frozen backlog rows -> `quests[]` entries with `"icebox": ["docs/icebox/..."]` and `"trigger": "..."`.
3. Validate with `bp3 map check <slug>`, `bp3 map diagram <slug> --format ascii`, and `bp3 map wave <slug>`.
4. Retire `docs/ROADMAP.md` (delete it or replace with a 3-line pointer to `bp3 map diagram`) so prose cannot drift from live quest state.

## Traps

| Case | Move |
|---|---|
| `{a,b}` brace syntax inside `owns` | Expand to separate flat entries (`a/**`, `b/**`); `bp3 map check` rejects braces |
| Two `"active"` maps at once | Finish (`bp3 release --map <slug>`) or cancel (`bp3 map cancel <slug> --reason "..."`) the older one in SQLite, or pass `<slug>` explicitly |
| Trying to execute waves inside `/map` | Stop after approval & draft-desk land; run `/induct` or `/induct-yolo` to execute Wave 1 |
