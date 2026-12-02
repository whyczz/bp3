---
node: concepts.1
---

# concepts.1 - typed-concepts-json-and-lint

## TL;DR

Implement a pure OCaml schema-v1 parser and validator for `docs/concepts.json` (`src/quest/concepts.ml`), surface it read-only inside `bp3 config` (`E_INVALID_CONCEPTS` on schema error or repo mismatch; `null` when absent), add `scripts/check-concepts` to `Makefile` `lint:` + `scripts/check-gates`, and author `bp3`'s own `docs/concepts.json`.

## Acceptance gates

Design trace:

```text
$ bp3 config | jq '{repo: .repo_config.repo, lifecycle: .repo_config.lifecycle, concepts_repo: .concepts.repo, terms: (.concepts.terms | length)}'
# -> {"repo":"bp3","lifecycle":"alpha","concepts_repo":"bp3","terms":...}
$ ./scripts/check-concepts                         # -> check-concepts: ok
$ echo '{"version":1,"repo":"bp3","lifecycle":"alpha","summary":"s","terms":[{"name":"q","definition":"d"}]}' > docs/concepts.json
$ bp3 config                                       # -> exit 1, E_INVALID_CONCEPTS (lifecycle belongs in backpack.json)
$ ./scripts/check-concepts                         # -> exit 1, FAIL (forbidden lifecycle key)
```

Runnable goal block:
- **objective:** Provide typed, machine-validated `docs/concepts.json` surfaced via `bp3 config` and `make lint` with zero new top-level CLI verbs.
- **prove by:** `make check-full`; `dune test` (`test_concepts.ml`); `./scripts/check-concepts`; `./test/config.sh`; `./test/check-tiers.sh`.
- **done when:** `make check-full` exits `0`, `bp3 config` returns `bp3`'s populated `docs/concepts.json`, and both OCaml `Concepts.parse_string` and `scripts/check-concepts` reject malformed JSON, duplicate terms/namespaces/invariants, forbidden `lifecycle` keys, and `concepts.repo != backpack.repo` mismatches.

## Diagram

```text
docs/concepts.json (optional)        backpack.json (optional)
        |                                     |
        v                                     v
Concepts.parse_string                  Backpack.load_opt
        |                                     |
        +-----> cross-check repo == repo <----+
                        |
        +---------------+---------------+
        |                               |
        v                               v
  bp3 config JSON                 make lint (scripts/check-concepts)
  { repo_config, concepts }       verified by scripts/check-gates
```

## Pseudocode

```python
@dataclass(frozen=True)
class ConceptTerm:
    name: str                        # unique non-empty
    definition: str                  # non-empty 1-line meaning
    code_ref: str | None = None      # optional repo path / module
    aliases: list[str] = ()          # optional retired/alternate names

@dataclass(frozen=True)
class ConceptNamespace:
    name: str                        # unique non-empty
    path: str                        # repo-relative path
    owns: str                        # responsibility summary

@dataclass(frozen=True)
class ConceptInvariant:
    id: str                          # unique valid slug
    rule: str                        # non-empty invariant statement
    enforced_by: str | None = None   # optional module/script/test

@dataclass(frozen=True)
class ConceptsDoc:
    version: Literal[1]
    repo: str                        # must match backpack.json.repo when present
    summary: str
    terms: list[ConceptTerm]         # non-empty
    namespaces: list[ConceptNamespace]
    invariants: list[ConceptInvariant]

def parse_concepts(raw: str, expected_repo: str | None = None) -> ConceptsDoc | list[str]:
    obj = parse_json(raw)
    if "lifecycle" in obj:
        return ["lifecycle must live in backpack.json, not docs/concepts.json"]
    # validate version == 1, non-empty repo/summary, unique names/ids, non-empty terms
    if expected_repo is not None and obj["repo"] != expected_repo:
        return [f"concepts.repo ({obj['repo']}) does not match backpack.json repo ({expected_repo})"]
    return ConceptsDoc(...)
```

## Tables

| Field | Value |
|---|---|
| Intent | Add pure OCaml `docs/concepts.json` v1 parser, `bp3 config` integration, `scripts/check-concepts` lint gate, and `bp3`'s own `docs/concepts.json`. |
| Kind | `code` |
| Lane | `standard` |
| Output | `src/quest/concepts.ml`, `src/quest/layout.ml`, `src/quest/names.ml`, `src/quest/config.ml`, `scripts/check-concepts`, `Makefile`, `scripts/check-gates`, `docs/concepts.json`, `test/unit/test_concepts.ml`, `test/config.sh`, `test/check-tiers.sh` |
| Acceptance | `make check-full` exits 0; `bp3 config` returns `concepts` (`null` when absent, `E_INVALID_CONCEPTS` when invalid); `scripts/check-concepts` enforced by `scripts/check-gates`. |
| Depends on | `core.1 - backpack-lifecycle-and-init` |

## Prose

- **Single source of truth for `lifecycle`:** `docs/concepts.json` explicitly rejects a `"lifecycle"` key so repo lifecycle can never drift between `backpack.json` and `docs/concepts.json`. `bp3 config` surfaces both side-by-side in one JSON verdict.
- **Zero `CONSTRAINTS.md` additions:** Uses existing OCaml (`stdlib`, `yojson`) and Bash (`posix`, `jq`). No new top-level `bp3` command is added.
- **Makefile & `check-gates` lockstep:** Adding `./scripts/check-concepts` to `Makefile`'s `lint:` target must update `scripts/check-gates` (allowlist) and `test/check-tiers.sh` (step counts + planted drop test) in the same commit so `make check` stays green.
- **Dogfooding in `bp3`:** Author `docs/concepts.json` at the root of `docs/` capturing `bp3`'s real canonical terms (`quest`, `node`, `desk`, `ledger`, `map`, `warden`, `scratchpad`, `lifecycle`, `blast_radius`), OCaml namespaces (`bp3_quest`, `bp3_map`, `bp3_warden`, `bp3_db`, `bp3_repo`, `bp3_ticket`), and core invariants (`ledger-is-truth`, `constraints-signed`, `clean-commits-only`, `cold-grader-verbatim`).
