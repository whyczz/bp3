---
node: spec.1
---

# spec.1 - quest-map-lifecycle-blast-radius-and-brief

## TL;DR

Add optional `lifecycle` overrides to `quest.json` and `map.json`, typed `blast_radius` to `quest.json`, deterministic `quest > map > repo` lifecycle resolution with zero defaults (`E_LIFECYCLE_MISSING` / `E_AMBIGUOUS_MAP`), stage-gated `blast_radius` enforcement in `bp3 q c --file`, `bp3 map check`, and forward-only `scripts/check-bump` (`date > 2026-12-02`), and surface effective lifecycle, `blast_radius`, and `docs/concepts.json` in `bp3 q brief` and `bp3 map r|wave|diagram`.

## Acceptance gates

Design trace:

```text
# Precedence & stage-gated blast_radius
$ bp3 q c --file beta-no-br.json          # beta repo -> exit 1, E_INVALID_SPEC (blast_radius required for lifecycle beta)
$ bp3 q c --file prod-no-rollback.json    # prod repo -> exit 1, E_INVALID_SPEC (blast_radius.rollback required for lifecycle prod)
$ bp3 q c --file alpha-override.json      # quest.lifecycle="alpha" in prod repo -> exit 0 (blast_radius skipped)
$ bp3 q c --file map-alpha-quest.json     # quest in alpha map inside prod repo -> exit 0 (effective_lifecycle="alpha", source="map")
$ bp3 q c --file unresolved.json          # no backpack.toml, no map/quest lifecycle -> exit 1, E_LIFECYCLE_MISSING

# Deterministic cold brief (read strictly from bound commit)
$ bp3 q <q> n <n> brief | grep -E 'Lifecycle:|Blast radius:|docs/concepts.json'
# -> Lifecycle: beta (source: repo) — ...
# -> Blast radius: surfaces=...; backwards_compat=...
# -> - CLAUDE.md, AGENTS.md, CONSTRAINTS.md, docs/concepts.json

# Map rollups & check
$ bp3 map r --format json | jq '{lifecycle: .effective_lifecycle, source: .lifecycle_source}'
$ bp3 map check                           # fails E_INVALID_SPEC if a beta/prod quest lacks required blast_radius
```

Runnable goal block:
- **objective:** Resolve effective lifecycle (`quest > map > repo`) with zero defaults, enforce stage-appropriate `blast_radius` on quest creation, map check, and forward-only lint, and surface lifecycle, `blast_radius`, and `docs/concepts.json` in deterministic cold briefs and map rollups.
- **prove by:** `make check-full`; `dune test` (`test_quest_spec.ml`, `test_brief.ml` including `Brief.is_verbatim` determinism, `test_map.ml`); `./test/g.sh`; `./test/map.sh`; `./test/release.sh`.
- **done when:** `make check-full` exits `0`, historical landed `quest.json` files still parse cleanly, new `beta`/`prod` quests without required `blast_radius` fail `bp3 q c --file` and `bp3 map check`, and `Brief.is_verbatim` remains 100% deterministic from the bound commit tree.

## Diagram

```text
quest.json.lifecycle ──(Some)──> (stage, "quest")
        | None
        v
enclosing map.json.lifecycle ──(Some)──> (stage, "map")   [>1 conflicting non-canceled maps -> E_AMBIGUOUS_MAP]
        | None
        v
backpack.toml.lifecycle ──(Some)──> (stage, "repo")
        | None
        v
     Unresolved ──> bp3 q c --file / map check: E_LIFECYCLE_MISSING
                ──> read-only map r / brief:    null + W_NO_REPO_CONFIG (never guessed)

validate_for_lifecycle(stage, spec.blast_radius):
  Alpha -> Ok ()
  Beta  -> require non-empty surfaces & non-empty backwards_compat
  Prod  -> require non-empty surfaces & non-empty backwards_compat & non-empty rollback
```

## Pseudocode

```python
@dataclass(frozen=True)
class BlastRadius:
    surfaces: list[str]
    backwards_compat: str
    rollback: str | None = None

LifecycleSource = Literal["quest", "map", "repo"]

def resolve_lifecycle(
    quest_lc: Lifecycle | None,
    map_lcs: list[tuple[str, Lifecycle | None]],   # non-canceled maps containing quest (prefer active)
    repo_lc: Lifecycle | None,
) -> tuple[Lifecycle, LifecycleSource] | None | AmbiguousError:
    if quest_lc is not None:
        return (quest_lc, "quest")
    chosen_map_lc = select_enclosing_map_lifecycle(map_lcs)  # Error if conflicting non-canceled maps
    if chosen_map_lc is not None:
        return (chosen_map_lc, "map")
    if repo_lc is not None:
        return (repo_lc, "repo")
    return None

def validate_for_lifecycle(lc: Lifecycle | None, br: BlastRadius | None) -> list[str]:
    if lc is None:
        return ["explicit lifecycle required in quest.json, enclosing map.json, or backpack.toml"]
    if lc == "alpha":
        return []
    if br is None:
        return [f"blast_radius is required for lifecycle {lc}"]
    errs = []
    if not br.surfaces:
        errs.append("blast_radius.surfaces must be non-empty")
    if not br.backwards_compat.strip():
        errs.append("blast_radius.backwards_compat must be non-empty")
    if lc == "prod" and (br.rollback is None or not br.rollback.strip()):
        errs.append("blast_radius.rollback is required for lifecycle prod")
    return errs
```

## Tables

| Field | Value |
|---|---|
| Intent | Wire scoped lifecycle (`quest > map > repo`), typed `blast_radius`, deterministic cold briefs, map rollups/checks, and forward-only `check-bump`. |
| Kind | `code` |
| Lane | `standard` |
| Output | `src/quest/quest_spec.ml`, `src/quest/brief.ml`, `src/quest/main.ml`, `src/quest/names.ml`, `src/map/quest_map.ml`, `src/map/quest_map_io.ml`, `scripts/check-bump`, `test/unit/{test_quest_spec,test_brief,test_map}.ml`, `test/{g,map,release}.sh` |
| Acceptance | `make check-full` exits 0; stage-gated `blast_radius` enforced cleanly; historical `quest.json` still parses; `Brief.is_verbatim` stays deterministic. |
| Depends on | `concepts.1 - typed-concepts-json-and-lint` |

## Prose

- **Historical compatibility:** `Quest_spec.parse_string` parses `lifecycle` and `blast_radius` as optional fields (validating their shape whenever present), so already-landed `quest.json` files never break. `Quest_spec.validate_for_lifecycle` enforces the stage rules at `bp3 q c --file`, `bp3 map check`, and forward-only `scripts/check-bump` (quests with `status` in `proposed|active` and `date > 2026-12-02` so sibling quests framed earlier on `2026-12-02` remain unaffected).
- **Research/Explore diff guard:** `Quest_spec.json_diff_violations` treats `lifecycle` and `blast_radius` as immutable quest-header fields (same as `bump` and `tldr`).
- **Scaffolding:** `Quest_spec.render_quest_md` renders `lifecycle:` in frontmatter when set and a `## Blast radius` section (or *"Skipped (lifecycle: alpha)"* when `alpha`).
- **`Brief.inputs` determinism:** `Brief.inputs` reads `backpack.toml`, `docs/maps/*/map.json` (via `git ls-tree --name-only <commit> docs/maps/` + `git_show commit`), `quest.json`, and `docs/concepts.json` exclusively at `commit` (never live disk), so `Brief.is_verbatim` produces identical bytes on later `metrics scrape` re-renders.
- **Map awareness:** `Quest_map.t` gains optional `lifecycle : Backpack.lifecycle option`. `bp3 map r`, `bp3 map wave`, and `bp3 map diagram` display `effective_lifecycle` and `lifecycle_source` at map level and per quest. `bp3 map check` validates each framed quest's `quest.json` against its resolved effective lifecycle (`E_INVALID_SPEC` / `E_LIFECYCLE_MISSING`).
- **Error code:** Add `Names.e_lifecycle_missing = "E_LIFECYCLE_MISSING"`.
