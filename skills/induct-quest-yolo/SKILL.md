---
name: induct-quest-yolo
description: "Run one bp3 quest with no human present — induct-quest's procedure as written, under no-human rails; park owner calls and human-actor nodes instead of paging, stop new work when a stated budget is spent, and end with the check-in report."
---

# Induct Quest, no human

Use when routed from `/induct-yolo <quest>` or invoked directly (`/induct-quest-yolo <quest> [budget]`) to run one quest unattended, "yolo", or without stopping to ask. One quest. One output: the check-in report (below). For one quest with a human present, use `induct-quest`.

Scope: active in git repos with `backpack.json` at root (or when explicitly invoked to bootstrap via `bp3 init-repo`); stay dormant in non-bp3 repos.

`/induct-quest-yolo <quest>` means `/induct-quest <quest>` under the no-human rails below. Follow the `induct-quest` skill (`skills/induct-quest/SKILL.md`) procedure and rules as written there: initialize in one shot (`bp3 q c --file ... --prepare-desk`), author here with the fast inner loop (leaving `make check-full` / `./scripts/receipt` exclusively to the parallel cold `correctness` verifier), hand off with `--prepare-grades` (resolving `repo_config.execution.graders` / `backpack.json#execution.graders` and writing sibling brief files for `--role correctness|craft|red-chair` with 3-line `prompt_stub`s), fan out all parallel specialist graders verbatim in one batch in the background, collapse all role verdicts into one aggregated `e grade --rule-ids` edge (`--release-desk <run_id>`) at the cast boundary, run `bp3 q <quest> metrics scrape` once at quest end (writes `bp3.sqlite` `metrics` samples and moves no edge), and when all nodes reach `node_fin` (`goal_fin`), auto-run the read-only/prep half of `/warden` (diligence gate, Landing IIUC + `bp3 release <quest> --dry-run`, runnable demo + `demo.cast`, deterministic `bp3 warden <quest>` audit + `human-log`, `feedback.json`, and ranked proposals) while keeping `BP3_DECIDER=human bp3 release` strictly human-gated. This file carries no step procedure of its own, so the two cannot drift; it adds only the rails that make the loop safe with no human in the room.

## No-human rails

- **Never attest as human**: `BP3_DECIDER=human` is never set (keep
  `BP3_DECIDER` unset everywhere except `human-gate` `approve` below).
  Never take `resume` or `delete`, never promote, never push:
  `goal_fin` stays the owner gate.
- **`human-gate` nodes (explicit LLM yolo decision)**: when a ready
  `human-gate` node is reached with no human present, make the
  decision and cast
  `BP3_DECIDER=human-approved-llm-yolo bp3 q <quest> approve <node> --reason "..."`
  (short alias for `n <node> e approve`; never `BP3_DECIDER=human`, and never pass `human-approved-llm-yolo`
  to `human-actor`, `bp3 release`, `resume`, or `delete`, which strictly require
  `BP3_DECIDER=human`). Justify every `human-approved-llm-yolo`
  decision — options considered, rationale, and reversibility — in the
  quest scratchpad (`bp3 q <quest> scratchpad add --kind decision ...`)
  and in the final Check-in report (also surfaced in
  `bp3 q r <quest>` under `yolo_approvals`).
- **`human-actor` nodes (ALWAYS park in `todo`)**: `bp3 q` refuses
  `human-approved-llm-yolo` with `E_HUMAN_REQUIRED`. Never attempt to
  approve a `human-actor` node and NEVER cast `e block` on it (leaving
  it in `todo` keeps it under Warden `planned_gates` with `0`
  `human_steer`). Keep independent ready nodes moving and surface the
  owed physical/AV/secret/money action in the Check-in report.
- **Park, never page**: where `induct-quest` would stop for the
  owner, park instead. The node stays where it is with its reason,
  and the quest's other ready nodes keep moving; parking starves
  only its dependents.

  | Situation | induct-quest | here |
  |---|---|---|
  | `human-gate` node ready | stop for `BP3_DECIDER=human` `approve` (surfaced in Warden `planned_gates`, `0` `human_steer`) | decide and cast `BP3_DECIDER=human-approved-llm-yolo` `approve`; justify options, rationale, and reversibility in scratchpad + report |
  | `human-actor` node ready | stop for `BP3_DECIDER=human` `approve` (never `e block`; `planned_gates`, `0` `human_steer`) | ALWAYS park in `todo` for human (never `human-approved-llm-yolo`, never `e block`); report the owed action |
  | node `blocked` (the cycle cap, or an unplanned `e block`) | stop, report the owed decision | park; it stays in the inbox |
  | constraints-class `needs_fix` | stop, pitch to the owner (`/teach`) | park, with the pitch written in the report |
  | scope change or acceptance-gate edit | the owner's call | park |
  | no subagent tool | the owner judges | use pi only if the invocation names it, else park at `handed_off`; never self-grade |

  Everything else is not the owner's call. Decide it, and say what
  you decided in the report: a `needs_fix` below the cap is a fix and
  a new commit, and a void verdict is the next attempt.
- **Budget**: an optional stated budget, in grades or wall minutes.
  When it is spent, start no new author step and no new grade, cast
  any finished verdicts at the next cast boundary, and stop. The
  report says the budget stopped it.
- **Grader runtime**: a fresh subagent per grade; pi only when the
  invocation names it.
- **Quest scratchpad (compaction survival)**: persist live invariants,
  gotchas, or handoffs with `bp3 q <quest> scratchpad add ...` (close
  via `scratchpad resolve`) and reload right after compaction with
  `bp3 q <quest> scratchpad read --active --format md` (see
  `bp3 q <quest> scratchpad --help`). Stored in `bp3.sqlite`
  (`scratchpad_entries`, never committed),
  it never enters cold-grader briefs (`bp3 q <quest> n <node> brief`).

## Check-in report

The only output, read from `bp3 q r <quest>`,
`bp3 q <quest> metrics r`, the last `bp3 q <quest> metrics scrape`
output and `bp3 harness desk list`, never from memory:

- nodes at `node_fin`, with their rounds;
- parked nodes (including parked `human-actor` nodes in `todo`), each
  with its reason and the owner action or decision it waits on;
- `human-approved-llm-yolo` decisions (from `.yolo_approvals`), each
  with options considered, rationale, and reversibility (also logged in
  scratchpad);
- what this run decided that was not the owner's, one line each;
- the metrics readout: `author.wall_s` and `author.active_s` per
  cycle, grade wall and `grade.tool_s` (from `metrics r`), and
  `brief_verbatim` / `brief_edited` (from the last scrape's tally);
- desks still open (grade desks should all be released);
- when all nodes reach `node_fin`, the auto-run `/warden` prep readout (diligence gate, Landing IIUC + `bp3 release --dry-run`, demo output, deterministic `bp3 warden` findings, `feedback.json`, and ranked proposals for owner disposal);
- whether the quest is ready for `goal_fin`, which only the owner takes (`BP3_DECIDER=human bp3 release` stays strictly human-gated).

## Rules

- One quest per invocation and one session per quest.
- The skill writes no state: `bp3 q` is the only writer, and every
  rule of `induct-quest` still holds.
