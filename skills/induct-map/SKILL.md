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

1. **Ensure map desk & hard-gate the wave:** run
   `bp3 harness desk prepare --map <slug>` (auto-starts `<slug>` in
   `bp3.sqlite` `maps` without modifying `map.json`; or run
   `bp3 map start <slug>` explicitly). Then run `bp3 map wave <slug>`.
   This is a hard gate: if `ok == false` (for example `E_OWNS_OVERLAP`,
   `E_CYCLE`, or `E_UNKNOWN_DEP`), stop and report the exact diagnostics.
2. **Empty launchable check:** if `launchable` is empty, skip straight to
   Step 7 (Stage B E2E Wave Warden) reporting `landed_in_map`,
   `waiting_promotion`, `manual_ready` (unlockable by owner via a paste-safe
   `bp3 map unlock <slug>` block), and `needs_framing`:

```bash
! BP3_DECIDER=human bp3 map unlock "$SLUG" \
  --quest "$QUEST" \
  --reason "ready to launch"
```
3. **Wave health check (unattended default vs `/induct-human-in-loop`):**
   From the map desk run `bp3 q check <q> --probe --format json` for
   **every** trusted book in `launchable` before preparing the first quest
   desk or dispatching any worker. Check the exact book to be executed
   (for recovery use the quest branch copy via `--file <path>`).
   Require exit 0 and `ok:true` for the entire set. Otherwise stop the
   whole wave, report the failing quest, diagnostic and remediation; never
   auto-install, execute remediation text or block a node. After repair
   rerun wave selection and health checks. Recheck if the books change.
   Under `/induct-human-in-loop`, pause here to show `launchable` (plus
   `manual_ready`, `in_flight`, and `needs_framing`) and get the owner's
   nod before launching desks.
4. **Prepare quest desks serially:** before fanning out subagents, prepare
   every `launchable` quest desk **serially** off `map/<slug>` so git
   worktree metadata never races: either 1-shot
   `bp3 q c --file docs/quests/<q>/quest.json --prepare-desk --base map/<slug>`
   for uninitialized quests or
   `bp3 harness desk prepare --quest <q> --base map/<slug>` when already
   initialized.
5. **Fan out parallel quest subagents (build + Stage A per-quest Warden):**
   read `bp3 map r <slug>` once before fanning out. When `.map.shared_context`
   is non-null, include `map.shared_context` (`prose`, `diagrams`, `metadata`)
   alongside `map.context` and `map.refs` (if non-empty) in every wave quest
   subagent's brief so parallel quest desks stay aligned on shared contracts
   from one self-contained `map.json`. Spawn one fresh subagent per
   `launchable` quest in its own desk to run
   `induct-quest` (unattended default; or under `/induct-human-in-loop` rails)
   through all ready nodes, followed immediately by **Stage A per-quest `/warden <q>`**
   (recording `feedback.json`, eagerly applying bounded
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
   Resolve the repo's verification gate from `bp3 config`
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
     `--commit`, trailing `\` with zero trailing spaces, `!` only on line 1; if
     the owner later gives explicit LGTM in-session asking you to record it, cast
     `BP3_DECIDER=human-lgtm-from-llm-session bp3 q approve`, never autonomous);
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

## Rules

- Always one wave at a time; never loop across waves in a single run.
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
