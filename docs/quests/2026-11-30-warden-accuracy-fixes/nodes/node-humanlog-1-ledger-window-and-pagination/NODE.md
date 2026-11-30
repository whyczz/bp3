---
node: humanlog.1
title: ledger-window-and-pagination
kind: code
lane: standard
status: proposed
---

# `humanlog.1 - ledger-window-and-pagination`

**TL;DR**
Scope `bp3 warden human-log <quest>` (and `Warden_io.count_quest_human_turns_fast`) to the target quest's ledger timestamp window `[first_edge_ts - 120s, upper]` **before** applying the 200-row cap, preserve pre-induct fallback for `proposed` quests and explicit `--phase init|red-ink`, and add `--after-step <N>` pagination plus bash/zsh completions (Ticket `#14`).

## Acceptance gates (design trace)

```text
1. Multi-quest shared session (> 200 earlier turns + early mention of target quest):
   Session s1 has:
   - Steps 1..205 (ts 1000..2000): Quests 1-3, with step 5 mentioning "docs/quests/q-target/QUEST.md"
   - Steps 4100, 4120, 4150 (ts 5000, 5080, 5160): target quest q-target
   q-target ledger entries span [first_edge_ts=4995, last_edge_ts=5170], all nodes landed (terminal).
   -> quest_ledger_window "q-target" = Some (4995., 5170., true)
   -> load_human_log_quest filters turns to [4875., 5290.] BEFORE build_human_log ~limit:200
   -> bp3 warden human-log q-target returns steps [4100, 4120, 4150], truncated = false
   -> bp3 warden q-target reports human_turns_count = 3.

2. Pagination with --after-step:
   bp3 warden human-log q-target --after-step 4100 --limit 1
   -> filters step > 4100 BEFORE limit=1 -> returns [4120], truncated = true.
   bp3 warden human-log --session s1 --after-step 204 --limit 10
   -> returns [205, 4100, 4120, 4150], truncated = false.

3. Proposed quest (no ledger yet) or explicit --phase red-ink:
   q-prop has QUEST.md only (no bp3 ledger) -> quest_ledger_window = None
   -> falls back to session_turn_floor ~event_min_ts ~mention_min_ts () with max_ts = None.
   q-target called with --phase red-ink -> skips ledger lower bound so pre-induct red-ink turns stay visible.
```

Runnable goal block:
- **objective:** `bp3 warden human-log <quest>` filters shared-session interactions to the target quest's ledger timestamp window (and optional `--after-step <N>`) before applying `--limit`, eliminating multi-quest cap starvation while keeping `human_turns_count` aligned.
- **prove by:** `make check` (`test_warden.ml` unit cases for `filter_turns_in_window`, `quest_window_bounds`, active vs terminal ceiling, `--after-step` pre-cap pagination, and QCheck2 law); `bash test/warden.sh` (shared multi-quest fixture with 205 prior turns + early slug mention + 3 target turns); `bash test/completion.sh` (`--after-step` in bash/zsh); `make check-full`.
- **done when:** Multi-quest fixture returns exactly the 3 target turns with `truncated=false` and `human_turns_count=3`, `--after-step` paginates cleanly on `<quest>` and `--session`, completions include `--after-step`, and `make check-full` passes 100%.

## Diagram

```text
bp3 warden human-log <quest> [--phase P] [--after-step N] [--limit L]
        |
        +--> quest_ledger_window q  (quest ledger + all node ledgers)
        |      => None  |  Some (first_ts, last_ts, is_terminal)
        |
        +--> discover_quest_sessions q  (quest-sessions/<q>.jsonl + retro scan)
        |      => (sf, events, fallback_phase, session_floor_ts)
        v
Warden.quest_window_bounds ~ledger_window ~fin_max_ts ~session_floor ~phase
   |-- proposed OR phase in ("init", "red-ink") -> (session_floor, None)
   |-- ledger active (not terminal)             -> (Some (first_ts - 120), None)
   +-- ledger terminal                          -> (Some (first_ts - 120),
                                                    Some (max(last_ts, fin_max_ts) + 120))
        |
        v
Warden.filter_turns_in_window ~min_ts ~max_ts ?after_step turns   (BEFORE limit!)
        |
        v
Warden.build_human_log ?phase ~limit raw  ->  (interactions, truncated)
```

## Pseudocode

```python
@dataclass(frozen=True)
class LedgerWindow:
    first_ts: float
    last_ts: float
    is_terminal: bool  # all nodes landed/deleted or QUEST.md status landed/canceled

def quest_window_bounds(
    ledger: LedgerWindow | None,
    fin_max_ts: float | None,
    session_floor: float | None,
    phase: str | None,
    pad_s: float = 120.0,
) -> tuple[float | None, float | None]:
    # Pre-induct phases or proposed quests without a ledger use session_turn_floor
    if ledger is None or phase in ("init", "red-ink"):
        return (session_floor, None)
    min_ts = ledger.first_ts - pad_s
    if not ledger.is_terminal:
        return (min_ts, None)
    hi = max(ledger.last_ts, fin_max_ts) if fin_max_ts is not None else ledger.last_ts
    return (min_ts, hi + pad_s)

def filter_turns_in_window(
    turns: list[HumanTurn],
    min_ts: float | None,
    max_ts: float | None,
    after_step: int | None = None,
) -> list[HumanTurn]:
    out = []
    for ht in turns:
        if after_step is not None and ht.ht_step <= after_step:
            continue
        if ht.ht_ts != 0.0:
            if min_ts is not None and ht.ht_ts < min_ts:
                continue
            if max_ts is not None and ht.ht_ts > max_ts:
                continue
        out.append(ht)
    return out
```

## Spec table

| Field | Value |
|---|---|
| Intent | Scope quest `human-log` and `human_turns_count` to the quest's ledger window before `--limit`, and add `--after-step <N>` pagination. |
| Kind | `code` |
| Lane | `standard` |
| Output | `Warden.quest_window_bounds` + `Warden.filter_turns_in_window` (`src/warden/warden.ml`), `Warden_io.quest_ledger_window` + updated `load_human_log_quest` / `load_human_log_session` / `count_quest_human_turns_fast` (`src/warden/warden_io.ml`), `--after-step` CLI parsing & help (`src/quest/main.ml`), bash/zsh completions (`completions/_bp3`, `completions/bp3.bash`), unit/QCheck2/fixture/completion tests. |
| Depends on | `retry.1 - group-parallel-tool-errors` |

## Context & edge cases

- **Why keep `Warden.session_turn_floor` and `Warden.filter_turns_from_floor`?** Existing unit tests (`case_session_turn_floor_and_filter_keep_earlier_mentions`) and `proposed` / `--phase red-ink` calls still rely on them; `filter_turns_from_floor ~min_ts` becomes a thin delegate to `filter_turns_in_window ~min_ts ~max_ts:None ?after_step:None`.
- **Collecting `first_edge_ts` and `last_edge_ts`:** Read timestamps from BOTH the quest ledger (`Store.fold_quest q` -> `text` -> `Warden.entries_of_text`) AND every node ledger (`Store.list_nodes q` -> `Metrics_io.node_text q node` -> `Warden.entries_of_text`), parsing `le_ts` via `Tx.seconds`. That captures quest creation (`bp3 q c`), node creates, handoffs, grades, approves, and lands.
- **Terminal check:** A quest is terminal for ceiling clamping iff `QUEST.md` frontmatter `status` is `"landed"` or `"canceled"`, OR it has `>= 1` nodes and every node's state is `"landed"` or `"deleted"`. While active (still in `induct`), `max_ts` stays `None` so current in-flight turns are never cut off.
- **Extending ceiling through `fin` phase:** If `quest-sessions/<q>.jsonl` has any `"fin"` event with timestamp `> last_edge_ts` (e.g., `/warden` or `bp3 release` ran right after `node_fin`), take `Float.max last_edge_ts fin_max_ts` before adding `+ 120s` so wrap-up turns stay included without spilling into a later quest.
- **Multi-quest `count_quest_human_turns_fast`:** Compute per-quest ledger windows for each quest in `~quests` and union/deduplicate kept `(sf_sid, ht_step, ht_source)` tuples so a single-quest audit (`bp3 warden <quest>`) reports the exact same turn count as `bp3 warden human-log <quest>`, and a multi-quest sweep never double-counts turns.
- **CLI validation for `--after-step`:** Must be a non-negative integer (`>= 0`; `--after-step 0` is a no-op since steps are 1-based; non-integer or negative fails `E_USAGE` exit 2, matching `--limit`). Update table truncation hint when `truncated = true` to mention `--limit N` or `--after-step <last_step>`.
