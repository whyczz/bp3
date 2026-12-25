---
name: induct-map
description: "Run one wave of a bp3 quest map unattended by default onto map/<slug> in parallel quest desks, merge serially with --no-ff and the repo's execution.gate, and close with one unified E2E Wave Warden report."
---

# Induct Map

Use when routed from `/induct <map> [budget]` or invoked directly (`/induct-map [<slug>] [budget]`) to execute **one wave at a time** unattended by default onto its integration branch `map/<slug>`, leaving `master` untouched until the owner promotes.

Use `induct-human-in-loop` for interactive wave confirmation pauses with a human present, `induct-quest` to run a single quest, and `map` to author or migrate `docs/maps/<slug>/map.json`.

Scope: active in git repos with `backpack.json` at root; stay dormant in non-bp3 repos.

## Procedure (always one wave at a time)

No `--all-waves` multi-wave loop: each invocation runs Wave 1 of the current live map state onto `map/<slug>` and stops with Stage B E2E Wave Warden for the human. Re-invoke `/induct` (or `/induct-human-in-loop`) to run the next wave after disposing proposals.

1. **Ensure map desk & hard-gate the wave:** check the approved target
   Book. A reviewed map has an `integration` track with one terminal quest Q
   depending transitively on every other member. Require the engine pin at
   activation, not a candidate title or a flag. For an already active legacy
   integration map see Bootstrap below **first**. Otherwise run
   `bp3 harness desk prepare --map <slug>` (auto-starts `<slug>` in
   `bp3.sqlite` `maps` without modifying `map.json`; or run
   `bp3 map start <slug>` explicitly). Then run `bp3 map wave <slug>`
   (for reviewed maps use `bp3 map wave M --branch map/M`, M = slug).
   This is a hard gate: if `ok == false` (for example `E_OWNS_OVERLAP`,
   `E_CYCLE`, or `E_UNKNOWN_DEP`), stop and report the exact diagnostics.
2. **Empty launchable check:** if `launchable` is empty, reconcile in-flight
   sessions and outstanding reviewed checks first; only then go to
   Step 7 (Stage B E2E Wave Warden) reporting `landed_in_map`,
   `waiting_promotion`, `manual_ready` (unlockable by owner via a paste-safe
   `bp3 map unlock <slug>` block), and `needs_framing`:

```bash
! BP3_DECIDER=human bp3 map unlock "$SLUG" \
  --quest "$QUEST" \
  --reason "ready to launch"
```
3. **Wave launch (unattended default vs `/induct-human-in-loop`):** by default,
   launch the Wave 1 `launchable` set directly once `bp3 map wave` passes.
   Under `/induct-human-in-loop`, pause here to show `launchable` (plus
   `manual_ready`, `in_flight`, and `needs_framing`) and get the owner's
   nod before launching desks.
4. **Prepare quest desks serially:** before fanning out subagents, prepare
   every `launchable` quest desk **serially** off `map/<slug>` so git
   worktree metadata never races: either 1-shot
   `bp3 q c --file docs/quests/<q>/quest.json --prepare-desk --base map/<slug>`
   for uninitialized quests or
   `bp3 harness desk prepare --quest <q> --base map/<slug>` when already
   initialized. For terminal Q require the exact Book at proven map tip H,
   all contributor merges and the prior wave pass at H. Example:
   `bp3 q c Q --file docs/quests/Q/quest.json --prepare-desk --base map/M`.
   Init alone (omit `--prepare-desk`, keep base) returns `dispatch:false`;
   follow with `bp3 harness desk prepare --quest Q --base map/M`.
   Retry interrupted preparation with identical inputs only. Launch Q
   **only** on the first desk start returning `dispatch:true`. Lost reply
   or already started? Check the existing session; never infer a launch
   from readiness or desk existence. Park conflicts; never reset a desk.
5. **Fan out parallel quest subagents (build + Stage A per-quest Warden):**
   read `bp3 map r <slug>` once before fanning out. When `.map.shared_context`
   is non-null, include `map.shared_context` (`prose`, `diagrams`, `metadata`)
   alongside `map.context` and `map.refs` (if non-empty) in every wave quest
   subagent's brief so parallel quest desks stay aligned on shared contracts
   from one self-contained `map.json`. Spawn one fresh subagent per
   `launchable` quest (terminal only with that grant) in its own desk to run
   `induct-quest` (unattended default; or under `/induct-human-in-loop` rails)
   through all ready nodes, followed immediately by **Stage A per-quest `/warden <q>`**
   recording `feedback.json`. On reviewed maps park code proposals for
   graded nodes (see Correction); never apply ungraded fixes or substitute
   owner judgment for a missing cold grader. On ordinary maps only, use
   the existing Stage A policy (eagerly applying bounded
   `owns`-scoped fixes touching `<= 2` files strictly inside `q.owns` or
   tests — never `overlap_files` or governance paths `context.json`,
   `AGENTS.md`, `CLAUDE.md`, `skills/*` — verified with `execution.gate` and
   recorded as `applied <sha> (wave-auto)` in `feedback.json`, and filing
   cross-repo `bp3` tickets via `bp3 ticket add --to bp3`; parking governance,
   shared-file, and multi-file proposals as `pending-owner` for Stage B). If
   a quest blocks or reaches a `human-actor` node, park that track cleanly
   (leaving `human-actor` in `todo`, never `e block`) while independent wave
   siblings keep moving.
6. **Serial integration onto `map/<slug>` + full gate:** wait reactively
   for all wave subagents to finish. For each quest now `ready_to_promote`,
   merge **serially** inside the `map/<slug>` desk with
   `git merge --no-ff quest/<q>` (**NEVER `rebase`**, so every ledger-bound
   graded commit SHA stays preserved in git history), then record the merge
   in SQLite via
   `bp3 map merged <slug> --quest <q> --commit <merge_sha> --reason "..."`.
   On reviewed maps follow **Check the merge** below instead of the
   ordinary gate; keep owned branches available for corrections.
   On ordinary maps resolve the repo's verification gate from `bp3 config`
   (`repo_config.execution.gate`, sourced from `backpack.json` `execution.gate`,
   falling back to `make check-full` only when unset), run it once on
   `map/<slug>` after all wave merges land, record the wave pass via
   `bp3 map wave-pass <slug> --wave <n> --commit <head_sha> --reason "..."`,
   and release the merged quest desks (`bp3 harness desk release --quest <q>`).
7. **Stage B — ONE unified E2E Wave Warden for the human:** re-read
   `bp3 map r <slug>`, `bp3 map check <slug>`, `bp3 map wave <slug>`,
   `bp3 harness desk list`, and `bp3 release --map <slug> --dry-run` (when
   the map is ready to promote; surfaces `ready_to_release`,
   `worktree_blockers[]`, and `preview_digest`). Deliver one consolidated
   Wave Warden report containing:
   - wave summary: quests now `landed_in_map`, per-quest diligence/demos,
     and Stage A `wave-auto` SHAs (if any);
   - parked tracks: blocked quests, `starved` dependents, `manual_ready`
     quests, and parked `human-actor` nodes with compact `bp3 q approve --show`
     and a paste-safe `BP3_DECIDER=human bp3 q approve` block (`--expect-seq`,
     `--commit`, trailing `\` with zero trailing spaces, `!` only on line 1);
   - `yolo_approvals` across the wave (if any);
   - `<= 3` deduplicated wave-level proposals parked as `pending-owner`
     for owner disposal;
   - exact next steps: dispose any proposals on `map/<slug>` and re-invoke
     `/induct <slug>` (or `/induct-human-in-loop <slug>`) for the next wave, OR
     promote the completed map onto `master` once on explicit owner go — either
     via chat-LGTM acked release (`bp3 release --map <slug> --ack-session <id> --ack-step <n> --preview-digest <digest>`,
     recording `approver: "human"` in `release_acks` and real `executor` in
     `map_events.decider`) after the owner replies LGTM to the `--dry-run`
     preview, or via the owner's manual paste-safe command:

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

## Rules

- Always one wave at a time; never loop across waves in a single run.
- Main checkout (`master`) stays untouched until the entire map is done and
  released on explicit owner go (chat-LGTM acked `bp3 release --map` or
  manual `BP3_DECIDER=human bp3 release --map <slug>`).
- Always merge quest branches into `map/<slug>` serially with
  `git merge --no-ff`; never `rebase` graded commits.
- Never attest (`BP3_DECIDER=human` is never set), never auto-approve
  `human-actor` or `bp3 map unlock`, never promote without explicit owner
  chat-LGTM ack or owner manual run, and never push.
- Format all human-facing `approve`, `unlock`, and manual `release` commands as
  short paste-safe fenced `bash` blocks (trailing `\` with zero trailing
  spaces, `!` strictly on line 1 for Pi).
- State moves only through `bp3 q`, `bp3 map`, `bp3 harness desk`, and `bp3 release`.
