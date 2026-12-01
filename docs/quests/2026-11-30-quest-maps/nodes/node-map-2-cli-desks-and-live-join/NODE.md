---
node: map.2
id: node-map-2-cli-desks-and-live-join
kind: code
lane: standard
depends_on:
  - node-map-0-human-actor-kind
  - node-map-1-core-map-engine
---

# map.2 - cli-desks-and-live-join

TL;DR
Add map integration branch desk primitives (`bp3 harness desk prepare --map <slug> [--base <ref>]` and optional `--base <ref>` on `--quest <q>`) in `src/quest/{layout,worktree}.ml`; implement read-only `src/map/quest_map_io.ml` joining `docs/maps/<slug>/map.json` with live `bp3 q r`, `map/<slug>` (or explicit `--branch <ref>`, failing loud `E_NOT_FOUND` if missing), `docs/quests/`, and `docs/icebox/`; wire top-level `bp3 map list|ls|r|read|diagram|check|wave|-h` into `src/quest/{main,names,dune}` and `completions/_bp3`; record owner-signed `bp3 map` surface in `CONSTRAINTS.md` (`--allow-protected`) & `AGENTS.md`; and add fixture suite `test/map.sh` registered in `test/suites.tsv`.

## Acceptance gates

### Design trace

1. `bp3 harness desk prepare --map demo` creates branch `map/demo` at `~/.bp3/desks/<repo>/maps/demo/`.
2. `bp3 harness desk prepare --quest q1 --base map/demo` creates branch `quest/q1` starting from `map/demo` (invalid `--base` fails `E_NOT_FOUND`).
3. `bp3 map list` and `bp3 map ls` both return `{"ok":true,"maps":[...]}`; `bp3 map r` and `bp3 map read` auto-select the sole `"active"` map (`E_AMBIGUOUS_MAP` exit `2` if `> 1`, `E_NOT_FOUND` exit `2` if `0`).
4. Explicit `--branch nonexistent` fails loud `E_NOT_FOUND` (exit `2`).
5. Live join: `proposed` -> `active` -> `blocked` (`starved`) -> `ready_to_promote` (holds Wave 2) -> merged into `map/demo` -> `landed_in_map` (unlocks Wave 2!). Commit-less `human-actor` quest approved under `BP3_DECIDER=human` immediately resolves as `landed_in_map`.
6. Same-wave `owns` overlap outside `overlap_files` exits `1` (`E_OWNS_OVERLAP`) on both `check` and `wave`; adding the shared path to `overlap_files` returns exit `0`.
7. `bp3 map diagram --format ascii|mermaid|json`, `./scripts/check-constraints`, `test/worktree.sh`, `test/completion.sh`, and `make check-full` all pass.

### Runnable goal block

- **Objective:** `desk prepare --map/--base` and `bp3 map list|ls|r|read|diagram|check|wave` run read-only against real git repos per `docs/designs/map-spec-v1.md`, with signed `CONSTRAINTS.md`, updated completions, and green `make check-full`.
- **Prove by:**
  - `make check` (`check-constraints`, `dune build`, `dune test`)
  - `bash test/map.sh`, `bash test/worktree.sh`, `bash test/completion.sh`
  - `make check-full`
- **Done when:** All new `test/map.sh` assertions, constraints lint, worktree & completion tests, and `make check-full` pass with exit `0`.

## Diagram

```text
  bp3 map <list|ls|r|read|diagram|check|wave> [<slug>] [--branch <ref>] [--format ...]
              │
              ▼
       main.ml dispatch (Gitx.resolve_git_root ())
              │
              ▼
     Quest_map_io.run argv (read-only)
        ├── discover docs/maps/*/map.json (enforce folder slug == spec.id)
        ├── resolve <slug> (explicit | sole active | E_AMBIGUOUS_MAP | E_NOT_FOUND)
        ├── resolve --branch (explicit fail-loud E_NOT_FOUND | auto map/<slug> | None)
        ├── collect live_facts from docs/quests/, docs/icebox/, Store.fold_quest, git merge-base --is-ancestor
        └── delegate pure logic to Quest_map.{evaluate,check,wave_plan,render_*}
```

## Mechanism (Python pseudocode)

```python
def resolve_quest_status(repo_root, slug, entry, map_branch):
    fm_status = read_quest_frontmatter_status(f"{repo_root}/docs/quests/{slug}/QUEST.md")
    has_files = exists_quest_files(repo_root, slug)
    ledger = read_bp3_quest_rollup(slug)          # (rollup, node_commits, counts) or None
    if fm_status == "canceled":
        return "canceled"
    if fm_status == "landed":
        return "landed"
    if ledger is not None:
        if ledger.rollup == "deleted": return "canceled"
        if ledger.rollup == "blocked": return "blocked"
        if ledger.rollup == "landed":
            if map_branch and all(is_ancestor(c, map_branch) for c in ledger.node_commits):
                return "landed_in_map"            # 0-commit human quests pass immediately once all approved
            return "ready_to_promote" if fm_status in ("active", "proposed") else "landed"
        return "active"
    if has_files: return "proposed"
    if entry.icebox: return "icebox"
    return "planned"
```

## Tables

| Field | Value |
|---|---|
| Intent | Wire `desk prepare --map/--base`, read-only `Quest_map_io`, `bp3 map` CLI, `CONSTRAINTS.md` sign-off, `AGENTS.md`, `completions/_bp3`, and `test/map.sh` |
| Kind | `code` |
| Lane | `standard` |
| Output | `src/quest/{layout,worktree,names,main,dune}`, `src/map/quest_map_io.ml`, `completions/_bp3`, `CONSTRAINTS.md`, `AGENTS.md`, `test/map.sh`, `test/suites.tsv` |
| Acceptance | `make check`, `bash test/map.sh`, `bash test/worktree.sh`, `bash test/completion.sh`, `make check-full` all green |
| Depends on | `map.0 - human-actor-kind`, `map.1 - core-map-engine` |

## Context & edge cases

- **`CONSTRAINTS.md` governance edit:** Add `bp3 map` to `bp3 CLI` row and append owner Sign-off log row quoting 2026-11-30 words: `"yep go with the rec"` (after `/teach` pitch for top-level `bp3 map` in `docs/quests/2026-11-30-quest-maps/QUEST.md`). Pass `--allow-protected` on `handoff` for `map.2`.
- **Read-only discipline:** `Quest_map_io` NEVER writes git refs, SQLite, or working tree files; always uses `Gitx.current_root ()` after `Gitx.resolve_git_root ()`.
- **Both verb aliases tested (`expert-cli`):** `test/map.sh` exercises both `list` & `ls`, and both `r` & `read`.
- **Test split:** Known fixture cases in `test/map.sh` (registered in `test/suites.tsv` as `map`, fixture tier, `60s`, `serial=0`), `test/worktree.sh`, `test/completion.sh`. Property-based tests omitted here because all pure math lives in `map.1` (`test_map.ml`).
