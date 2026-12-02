---
name: warden
description: Land a bp3 quest and run the self-improving audit — diligence gate, Landing IIUC + runnable demo, deterministic bp3 warden audit, standalone FEEDBACK.md, and <= 3 tiered harness proposals for owner disposal.
---

# Warden

Use when a human or Controller invokes `/warden [<quest>]`, when a
quest reaches promotion (`goal_fin`), or when asked to review a
finished quest, demo what shipped, or audit the repo for harness
waste. Replaces `/trial` as the single landing and self-improvement
skill.

One output:
- With `<quest>` (landed or proposed after `/red-ink`): diligence gate (when landing), Landing IIUC + runnable demo (when landing), `bp3 warden <quest>` findings + `planned_gates` + Warden Chapters (`design_followup_unlanded`, `open_questions_survived`, `grade_rule_ids`, `feedback_rollup`), full-lifecycle `bp3 warden human-log <quest>` insights, standalone `docs/quests/<quest>/feedback.json` (primary; legacy `FEEDBACK.md` read-only compatible) when landing, and at most **3** concrete proposals for owner disposal.
- With `--session <id|latest>` (standalone post-`/red-ink` or ad-hoc review): `bp3 warden --session <id|latest>` + `bp3 warden human-log --session <id|latest>` (drilling in with `bp3 warden query`) and at most **3** concrete proposals in chat.
- With no `<quest>`: repo-wide `bp3 warden` sweep (repo invariants + last 5 unreviewed quests without `feedback.json` / legacy `FEEDBACK.md`) and at most **3** concrete proposals.

Use `quest` to frame a new quest, `red-ink` while a design is still
being settled, `induct` to run nodes, `using-bp3` for a
single state edge, and `icebox` to freeze a deferred idea.

Scope: active in git repos with `backpack.json` at root (or when explicitly invoked to bootstrap via `bp3 init-repo --lifecycle alpha|beta|prod`); stay dormant in non-bp3 repos.

## Diligence gate (runs first when landing a quest)

Landing is a claim: every node did what its `quest.json#nodes[]` (or legacy `NODE.md`) entry promised.
Before any playback or audit, check each node:

| Check | Pass evidence |
|---|---|
| Design settled | no open questions in `quest.json` (or legacy `NODE.md`); no unadopted `quest.red-ink.json` / `quest.2b-reviewed.json` (or legacy `*.red-ink.md`) working copy |
| Acceptance met | every Acceptance case has `observed` evidence (run output, ledger line, test), not prose |
| Review judged the node | the grade verdict binds the bound commit AND the node's acceptance cases |

Any node failing a check stops the landing. Do not present a clean
playback over a failed node: open `/red-ink` on that node (working
copy, owner as gate) and settle it first.

## Procedure

1. **Diligence gate & Landing IIUC (when `<quest>` is landing):**
   - Run the diligence gate and report its table first.
   - State the verdict in the quest's own Success picture words, give
     the settled one-diagram map, decision record (`before -> after`),
     files touched, exact verification run (and what was not run),
     and deliberately open items.
   - Run `bp3 release <quest> --dry-run` (read-only) to preview the
     next semver tag, `release_kind` (`github` vs `git_tag`), and
     rendered "What changed" notes inside the Landing IIUC.
   - Write `docs/quests/<quest>/demo/demo.sh` (scratch sandbox,
     never this repo's state; exercises happy path, refusal path, and
     recovery where one exists; echoes commands and fails non-zero on
     mismatch). Record with
     `asciinema rec --overwrite --headless -c ./demo.sh demo.cast`
     when `asciinema` is installed, or run `demo.sh` live and quote
     its observed output.
2. **Deterministic audit (`bp3 warden`) & full-session human involvement (`human-log` / `query`):**
   - Run `./bin/bp3 warden <quest>` (or `bp3 warden <quest>` in host
     mode; discovers JSON-only quests with `quest.json` as well as legacy
     `QUEST.md` quests, including proposed quests; use `--session latest`
     for standalone post-`/red-ink` sessions, or omit `<quest>` for a repo
     sweep).
   - `bp3 warden` runs Warden Chapters alongside the git/session checks:
     - `design_followup_unlanded` (verifies every `chapters.red_chair`
       `followup_node` in `quest.json` actually landed) and
       `open_questions_survived` (catches `chapters.red_chair.open_questions`
       still open at `goal_fin`);
     - `grade_rule_ids` and cross-quest `feedback_rollup` telemetry
       aggregated from ledger `e grade --rule-ids` and `feedback.json`
       records against `context.json#chapters.grading`;
     - status-only `quest.json` flips plus `log.json` / `feedback.json`
       post-land commits are filtered without masking post-land node
       rewrites in `quest.json`.
   - `bp3 warden` reports intentional `--kind human-gate` approvals in
     `planned_gates` (never as `Major human_steer`), keeping `human_steer`
     strictly for unplanned `e block`, cycle-cap escalations, and mid-code
     interruptions.
   - `bp3 warden <quest>` also surfaces unresolved scratchpad
     `kind=gotcha` entries read-only in `scratchpad_gotchas` (and as an
     open-gotcha count suffix in table output, without adding defect
     findings); fold recurring `scratchpad_gotchas` alongside `findings`
     and `human-log` into the `<= 3` harness proposals.
   - Run `bp3 warden human-log <quest>` (or `--session latest` /
     `--phase red-ink`; recognizes `quest.red-ink.json`,
     `quest.2b-reviewed.json`, and `feedback.json`) across
     `init -> red-ink -> induct -> fin`, drilling in with
     `bp3 warden query <session-id|latest> --around <step> [--window 5]`,
     and fold recurring friction into `<= 3` proposals.
   - `bp3 warden` reads `backpack.json` (`warden.grade_wall_s`,
     default `300`) and emits `missing_repo_config` (`minor`) when
     `backpack.json` is absent at the repo root — bootstrap it with
     `bp3 init-repo --lifecycle alpha|beta|prod` (and remove stale local
     generated skill copies with `bp3 skills prune-local`).
   - Never invent findings outside deterministic `bp3 warden` output
     and directly cited evidence (`ledger:*`, `metrics:*`, `git:*`,
     `tx:*`, `desk:*`, `repo:*`).
   - Inspect each cited `evidence_ref` and group findings by root
     cause.
3. **Write standalone `docs/quests/<quest>/feedback.json` (when auditing `<quest>`; legacy `FEEDBACK.md` read-only compatible):**
   - Keep `quest.json` as the plan of record and `log.json` (legacy
     `LOG.md`) as the build log; write post-quest review state only to
     `feedback.json` (its presence marks `<quest>` reviewed for bare
     `bp3 warden` and feeds cross-quest `feedback_rollup`).
   - Fields in `feedback.json` (or sections in legacy `FEEDBACK.md`):
     - **Human post-land feedback**: bugs, steering friction, or
       surprises reported by the owner after `node_fin`.
     - **Warden deterministic summary**: exact `bp3 warden <quest>`
       counts (`by_layer`, `by_rule`, `sessions_scanned`), `grade_rule_ids`,
       and audited findings (with `rule_id` and TP/FP classification).
     - **Human-involvement patterns**: short digest from `bp3 warden
       human-log` / `query` (recurring friction, jargon gaps, preferences).
     - **Proposals (`<= 3`)**: ranked by ROI, citing exact finding
       refs and target files.
     - **Owner disposition**: recorded decision per proposal
       (`applied <sha>` | `icebox <path>` | `quest <path>` | `skipped`).
4. **Draft `<= 3` concrete proposals (anti-bloat rules):**
   - **Hard cap:** propose at most **3** improvements per `/warden`
     run, ranked by ROI.
   - **Deterministic first:** prefer a lint check, script, or test
     over a prose rule. Only propose prose when no deterministic
     check can express the invariant.
   - **Pruning check:** whenever proposing an addition to governance or
     prose (`context.json`, `AGENTS.md`, `CLAUDE.md`, legacy `GRADING.md`,
     or a skill), inspect the target file for stale or redundant lines to
     prune — name what to delete, or state plainly why nothing can be cut.
5. **Present for tiered owner disposal (warden proposes, owner disposes):**
   - Stop and ask the owner to dispose each proposal (plus promote or
     another pass when landing):
     - **Small harness fix (1–2 files):** on owner go, apply directly
       as one clean bp3 commit, verify with `make check`, and record
       its SHA in `FEEDBACK.md`.
     - **Larger / multi-file fix:** freeze to `docs/icebox/` via
       `/icebox` or frame as a follow-up quest via `/quest`, and
       record the path in `FEEDBACK.md`.
     - **Skip / defer:** mark `skipped` in `FEEDBACK.md`.
     - **Cross-repo `bp3` bug or feature (host mode):** never edit
       `bp3`'s checkout from a downstream repo — file it via
       `bp3 ticket add --to bp3 --kind bug|feature --title "..." --body "..."`
       (repos auto-register on `bp3 init`). In self mode, inspect
       incoming tickets with `bp3 ticket list --to bp3` (then
       `bp3 ticket read|claim|unclaim|done|dismiss <id>`).
     - **Promote / release (owner go only):** run
       `BP3_DECIDER=human bp3 release <quest>` (or
       `BP3_DECIDER=human ./bin/bp3 release <quest>` in self mode) to
       atomically CAS-move `master`, tag `vX.Y.Z`, publish the
       GitHub Release (or local tag), and auto-release clean quest
       desks and merged `quest/<slug>` branches
       (`bp3 harness desk prune [--dry-run]` sweeps any leftovers).

## Rules

- **Warden proposes, owner disposes:** never auto-commit fixes,
  never auto-edit `context.json`/`GRADING.md`/`AGENTS.md`/skills, never promote, and
  never push without explicit owner approval.
- **Deterministic findings only:** every finding traces back to
  `bp3 warden` output or a cited git/ledger/transcript artifact —
  never fabricated prose complaints.
- **Read-only on bp3 state:** never hand-edit `state.yaml`,
  `ledger.jsonl`, or `metrics.jsonl`, and take no `bp3 q` state moves.
- **Keep `feedback.json` concise:** structured counts, exact `rule_id`s
  and refs, readable in one sitting.
