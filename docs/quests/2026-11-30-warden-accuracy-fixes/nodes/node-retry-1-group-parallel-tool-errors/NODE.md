---
node: retry.1
title: group-parallel-tool-errors
kind: code
lane: standard
status: proposed
---

# `retry.1 - group-parallel-tool-errors`

**TL;DR**
Add a planner-turn ordinal (`te_turn : int`) to `Tx.tool_event`, populate it per logical planner/assistant turn across `Agy_tx`, `Claude_tx`, and `Pi_tx`, and group both consecutive error streaks and repeated failing commands by turn in `Warden.plug_tool_retry_loop` (Ticket `#11` part 2).

## Acceptance gates (design trace)

```text
1. Single batched turn with 4 parallel failing edit_file calls:
   agy PLANNER_RESPONSE (step=2920) -> 4 tool_calls -> 4 GENERIC ERROR lines
   -> Agy_tx emits 4 Tx.tool_event values all sharing te_turn = 1, te_step = 2920
   -> Warden.plug_tool_retry_loop groups into 1 turn-batch (all failed) -> streak = 1 (< 3)
   -> 0 tool_retry_loop findings.

2. Single batched turn with 3 identical failing Bash commands:
   events = [(turn=1, "Bash", "pytest", err=true) x 3]
   -> distinct failing turns for ("Bash", "pytest") = 1 (< 3)
   -> 0 tool_retry_loop findings.

3. Mixed parallel turn (1 ok + 2 failing) between 2 failing turns:
   turn 1: [err] -> streak=1
   turn 2: [ok, err, err] -> turn had progress -> streak resets to 0
   turn 3: [err] -> streak=1
   -> 0 consecutive streak findings.

4. True retry loop across 3 distinct turns:
   turn 1 (step 10): [err], turn 2 (step 14): [err, err], turn 3 (step 19): [err]
   -> 3 consecutive failing turns -> fires tool_retry_loop (major), evidence_ref "...#step:10".
   Non-consecutive turns 1 (step 2), 3 (step 6), 5 (step 10) failing ("Bash", "dune build"):
   -> 3 distinct turns -> fires tool_retry_loop (major), evidence_ref "...#step:2".
```

Runnable goal block:
- **objective:** Parallel failing tool calls emitted in one planner turn count as 1 failing turn (not N) for both consecutive error streaks and identical-command counts in `Warden.plug_tool_retry_loop`, while genuine `>= 3`-turn loops still fire.
- **prove by:** `make check` (`test_warden.ml` turn-grouping unit cases + QCheck2 law; `test_agy_tx.ml` batched `PLANNER_RESPONSE` `te_turn` test; `test_metrics.ml` / `test_pi_tx.ml` Claude `message.id` & pi assistant `te_turn` tests); `bash test/warden.sh`.
- **done when:** 4 parallel failing calls in 1 turn emit `0` `tool_retry_loop` findings across `agy`, `claude` (including multi-line streamed `message.id`), and `pi`; 3 distinct failing turns still fire citing the first failing step; `make check` and `test/warden.sh` pass green.

## Diagram

```text
Agy_tx    (PLANNER_RESPONSE -> incr turn)  --+
Claude_tx (message.id table -> turn id)    --+--> Tx.tool_event { ..., te_turn }
Pi_tx     (assistant msg    -> incr turn)  --+              |
                                                            v
                                        Warden.plug_tool_retry_loop
                                          1. group contiguous events by turn_key
                                             (te_turn if > 0 else te_step)
                                          2. wholly-failing turn => streak += 1
                                             any ok in turn      => streak := 0
                                          3. dedupe (te_name, te_cmd_head) per turn_key
                                             => count distinct failing turns
                                                            |
                                                            v
                                        streak >= 3 or cmd_turns >= 3 -> Finding
```

## Pseudocode

```python
@dataclass(frozen=True)
class ToolEvent:
    te_name: str
    te_cmd_head: str
    te_error: bool
    te_start: float
    te_end: float
    te_step: int
    te_turn: int  # 1-based planner turn ordinal; <= 0 falls back to te_step

def turn_key(e: ToolEvent) -> int:
    return e.te_turn if e.te_turn > 0 else e.te_step

def eval_tool_retry_loop(events: list[ToolEvent]) -> tuple[int, int] | None:
    # Group contiguous events sharing the same turn_key into one turn batch
    batches: list[list[ToolEvent]] = []
    for e in events:
        if batches and turn_key(batches[-1][0]) == turn_key(e):
            batches[-1].append(e)
        else:
            batches.append([e])

    best_streak = (0, 0)  # (turn_count, first_err_step)
    cur_streak = (0, 0)
    cmd_turns: dict[tuple[str, str], tuple[set[int], int]] = {}

    for batch in batches:
        tk = turn_key(batch[0])
        errs = [e for e in batch if e.te_error]
        has_ok = any(not e.te_error for e in batch)
        if errs and not has_ok:
            cnt, first_step = cur_streak
            cur_streak = (1, errs[0].te_step) if cnt == 0 else (cnt + 1, first_step)
            if cur_streak[0] > best_streak[0]:
                best_streak = cur_streak
        else:
            cur_streak = (0, 0)

        for e in errs:
            if e.te_cmd_head:
                k = (e.te_name, e.te_cmd_head)
                seen, first_step = cmd_turns.get(k, (set(), e.te_step))
                seen.add(tk)
                cmd_turns[k] = (seen, first_step)
    # Emit finding if best_streak[0] >= 3 else if max(len(seen)) >= 3
```

## Spec table

| Field | Value |
|---|---|
| Intent | Group same-turn parallel tool errors in `plug_tool_retry_loop` via explicit `te_turn` populated across all 3 transcript parsers. |
| Kind | `code` |
| Lane | `standard` |
| Output | `Tx.tool_event.te_turn` (`src/quest/tx.ml`), parser updates (`agy_tx.ml`, `claude_tx.ml`, `pi_tx.ml`), turn-grouped `Warden.plug_tool_retry_loop` (`src/warden/warden.ml`), unit & QCheck2 tests (`test_warden.ml`, `test_agy_tx.ml`, `test_pi_tx.ml`, `test_metrics.ml`). |
| Depends on | none |

## Context & edge cases

- **Claude streamed `message.id` lines:** In `Claude_tx.parse` and `Claude_tx.parse_session`, maintain a `turn_by_msg : (string, int) Hashtbl.t` and `next_turn = ref 0`. Every `tool_use` inside an assistant line with `message.id = id` resolves the same turn ordinal even if Claude emitted multiple JSONL lines for the same assistant message. When `id = ""`, fall back to incrementing `next_turn` per line.
- **Agy `PLANNER_RESPONSE`:** Increment `turn_seq` on each `PLANNER_RESPONSE` and store `(!turn_seq)` in `pending` tuples alongside `(name, cmd, start_s, step)`. All `GENERIC` results popped from that batch receive the exact same `te_turn`.
- **Pi `assistant` entry:** Increment `turn_seq` on each `"assistant"` message entry and store `!turn_seq` in `call_meta` for every `toolCall` block in that entry.
- **Interleaved out-of-order results within a parallel batch:** If two parallel calls from turn 1 return after turn 1's sibling, they still carry the same `te_turn = 1` and appear contiguously in `tool_events` (or even if interleaved across turns in a weird log, `cmd_turns` uses a per-command set of `turn_key`s so it never double-counts the same turn).
- **Finding copy clarity:** Update observed/summary wording from `"consecutive errors"` to `"consecutive failing turns"` (or keep clear, non-breaking wording checked by `test_warden.ml` / `test/warden.sh` — note `test/warden.sh` only checks `.rule == "tool_retry_loop"`).
