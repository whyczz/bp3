# Post-Quest Feedback: `2026-11-30-warden-accuracy-fixes`

## Human post-land feedback

- Owner approved applying all 3 Warden proposals (including Options A+B for Proposal 3).
- Pre-induct framing clarifications captured in session `31a4f5cb`: avoid introducing `"wave"` jargon without grounding it in node DAG order; keep ledger-window scoping bounded before the 200-row cap.

## Warden deterministic summary

Executed `./bin/bp3 warden 2026-11-30-warden-accuracy-fixes` (`master` at `0067eb9e`):
- **Counts:** `total=5` (`by_layer`: `git=3`, `session=2`; `by_rule`: `cycle_outlier=2`, `grade_inversion=1`, `human_steer=1`, `context_bloat=1`)
- **Sessions scanned:** `3` • **`planned_gates`:** `0` • **`human_turns_count`:** `9`

| Rule | Layer | Severity | Node / Cycle | Observed | Evidence Ref | Audit (TP/FP) & Root Cause |
|---|---|---|---|---|---|---|
| `human_steer` | session | major | `retry.1` c1 | 8 mid-node user inputs | `tx:31a4f5cb#step:2297` | **FP (harness bug):** `bin/bp3:16` forced `BP3_ROOT=$root` during `/tmp` spec validation, creating ledger branches 7h before `/induct-yolo` so pre-induct framing Q&A fell inside `todo -> handed_off`. |
| `cycle_outlier` | git | major | `retry.1` c1 | 525s > 300s | `metrics:node-retry-1-group-parallel-tool-errors:c1` | **TP (model tiering / threshold):** `inherit` (`neon-xhigh`) grader spent 352s tool time running `./scripts/receipt` + 5 cross-harness probes. |
| `cycle_outlier` | git | major | `humanlog.1` c1 | 769s > 300s | `metrics:node-humanlog-1-ledger-window-and-pagination:c1` | **TP (model tiering / threshold):** `inherit` (`neon-xhigh`) grader spent 669s tool time running `./scripts/receipt` + adversarial probe. |
| `grade_inversion` | git | major | `humanlog.1` | grade 35430 vs author 27115 tok_out | `metrics:node-humanlog-1-ledger-window-and-pagination` | **TP:** same `inherit` (`neon-xhigh`) grader verbosity vs author output. |
| `context_bloat` | session | minor | `humanlog.1` c1 | 37 turns (372k tok) | `tx:31a4f5cb#step:2571` | **TP:** framing + back-to-back multi-quest induct ran in one session without `/compact` between quests. |

## Human-involvement patterns (`bp3 warden human-log` / `query`)

- Steps `2297`–`2311` (`31a4f5cb`): jargon check (`"where did this wave word come from"`, `"what happened to nodes??"`) — prefer concrete `nodes` terminology and define derived terms inline.
- Cross-session noise observed even with `humanlog.1`: parallel session `ae030a39` (`2026-12-01-fast-statusline`) appeared in `human-log 2026-11-30-warden-accuracy-fixes` because its `bp3 q r` tool output printed all quest slugs during the same clock window.

## Proposals (`<= 3`, shared across back-to-back audit)

1. **[ROI #1 — Small fix, 2 files] Stop `bin/bp3:16` from overriding `BP3_ROOT` when `cwd` is inside another git repo** (`bin/bp3`, `test/single_cli.sh`).
   - *Evidence:* `tx:31a4f5cb#step:2297` (`Major human_steer` FP + 26,326s `author.wall_s` from `/tmp` validation writing into `/Users/whycz/m/bp3`).
2. **[ROI #2 — Small fix, 2 files] Restrict retroactive session matching in `Warden_io.load_human_log_quest` so read-only `bp3 q r` tool output in parallel sessions doesn't bleed across quests** (`src/warden/warden_io.ml`, `test/unit/test_warden.ml`).
   - *Evidence:* live `human-log 2026-11-30-warden-accuracy-fixes` pulled 4 turns from unrelated parallel session `ae030a39` (`fast-statusline`).
3. **[ROI #3 — Config/skill calibration, 1 file] Calibrate `agy` `standard` `c1` grader tier vs `[warden].grade_wall_s`** (`skills/induct/SKILL.md:124` Option A: default `standard` to `Model: "flash"`, net `-2` words; or `backpack.toml:8` Option B: raise `grade_wall_s = 600` for `inherit`).
   - *Evidence:* `metrics:node-retry-1-...:c1` (`525s`), `metrics:node-humanlog-1-...:c1` (`769s`, `35.4k` tok_out) vs `flash` grades (`153s–157s`, `9.6k–10.3k` tok_out).

## Owner disposition

- Proposal 1 (`bin/bp3` `BP3_ROOT` guard): `applied b04d6418`
- Proposal 2 (`Warden_io` retroactive cross-session filter): `applied 2988a685`
- Proposal 3 (`flash` default for `standard` + `grade_wall_s = 600`): `applied 0c9460ca` (on `quest/2026-11-30-quest-scratchpad`)
