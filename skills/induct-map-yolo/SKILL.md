---
name: induct-map-yolo
description: "Run one wave of a bp3 quest map unattended — induct-map under no-human rails with Stage A owns-scoped bounded Warden auto-apply and Stage B unified E2E Wave Warden."
---

# Induct Map, no human

Use when routed from `/induct-yolo <map>` or invoked directly (`/induct-map-yolo [<slug>] [budget]`) to execute **one wave at a time** unattended onto `map/<slug>`. For interactive wave execution with a human present, use `induct-map`.

Scope: active in git repos with `backpack.json` at root; stay dormant in non-bp3 repos.

Follow the `induct-map` skill (`skills/induct-map/SKILL.md`) procedure and rules as written there (always one wave at a time onto `map/<slug>`, hard-gated on `bp3 map wave`, serial `bp3 harness desk prepare --quest <q> --base map/<slug>`, serial `git merge --no-ff` + the repo's `grade.gate`, and Stage B unified E2E Wave Warden). This file carries no numbered procedure of its own; it adds only the no-human rails:

## No-human rails

- **Skip Step 3 confirmation:** launch the Wave 1 `launchable` set directly once `bp3 map wave` passes; each wave subagent runs `induct-quest-yolo`.
- **Never attest as human:** `BP3_DECIDER=human` is never set. Never auto-approve `human-actor` nodes (always park in `todo`, never `e block`, so Warden counts them under `planned_gates` with `0` `human_steer`). Never promote (`bp3 release --map`), never touch `master`, never push.
- **Park blocked or `human-actor` tracks while siblings move:** if one quest blocks or hits `human-actor`, park its track, merge finished siblings into `map/<slug>`, and report the parked quest + `starved` dependents in Stage B.
- **Stage A bounded Warden auto-apply:** per-quest `/warden <q>` may auto-apply ONLY small deterministic fixes touching `<= 2` files strictly inside `q.owns` or tests, NEVER touching `overlap_files` or governance paths (`context.json`, `CONSTRAINTS.md`, `GRADING.md`, `AGENTS.md`, `CLAUDE.md`, `skills/*`), verified with the repo's `grade.gate` (from `bp3 config` / `backpack.json` `grade.gate`, falling back to `make check-full` only when unset), and recorded as `applied <sha> (wave-auto)` in `feedback.json` (legacy `FEEDBACK.md`); also file cross-repo `bp3` tickets via `bp3 ticket add --to bp3`. Park all governance, shared-file, and multi-file proposals as `pending-owner` for Stage B.
- **Stage B unified E2E Wave Warden:** always close the wave with one consolidated report (`<= 3` deduplicated `pending-owner` proposals, `yolo_approvals`, parked `human-actor` / blocked tracks, Stage A `wave-auto` SHAs, and `bp3 release --map <slug> [--partial]` dry-run preview).
