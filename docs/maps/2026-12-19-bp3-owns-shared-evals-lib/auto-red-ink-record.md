# Shared evals — auto-red-ink, 2026-12-19

**Automatically adopted in the draft, not owner-signed.** The owner asked for native OCaml, a Dune dependency, a readable typed interface and a path to `cap evals`. The designs below are shadow decisions, not authorization to publish or change Cap.

**Owner follow-up, 2026-12-19:** After the interface walkthrough, the owner
said “lgtm, let's write this up”. The [guide](README.md#read-the-interface-first)
and quest checks now require writing the public signature and a caller before
the implementation. This records the design direction, not a release or a
change to either repository's signed stack.

## Quest review after framing — 2026-12-19

**Shadow decisions, automatically adopted in the planning draft.** This
second review covers Cases, Review, Export and Consumer plus the map's
test ownership. It does not sign the stack or start execution. The same
original and working paths in the table below apply. Baseline: `473e7489`.
The exact post-framing, pre-walk books are preserved locally under
`/tmp/bp3-evals-quest-before-ink.n0ZVwI/` with the same relative paths. The temporary copies
were moved over the originals after comparing those originals to the
snapshot. Local snapshots are not durable release artifacts.

Each quest received three fresh entry passes and two cold exit passes.
Two more exit reviewers checked the shared map. The books incorporate
the findings; the reviewers did not sign off on the edits. The walk used
the generic library lens (no OCaml-specific expert), expert-ui for
terminal interaction and expert-cli for the proof command. Terminal
widths are columns, not browser pixels.

| Slice | Observe and orient | Shadow decision and change |
|---|---|---|
| Shape | A local unit test would be cheap but cannot prove installation. `test/unit/dune:1–3` excludes processes; `test/suites.tsv:5–10` puts real build trees in the slow tier. A terminal also needs separate read and confirmation views. | Consumer alone owns the new slow row and `test/eval_consumer/**`. This supersedes the original routine `runtest` plan. Keep pure tests fast. Added a narrow confirmation view next to the two review layouts. |
| Output | Hiding counts after a failed reload could invite a duplicate save. A second success message could also misrepresent a routine build as Cap proof. | Return acknowledged counts even on driver error. The probe names its mode, stage, exact outcomes and exit class. Only the pinned mode can supply the dated parity record. |
| Inputs | A live encoder could turn an approved answer into different training bytes later. Unrecognized probe arguments could silently downgrade the proof. | Review displays and rechecks the host preview. Export requires immutable evidence or exact reproduction, not today's settings. The probe accepts no arguments or exactly `--cap PATH`. |
| Data | Simple public lists would allow bypassing projection. Attaching revision to a stored run would make regrading rewrite history. | Keep batches private and readable; use a narrow encoder error type. Put revision on observations. Store the preview with an explicit format decision. Test invalid callers through the installed interface. |
| State | A manual move and a grade can both return no next item. Clearing permission on replay looks like a withdrawal but is not a human decision. | Separate Move_next from Advance. Only acknowledged decisions increment revision. A replay changes run ID, not revision. Assert both invalidation paths and no encoder calls for stale grants. |
| Functions | Returning an extra effect can disagree with the pending request. Comparing separately calculated scores can drift. The reference scorer in Cap must not be both sides of a parity test. | Dispatch the one request in Waiting, compare via score, and implement independent typed routing. Use exact local blobs via Git cat-file rather than working files or archive substitution. |
| Names | “Review”, “run” and “parity” had overlapping meanings across books. | Cases defines run, observation and stamp. Review names manual versus automatic navigation; Export separates host errors from skip counts. Consumer reserves parity for the pinned comparison. |
| Concepts | Separate module tests can all pass without demonstrating that the modules compose. | One installed caller grades a pending item, grants Sft, exports one example, replays at the same revision and proves the previous approval cannot authorize another example. No app database or network. |

**Owner follow-up, 2026-12-20:** “Yes — sign bp3.evals and run Wave 1”.
The dated entry in `context.json` clears the case.1 prerequisite. The
approval covers the library and first wave, not a release or Cap adoption.

**Experiments and baseline:** the table at the end and each node's
`acceptance.prove_by` define the intended observations and dependencies.
At `473e7489` with documentation changes only, the three planned
`dune runtest test/unit/eval_*` targets each returned 1 (unknown test)
and `./scripts/run-suites --only eval-consumer --list` returned 2 (unknown
suite). The pinned Cap blobs were readable locally with replacements and
lazy fetches disabled. That is not a parity result.

## What moved

All paths relative to the bp3 draft root. Each sibling working copy was moved over the unchanged original after comparing it with the pre-review snapshot. The working paths no longer exist.

| Original, now adopted | Working copy |
|---|---|
| `docs/maps/2026-12-19-bp3-owns-shared-evals-lib/map.json` | `docs/maps/2026-12-19-bp3-owns-shared-evals-lib/map.auto-red-ink.json` |
| `docs/quests/2026-12-19-eval-cases/quest.json` | `docs/quests/2026-12-19-eval-cases/quest.auto-red-ink.json` |
| `docs/quests/2026-12-19-eval-export/quest.json` | `docs/quests/2026-12-19-eval-export/quest.auto-red-ink.json` |
| `docs/quests/2026-12-19-eval-review/quest.json` | `docs/quests/2026-12-19-eval-review/quest.auto-red-ink.json` |
| `docs/quests/2026-12-19-eval-consumer/quest.json` | `docs/quests/2026-12-19-eval-consumer/quest.auto-red-ink.json` |

Local recovery: `/tmp/bp3-evals-native-pre-ink.XqLkRz/` has the original native books at the same paths. `/tmp/bp3-evals-previous.QCKmA5/` preserves the earlier standalone proposal. These temporary snapshots are not release artifacts.

In the original map review, the five books received three entry passes each (five recovered on retry) and two cold exit passes each. Some entry responses arrived late. Exit concerns drove the changes below, not a fresh approval of the revised books. Lenses: expert-cli for package/host boundaries and expert-ui for terminal behavior. No new bp3 command.

## Original map review — every decision below is shadow

| Slice | Observe → orient | Decide (shadow) → edit |
|---|---|---|
| Shape | A standalone app could serve non-OCaml clients, but Cap already owns cases, runs and delivery references in src/store.ml. The owner wants an import. | Replace the second database, process and mandatory import protocol with one wrapped OCaml library. Keep routing, storage and effects in the host. Read-only grading/reporting cannot replay, deliver or train. |
| Output | Booleans are short but lose pending and reasons. Supervised targets and preference pairs have different requirements. | Return Pending, Pass or Fail with a first reason and the rest. Split Sft and Dpo rows. Only serialize at the file boundary. See the [signature](README.md). |
| Inputs | Structural equality would be easy, but Cap distinguishes ignored tags from an exact empty list and compares complete route pairs. Two answer keys could make a changed label look like an improvement. | Take domain types and a differences function. Compare both predictions against one explicit reviewed answer or report unreviewed. No required editor or codec for scoring. |
| Data | A case ID alone survives replay. A run ID alone survives regrading. Either can silently revive old approval. | Distinguish case ID, fresh run ID and review revision in a stamp. Bind a grant to its exact stamp and format. Require fresh identities and advance revision on withdrawal too. |
| State | A mutable cursor is simpler but can save against evidence the reviewer never saw. UI lens: the selected item and cancellation must be explicit. | Keep the displayed observation in state. Confirm once; the host checks the stamp atomically. Reload stale items, never auto-retry a write. Recheck after inference. Restore the terminal on every exit. Specify navigation, failure outcomes and small-screen rendering in Review. |
| Functions | A workspace build can mask a missing install. Serializing then checking size can allocate the entire oversized row. | Require an external negative build and verified installed origin, then a separate pinned Cap comparison. Check permissions before encoding. Validate UTF-8 and count escaped bytes before allocating a line. |
| Names | A slash reads like a path but Dune rejected it as a package name. Package, public link name and OCaml wrapper are different. | Use directory evals/ in bp3, package bp3, link bp3.evals, call Bp3.Evals.Make. Only Cases owns the package stanzas. The other modules are Bp3.Review and Bp3.Export. |
| Concepts | A correction improves grading but does not prove consent, an exact historical prompt or even a unique model target. | Grade only by default. Require explicit, current permission and original context for export. Dpo also needs an express preference and distinct outputs. Skip ambiguous examples. No training job. |

## Evidence and limits

The [planning probe](README.md#what-was-tested-during-planning) built a disposable install alongside bp3 sources. A separate Dune caller failed to resolve bp3.evals without the prefix and passed four synthetic checks with it. A wrong-type call expected Routing.answer and rejected Routing.prediction. This only exercised scoring and packaging. The probe did not implement the review driver, exporter, full comparison API, permanent installation tests or Cap command.

## Unsettled — owner handoff

- **bp3 public library (settled 2026-12-20):** the owner approved an installable API. Registry publication is outside this map.
- **Cap adoption:** a separate Cap change must authorize the dependency and command. Keep today's `cap eval tui` untouched for now. A hard move to `cap evals` breaks current callers; keeping the singular path as an alias preserves callers but adds a second documented surface. This map chooses neither migration nor compatibility policy. Cap owns database changes and delivery preservation.

## Proposed experiments

Each acceptance check is absent from the product tree today. The temporary probe is not a substitute.

| Depends on | Intent and inspectable acceptance |
|---|---|
| Publication approval → Cases | Inspect @install metadata and two consumer builds. Only bp3.evals is exposed. Wrong answer and swapped ID fixtures must fail for the expected type. Check both mismatch errors and all pass/fail transitions. |
| Cases → Review | Inspect a scripted host effect trace and terminal cleanup test. Concurrent replay or regrade rejects stale confirmation; cancel emits no write; interrupted child restores its terminal. |
| Cases → Export | Inspect typed batches, skip counts and exact serialized bytes. No unauthorized encoder calls. Reject duplicates, invalid text and oversize rows without partial output. |
| Review + Export → Consumer | Routine isolated caller fails without the prefix and succeeds only with the inspected package. Separately compare pinned Cap 220495857581abad01d70d8b537d02ed20e7af3a on synthetic routes, permutations, optional tags and multiple errors. Missing checkout is not a pass. No global install. |
