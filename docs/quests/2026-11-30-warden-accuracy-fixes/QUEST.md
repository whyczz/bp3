---
status: proposed
home_repo: bp3
date: 2026-11-30
bump: minor
---

# Warden Accuracy Fixes (`2026-11-30-warden-accuracy-fixes`)

**TL;DR**
Fix two observed Warden audit accuracy bugs from `predictor` Tickets `#11` (part 2) and `#14`: group same-turn parallel tool errors by planner turn (`te_turn`) in `Warden.plug_tool_retry_loop`, and scope `bp3 warden human-log <quest>` (plus `count_quest_human_turns_fast`) to the quest's ledger timestamp window before the 200-row cap with `--after-step` pagination.

**ELI5**
Two Warden bugs currently pollute post-quest audits: (1) if an agent sends 4 parallel `edit_file` calls in a single turn and all 4 fail, Warden thinks the agent looped 4 times in a row and screams `major tool_retry_loop`; (2) in a long session that runs several quests back-to-back, `bp3 warden human-log <quest>` can fill its 200-row cap with turns from *earlier* quests (whenever the target quest was mentioned early) and show zero turns for the quest you actually asked about. This miniquest fixes both cleanly at the source.

## Context

Resolves two open `bp3` tickets filed from real `predictor` audits:
- **Ticket `#11` (part 2 remaining):** `tool_retry_loop` flagged `tx:52b1a2f5#step:2920` (`spec.3 c1` in `2026-11-25-house-spec-ir`) as 4 consecutive errors when steps `2925..2928` were 4 parallel `edit_file` calls inside one batched planner turn. *(Note: Part 1 of Ticket `#11` — defaulting `c2+` mechanical delta re-grades to `Model: "flash"` — already shipped in `v0.13.1`, `skills/induct/SKILL.md:126-128`.)*
- **Ticket `#14`:** During `/warden` on `2026-11-24-kalshi-demo-courier`, `bp3 warden human-log <quest>` returned 200 interactions with `truncated=true` covering steps `249..1894` from earlier Quests 1–3 and `0` interactions from the target quest (`steps >= 4100`). Although `v0.13.1` added `session_turn_floor` (`min(event_min_ts, mention_min_ts) - 120s`), an early mention of the quest slug in a shared session still pulls `mention_min_ts` back into earlier quests, and there is no ledger-window upper bound or `--after-step` pagination.

Close Tickets `#11` and `#14` via `bp3 ticket done` upon landing/promotion.

## Terms

| Term | Meaning & exact spelling |
|---|---|
| `te_turn` | `int` field on `Tx.tool_event` (`src/quest/tx.ml`): 1-based logical planner/assistant turn ordinal shared by all parallel tool calls emitted in the same turn (`<= 0` means unassigned, falling back to `te_step`). |
| `plug_tool_retry_loop` | Layer-2 Warden plug in `src/warden/warden.ml` firing when `>= 3` consecutive failing turns or `>= 3` distinct turns with the same failing `(te_name, te_cmd_head)` occur. |
| `quest_ledger_window` | Helper in `src/warden/warden_io.ml` returning `(first_edge_ts, last_edge_ts, all_terminal)` across a quest's own ledger and all of its node ledgers. |
| `filter_turns_in_window` | Pure helper in `src/warden/warden.ml` filtering `Tx.human_turn list` by optional `~min_ts`, `~max_ts`, and `~after_step` **before** applying `build_human_log`'s `--limit` cap. |
| `--after-step` | Optional positive integer CLI flag on `bp3 warden human-log` keeping only turns with `step > N` before `--limit` truncation. |

## Inputs

| Input | Source & precedence |
|---|---|
| Transcript JSONL (`agy`, `claude`, `pi`) | Read by `Agy_tx`, `Claude_tx`, `Pi_tx` to emit `Tx.tool_event` (with `te_turn`) and `Tx.human_turn`. |
| Quest & node ledgers (`refs/heads/bp3/...`) | Read read-only by `Warden_io.quest_ledger_window` (`Store.fold_quest` + `Metrics_io.node_text` -> `Warden.entries_of_text`) to compute `[first_edge_ts, last_edge_ts]`. |
| `.git/bp3/quest-sessions/<quest>.jsonl` | Existing session binding events (`init`/`red-ink`/`induct`/`fin`), used for phase assignment, extending upper bound through `fin` events, and fallback floor for `proposed` quests or `--phase init\|red-ink`. |
| `--after-step <N>` | Optional CLI flag on `bp3 warden human-log (<quest> \| --session <id\|latest>)`, validated as positive integer (`E_USAGE`, exit 2 otherwise). |

## Outputs

| Output | Shape |
|---|---|
| `Tx.tool_event.te_turn` | `int` field populated identically for all parallel tool calls in one planner/assistant turn across `Agy_tx`, `Claude_tx`, and `Pi_tx`. |
| `Warden.plug_tool_retry_loop` | Turn-grouped consecutive-failure streak and per-turn deduplicated `(te_name, te_cmd_head)` counter; zero false positives on parallel batches. |
| `bp3 warden human-log` JSON / table | Interactions scoped to the target quest's ledger window `[first_edge_ts - 120s, upper + 120s]` (and `step > after_step` when passed) *before* the 200-row cap. |
| `bp3 warden <quest>` `human_turns_count` | Computed through the same quest ledger window so `human_turns_count` agrees with `bp3 warden human-log <quest>`. |
| Shell completions | `completions/_bp3` and `completions/bp3.bash` suggest `--after-step` for `bp3 warden human-log`. |

## Acceptance gates (design trace)

```text
1. Ticket #11 (part 2) — single-turn parallel error batch:
   agy PLANNER_RESPONSE step 2920 emits 4 parallel edit_file calls (all ERROR)
   -> Agy_tx tags all 4 tool_events with te_turn = 1
   -> Warden.plug_tool_retry_loop folds by turn: 1 failing turn (< 3) => 0 findings.
   Same for Claude streamed assistant lines sharing one message.id, and pi assistant toolCall array.

2. Ticket #11 (part 2) — real multi-turn retry loop still caught:
   Turns 1, 2, 3 each emit failing tool call(s) (te_turn = 1, 2, 3)
   -> 3 consecutive failing turns => fires tool_retry_loop (major) citing first failing step.
   Non-consecutive turns 1, 3, 5 each fail ("Bash", "dune build")
   -> 3 distinct turns => fires tool_retry_loop (major).

3. Ticket #14 — shared multi-quest session with early mention & >200 prior turns:
   Session s1 has 205 turns at steps 1..205 (ts 1000..2000) for Quests 1-3 (mentioning quest-4 at step 5),
   followed by 3 turns at steps 4100, 4120, 4150 (ts 5000..5200) during quest-4's ledger window [4990, 5210].
   -> bp3 warden human-log quest-4 scopes to [4990 - 120, 5210 + 120] BEFORE limit=200
   -> returns steps [4100, 4120, 4150], truncated=false (0 earlier-quest turns).
   -> bp3 warden quest-4 reports human_turns_count = 3.
   -> bp3 warden human-log quest-4 --after-step 4100 --limit 1 returns [4120], truncated=true.
```

**Checks that prove it:**
- `make check` (`test_warden.ml`, `test_agy_tx.ml`, `test_pi_tx.ml`, `test_metrics.ml` unit + QCheck2 laws)
- `make check-full` (all suites including `test/warden.sh` and `test/completion.sh`)

## Goal and why

Keep `bp3 warden` deterministic, high-signal, and trustworthy on real multi-quest and parallel-tool sessions without requiring manual transcript grepping or ignoring noisy false positives.

## Success picture

- Parallel tool errors in a single planner turn never trip `tool_retry_loop` across `agy`, `claude`, or `pi`.
- Genuine `>= 3`-turn error streaks and `>= 3`-turn repeated failing commands continue to fire `tool_retry_loop` with accurate first-step `evidence_ref`.
- `bp3 warden human-log <quest>` returns the target quest's actual human turns in shared multi-quest sessions with `> 200` prior turns, and `bp3 warden <quest>` reports matching `human_turns_count`.
- `--after-step <N>` paginates cleanly on both `<quest>` and `--session <id|latest>`, with updated bash/zsh completions.
- `make check-full` passes 100%.

## Scope

| In | Out |
|---|---|
| `te_turn` on `Tx.tool_event` across `Agy_tx`, `Claude_tx`, `Pi_tx` | Changing `Tx.cost` or `metrics.jsonl` schema |
| Turn-grouped `Warden.plug_tool_retry_loop` (consecutive turns + distinct turns per failing command) | Re-opening Ticket `#11` part 1 (`c2+` `flash`, already shipped in `v0.13.1`) |
| Ledger-window scoping `[first_edge_ts - 120s, upper + 120s]` in `Warden_io.load_human_log_quest` and `count_quest_human_turns_fast` | Editing any skills (`skills/`) — existing `warden` skill instructions stay valid unchanged |
| `--after-step <N>` pagination flag on `bp3 warden human-log` + `completions/_bp3` / `completions/bp3.bash` | Changing `bp3 warden query` |
| Unit, QCheck2, fixture, and completion tests | Adding new dependencies or CLI top-level commands |

## Human touchpoints

None during build (pure OCaml + deterministic tests + completions; zero secrets, zero external services, zero skill edits). Human promotes via `bp3 release` and closes Tickets `#11` and `#14`.

## Nodes

### Milestone: retry

| Node | Kind | Lane | Intent | Depends on | Record |
|---|---|---|---|---|---|
| `retry.1 - group-parallel-tool-errors` | `code` | `standard` | Add `te_turn` to `Tx.tool_event` across `Agy_tx`/`Claude_tx`/`Pi_tx` and group `Warden.plug_tool_retry_loop` by planner turn. | none | [NODE.md](nodes/node-retry-1-group-parallel-tool-errors/NODE.md) |

### Milestone: humanlog

| Node | Kind | Lane | Intent | Depends on | Record |
|---|---|---|---|---|---|
| `humanlog.1 - ledger-window-and-pagination` | `code` | `standard` | Scope `human-log` and `human_turns_count` to the quest ledger window before `--limit`, add `--after-step`, and update completions/tests. | `retry.1 - group-parallel-tool-errors` | [NODE.md](nodes/node-humanlog-1-ledger-window-and-pagination/NODE.md) |

## Scorecard

| Metric | Target |
|---|---|
| Parallel batch FP rate | `0` `tool_retry_loop` findings on 4 parallel failing calls in 1 turn (`agy`, `claude`, `pi`) |
| True-positive recall | `>= 3` distinct failing turns or `>= 3` distinct turns with same failing command still fire |
| Multi-quest `human-log` precision | `205` prior-quest turns + early slug mention + `3` target turns -> returns `3` target turns, `truncated=false` |
| Pagination | `--after-step` filters strictly `step > N` before `--limit` on `<quest>` and `--session` |
| Gate | `make check-full` 100% green |

## Risks and red chair

### Constraints pass (`CONSTRAINTS.md`)
- Languages, libraries, surfaces added: **none**. Pure OCaml (`stdlib`, `yojson`, `ounit2`, `qcheck-core`) inside existing `bp3 warden` surface and existing bash/zsh completion files.

### Common-sense pass (`CONTEXT.md`)
- Deterministic audit checks beat prompt advice (`CONTEXT.md` Review loops: "Deterministic checks beat model judgment", Q6 "Flaky/noisy checks train agents to ignore them"). Counting error loops by logical turn rather than fan-out width and bounding log queries to the target run's timestamp window before applying a row cap are standard telemetry hygiene.

### Source red-chair pass (attacking Tickets `#11` part 2 and `#14`)
1. **[Major — settled in design] Claude JSONL can stream parallel `tool_use` blocks across multiple JSONL lines sharing one `message.id`.**
   - *Attack:* Using `line_idx + 1` (`te_step`) as the turn group key works for `agy` and `pi`, but fails on multi-line streamed Claude assistant turns where parallel tool calls land on different lines with the same `message.id`.
   - *Settlement:* `retry.1` adds explicit `te_turn : int` on `Tx.tool_event`, keyed by `message.id` ordinal in `Claude_tx`, `PLANNER_RESPONSE` ordinal in `Agy_tx`, and assistant-message ordinal in `Pi_tx`.
2. **[Major — settled in design] Deduplicating only the consecutive streak leaves `by_cmd` firing on a single parallel batch of identical commands.**
   - *Attack:* If 3 parallel calls in one turn fail with the same `(te_name, te_cmd_head)` (e.g. `("Bash", "pytest")`), counting per-event in `by_cmd` still fires `tool_retry_loop` on 1 turn.
   - *Settlement:* `retry.1` deduplicates `(te_name, te_cmd_head)` per `te_turn` so `by_cmd` counts distinct failing turns.
3. **[Major — settled in design] Deferring `bp3 q c` until `/induct` means pre-induct `/quest` and `/red-ink` turns occur before `first_edge_ts`, and live/`fin` turns occur after `last_edge_ts`.**
   - *Attack:* Hard-clamping every `human-log <quest>` call to `[first_edge_ts, last_edge_ts]` would break `--phase red-ink` inspection and drop `/warden`/`fin` turns or live active-quest turns.
   - *Settlement:* `humanlog.1` scopes default ledger-backed `human-log <quest>` to `[first_edge_ts - 120s, upper]` where `upper = Some (max(last_edge_ts, max_fin_event_ts) + 120s)` for terminal quests and `None` (open ceiling) for still-active quests; for `proposed` quests (no ledger) or explicit `--phase init|red-ink`, it falls back cleanly to `session_turn_floor`.
4. **[Minor — settled in design] Synthetic unit tests building `Tx.tool_event` with `te_turn = 0` could accidentally merge unrelated events.**
   - *Settlement:* `plug_tool_retry_loop` treats `te_turn <= 0` as unassigned (falling back to `te_step` as its turn key), and `ev_tool` in `test_warden.ml` defaults `~turn:step`.

## Open questions

None — all design decisions settled above.

## Node diagram

```text
[retry.1 - group-parallel-tool-errors]
  (Tx.tool_event.te_turn in Agy/Claude/Pi,
   turn-grouped Warden.plug_tool_retry_loop)
                    |
                    v
[humanlog.1 - ledger-window-and-pagination]
  (quest_ledger_window + filter_turns_in_window,
   --after-step flag + bash/zsh completions)
```
