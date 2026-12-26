# Shared evals: read this first

**Proposed, not installed.** Start with the signature below. The plan is to let an app supply its own OCaml types and get the same grading, review and export behavior without running another service.

| Where | Spelling | Why |
|---|---|---|
| Source in the bp3 checkout | `evals/evals.mli` | Read the public contract before the implementation. |
| Dune package | `bp3` | Owns the installable library, not the private quest engine. |
| Consumer's `dune` | `(libraries bp3.evals)` | Dot, not slash. Add alongside the app's existing libraries. |
| OCaml | `Bp3.Evals.Make (Routing)` | Give the engine a module containing domain types and comparison rules. |
| Future Cap command | `cap evals` | App-owned. Today Cap ships `cap eval tui`. |

## Read the interface first

A `.mli` file is the public **interface**: what a caller can name and what types
it must supply. Its matching `.ml` file is the **implementation**. OCaml checks
the implementation against the interface and hides definitions the interface
leaves out. Without a `.mli`, OCaml normally infers the interface, which can
expose helpers by accident.

For each public module, work in this order:

1. **Write the `.mli`.** Name the types, operations, errors and effects. Explain
   promises the types cannot enforce, such as which observation a save checks.
2. **Write a caller and tests.** Can a reader use the module without opening the
   `.ml`? Show one ordinary call and one edge case. A type alone cannot tell
   you whether an empty tag list means “ignore tags”.
3. **Implement the `.ml`.** Keep helpers private. A refactor that leaves the
   contract intact should require no edits in Cap.

## Scoring contract: `evals/evals.mli`

A **functor** takes a module and returns a module. Here `Make` takes the app's
types and comparison rule, then returns a scorer specialized to that app.
This is the scoring part of the planned interface; comparison comes later.

```ocaml
type 'difference verdict =
  | Pending
  | Pass
  | Fail of 'difference * 'difference list

module type Domain = sig
  type prediction
  type answer
  type difference

  val differences : prediction -> answer -> difference list
end

module Make (D : Domain) : sig
  val score : D.prediction -> D.answer option -> D.difference verdict
end
```

Read `val score` left to right: give it a prediction, then an optional answer,
and get a verdict containing the domain’s own differences.

A **prediction** is what the model did. An **answer** is what the reviewer wants.
They need not be the same type. A missing answer means pending. An empty list
of differences means pass. A failure has a first difference and any others;
the type cannot represent a failure with zero reasons.

### What stays private in `evals/evals.ml`

The implementation can use a helper to turn differences into a verdict.
Here is the part after the shared type and module type declarations:

```ocaml
let verdict_of_differences = function
  | [] -> Pass
  | first :: rest -> Fail (first, rest)

module Make (D : Domain) = struct
  let score prediction = function
    | None -> Pending
    | Some answer -> verdict_of_differences (D.differences prediction answer)
end
```

In the first node (`case.1`), `score` is the only public function on the
resulting module. `case.2` adds `compare` for two runs against one reviewed
answer. Neither node exposes the helper. A caller trying to use
`Bp3.Evals.verdict_of_differences` gets an unbound value error. Changing
that helper is our business; changing `score` is also the caller's business.

### What Cap writes

With its own `Routing` module, prediction and expected answer in scope:

```ocaml
module Routing_eval = Bp3.Evals.Make (Routing)
let verdict = Routing_eval.score prediction (Some expected)
```

For Cap, `tags = None` means don't grade tags. `Some []` means expect no tags.
Swapping two topics between mailboxes is a failure even when both sets of
names still match. Those rules belong in Routing, never in bp3.

## Follow one correction

1. Cap saves note **c1** and prediction **r1** in its existing store. No reviewed answer yet: **Pending**.
2. You change *plan* to *lift* in the editor. Cap checks the displayed run and revision, then saves the answer. **r1 fails**. No mail or training.
3. Cap replays c1. A matching **r2 passes**. The report counts one case. The old run is still inspectable. A stale screen cannot grade r1.
4. Only an explicit grant on the current evidence can produce a local training row. Replaying or editing never carries a grant forward. No prompt snapshot? Skip rather than reconstruct history from today's configuration.

## Read by task

| Question | Book | Planned entry point |
|---|---|---|
| How do I implement a domain or compare runs? | [Cases](../../quests/2026-12-19-eval-cases/quest.json) | `evals/evals.mli` |
| How does a reviewer change an answer? | [Review](../../quests/2026-12-19-eval-review/quest.json) | `evals/review.mli` |
| Which examples can leave the app? | [Export](../../quests/2026-12-19-eval-export/quest.json) | `evals/export.mli` |
| How do I install and prove it? | [Consumer](../../quests/2026-12-19-eval-consumer/quest.json) | `evals/README.md` |

Production routing, database access, inference, command names, delivery and permission storage stay in the app. The shared library owns no SQL schema, network call, shell command or CLI. JSON is a file or storage format, not the interface between modules.

## What was tested during planning

A disposable OCaml 5.3 / Dune 3.25 project, Dune language 3.0, used the signature above with a small scoring implementation. Adding `(package (name bp3))` to the project and the following library stanza worked alongside bp3's existing `src/`:

```lisp
(library
 (name bp3)
 (public_name bp3.evals))
```

A separate project linked the temporary install against unmodified Cap `2204958` sources (`classifier.ml`, `eval.ml`, `store.ml`). Four checks passed: pending, ignored tags, exact tags and swapped routes. No real notes, classifier inference, CLI or database writes. This proves packaging and type compatibility for the scoring slice only, not a shipped integration.

[Map](map.json) · [Decision record](auto-red-ink-record.md)
