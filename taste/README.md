# Use bp3.taste from OCaml

The Dune **package** is `bp3`. Link its **library** `bp3.taste` and call
`Bp3.Taste.Evals`, `Bp3.Taste.Review` and `Bp3.Taste.Export`. There is no bp3 service or shared database.

## Breaking changes

Replace `bp3.evals` with `bp3.taste` and `open Bp3` with `open Bp3.Taste`.
There is no compatibility alias. The package stays `bp3`.

## Run the example

From the bp3 checkout, with OCaml and Dune on PATH:

```sh
eval "$(opam env)"
dune exec test/eval_consumer/probe.exe
```

The probe builds `@install`, runs `dune install --prefix "$prefix" bp3` in a
temporary producer and checks that a separate project cannot build without it.
It then sets `OCAMLPATH="$prefix/lib"` for a new project and builds
[example.ml](../test/eval_consumer/example.ml) with this exact `dune` file:

```dune
(executable
 (name example)
 (modules example)
 (libraries bp3.taste))
```

Both projects use `(lang dune 3.0)`. The probe checks the installed compiler
path and removes the private prefix on exit. In an existing app, add
`bp3.taste` to your executable's libraries after arranging an authorized install.

1. [Evals](evals.mli): supply prediction, answer and difference types plus a
   deterministic comparison in `Arithmetic`. `Bp3.Taste.Evals.Make (Arithmetic)`
   returns a scorer. No answer means pending; no differences means pass.
2. [Review](review.mli): the example accepts a guess, selects supervised
   fine-tuning (Sft) and confirms. The host checks case, run, revision and
   exact preview before one atomic save. Grading alone grants nothing.
3. [Export](export.mli): on a separately authorized export, the host supplies
   one consistent snapshot and an encoder. The example emits one row.
   A replay changes only the run ID: the old grant now skips before encoding.

## Preview a definition, not a capture

[Descriptor](descriptor.mli) stores only the versioned judgment. Keep JSON
record fields in order. Supply a compiled host's binding metadata separately
to [Preview.check](preview.mli), with a typed sample and optional expected
answer. Render the simulated example transiently; never store it as evidence.
The expected value is for the caller, not the illustration or the definition.
A missing event such as `advice_requested` returns `Blocked` with the
required change. Even `Ready` grants no permission to record.

The [installed fixture](../test/eval_consumer/preview_example.ml) runs in
the routine probe above. It retries with the serialized definitions in a
second process. Linking the library requires Yojson, SQLite3 and Unix, not the quest engine.

## Bind a profile

Use [Store.open_profile](store.mli) with the host name, the resolved
profile identity (including any database override), and an absolute path
to a separate file in a private directory. Never derive identity from the
directory alone. Close the handle with `Store.close` in a finalizer.
`Store.define` stores a version once; changing its meaning needs a new
version. This does not activate capture. See the [restart test](../test/eval_consumer/profile_example.ml).

Bind the stored descriptor to compiled `Preview.bindings` before recording.
Call `activate` only with current host authority and the first eligible
commit position. Pause at the first excluded position. Restart recovery
requires both current and original eligibility; missing positions return a
gap. Never repeat the business operation. Delete by opaque family ID across
versions of one Taste; only suppression IDs remain for deleted sources.
Supply a stable event, original position, source family/version and ordered
items with occurrence keys. The host decides which values and spans are
valid. `Store.examples` reads one snapshot. No run, an abstention and an
explicit proposal are distinct. `Store.assess` adds advice, never an answer.

Use `Store.save_expected` with the displayed stamp and current host
validation rules. A label needs no run and grants nothing by itself.
Local reuse and run-scoped export are separate choices. Confirm the exact
preview bytes. Read only the current snapshot's grant; replay keeps the
answer but invalidates permission. Withdrawal advances the review even
when the answer is unchanged. No operation here actually exports data.

For a split, read `Store.projection` and supply the returned boundary
revision and displayed child stamp to `Store.replace_expected`. The host
validates ordered coverage of the same immutable source. Stable span keys
and identical inputs and context preserve a current sibling's own review.
Changed children start fresh. Stale edits require a reload, never a retry
against a guessed revision. New source versions use new events in the same
family. Nothing here calls a delivery hook.

## Native agent protocol

[Agent](agent.mli) encodes one authorized assignment or an empty result.
Keep vocabulary, span and any proposal inside the host's typed payload;
never project owner answers. Supply the compiled answer shape and validation
rule to decode a version-1 suggestion. Reject unauthorized access before
loading work. Only the error code and exit status belong on a failed wire.

After eligibility checks the profile opens one assignment with each new
item or prediction. Older stamps fall out of the current projection.
Schema 7 starts with new writes; migration never enrolls historical data.
Use `Store.next ~authorized` repeatedly. A grader outage is not advice:
leave the assignment open. Project only the permitted item and current
prediction into the host payload. Reads do not reserve or confirm work.

Call `Store.suggest` with a stable submission ID, the assignment ID,
the displayed stamp inside the advice and current authorization. The
schema-8 receipt survives a lost acknowledgement. Changed content conflicts;
another submission for closed work is stale. Deleting the family removes
its receipts. Neither a successful flag nor a routine result saves a label.

## Review one row

Use [Attention](attention.mli) with `Store.triage` on the authorized host.
Group recurring flags and show inability to judge first. Routine samples
expire by age at read time and never count as flags. Only y on the
confirmation screen reaches the save callback. Redirected review refuses
before loading evidence. For a merge pass the adjacent displayed stamp as
`~also` to guard against a concurrent change to that child.

## Offline topic comparison

Freeze one [Compare](compare.mli) row per reviewed or pending message.
Supply versions, the permitted vocabulary and exact source span keys.
Compare topics only on aligned messages. Never call live replay to build
a candidate: the report needs only immutable values, not a store handle.

Pass two versioned callbacks to `Compare.judges` with the same permitted
evidence and fixed proposals. Keep owner answers in the separate reference.
Each callback owns its policy and can report a path of observed steps.
A missing path means no telemetry, not free inference. Inspect failures
separately from known misses, extra flags and disagreements.

## Local topic experiments

Bind text inputs and topic lists with `Store.local`. The host authenticates
policy changes. Capture, review, export, learning, fixed fallback and
owner selection are separate permissions. See [Experiment](experiment.mli).

After review **commits**, schedule `after_review` on a bounded local worker.
Supply at most 256 selected stamps, including pending and excluded rows.
Use the original source version 1 and stable family identity. Attest the
first position at which each exact review and projection was available;
use None for incomplete history. A cutoff includes all ties in training.
Never substitute a later review. New evaluations need fresh later families.

Repeat an identical schedule safely. If the worker died, first establish
that it stopped, then call `resume` with its snapshot ID. There are at most
three worker attempts. Reuse checkpointed parameters and repeat only pure
scoring after an interrupted fit. For abandoned, unconsumed reservations,
list `reservations` and `cancel` by ID. Never free a consumed family.

Use `status` for read-only aggregate results. The host separately calls
`dispatch` with the ready key and a local idempotent sink. Deduplicate by
key durably before returning true. Retry at most twice on interruption
or Retry, never from a status read. Newer work or withdrawal suppresses
stale delivery. Selection is a separate, explicit owner decision; always
use `predict` for a fresh permission check, never cache parameters.

## Optional: compare with Cap

Set `CAP_CHECKOUT` to a local Git repository containing the revision below.
With Git supporting `--no-lazy-fetch` and OCaml packages `yojson` and `sqlite3`:

```sh
dune exec test/eval_consumer/probe.exe -- --cap "$CAP_CHECKOUT"
```

**2026-12-22 UTC** · OCaml 5.3.0 · Dune 3.25.0 · Cap
`220495857581abad01d70d8b537d02ed20e7af3a` · private install
`<prefix>/lib/bp3/taste`. Routine checks passed. Parity also passed:
[Routing](../test/eval_consumer/parity.ml) and Cap agreed on every verdict
and ordered reason below. A `fail` here is an expected grading result.

```text
pending: pending
correct: pass
ignored-tags: pass
empty-tags: fail tags
swapped-routes: fail routes
unmatched: fail unmatched
permuted: pass
combined: fail routes unmatched tags
```

Only pinned `src/{classifier,eval,store}.ml` blobs are read, without replacement
or fetch. No working files, Cap builds, model calls or database access.
Omitted tags are ignored; an empty list requires no tags. Order is immaterial,
but swapping topics between addresses changes the pairs.

This is source compatibility, **not** a rollout. Cap still owns inference,
storage, replay, delivery and permissions. Adoption needs Cap's authorization
for the dependency and any new command (`cap evals` has not shipped), plus
exact prompt and target capture at inference/review time. Skip missing
snapshots rather than rebuilding them from current settings.
