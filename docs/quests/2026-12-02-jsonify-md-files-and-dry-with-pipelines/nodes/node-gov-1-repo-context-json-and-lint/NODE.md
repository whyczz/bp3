---
node: gov.1
---

# gov.1 - repo-context-json-and-lint

TL;DR
Implement pure OCaml `Governance` (`src/quest/governance.ml`) for the unified Repo Book **`context.json`** (`chapters: { terms, rules, grading, claims }`) with shared `Rule` shape, pure 90-day `stale_context_claims`, and JSON section-level `E_PROTECTED_FILE` guard (`context_diff_violations`: locks `chapters.rules` & `chapters.grading`, keeps `chapters.terms` & `chapters.claims` writable, wired into `handoff`); switch `scripts/check-constraints` to `jq` over `context.json` (legacy `CONSTRAINTS.md` fallback, zero `scripts/check-gates` edit); migrate bp3's `CONSTRAINTS.md`, `CONTEXT.md`, `GRADING.md`, and `docs/concepts.json` into ONE root `context.json`.

## Acceptance gates

Design trace:

```text
$ ./scripts/check-constraints  # reads context.json#chapters.rules + validates all 4 chapters -> exit 0
$ jq '.chapters.rules.signoffs = []' context.json > t && mv t context.json && ./scripts/check-constraints -> exit 1
$ jq '.chapters.claims.claims[0].checked = "2020-01-01"' context.json > t && mv t context.json && ./scripts/check-constraints -> exit 0 (no wall-clock CI time-bomb)
handoff touching context.json#chapters.terms or chapters.claims -> OK
handoff touching context.json#chapters.rules or chapters.grading (no --allow-protected) -> E_PROTECTED_FILE
```

Runnable goal block:
- **objective:** Consolidate `CONSTRAINTS.md`, `CONTEXT.md`, `GRADING.md`, and `docs/concepts.json` into ONE validated root `context.json` (`chapters: { terms, rules, grading, claims }`) with section-level `E_PROTECTED_FILE` enforcement on `chapters.rules` and `chapters.grading`, `jq`-backed `scripts/check-constraints` (with legacy `CONSTRAINTS.md` fallback), and zero edits to `scripts/check-gates`.
- **prove by:** `make check` (`test_governance.ml` covering `context.json` parsing across all 4 chapters, shared `Rule` shape, empty `signoffs[]` rejection, duplicate term/claim ID & date validation, 90-day `stale_context_claims` boundary math, grading Brief rendering, `context_diff_violations` allowing `terms`/`claims` edits and refusing `rules`/`grading` edits, QCheck2 round-trip; `scripts/check-gates` unchanged; `shellcheck` clean); `bash test/check-constraints.sh` (all existing file/interpreter/library/Brewfile assertions pass on `context.json#chapters.rules` AND legacy `CONSTRAINTS.md` fallback; empty `signoffs[]`, bad `claims` date/duplicate ID, repo mismatch vs `backpack.json`, and bad `grading` chapter fail exit 1; >90d `checked` date passes lint cleanly); `bash test/g.sh` (`handoff` editing `context.json#chapters.terms`/`claims` succeeds; editing `chapters.rules`/`grading` refuses `E_PROTECTED_FILE` unless `--allow-protected`).
- **done when:** `make check`, `test/check-constraints.sh`, and `test/g.sh` pass green, ONE root `context.json` replaces `CONSTRAINTS.md`/`CONTEXT.md`/`GRADING.md`/`docs/concepts.json` with all historical sign-offs, claims, lessons, and terms preserved verbatim, and `scripts/check-gates` requires zero edits.

## Diagram

```text
  context.json (ONE Repo Book at root alongside backpack.json)
    |-- chapters.terms    (writable: terms[], namespaces[], invariants[])
    |-- chapters.claims   (writable: refresh_days=90, dossier, claims[], lessons[] -> stale_context_claims)
    |-- chapters.rules    (LOCKED: languages[], data, surfaces, rules[], signoffs[] -> scripts/check-constraints)
    |-- chapters.grading  (LOCKED: gate, severity_policy, rules[] -> Brief.render)

  handoff diff guard (Governance.context_diff_violations):
    before.chapters.{rules,grading} != after.chapters.{rules,grading}  --> E_PROTECTED_FILE (unless --allow-protected)
    only chapters.{terms,claims} changed                               --> OK
```

## Pseudocode

```python
@dataclass(frozen=True)
class Rule:                                       # shared Rule shape across chapters.rules & chapters.grading
    id: str
    severity: Literal["critical", "major", "minor"]
    scope: Literal["stack", "design", "code", "grade", "release"]
    enforcement: Literal["deterministic", "grader", "owner_signoff"]
    text: str
    owner_class: bool = False

def context_diff_violations(before_raw: str | None, after_raw: str | None) -> list[str]:
    b, a = parse_json(before_raw), parse_json(after_raw)
    bad = []
    if b.chapters.rules != a.chapters.rules:
        bad.append("context.json#chapters.rules")
    if b.chapters.grading != a.chapters.grading:
        bad.append("context.json#chapters.grading")
    return bad
```

## Tables

| Field | Value |
|---|---|
| Intent | Build `src/quest/governance.ml` for unified `context.json`, wire section-level `E_PROTECTED_FILE`, migrate `scripts/check-constraints`, and replace bp3's 4 root/docs governance files with ONE `context.json`. |
| Kind | `code` |
| Lane | `standard` |
| Output | `src/quest/governance.ml`, `src/quest/main.ml`, `scripts/check-constraints`, `context.json`, `test/suites.tsv`, `test/unit/test_governance.ml`, `test/check-constraints.sh`, `test/g.sh` (removing `CONSTRAINTS.md`, `CONTEXT.md`, `GRADING.md`, `docs/concepts.json`) |
| Depends on | `schema.1 - quest-json-and-icebox-core` |

## Prose

- Preserves all 10 historical `CONSTRAINTS.md` Sign-off log rows verbatim in `context.json#chapters.rules.signoffs[]` plus the owner's migration sign-off quote; preserves every sourced claim & bp3 lesson from `CONTEXT.md` verbatim in `chapters.claims`; migrates all `docs/concepts.json` terms/namespaces/invariants into `chapters.terms`.
- If `scripts/check-concepts` was added by prerequisite `2026-12-02-lifecycle-and-concepts`, `gov.1` keeps `scripts/check-concepts` passing cleanly when `docs/concepts.json` is absent (reading `context.json#chapters.terms` when present, falling back to `docs/concepts.json` for older host repos) so `scripts/check-gates` stays 100% green without churn.
- `handoff` requires `--allow-protected` because this node intentionally replaces `CONSTRAINTS.md`/`GRADING.md` with `context.json`.
