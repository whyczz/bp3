---
node: release.1
---

# release.1 - lifecycle-aware-semver-clamp

## TL;DR

Implement pure `Release.resolve_bump` soft-clamping declared `major -> minor` with warning `W_PRE_PROD_MAJOR_CLAMPED` whenever effective lifecycle is `alpha` or `beta` (unless explicit `--bump major` is passed), and wire it into both `bp3 release <quest>` and `bp3 release --map <slug>` JSON and table outputs.

## Acceptance gates

Design trace:

```text
# 1. Alpha/beta quest with declared bump: major -> soft-clamped to minor
$ bp3 release my-alpha-rewrite --dry-run
# -> { ok: true, lifecycle: "alpha", lifecycle_source: "quest", declared_bump: "major", bump: "minor",
#      tag: "v0.2.0", warnings: [{ code: "W_PRE_PROD_MAJOR_CLAMPED", ... }] }

# 2. Explicit --bump major bypasses clamp (e.g. cutting v1.0.0 for prod launch)
$ bp3 release my-beta-launch --bump major --dry-run
# -> { ok: true, lifecycle: "beta", declared_bump: "major", bump: "major", tag: "v1.0.0", warnings: [] }

# 3. Prod quest with declared bump: major -> honors major with zero warnings
$ bp3 release my-prod-migration --dry-run
# -> { ok: true, lifecycle: "prod", lifecycle_source: "repo", declared_bump: "major", bump: "major",
#      tag: "v2.0.0", warnings: [] }

# 4. Map release inherits map > repo lifecycle (e.g. alpha map inside prod repo clamps major -> minor)
$ bp3 release --map my-alpha-map --dry-run
# -> { ok: true, mode: "map", lifecycle: "alpha", lifecycle_source: "map", declared_bump: "major",
#      bump: "minor", warnings: [{ code: "W_PRE_PROD_MAJOR_CLAMPED", ... }] }
```

Runnable goal block:
- **objective:** Enforce pre-prod `minor` cadence via soft-clamping `major -> minor` (`W_PRE_PROD_MAJOR_CLAMPED`) while honoring explicit `--bump major` and `prod` major releases across both quest and map release doors.
- **prove by:** `make check-full`; `dune test` (`test_release.ml` unit + QCheck2 tests over `alpha|beta|prod|None` x `major|minor|patch|none` x explicit override); `./test/release-door.sh`; `./test/map.sh`.
- **done when:** `make check-full` exits `0` and both `bp3 release <quest>` and `bp3 release --map <slug>` emit `lifecycle`, `lifecycle_source`, `declared_bump`, `bump`, and `W_PRE_PROD_MAJOR_CLAMPED` accurately in JSON and table formats.

## Diagram

```text
(effective_lifecycle, declared_bump, explicit_bump_flag)
                |
                v
       Release.resolve_bump
         |              |
explicit=Some b      explicit=None
         |              |
         v              +-- lc in (Alpha, Beta) && declared == Major
    (b, None)           |       --> (Minor, Some W_PRE_PROD_MAJOR_CLAMPED)
                        |
                        +-- otherwise (Prod | None | non-Major)
                                --> (declared, None)
```

## Pseudocode

```python
@dataclass(frozen=True)
class ClampWarning:
    code: Literal["W_PRE_PROD_MAJOR_CLAMPED"]
    declared_bump: Bump
    effective_bump: Bump
    lifecycle: Lifecycle
    lifecycle_source: LifecycleSource
    message: str

def resolve_bump(
    lifecycle: tuple[Lifecycle, LifecycleSource] | None,
    declared_bump: Bump,
    explicit_bump: Bump | None,
) -> tuple[Bump, ClampWarning | None]:
    if explicit_bump is not None:
        return (explicit_bump, None)
    match lifecycle:
        case (("alpha" | "beta") as lc, src) if declared_bump == "major":
            return ("minor", ClampWarning(
                code="W_PRE_PROD_MAJOR_CLAMPED",
                declared_bump="major",
                effective_bump="minor",
                lifecycle=lc,
                lifecycle_source=src,
                message=f"Clamped declared major bump to minor under lifecycle={lc} (source={src}); pass --bump major to override.",
            ))
        case _:
            return (declared_bump, None)
```

## Tables

| Field | Value |
|---|---|
| Intent | Add pure `Release.resolve_bump` pre-prod soft-clamp (`W_PRE_PROD_MAJOR_CLAMPED`) and wire into `bp3 release <quest>` and `bp3 release --map`. |
| Kind | `code` |
| Lane | `standard` |
| Output | `src/quest/release.ml`, `src/quest/release_io.ml`, `src/map/map_release_io.ml`, `src/quest/names.ml`, `test/unit/test_release.ml`, `test/release-door.sh`, `test/map.sh` |
| Acceptance | `make check-full` exits 0; all matrix cases verified in unit + QCheck2 + fixture tests. |
| Depends on | `spec.1 - quest-map-lifecycle-blast-radius-and-brief` |

## Prose

- **Why soft-clamp instead of hard refusal:** In `alpha` and `beta`, a quest may legitimately declare `bump: major` semantically (e.g. a rewrite), yet pre-1.0 releases stay on `0.x` (`minor`) until the owner intentionally cuts `v1.0.0` with `BP3_DECIDER=human bp3 release <quest> --bump major`. Soft-clamping prevents accidental `0.x -> 1.0.0` jumps while keeping the `v1.0.0` promotion path one flag away.
- **Map release precedence:** `bp3 release --map <slug>` computes `declared_bump` via `Release.max_bump` across `promoted` quests, resolves effective lifecycle from `map.json.lifecycle` -> `backpack.json.lifecycle` (never inventing a default if neither exists), and passes both into `Release.resolve_bump`.
- **Uninitialized repos (no `backpack.json` and no quest/map lifecycle):** `lifecycle` is `None` (`null` in JSON, `-` in table), `W_NO_REPO_CONFIG` is emitted as today, and no silent default is invented.
- **Single-commit release (`bp3 release --commit <sha>`):** Already defaults to `--bump patch` or explicit `--bump`; still surfaces repo `lifecycle` in verdict output for consistency.
