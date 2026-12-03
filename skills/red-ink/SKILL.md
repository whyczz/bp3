---
name: red-ink
description: "Present an existing design back to its owner slice by slice, interviewing within each slice (like /ask and AskUserQuestion) until 100% confident in that section's scope before moving on: copy the design first (original untouched), open with a greentext TL;DR + PRFAQ-style 10k-ft Shape demo, walk output, inputs, internals (data, state, functions, layout, names, concepts), and close with Plan (nodes — with optional zoom-in on any node); loop Observe -> Orient -> Decide (non-obvious questions with options + recommendation) -> Act -> IIUC per slice, emit a before -> after TL;DR when each slice settles and wait for explicit owner LGTM before opening the next slice, and end with a closing red chair and full Exit pack. Use for Socratic design review of an existing artifact. Not for one-shot adversarial review (red-chair), authoring a new design (design), or interviewing a blank request with no design yet (ask, grill)."
---

# Red ink

```text
existing artifact
    |
    +-- copy --> working copy        (original stays untouched)
                     |
    walk:  shape (10k-ft) -> output -> inputs -> [read context.json#chapters.craft] -> data -> state -> fn -> layout -> names -> concepts -> plan (nodes)
                     |
    per slice: Observe -> [Orient -> Decide -> Act -> IIUC]*  (loop until 100% confident in slice)
                     |
                     +--> Slice TL;DR (before -> after) --> explicit owner LGTM ("lgtm"/"okay"/"next") --> next slice
                     |
    owner: "happy / settle"
                     v
    decision record + proposed nodes
```

```python
def red_ink(artifact, expert=None):
    copy = duplicate(artifact)             # quest.red-ink.json (or *.red-ink.md); original never edited
    preflight = run("bp3 q check <quest>") # Layer 1 ammunition for Observe; NEVER skips any chapter
    icebox_hits = search_icebox(artifact)  # docs/icebox/*.json (legacy .md compat): where we want to get to
    for slice in [shape, output, inputs, data, state, fn, layout, names, concepts, plan]:
        if slice == data:
            load_craft_rules("context.json#chapters.craft")  # right after Inputs & Outputs, before Internals -> Plan
        teach(slice, preflight)            # Observe: ALWAYS sanity-check & red-chair EVERY chapter no matter what
        while not (confident_100pct(slice) and owner.model_clear(slice)):
            orient(slice)                  # remaining tensions, edge cases, blind spots
            decisions = ask(owner)         # 0 Qs if airtight; 1..N rounds if ambiguous or owner probes
            apply_edits(copy, decisions)   # Act
            playback()                     # IIUC: settled / changed / open
            if owner.advances_slice:
                break
        slice_tldr_before_after(slice)     # before -> after TL;DR once slice is settled
        if not owner.explicitly_advanced_in_turn:
            wait_for_owner_lgtm()          # require explicit "lgtm"/"okay"/"next" before next slice
        if owner.happy:
            break
    chair = red_chair(copy)                # closing pass on the settled design
    nodes = nodes + [concern_node(c) for c in chair
                          if c.severity in (critical, major)]
    return exit_pack(decisions, open_questions, nodes, chair)
```

Scope: active in git repos with `backpack.json` at root (or when explicitly invoked to bootstrap via `bp3 init-repo --lifecycle alpha|beta|prod`); stay dormant in non-bp3 repos.

## Context

Reading map for this skill: prose carries context, why, and how
we got here. Diagrams, pseudocode, and tables carry what we do.

Designs die in review when the owner gets the whole blob at
once: the read turns into a rubber stamp, and the objections
surface mid-build, priced as migrations. One-question-per-slice
review fails the other way: airtight sections waste a round on
manufactured questions, while tricky sections move on too early
and leave a broken mental model to be discovered mid-`induct`
(or post-mortem in `warden`) instead of at human-in-the-loop
time. Red ink slows the review to one slice at a time and runs
a **0-to-N round** interview within each slice — like `/ask`
with interactive multi-choice prompts — until both agent and
owner are 100% confident in that slice's scope and mental model,
so each decision lands while changing it still costs a sentence.

How we get there shapes the walk below. Shape and Output go
first because a design that bets on the wrong mechanism or
emits the wrong thing earns no points for elegant internals.
Asking 0 questions on airtight slices and as many rounds as
needed on murky ones (including answering the owner's own
questions when something feels off) catches broken mental models
before code is written. Emitting a `before -> after` TL;DR as
each slice settles locks in what actually moved before context
shifts to the next section. The original stays untouched because
a review that rewrites its own evidence can never be re-run. The
IIUC closes each round because the owner's cheapest correction
arrives right after the read, not three slices later.

## Icebox awareness

Deferred direction is context, and it already lives somewhere:
before round one, search the icebox (`docs/icebox/*.json`, with legacy `.md` read-only compatible) for entries naming this artifact, its quest or
node, or its concepts. Present hits in round one's Observe as
"where we want to get to" — frozen sketches with promotion
triggers, read for direction, never treated as settled design.
When a round defers something, the deferral lands as an
icebox entry (`docs/icebox/<date>-<slug>.json` written with `/icebox` discipline, linked from
the working copy), not as a prose line that evaporates at
settle. The exit pack names every entry consulted and every
entry frozen.

## When this fires

| Case | Fire |
|---|---|
| `/red-ink`, “walk me through this design” | this skill |
| one-shot adversarial pass, no loop | `red-chair` |
| written four-pass review the owner reads alone | `red-chair-design` |
| no design exists yet | `design` |
| the request itself is unclear | `ask` / `grill` |

## The walk

Before drilling into schemas or flags, ground Round 1 Observe in:
1. `bp3 config` (`lifecycle`, `lifecycle_note`, `repo_config.grade.roles`, and Repo Book `context.json` — `chapters.terms`, `chapters.rules`, `chapters.grading`, `chapters.craft`, `chapters.claims`; legacy `docs/concepts.json` read-only compatible), resolving the artifact's effective lifecycle (`quest > map > repo`, zero implicit defaults).
2. `bp3 q check <quest>` (for quest artifacts): runs the deterministic Chapter pipeline (`chapters: { shape, scope, contract, design, decisions, red_chair }` + `nodes[]`) to seed Layer 1 findings (missing lifecycle chapter slots, cited `>90d` stale claims, avoided aliases, open `red_chair` findings, `open_questions`, skill-node isolation) into Observe as pre-flight ammunition.
   - **Mandatory per-chapter invariant (owner rule):** NEVER skip a chapter even when `bp3 q check <quest>` exits `0` with zero findings. Always sanity-check and red-chair EVERY chapter no matter what so the owner genuinely inspects and understands every section before implementation.
3. **Design-first craft gate (`context.json#chapters.craft`):** right after `Output` and `Inputs` settle and BEFORE walking `Internals: data -> state -> functions -> layout -> names -> concepts -> Plan (nodes)`, read `context.json#chapters.craft` (when present) and hold every internals slice against those repo craft rules so clean FP/railway shapes are chosen before naming hardens bad abstractions.

Match the review's posture to the effective lifecycle from sentence one:
- **`alpha`**: cheapest code — encourage clean renames, hard rewrites, and zero backwards-compat ceremony (`blast_radius` skipped; breaking changes ride `minor` under `W_PRE_PROD_MAJOR_CLAMPED`).
- **`beta`**: dogfooding / trailing versions — weigh `blast_radius` (`surfaces` + `backwards_compat`); rewrites are fine without hard backwards compat, and breaking changes clamp to `minor` unless explicit `--bump major`.
- **`prod`**: live stability — drill into `blast_radius` (`surfaces`, `backwards_compat`, migrations, and `rollback`); breaking changes cut `major`.

Start with the **10,000-foot Shape gate** (`Shape` is slice 1, before `Output`):
1. **Context & Why (greentext TL;DR opener):** why this exists,
   what pain it kills, effective lifecycle posture, and how it fits the rest of the system.
2. **PRFAQ-style Demo (already built):** present the feature as if
   it already shipped — 2–4 concrete day-to-day use cases showing
   what you type, what you see, and what action happens at the end
   (honestly labeled `design trace`).
3. **Architecture & mechanism bet:** state plainly *how* it works
   at 10,000 ft (e.g. deterministic rules middleware vs LLM-as-a-judge
   vs hybrid, and what concrete artifact/action it produces) so the
   owner settles the big bet before debating JSON keys or flags.
4. **Opening attack** (see Red chair at the ends) — one strongest
   attack, named in round one's Observe. `Output` comes right after
   `Shape` is settled, unless the attack reorders the walk.

| Slice | Question it answers |
|---|---|
| Shape (10k-ft) | context & why, PRFAQ demo, core mechanism (rules vs LLM vs hybrid), and what end action/artifact it produces |
| Output | what it emits: calls, verdict shapes, error codes, exits |
| Inputs | what it takes in: args, flags, env, config, files |
| Internals: data | shapes and schemas |
| Internals: state | lifecycle, stored vs derived |
| Internals: functions | edges, who does what |
| Internals: layout | repo file/directory layout (authored configs, libraries, CLIs, runtime data paths — `before -> after` directory tree) |
| Internals: names | every variable and term, one line each |
| Internals: concepts | the coined vocabulary a newcomer must learn (reconciled against `context.json#chapters.terms`, or legacy `docs/concepts.json` when present) |
| Plan (nodes) | how to get there: node breakdown, dependency railway, per-node acceptance & test split (with optional zoom-in on any node the owner wants to inspect before settling) |

Domain experts supply slice definitions where one exists
(see Expert index).

## Round shape (0-to-N rounds per slice until 100% confident)

Each slice is its own interview scope. Take **0 rounds** when a
slice is already airtight, or **many rounds** when ambiguity or
a fuzzy mental model needs unpacking — stay in the slice running
`Orient -> Decide -> Act -> IIUC` until both you and the owner
are **100% confident** in that slice's scope, then emit a
**Slice TL;DR (`before -> after`)** before advancing.

| Phase | Carries |
|---|---|
| Observe | research the artifact and codebase first (never ask what files already answer); present the lay of the land, TL;DR first, cited from the artifact |
| Orient | the 2-4 remaining things that matter in this slice: tensions, tradeoffs, edge cases, blind spots — or *"0 gaps found"* if airtight |
| Decide | non-obvious, in-depth question(s) scoped to this slice, each with concrete options + a recommended answer and one-line why. Ask **0 questions** when the slice is already 100% clear (just give the owner the floor to ask their own questions or wave it through); ask **1 question** when the answer branches what comes next; batch up to 3–4 independent questions in the same slice when using the harness's interactive question tool (`AskUserQuestion` / `ask_question`, or numbered options in plain chat). The owner calls it — and can always ask questions back to test their own mental model |
| Act | apply the round's settled decision(s) to the working copy; “no edit” when the call was keep-as-is |
| IIUC | playback: settled, changed, still open — and what ambiguity (if any) still blocks 100% confidence in this slice |
| Slice TL;DR | emitted once the slice settles: compact `before -> after` summary of every change made in this slice (or `unchanged — confirmed as written`), plus any deferrals |

```text
Observe (once per slice; refresh if edits shift the ground)
  |
  +-- 0 gaps & owner has no Qs --------+
  |                                    |
  v                                    |
Orient -> Decide -> Act -> IIUC        |
  ^                         |          |
  +-- <100% confident or ---+          |
      owner probes / corrects          |
                            |          |
                            v          v
                Slice TL;DR (before -> after) -> [wait: owner LGTM] -> next slice
```

### 100% confidence gate (per slice)

Stop interviewing a slice only when **both sides** have a clear,
shared mental model:
- You could predict the owner's answer to any remaining question
  in this slice with ~100% confidence — no unasked tradeoff,
  edge case, failure mode, or boundary would change what gets
  built.
- The owner has no remaining “wait, how does X actually work?”
  questions — any mental-model mismatch is caught here at
  human-in-the-loop time, not mid-`induct` or post-mortem in
  `warden`.
- Every question raised in the slice is either settled (edited
  into the working copy) or explicitly deferred (with an owner
  or icebox path).
- **Zero questions is valid (no quota):** never manufacture a
  question on an already-airtight slice. State *"0 questions on
  this slice"*, invite any owner questions, and if none, emit
  the `before -> after` TL;DR (`unchanged`) and move on.
- **Many rounds are valid (no cap):** if a slice surfaces a
  broken mental model or cascading tradeoffs, keep interviewing
  and answering the owner's questions until it is completely
  solid.
- **Explicit owner LGTM before advancing:** after applying the
  owner's answers (`Act + IIUC + Slice TL;DR`), pause and require
  explicit owner confirmation (`lgtm` / `okay` / `next`) before
  opening the next slice — never auto-advance straight into the
  following slice on the same turn where a Decide answer was just
  applied, unless the owner explicitly wrote `next` / `move on`
  in that message.
- **Owner override:** the owner can always say “settled / next”
  to advance early, or “dig deeper” / ask their own questions
  to keep probing.

### Slice-settled TL;DR (`before -> after`)

Before opening the next slice, always close the settled slice
with a crisp delta so the owner sees what actually moved:

```text
### Slice settled: <Slice> — TL;DR (before -> after)
- <topic>: <before> -> <after>
- <topic>: <before> -> <after>
- Deferred: <item> (owner / docs/icebox/...)   # omit if none
```

(If nothing changed: `- Unchanged — confirmed as written.`)

## Cases

| Situation | Move |
|---|---|
| slice already airtight (0 gaps found) | present `Observe`, say *"0 questions"*, give the owner the floor to ask anything; if waved through, emit `Slice TL;DR (unchanged)` and advance |
| Decide question still unanswered | stay on the slice |
| <100% confident in slice, or owner asks probing questions | stay on the slice; answer plainly (fixing any mental-model mismatch) and run another `Orient -> Decide -> Act -> IIUC` round until both sides are 100% clear |
| 100% confident in slice (no load-bearing gaps left) | emit `Act + IIUC + Slice TL;DR (before -> after)`, then pause and require explicit owner confirmation (`lgtm` / `okay` / `next`) before opening the next slice (do not auto-advance in the same turn unless the owner already wrote `next` / `move on`) |
| owner defers a question | record it under Deliberately open (with an owner or icebox path); counts as disposed for this slice |
| owner says “next / move on” early | record any unasked gaps under Deliberately open, emit the **Slice TL;DR (`before -> after`)**, and advance |
| later decision reopens a settled slice | re-enter that slice's interview loop until 100% confident again, emit an updated `before -> after` TL;DR; the rest stay settled |
| a full pass completes | ask: another pass, or settle |
| owner says happy / settle | red-chair the settled design (below), then produce the exit pack, in order |
| owner adopts the copy | move the working copy over the original (`mv`, never a merge), set the lifecycle status the owner names; the old original survives in git history, and a recovery snapshot is saved first when the tooling offers one |

## Exit pack

| # | Item | Contents |
|---|---|---|
| 1 | Decision record | every settled decision, one line, before -> after, with its round |
| 2 | Inputs behind them | Observed (final lay of the land), Oriented (priorities) |
| 3 | Paths | original (untouched) + working copy |
| 4 | Deliberately open | deferred questions, each with an owner or an icebox path; plus icebox entries consulted at walk start |
| 5 | Final IIUC | the settled design in one read |
| 6 | Red chair of the settled design | the closing adversarial pass (below): findings with severity and evidence, including what the design survived |
| 7 | Proposed nodes | only when implementation follows; each node written per Nodes below — including the concern nodes the closing red chair owes (below); settled quests emit `docs/quests/<quest>/quest.json` (`version: 1`) by default so `/induct` populates all branches atomically via `bp3 q c [<quest>] --file <path> [--scaffold]` and renders JSON-backed cold briefs |

## Red chair at the ends

Two asymmetric passes, never a third in the middle (the
walk itself is the middle):

- **Opening attack (beginning, light).** Before round
  one, name the single strongest attack on the design
  as-is — how it most plausibly fails — in two or three
  sentences, read-only, no findings list. It seeds round
  one's Orient: if the attack is load-bearing, the walk
  starts at the slice it threatens instead of Output by
  rote. It produces no nodes; at the start, nothing
  is settled enough to owe proof.
- **Closing red chair (end, full).** When the owner says
  happy/settle, attack the *settled* design with the
  `red-chair` discipline (severity-ordered findings,
  evidence per claim, what it survived). Then every
  **critical or major** concern ends in exactly one of
  two places: settled by reopening the slice it attacks
  (the walk resumes; settle was premature), or appended
  as a **concern node** in the exit pack — an node
  in the Nodes shape whose acceptance proves the
  design, as settled, addresses the concern. Minor
  concerns go to Deliberately open. A critical/major
  concern with neither a reopened slice nor an node
  blocks the exit pack: do not present a clean settle
  over it. The closing red chair always runs `quest`
  step 7's two fixed passes: the **constraints pass**
  against `context.json#chapters.rules` (legacy `CONSTRAINTS.md`; an addition outside it is
  at least major, and only the owner's words settle
  it) and the **common-sense pass** against
  `context.json#chapters.claims` (legacy `CONTEXT.md`), recording findings in `chapters.red_chair` and settled decisions in `chapters.decisions`, and verifying `bp3 q check <quest>` exits `0`.

## Nodes

Proposed nodes, and any node walked during a pass, are
presented in this shape, in this order:

```text
TL;DR -> demo -> diagram (ascii) -> pseudocode (python)
      -> tables -> acceptance gates (goal block) -> prose -> tests
prose = context, why, how we got here, edge cases
code  = what we're gonna do
```

| Part | Carries |
|---|---|
| Demo | up front: one worked trace, labeled `observed` or `design trace` |

Worked example (miniature — voice and scale, not a template):

```text
## Demo (design trace)
conductor: mint link for node N, edge handoff -> bp3link_7f3a…
child: claim bp3link_7f3a… -> claimed {run_id, session_id, desk}
child: build -> bp3 e handoff --commit 4fc0cc4 -> {state: handed_off}
second claim of bp3link_7f3a… -> E_LINK_SPENT {first_claim: …}
```
| ASCII diagram | the flow at a glance: inputs, outputs, where it can stop |
| Python pseudocode | the mechanism in one readable pass |
| Tables | intent, lane, output, acceptance that fails today, depends-on; cases and gates |
| Acceptance gates | one goal-shaped block under `## Acceptance gates`: `objective`, `prove by`, `done when` (the exact observation) |
| Prose | context, why the node exists, how we got here, edge cases |
| Tests | the test split, both kinds proposed: **known cases** (named examples — boundaries, goldens, exact shapes; fast, legible when red) and **property-based** (law + generator; breadth). Either kind may be omitted only as a stated one-line decision; silence is not a decision |

An node whose acceptance passes today gets sent back: a check
that cannot fail is a hope, and hopes do not gate builds. An
node whose tests never state both kinds — or a justified
omission of one — is unfinished the same way. An
node with no demo and no runnable goal block is unfinished
spec. The design file itself gets the same treatment at its
scale: a Demos section up front, traces honestly labeled.

## Quest-level functional tests

When the artifact is a whole quest (or another multi-node
design), add a closing functional pass after the per-node
tests. These are not larger unit tests: they drive the
public interfaces end to end — CLI, workflow, files, git
artifacts — and prove the nodes compose into the quest's
promise. Put the cases at the end of the working copy,
after all node sections. Each case names its starting
state, the actions taken, the exact observable result,
and its evidence label.

Cover, where they apply: the happy path across the whole
quest; one refusal or failure path with state unchanged;
the human gate and recovery from it; crash or restart with
state reconstructed from the record; and consistency
across surfaces (JSON verdict, ledger, files, human view).

Separate true end-to-end cases (real harness, real
processes) from functional fixtures (same public path in a
fake repo) and label which is which. A quest whose
functional cases only restate per-node tests is unfinished.
A quest proposing only design traces must say so plainly.

## Rules

| Rule | Why it exists |
|---|---|
| clean-runway guard: if on `master`/`main`, run `bp3 harness desk prepare --draft red-ink-<slug>` before creating the working copy; on settle/adopt, commit and run `bp3 harness desk land --draft red-ink-<slug>` | multi-turn reviews and `quest.red-ink.json` (or legacy `*.red-ink.md`) working copies never dirty `master` (`E_DIRTY_TREE`); already-isolated `quest/*` or `draft/*` worktrees proceed directly |
| copy first; name both paths in round one (`quest.json` + `quest.red-ink.json`, or legacy `*.red-ink.md`) | the original never takes an edit |
| pre-flight `bp3 q check <quest>` + mandatory per-chapter sanity check and red chair | `bp3 q check` surfaces deterministic Layer 1 gaps up front, and NEVER skips a chapter: every chapter is sanity-checked and red-chaired no matter what |
| define new jargon inline on first use | whenever introducing a new or insider term, define it plainly inline before using it in options or questions so the owner never has to ask "what is X?" |
| research before asking | never ask a question the artifact or codebase already answers |
| non-obvious questions, options + recommendation | the owner corrects concrete bets instead of answering trivia or blank pages; use the harness's ask tool when available |
| loop each slice (0-to-N rounds) to 100% confidence | 0 Qs when airtight (no busywork), many rounds when murky or when the owner probes a mental model — catch mismatches here, not mid-`induct` |
| `before -> after` TL;DR per settled slice | anchors what actually moved before shifting context to the next slice |
| owner is the gate | the owner can advance any slice early or end the walk on their word |
| decisions recorded in the owner's words | editorials belong in Orient, before the call |
| stateless skill | the working copy + transcript carry all memory |

Terms sync with code and data: during names and concepts rounds,
check every term against the identifiers it becomes (CLI verbs
and flags, states, ledger fields, files, branches, types,
variants). Code or data already has a spelling -> the design
adopts it. Owner renames -> the Act applies the new spelling
across the working copy and records the matching code/data
rename as owed in the same change. Two spellings for one concept
means the decision is still open.

## Expert index

| Domain | Lens |
|---|---|
| CLI designs | `expert-cli` (calls/verdicts/error codes; args/flags/env; data/state/fn/names/concepts) |

New experts enter through the add-skill gates, one at a time,
and join this index as a named edit.
