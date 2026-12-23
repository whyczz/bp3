# bp3.taste — review record

**Ship the library. Learn from the apps.** The five bp3 waves are the map. Cap, Dewey and esc3 have named follow-up plans, not prerequisite installations. A shared defect goes back to bp3 as a versioned, synthetic failing case. The originating app rechecks the fix. Host-specific judgment stays local.

## Authority and recovery

The interactive review recorded ten owner approvals through Plan under `bp3-learn`. The owner requested automatic continuation. `bp3 red-ink finish bp3-learn` adopted the reviewed draft, then the approved name change moved it to [bp3-taste/map.json](map.json). Only the map ID and README reference changed during that move. No release, downstream work, new surface or shadow decision is authorized by automatic adoption.

- Original: `docs/maps/bp3-learn/map.json`. Review copy: `docs/maps/bp3-learn/map.red-ink.json` (consumed on finish).
- Local recovery directory: `/tmp/bp3-desks/bp3-3951d199/drafts/taste-recovery.eUu4WA/`. `map.json` is the original proposal; `map.red-ink.json` and `README.md` precede the automatic edits; `pre-finish.json` is the reviewed book immediately before adoption. These are local snapshots, not portable backups.
- Original SHA-256: `2ebeb29b8d81395e7fb031f1eb696df0c1599805d89245335a6fdabc843940e4`. Final map graph digest: `e2907acb1876be85307bb2660a7c83e5`.

## Automatic walk — shadow decisions, not owner quotes

CLI and terminal UI lenses. The owner decisions in `chapters.decisions` constrain this pass. The two independent exit rounds returned fix-first findings, not a certification. `chapters.red_chair.findings` entries `taste-9` through `taste-29` record the evidence and required fixes. All 13 major findings have named concern nodes in the relevant wave summaries. Carry these into the host-independent Quest Books when framing them. The eight minor findings have design dispositions. These are test requirements, not passing tests.

| Slice | Before / tension | Decision and deciding evidence |
|---|---|---|
| Shape | App installs as product acceptance vs library as deliverable | Owner clarified the library is the product. Keep feedback loops; no remote dependency in the local release DAG. Read-only status cannot run training. |
| Output | One composite learning status; Cap fields in every response | Return independent authorization, execution and freshness facts. Keep host-specific content in the payload. A stale result can coexist with a running job; Dewey has no transcript. |
| Inputs | Retrying a suggestion could write twice; interactive pipes unspecified | Require a scoped submission ID and stamp. Return the same receipt only for the same authorized request. Refuse pipes before interactive access. See `evals/review.mli` and findings 11, 16, 21. |
| Data | Demonstration values in definitions; split metadata in every assessment | Keep only type descriptions in the definition. Supply example values to preview. Bind assessments to displayed evidence, not a Cap-only field. Findings 13–14. |
| State | Paused events could be recovered; workers could strand assignments; a withdrawn candidate could stay live | Recover only proven eligible commits. Make `next` non-exclusive and close once atomically. Check grants at publication, promotion and subsequent use. No unauthorized fallback. Findings 10, 20–22. |
| Functions | Offline comparison could invoke live replay; funnel reporting implied an executor | `Replay_expected` mutates the run and clears permission (`evals/review.mli`). Offline compare is read-only. Derive funnel counts from traces of interchangeable judges. No production cascade engine. |
| Layout | Installed consumer allowlist could lag later modules | Update it in the same change as installed interfaces and rerun the external consumer. `test/eval_consumer/probe.ml` checks exact interfaces. |
| Names | An ambiguous lookup error without an ambiguous address | Split the qualified Taste at the final dot, require an exact provider and reject malformed targets. No alias or guessing. |
| Concepts | Duplicate definitions, authoring advice and speculative backends | Keep terms in Names, runtime transitions in State and the coaching example in preview. The judge interface needs no trainer catalog. |
| Plan | `make check-full` alone could miss the installed Cap rehearsal | `test/suites.tsv` invokes routine mode. Mandate the separate pinned check below before wave 4. |

Constraints pass: the current Repo Book signs `bp3.evals`, not its replacement or a new CLI. Waves 1 and 5 retain upstream human gates. Common-sense pass: registry metadata is discovery, not execution authority. No guarantee of model accuracy, cost or availability comes from a harness claim. No additional stack is assumed.

## Proposed experiments and acceptance

These are future implementation gates. Each wave depends on the previous wave; wave 1 follows the landed external evaluation consumer. Inspect ordinary cases and invariants rather than a single green example.

| Wave | First result missing today | Proof required before proceeding |
|---|---|---|
| 1. Types | Installed `Bp3.Taste` and typed preview | Build a caller against the isolated install; reject mismatched types. An unbound coaching event returns a dry-run gap without storing a sample. Vary example values without changing the descriptor. |
| 2. Local reviews | Profile-specific recording before prediction | Commit, pause, resume, restart, split one sibling, delete. Recover only eligible events. Across retries and profile switches, no duplication, cross-profile visibility or inherited grant. |
| 3. Compare topics | Agent receipts and a full memo rehearsal | Race two submissions, lose an acknowledgement and repeat comparison. One accepted assessment; no comparison mutations. Run the pinned gate below, including all eight legacy parity cases and the new split/correct/restart trace. |
| 4. Experiments | Revocation-safe local comparison | Use disjoint memo families; account for every exclusion and abstention. Revoke with a second SQLite connection before publish, before promotion and after promotion. No invalid candidate serves a subsequent request. |
| 5. Provider routing | Two installed fixtures reachable through `bp3 taste` | Confirm native/routed agreement, no launches on list, partial availability, exact target errors and terminal restoration on cancellation. Check three planned handoffs, not downstream installations. |

Wave 3 runs `dune exec test/eval_consumer/probe.exe -- --cap "$CAP_CHECKOUT"` using Cap `220495857581abad01d70d8b537d02ed20e7af3a`. Missing checkout, pin, memo trace or parity evidence fails the gate. The fixture supplies the new capture and judge hooks; the pinned source is not claimed to ship them.

## Unsettled and deliberately deferred

- **Public surfaces:** approve the library replacement before wave 1 and the CLI addition before wave 5, or keep the corresponding wave blocked. Neither is signed by this review.
- **Real judge authorization:** the host may authorize a specific processing path or leave assessments pending. Recording never authorizes remote inference. Exact host setup and any existing `cap eval` transition belong to the separate Cap quest.
- **Future judges:** retain one live binding until comparable data supports another. No threshold search or model catalog yet. `esc3.coach` is a preview example, not an additional launch requirement. No matching Taste design was found in the icebox scan.

## Warden handoff

Pre-rename map audit: 44 human interactions (28 inputs, 16 selections), one session. Six findings: two reflection pauses (Shape and Plan), two unverified approval matches, one baseline rewrite and one long session. Both pauses were resolved with owner direction. The session-scoped human log contains the exact Shape and Plan approvals at steps 791 and 988. This cross-check does not erase the Warden findings.

1. Bind approvals to the originating session step as well as text, so the verifier can distinguish missing evidence from a matching failure.
2. Separate the release gate from downstream feedback in the opening diagram; it cost a Plan pivot here.
3. Hand off a compact slice summary at each approval rather than replaying the whole review.
