---
node: metrics.1
title: emit-grade-active-seconds
kind: code
lane: standard
status: proposed
---

# `metrics.1 - emit-grade-active-seconds`

**TL;DR**
Add pure `Tx.active_seconds` (drop non-tool inter-event gaps `> 120s`, union paired `tool_spans`), populate `Tx.cost.active_s` across `Claude_tx`, `Pi_tx`, and `Agy_tx`, register and emit `grade.active_s` alongside `grade.wall_s`, and expose `grade_active_s` in `bp3 q <quest> metrics r`.

## Acceptance gates (design trace)

```text
stamps = [0, 30, 80, 144, 2192, 2230], tool_spans = [(30, 130), (2192, 2215)]
  -> wall_s   = 2230.0
  -> tool_s   = 123.0
  -> active_s = Tx.active_seconds ~gap_cap_s:120. ~tool_spans stamps = 182.0
  -> Metrics_io.grade_samples emits BOTH grade.wall_s=2230.0 AND grade.active_s=182.0
  -> Metrics.rollup_json exposes rollup.grade_wall_s AND rollup.grade_active_s

long tool span:
stamps = [0, 10, 190, 200], tool_spans = [(10, 190)]
  -> gap (10, 190) = 180s > 120s is dropped as a bare gap, BUT unioned back via tool_spans
  -> active_s = 200.0 (>= tool_s = 180.0, <= wall_s = 200.0)
```

Runnable goal block:
- **objective:** Scrape and rollup emit idle-gap-filtered `grade.active_s` alongside unchanged `grade.wall_s` for Claude, pi, and agy grade transcripts, keeping `0 <= tool_s <= active_s <= wall_s`.
- **prove by:** `make check` (`test/unit/test_metrics.ml`: stalled vs steady Claude/pi/agy transcripts, `>120s` `tool_span` preservation, `grade_active_s` rollup, QCheck2 law `0 <= tool_s <= active_s <= wall_s`); `bash test/metrics.sh` (fixture scrape emits `grade.active_s` and `metrics r` returns `rollup.grade_active_s`).
- **done when:** Stalled synthetic transcript (`144s + 2048s gap + 38s`) emits `grade.wall_s = 2230.0` and `grade.active_s = 182.0`, `180s` paired `tool_span` yields `grade.active_s >= 180.0`, and both `make check` and `test/metrics.sh` pass green.

## Diagram

```text
Claude_tx / Pi_tx / Agy_tx parse
   |-> stamps : float list     (every valid timestamped transcript line)
   |-> tool_spans : (f, f) list (paired [tool_use, tool_result))
   v
Tx.active_seconds ~gap_cap_s:120. ~tool_spans stamps
   |-> keep consecutive (a, b) with 0 < b - a <= 120.
   |-> clip tool_spans to [min_ts, max_ts]
   |-> Tx.ms (Tx.measure (kept_gaps @ clipped_tool_spans))
   v
Tx.cost.active_s -> Metrics_io.grade_samples ("grade.active_s")
                 -> Metrics.registry ("grade.active_s", "s", Sum)
                 -> Metrics.rollup_json ("grade_active_s")
```

## Pseudocode

```python
DEFAULT_GRADE_GAP_CAP_S: float = 120.0  # non-tool gaps strictly over this are idle/stall

def active_seconds(
    stamps: list[float],
    tool_spans: list[tuple[float, float]],
    gap_cap_s: float = DEFAULT_GRADE_GAP_CAP_S,
) -> float:
    ts = sorted(stamps)
    if len(ts) < 2:
        return 0.0
    lo, hi = ts[0], ts[-1]
    kept_gaps = [
        (a, b)
        for a, b in zip(ts, ts[1:])
        if b > a and (b - a) <= gap_cap_s
    ]
    clipped_tools = [
        (max(lo, a), min(hi, b))
        for a, b in tool_spans
        if min(hi, b) > max(lo, a)
    ]
    return round_ms(measure_union(kept_gaps + clipped_tools))
```

## Spec table

| Field | Value |
|---|---|
| Intent | Emit idle-gap-filtered `grade.active_s` across all 3 transcript parsers and surface `grade_active_s` in `metrics r`. |
| Kind | `code` |
| Lane | `standard` |
| Output | `Tx.active_seconds`, `Tx.cost.active_s`, `Metrics.registry` row `grade.active_s`, `Metrics_io.grade_samples` emission, `Metrics.rollup_json` `grade_active_s`, unit + QCheck2 + fixture tests. |
| Depends on | none |

## Context & edge cases

- **Why not `end_turn` skipping like `author.active_s`?** Author sessions wait on the human between turns (`stop_reason = "end_turn"`). Cold graders run autonomously and stall *mid-turn* (laptop sleep or API timeout before `ERROR_MESSAGE`), so `end_turn` never fires before the stall.
- **Why drop gaps `> 120s` instead of clamping to `+120s`?** A single `+120s` phantom addition on a real 182s grade (`97b3b290`) produces `302s`, which still falsely trips `cycle_outlier` (`> 300s`).
- **Claude `agrees` check (`claude_tx.ml:245-248`):** Cross-check against harness `duration_ms` continues to compare `c.wall_s` (unchanged); `c.active_s` never affects report agreement.
- **Pi `session` header timestamp:** `pi_tx.ml:64` ignores `"session"` header lines for `first_ts`/`last_ts`; collect `stamps` from the same non-`"session"` lines so `stamps` stays bounded inside `[first_ts, last_ts]`.
- **Single-timestamp or empty transcript:** Returns `0.0`, matching `wall_s = 0.0`.
- **Author cost helper (`Claude_tx.author_cost`, `Agy_tx.author_cost`):** Sets `active_s = 0.` (author windows continue using `window_times.t_active`).
