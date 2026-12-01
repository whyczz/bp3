# Run Log: `2026-11-30-warden-accuracy-fixes`

## Nodes

| Node | Wave | Lane | State | Cycles | Bound Commit | Receipt & Notes |
|---|---|---|---|---|---|---|
| `node-retry-1-group-parallel-tool-errors` | 1 | standard | landed (`node_fin`) | 1 | `bebfeeb7` | `c1 ship` (0 findings; `receipt` exit 0, 25/25 ok, `red-first: red (ocaml)`, 5/5 agy/claude/pi adversarial probes green; 3 minor follow-ups) |
| `node-humanlog-1-ledger-window-and-pagination` | 2 | standard | landed (`node_fin`) | 1 | `99bafe27` | `c1 ship` (0 findings; `receipt` exit 0, 25/25 ok, `red-first: red (ocaml)`, adversarial probe `PROBE_OK`; 3 minor follow-ups) |

## Measured Scorecard (`bp3 q 2026-11-30-warden-accuracy-fixes metrics r`)

- Grades: `2/2` measured (`brief_verbatim: 2`, `brief_edited: 0`, `mismatched: 0`)
- `retry.1 c1`: author `wall_s=26326` (includes 7h idle gap between framing and induct), `active_s=1323`, `tool_s=713`; grade `wall_s=525`, `tool_s=352`
- `humanlog.1 c1`: author `wall_s=844`, `active_s=722`, `tool_s=382`; grade `wall_s=769`, `tool_s=669`

## Follow-ups (non-blocking minors from cold graders)

- `retry.1`: widen `law_parallel_duplication_within_turn_never_inflates_retry_loop` to arbitrary turn sequences including mixed ok/err turns; feed `Agy_tx`/`Pi_tx` parsed events directly into `Warden.run` in unit tests.
- `humanlog.1`: assert idempotence & exact partition completeness in `law_filter_turns_in_window_and_after_step_pagination`; skip `first_mention_ts` scan in `count_quest_human_turns_fast` when `lw <> None`.
