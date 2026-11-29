---
node: warden.1
title: prefer-grade-active-seconds
kind: code
lane: standard
status: proposed
---

# `warden.1 - prefer-grade-active-seconds`

**TL;DR**
Update `Warden.plug_cycle_outlier` and `Warden.plug_grade_inversion` (`src/warden/warden.ml`) to prefer `grade.active_s` (and `author.active_s` for inversion) when present, with 100% legacy fallback to `wall_s` when `active_s` is absent.

## Acceptance gates (design trace)

```text
1. Stalled grade (single-cli cli.1 c2 shape):
   samples = [grade.wall_s=1312, grade.active_s=95, author.wall_s=623, author.active_s=540]
   -> plug_cycle_outlier: 95s <= 300s -> []
   -> plug_grade_inversion: 95s <= 180s -> []

2. Genuinely slow active grade:
   samples = [grade.wall_s=350, grade.active_s=340, author.wall_s=500, author.active_s=480]
   -> plug_cycle_outlier: 340s > 300s -> Major finding (observed="340s grade active", threshold="> 300s grade active")

3. Active grade inversion:
   samples = [grade.wall_s=250, grade.active_s=240, author.wall_s=600, author.active_s=100]
   -> plug_grade_inversion: 240s > 180s && 240s > 1.5 * 100s -> Major finding (observed="grade 240s vs author 100s (2.40x)")

4. Legacy metrics.jsonl (no grade.active_s / no author.active_s):
   samples = [grade.wall_s=340, author.wall_s=100]
   -> plug_cycle_outlier: falls back to grade.wall_s -> Major finding (observed="340s grade wall", threshold="> 300s grade wall")
   -> plug_grade_inversion: falls back to wall_s -> Major finding (observed="grade 340s vs author 100s (3.40x)")
```

Runnable goal block:
- **objective:** Warden suppresses sleep/API-stall false positives in `cycle_outlier` and `grade_inversion` when `grade.active_s` is present, still flags genuinely slow active grades, and preserves exact legacy `wall_s` fallback.
- **prove by:** `make check` (`test/unit/test_warden.ml`: stalled grade suppression, genuinely slow active grade, active-vs-active inversion, per-cycle mixed legacy/active fallback, QCheck2 law); `make check-full` (all suites including `test/warden.sh`).
- **done when:** All new and existing `test_warden.ml` cases and `make check-full` pass 100%.

## Diagram

```text
ne.ne_samples
   |
   +--> plug_cycle_outlier (per cycle c):
   |      grade.active_s for c present?
   |        yes -> compare active_s > ev_grade_wall_s  ("grade active")
   |        no  -> compare grade.wall_s > ev_grade_wall_s ("grade wall")
   |
   +--> plug_grade_inversion (per node):
          grade_time  = sum(grade.active_s)  if any grade.active_s  else sum(grade.wall_s)
          author_time = sum(author.active_s) if any author.active_s else sum(author.wall_s)
          fire if (grade_time > 180 && author_time > 0 && grade_time > 1.5 * author_time)
               || (grade.tokens_out > 25k && author.tokens_out > 0 && grade.tokens_out > author.tokens_out)
```

## Pseudocode

```python
@dataclass(frozen=True)
class TimeMeasure:
    value: float
    kind: Literal["active", "wall"]

def pick_cycle_grade_time(samples: list[Sample], cycle: int) -> TimeMeasure | None:
    act = [s.value for s in samples if s.cycle == cycle and s.metric == "grade.active_s"]
    if act:
        return TimeMeasure(value=max(act), kind="active")
    wall = [s.value for s in samples if s.cycle == cycle and s.metric == "grade.wall_s"]
    if wall:
        return TimeMeasure(value=max(wall), kind="wall")
    return None

def pick_node_sum(samples: list[Sample], prefix: Literal["grade", "author"]) -> TimeMeasure:
    act_key, wall_key = f"{prefix}.active_s", f"{prefix}.wall_s"
    if any(s.metric == act_key for s in samples):
        return TimeMeasure(value=sum_metric(samples, act_key), kind="active")
    return TimeMeasure(value=sum_metric(samples, wall_key), kind="wall")
```

## Spec table

| Field | Value |
|---|---|
| Intent | Prefer `grade.active_s` (and `author.active_s`) in `plug_cycle_outlier` and `plug_grade_inversion` with full legacy `wall_s` fallback. |
| Kind | `code` |
| Lane | `standard` |
| Output | Updated `src/warden/warden.ml` plugs + unit/QCheck2 tests in `test/unit/test_warden.ml` + fixture coverage in `test/warden.sh`. |
| Depends on | `metrics.1 - emit-grade-active-seconds` |

## Context & edge cases

- **Per-cycle selection in `plug_cycle_outlier`:** Select `grade.active_s` vs `grade.wall_s` *per cycle*, not only per node — if cycle 1 was scraped before this release (only `grade.wall_s`) and cycle 2 after (has `grade.active_s`), cycle 1 still falls back cleanly to `grade.wall_s` while cycle 2 uses `grade.active_s`.
- **Mixed cycles in `plug_grade_inversion`:** For node-level sum, summing per-cycle `pick_cycle_grade_time` (preferring `grade.active_s` per cycle, falling back to `grade.wall_s` for any cycle lacking `grade.active_s`) avoids dropping an older cycle's time when a node has mixed old/new cycles. Do the same per-cycle preference for `author` (`author.active_s` else `author.wall_s`) so mixed cycles never under-count.
- **Exact legacy wording:** When falling back to `wall_s`, `observed` and `threshold` keep `"%.0fs grade wall"` / `"> %.0fs grade wall"` so every existing `test_warden.ml` assertion stays green without churn.
- **Configurable `[warden].grade_wall_s`:** Keep the existing `ev.ev_grade_wall_s` field and `backpack.toml` key name unchanged (zero config churn).
