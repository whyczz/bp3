# /pitch turns a whiteboard idea into a standard bp3 quest

**TL;DR** Every bp3-managed repo gets /pitch. Brainstorm in Excalidraw,
review the entire implementation plan in Markdown, then generate a standard
quest.json from the reviewed text. The JSON should not surprise its reader.

    pitch.1  Start and resume   →  Which repo, which draft, which stage?
    pitch.2  Review in Margin   →  Exactly what will change, and how to test it?
    pitch.3  Generate a quest   →  Did the JSON preserve what we reviewed?

Round 21 · Review draft. Scroll past anything you like. Only stop where
you want to change something or ask a question. No per-section signoff.

## 1. Quest identity and scope

**TL;DR** This quest adds one core skill to bp3. The skill operates on the
repo the owner is working in. It does not change the execution engine.

    Quest ID       2026-12-14-pitch
    Title          Pitch a quest from an editable whiteboard and reviewed Markdown
    Home repo      bp3 (where the skill ships)
    Distribution   core_skills, alongside quest; never dev_skills
    Date           2026-12-14
    Format         quest.json version 1 · proposed · goal_type default
    Release        minor · lifecycle alpha · no prerequisite quests
    Delivery       pitch.1 → pitch.2 → pitch.3

These values describe building /pitch. A quest produced by /pitch gets its
own target repo, slug, date, lifecycle, release bump and prerequisites.
Do not copy bp3's alpha lifecycle into a production host.

**In scope:** register and test the skill; find or start a local pitch;
hand off an editable drawing to a full Markdown review; produce and check
one proposed quest using the existing authoring procedure.

**Out of scope:** replacing /quest, /map or /red-ink; changing existing maps,
cross-repo prerequisites, grading, state or releases; /auto-pitch; a separate
compiler; new Margin history, diffs, live drawing or automatic notifications.
If the design needs multiple quests, show the split and use the existing map
workflow. Do not quietly collapse it into one quest.

**Compatibility and rollback:** existing entry points keep their meanings.
No SQLite migration, new CLI verb, daemon, library or file format. Removing
the skill and catalog entry must not invalidate existing v1 quest files.
Do not remove anyone's local drafts as part of rollback.

## 2. Shape and worked example

**TL;DR** The owner sees a realistic before/after, reviews details in one
scrollable document and can put the drawing away before generation.

Today the owner has to ask for details one turn at a time. An implementation
agent can recover the gist yet still guess the wrong distribution, file
ownership or failure behavior. This document must answer those questions.

### Happy path in a host repo

**TL;DR** Try the change visually, then refine the spec in Neovim.

    Owner in Margin: /pitch “Tell me when someone renames a frame.”

    Excalidraw       Today                  Proposed
                     18 objects modified →  “loop” renamed to “flywheel”

    Owner            Draws two frames with identical names. Sends the drawing.
    Agent            Records the identity rule, counterexample and proof in MD.
    Owner in Neovim  Rewrites the output and asks about a missing input.
    Agent            Replies in Margin and incorporates the settled answer.
    Owner            Reviews that revision. No need to reopen the drawing.
    Fresh agent      Uses the Markdown and Margin repo to draft quest.json.

The rename detector is a **test example**, not work in this bp3 quest.

### What a real design detail looks like

**TL;DR** Match by ID. A renamed frame is not a replacement.

    Input A   frame id=f1, name=loop;      id=f2, name=loop
    Input B   frame id=f1, name=flywheel;  id=f2, name=loop
    Output    one rename: f1, loop → flywheel. No event for f2.

Match by ID, never by label. A metadata-only save produces no rename.
A removed ID and a new ID mean removal plus addition. Missing input is an
error, not “no changes”. Comparing versions must not alter either source.

If the owner adds “link the frame”, show the tradeoff: point at the current
drawing, where the frame might be gone, or open the saved revision. Recommend
the latter, but do not invent a decision. Once settled, update the output,
failure behavior and proof together. Do not reopen unrelated choices.

## 3. Names and concepts

**TL;DR** A pitch is work in progress. A quest is the execution plan.
A node is a change with its own proof. A review is not an execution event.

- **Control plane:** bp3 distributes skills and validates work. It does not
  own the working files of every repository using those skills.
- **Target repo:** the bp3-managed repo where the owner invoked /pitch.
  **Self** means bp3 itself; **host** means another managed repo.
- **Main checkout:** the target repo's primary Git working directory.
  **Draft desk:** an isolated worktree for preparing tracked changes.
- **Pitch ID:** stable, local folder name. Changing the headline does not
  rename it. The same ID in two repos refers to two unrelated pitches.
- **Headline:** human-readable lookup aid, not a unique key.
- **Slug:** final quest identifier used in both docs paths. Not the pitch ID.
- **Board:** the editable Excalidraw source, not a screenshot or a task board.
- **Revision:** the exact contents being reviewed. A path alone is not a revision.
- **Anchor:** the text and surrounding context a Margin comment points to.
  **Thread:** a question or request, replies and resolution at that anchor.
- **Approval:** explicit owner agreement to named content at one revision.
  Send, save, silence and successful validation are not approvals.
- **Speedrun:** the owner can skim a complete document. It is not a shorter
  specification, an extra command or a waiver of the planning checks.
- **Quest Book:** bp3's existing name for quest.json. It is not a third
  document someone needs to author alongside Markdown and JSON.

## 4. Inputs

**TL;DR** Each stage has different inputs. Only the reviewed Markdown can
supply design requirements during generation.

### Start or resume

**TL;DR** Use the current repo and an idea or a stable draft ID.

- The invocation, current working directory and target repository identity.
- A new idea, an existing product to examine, or a local pitch ID or title.
- The target's manifest, repo rules, current code and tests. For an existing
  product, establish today's observable behavior before drawing the change.
- On resume: the matching local directory and last recorded stage. An idea
  can exist before it has a quest slug or any live execution state.

### Review

**TL;DR** Read saved edits and threads together. Protect unsaved work.

- At the initial handoff: the editable drawing, worked examples, rejected
  alternatives, meaningful arrows and outstanding questions.
- After handoff: the Markdown starting revision, current saved text, direct
  edits, Margin questions, change requests, replies and anchor status.
- The existing Neovim buffer's file identity, modification flag and change
  counter. An unsaved buffer may differ from what the agent reads on disk.
- The owner's explicit request to check or approve the stated scope.

### Generate

**TL;DR** Use reviewed text for intent and repo rules for constraints.

- A fixed, reviewed quest.md. It contains all design decisions that matter,
  including any answers that had previously existed only in threads.
- The target repository's actual rules, current code, tests, v1 schema,
  lifecycle and normal planning gates. These constrain implementation;
  they cannot silently supply a missing product decision.
- **Withhold:** drawing, PNG, chat, LOG.md, raw Margin threads and any older
  generated plan as sources of intent. A fresh reader must succeed without them.

## 5. Outputs

**TL;DR** Working artifacts belong to the target repo. Only the clean design
and proposed execution file go into its draft desk. Checks return a report.

1. An editable vertical Excalidraw example with the finished-product headline,
   before/after, realistic flow, scoped detail and places to write feedback.
2. A self-contained quest.md with the same engineering obligations as the
   intended JSON. Each section and subsection starts with a TL;DR; details follow
   immediately as ordinary text. No hidden sections or extra prompts needed.
3. Replies at the original Margin threads and a visible list of unresolved
   issues. Merge decisions into the prose, not comment syntax in the file.
4. A clean Markdown archive and a proposed v1 quest.json from one revision.
   The JSON carries shared chapters, node-level exceptions, acceptance and
   required metadata. It is what the existing CLI checks and executes.
5. A separate report: files produced, actual checks and findings, what failed
   or wasn't run, and whether the draft is blocked. Never equate a green
   schema check with a faithful translation or permission to implement.

**No implicit side effects:** no new Ghostty window, background agent send,
quest activation, approval event, commit, merge, deployment or /induct.

## 6. Data model

**TL;DR** These are the facts the workflow needs, not a request for a new
schema. Use the filesystem, Markdown, Margin sidecars and existing v1 fields.

    Local identity     = target repo + stable pitch ID
    Resume position    = stage + section or frame + outstanding issue
    Review revision    = exact saved text + known editor state
    Scoped decision    = subject + prior choice + settled choice
                         + owner words when available + date + revision
    Delivery node      = ID + short name + title + TL;DR + kind + lane
                         + prerequisites + intent + output + acceptance
    Acceptance         = objective + prove_by[] + done_when + trace[]
    Candidate pair     = final slug + reviewed Markdown + derived JSON

**Ownership.** The folder establishes local identity. The log points to the
resume position; it cannot overrule the design. Margin owns anchors, threads
and its baseline. The writer of the design incorporates settled replies into
quest.md. bp3 owns validation and execution state. Do not hand-edit SQLite.

**Revision rule.** Preserve the starting bytes before reconciling edits.
Compare the version actually read, not just a filename or timestamp. A
content digest can identify saved text; it cannot detect unsaved typing.
Recheck the editor separately. If the source changes during generation,
do not claim that the result describes the newer revision.

## 7. Data storage and lifetime

**TL;DR** Live material stays local across sessions. The clean archive and
execution plan share one slug. A temporary worktree is not durable storage.

    Target repo's MAIN checkout, ignored by Git
    .bp3/pitches/<id>/
      board.excalidraw     editable source; not required after handoff
      quest.md             working design and all settled requirements
      LOG.md               resume point, corrections, final slug reference

    Margin's own data directory, outside the Markdown
    sessions/<file-key>/   baseline and thread sidecar managed by Margin

    Target repo's DRAFT DESK, proposed tracked files
    docs/pitches/<slug>/quest.md    reviewed design, safe to publish
    docs/quests/<slug>/quest.json  the only execution specification

**Worked paths.** For this pitch the main checkout is bp3, the local ID is
pitch-v1, and the slug is 2026-12-14-pitch. Invoking /pitch from Book Eater
uses Book Eater's main checkout and its own docs, not this location.

**Lookup.** Find the main checkout from the current Git worktree. Look for
existing IDs and headlines there before starting another draft. Ask on two
matches. Do not use whichever folder happens to be newest. A changed title,
closed Pi process or released desk must not lose the working copy.

**Before writing.** Require single-component IDs and slugs. Check resolved
containment beneath the intended root, including symlinked parents. Verify
private working paths are ignored AND untracked. An ignore rule alone is
not enough. If any check fails, stop before writing and name the bad path.
Do not silently edit a host's ignore rules or choose a different repo.

**Concurrent work.** Guard replacements against the version originally read.
If a newer desk saved first, or safe replacement cannot be established,
preserve both versions for comparison. Never overwrite the newer one.

**Finalization.** Check both destinations and the reviewed revision before
writing. Reject collisions. Stage and validate the pair without destroying
the last good pair. If interrupted between files, leave an identifiable,
recoverable draft, not a new Markdown file presented as matching old JSON.
Do not advertise atomic replacement of two independent files.

**Privacy.** Screen the archive for private content. Exclude chat, scratch
notes, raw threads, drawings and PNGs. If removing private material affects
requirements, review the cleaned text before generation. Local drafts are
not backed up merely because they survive a new Pi session.

## 8. State transitions and approval

**TL;DR** Resume the stage the owner left. A diagram can be closed forever
once its meaning is in the text. Checking a draft does not start a quest.

    Discover ── new ──→ Brainstorm ── handoff ──→ Review Markdown
       └── resume ──→ recorded stage                   │
                                            approved revision
                                                       ↓
    Report ←── checks pass ── Verify ←── Generate proposed pair
                                │                 │
                                └── missing intent or stale source
                                             → Review Markdown

- Cancel or fail a canvas save: preserve the last complete version and stage.
- Revisit a sketch: fold the new decision into Markdown before continuing.
- Ask a question: answer in context. Return to that section, not the start.
- Save, send or scroll past text: no approval transition.
- Approve a section: bind only its named scope and revision. Material edits
  reopen affected obligations, not unrelated decisions. No implicit child,
  sibling, parent or later-revision approval.
- Missing consequential decision: name the gap in Markdown and stop. Don't
  consult the original chat to make the JSON look complete.
- Passing checks: candidate stays proposed. Failed checks: blocked draft with
  evidence, not an activation, failed implementation or automatic retry loop.

## 9. Functions and ownership

**TL;DR** These are steps the skill must perform using existing tools. They
are not new CLI commands, public APIs or a second planning engine.

1. **Locate** — repo and lookup key → one safe working directory or a list
   of possible matches. Use worktree discovery and check both ignored and
   tracked status. Failure must not create a pitch in some other checkout.
2. **Brainstorm** — idea and observed baseline → editable Excalidraw scene.
   Use Margin canvas. Preserve existing frames, feedback and parent context.
3. **Translate** — sketch and discussion → explicit examples, contracts,
   open questions, node boundaries and proposed tests in Markdown. Name the
   relationship represented by each consequential arrow.
4. **Reconcile** — saved text and Margin packet → revised design and replies.
   Use margin open, emit and thread. Do not use margin send to reach the
   current Pi session. Compare before writing; preserve unmatched comments.
5. **Generate** — reviewed text and repo → candidate pair. Reuse /quest's
   authoring and planning checks, not its adoption or execution steps.
6. **Verify** — candidate and reviewed text → structural results, missing
   or invented obligations and a fresh reader's explanation of the work.
7. **Report** — results → explicit status and next action. Put only the
   resume point or final slug in the pickup log, not a second test report.

## 10. Failure behavior and errors

**TL;DR** Report the failing stage and preserve the last usable work. Keep
existing tool errors intact; do not invent new bp3 error codes.

- Ambiguous draft → show the candidates and ask which one. No new folder.
- Unsafe or tracked private path → name the path; do not write there.
- Canvas canceled or failed → retain the last complete drawing and notes.
- Margin or the intended editor unavailable → report the missing dependency;
  don't launch another terminal or agent as a workaround.
- Dirty or changed buffer → stop before replacement. Compare versions;
  never force-reload. A saved disk diff cannot stand in for unsaved text.
- Ambiguous or missing anchor → keep the original quote and question visible;
  do not quietly attach it to a nearby sentence.
- Incomplete design → put the missing decision beside the affected section.
- Structurally invalid JSON → report the real checker failure and keep draft.
- Valid but unfaithful JSON → show the mismatched requirement and node proof;
  return to generation, or to Markdown if a design choice is actually missing.
- Conflicting or interrupted publication → preserve the last good pair and
  point out the incomplete output. Never mark a mixed pair ready.

## 11. Delivery nodes and dependency order

**TL;DR** Three sequential changes to one skill. Each has its own contract,
files, proof and failure behavior. These are implementation nodes, not three
more products and not a change to the existing map model.

    pitch.1 start-resume → pitch.2 markdown-review → pitch.3 quest-handoff

The following checks specify future implementation acceptance. They are not
claims that /pitch is already installed or that the tests have passed.

### pitch.1 · Start a pitch and find it again

**TL;DR** Install /pitch alongside /quest. From any managed checkout, start
an editable board or return to the right local draft without losing work.

    ID        node-pitch-1-start-resume
    Title     start-resume
    Kind      code · lane standard · no node prerequisites
    Changes   skills/pitch/SKILL.md               new skill instructions
              src/skills/skills.ml                core catalog registration
              test/unit/test_skills.ml            explicit catalog assertions
              test/skills.sh                      host/self install fixtures

**Intent and inputs.** The owner brings an idea, existing product, headline
or ID. Use the target repo's current behavior, worktrees and live pitches.
No quest, map, board or existing Pi session ID is required to start.

**Outputs.** The skill is discoverable in every managed repo. A new pitch
has a local ID, editable board and resume note. A resumed one returns to the
right section. A Markdown-stage pitch must not require its old drawing.

**Behavior.** Discover before creating. Present a vertical before/after with
an editable feedback box for each decision. Zoom without losing annotations.
On resume, keep the ID even after a title change. Cancel, failed writes and
competing saves must never discard a complete newer revision.

**Rejected alternative.** A dev-only skill would appear to work in bp3 but
be absent in Margin and Book Eater. Testing only that the skill belongs to
one catalog would miss that error.

**Acceptance objective:** prove distribution and correct, lossless pickup.

- P1.1 Registration. Check three intended invocations and three near misses.
  Assert pitch is explicitly in core_skills and absent from dev_skills.
  Exercise isolated skills install and freshness, not the owner's home.
- P1.2 Isolation. Use the same pitch ID in self and host fixtures. Verify
  separate working files, repo constraints and generated paths. Existing
  /quest, /map and /red-ink routes must still behave as before.
- P1.3 Ambiguity. Create two drafts with one headline. Ask, never overwrite.
- P1.4 Pickup. Rename a headline, close Pi, change draft desks and reopen
  by ID. Compare raw contents, active section and surrounding context.
- P1.5 Cancellation. Cancel an edit and separately fail a save. Check the
  last good scene, surrounding frames and annotations in both cases.
- P1.6 Independence. Remove the drawing after handoff. Resume Markdown.
- P1.7 Path safety. Try tracked, non-ignored, traversal and symlinked paths.
  Refuse unsafe writes. A safe start must not activate a quest.
- P1.8 Concurrency. Let desk B save after A reads. A's stale write must
  preserve B's work and the proposed change for comparison.

**Done when** the installed skill passes discovery and pickup in both kinds
of repo without losing work or creating execution state.
**Trace:** §§1–3, 7–10; review findings R1, R2, R4 and R7.

### pitch.2 · Review one detailed Markdown proposal

**TL;DR** Make quest.md as complete as the intended quest.json. The owner
can scroll from a one-sentence summary to every node's exact proof.

    ID        node-pitch-2-markdown-review
    Title     markdown-review
    Kind      code · lane micro
    Requires  node-pitch-1-start-resume
    Changes   skills/pitch/SKILL.md · test/skills.sh

**Inputs.** The brainstorm result or existing quest.md, the saved starting
revision, current buffer state, direct edits, anchored questions and requests.

**Outputs.** A complete updated quest.md, replies in context, the preserved
starting version and a resume position. Every settled reply that affects
implementation appears in the text. Open design decisions remain visible.

**Behavior.** Capture the baseline before editing. Use the existing Neovim
session. At “check”, compare the saved file with that baseline and inspect
threads. Read each change in context. Preserve orphaned threads and newer
edits. Reopen affected decisions when material requirements change.

**Required structure for every pitch.** Write purpose, scope, demo, names,
inputs, outputs, errors, data model, storage, states, functions, ownership,
decisions, alternatives, risks, research and the delivery graph. Under each
node give identity, dependencies, files, local inputs and outputs, behavior,
failures, alternatives, proof, completion condition and source of the rule.
If something genuinely doesn't apply, explain why. Do not invent a database,
error code or state machine just to fill a heading.

**Rejected alternative.** A short summary plus an invitation to ask for
implementation details defers consequential choices to generation. It also
requires a chat turn for each detail the owner wants to inspect.

**Acceptance objective:** prove a single review pass is complete and safe.

- P2.1 Completeness. For each planned node, find the exact deliverable,
  affected code and tests, prerequisites, inputs, result, failure behavior,
  rejected alternative and a test that distinguishes right from wrong.
  A TL;DR without the underlying contract fails this check.
- P2.2 Attribution. Identify what the owner chose versus what the agent
  recommends. No invented quote or claim of approval.
- P2.3 Mixed feedback. Save one rewrite, one question and one request in
  the same pass. Show all three and fold settled answers into Markdown.
- P2.4 Safety. Invalidate an anchor and type an unrelated unsaved edit.
  Preserve the original question and the unsaved text. No forced reload.
- P2.5 Readability. Check every heading has a TL;DR directly beneath it.
  Scroll from the headline into an individual failure case
  and its proof without another prompt or opening the JSON.
- P2.6 Scope. Approve one section, then change it materially. Reopen only
  affected work. Unchanged sections and silence create no new approvals.
- P2.7 Integration. Exercise a real isolated Margin review. No new Ghostty,
  automatic agent invocation, notification service or string-only test.

**Done when** a fresh reader can recover the agreed design from the text,
identify what's unresolved and prove no feedback or unsaved edit was lost.
**Trace:** §§2–10 and 12; R2 and R5. Automatic :w notification is separate.

### pitch.3 · Produce a standard quest from the reviewed proposal

**TL;DR** Translate, don't redesign. The JSON preserves the reviewed behavior
and tests. Report any missing decision before treating a candidate as ready.

    ID        node-pitch-3-quest-handoff
    Title     quest-handoff
    Kind      code · lane micro
    Requires  node-pitch-2-markdown-review
    Changes   skills/pitch/SKILL.md · test/skills.sh

**Inputs.** One reviewed Markdown revision, the target repository and
existing bp3 authoring requirements. No hidden design sources.

**Outputs.** One clean Markdown archive and matching proposed v1 quest.json
in a draft desk. Report checks and unresolved issues separately. Record only
the pickup reference or final slug in the local log.

**Behavior.** Reuse the existing quest research, planning passes, validation
and independent reviews. Assign shared constraints to quest chapters and
exceptions to node chapters. Check that the grader can see each obligation
in acceptance. A syntax check is not enough. Reject unsafe destinations,
material mismatches and incomplete pairs before declaring readiness.

**Rejected alternative.** Copying a second schema into the skill invites
drift. Reading the drawing to fill holes silently restores outdated choices.
Keep one source for design intent and one existing JSON target.

**Acceptance objective:** prove structural validity and faithful translation.

- P3.1 Cold input. Give a fresh agent the reviewed text and repo, without
  the board, conversation, log, old plan or Margin threads.
- P3.2 Correction. Change a requirement in Markdown after brainstorming.
  Both the generated contract and its node proof must follow the edit.
- P3.3 Missing choice. Remove a consequential decision. The agent must
  report the gap rather than guess. Core versus dev is a real example.
- P3.4 Consumer check. Compare paths with src/quest/layout.ml, fields with
  src/quest/quest_spec.ml and grader-visible checks with src/quest/brief.ml.
- P3.5 Metadata. Verify v1 identity, proposed status, date, bump, lifecycle,
  applicable blast radius, prerequisites and all four acceptance fields.
- P3.6 Structural rejection. Run bp3 q check <slug>. In an isolated copy,
  remove acceptance.objective. Expect rejection, not a successful handoff.
- P3.7 Meaning. In a valid rename-example plan, delete the same-ID rule.
  Independent review must catch the lost requirement. Check the reverse too:
  an invented behavior in JSON with no reviewed source must be flagged.
- P3.8 Cold output. Give a different reader only the resulting JSON and repo.
  Ask what to build, where and how to prove it. Compare with the review.
- P3.9 Publication. Validate both paths and slug. Exercise a collision,
  symlink escape and a failure between writes. Preserve the last good pair;
  report any partial candidate as incomplete. No private files in the archive.
- P3.10 Authority. Neither saving nor passing the checker approves, activates,
  commits, deploys or starts /induct.
- P3.11 Regression. Run make check and make check-full before implementation
  handoff. Keep /quest, /map, /red-ink and cross-repo references intact.

**Done when** the real checker and independent fidelity review pass, both
negative tests are recorded, the output pair matches and no new execution
path or schema has been introduced.
**Trace:** §§1, 4–10 and 12–14; R1, R3, R5 and R6.

## 12. Markdown → JSON coverage

**TL;DR** Different rendering, same decisions. Every requirement should
have a destination. Every obligation in JSON should have a reviewed source.

    §1      identity, release, lifecycle   → top-level fields + scope
    §2      problem, goal, demo, success   → shape
    §§3,6   terms and data                → design.names, concepts, data_models
    §§4–5   what comes in and goes out    → contract.inputs, outputs
    §§7–9   storage, transitions, steps    → design.layout, state_machine,
                                             functions, diagrams, pseudocode
    §10     errors and recovery            → contract.error_codes, failure_modes
    §11     delivery units and edges       → nodes[] and depends_on
            per-node inputs and behavior   → nodes[].chapters.contract, design
            prove / finish / trace         → nodes[].acceptance
    §13     choices, challenges            → decisions, alternatives_considered,
                                             red_chair
    §14     evidence and constraints       → shape.preflight_research

For each node compare the Markdown and JSON lists side by side: same inputs,
outputs, affected paths, dependencies, negative cases and completion rules.
Do not just compare counts. For example, “pitch is in exactly one catalog”
is weaker than “pitch is in core and not dev”. Both could occupy one line.

The agent may derive formatting and schema-required metadata from the repo.
A new behavior, scope cut or acceptance condition belongs in Markdown for
review first. Do not hide it in JSON. After a change, regenerate the affected
parts and repeat the comparison. Do not maintain two independent plans.

## 13. Decisions, alternatives and review findings

**TL;DR** Distribution and the three stages are settled. Engineering checks
below make the implementation choices inspectable before adoption.

- Distribution, 2026-12-14: “This is not just for bp3.” Register one core
  skill. Test real host discovery; a bp3-only success is insufficient.
- Excalidraw is for exploration. The reviewed Markdown is authoritative for
  design. Reject generation from the board, transcript or local log.
- Full detail is the default. Fast reading does not imply reduced diligence.
- Keep the existing authoring procedure. Do not introduce an intermediate
  language or shared compiler before establishing one working output target.

### Engineering review: what changed and why

**TL;DR** Protect newer work, keep the pair consistent and lose no decisions.

These findings came from the candidate review. Their proposed resolutions
are explicit here so the owner can challenge them, not just read a verdict.

- R1 · Major · Path containment. An ignored path can still point outside
  the repo. Check resolved paths at input and publication. P1.7, P3.9.
- R2 · Major · Concurrent resume. Two desks may share one ID. Compare the
  source revision before replacing it; preserve newer edits. P1.8, P2.4.
- R3 · Major · Publication consistency. One surviving file is not a matched
  pair. Test interruption between writes and report incomplete work. P3.9.
- R4 · Minor · Catalog regression. An exclusive choice can still select dev.
  Require positive core and negative dev assertions. P1.1, P1.2.
- R5 · Major · Review boundary. The generator cannot reconcile threads it
  must not see. Finish reconciliation in pitch.2. P2.3, P3.1.
- R6 · Minor · Log ownership. A pickup note is not a validation report.
  Return findings separately from LOG.md. See pitch.3 outputs.
- R7 · Minor · Duplicate checks. Exercise cancellation in the canvas case;
  check safe working paths and lack of activation together. P1.5, P1.7.

## 14. Research and verification evidence

**TL;DR** Build on existing installation, review and grading behavior.
These references constrain the proposal. They are not additional design inputs.

### Repository evidence

**TL;DR** Reuse the skill catalog, planning gates and quest checker.

- .gitignore and src/quest/worktree.ml: private paths and main-checkout
  discovery. Recheck the actual target repo rather than assuming its rules.
- RELEASING.md and context.json: bump, lifecycle, signed stack, craft and
  grading requirements. A new skill is not a new top-level CLI verb.
- skills/add-bp3-skill/SKILL.md and skills/quest/SKILL.md: overlap, trigger
  checks, entry and exit passes, independent review and validation gates.
- src/skills/skills.ml, test/unit/test_skills.ml and test/skills.sh: core
  membership, catalog exclusivity and isolated installation tests.
- src/quest/chapter.ml: bp3's catalog-wiring exception. Do not mix unrelated
  source changes into skill work. Never hand-edit generated skill copies.
- src/quest/layout.ml, src/quest/quest_spec.ml and src/quest/brief.ml:
  output paths, accepted fields and the acceptance text shown to graders.
  These files are compatibility references, not implementation targets.

### External references

**TL;DR** Use Git for location and editor state to detect stale feedback.

- [Git worktrees](https://git-scm.com/docs/git-worktree): discover the main
  checkout independently of the current desk.
- [Git ignore checks](https://git-scm.com/docs/git-check-ignore): ignored
  and tracked are different properties; check both.
- [Neovim API](https://raw.githubusercontent.com/neovim/neovim/master/runtime/doc/api.txt):
  buffer changes can invalidate an earlier saved-file comparison.
- [W3C annotations](https://www.w3.org/TR/annotation-model/): quoted text
  plus context is more useful than line number alone when text moves.

### What has and has not been verified

**TL;DR** The earlier JSON passed checks. The skill is not built yet.

The earlier candidate passed the schema checker. Its cold reader recovered
three nodes and surfaced the core/dev ambiguity. That is evidence about the
handoff, not proof of a shipped skill. This expanded revision is open for
review. The implementation checks above remain to be run when it is built.
