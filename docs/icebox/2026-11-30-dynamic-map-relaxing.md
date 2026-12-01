---
status: frozen
date: 2026-11-30
promoted: null
---

# Dynamic Map Relaxing: Dijkstra/Kahn Continuous Ready Queue for `induct-map`

## Context

Frozen during `/red-ink` Slice 1 (Shape) of `docs/quests/2026-11-30-quest-maps` (2026-11-30).

v1 of `/induct-map` uses a **batch wave barrier**: finish Wave `k` -> merge Wave `k` quests serially into `map/<slug>` -> run `make check-full` once -> launch Wave `k+1`. This keeps `owns` overlap checking static per wave and runs one clean integration verification per wave.

When tracks inside Wave `k` have highly uneven durations (e.g., `0.1 strategy-foundation` finishes in 10 minutes while `1.1 ops-mini-and-alerts` takes 45 minutes), Wave `k+1` quests that only depend on `0.1` sit idle behind `1.1`.

## Smallest workable shape

- As soon as any single quest `q` finishes Stage A `/warden`, merge `quest/<q>` into `map/<slug>`, verify `make check-full`, and mark `q` `landed_in_map`.
- Re-run `bp3 map wave` with dynamic `in_flight` overlap checking: any newly zero-indegree quest whose `owns` globs are disjoint from all currently `in_flight` quests (outside `shared_hotspots`) launches immediately onto a desk branched from the updated `map/<slug>`.

## Blockers / why frozen

- Requires `bp3 map wave` to guard newly-launching Wave `k+1` quests against still-running Wave `k` `in_flight` quests dynamically.
- Triggers per-quest integration merges and `make check-full` runs on `map/<slug>` while sibling desks are mid-flight.
- Unmeasured idle tail latency — earn the complexity only after observing real multi-wave map runs.

## Promotion trigger

Observed wall-clock tail idle wait exceeding 25% of total multi-wave `/induct-map-yolo` runtime across 2+ real map runs (e.g., `predictor` post-v0.5.0).
