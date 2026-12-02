---
node: manifest.1
---

# manifest.1 - backpack-json-migration

## TL;DR

Replace `backpack.toml` with `backpack.json` (`Layout.manifest_file = "backpack.json"`), rewrite `src/quest/backpack.ml` from a 257-line hand-rolled TOML parser to clean `Yojson.Safe` (~80 lines), replace `scripts/receipt`'s awk TOML parser with 1-line `jq`, migrate `bp3`'s own root manifest from `backpack.toml` to `backpack.json`, and update OCaml/shell test fixtures so `make check-full` stays 100% green.

## Acceptance gates

Design trace:

```text
$ test -f backpack.json && test ! -e backpack.toml   # -> exit 0
$ bp3 config | jq '{ok: .ok, repo: .repo_config.repo, gate: .repo_config.grade.gate}'
# -> {"ok":true,"repo":"bp3","gate":"make check-full"}
$ ./scripts/receipt --dry-run                        # reads .grade.gate via jq from backpack.json
$ make check-full                                    # -> exit 0 (all unit + QCheck2 + fixture suites green)
```

Runnable goal block:
- **objective:** Migrate the repo manifest from `backpack.toml` to `backpack.json` using `Yojson.Safe` + `jq`, removing the hand-rolled TOML parsers while keeping every gate green.
- **prove by:** `make check-full`; `dune test` (`test_backpack.ml` QCheck2 JSON round-trip + invalid JSON/unknown-key/type rejections, `test_brief.ml`, `test_warden.ml`, `test_hooks.ml`); `./test/config.sh`; `./test/install.sh`; `./test/receipt.sh`; `./test/warden.sh`; `./test/hooks.sh`; `./test/g.sh`; `./test/map.sh`; `./test/release-door.sh`; `./test/release-sync.sh`; `./test/skills.sh`.
- **done when:** `make check-full` exits `0`, `backpack.toml` is replaced by `backpack.json` at repo root, `src/quest/backpack.ml` parses/renders strictly with `Yojson.Safe`, and `scripts/receipt` reads `.grade.gate` with `jq`.

## Diagram

```text
backpack.json (root manifest, JSON v1)
   |
   +--> src/quest/backpack.ml  (Yojson.Safe parse/validate/render; ~80 LOC, zero TOML parser)
   +--> scripts/receipt        (jq -r '.grade.gate // empty' backpack.json)
   +--> src/quest/brief.ml     (Repo gate (backpack.json): ...)
   +--> src/quest/hooks.ml     (dormancy & cwd re-root checks backpack.json)
   +--> src/warden/warden.ml   (missing_repo_config -> evidence_ref: "repo:backpack.json")
```

## Pseudocode

```python
@dataclass(frozen=True)
class BackpackManifest:
    version: Literal[1]
    repo: str
    grade_gate: str | None = None          # grade.gate
    warden_grade_wall_s: int | None = None # warden.grade_wall_s (> 0)
    release_target: str | None = None      # release.target

def parse_backpack_json(raw: str) -> BackpackManifest | Error:
    obj = Yojson.from_string(raw)          # rejects malformed JSON, non-object, unknown keys
    # validate version == 1, non-empty slug repo, optional grade/warden/release objects
    return BackpackManifest(...)
```

## Tables

| Field | Value |
|---|---|
| Intent | Migrate `backpack.toml` -> `backpack.json` across OCaml engine, `scripts/receipt`, root manifest, and test fixtures. |
| Kind | `code` |
| Lane | `standard` |
| Output | `src/quest/layout.ml`, `src/quest/backpack.ml`, `src/quest/brief.ml`, `src/quest/hooks.ml`, `src/warden/warden.ml`, `scripts/receipt`, `backpack.json` (replacing `backpack.toml`), `test/unit/test_{backpack,brief,warden,hooks}.ml`, updated shell fixtures (`test/*.sh`) |
| Acceptance | `make check-full` exits 0; `backpack.json` replaces `backpack.toml`; zero hand-rolled TOML parsing remains in `src/` or `scripts/receipt`. |
| Depends on | none |

## Prose

- **Why alpha makes this cheap (owner 2026-12-02):** `bp3` is in `alpha` and `backpack.toml` was the sole `.toml` file in the entire repository. Unifying on JSON (`backpack.json`, `docs/concepts.json`, `map.json`, `quest.json`) deletes ~180 lines of custom TOML parsing in OCaml plus a second awk TOML parser in `scripts/receipt`, and prepares the manifest cleanly for nested objects like feature flags later.
- **No `CONSTRAINTS.md` edit:** Leaves `.toml` in `CONSTRAINTS.md` (`data ext`) untouched so this node needs no `CONSTRAINTS.md` sign-off or `--allow-protected` (`test/check-constraints.sh` stays green as-is; `.toml` can be pruned later in a tiny owner-signed commit if desired).
- **Skill-node boundary (Step 6.6):** `skills/*/SKILL.md` edits ride in dedicated node `skills.1`. To keep `make check-full` green in this node without editing `skills/` inline, `manifest.1` updates `test/skills.sh` line 20 (`test -f "$repo/backpack.json"`) while leaving `test/skills.sh` line 28 (`grep backpack.toml` on `skills/$core/SKILL.md`) intact until `skills.1` updates all skills and line 28 together.
- **Strict JSON validation:** `Backpack.parse` rejects unknown top-level keys, unknown sub-keys inside `grade`/`warden`/`release`, non-object root, unsupported `version`, whitespace in `repo`/`release.target`, empty `grade.gate`, and `warden.grade_wall_s <= 0`. `Backpack.render` formats compact, human-readable JSON (`<= 15` lines verified by QCheck2).
