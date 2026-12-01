# Post-Quest Feedback: `2026-11-30-quest-scratchpad`

## Human post-land feedback

- Owner approved applying all 3 Warden proposals (including Options A+B for Proposal 3).
- Owner refined CLI surface right before Quest 2 started (`step:2307`, `step:2440`): grounded under `bp3 q <quest> scratchpad` (zero `CONSTRAINTS.md` additions) using append-only non-git JSONL.

## Warden deterministic summary

Executed `./bin/bp3 warden 2026-11-30-quest-scratchpad` (`master` at `0067eb9e`) + verified new `scratchpad_gotchas: []` via Quest 2 binary (`--no-sessions`):
- **Counts:** `total=6` (`by_layer`: `git=4`, `session=2`; `by_rule`: `cycle_outlier=3`, `grade_inversion=1`, `human_steer=1`, `context_bloat=1`)
- **Sessions scanned:** `6` • **`planned_gates`:** `0` • **`scratchpad_gotchas`:** `0` • **`human_turns_count`:** `9`

| Rule | Layer | Severity | Node / Cycle | Observed | Evidence Ref | Audit (TP/FP) & Root Cause |
|---|---|---|---|---|---|---|
| `human_steer` | session | major | `core.1` c1 | 8 mid-node user inputs | `tx:31a4f5cb#step:2297` | **FP (harness bug):** `bin/bp3:16` forced `BP3_ROOT=$root` during `/tmp` spec validation, creating ledger branches 7h before `/induct-yolo` (`author.wall_s = 29,560s`). |
| `cycle_outlier` | git | major | `core.1` c1 | 537s > 300s | `metrics:node-core-1-scratchpad-store-and-constraints:c1` | **TP (model tiering / threshold):** `inherit` (`neon-xhigh`) grader caught real torn-line bug (`c1 needs_fix`), took 537s; `c2` on `flash` took 153s. |
| `cycle_outlier` | git | major | `cli.1` c1 | 435s > 300s | `metrics:node-cli-1-scratchpad-cli-completions-and-isolation:c1` | **TP:** `inherit` (`neon-xhigh`) grader spent 360s tool time running `./scripts/receipt` + multi-case probe. |
| `cycle_outlier` | git | major | `warden.1` c1 | 306s > 300s | `metrics:node-warden-1-surface-scratchpad-gotchas-in-warden:c1` | **TP (borderline +6s):** `inherit` (`neon-xhigh`) grader; `skills.1` on `flash` took 157s. |
| `grade_inversion` | git | major | `cli.1` | grade 26413 vs author 17032 tok_out | `metrics:node-cli-1-scratchpad-cli-completions-and-isolation` | **TP:** `inherit` (`neon-xhigh`) grader verbosity exceeded author output tokens. |
| `context_bloat` | session | minor | `cli.1` c1 | 494k tok (20 turns) | `tx:31a4f5cb#step:2795` | **TP:** running Quest 1 + Quest 2 back-to-back in one session crossed 400k `agy` limit and triggered compaction right after `cli.1`. |

## Human-involvement patterns (`bp3 warden human-log` / `query`)

- Steps `2307` and `2440` (`31a4f5cb`): high-value owner design steers before Quest 2 started (`bp3 q <quest> scratchpad`, non-git JSONL).
- Unrelated parallel sessions `ae030a39` (`fast-statusline`) and `661e5fe6` (`quest-maps`) bled into `human-log 2026-11-30-quest-scratchpad` via read-only `bp3 q r` mentions during the overlapping time window.

## Proposals (`<= 3`, shared across back-to-back audit)

1. **[ROI #1 — Small fix, 2 files] Stop `bin/bp3:16` from overriding `BP3_ROOT` when `cwd` is inside another git repo** (`bin/bp3`, `test/single_cli.sh`).
   - *Evidence:* `tx:31a4f5cb#step:2297` (`Major human_steer` FP + 29,560s `author.wall_s` + forced keeping old `core.1` node ID after premature ref creation).
2. **[ROI #2 — Small fix, 2 files] Restrict retroactive session matching in `Warden_io.load_human_log_quest` against parallel-session `bp3 q r` bleed** (`src/warden/warden_io.ml`, `test/unit/test_warden.ml`).
   - *Evidence:* live `human-log 2026-11-30-quest-scratchpad` pulled turns from unrelated parallel sessions `ae030a39` and `661e5fe6`.
3. **[ROI #3 — Config/skill calibration, 1 file] Calibrate `agy` `standard` `c1` grader tier vs `[warden].grade_wall_s`** (`skills/induct/SKILL.md:124` Option A: default `standard` to `Model: "flash"`, net `-2` words; or `backpack.toml:8` Option B: raise `grade_wall_s = 600` for `inherit`).
   - *Evidence:* 5/5 `inherit` grades tripped `cycle_outlier` (`306s–769s`) & 2/5 tripped `grade_inversion`, while 2/2 `flash` grades ran in `153s–157s` (`9.6k–10.3k` tok_out).

## Owner disposition

- Proposal 1 (`bin/bp3` `BP3_ROOT` guard): `applied b04d6418` (on `quest/2026-11-30-warden-accuracy-fixes`)
- Proposal 2 (`Warden_io` retroactive cross-session filter): `applied 2988a685` (on `quest/2026-11-30-warden-accuracy-fixes`)
- Proposal 3 (`flash` default for `standard` + `grade_wall_s = 600`): `applied 0c9460ca`
