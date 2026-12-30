---
name: warden
description: Land a bp3 quest and run the self-improving audit — diligence gate, Landing IIUC + runnable demo, deterministic bp3 warden audit, standalone feedback.json, and ranked evidence-backed harness proposals for owner disposal.
---

# Warden

Use when a human or Controller invokes `/warden [<quest>]`, when a
quest reaches promotion (`goal_fin`), or when asked to review a
finished quest, demo what shipped, or audit the repo for harness
waste. Replaces `/trial` as the single landing and self-improvement
skill.

One output:
- With `<quest-or-map>` (landed/proposed quest or map after `/red-ink`): diligence gate (when landing a quest), Landing IIUC + runnable demo (when landing), `bp3 warden <target>` findings + `planned_gates` + Warden Chapters (`design_followup_unlanded`, `open_questions_survived`, `grade_rule_ids`, `feedback_rollup`, plus red-ink rules `red_ink_slice_thrash`, `red_ink_baseline_rewrite`, `red_ink_lgtm_unverified`, `red_ink_tick_drift` across both quests and recursive map `plan:<child>` reviews; fails closed `E_CONFLICT` if a quest and map share a slug), full-lifecycle `bp3 warden human-log <target>` insights, standalone `docs/quests/<quest>/feedback.json` when landing, and ranked, evidence-backed harness proposals for owner disposal.
- With `--session <id|latest>` (standalone post-`/red-ink` or ad-hoc review): `bp3 warden --session <id|latest>` + `bp3 warden human-log --session <id|latest> [--phase red-ink]` (drilling in with `bp3 warden query`) and ranked, evidence-backed proposals in chat.
- With no `<quest>`: repo-wide `bp3 warden` sweep (repo invariants + last 5 unreviewed quests without `feedback.json`) and ranked, evidence-backed proposals.

Use `quest` to frame a new quest, `red-ink` while a design is still
being settled, `induct` to run nodes, `using-bp3` for a
single state edge, and `icebox` to freeze a deferred idea.

Scope: active in git repos with `backpack.json` at root (or when explicitly invoked to bootstrap via `bp3 init-repo --lifecycle alpha|beta|prod`); stay dormant in non-bp3 repos.

## Diligence gate (runs first when landing a quest)

Landing is a claim: every node did what its `quest.json#chapters.nodes[]` entry promised.
Before any playback or audit, check each node:

| Check | Pass evidence |
|---|---|
| Design settled | no open questions in `quest.json`; no unadopted `quest.red-ink.json` / `quest.2b-reviewed.json` working copy |
| Acceptance met | every Acceptance case has `observed` evidence (run output, ledger line, test), not prose |
| Required review or approval | for graded nodes match the consumed attempt to the exact revision, expected roles and every acceptance case; for other nodes verify the authorized handoff or approval instead |

Read `bp3 q <quest> n <node> r` by cycle. For grades compare `grades[]` with
`evidence[]`: `verified` means proof was checked, not that the gate
passed. Inspect the binding, challenges, gate, checks and workload.
Legacy `absent` means no recorded proof, not a failed check or implied
pass. Require independent historical receipts for those cases; never
infer grades from transcripts or metrics. Report missing proof separately
from verified failures, and include retry cost, probe seconds and lookup
bytes from direct collection when available.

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
   - Run `bp3 release <quest> --dry-run` (read-only) to surface
     `ready_to_release`, deduplicated `worktree_blockers[]`
     (`Worktree.inspect_info`), `preview_digest`, the next semver tag,
     `release_kind` (`github` vs `git_tag`), and rendered "What changed"
     notes inside the Landing IIUC. Fix or report any dirty
     `worktree_blockers[]` before asking the owner for release go.
   - **Three-point release-version provenance check (#129):** `bp3 release`
     only syncs `src/quest/gitx.ml` (self mode) or a pre-existing tracked
     root `VERSION` file — never assume it rewrites arbitrary downstream
     language version literals. For any tagged binary/CLI release, verify
     independently across three points (never trusting agreeing `health` and
     `schema` probes alone): (1) intended git tag / source version, (2) built
     release artifact version, and (3) installed `$PATH` binary version
     (`command -v <bin>`). (Cross-repo handoff checklist: propagate this
     check plus TTY-table / piped-JSON / `--format table|list|json` rules to
     external `bp3-yap-skills/skills/expert-cli/SKILL.md`.)
   - Write `docs/quests/<quest>/demo/demo.sh` (scratch sandbox,
     never this repo's state; exercises happy path, refusal path, and
     recovery where one exists; echoes commands and fails non-zero on
     mismatch). Record with
     `asciinema rec --overwrite --headless -c ./demo.sh demo.cast`
     when `asciinema` is installed, or run `demo.sh` live and quote
     its observed output.
   - **Alpha MOVE FAST (`lifecycle: alpha`, Ticket #136):** separate shipping
     code from changing a live machine — do NOT make temp-desk owner smoke
     tests or optional migrations prerequisites for `bp3 release`. Once
     automated gates pass and single-shot release authorization is given,
     `bp3 release` lands, tags, pushes, and installs in one shot (emitting
     `## Breaking changes` when breaking); dogfood the released build
     post-release via the normal installed command, report any unrun live checks
     explicitly (never mark them complete by release), and keep explicit owner
     approval for destructive data/config changes (`beta`/`prod` policy
     unchanged).
2. **Deterministic audit (`bp3 warden`) & full-session human involvement (`human-log` / `query`):**
   - Run `./bin/bp3 warden <quest-or-map>` (or `bp3 warden <quest-or-map>` in host
     mode; discovers quests via `quest.json` and maps via `docs/maps/<m>/map.json`
     / SQLite `maps` / `red_ink_events`, refusing `E_CONFLICT` if both share a slug;
     use `--session latest`
     for standalone post-`/red-ink` sessions, or omit target for a repo
     sweep).
   - `bp3 warden` runs Warden Chapters alongside the git/session checks:
     - `design_followup_unlanded` (verifies every `chapters.red_chair`
       `followup_node` in `quest.json` actually landed) and
       `open_questions_survived` (catches `chapters.red_chair.open_questions`
       still open at `goal_fin`);
     - `grade_rule_ids` and cross-quest `feedback_rollup` telemetry
       aggregated from ledger grade rule IDs and `feedback.json`
       records against `context.json#chapters.grading`;
     - status-immutable `quest.json` (`proposed` until `bp3 release`
       stamps `status: landed` once) plus `feedback.json` / `demo/`
       post-land commits are filtered without masking post-land node
       rewrites in `quest.json`.
   - `bp3 warden` reports intentional `--kind human-gate` approvals in
     `planned_gates` (never as `Major human_steer`), keeping `human_steer`
     strictly for unplanned `e block`, cycle-cap escalations, and mid-code
     interruptions.
   - `bp3 warden <quest>` also surfaces unresolved scratchpad
     `kind=gotcha` entries read-only in `scratchpad_gotchas` (and as an
     open-gotcha count suffix in table output, without adding defect
     findings) plus Layer 1/2 red-ink rules (`red_ink_slice_thrash`,
     `red_ink_baseline_rewrite`, `red_ink_lgtm_unverified`,
     `red_ink_tick_drift` — `Major` by default; verified shrinking cuts
     downgrade `red_ink_baseline_rewrite` and first-back
     `red_ink_slice_thrash` to `Minor` tagged `[simplification-cut]`,
     and verified mid-walk `/auto-red-ink` delegation quotes carry across
     subsequent slices and `/compact` until `PAUSE_AND_REFLECT` `Resume`);
     fold recurring `scratchpad_gotchas` alongside `findings` and
     `human-log` into ranked harness proposals.
   - Run `bp3 warden human-log <quest-or-map>` (or `--session latest` /
     `--phase red-ink`; extracts AGY `USER_INPUT` + `ask_question` /
     `AskUserQuestion` `TOOL_RESULT` on `/tmp/bp3-desks/*/drafts/red-ink-*`,
     recognizes `quest.red-ink.json`, `map.red-ink.json`,
     `quest.2b-reviewed.json`, `bp3 red-ink`, `bp3 map`, and `feedback.json`,
     keeping recursive map `plan:<child>` turns in-scope) across
     `init -> red-ink -> induct -> fin`, drilling in with
     `bp3 warden query <session-id|latest> --around <step> [--window 5]`,
     and fold recurring friction into ranked proposals.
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
3. **Write standalone `docs/quests/<quest>/feedback.json` (when auditing `<quest>`):**
   - Keep `quest.json` as the plan of record (live state lives in `bp3.sqlite`);
     write post-quest review state only to
     `feedback.json` (its presence marks `<quest>` reviewed for bare
     `bp3 warden` and feeds cross-quest `feedback_rollup`).
   - Fields in `feedback.json`:
     - **Human post-land feedback**: bugs, steering friction, or
       surprises reported by the owner after `node_fin`.
     - **Warden deterministic summary**: exact `bp3 warden <quest>`
       counts (`by_layer`, `by_rule`, `sessions_scanned`), `grade_rule_ids`,
       and audited findings (with `rule_id` and TP/FP classification).
     - **Human-involvement patterns**: short digest from `bp3 warden
       human-log` / `query` (recurring friction, jargon gaps, preferences).
     - **Proposals (ranked, evidence-backed)**: ranked by ROI, citing exact finding
       refs and target files (no artificial cap; emit every justified proposal).
     - **Owner disposition**: recorded decision per proposal
       (`applied <sha>` | `icebox <path>` | `quest <path>` | `skipped`).
4. **Draft ranked, evidence-backed proposals (anti-bloat rules):**
   - **No hard proposal cap (Ticket #33; formerly hard-capped at `<= 3`):**
     emit any number of concrete proposals justified by deterministic findings
     or cited human-log/scratchpad evidence, ranked by ROI — never pad with
     speculative prose or hide real findings behind an arbitrary ceiling.
   - **Deterministic first:** prefer a lint check, script, or test
     over a prose rule. Only propose prose when no deterministic
     check can express the invariant.
   - **Pruning check:** whenever proposing an addition to governance or
     prose (`context.json`, `AGENTS.md`, `CLAUDE.md`,
     or a skill), inspect the target file for stale or redundant lines to
     prune — name what to delete, or state plainly why nothing can be cut.
5. **Eagerly apply concrete follow-ups & present remaining proposals for tiered owner disposal (Ticket #63):**
   - Do not leave concrete, verified follow-ups as prose-only lists. Apply
     safe, scoped items eagerly and present only owner-gated or larger
     decisions for disposal (`warden proposes, owner disposes`):
     - **Small concrete follow-up / harness fix (1–2 files, non-governance):**
       eagerly apply unambiguous, verified code/test/doc polish and deferred
       `[minor]` grader `FOLLOW-UPS` (strictly outside owner-signed stack
       rules `context.json#chapters.rules` and never touching release gates)
       directly as one clean bp3 commit, verify with `make check` (or the
       repo's configured `execution.gate`), and record `applied <sha>` in
       `feedback.json`. (Under `/induct-human-in-loop`, ask for owner go
       first.)
     - **Cross-repo `bp3` bug or feature (host mode):** eagerly file it via
       `bp3 ticket add --to bp3 --kind bug|feature --title "..." --body "..."`
       (never edit `bp3`'s checkout from a downstream repo; repos
       auto-register on `bp3 init`) rather than leaving it as prose. In self
       mode, inspect incoming tickets with `bp3 ticket list --to bp3` (then
       `bp3 ticket read|claim|unclaim|done|dismiss <id>`).
     - **Governance, owner-signed stack rules, or larger / multi-file fix:**
       keep `context.json#chapters.rules` (requires `/teach` pitch + dated
       owner-words `signoffs[]`), `AGENTS.md`/`CLAUDE.md`/`skills/*` edits,
       and multi-file follow-ups strictly owner-disposed — freeze to
       `docs/icebox/` via `/icebox` or frame as a follow-up quest via
       `/quest`, and record the path in `feedback.json`.
     - **Skip / defer:** mark `skipped` in `feedback.json`.
     - **Promote / release (owner go or up-front `auto_land` only):** three verified paths atomically
       CAS-move `master`, tag `vX.Y.Z`, publish the GitHub Release (or local
       tag), and auto-release clean quest desks and merged `quest/<slug>`
       branches (`bp3 harness desk prune [--dry-run]` sweeps any leftovers):
       1. **Up-front auto-land (`--auto`, Ticket #174):** when `--dry-run` reports
          `auto_land.eligible: true` (trusted `master:quest.json` `auto_land: true`
          or owner-opted ticket `--auto-land` in `alpha`/`beta`, kill-switchable via
          `backpack.json#release.auto_land: false`), execute with `BP3_DECIDER` unset
          via `bp3 release <quest> --auto` (or `bp3 release --commit <sha> --ticket <id> --auto`);
          runs trusted `execution.gate` fresh and records `approver: "policy:auto_land"`
          (projected into `bp3 log --kind release`).
       2. **Chat-LGTM acked release (Ticket #122):** after presenting the
          `--dry-run` preview (`target`, `tag`, `preview_digest`,
          `ready_to_release: true`) and receiving an explicit owner release
          LGTM turn in chat, the agent executes with `BP3_DECIDER` unset
          (recording separate `approver: "human"` and `executor` in SQLite v7
          `release_acks`; never `--ack-session latest`; `--publish-only`
          remains strictly manual `BP3_DECIDER=human`):

```bash
bp3 release "$QUEST" \
  --ack-session "$SESSION_ID" \
  --ack-step "$STEP" \
  --preview-digest "$DIGEST"
```

       3. **Manual owner release:** present `BP3_DECIDER=human bp3 release <quest>`
          (or `BP3_DECIDER=human ./bin/bp3 release <quest>` in self mode) as a
          short paste-safe fenced `bash` block (trailing `\` with zero trailing
          spaces, `!` strictly on line 1 for Pi):

```bash
! BP3_DECIDER=human bp3 release "$QUEST"
```
     - **Backup SQLite state at landing (when configured):** check
       `bp3 db config get backup_dir`; when `backup_dir` is set, run
       `bp3 db backup` to capture an integrity-checked snapshot of
       `bp3.sqlite`.

## Rules

- **Eager on safe follow-ups, strict on owner gates (`warden proposes, owner disposes`):**
  eagerly apply concrete, verified 1–2 file non-governance follow-ups and
  file cross-repo `bp3` tickets, but never auto-edit owner-signed stack
  rules (`context.json#chapters.rules`), governance prose
  (`AGENTS.md`/`CLAUDE.md`/skills), never set `BP3_DECIDER=human`, never
  promote without up-front `auto_land` (`bp3 release <quest> --auto` when
  trusted `master:quest.json` has `auto_land: true` and `--dry-run` reports
  `auto_land.eligible: true`), explicit owner chat-LGTM ack (`--ack-session`,
  `--ack-step`, `--preview-digest`), or manual owner
  `BP3_DECIDER=human bp3 release`,
  and never push outside an authorized `bp3 release` without explicit owner
  approval (in `alpha`, one authorized `bp3 release` lands, tags, pushes, and
  installs without repeated approval prompts).
- **Deterministic findings only:** every finding traces back to
  `bp3 warden` output or a cited git/ledger/transcript artifact —
  never fabricated prose complaints.
- **Read-only on bp3 state:** never hand-edit `bp3.sqlite`
  directly, and take no `bp3 q` state moves.
- **Keep `feedback.json` concise:** structured counts, exact `rule_id`s
  and refs, readable in one sitting.
