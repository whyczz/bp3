# Feedback — `2026-11-27-single-cli`

Audited: `2026-11-28` on `quest/2026-11-27-single-cli` (`347538bf`, 3/3 nodes landed; `cli.1` took 2 cycles after cold grader caught stale `Gitx.root` reads from subdirectories).

## Human post-land feedback

- Owner disposed all 3 proposals (`"apply the proposals"`).
- Release dry-run note: `master` (`d0f53e41`, `v0.14.0`) was merged into `quest/2026-11-27-single-cli` at `164378cd` (merge rather than rebase to keep graded node SHAs `eb4d7365`, `a8a62612`, `347538bf` intact); `bp3 release --dry-run` now reports `ok: true`, `strategy: fast_forward`, `conflicts: []`, `version: 0.15.0`.

## Warden deterministic summary

Command: `./bin/bp3 warden 2026-11-27-single-cli --format json`

- `sessions_scanned`: `5` (`661e5fe6` author + 4 cold graders `a99d2823`, `86db1d57`, `9f5bb3f7`, `52eb8e59`)
- `planned_gates`: `[]` (`0` `--kind human-gate` nodes)
- `human_turns_count`: `4`
- `by_layer`: `git: 2`, `session: 1` (`total: 3`)
- `by_rule`: `grade_inversion: 1`, `cycle_outlier: 1`, `context_bloat: 1`

### Audited findings

| Rule | Layer | Sev | Node | Cycle | Observed | Evidence ref | Audit |
|---|---|---|---|---|---|---|---|
| `grade_inversion` | `git` | `major` | `node-cli-1-wire-single-cli-and-thin-self-stub` | `-` | `grade 1471s vs author 623s (2.36x)` | `metrics:node-cli-1-wire-single-cli-and-thin-self-stub` | **FP** — c2 grader did only `45s` tool work (`9` turns, `9.2k` tok_out vs `21.4k` author) during a ~20m external latency/sleep gap; raw `wall_s` inflated the ratio. |
| `cycle_outlier` | `git` | `major` | `node-cli-1-wire-single-cli-and-thin-self-stub` | `c2` | `1312s grade wall (> 300s)` | `metrics:node-cli-1-wire-single-cli-and-thin-self-stub:c2` | **FP** — same external stall (`45s` tool time, `1312s` wall). Directly motivates gap-capped `grade.active_s` (`docs/icebox/2026-11-25-grade-active-seconds.md`). |
| `context_bloat` | `session` | `minor` | `node-install-1-retire-bp3-q-and-single-binary-install` | `c1` | `453k tok (4 turns)` (`> 400k agy`) | `tx:/Users/whycz/.gemini/antigravity-cli/brain/661e5fe6-6755-40e1-9f05-f4b4cab29c4a/.system_generated/logs/transcript.jsonl#step:2219` | **TP** — session `661e5fe6` ran `warden-planned-gates` + `/warden` + `single-cli` back-to-back without `/compact`. |

### Human-involvement patterns (`human-log` dogfood)

Command: `./bin/bp3 warden human-log 2026-11-27-single-cli --format table`

- **4 clean turns (`#2001`, `#2030`, `#2032`, `#2234`):** zero XML clutter, zero pre-quest leakage, zero mid-build interruptions (`0` `human_steer`).
- **One clarifying question during framing (`#2030`):** `"what's the ./bin/bp3 dev stub?"` — showing the literal ~20-line launcher immediately resolved the question and led straight to `"yeah i like this <- let's /induct-yolo this"` (`#2032`).

## Proposals (`<= 3`)

| # | Tier | Proposal | Evidence ref | Target files |
|---|---|---|---|---|
| 1 | Small fix (deterministic) | Clean up the 3 cold-grader minors: remove deleted `scripts/bp3-shim` from `test/suites.tsv:31`, return `code` instead of `exit code` on `Repo_store.add` error in `src/skills/skills_io.ml:325`, and guard `plan_prune_pi_settings` on an existing `"skills"` array in `src/skills/skills_io.ml:449-461` (plus unit case). | Cold graders `52eb8e59` (`test/suites.tsv:31`) & `a99d2823` (`skills_io.ml:325,449-461`) | `test/suites.tsv`, `src/skills/skills_io.ml`, `test/unit/test_skills.ml` |
| 2 | Follow-up quest (promote icebox) | Promote `docs/icebox/2026-11-25-grade-active-seconds.md` (deleting duplicate `2026-11-24-grade-active-s-warden.md`) so Warden measures idle-gap-capped `grade.active_s` instead of raw `grade.wall_s`, eliminating sleep/outage FPs in `cycle_outlier` and `grade_inversion`. | `metrics:node-cli-1-wire-single-cli-and-thin-self-stub:c2` (`1312s` wall vs `45s` tool_s -> 2 Major FPs) | `docs/icebox/2026-11-25-grade-active-seconds.md`, `src/quest/metrics.ml`, `src/warden/warden.ml` |
| 3 | Small fix (deterministic) | Rebase `quest/2026-11-27-single-cli` onto current `master` (`d0f53e41`), resolving the 2-file merge conflict (`src/quest/main.ml`, `test/unit/dune`) from sibling quests (`declarative-json-quest-init` / `predictor-tickets-bundle`), and re-verify `make check-full` + `bp3 release --dry-run`. | `bp3 release 2026-11-27-single-cli --dry-run` (`E_MERGE_CONFLICT` on `src/quest/main.ml`, `test/unit/dune`) | `src/quest/main.ml`, `test/unit/dune` (rebase) |

## Owner disposition

| # | Decision | Ref |
|---|---|---|
| 1 | `applied` | `89b3fce8` |
| 2 | `quest` | `docs/quests/2026-11-29-grade-active-seconds/QUEST.md` (`draft/quest-grade-active-seconds` `8f1554e8`) |
| 3 | `applied` | `164378cd` (merged `master` `d0f53e41` to preserve graded node SHAs) |
