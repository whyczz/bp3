---
name: induct-map
description: "Run all remaining waves of a bp3 map unattended by default. Checkpoint each verified wave on map/<slug>, batch required human input, and stop at release preview. Use --one-wave for a single checkpoint."
---

# Induct Map

`/induct <map> [budget] [--skip-verify --reason "<text>"]` and `/induct-map [<slug>] [budget]` run **all remaining waves**.
Resolve an omitted slug to the sole active map once, then pin it (except
`--skip-verify`, which requires an explicit named map). No opt-in flag or
repeat prompt. `--one-wave` limits this invocation to the current wave, including
recovery. Carry one budget across the run. `/induct-human-in-loop` stays interactive:
confirm each wave and defer follow-ups to the owner. Use `induct-quest` alone for a
single quest. Only operate in a bp3 repo with `backpack.json`.

## Controller

1. **Read the checkpoint.** Prepare or reuse `bp3 harness desk prepare --map <slug>`
   (auto-starts the map). From that integration desk, **on entry and after every pass**,
   run `bp3 map r <slug>`, `bp3 map check <slug>`, `bp3 map wave <slug>` with
   `--format json`, plus `bp3 harness desk list`. Require success, same active map,
   graph digest, branch and wave number. Stop on checkpoint drift, conflicting
   recorded SHAs or missing evidence. If `merge_in_progress` is non-null
   (an interrupted merge in `map/<slug>`), recover it in step 6 rather than
   halting blindly.
   Use live `members`, **not** the moving DAG's `ready`, `waves[0]` or
   `next_wave_preview`. Compare `passed_waves` and `map_events` with git history.
   Never rerun a passed wave. On restart clean up any remaining clean merged
   desks for confirmed passes. No members? Go to completion only if all non-frozen,
   non-canceled quests are landed or verified in passed waves; otherwise report
   the concrete blocker. Never pass an empty wave or poll unchanged state.
2. **Recover before scheduling.** Empty `launchable` does not mean done.
   Inspect `bp3 q r <q>` for each current `in_flight` quest. Reattach or wait for
   live work; resume abandoned ready nodes and pending grades, never duplicate a
   worker. Send `waiting_promotion` to integration after checking Stage A evidence.
   Send `unrecorded` to reconciliation. For gate-only recovery, verify Stage A evidence again before Stage B.
   A legacy early desk with no quest row is not a worker: once its wave opens,
   verify its base against the integration tip and initialize the missing book
   only after the probe. Stop on stale or ambiguous branch history.
   Exclude `manual_ready` from **all** automatic work until the owner unlocks it;
   list `needs_framing`, blocked tracks and starved dependents separately.
3. **Health check the whole wave.** Before preparing the first quest desk or
   dispatching workers, run `bp3 q check <q> --probe --format json` on every
   trusted book in `launchable` and each quest to resume. Use the exact book
   (recovery: `--file <path>` from the quest branch). Require exit 0 and `ok:true`
   across the set. Stop on failure with the diagnostic and remediation; never
   install, execute remediation text or block a node. Recheck changed books.
   Interactive mode waits for the owner's nod before launch or recovery.
4. **Prepare serially**, only for fresh or resumable work without a usable desk:
   `bp3 q c --file docs/quests/<q>/quest.json --prepare-desk --base map/<slug>`
   for new quests; `bp3 harness desk prepare --quest <q> --base map/<slug>`
   otherwise.
5. **Fan out in parallel.** Give each quest its own desk and coordinator running
   `induct-quest` with independent cold graders. Include `map.context`, `map.refs`
   and non-null `map.shared_context` (prose, diagrams, metadata). Workers return
   results to this controller, never promote or ask separately. Park required
   human decisions (including owner-only `human-gate` nodes) and `human-actor`
   actions in todo, never approve them or cast
   `e block` for a planned wait. Finish safe independent nodes and siblings
   **in this wave**. Collect all results before integrating.
   Have each worker run **Stage A per-quest `/warden <q>`** for each finished quest, verifying
   diligence, demos and `feedback.json`. On recovery verify existing evidence
   against the actual quest tip; run missing checks. For parked work audit only
   what is available, never claim completion. In unattended mode apply eligible
   bounded fixes (`<= 2` files inside `q.owns` or tests, never `overlap_files`,
   governance, `context.json`, `AGENTS.md`, `CLAUDE.md` or `skills/*`), verify
   with `execution.gate`, record `applied <sha> (wave-auto)` in feedback.
   File cross-repo bp3 tickets; queue optional proposals as `pending-owner`.
6. **Integrate serially.** Re-read the current plan after each change.
   For a completed, verified member not already recorded, check git ancestry
   against the full quest tip (including feedback). Merge only missing work:
   `git merge --no-ff quest/<q>` inside `map/<slug>`. Never rebase graded commits.
   - **Unattended conflict resolution:** when Git marks a merge conflict (expected
     `overlap_files` or other compatible additive/semantic edits), **do not halt
     or ask for LGTM just because Git marked a conflict**. Examine the merge base
     (`git merge-base HEAD MERGE_HEAD` / `:1:<file>`), both diffs (`<base>..HEAD`,
     `<base>..MERGE_HEAD`), both quests' contracts (`quest.json` chapters/acceptance,
     `map.json` `shared_context`/`chapters`/`owns`/`overlap_files`), and Stage A
     evidence (demos, test suites, `feedback.json`). Choose the additive or
     semantic resolution (not limited to line unions) that preserves **both**
     intents, verify zero conflict markers (`git diff --check`), stage and commit
     the two-parent merge keeping graded history, and record resolved files and
     rationale in the merge commit message and in
     `bp3 map merged <slug> --quest <q> --commit <merge_sha> --reason "..."`.
     Verify focused regressions covering both quests' intents, both quests' demos
     (when present), and Stage B + the full integrated gate at the exact clean
     SHA before `wave-pass`, then continue remaining waves automatically.
     **Never** silently take a side (`-s ours`/`-X ours`/`-X theirs`), drop work
     or tests, waive gates, attest human, or release.
   - **Escalate instead of resolving:** abort any unfinished merge cleanly
     (`git merge --abort`) and route to `required[]` (`handoff`) or `failed:true`
     (`stop`) ONLY for genuine incompatible/contradictory contracts or
     requirements, scope/owner decisions (`context.json#chapters.rules`,
     governance, breaking API choices), uncertain/ambiguous git history (missing
     landed commits, rewritten branches, conflicting SHAs), or unresolved
     verification/gate failures.
   - **Interrupted merge recovery (zero duplicate records):** if interrupted
     before commit (`merge_in_progress` / `MERGE_HEAD` active), inspect
     `MERGE_HEAD` and `unmerged_files`, then either finish resolving, verifying,
     and committing or `git merge --abort` and re-merge cleanly — never start a
     merge on a dirty desk. If interrupted after Git commit but before recording
     (`unrecorded` lists `<q>`), verify the existing first-parent merge, clean
     tree, and all landed node commits; never merge twice. For a fully landed
     commitless quest with no outstanding branch work, use current map HEAD.
     Record once with `bp3 map merged <slug> --quest <q> --commit <merge_sha> --reason "..."`.
     On a lost reply re-read events first. Respect existing matching records
     (`idempotent: true`); conflicting SHAs require reconciliation, not a blind
     retry.
   - **Interactive mode (`/induct-human-in-loop`):** pause on integration merge
     conflicts and present the base, both diffs, contracts, and proposed
     resolution for owner confirmation before committing or advancing.
7. **Stage B — ONE unified E2E Wave Warden per wave.** Run `bp3 warden <slug>`,
   map reads/checks, integrated demos and applicable end-to-end checks even at
   a partial stop or a gate-only restart. Reconcile Stage A feedback and fresh
   findings with live approvals, locks and active quest scratchpads. Re-evaluate any
   unresolved mandatory finding before passing. Use `bp3 q <q> scratchpad add`
   for required Warden actions and `bp3 q <q> scratchpad read --active` on
   recovery; resolve only with evidence. Apply and verify eligible bounded
   fixes as in Stage A and repeat affected checks. Never apply shared or governance proposals automatically.
   Resolve the gate from `bp3 config` (`repo_config.execution.gate`, sourced from
   `backpack.json` `execution.gate`, falling back to `make check-full` only when
   unset). Under an active owner-authorized `--skip-verify --reason "<text>"`,
   skip only that full-suite gate command while still running focused
   regressions, integrated demos, and Stage B Warden at the exact clean map HEAD
   SHA, and record `full_suite_verify: skipped` (never `passed`). Otherwise run
   the full gate on clean map HEAD after integration and fixes; capture the SHA
   before the gate, check clean and unchanged afterward. Any change invalidates
   success. Bind Stage B and the gate (or focused checks under `--skip-verify`)
   to the same SHA. On any change, repeat both at the new SHA.
   A red gate, red focused check, or missing mandatory evidence is never advisory.

## Boundary decision

Use this jq filter on the controller's observations, **not** on raw tool output.
`required` is the array of unresolved decisions/actions, including manual locks in the current wave,
owner-only gates, escalated merge conflicts (contradictory contracts, scope/owner decisions,
uncertain history) and required Warden decisions. Resolved, verified integration conflicts,
optional suggestions, informational findings and successful checks are **not** required.
`failed` covers hard failures (including unresolved verification or gate failures);
`verified` requires green Stage B and gate at the captured SHA. Take `ready_for_gate`
from a fresh wave read for the same members and wave. `one_wave` reflects the
explicit flag. Set `passed:false` before recording. Only after verifying the
recorded pass set `passed:true` and `complete` from step 1. Keep the original
wave's observations for this decision. Missing evidence stops the run.

```jq
if .failed != false or (.one_wave | type) != "boolean" then "stop"
elif (.required | type) != "array" then "stop"
elif (.required | length) > 0 then "handoff"
elif .ready_for_gate != true or .verified != true then "stop"
elif .passed == false then "pass"
elif .passed != true then "stop"
elif .complete == true then "preview"
elif .complete != false then "stop"
elif .one_wave == true then "checkpoint"
else "continue" end
```

- **stop / handoff:** no pass. Batch **all** required input into one handoff before
  the next wave, even if it has independent work. Include each quest/node, exact
  action or decision, evidence, failed command and safe resume point. Stop on no
  safe progress or exhausted budget; do not spin. Resume with `/induct <slug>` at step 1 after resolution.
- **pass:** only now issue
  `bp3 map wave-pass <slug> --wave <n> --commit <head_sha> --reason "..."`
  (on reviewed maps follow **Reviewed maps: from merge to release** below with `--evidence FILE`; on ordinary maps, strictly under an active owner-authorized `--skip-verify --reason "<text>"`,
  `BP3_DECIDER=human-lgtm-from-llm-session bp3 map wave-pass <slug> --wave <n> --commit <head_sha> --skip-verify --reason "<text>"`).
  Include gate (or `full_suite_verify: skipped` + focused check) and Warden evidence. Require success, re-read step 1 from the map
  desk and confirm the matching pass and increment. Release clean merged desks
  (`bp3 harness desk release --quest <q>`). Re-evaluate the filter with the
  verified pass; never advance on a failed or ambiguous write.
- **preview:** go to completion even in single-wave mode. **checkpoint:** report
  the saved wave and stop. **continue:** immediately run the next wave without
  acknowledgement, unless budget is exhausted or the interactive overlay requires
  confirmation. Never reuse the previous launch set.

## Handoff or completion

Keep short progress updates, not a prompt per wave. Give one consolidated report:
passed waves and SHAs, resolved integration conflicts (files, rationale, merge SHA),
full-suite verification waivers when active (`skipped`, reason, authorization, bound node/wave SHAs),
diligence, demos, gate outcomes, `wave-auto` fixes,
`yolo_approvals`, parked and starved work, and `<= 3` deduplicated optional
proposals (never cap required actions). For approvals show `bp3 q approve --show`
and paste-safe commands with `--expect-seq` and `--commit`, disambiguating multiple
nodes explicitly. Only the owner may run `bp3 map unlock <slug>`:

```bash
! BP3_DECIDER=human bp3 map unlock "$SLUG" \
  --quest "$QUEST" \
  --reason "ready to launch"
```

On completion run `bp3 release --map <slug> --dry-run` once (never inheriting
`--skip-verify`) and report `ready_to_release`, `worktree_blockers[]` and
`preview_digest`. **Stop here.**
Only after explicit owner LGTM for that preview may a separate release use
`bp3 release --map <slug> --ack-session <id> --ack-step <n> --preview-digest <digest>`.
Alternatively the owner runs:

```bash
! BP3_DECIDER=human bp3 release \
  --map "$SLUG"
```

## Reviewed maps: from merge to release

**Bootstrap exception — engineering-blueprints only.** Use the prior trusted
workflow to check Wave 3 at H and launch the terminal once. Freeze H through
development. Before merging, after independent verification of the new build,
switch writers once: explicitly run `bp3 map start M` at H to pin the approved
policy. Match the one existing terminal start, desk, Book, branch ancestry
and session to H; do **not** launch again. Replace the prior bare pass by
running open → gate below for Wave 3 at H; require the next wave stays 4.
Never import old proof or retroactively certify dispatch. Park on ambiguity.

**Check the merge.** After all serial merges use clean `map/M` at S, with
approved target tip T. For each phase call
`bp3 map wave-pass M --wave W --commit S --reason WHY --evidence FILE`
with the indicated strict JSON file. Retain actual results outside Git in
the returned directory, exact names and bytes, no symlinks or extra keys.

1. `{"phase":"open"}` → opening event ID A (`attempt`), binding, directory
   and candidate. Verify S, T, topology, contributions and approved inputs.
   Run the approved `candidate.gate` once on S (here `make check-full`, no
   fallback or node receipt). Retain `gate.json` with attempt, binding,
   command, exit, output, head_before, head_after, clean_before, clean_after.
2. Terminal only: also run **all** inherited and local checks together on S.
   Retain `checks.json` with binding, revision S, baseline
   `candidate.reference` (not T), series including definition digests and
   raw pairs; empty array only for verified absence. Seal the captures in
   `retained.json`: opening binding and `files` mapping each filename to its
   lowercase SHA-256. Submit
   `{"phase":"gate","attempt":A,"gate":"gate.json","checks":"checks.json"}`
   (substitute numeric A). Earlier waves use `checks:null` and get
   `wave_pass`. Failed, noisy or missing evidence: no review or walkthrough.
3. Terminal success → `review_pending`, **not** a pass. Only on
   `dispatch:true` send the exact three-line prompt_stub, brief_path and
   brief_digest to a fresh independent read-only red-chair leaf in the
   returned detached desk. Never a writer, earlier grader or owner; no
   rationale, prior verdict, tests, edits or state commands. Missing reviewer
   parks the wave in either mode. Record `dispatch.json` at launch with
   attempt, pending, opening binding, actual child_id and brief_digest.
   Retain `review.json` with child_id, brief_digest and unedited child JSON
   as answer (role, desk binding, assumption, independent interaction probe,
   observation, anchored proof, uncertainty, findings, verdict). Seal just
   those two files as above in `review-retained.json`. Submit
   `{"phase":"review","attempt":A,"review":"review.json"}`.
   Critical/major defeats any LGTM. Require terminal `wave_pass` and
   `technical_eligibility:true`. This static challenge is the last technical
   check; Stage B reports only. No release-time gate or merge.

**Recovery.** Before dispatch, retry only the matching gate submission for
a known interrupted desk allocation; require identical desk and brief.
Never replay a grant. For ambiguous delivery retain launch evidence, supersede
with a new opening and repeat gate, combined checks and a fresh review.
Park unresolved identities, missing dispatch records or dirty desks; never
clean foreign work. After refusal inspect the diagnostic. Recorded drift
spends proof even if refs are restored: start over, including review.

**Correction, not reading.** For an accepted fix stop promotion, retire the
packet, require no live claim or outstanding attempt and verify independently
approved scope: the pinned original standard code node uniquely names
`correction:N` in notes, with full original acceptance, roles, tiers, checks
and owns preserved. If coverage is not expressible, park for reviewed
reframing. Run `bp3 q Q c N --kind code --depends-on ORIGINAL` to invalidate
old proof before work (dependency alone orders, not inherits). Fast-forward
the clean owned quest branch to S, never rebase or redispatch initialization.
Hand off and cold-grade N normally. Merge its graded tip serially with
`--no-ff` onto S and record
`bp3 map merged M --quest Q --commit S2 --supersedes PREVIOUS_MERGE --reason WHY`.
Repeat open → full gate + combined checks → fresh red chair on S2 in the
same wave. Refresh the packet only on ship.

**Optional walkthrough.** After ship offer a read-only packet for the exact
`git diff T..S`, grouped by quest/node: key hunks, heading hints where
available, concepts and estimated reading time. Skip commitless nodes.
`bp3 code read Q N --commit C` describes a historical handoff, not S:
check against the complete combined diff, label superseded lines and show
integration-only changes separately. Include the full diff; use it alone
if packet or anchors are missing. Link evidence and blockers separately.

| Coordinator input | Action | Effect |
| --- | --- | --- |
| no reader | continue | no assignment or wait |
| unfinished reading | continue | no acknowledgment due |
| unanswered question | continue | answer separately; no correction |
| explicit hold during gate | hold after check | finish the running check; stop before the next step |
| outstanding hold | hold | carry across turns and handoff, even on success |
| explicit resume | revalidate | check live refs, proof, attempt and blockers; continue only if current |
| accepted correction | correct | retire the packet and follow the graded correction path |
| explicit release approval | authorize | only for the exact current eligible preview, never while held |

Only explicit pause holds coordination at the next safe boundary. Until
explicit resume the hold takes precedence over all other rows: no advance
or release instructions. These are coordinator actions, not chat parsing
or reader state. Resume never authorizes release. Use Step 7 separately:
match S, target ref/T, graph_digest, proof, stamp plan and preview_digest
from a fresh dry-run. Require fast-forward and fresh owner authorization;
park stale or ambiguous claims for reconciliation, never retry on new refs.

## Owner-authorized full-suite waiver (`--skip-verify --reason "<text>"`)

Only active when the **owner explicitly invokes** `/induct <map> --skip-verify --reason "<text>"`
with a named map and a nonblank reason (refuse blank reasons, unnamed maps, or
agent self-invocation). Strictly scoped to **this invocation and named map** —
never persisted, never inherited on restart, **never** allowed on reviewed
maps, and **never** inherited by `bp3 release --map`.

- **Node grading:** workers pass `BP3_DECIDER=human-lgtm-from-llm-session` with
  `--skip-verify --skip-verify-map <slug> --skip-verify-reason "<reason>"` on
  `code` node `e handoff --prepare-grades`; `bp3` binds `full_suite_verify: "skipped"`,
  reason, authorization, and commit SHA into the ledger and cold `correctness` brief.
- **Wave Stage B:** skip only the full-suite `execution.gate` command and pass
  `BP3_DECIDER=human-lgtm-from-llm-session` with `--skip-verify --reason "<reason>"`
  on `bp3 map wave-pass <slug> --wave <n> --commit <head_sha>`.
- **Mandatory checks never waived:** focused acceptance checks (`prove_by.cmds`,
  `prove_by.checks`, and targeted regressions), independent review (`craft`, `red-chair`, and
  substantive `correctness`), Stage A & Stage B Warden, integrated demos,
  dependencies, manual locks, human gates, and exact clean bound SHAs stay
  mandatory. Never override substantive `needs_fix` findings or rewrite prior
  grades. Always record `skipped` (never `passed`), reason, authorization, and
  bound SHAs in the audit trail and consolidated report.

## Rules

- Main checkout (`master`) stays untouched until the entire map is done and
  released on explicit owner go (chat-LGTM acked `bp3 release --map` or
  manual `BP3_DECIDER=human bp3 release --map <slug>`).
- Always merge quest branches into `map/<slug>` serially with
  `git merge --no-ff`; never `rebase` graded commits.
- Never attest (`BP3_DECIDER=human` is never set), never auto-approve
  `human-actor` (use `BP3_DECIDER=human-lgtm-from-llm-session` only after explicit owner LGTM in-session)
  or `bp3 map unlock`, never promote without explicit owner
  chat-LGTM ack or owner manual run, and never push.
- Format all human-facing `approve`, `unlock`, and manual `release` commands as
  short paste-safe fenced `bash` blocks (trailing `\` with zero trailing
  spaces, `!` strictly on line 1 for Pi).
- State moves only through `bp3 q`, `bp3 map`, `bp3 harness desk`, and `bp3 release`.
