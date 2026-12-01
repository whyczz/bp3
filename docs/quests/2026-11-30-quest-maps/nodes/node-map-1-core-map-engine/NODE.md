---
node: map.1
id: node-map-1-core-map-engine
kind: code
lane: standard
depends_on: []
---

# map.1 - core-map-engine

TL;DR
Create the pure OCaml library `bp3_map` (`src/map/dune`, `src/map/quest_map.ml`) implementing [docs/designs/map-spec-v1.md](../../../../designs/map-spec-v1.md) with zero I/O: parse and validate schema-v1 `map.json` (`status: proposed|active|landed|canceled`, optional `manual: bool`, `overlap_files`, rejecting reserved slugs + `bp3 map` verbs), evaluate live quest/icebox wave cohorts (with `landed_in_map` unlocking downstream waves), compute `starved` dependents and Wave 1 `wave_plan` partitions, detect same-wave `owns` path-glob overlaps honoring `overlap_files`, rewrite `map.json` status purely (`rewrite_map_status_json`), and render ASCII/Mermaid/table outputs — proven by OUnit2 and QCheck2 tests in `test/unit/test_map.ml`.

## Acceptance gates

### Design trace

1. Parse a predictor-shaped 4-track `map.json` (`version: 1`, `status: "active"`, 8 quests including `1.0` with `"manual": true`, 2 icebox entries, `overlap_files: ["README.md"]`) -> `Ok spec`.
2. Reject map IDs or quest slugs matching `bp3 map` verbs (`list`, `ls`, `r`, `read`, `diagram`, `check`, `wave`) or invalid `status`.
3. Evaluate against live states: `waves`, `ready`, `in_flight`, `ready_to_promote` (holds Wave 2), `landed_in_map` (unlocks Wave 2!), `blocked` -> `starved`, `icebox`.
4. `check` suppresses `README.md` via `overlap_files`, catches `E_OWNS_OVERLAP` on overlapping non-overlap globs (blocking `wave_plan`), detects `E_CYCLE`, `E_UNKNOWN_TRACK`, `E_UNKNOWN_DEP`, `E_MISSING_ICEBOX`, and emits `W_ICEBOX_PROMOTED`, `W_DEPENDENCY_CANCELED`, `W_EMPTY_OWNS`.
5. `rewrite_map_status_json ~new_status:Map_landed text` cleanly flips `"status"` to `"landed"` while preserving all other fields.
6. `render_ascii`, `render_mermaid`, and `render_table_*` produce deterministic views.

### Runnable goal block

- **Objective:** `Quest_map` parses/validates `map.json` v1, evaluates waves/starved/`wave_plan`, detects same-wave `owns` overlaps honoring `overlap_files`, rewrites map status purely, and renders ASCII/Mermaid/table views with zero I/O.
- **Prove by:**
  - `make check` (`dune test` runs `test/unit/test_map.ml` known cases + QCheck2 laws).
- **Done when:** Every `case_` and `law_` test in `test/unit/test_map.ml` passes and `make check` exits `0`.

## Diagram

```text
  map.json (Yojson.Safe.t)          live_facts (quest_states, external_states, map_branch, ...)
             │                                           │
             ▼                                           ▼
     Quest_map.parse ──(Error E_INVALID_SPEC)    Quest_map.evaluate(spec, live_facts)
             │                                           │
             └───────────────────┬───────────────────────┘
                                 ▼
                eval_result { waves, ready, in_flight, ready_to_promote,
                              landed_in_map, starved, icebox, quests_live }
                                 │
          ┌──────────────────────┼──────────────────────┬──────────────────────┐
          ▼                      ▼                      ▼                      ▼
   Quest_map.check       Quest_map.wave_plan    Quest_map.rollup_json  Quest_map.render_*
   (cycles, refs,        (hard-gated Wave 1     (machine verdict)      (ascii, mermaid,
    overlap_files DP)     launch partitions)                            table views)
```

## Mechanism (Python pseudocode)

```python
MapStatus = Literal["proposed", "active", "landed", "canceled"]
QuestStatus = Literal[
    "landed",           # promoted on master (satisfies downstream deps)
    "landed_in_map",    # ledger landed AND merged into map/<slug> (satisfies downstream deps)
    "ready_to_promote", # bp3 q rollup landed, not yet merged into map/<slug> or master
    "active", "blocked", "proposed", "planned", "icebox", "canceled",
]

def is_overlap_file(overlap_files: list[str], g: str) -> bool:
    norm_g = normalize_glob_str(g)
    wc = has_wildcard(norm_g)
    return any(
        norm_g == normalize_glob_str(h)
        or (not wc and glob_matches(normalize_glob_str(h), norm_g))
        for h in overlap_files
    )
```

## Tables

| Field | Value |
|---|---|
| Intent | Pure `bp3_map` core library (`src/map/quest_map.ml`) + unit/property tests (`test/unit/test_map.ml`) |
| Kind | `code` |
| Lane | `standard` |
| Output | `src/map/dune`, `src/map/quest_map.ml`, `test/unit/dune`, `test/unit/test_map.ml` |
| Acceptance | `make check` green with all `test_map.ml` known cases + QCheck2 laws passing |
| Depends on | none |

## Context & edge cases

- **Module naming:** `Quest_map` (`src/map/quest_map.ml`) inside unwrapped library `bp3_map` avoids shadowing `Stdlib.Map`.
- **Reserved slugs:** Reject `Store.reserved_slugs` AND `bp3 map` verbs (`list`, `ls`, `r`, `read`, `diagram`, `check`, `wave`) for `map.id` and `quest.slug`.
- **Test split:** Known cases (predictor 4-track golden, invalid parses, glob boundaries, `overlap_files`, `rewrite_map_status_json`, renderers) + QCheck2 laws (`law_globs_overlap_symmetric`, `law_globs_overlap_reflexive`, `law_waves_cover_acyclic_runnable`, `law_cycle_detected`).
