---
name: quest
description: Turn a known intent into a bp3 Quest Book at docs/quests/<date>-<slug>/quest.json with chapters, nodes, acceptance checks, and human touchpoints.
---

# Quest

```text
known intent
    |
    v
 sync -> research (context.json) -> names -> chapters + nodes -> red chair -> bp3 q check
    |                                                                              |
    +-------> docs/quests/<date>-<slug>/quest.json <-------------------------------+
                        |
                 human approves
                        |
                   governs build
```

```python
def quest(intent):
    assert known(intent)                 # fuzzy goal -> ask()
    play_back(intent)                    # iiuc, when two reads exist
    ground = research("context.json", repo, prior_quests)
    names = define_terms(intent)         # spellings synced with context.json#chapters.terms
    nodes = break_down(intent, acceptance="fails today")
    attack(goal, scope, node_order)       # red chair, recorded in chapters.red_chair
    attack(source)                       # the icebox/prompt itself
    for c in concerns if c.severity in (critical, major):
        settle(c) or append_followup_node(c)   # proof owed, not prose
    write_quest_book(names, chapters, nodes)   # docs/quests/<date>-<slug>/quest.json
    assert run("bp3 q check <quest>").ok       # deterministic Chapter pipeline gate
    return quest_book                          # governs after human approval
```

One output: a validated Quest Book (`docs/quests/<date>-<slug>/quest.json`) a build can run against.

Scope: active in git repos with `backpack.json` at root (or when explicitly invoked to bootstrap via `bp3 init-repo --lifecycle alpha|beta|prod`); stay dormant in non-bp3 repos.

## Context

Reading map for this skill: prose carries context, why, and how
we got here. Diagrams, pseudocode, and tables carry what we do.

Work here used to live in the coordinator's head: helpers started
blank, re-learned the job, and the plan evaporated between
sessions. A Quest file moves that intent into the repo, where
every later session reads the same map.

How we get there shapes the procedure below. Sync comes first
because a dictated intent usually has two honest reads, and
speccing the wrong one costs a whole Quest. Research comes
before questions because the repo already holds most answers.
Names come before nodes because names harden into paths, CLI
addresses, and ledger fields. Acceptance must fail today
because a gate that starts green certifies nothing.

## When this fires

| Case | Fire |
|---|---|
| “frame this as a quest”, `/quest` | this skill |
| goal or success test still fuzzy | `ask` first |
| component design, no Quest shape | `design` |
| idea shelved for a future quest | `icebox` |
| advancing existing quest state | `using-bp3` |

## Procedure

| # | Step | Gate before moving on |
|---|---|---|
| 0 | Clean-runway guard: if already in a non-master worktree (`quest/*` or `draft/*`), proceed directly; if on `master`/`main`, run `bp3 harness desk prepare --draft quest-<slug>` before writing any file — never leave uncommitted multi-turn quest drafts on `master` | draft desk active (or non-master worktree); on approval, commit cleanly and run `bp3 harness desk land --draft quest-<slug>` |
| 1 | Sync: play the intent back (iiuc) when it can be read two ways | human confirms the read |
| 2 | Research the ground: `bp3 config` (`lifecycle`, `lifecycle_note`, `repo_config.grade.roles`, and Repo Book `context.json` — `chapters.terms`, `chapters.rules`, `chapters.grading`, `chapters.craft`, `chapters.claims`), home repo state, prior Quests in `docs/quests/`, and any active repo map (`bp3 map r`) | every claim traces to a file read this session; effective lifecycle (`quest > map > repo`, zero implicit defaults) is known |
| 3 | Ask questions whose answers change the shape: home repo, success picture, lane, first node | the rest become assumptions or open questions in the file |
| 3.5 | Craft rules before internals: read `context.json#chapters.craft` right after settling Inputs & Outputs and BEFORE Data -> State -> Functions -> Layout -> Names -> Concepts -> Plan so clean FP/railway shapes, Applicative decoding, and explicit error boundaries are chosen before naming hardens bad abstractions | proposed data, state, function, and module designs conform to `context.json#chapters.craft` (when present) |
| 4 | Names first, under `chapters.shape` / Terms, with `naming` (reconciled against `context.json#chapters.terms`) | every term defined in one line before any node spends it |
| 5 | Draft the Quest Book `docs/quests/<date>-<slug>/quest.json` (`version: 1`, single source of truth: `status: "proposed"`, `date`, `bump: major \| minor \| patch \| none` per `RELEASING.md`, optional `lifecycle: alpha \| beta \| prod`, stage-gated `blast_radius`, and `chapters: { nodes, shape, scope, contract, design, decisions, red_chair }` where `chapters.nodes[]` holds the flat node DAG with kinds, deps, structured `acceptance`, and optional depth-2 `node.chapters: { contract, design, decisions }`; nested `node.chapters.nodes` is forbidden) — strictly JSON-only. Resolve lifecycle via `quest > map > repo` (never invent a default — refuse `E_LIFECYCLE_MISSING` if unresolved): in `alpha` skip `blast_radius` (free renames/hard rewrites); in `beta` require `blast_radius.surfaces` + `backwards_compat`; in `prod` require `+ rollback`. `scripts/check-bump` enforces `bump` and forward-only `blast_radius` in `make lint`; `bp3 release` soft-clamps pre-prod `major -> minor` (`W_PRE_PROD_MAJOR_CLAMPED`) unless explicit `--bump major` is passed. Leave SQLite quest state uninitialized until `/induct` starts (`quest.json` stays status-immutable `proposed` during execution until `bp3 release` stamps `landed` once) | one Quest folder per quest; `quest.json` passes `bp3 q check <quest>` cleanly with zero open questions |
| 6 | Break into nodes with failing-today acceptance (prefer coarser **2–4 node wide DAGs** over artificial 7–9 node linear chains to minimize handoff/grade overhead; mark docs/skills-only nodes `lane: micro`) | a check that cannot fail gets rewritten |
| 6.5 | Diligence gate per node: design settled (no open questions), acceptance fails today, acceptance gates defined up front | an node with open design questions is not ready for `induct`; settle it with `red-ink` first — Node 4 of the MVP quest shipped unsettled design and the landing review caught it late |
| 6.6 | Skill changes ride as their own node | if the Quest's changes touch any skill (bp3 `skills/`, yap skills, installed copies), name a skill-change node with its own acceptance (skill tests, render/install assertions); never edit a skill inline during framing, and never fold a skill change into a code node — skills are how children behave, so they get the same gate as code |
| 6.7 | Human touchpoints are irreducible: each names the one thing only a human can give — an approval (AV, a sign-off), a secret, money, a judgment call | everything a machine can do or observe — running commands, attaching and closing terminals, reading logs, answering what the record already proves — is in the node's scripts, so a live run is one command the human starts and the approval they give; a gate that asks the human to type, click or confirm what a script could check gets rewritten (owner, 2026-11-23: "idk why you're expecting the human to do low value things") |
| 7 | Red-chair passes on every chapter (goal, scope, node order) plus two fixed passes, recorded in `chapters.red_chair` and checked with `bp3 q check <quest>`. The **constraints pass**: does the plan add a language, library or surface outside `context.json#chapters.rules`? Each addition needs a `/teach` pitch and the owner's words before approval. The **common-sense pass**: how would another team build this (`context.json#chapters.claims`), and why do we differ? Re-run a claim's saved search first when it is older than 90 days | strongest attack + what it changed, recorded; both passes recorded, "none" allowed; `bp3 q check <quest>` exits 0 |
| 7.5 | Red-chair the source itself: the icebox entry or the owner's prompt (its assumptions, wrong problem, boring alternative), before approving the draft built on it | every **critical or major** concern ends in exactly one of two places: settled by a recorded change to the design it attacked, or appended as a **follow-up node** (next numbers on the railway, labeled `(follow-up)`) whose acceptance proves the design addressed it. A critical/major concern left as prose in Risks, or with neither settlement nor node, blocks approval |
| 8 | Stage fat nodes as substeps inside their milestone (`mvp.1.1`, `mvp.1.2`, ...) | each substep passes on its own |

Keep node detail inside the Quest file: intent, order, dependencies,
acceptance. Deep runbooks live in linked node records; the Quest
file stays the plan of record.

## Promotion from the icebox

A Quest that starts from a `docs/icebox/` entry promotes it.
Promotion means exactly this, no more. The `icebox.json` copy
rule applies whenever a Quest is written from an entry, not
only at formal promotion:

| Step | Rule |
|---|---|
| Trigger check | the entry's stated promotion trigger has observably fired; the owner names the entry |
| Transcription, not adoption | the entry is research input to step 2, nothing more. This skill's whole procedure still runs: sync, research, names, nodes, red chair. Every assumption the entry made is re-decided here; entry text is never copied in as settled design |
| Link both ways | the Quest file names the entry in its Context; the entry gains one field (below) |
| Context copy & delete | whenever a Quest is framed from an icebox entry (`docs/icebox/<date>-<slug>.json`), copy the entry **verbatim** to `icebox.json` in the Quest folder (a straight-up copy, never transcribed into prose) and **delete the original entry from `docs/icebox/` right away** (owner rule, 2026-11-23): the frozen context travels with the Quest, no duplicate stays in `docs/icebox/`, and git history is the fossil of the day the idea was shelved |
| Marking | record the promoted entry's original path in `quest.json` `chapters.shape` (and `promoted` before deletion); `quest.json` is now the living record |
| Thaw that dies | if the framed Quest is canceled before landing, restore the entry from git history with `promoted:` still set: it records that the thaw happened and where it went |

An entry without a fired trigger is not promotable; a
Quest framed from one anyway says so in its Open questions.

## Names sync with code and data

Names become folder paths, CLI addresses, ledger fields, and the
words later sessions think in.

| Term becomes | Spelling rule |
|---|---|
| CLI verb / flag | exact identifier from the CLI |
| state / variant | exact spelling from the FSM or type |
| ledger field | exact key the binary writes |
| file / branch | exact path or ref the tools derive |
| coined fresh | the Quest's spelling; implementation adopts it |

| Case | Move |
|---|---|
| code or data already has a name | Quest adopts that spelling |
| Quest coins a name | code, schemas, tests, skills take the Quest spelling |
| rename after nodes reference it | treat it as a migration; price it before agreeing |

## Nodes

The Quest file keeps the railway: one TL;DR row per node, with a
relative link to its record.

Node names are grouped by milestone. The display name is
`<milestone>.<number> - <slug>` (for example,
`mvp.1 - supervisor-cli`, `backtest.1 - muse`,
`dogfood.1 - muse-toy-quest`). Because bp3 slugs cannot
contain dots, the folder and bp3 node ID use the dotless
spelling `node-<milestone>-<number>-<slug>`, and the node entry
carries `"node": "<milestone>.<number>"`. Numbering
restarts inside each milestone; never use a bare global
`Node N` for a new quest. Dependencies name display names,
not bare numbers.

Full Output, Acceptance, and optional depth-2 `node.chapters` (`{ contract, design, decisions }`, flat DAG — never nested `node.chapters.nodes`) live inside `quest.json#chapters.nodes[]`
(one Quest Book per quest — no separate per-node markdown or `node.json` files).

Every node record is written in this shape, in this order:

```text
TL;DR -> acceptance gates -> diagram (ascii) -> pseudocode (python)
      -> tables -> prose
prose = context, why, how we got here, edge cases
code  = what we're gonna do
```

| Part | Carries |
|---|---|
| Acceptance gates | up front: one worked trace (happy path at minimum), labeled `observed` or `design trace`, then one goal-shaped block a session can run cold: `objective` (one sentence), `prove by` (fixtures/commands), `done when` (the exact observation) |
| ASCII diagram | the flow at a glance: inputs, outputs, where it can stop |
| Python pseudocode | the mechanism, readable by human and agent in one pass |
| Tables | fields (Intent, Lane, Output, Acceptance, Depends on), cases, gates |
| Prose | context, why this node exists, how we got here, edge cases and what they do |

A node with no acceptance gates (worked trace plus runnable goal block) is unfinished
spec, however good its prose reads. The Quest file itself
follows the same law at its scale: Terms, then Inputs, then
Outputs, then an Acceptance gates section — one worked trace of
the whole quest, honestly labeled, and the checks that prove it —
then the railway. A Quest file with Inputs/Outputs but no
Acceptance gates is unfinished the same way: the reader must see
the machine run before reading its parts. A recorded or
hands-on demo is a different thing: that is `warden`'s job.

| Field | Carries |
|---|---|
| Intent | the bounded contribution |
| Kind | `code` (default) \| `direct` \| `research` \| `explore` \| `human-gate` \| `human-actor` |
| Lane | micro \| standard \| high-blast-radius |
| Output | an artifact someone can inspect |
| Acceptance | a check that fails today, with its expected observation |
| Depends on | prior nodes, exact commits, or none |

Choose the node flavor (`--kind`) to match the work:

| Kind | Lifecycle & contract | When to use |
|---|---|---|
| `code` | `todo -> handed_off -> landed` (cold grade; refuses `E_PROTECTED_FILE` unless `--allow-protected`) | Default for implementation, refactor, and skill nodes |
| `direct` | `todo -> landed` on verified `handoff` (no AI grade; `E_PROTECTED_FILE` still active) | Tiny verified fixes or mechanical chores that do not warrant a cold grader |
| `research` | `todo -> landed` on docs-only `handoff` (`E_DOC_ONLY_NODE` outside `docs/`; may refine downstream `todo` entries in `quest.json`, quest metadata and own/non-`todo` entries locked) | External/codebase research that grounds downstream specs |
| `explore` | `todo` -> `e iterate --note` (capped by `--max-iterations` -> `E_EXPLORE_BOUND`) -> `handoff --outcome hit\|missed\|inconclusive` (docs-only under `docs/quests/<q>/explores/<node>/`, may refine downstream `todo` specs) | Bounded hands-on prototypes or benchmarks aimed at `--target` |
| `human-gate` | `todo -> landed` on `e approve --reason` (no commit; `BP3_DECIDER=human`, or `BP3_DECIDER=human-approved-llm-yolo` under `induct-yolo`) | Explicit decision checkpoints; convention: place a `human-gate` after `research` or `explore` nodes that refine downstream specs |
| `human-actor` | `todo -> landed` on `e approve --reason` strictly under `BP3_DECIDER=human` (no commit; refuses `human-approved-llm-yolo` with `E_HUMAN_REQUIRED`; Warden counts as `planned_gates`, `0` `human_steer`) | Irreducible physical, AV, hardware, secret, or money actions that no unattended agent may approve |

### Declarative `quest.json` (Quest Book, schema `version: 1`, default for new quests)

**Default for new quests:** encode the full Quest Book (metadata: `version`, `quest`, `status`, `date`, `title`, `tldr`, `bump`, optional `lifecycle: "alpha" | "beta" | "prod"`, stage-gated `blast_radius: {surfaces, backwards_compat, rollback}`; and unified `chapters: { nodes, shape, scope, contract, design, decisions, red_chair }` with mandatory `chapters.nodes[]` carrying `kind`, `depends_on`, `target`, `max_iterations`, structured `acceptance: {objective, prove_by, done_when, trace}`, and optional depth-2 `node.chapters: {contract, design, decisions}` — flat DAG, nested `node.chapters.nodes` is forbidden) in `docs/quests/<quest>/quest.json` during `/quest`, validate it with `bp3 q check <quest>`, and leave SQLite quest state uninitialized until `/induct` runs:

```sh
bp3 q check <quest> [--chapter <id>] [--format json|table]
bp3 q c [<quest>] --file docs/quests/<quest>/quest.json
```

`bp3 q check` runs the shared Chapter pipeline over `quest.json#chapters.<id>` and Repo Book `context.json` (`chapters.terms`, `chapters.rules`, `chapters.grading`, `chapters.craft`, `chapters.claims`), checking lifecycle-required chapter slots, cited `>90d` claim staleness, avoided aliases, skill-node isolation (step 6.6), and unresolved critical/major `chapters.red_chair` findings. `bp3 q c --file` validates the entire spec up front (`E_INVALID_SPEC` / `E_LIFECYCLE_MISSING`, zero partial rows on error) — resolving effective lifecycle by `quest > map > repo` with zero silent defaults (skipping `blast_radius` in `alpha`, requiring `surfaces` + `backwards_compat` in `beta`, and `+ rollback` in `prod`) — and creates the quest and every node atomically in `bp3.sqlite` while leaving `quest.json` untouched (`status: "proposed"`). When `quest.json` is committed, `Brief.render` renders cold-grader acceptance, `Lifecycle:`, `Blast radius:` (for `beta`/`prod`), `node.chapters.{contract, design, decisions}`, `chapters.decisions[]`, and `context.json#chapters.grading` (or `chapters.craft`) directly from the bound commit, and `handoff` protects `quest.json` under `E_PROTECTED_FILE` (`Research`/`Explore` may edit only non-self `todo` node entries inside `chapters.nodes[]`; any DAG structural change requires `bp3 q <q> c <node>`). Live execution history (`revisions[]`, `grades[]`) lives solely in append-only `ledger_events` in `bp3.sqlite` and is projected read-only by `bp3 q <quest> n <node> r`. Keep the living run log in `log.json` and post-quest review in `feedback.json`.

## File shape (`docs/quests/<date>-<slug>/quest.json`, schema `version: 1`)

```json
{
  "version": 1,
  "quest": "YYYY-MM-DD-<slug>",
  "status": "proposed",
  "date": "YYYY-MM-DD",
  "title": "<Quest name>",
  "tldr": "<what will be true when this Quest lands; the one decision made>",
  "bump": "minor",
  "lifecycle": "alpha",
  "blast_radius": {
    "surfaces": ["<skip in alpha; required in beta/prod>"],
    "backwards_compat": "<required in beta/prod>",
    "rollback": "<required in prod>"
  },
  "chapters": {
    "shape": { "problem": "...", "goal": "...", "success_picture": ["..."], "terms": {} },
    "scope": { "in": ["..."], "out": ["..."] },
    "contract": { "inputs": ["..."], "outputs": ["..."], "error_codes": ["..."] },
    "design": {
      "summary": "...",
      "data_models": ["..."],
      "state_machine": ["..."],
      "functions": ["..."],
      "pseudocode": ["..."],
      "diagrams": [{ "title": "...", "format": "ascii", "lines": ["..."] }],
      "alternatives_considered": [{ "option": "...", "why_rejected": "..." }],
      "failure_modes": [{ "scenario": "...", "mitigation": "..." }]
    },
    "decisions": [{ "topic": "...", "before": "...", "after": "...", "owner_words": "...", "date": "YYYY-MM-DD" }],
    "red_chair": { "findings": [], "open_questions": [], "context_citations": [] },
    "nodes": [
      {
        "id": "node-<milestone>-<number>-<slug>",
        "node": "<milestone>.<number>",
        "title": "<slug>",
        "kind": "code",
        "lane": "standard",
        "depends_on": [],
        "intent": "<bounded contribution>",
        "output": "<inspectable paths>",
        "chapters": {
          "contract": { "inputs": ["..."], "outputs": ["..."], "error_codes": [] },
          "design": { "summary": "...", "pseudocode": ["..."] },
          "decisions": []
        },
        "acceptance": { "objective": "...", "prove_by": ["..."], "done_when": "...", "trace": ["..."] }
      }
    ]
  }
}
```

Required top-level fields: `version: 1`, `quest`, `status: proposed | active | landed | canceled`, `date`, `title`, `tldr`, `bump: major | minor | patch | none` (plus optional `lifecycle: alpha | beta | prod`).

Keep the living run record in a companion `log.json` beside
`quest.json` (same quest folder): `log.json` holds the
node status/cycles table, build notes, measured scorecard, new
findings, follow-ups, and lessons learned while `quest.json` stays
the status-immutable plan of record (`proposed` until `bp3 release`
stamps `landed` once).

## Lifecycle

| Status | Where it lives | Meaning | Landing evidence |
|---|---|---|---|
| `proposed` | `quest.json` | framed, unstarted (stays `proposed` in git during `/induct`) | the file itself |
| `active` | `bp3.sqlite` (`quests.status`) | building (`bp3 q c`) | nodes moving under `using-bp3` |
| `landed` | `bp3.sqlite` + `quest.json` | success picture met | `bp3 release` stamps `quest.json` `landed` + exact commit/tag |
| `canceled` | `bp3.sqlite` (`bp3 q d`) | stopped, terminal (without dirtying git) | `bp3 q d <q> --reason "..."` |

Files stay in `docs/quests/` for life — node records point at them.

At `landed`, run `warden` to record `feedback.json` and the Landing IIUC
(decision record, the demo run, verification, open items)
under Success picture.

| Boundary | Rule |
|---|---|
| Quest status vs node status | nodes keep `proposed \| active \| complete`; `auto_landed` stays node-level |
| file sync | update at Quest gates; runtime truth lives in bp3 once implementation exists |

## Traps

| Case | Move |
|---|---|
| acceptance reads like a hope | rewrite until it can fail today |
| red-chair concern parked as a Risks paragraph | Risks is not a parking lot: a critical/major concern is settled in the design or appended as a follow-up node (step 7.5); prose is neither |
| file claims a result never observed | mark it proposed / unmet |
| new planning vocabulary creeps in | Quest, node, Run carry the load; send the rest back |
| accepted Quest needs a goal change mid-build | explicit edit, human-approved |
| a live or e2e check asks the human to type a word, open or close a window, or answer y/N | script it (a pty for a terminal, the log for what happened); the human starts one command and gives only the approval a human must give (step 6.7) |
| framing session "just quickly fixes" a skill | stop; it becomes a skill-change node (step 6.6). The only direct-now path is the owner explicitly invoking `/add-yap-skill` or `/add-bp3-skill` — that invocation *is* the order; without it, no inline skill edits |
