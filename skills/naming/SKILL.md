---
name: naming
description: "Choose concrete, short names in bp3's existing vocabulary for quests, nodes, skills, plans, engines, and CLI verbs."
---

# Naming

Use when a human, Controller, or Worker in bp3 must name or
rename something: a quest slug, node, skill, plan (`goal_type`),
engine, CLI verb, file, or state. Invoked by name (`/naming`,
`$naming`). One output: one recommended name, with the vocabulary
it reuses. A shortlist only when two names genuinely tie.

Use `quest` for framing a quest (it delegates naming here) and
`using-bp3` for operating the CLI.

Scope: active in git repos with `backpack.json` at root (or when explicitly invoked to bootstrap via `bp3 init-repo`); stay dormant in non-bp3 repos.

## The vocabulary (reuse before inventing)

- Planning: quest, node, map, Run. The conducting skill family is
  `induct`: `/induct` conducts a quest or map wave unattended by default,
  `/induct-human-in-loop` layers interactive confirmation pauses on top,
  `/quest` frames a quest, `/map` frames a multi-quest map, `/red-ink`
  reviews one (bare "goal" collides across harnesses).
- Doors: `bp3 q` (quest), `bp3 map` (multi-quest map), `bp3 red-ink`
  (slice FSM), `bp3 pass` (planning passes), `bp3 warden`, `bp3 release`, `bp3 harness desk`,
  `bp3 db`, `bp3 repo`, `bp3 ticket`, `bp3 config`, `bp3 init`,
  `bp3 init-repo`, `bp3 skills`; the canonical node address nests:
  `bp3 q <quest> n <node> e <edge>`. One door per noun; the
  retired `bp3 g`, `bp3 n`, and `bp3 e` doors refuse.
- Node states (where a node rests): todo, handed_off, approved,
  landed, blocked, deleted. Node kinds: code, direct, research,
  explore, human-gate, human-actor. Quest & map lifecycle: proposed,
  active, landed, canceled. Never archived, cancelled, aborted, killed.
- Edges (one transition, executed by exactly one Run):
  handoff, grade, land, approve, iterate, block, resume (standalone
  `verify` is retired). A dep links nodes; a dep is not an edge.
  Stages: author, grade, fix, ready, landed, blocked, canceled.
- Branches & finish words: quest work lives on `quest/<slug>` (maps on
  `map/<slug>`, planning drafts on `draft/<slug>`); node finish is
  `node_fin`, quest finish is `goal_fin`.
- Node names & `tldr`: every node in `quest.json#chapters.nodes[]`
  needs a concrete descriptive name (`<milestone>.<number> - <slug>`,
  ID `node-<milestone>-<number>-<slug>`) and a single-line `tldr`
  (20..160 chars, non-duplicate of `title`). Never use opaque
  placeholders (`sub.1`, `node.1`, `step.1`, `part-1`, `misc`, `todo`) —
  `bp3 q check` rejects them (`chapter.vague_node_name`,
  `chapter.missing_node_tldr`).
- Dimensions: `goal_type` (the plan: default is implemented;
  design, mvp, refactor, frontend, backend are proposed), `engine`
  (who executes: single, master-subagents, panes, workflows).
- Artifacts: `quest.json`, `map.json`, `feedback.json`, `context.json`,
  `backpack.json`, `docs/icebox/*.json`, and `bp3.sqlite` (schema v4:
  `repos`, `quests`, `nodes`, `ledger_events`, `metrics`, `kv_config`,
  `commit_changes_cache`, `tickets`, `maps`, `map_events`,
  `scratchpad_entries`, `quest_sessions`, `desks`, `red_ink_events`).
- Ceremony lanes: micro, standard, high-blast-radius.

## Architectural mental models (reuse before coining)

When designing code or state machines across repos (periodic loops,
supervising systems, stateful lifecycles, typed effect pipelines),
default to established, owner-familiar primitives so designs click
with zero translation overhead:

- Periodic loops & stepping: `looper`, `tick()` — prefer over ad-hoc
  synonyms like `run_poll` or `dedup_step`.
- Supervision & orchestration: `controller`, `control plane`.
- Typed pipelines & effects: reactive streams, monads (railway
  `Result` / `Option` pipelines).
- Canonical state machines: established lifecycles such as
  `Alert: Pending -> Firing -> Resolved` — prefer over ad-hoc states
  like `ActiveBreach`.
- Bounded-context guardrail: apply these primitives only when the
  domain genuinely has matching semantics (reconciliation loop,
  hold-down timer, supervision topology, typed effect pipeline); never
  cargo-cult heavy labels onto a simple stateless helper
  (`craft.simple-made-easy-density`).

## Procedure

1. Name the kind of thing and where it will be read (CLI, file
   path, quest doc, chat). Use kebab-case for slugs and files,
   lowercase words for verbs and stages.
2. Search the vocabularies above and `context.json#chapters.terms` for
   the concept's existing word. If a word exists, use it, even imperfectly.
3. If no word exists, coin the shortest concrete one: a noun for
   things, a verb for moves. Two syllables beat three; a word a
   newcomer guesses correctly beats a clever one.
4. Check the name against its neighbors: it must not collide
   with, abbreviate, or synonym-shadow an existing term.
5. Say the name, the word it reuses or why none fit, and stop.

## Rules

- One concept, one word, one spelling, everywhere: files, CLI,
  docs, and chat. `canceled` in a status and `cancelled` in a
  stage is a bug, not a dialect.
- Concrete over abstract: prefer what the thing does or is
  (ledger, desk, handoff, red-ink) over vague metaphors.
- No new planning words. Task, Milestone, and workflow terms stay
  out; quest, node, and map are the planning vocabulary.
- Renames are explicit edits the human approves, with every
  reference updated in the same change.
- Instructions only: this skill decides words, never state.
