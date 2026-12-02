# Warden Feedback — `2026-12-02-statusline-red-ink-and-maps`

## Human post-land feedback

- Owner reviewed and approved both Warden hardening proposals (`c8784b23`, `b28b308e`) and authorized promotion (`v0.20.0`).
- Zero mid-build steering or interruptions during `/induct-yolo` (`3/3` nodes shipped on Cycle 1).

## Warden deterministic summary

Executed `./bin/bp3 warden 2026-12-02-statusline-red-ink-and-maps --format json` on 2026-12-02:

| Metric | Value |
|---|---|
| `sessions_scanned` | `4` (1 controller + 3 cold graders) |
| `counts.total` | `0` (`by_layer.git: 0`, `by_layer.session: 0`, `by_rule: {}`) |
| `planned_gates` | `0` (`[]`) |
| `scratchpad_gotchas` | `0` (`[]`) |
| `human_turns_count` | `2` |
| `brief_verbatim` / `brief_edited` | `3` / `0` (`0` mismatched, `0` author_missing) |

Audited findings table: none (`0` deterministic findings from `bp3 warden`).

## Human-involvement patterns

Executed `./bin/bp3 warden human-log 2026-12-02-statusline-red-ink-and-maps --format json`:

| Step | Phase | Harness | Human said | Nearby edges |
|---|---|---|---|---|
| `565` | `induct` | `agy` | `then /induct-yolo it` | `[]` |
| `783` | `induct` | `agy` | `let's warden` | `["handoff", "grade"]` |

- Zero unplanned steering, zero cycle-cap escalations, zero retries — every design decision (`session_to_statusline`, no legacy fallback, scope) was settled up front before `/induct-yolo`.

## Proposals (`<= 3`, ranked by ROI)

All proposals trace directly to non-blocking `[minor]` cold-grader follow-ups recorded on the landed commits (`94b601c`, `182729e`); no prose rules are added.

1. **Fail closed on missing `s_desk` + tighten `map_ref_stamp` status match** *(Small fix — 2 files: `scripts/agy-statusline`, `test/agy-statusline.sh`)*
   - **Evidence:** `status.1` c1 Cold Grader follow-ups #1 & #2 (`ledger:node-status-1-red-ink-and-map-render`, commit `182729e`).
   - **Why:** In `verify_red_ink_copy`, if a non-empty `s_desk` directory was deleted (`[ ! -d "$s_desk" ]`), `base` currently falls back to `$root`, which could let a stale in-repo `$root/$s_rpath` mask a deleted draft desk. In `map_ref_stamp`, matching `*'"status"'*'"landed"'*` across the full `map.json` string could match `"landed"` inside a later `tldr`/`summary` field; matching `'"status"'[[:space:]]*:[[:space:]]*'"(landed|canceled|active|proposed)"'` via bash regex (`[[ ]]`) keeps 0 forks and eliminates false matches.
   - **Deterministic test:** Add two cases to `test/agy-statusline.sh`: (a) deleted `s_desk` with a decoy `$root/$s_rpath` still drops to `bp3: idle`; (b) active map whose `tldr` contains `"landed"` stays active and still invalidates on real `status` flip.

2. **Preserve parent `map` across chained `desk prepare --base && bp3 q` in one `run_command`** *(Small fix — 2 files: `src/quest/hooks.ml`, `test/unit/test_hooks.ml`)*
   - **Evidence:** `hooks.1` c1 Cold Grader follow-up #1 (`ledger:node-hooks-1-session-to-statusline`, commit `94b601c`).
   - **Why:** Separate tool calls preserve `map` from disk, but chaining `bp3 harness desk prepare --quest q1 --base map/demo && bp3 q q1 r` in a single `run_command` folds `extract_session_action_in` to the second `Session_bind` (`map = None`) before persisting the first. Merging `map` when folding consecutive same-quest `Session_bind` actions in `extract_session_action_in` closes the edge case in ~6 lines.
   - **Deterministic test:** Add one unit case in `test/unit/test_hooks.ml` asserting `cd ... && bp3 harness desk prepare --quest q1 --base map/demo && bp3 q q1 r` yields `map = Some "demo"`.

## Owner disposition

| # | Proposal | Target | Disposition |
|---|---|---|---|
| 1 | Fail closed on missing `s_desk` + tighten `map_ref_stamp` status regex | `scripts/agy-statusline`, `test/agy-statusline.sh` | `applied c8784b23` |
| 2 | Preserve parent `map` across chained `desk prepare --base && bp3 q` | `src/quest/hooks.ml`, `test/unit/test_hooks.ml` | `applied b28b308e` |
