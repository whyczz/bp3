---
node: map.3
id: node-map-3-release-map-door
kind: code
lane: standard
depends_on:
  - node-map-2-cli-desks-and-live-join
---

# map.3 - release-map-door

TL;DR
Add `bp3 release --map <slug> [--partial] [--bump ...] [--dry-run] [--no-gh]` in `src/quest/{release,release_io}.ml` and `completions/_bp3`: requires `BP3_DECIDER=human`, checks clean `map/<slug>` desk, reads `map.json` from `map/<slug>`, refuses `E_NOT_READY` (no `landed_in_map` quests) and `E_MAP_INCOMPLETE` (unfinished non-icebox/non-canceled quests unless `--partial`), computes default bump as max semver bump across promoted `landed_in_map` quests (`major > minor > patch > none`, default `minor`), atomically CAS-merges `map/<slug>` -> `master` rewriting every promoted `QUEST.md` to `status: landed` + `map.json` to `"status": "landed"` (full release only), appends ledger `promote` edges for every promoted quest, tags release, and deletes `map/<slug>` desk & branch (kept on `--partial`).

## Acceptance gates

### Design trace

1. Without `BP3_DECIDER=human`: `bp3 release --map demo` exits `1` (`E_HUMAN_REQUIRED`, state unchanged).
2. With dirty `map/demo` desk: `BP3_DECIDER=human bp3 release --map demo` exits `1` (`E_DIRTY_TREE`, state unchanged).
3. With 0 `landed_in_map` quests: exits `1` (`E_NOT_READY`).
4. With Wave 1 `landed_in_map` (bumps `patch` + `minor`) and Wave 2 still `proposed`:
   - `BP3_DECIDER=human bp3 release --map demo --no-gh` -> exits `1` (`E_MAP_INCOMPLETE`, listing Wave 2 quests; ignores frozen `icebox` & `canceled`).
   - `BP3_DECIDER=human bp3 release --map demo --partial --no-gh` -> exits `0`, selects max bump `minor`, CAS-merges `map/demo` -> `master`, flips ONLY Wave 1 `QUEST.md`s to `status: landed` + records their ledger `promote` edges, keeps `map.json` `"status": "active"`, keeps `map/demo` desk & branch!
5. After Wave 2 merges into `map/demo` (only frozen `icebox` left):
   - `BP3_DECIDER=human bp3 release --map demo --no-gh` -> exits `0`, flips Wave 2 `QUEST.md`s AND `docs/maps/demo/map.json` to `landed`, records ledger `promote` edges, tags semver, releases `map/demo` desk and deletes `map/demo` branch!

### Runnable goal block

- **Objective:** `bp3 release --map <slug> [--partial]` atomically promotes `map/<slug>` onto `master` with refusal guards, clean-desk check, `map/<slug>`-sourced `map.json`, max-bump auto-rollup, `QUEST.md` & `map.json` `landed` rewrites, per-quest ledger `promote` edges, and desk/branch cleanup.
- **Prove by:**
  - `make check` (`test_release.ml` known cases + QCheck2 max-bump monotonicity/commutativity)
  - `bash test/map.sh` (end-to-end partial + full map release & all refusal cases)
  - `bash test/release-door.sh` and `make check-full`
- **Done when:** All unit, QCheck2, `test/map.sh`, `test/release-door.sh`, and `make check-full` suites pass with exit `0`.

## Diagram

```text
  BP3_DECIDER=human bp3 release --map <slug> [--partial] [--bump ...] [--dry-run]
              │
              ├── check_clean_dir(current_root + target_wts + map/<slug> desk)
              ├── read map.json from `map/<slug>` + evaluate against `map/<slug>`
              ├── refuse E_NOT_READY (landed_in_map == []) / E_MAP_INCOMPLETE (unless --partial)
              ├── resolve bump = explicit --bump | max_bump(promoted quests, default minor)
              ├── git merge-tree / fast-forward + patch QUEST.md -> landed (+ map.json -> landed if full)
              ├── verify_merged_tree -> CAS update-ref master -> append ledger `promote` per promoted quest
              └── tag semver + (if full: release map/<slug> desk & delete branch map/<slug>)
```

## Mechanism (Python pseudocode)

```python
BUMP_RANK = {"none": 0, "patch": 1, "minor": 2, "major": 3}

def max_bump(bumps: list[str], default: str = "minor") -> str:
    if not bumps:
        return default
    return max(bumps, key=lambda b: BUMP_RANK[b])

def check_map_releasable(ev: EvalResult, partial: bool) -> Result:
    if not ev.landed_in_map:
        return Err("E_NOT_READY", "no landed_in_map quests to release")
    unfinished = [
        q.slug for q in ev.quests
        if q.status not in ("landed", "landed_in_map", "icebox", "canceled")
    ]
    if unfinished and not partial:
        return Err("E_MAP_INCOMPLETE", unfinished=unfinished)
    return Ok(ev.landed_in_map)
```

## Tables

| Field | Value |
|---|---|
| Intent | Implement `bp3 release --map <slug> [--partial]` with atomic CAS merge, max-bump rollup, `QUEST.md` + `map.json` rewrites, ledger `promote` edges, and desk/branch cleanup |
| Kind | `code` |
| Lane | `standard` |
| Output | `src/quest/{release,release_io,names}.ml`, `completions/_bp3`, `test/unit/test_release.ml`, `test/map.sh` |
| Acceptance | `make check`, `bash test/map.sh`, `bash test/release-door.sh`, `make check-full` all green |
| Depends on | `map.2 - cli-desks-and-live-join` |

## Context & edge cases

- **Closing red-chair catches baked in:**
  1. Always check `check_clean_dir` on the `map/<slug>` worktree (if checked out) before reading tip or releasing desk.
  2. Always read `docs/maps/<slug>/map.json` from branch `map/<slug>` (via `git show map/<slug>:docs/maps/<slug>/map.json`, falling back to `current_root ()`) so edits made to `map.json` on `map/<slug>` are respected and preserved in the rewritten `"status": "landed"` blob.
- **Library layering:** `bp3_quest` cannot depend on `bp3_map` (would cycle!). Keep `release_io.ml` in `src/quest/`? Wait: check dune layering! `main.exe` links BOTH `bp3_quest` AND `bp3_map`, so `Quest_map_io` (in `src/map/`, which depends on `bp3_quest`) can either host `Map_release_io` OR pass a tiny map-release callback into `Release_io` — putting `src/map/map_release_io.ml` (calling `Release` & `Release_io` helpers in `bp3_quest`) keeps one-way `bp3_map -> bp3_quest` with ZERO circular deps!
- **Test split:** Known cases in `test_release.ml` & `test/map.sh` + QCheck2 property laws (`law_max_bump_monotonic_and_commutative`) in `test_release.ml`.
