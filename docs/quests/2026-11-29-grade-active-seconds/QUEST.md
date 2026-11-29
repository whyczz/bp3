---
status: proposed
home_repo: bp3
date: 2026-11-29
bump: minor
---

# Grade Active Seconds (`2026-11-29-grade-active-seconds`)

**TL;DR**
Compute idle-gap-filtered `grade.active_s` across Claude, pi, and agy transcript parsers (dropping non-tool inter-event gaps `> 120s` while preserving full paired `tool_spans`), emit it beside `grade.wall_s` in `metrics.jsonl` and `metrics r` rollups, and have `Warden.plug_cycle_outlier` and `Warden.plug_grade_inversion` prefer `active_s` with full legacy `wall_s` fallback.

**ELI5**
When you close your MacBook lid or hit a 20-minute LLM API stall while a cold grader is running, the clock keeps ticking even though the grader isn't doing anything. Right now Warden only looks at raw wall-clock time (`grade.wall_s`), so it screams `major` false positives (`cycle_outlier` and `grade_inversion`) on a grader that only worked for 45 seconds. This quest measures how long the grader was *actually active* (`grade.active_s`) and tells Warden to check that first, while keeping `grade.wall_s` untouched for history and backwards compatibility.

## Context

Promoted from `docs/icebox/2026-11-25-grade-active-seconds.md` (verbatim copy in [ICEBOX.md](ICEBOX.md); duplicate `docs/icebox/2026-11-24-grade-active-s-warden.md` removed in the same framing commit).

The promotion trigger fired three times in four days across three separate quests:
1. `2026-11-23-sqlite-control-plane` (`node-repo-1-repo-registry` c2, grader `97b3b290`): `2234s` wall vs `123s` tool_s (`+2048s` external stall -> `ERROR_MESSAGE`) -> 2 Major FPs (`cycle_outlier`, `grade_inversion`).
2. `2026-11-25-global-skills-and-backpack-toml` (`node-manifest-1-backpack-toml-parser-and-config` c1, grader `c5250638`): `3263s` wall vs `190s` tool_s (`+2471s` + `+424s` stalls) -> 2 Major FPs.
3. `2026-11-27-single-cli` (`node-cli-1-wire-single-cli-and-thin-self-stub` c2, grader `9f5bb3f7`): `1312s` wall vs `45s` tool_s (~20m external latency/sleep gap) -> 2 Major FPs.

## Terms

| Term | Meaning & exact spelling |
|---|---|
| `grade.active_s` | Registered metric in `Metrics.registry` (`unit: "s"`, `agg: Sum`, owner `grade-transcripts`): active grading seconds after dropping non-tool inter-event gaps `> 120s` and unioning paired `tool_spans`. |
| `grade.wall_s` | Existing registered metric: raw `last_ts - first_ts` wall-clock span of a grade transcript (unchanged semantics). |
| `grade_active_s` | New rollup field in `bp3 q <quest> metrics r` JSON (`{median, min, max, sum}` or `null`), sibling to `grade_wall_s`. |
| `default_grade_gap_cap_s` | Constant `120.0` seconds in `Tx` (`src/quest/tx.ml`): consecutive non-tool inter-event gaps strictly greater than this are treated as idle/stall and contribute `0s`. |
| `tool_spans` | Paired `[tool_use, tool_result)` intervals already extracted by `Claude_tx`, `Pi_tx`, and `Agy_tx`; unioned into `active_s` so long legitimate tool calls (e.g. a 180s `make check-full`) are never truncated. |
| `active_s` fallback | Warden Layer-1 rule: use `grade.active_s` when present for a cycle/node, else fall back to `grade.wall_s` (and `author.active_s` else `author.wall_s` in `grade_inversion`). |

## Inputs

| Input | Source & precedence |
|---|---|
| Grader transcript JSONL | Claude subagent `.jsonl`, pi `.jsonl`, or agy `transcript.jsonl` (+ `transcript_full.jsonl`) read by `Metrics_io.scrape`. |
| Timestamped transcript entries | All lines carrying a valid ISO-8601 timestamp (`Claude_tx`, `Pi_tx`, `Agy_tx`) + paired `tool_spans`. |
| Existing `metrics.jsonl` samples | Read by `Metrics_io.view` and `Warden` Layer-1 plugs; older files lack `grade.active_s` and trigger `grade.wall_s` fallback. |
| `[warden].grade_wall_s` (`backpack.toml`) | Existing configurable ceiling (default `300.0`s) passed as `ev.ev_grade_wall_s` to `Warden.plug_cycle_outlier`. |

## Outputs

| Output | Shape |
|---|---|
| `Tx.active_seconds` | `?(gap_cap_s:float) -> tool_spans:(float * float) list -> float list -> float` in `src/quest/tx.ml`. |
| `Tx.cost.active_s` | `float` field on `Tx.cost`, populated by `Claude_tx.cost`, `Pi_tx.cost`, and `Agy_tx.cost`. |
| `grade.active_s` sample | JSONL line in `nodes/<node>/metrics.jsonl` written by `bp3 q <quest> metrics scrape`. |
| `rollup.grade_active_s` | `{median, min, max, sum}` or `null` in `bp3 q <quest> metrics r` (quest and per-node rollups). |
| Warden Layer-1 verdicts | `cycle_outlier` and `grade_inversion` findings evaluated on `active_s` when present (with honest `"grade active"` / `"grade wall"` labels), zero false positives on sleep/API stalls. |

## Acceptance gates (design trace)

```text
1. Grader transcript with laptop sleep:
   02:03:20Z..02:05:44Z (144s work, tool_s=100s) -> [+2048s stall] -> 02:39:52Z..02:40:30Z (38s work, tool_s=23s)
   -> Tx.active_seconds ~gap_cap_s:120. ~tool_spans stamps = 182.0s
   -> metrics scrape emits BOTH grade.wall_s=2230.0 AND grade.active_s=182.0
   -> metrics r exposes rollup.grade_wall_s.max=2230 AND rollup.grade_active_s.max=182
   -> bp3 warden runs plug_cycle_outlier (182s <= 300s -> clean) and plug_grade_inversion (182s vs author 502s -> clean) => 0 findings.

2. Grader transcript with slow legitimate tool call (180s make check-full, > 120s cap):
   tool_spans includes (100.0, 280.0)
   -> Tx.active_seconds unions tool_spans => grade.active_s >= 180.0 (never truncated).

3. Genuinely slow active grade (no long idle gap, 340s steady active work):
   -> grade.active_s = 340.0 > 300.0
   -> bp3 warden emits cycle_outlier (major, observed "340s grade active", threshold "> 300s grade active").

4. Legacy metrics.jsonl (only grade.wall_s=340.0, no grade.active_s):
   -> bp3 warden falls back to grade.wall_s => emits cycle_outlier (observed "340s grade wall", threshold "> 300s grade wall").
```

**Checks that prove it:**
- `make check` (`dune test` runs `test_metrics.ml` + `test_warden.ml` including new unit and QCheck2 laws)
- `make check-full` (all suites including `test/metrics.sh` and `test/warden.sh`)

## Goal and why

Stop laptop-sleep and API-outage wall-clock stalls from generating recurring `major` false positives in `bp3 warden` (`cycle_outlier`, `grade_inversion`) while preserving exact detection of genuinely slow active grades and keeping historical `grade.wall_s` telemetry intact.

## Success picture

- `bp3 q <quest> metrics scrape` writes `grade.active_s` alongside `grade.wall_s` for Claude, pi, and agy graders.
- `bp3 q <quest> metrics r` includes `grade_active_s` stats in quest and node rollups.
- `bp3 warden` reports `0` false-positive `cycle_outlier` or `grade_inversion` findings when `grade.wall_s` contains a multi-minute idle/API stall but `grade.active_s` is within threshold.
- Legacy `metrics.jsonl` files without `grade.active_s` behave identically to before.
- `make check-full` passes with zero regressions.

## Scope

| In | Out |
|---|---|
| `Tx.active_seconds` pure interval/gap helper (`default_grade_gap_cap_s = 120.`) | Rewriting historical `metrics.jsonl` files on existing node branches |
| `active_s` on `Tx.cost` across `Claude_tx`, `Pi_tx`, `Agy_tx` | Changing `grade.wall_s` or `author.active_s` semantics |
| `grade.active_s` in `Metrics.registry`, `Metrics_io.grade_samples`, `Metrics.rollup_json` | Adding a new `backpack.toml` config key or CLI flag |
| `Warden.plug_cycle_outlier` and `Warden.plug_grade_inversion` preferring `active_s` with `wall_s` fallback | Adding a new Warden informational plug for external stalls (YAGNI) |
| Unit tests, QCheck2 invariants, and fixture tests (`test_metrics.ml`, `test_warden.ml`, `test/metrics.sh`, `test/warden.sh`) | Changing any skills (`skills/`) |

## Human touchpoints

None during build (pure OCaml + deterministic tests; zero secrets, zero external services, zero skill changes). Human promotes on completion via `bp3 release`.

## Nodes

### Milestone: metrics

| Node | Kind | Lane | Intent | Depends on | Record |
|---|---|---|---|---|---|
| `metrics.1 - emit-grade-active-seconds` | `code` | `standard` | Add `Tx.active_seconds`, compute `Tx.cost.active_s` in Claude/pi/agy parsers, emit `grade.active_s`, and surface `grade_active_s` in rollups. | none | [NODE.md](nodes/node-metrics-1-emit-grade-active-seconds/NODE.md) |

### Milestone: warden

| Node | Kind | Lane | Intent | Depends on | Record |
|---|---|---|---|---|---|
| `warden.1 - prefer-grade-active-seconds` | `code` | `standard` | Update `plug_cycle_outlier` and `plug_grade_inversion` to prefer `active_s` with full legacy `wall_s` fallback and tests. | `metrics.1 - emit-grade-active-seconds` | [NODE.md](nodes/node-warden-1-prefer-grade-active-seconds/NODE.md) |

## Scorecard

| Metric | Target |
|---|---|
| Active invariant | `0. <= tool_s <= active_s <= wall_s` holds across 300 QCheck2 random transcripts |
| Stall immunity | `144s + 2048s stall + 38s` yields `grade.active_s = 182.0` and `0` Warden findings |
| Long tool preservation | Single `180s` paired `tool_span` yields `grade.active_s >= 180.0` |
| Legacy compatibility | All existing `wall_s`-only `test_warden.ml` assertions pass unchanged |
| Gate | `make check-full` 100% green |

## Risks and red chair

### Constraints pass (`CONSTRAINTS.md`)
- Languages, libraries, surfaces added: **none**. Pure OCaml (`stdlib`, `yojson`, `ounit2`, `qcheck-core`) inside existing `bp3 q` / `bp3 warden` surfaces.

### Common-sense pass (`CONTEXT.md`)
- Deterministic telemetry & checks belong in pure code, not prompt advice (`CONTEXT.md` Q1/Q6, Review loops: "Deterministic checks beat model judgment"). Tracking active execution time separate from wall-clock dwell (excluding idle/sleep gaps while preserving active subprocess spans) is standard observability practice; bp3 already does this for authors (`author.active_s`) and now closes the asymmetry for graders.

### Source red-chair pass (attacking `ICEBOX.md` + duplicate `2026-11-24-grade-active-s-warden.md`)
1. **[Major — settled in design] Reusing `author.active_s`'s `end_turn`-only gap skipping would fail on graders.**
   - *Attack:* `ICEBOX.md` suggested "using the same inter-step gap cap as `author.active_s`", but reading `claude_tx.ml:425-436` and `agy_tx.ml:273-283` reveals `author.active_s` does NOT use a time cap — it only drops gaps after `stop_reason = "end_turn"` / `not has_tools`. Real grader stalls (`97b3b290`, `c5250638`, `9f5bb3f7`) happen *mid-turn* before `ERROR_MESSAGE` or during an LLM call, never after `end_turn`.
   - *Settlement:* `metrics.1` implements explicit timestamp gap filtering (`Tx.active_seconds ~gap_cap_s:120. ~tool_spans stamps`) rather than `end_turn` skipping.
2. **[Major — settled in design] Clamping a stall to `min(dt, 120s)` instead of dropping gaps `> 120s` still false-fires `cycle_outlier`.**
   - *Attack:* On observed Incident 1 (`182s` active + `2048s` stall), clamping the stall to `+120s` gives `302s > 300s`, still firing a `major` `cycle_outlier`! On Incident 2 (two stalls), clamping adds `+240s` of phantom work.
   - *Settlement:* Non-tool gaps strictly exceeding `120.0s` contribute `0s` (dropped, matching how `author.active_s` drops idle waits), while paired `tool_spans` are unioned in full so legitimate `> 120s` test suites (`make check-full`) are never dropped.
3. **[Minor — settled in design] `grade_inversion` comparing `grade.active_s` against `author.wall_s` would be apples-to-oranges.**
   - *Settlement:* `warden.1` prefers `author.active_s` when `> 0.` alongside `grade.active_s`, falling back to `author.wall_s` when `author.active_s` is absent (legacy samples).
4. **[Minor — accepted limitation] Sleep occurring *inside* an active `run_command` tool call.**
   - Because paired `tool_spans` only record start/end wall timestamps, closing the laptop lid mid-`make check-full` inflates that tool span (same OS-clock limit as `author.tool_s`). Documented as a known limitation; no kernel/monotonic-clock daemon is warranted.

## Open questions

None — all design decisions settled above.

## Node diagram

```text
[metrics.1 - emit-grade-active-seconds]
  (Tx.active_seconds, Claude/Pi/Agy cost.active_s,
   Metrics.registry + rollup grade_active_s)
                  |
                  v
[warden.1 - prefer-grade-active-seconds]
  (plug_cycle_outlier + plug_grade_inversion
   prefer active_s, fallback wall_s)
```
