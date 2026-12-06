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

Use `quest` for framing a quest (it delegates naming here),
`using-bp3` for operating the CLI, and general judgment for
ordinary code identifiers with no bp3 meaning.

Scope: active in git repos with `backpack.json` at root (or when explicitly invoked to bootstrap via `bp3 init-repo`); stay dormant in non-bp3 repos.

## The vocabulary (reuse before inventing)

- Planning: quest, node, Run. The conducting skill family is
  `induct`: `/induct` conducts a quest, `/quest` frames one,
  `/induct-yolo` runs unattended (G stands for goal and quest;
  bare "goal" collides across harnesses).
- Doors: `bp3 q` (quest), `bp3 warden`, `bp3 release`, `bp3 harness desk`,
  `bp3 db`, `bp3 repo`, `bp3 ticket`; the canonical node address nests:
  `bp3 q <quest> n <node> e <edge>`. One door per noun; the
  retired `bp3 g`, `bp3 n`, and `bp3 e` doors refuse.
- Node states (where a node rests): todo, handed_off, approved,
  landed, blocked, deleted. Node kinds: code, direct, research,
  explore, human-gate. Quest lifecycle: proposed, active,
  landed, canceled. Never archived, cancelled, aborted, killed.
- Edges (one transition, executed by exactly one Run):
  handoff, grade, land, approve, iterate, block, resume (standalone
  `verify` is retired). A dep links
  nodes; a dep is not an edge. Stages: author, grade, fix,
  ready, landed, blocked, canceled.
- Goal and quest: the container of work is a **goal** (`docs/quests/<goal>/quest.json`, `goal/<slug>` branch, finish word `goal_fin`); its DAG of nodes is the **quest** (`bp3 q` unchanged). Quest id/slug unchanged by the goal rename.
- Dimensions: `goal_type` (the plan: default is implemented;
  design, mvp, refactor, frontend, backend are proposed), `engine` (who executes: single,
  master-subagents, panes, workflows).
- Artifacts: quest.json, feedback.json, bp3.sqlite
  (`quests`, `nodes`, `ledger_events`, `metrics`, `maps`, `map_events`,
  `scratchpad_entries`, `quest_sessions`, `desks`), tape.log, notes.md,
  runs/. Historical pre-cutover storage keeps its frozen spellings
  (landed `refs/heads/bp3/` archive refs, `quest_type` legacy key).
- Ceremony lanes: micro, standard, high-blast-radius.

## Procedure

1. Name the kind of thing and where it will be read (CLI, file
   path, quest doc, chat). The same concept may need the kind's
   local spelling: kebab-case for slugs and files, lowercase
   words for verbs and stages.
2. Search the vocabulary above and the repo for the concept's
   existing word. If a word exists, use it, even imperfectly.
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
  (tape, ledger, handoff) over machinery metaphors (flavor,
  harness adapter, pipeline stage) unless the metaphor is
  already the vocabulary.
- No new planning words. Task, Milestone, and workflow
  terms stay out; quest and node are the planning vocabulary.
  The retired pre-rename spellings for quest and node live
  only in frozen history and the fold's compat mapping.
- Renames are explicit edits the human approves, with every
  reference updated in the same change. A rename that leaves a
  synonym behind in docs has not happened.
- Instructions only: this skill decides words, never state.
