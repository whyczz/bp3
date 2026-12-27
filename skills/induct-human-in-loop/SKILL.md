---
name: induct-human-in-loop
description: "Layer interactive human-in-the-loop confirmation pauses on top of /induct, /induct-quest, and /induct-map without duplicating their procedures."
---

# Induct, human in the loop (overlay)

Use when invoked as `/induct-human-in-loop [target]` to run a single quest or a map interactively with human confirmation pauses. By default, `/induct`, `/induct-quest`, and `/induct-map` run unattended under no-human rails; this overlay layers interactive pauses on top of them without duplicating their numbered procedures.

Scope: active in git repos with `backpack.json` at root (or when explicitly invoked to bootstrap via `bp3 init-repo`); stay dormant in non-bp3 repos.

## Routing

Dispatch `/induct-human-in-loop [target]` identically to `induct` (`skills/induct/SKILL.md`):

- `docs/maps/<target>/map.json` exists (or `<target>` omitted and `bp3 map r` resolves the sole `"active"` map) -> follow `induct-map` (`skills/induct-map/SKILL.md`) under the interactive rails below.
- `docs/quests/<target>/` exists or `bp3 q r <target>` succeeds -> follow `induct-quest` (`skills/induct-quest/SKILL.md`) under the interactive rails below.
- Matches both, matches neither, or `<target>` omitted with 0 or >1 active maps -> stop and ask the owner which quest or map to run (`bp3 map list`, `bp3 q r`).

## Interactive rails (overrides on top of default `/induct`)

- **`human-gate` nodes:** stop and present the decision to the owner with compact `bp3 q approve --show` and a paste-safe fenced `bash` block (`--expect-seq` + `--commit`, or explicit `bp3 q <quest> approve <node> --reason "..."` when >1 approvals are pending) instead of casting `BP3_DECIDER=human-approved-llm-yolo`. If the owner gives explicit LGTM in-session asking you to record it, cast `BP3_DECIDER=human-lgtm-from-llm-session bp3 q approve` (never autonomous; never spoof `BP3_DECIDER=human`).
- **`human-actor` nodes:** stop and present the irreducible physical, hardware, AV, secret, or money action to the owner with compact `bp3 q approve --show` and a paste-safe fenced `bash` block (leave in `todo`, never cast `e block`, so Warden counts it under `planned_gates` with `0` `human_steer`). Once the owner confirms completion and gives explicit LGTM in-session asking you to record the approval, cast `BP3_DECIDER=human-lgtm-from-llm-session bp3 q approve` with `--expect-seq` and `--commit`:

```bash
bp3 q approve --show
```

```bash
! BP3_DECIDER=human bp3 q approve \
  --expect-seq "$SEQ" \
  --commit "$SHA" \
  --reason "owner approved"
```
- **Blocked, cycle-cap, constraints-class `needs_fix`, or scope changes:** stop immediately and report the owed decision or `/teach` pitch to the owner instead of parking and continuing.
- **Missing cold reviewer:** park at `handed_off` or `review_pending` and report the missing role and evidence. Never substitute the owner or coordinator, cast a proxy verdict or redispatch an ambiguous grant.
- **Map wave confirmation (`induct-map`):** pause before preparing or resuming each wave to show `launchable` (plus `manual_ready`, `in_flight`, and `needs_framing`) and wait for the owner's nod.
- **Integration merge conflicts (`induct-map` / `induct-quest`):** pause when Git reports a merge conflict instead of resolving and continuing unattended; present the merge base, both diffs, affected contracts, and proposed resolution for the owner's nod before committing or advancing.
- **Follow-up and Warden proposal disposal:** present concrete follow-ups and Warden proposals to the owner for explicit disposal instead of auto-applying `wave-auto` or eager follow-up commits.

## Optional walkthrough (reviewed maps)

Follow `induct-map` → Reviewed maps, including recovery and corrections.
After the final independent static review ships, offer the exact read-only
T..S packet (or complete raw combined diff if unavailable); link evidence
separately. There is no learning confirmation, grade or reading deadline.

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

A hold overrides the other rows until explicit resume at a safe boundary;
never interrupt a running check or give release instructions while held.
Resume is coordinator-only, not a node edge or release consent. No reader
state or inferred chat triggers. Keep wave and planned confirmations
separate. For release require the distinct owner action below against the
current dry-run; Stage B reports, it never regrades.

## Rules

- Every rule of `induct-quest` and `induct-map` still holds: one quest per worker, one confirmation per wave, clean commits only, never attest (`BP3_DECIDER` stays unset), never `resume` or `delete`, never promote without explicit owner chat-LGTM ack (`--ack-session`, `--ack-step`, `--preview-digest`) or manual `BP3_DECIDER=human bp3 release`, and never push.
- Format human-facing `approve`, `resume`, and manual `release` commands as short paste-safe fenced `bash` blocks (trailing `\` with zero trailing spaces, `!` strictly on line 1 for Pi).
- State moves only through `bp3 q`, `bp3 map`, `bp3 harness desk`, and `bp3 release`.
