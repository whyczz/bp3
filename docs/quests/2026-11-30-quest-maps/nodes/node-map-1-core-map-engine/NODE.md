---
node: map.1
id: node-map-1-core-map-engine
kind: code
lane: standard
depends_on: []
---

# map.1 - core-map-engine

TL;DR
Create the pure OCaml library `bp3_map` (`src/map/dune`, `src/map/quest_map.ml`) implementing [docs/designs/map-spec-v1.md](../../../../designs/map-spec-v1.md) with zero I/O: parse and validate schema-v1 `map.json` (including optional `manual: bool`), evaluate live quest/icebox wave cohorts, compute `starved` dependents and Wave 1 `wave_plan` launch partitions, detect same-wave `owns` path-glob overlaps while honoring `shared_hotspots`, produce typed `check` verdicts, and render ASCII, Mermaid, and table outputs — verified by OUnit2 and QCheck2 tests in `test/unit/test_map.ml`.

## Acceptance gates

### Design trace

1. Parse a predictor-shaped 4-track `map.json` (`version: 1`, 8 quests including `1.0` with `"manual": true`, 2 icebox entries, `shared_hotspots: ["README.md"]`) -> `Ok spec`.
2. Evaluate against live states (`all proposed`, icebox entries `icebox`, external prereq `q-courier` `landed`):
   - `waves = [["0.1", "1.0", "1.1", "2.2"], ["2.1", "3.1", "3.2"], ["2.3"]]`
   - `ready = ["0.1", "1.0", "1.1", "2.2"]`, `in_flight = []`, `icebox = ["1.2", "4.0"]`.
   - `wave_plan` (clean check): `launchable = ["0.1", "1.1", "2.2"]`, `manual_ready = ["1.0"]`, `in_flight = []`, `needs_framing = []`, `waiting_promotion = []`, `next_wave_preview = ["2.1", "3.1", "3.2"]`.
3. Flip `0.1` to `active` -> `0.1` stays in `waves[0]` and moves into `in_flight`; `launchable` drops `0.1`.
4. Flip `0.1` to `ready_to_promote` -> `0.1` moves into `waiting_promotion`; Wave 2 (`2.1`, `3.1`, `3.2`) stays held until `0.1` becomes `landed`.
5. Run `check` when `0.1` owns `["libs/desk/spec.ml", "README.md"]` and `1.1` owns `["libs/ui/**", "README.md"]` -> `errors = []` (`README.md` suppressed by `shared_hotspots`). Add `"libs/desk/**"` to `1.1.owns` -> `E_OWNS_OVERLAP` reported for wave 1 pair `(0.1, 1.1)` and `wave_plan` sets `ok = false`.
6. Run `render_ascii` and `render_mermaid` -> deterministic output containing tracks, live statuses, deps, waves, starved notes, and icebox triggers.

### Runnable goal block

- **Objective:** `Quest_map` parses and validates `map.json` v1 specs, computes parallel waves, starved quests, and Wave 1 launch partitions (separating `manual: true` quests) from live quest states, detects same-wave `owns` path-glob overlaps while honoring `shared_hotspots`, and renders ASCII, Mermaid, and table outputs with zero I/O.
- **Prove by:**
  - `make check` (`dune test` runs `test/unit/test_map.ml` covering schema validation, cycle detection, live state transitions, external deps, `wave_plan` partitioning, glob overlap edge cases, hotspot suppression, renderers, and QCheck2 laws).
- **Done when:** Every `case_` and `law_` test in `test/unit/test_map.ml` passes and `make check` exits `0`.

## Diagram

```text
  map.json (Yojson.Safe.t)          live_facts (quest_slug -> quest_status, icebox_status)
             │                                           │
             ▼                                           ▼
     Quest_map.parse ──(Error E_INVALID_SPEC)    Quest_map.evaluate(spec, live_facts)
             │                                           │
             └───────────────────┬───────────────────────┘
                                 ▼
                eval_result { waves, ready, in_flight, ready_to_promote,
                              starved, icebox, quests_live }
                                 │
          ┌──────────────────────┼──────────────────────┬──────────────────────┐
          ▼                      ▼                      ▼                      ▼
   Quest_map.check       Quest_map.wave_plan    Quest_map.rollup_json  Quest_map.render_*
   (cycles, refs,        (hard-gated Wave 1     (machine verdict)      (ascii, mermaid,
    same-wave owns)       launch partitions)                            table views)
```

## Mechanism (Python pseudocode)

```python
QuestStatus = Literal[
    "landed",           # promoted on master (satisfies downstream deps)
    "landed_in_map",    # ledger landed AND merged into map/<slug> (satisfies downstream deps on map branch!)
    "ready_to_promote", # bp3 q rollup landed, not yet merged into map/<slug> or master
    "active",           # bp3 q in flight
    "blocked",          # bp3 q blocked (surfaces starved dependents)
    "proposed",         # docs/quests/<slug> exists, not yet inducted
    "planned",          # named in map, not yet framed
    "icebox",           # frozen with icebox file(s) + trigger
    "canceled",         # QUEST.md status: canceled or ledger deleted
]

@dataclass(frozen=True)
class MapQuestSpec:
    slug: str                       # valid slug, unique in map
    label: str | None               # optional short label, e.g. "0.1"
    track: str                      # must exist in map.tracks
    summary: str                    # non-empty 1-line summary
    depends_on: list[str]           # map slugs or external landed quest slugs
    owns: list[str]                 # flat path globs (trailing '/' -> '/**')
    manual: bool = False            # true -> manual_ready instead of launchable
    icebox: list[str] = ()          # optional docs/icebox/*.md paths
    trigger: str | None = None      # optional promotion trigger text

def wave_plan(spec: MapSpec, ev: EvalResult, chk: CheckResult) -> WavePlan:
    if chk.errors:
        return WavePlan(ok=False, errors=chk.errors, warnings=chk.warnings)
    w1 = ev.waves[0] if ev.waves else []
    w2 = ev.waves[1] if len(ev.waves) > 1 else []
    by_slug = {q.spec.slug: q for q in ev.quests_live}
    return WavePlan(
        ok=True,
        wave=1,
        launchable=[s for s in w1 if by_slug[s].status == "proposed" and not by_slug[s].spec.manual],
        manual_ready=[s for s in w1 if by_slug[s].status == "proposed" and by_slug[s].spec.manual],
        in_flight=[s for s in w1 if by_slug[s].status in ("active", "blocked", "ready_to_promote")],
        needs_framing=[s for s in w1 if by_slug[s].status == "planned"],
        waiting_promotion=ev.ready_to_promote,
        next_wave_preview=w2,
        warnings=chk.warnings,
    )
```

## Tables

| Field | Value |
|---|---|
| Intent | Pure `bp3_map` core library (`src/map/quest_map.ml`) + unit/property tests (`test/unit/test_map.ml`) |
| Kind | `code` |
| Lane | `standard` |
| Output | `src/map/dune`, `src/map/quest_map.ml`, `test/unit/dune` update, `test/unit/test_map.ml` |
| Acceptance | `make check` green with all `test_map.ml` unit, golden, and QCheck2 cases passing |
| Depends on | none |

### Diagnostic codes emitted by `Quest_map.check`

| Code | Level | Condition |
|---|---|---|
| `E_INVALID_SPEC` | error | Malformed JSON, `version <> 1`, invalid/duplicate slug, empty required field (`id`, `title`, `tldr`, `context`, `summary`), invalid `status`, or self-dependency. |
| `E_UNKNOWN_TRACK` | error | `quest.track` is not in `map.tracks`. |
| `E_UNKNOWN_DEP` | error | `dep` in `quest.depends_on` is neither in `map.quests` nor present in `external_states`. |
| `E_CYCLE` | error | Directed cycle detected across `map.quests` `depends_on` edges (reports cycle path). |
| `E_OWNS_OVERLAP` | error | Two distinct quests in the same `wave` declare non-hotspot `owns` globs that overlap (`globs_overlap g1 g2 = true`). Reports `wave` (1-based), `quest_a`, `quest_b`, `glob_a`, `glob_b`. |
| `E_MISSING_ICEBOX` | error | `icebox` path listed on an `icebox`-status entry does not exist (passed via `live_facts.missing_icebox`). |
| `W_ICEBOX_PROMOTED` | warning | Entry lists `icebox` path(s), yet a matching `docs/quests/<slug>/` exists or icebox frontmatter has `promoted:` set. |
| `W_DEPENDENCY_CANCELED` | warning | A non-canceled quest depends on a `canceled` quest. |
| `W_EMPTY_OWNS` | warning | A wave with `>= 2` parallel quests contains a runnable quest with empty `owns: []`. |

## Context & edge cases

- **Module naming:** Name the OCaml module `Quest_map` (`src/map/quest_map.ml`) inside unwrapped library `bp3_map` so it never shadows `Stdlib.Map` (mirroring `src/warden/dune` with `(libraries bp3_quest yojson unix)`).
- **Zero I/O in `Quest_map`:** All filesystem/git facts pass in via a pure `live_facts` record (`quest_states`, `external_states`, `node_counts`, `has_quest_json`, `missing_icebox`, `promoted_icebox`).
- **Glob edge cases:** Normalize trailing `/` -> `/**` and strip leading `./`; `*` and `?` never cross `/`; `**` matches 0 or more whole segments; `is_hotspot` suppresses exact normalized matches or concrete non-wildcard paths matched by a hotspot glob.
- **QCheck2 property laws (in `test/unit/test_map.ml`):**
  1. `law_globs_overlap_symmetric`: `globs_overlap a b = globs_overlap b a`.
  2. `law_globs_overlap_reflexive`: non-empty normalized glob always overlaps itself.
  3. `law_waves_cover_acyclic_runnable`: for any generated acyclic DAG of runnable quests with no `blocked` nodes, `List.concat waves` is a permutation of all runnable quests and every dep appears in an earlier wave.
  4. `law_cycle_detected`: adding a back-edge to a generated DAG always triggers `E_CYCLE`.
