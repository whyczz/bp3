# readable-blueprints · shadow walk

**Automatically adopted, not owner-signed.** The CLI lens was applied to the original and its sibling contracts. The edited `quest.auto-red-ink.json` replaced `docs/quests/readable-blueprints/quest.json` in the planning draft. All decisions below are shadow decisions. Recover the pre-walk Book from `.bp3/engineering-blueprints/before/readable-blueprints.json` in this desk (SHA-256 `8b6efa40f033b984ef11c7d3bfa4d1bbdb8ae6a51193a693f8fc8d7886bc6670`).

| Slice | Observe | Orient | Decide (shadow) | Act · before → after |
|---|---|---|---|---|
| Shape | Chapter gets an existence callback. | `store.ml:638` can see history; map owns no loader here. | Keep a pure verifier over supplied bytes rather than make Chapter fetch or approve. | Retain split; remove duplicate `quest_spec.ml` research citation. |
| Output | Two nodes may cite one check. | `workload-proof` keys by owning quest/component/check; `integrated-review` needs declared contributors. | Preserve both sets rather than infer contributors from callers. | Generic definitions → pinned keyed projections with separate referrers; `pin.3` tests the union. |
| Inputs | Optional fields can hide malformed declarations. | `json_decode.ml` treats null as omission; `quest_spec.ml:360,452,605` shares design parsing with Maps and nodes. | Preserve omission, not explicit null or duplicate containers. Avoid closing unrelated legacy fields. | `book.1` adds outer duplicate/null negatives and placement checks; `skills.1` pairs snapshot and pin in planning. |
| Data | Check names recur; contributor IDs are existing Book addresses. | `store.ml:6` slug rules differ from the snapshot grammar. | Use exact Book IDs for addresses, not the stricter new component grammar. | Universal ID rule → separate grammars, local ID validation; defer cross-quest ancestry to integration. |
| State | A parsed Book may never run Chapter. | `red_ink_io.ml:216–270` runs Chapter; lookup consumes parsed bytes. | Require both axes per pinned node rather than let a fully rated sibling cover a gap. | Chapter-only ambiguity → shared effective check at Chapter and resolution; `risk.1` exercises both planning paths. |
| Functions | A helper named SHA-256 exists. | `red_ink_io.ml:50` uses `Digest.string`; workload proof needs exact bytes. | Share one real SHA-256 primitive rather than reuse the misleading helper or add a library. | Anonymous hashing → `Blueprint.sha256`; retain fixed vectors and opaque verification. |
| Names | `node` can mean a display label or an ID. | The map verifies contributor ancestry; `quest_spec.ml:875` searches IDs. | Use full IDs, not labels or another alias. | Clarify the resolver boundary; keep all slugs and v1. |
| Concepts | A valid replacement can loosen a budget. | `pin.4` already separates validity and review; the map forbids self-certification. | Require independent review rather than approve by rehash or wait for future grade tooling. | Make review-required distinct from changed scopes; spell out current receipt versus static traces. Keep split-or-justify in both skills even if `pass.ml:145` skips entry. |

**Unsettled owner questions:** none for this Book. **Future authorization:** no new CLI or dependency here. Re-review changed obligations against independent evidence; no baseline means full review, not approval. The later `bp3 code` signoff belongs to 2.1. Map completion remains full gate → fresh adversarial review last → optional learning, no wait. Explicit pause and release authorization are separate.

## Proposed experiments · not run

| Intent | Inspect | Fails if | Depends on |
|---|---|---|---|
| Prove identity and scope | `test_quest_spec` vectors, two-node union, 100→10000 comparison | LF mutation verifies, check collapses across components, referrers replace contributors or v2 inherits approval | `pin.1–4`, `book.1`; independent baseline |
| Detect bypass without breaking old Books | `test_chapter`, `test_map`, `test/red-ink.sh` findings and original bytes | Null/duplicate binding or one unrated pinned node passes, failed finish changes original, or legacy help needs a pin | `book.1`, `risk.1`; scratch Book |
| Prove a readable split | `test/pass.sh` brief and worked decisions for query/help versus type/constructors | Skipped entry removes the question, independent help stays bundled or a line count forces a nonbuilding split | `plan.1`, `skills.1–2`; existing gates |
