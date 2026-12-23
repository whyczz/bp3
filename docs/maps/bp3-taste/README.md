# bp3.taste — teach it your taste

**Pitch · alpha · 2026-12-22.** Ship one reusable OCaml library, `bp3.taste`. Use Cap, Dewey and esc3 to find where the library makes everyday corrections harder than they should be. Those apps improve the next release. They do not block this one.

## What the owner experiences

**Monday.** One voice memo says “Five sets of squats. Also, remember the blue envelope.” Cap yields two messages linked to the original. The first is about lifting. The second has no obvious topic. I can label them separately, even before I have a classifier. No extra flags or importing examples.

**Tuesday.** The agent has already looked at the messages. It can suggest splits and topics, group repeated uncertainties and explain what needs my judgment. I see one useful decision, not a label queue. In Cap I can inspect the whole memo and edit one row without confirming its siblings. I can also skip it. Silence never counts as approval.

**A week away.** I return to a short digest, not seven days of review debt. I can ask for a spot check of routine decisions, including confident ones. Unused samples expire. Evidence stays inspectable under the host’s retention policy. A serious unresolved action stays blocked, not silently approved.

**Friday.** Open a result, not a training wizard. Once I enable local learning for a Taste, the app periodically builds a dataset from eligible reviews, fits a small candidate and tests it on later independent cases. I see fixes, new mistakes, abstentions and exclusions. I can inspect or dismiss it. Even a clear win changes nothing live until I approve that specific candidate.

## Define taste before choosing a model

**Taste** is the recurring judgment the owner wants an app to learn. The app declares which committed CLI input matters, how to turn it into one or more examples, which labels make sense, and how a human can revise them. The library need not know what a squat is.

    memo M7 (immutable transcript)
        |-- m1, parent M7: “Five sets of squats.”                {lifts}
        +-- m2, parent M7: “Also, remember the blue envelope.”  {unknown}

Split by independently editable thought. “Remove the adapter” and “defer the feature” are two decisions even with identical topics. One thought can also have several topics. Treat {unknown} as an explicit label, not a missing answer or grader outage. Keep sibling messages together across training and test partitions.

## Start a Tastemaker: yap → type system → data collection

A **Tastemaker** is the running pipeline behind a Taste. It needs no second name. Copy `cap.topics` from a report into `bp3 taste review cap.topics`. Inside Cap, `cap taste review topics` selects the same Taste. The version and profile are separate.

A **yap** is the original idea: a voice memo, an icebox sketch, a quest or a rough note. The agent can start from the artifact itself, keep a reference to it and draft a Taste without a live interview. Ask only about gaps that change the design. What creates one example? What was knowable then? What would count as an answer? What should never count?

| Taste | One example | Answer |
|---|---|---|
| cap.segmentation | A committed transcript version | Ordered spans for independently editable thoughts |
| cap.topics | One source-linked message | A set of topics |
| esc3.coach (design example) | One request for advice with a snapshot of the day and constraints | The next action the owner endorses |

For example, suppose I have 20 minutes before a call. The coach recommends reviewing a short change. I end up answering an urgent message. That is evidence about what happened, not proof that I wanted the coach to recommend email. Keep the proposal, my explicit feedback and later behavior separate.

The idea explains why the Taste exists. It is not automatically a training example or permission to collect. The event that supplies examples can be entirely different from the artifact that inspired the Taste. The **type system** is for agents. The agent turns the idea into a versioned machine-readable description of what to capture, the shape of an answer and what counts as feedback. Proposed: one JSON document in the host’s SQLite store. Let agents inspect it directly through the host CLI. Show the owner a concrete example, not a schema editor. The host validates and activates a version against its existing event bindings. New behavior still requires host code; a document cannot execute code or grant permission. Start recording eligible examples locally from the first committed event, even with no predictor. No pre-labeling assignment. Existing read-only commands stay read-only. Coaching is an illustration, not a new deployment commitment.

**Dry run before activation.** If esc3.coach can read the plan but cannot observe a request for advice, show a simulated example and the missing event: “I can describe the decision. I need the host to tell me when you ask what to do next.” Keep the draft inactive. Preview does not record evidence, call a model or open a quest. Activation checks the version, bindings and permissions again.

## Fix a split without losing unrelated reviews

    memo M7, split 1:  A ✓  |  B
    memo M7, split 2:  A ✓  |  B1  |  B2

The split records which messages appear and in what order. The review belongs to the message. Reuse A only if its source version, span, input, relevant context and Taste version are unchanged. If the new boundary changes what A means, start fresh. B1 and B2 inherit neither labels nor permissions. Keep every version of M7 on the same side of a train/test split.

A message may have no prediction, several attempts, an agent suggestion, or a human answer before the first attempt. Never invent a run to store a review. An unanswered suggestion is not ground truth.

## The default operator is an agent

The host runs the first pass. Proposed native commands: `cap taste next topics --format json` and `cap taste suggest topics --json -`. The agent submits advice, not owner decisions. Group similar flags before asking for help. A repeated pattern matters more than one low confidence number. Ask for a decision on a proposal, not a form full of empty fields.

The owner can inspect a short digest with `bp3 taste status` or open `bp3 taste review cap.topics`. The local provider owns the evidence. Keep audit results separate from exceptions. The system must keep working if the owner never opens review. With insufficient confirmed data, experiments wait.

## Keep the Taste. Swap the judges.

Cap proposes a topic set. For v1, bind one judge in host code: Astra through Pi, where authorized. Keep the call stable so a future implementation can run a cascade. No model picker, funnel builder or new config file today.

    Cap proposal -> judge -> assessment
                                |-- cannot judge / uncertain -> grouped review
                                |-- routine -----------------> optional spot check
                                +-- unavailable -------------> agent retry, not owner work

The human is not the last stage. Open the TUI at any time, starting with cases the judge could not interpret. Inspect the original memo, fix a split or topic, skip, or spot-check a routine call. The worker never waits for the owner. A deferred action that needs approval stays blocked.

For example, a gradient-boosted tree might estimate correction risk from disagreement between a rule and a predictor, unfamiliar words and similarity to earlier reviewed messages. It need not understand the transcript from scratch. Learn from authorized evidence available at decision time. Spot-check routine decisions too: looking only at flagged cases hides mistakes the cheap stage lets through.

**Compare before switching.** Compare two judge implementations on the same permitted held-out proposals. Show where cases stop, why they pass onward, missed mistakes on independently reviewed examples, estimated cost and interruptions. No new owner requests during replay. Keep unknown outcomes visible. A cheaper funnel is a candidate, not a deployment. Offline comparison never calls live replay, which would create a new run and clear permissions.

## Three live pipelines, three owners

| App | Record automatically | Review and prove |
|---|---|---|
| **Cap · topics** | On committed capture text or a completed transcript, split into source-linked messages. Keep the current `cap classify` preview stateless. Preserve run IDs referenced by deliveries in `cap/src/store.ml`. | Correct a boundary or relabel a message. Preserve the parent and prior judgments. Topic sets are the learning target; mailboxes are derived from rules. No delivery during review. |
| **Dewey · labeling** | `dw register`, `dw fetch` and `dw work label` yield a work version. Preserve any rule or model proposal before merging in `dewey/src/dewey/main.ml`. | Choose a category and optionally tags. An explicit override is not a successful model prediction. Offline comparison cannot modify the catalog. |
| **esc3 · activity** | An agent-authored `esc3 log` yields a child per completed activity, linked to its capture where available. | Judge which games the action serves. Preserve metrics as evidence, not required labels. Implement in native OCaml after the taxonomy contract settles. |

In every app: make a real prediction, inspect the pending item, correct it, restart, compare against a later independent answer, and inspect a mistake. Keep private cases local. A trace of counts, versions and outcomes suffices for rollout evidence. Report insufficient data until later labels exist. No fabricated success metric.

## Where it lives

- **bp3:** move `evals/` to `taste/` as one proposed Dune library, `bp3.taste`. Expose `Bp3.Taste` explicitly. Keep the command router in `src/quest/`, outside the library.
- **Host:** choose the active profile, supply event and judge bindings and run the learning loop. A native host does not need the bp3 executable.
- **Storage:** one separate SQLite file per host profile, shared by all its Tastes. A database override selects the matching learning file, even when two databases sit in one directory. The host controls location and retention. The library manages the learning schema.

Separate files mean separate commits. If the app commits but recording fails, show the gap. Retry from durable host events when available, never by repeating a delivery or resurrecting deleted evidence.

## What has to be shared

    app operation -> typed observation -> app's local evidence store
                                               |
    native review <----- same queue ------------+
          |                                    |
          +-- confirmed answer + permission --> comparison on later cases
                                                       |
    bp3 taste status / review / compare --------> host provider

The OCaml library owns reusable operations; the host owns its file, callbacks, retention, execution and effects. The controller routes. No shared personal database. A record is keyed by source event, so retries neither duplicate it nor repeat the original operation. A broken recorder must leave an observable gap rather than fail silently. Pause and deletion must work, including preventing automatic re-import of deleted evidence.

Store versioned type descriptions alongside the data. Reconstruct checked OCaml values after restart. Only compiled host code supplies custom behavior. Unknown versions fail explicitly. A host upgrade means rebuilding and verifying that linked host, not merely upgrading the bp3 executable.

**Recording is default-on for eligible events.** Local experiments need one revocable authorization per Taste and respect case exclusions. The host schedules them outside the review transaction, waits for fresh evidence, and suppresses duplicate or stale results. No fresh test cases? Say so. No export, external inference or automatic change to live decisions follows from this permission. Never store credentials or unrelated payloads. Keep a way to review easy cases too: a queue containing only corrections cannot estimate accuracy.

## One deliberately awkward experiment

A reviewed message about “day trade journal” supplies the topic trading. Compare a fixed topic rule with a predictor that borrows the closest earlier message’s topics. On later independent memos, “trade setup notes” may improve while “trade conference logistics” regresses. No shared words or a tie means abstain, not {unknown}. Withdraw permission: the candidate can no longer use that example.

Use a frozen time split and keep related cases together. Count repeats, regressions, interruptions, review time and missing evidence alongside coverage. Audit samples of accepted and untouched predictions. Never tune on the held-out answers. The synthetic experiment proves mechanics, not that the app understands you.

## How it ships

1. **bp3:** five waves, in order. Public library and CLI changes each need separate owner sign-off.
   1. [`taste-types`](../../quests/2026-12-22-taste-types/quest.json) — Install `bp3.taste` and test definitions, including the blocked coaching preview.
   2. [`taste-local-reviews`](../../quests/2026-12-22-taste-local-reviews/quest.json) — Capture examples and review them in isolated profile stores.
   3. [`taste-compare-topics`](../../quests/2026-12-22-taste-compare-topics/quest.json) — **Cap rehearsal gate:** run a disposable consumer against the installed library and pinned Cap code. Split a synthetic memo, flag a mistake, correct one row, restart, compare offline and check Cap’s real mailbox preview without delivery. Preserve all eight route parity cases. Fix the interface here, before adding training. This is not live capture.
   4. [`taste-local-experiments`](../../quests/2026-12-22-taste-local-experiments/quest.json) — Fit and benchmark a local candidate on independent source families under explicit permission.
   5. [`taste-route-providers`](../../quests/2026-12-22-taste-route-providers/quest.json) — Route `bp3 taste` to two installed test hosts. Release the library before downstream adoption.
2. **Downstream feedback loops:** Each follow-up belongs in its host repo. Wave 5 checks that the handoffs are usable, not that downstream apps have shipped.

| Repo | Proposed host quest | Requires | Installed proof |
|---|---|---|---|
| cap | `2026-12-22-taste-messages` | Released `bp3:bp3-taste` | `cap.segmentation` + `cap.topics`: split a memo and correct one message without redelivery. |
| dewey | `2026-12-22-taste-work-labels` | Released bp3 + Cap proof | `dewey.category` + `dewey.tags`: review pre-merge proposals without rewriting the catalog. |
| esc3 | `2026-12-22-taste-activity-meaning` | Released bp3 + Cap proof + game taxonomy release | `esc3.meaning`: correct an activity interpretation without relogging it. |

These are planned handoffs, not active quests. The machine-readable list is `shared_context.metadata.host_followups`. Start with Cap. Dewey need not wait for esc3. Keep private evidence local.

**Close the loop.** A bad topic guess belongs to Cap. Losing an untouched sibling’s review after a split is a library regression. Report the affected version and a minimal synthetic reproduction through the existing bp3 ticket queue. Add a failing test, fix the shared behavior, then rebuild and rerun the same host workflow. No ticket is needed where nothing is broken.

**Later:** try more elaborate models only after a local candidate proves useful. `esc3.coach` remains a design example. Book Eater stays out of this rollout.

The [Map Book](map.json) is the reviewed proposal. See the [automatic review record](auto-red-ink-record.md) for decisions and remaining gates. Adoption of the plan does not authorize execution or release.
