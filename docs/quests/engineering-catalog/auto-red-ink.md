# engineering-catalog · shadow walk

**Automatically adopted, not owner-signed.** The CLI lens was applied to the original and its sibling contracts. The edited `quest.auto-red-ink.json` replaced `docs/quests/engineering-catalog/quest.json` in the planning draft. All decisions below are shadow decisions. Recover the pre-walk Book from `.bp3/engineering-blueprints/before/engineering-catalog.json` in this desk (SHA-256 `bf265c0d61611fb4346f3ca4f7f06bc7aea4b38ae246cfd341ee1d894407db5f`).

| Slice | Observe | Orient | Decide (shadow) | Act |
|---|---|---|---|---|
| Shape | Map 1.1 owns one module, OUnit and its registration. | CLI and OCaml vary independently; 2.2 has no catalog dependency. | Compose facets, not a language × interface matrix. | Keep pure reads; no telemetry, policy or execution. |
| Output | `code-lookup` contract lists pack versions even on a miss. | Filtering can erase every hit, not change the build. | Full validated inventory, not versions reconstructed from hits. | `contract.outputs`: unspecified provenance on select → same entry, pack ID and version as find; lookup projects scope and summaries. |
| Inputs | Legacy Books can lack facets; lookup still owes acceptance. | A scoped absence is not an unrestricted query. | `Facets []` over fallback to `All`; unknown facets remain gaps. | Keep selector; caller reports metadata absence per component. |
| Data | Pack ID joins to `readable-blueprints` facets. | `Store.valid_slug` accepts `a--b` and `a-`; the snapshot grammar does not. | Exact kebab grammar over generic slug validation. | `data_models`, catalog.1: informal IDs → shared pattern and two negative cases. |
| State | `catalog.2` and `.3` touch both files. | Published examples need the selector. | Serial dependency over concurrent authors; immutable reads over cached recommendations. | Keep `.1 → .2 → .3`. Wave 2 appends to `test/unit/dune`, not a competing wave-1 edit. |
| Functions | `code-lookup` joins components after one union query. | A hit can have multiple contributing nodes. | One hit per entry plus caller-side join, not cloned rows. | catalog.2: ordinary scope assertions → also test unrestricted kind, zero-hit inventory and exact find/select parity. |
| Names | Map exit-9 separates lookup from `reference`. | `show` takes an ID; `read` takes a node. | Keep four subjects, not a fifth lookup kind. | Retain eight v1 IDs and no aliases here. |
| Concepts | `cli-scan` suggests competing writes. | `src/quest/brief.ml:43–53` limits static roles to inspection. | Same advice for all, not the same permission to run it. | Keep probes inert; correctness alone runs the detached receipt. |

**Unsettled here:** none. **Future authorization:** map unlock is scheduling only. `code-lookup` needs its human `/teach` decision and dated owner words in `context.json` before implementing `bp3 code`; no stack change in 1.1. Use current gates and independent evidence, not a future lookup or grader, to bootstrap.

**Proposed experiments** (targets absent today, not run):

- Prove identity survives filtering. After catalog.1–.3 run `dune exec --root . test/unit/test_engineering_catalog.exe`; inspect OUnit assertions for both v1 packs, `[cli-exits]` + gap `rust` on mixed testing, and unchanged `ocaml-layout` detail after zero hits. Fail on lost version, duplicate hit, wrong reason or changed detail.
- Prove projection cannot waive checks. After signed lookup and blueprint resolution run `./test/code-lookup.sh` on its no-Make queue fixture. Compare JSON before/after filtering and outside-scope show. Fail if the inventory or required checks shrink, detail leaks into list, a host gate runs or a missing ID succeeds.
