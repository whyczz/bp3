# Feedback & Warden Audit — `2026-12-02-map-shared-context`

## Human post-land feedback

- Owner disposed Proposal #1 as `apply` (2026-12-02) -> applied as `ef210ce9`.

## Warden deterministic summary

Ran `./bin/bp3 warden 2026-12-02-map-shared-context --format json` (2026-12-02):

| Metric | Value |
|---|---|
| `sessions_scanned` | `3` |
| `findings` total | `0` (`git: 0`, `session: 0`) |
| `by_rule` | `{}` |
| `planned_gates` | `[]` |
| `scratchpad_gotchas` | `[]` |
| `human_turns_count` | `1` |

Audited findings table: none (`0` findings).

## Human-involvement patterns (`bp3 warden human-log`)

- `2` total user turns across the quest lifecycle (`init -> induct -> fin`), zero unplanned steers or clarifications:
  1. `init` (step 923): `"lgtm, /induct-yolo"` — approved framed quest and launched unattended build.
  2. `induct` (step 1041): `"warden"` — requested landing audit after `goal_fin` (`2/2` nodes shipped on Cycle 1, `2/2` `brief_verbatim`, `0` `needs_fix`).

## Proposals (`<= 3`, ranked by ROI)

1. **Harden `map_ref_stamp` root-`"status"` matching in `scripts/agy-statusline` against nested `"status"` inside `shared_context.metadata`** *(2 files: `scripts/agy-statusline`, `test/agy-statusline.sh` — cited from Cold Grader `1076bc83` follow-up + `scripts/agy-statusline:159`)*:
   - **Evidence:** `scripts/agy-statusline:159-164` uses an unanchored regex `'"status"[[:space:]]*:[[:space:]]*"(landed|canceled|active|proposed)"'` which matches the *first* `"status"` field anywhere in `map.json`. Now that `docs/designs/map-spec-v1.md` allows `shared_context` before `"status"` and arbitrary JSON inside `shared_context.metadata`, a nested item carrying `"status": "active"` placed ahead of root `"status"` would mask an in-place same-length `"active"` -> `"landed"` root status flip in `map_ref_stamp`!
   - **Fix:** Match 2-space root-indented `(^|$'\n')[[:space:]]{0,2}"status"[[:space:]]*:[[:space:]]*"(landed|canceled|active|proposed)"` first (falling back to `st_re` only for minified single-line JSON), and add a deterministic fixture in `test/agy-statusline.sh` with `shared_context` (including nested `"status": "active"`) placed before root `"status"` flipping `"active"` -> `"landed"`.
   - **Prose pruning check:** Pure deterministic bash + test fix; zero prose added.

## Owner disposition

| # | Proposal | Target | Disposition |
|---|---|---|---|
| 1 | Harden `map_ref_stamp` root `"status"` match + `shared_context` statusline fixture | `scripts/agy-statusline`, `test/agy-statusline.sh` | `applied ef210ce9` |
