---
node: map.2
id: node-map-2-cli-and-live-join
kind: code
lane: standard
depends_on:
  - node-map-1-core-map-engine
---

# map.2 - cli-and-live-join

TL;DR
Add map-branch desk primitives (`bp3 harness desk prepare --map <slug> [--base <ref>]` and optional `--base <ref>` on `bp3 harness desk prepare --quest <q>`) in `src/quest/{layout,worktree}.ml`, implement the read-only I/O layer `src/map/quest_map_io.ml` (discovering `docs/maps/<slug>/map.json`, auto-detecting `map/<slug>` integration branch or explicit `--branch <ref>` for `landed_in_map`, and joining live `bp3 q r`, `docs/quests/`, and `docs/icebox/` state), wire top-level `bp3 map list|r|diagram|check|wave|-h` into `src/quest/main.ml`, `src/quest/dune`, and `completions/_bp3`, record the owner-signed `bp3 map` surface in `CONSTRAINTS.md` (and `AGENTS.md`), and add fixture suite `test/map.sh` registered in `test/suites.tsv`.

## Acceptance gates

### Design trace

1. In an isolated temp git repo with `docs/maps/demo/map.json` (`status: "active"`):
   - `./bin/bp3 map list` -> `{"ok":true,"maps":[{"id":"demo","status":"active",...}]}` (exit `0`).
   - `./bin/bp3 map r` (omitting slug) auto-selects `demo` and returns `waves`, `ready`, `in_flight`, `ready_to_promote`, `starved`, `icebox`, `quests` (exit `0`).
   - Adding a second active map `docs/maps/demo2/map.json` makes `./bin/bp3 map r` exit `2` with `E_AMBIGUOUS_MAP` listing both IDs, while `./bin/bp3 map r demo` still succeeds (exit `0`).
2. Live status join:
   - `docs/quests/q-a/quest.json` exists (no `bp3 q` branches) -> `status: "proposed"`.
   - `bp3 q c q-a` + node in `todo` -> `status: "active"`.
   - Node blocked -> `status: "blocked"` and dependent `q-b` appears in `starved`.
   - All nodes landed while `docs/quests/q-a/QUEST.md` has `status: active` -> `status: "ready_to_promote"` (Wave 2 stays held).
   - `docs/quests/q-a/QUEST.md` updated to `status: landed` -> `status: "landed"` (`q-b` moves into `ready` and `wave.launchable`).
3. `bp3 map check` and `bp3 map wave`:
   - Clean map -> `check` exits `0`, `wave` exits `0` with `launchable`, `manual_ready`, `in_flight`, `needs_framing`, `waiting_promotion`, `next_wave_preview` (each `launchable` entry includes `slug`, `label`, `track`, `owns`, `has_quest_json`, `desk_cmd`).
   - Same-wave `owns` overlap -> BOTH `check` and `wave` exit `1` with `E_OWNS_OVERLAP`.
   - Same overlap path added to `shared_hotspots` -> BOTH exit `0`.
   - Icebox entry whose file has `promoted: 2026-11-30-foo` -> emits `W_ICEBOX_PROMOTED` warning (exit `0`).
4. `bp3 map diagram --format ascii`, `--format mermaid`, `--format json` -> exit `0` with live states and wave groupings.
5. `./scripts/check-constraints`, `bash test/completion.sh`, `bash test/map.sh`, and `make check-full` all pass.

### Runnable goal block

- **Objective:** `bp3 map list|r|diagram|check|wave` works end-to-end against real git repos with `docs/maps/<slug>/map.json`, joins live quest/icebox state read-only, updates `CONSTRAINTS.md` with owner sign-off and `completions/_bp3`, and passes `make check-full`.
- **Prove by:**
  - `make check` (includes `scripts/check-constraints`, `dune build`, `dune test`)
  - `bash test/map.sh`
  - `bash test/completion.sh`
  - `make check-full`
- **Done when:** All new `test/map.sh` assertions, completion tests, constraints lint, and every suite in `make check-full` pass with exit code `0`.

## Diagram

```text
  bp3 map <list|r|diagram|check|wave> [<slug>] [--format ...]
              │
              ▼
       main.ml dispatch (Gitx.resolve_git_root ())
              │
              ▼
     Quest_map_io.run argv
        ├── discover docs/maps/*/map.json (enforce folder slug == spec.id)
        ├── resolve <slug> (explicit | sole active | E_AMBIGUOUS_MAP | E_NOT_FOUND)
        ├── inspect live repo truth (read-only):
        │     ├── docs/quests/<slug>/QUEST.md (frontmatter status)
        │     ├── docs/quests/<slug>/quest.json (existence -> has_quest_json)
        │     ├── Store.fold_quest + Render.quest_view (live ledger rollup & node counts)
        │     └── docs/icebox/*.md (existence + Store.parse_icebox_entry promoted field)
        └── delegate pure logic to Quest_map.{evaluate,check,wave_plan,render_*}
```

## Mechanism (Python pseudocode)

```python
def resolve_quest_status(repo_root: str, slug: str, entry: MapQuestSpec) -> tuple[QuestStatus, dict | None]:
    qdir = f"{repo_root}/docs/quests/{slug}"
    fm_status = read_frontmatter_status(f"{qdir}/QUEST.md")
    has_quest_files = exists(f"{qdir}/QUEST.md") or exists(f"{qdir}/quest.json")
    ledger_rollup, counts = read_bp3_quest_rollup(slug)

    if fm_status == "canceled":
        return ("canceled", counts)
    if fm_status == "landed":
        return ("landed", counts)
    if ledger_rollup is not None:
        if ledger_rollup == "deleted":
            return ("canceled", counts)
        if ledger_rollup == "blocked":
            return ("blocked", counts)
        if ledger_rollup == "landed":
            if fm_status in ("active", "proposed"):
                return ("ready_to_promote", counts)
            return ("landed", counts)
        return ("active", counts)
    if has_quest_files:
        return ("proposed", None)
    if entry.icebox:
        return ("icebox", None)
    return ("planned", None)
```

## Tables

| Field | Value |
|---|---|
| Intent | Wire `Quest_map_io`, `bp3 map` CLI (`list\|r\|diagram\|check\|wave`), `completions/_bp3`, `CONSTRAINTS.md` sign-off, `AGENTS.md`, and `test/map.sh` |
| Kind | `code` |
| Lane | `standard` |
| Output | `src/map/quest_map_io.ml`, `src/quest/main.ml`, `src/quest/dune`, `completions/_bp3`, `CONSTRAINTS.md`, `AGENTS.md`, `test/map.sh`, `test/suites.tsv` |
| Acceptance | `make check`, `bash test/map.sh`, `bash test/completion.sh`, `make check-full` all green |
| Depends on | `map.1 - core-map-engine` |

### Subcommands & exit codes

| Command | Formats | Exit codes |
|---|---|---|
| `bp3 map -h \| --help` | text | `0` |
| `bp3 map list [--format json\|table]` | `json` (default), `table` | `0` ok, `2` usage |
| `bp3 map r [<slug>] [--format json\|table]` | `json` (default), `table` | `0` ok, `1` `E_INVALID_SPEC`, `2` usage / `E_NOT_FOUND` / `E_AMBIGUOUS_MAP` |
| `bp3 map diagram [<slug>] [--format ascii\|mermaid\|json]` | `ascii` (default), `mermaid`, `json` | `0` ok, `1` `E_INVALID_SPEC`, `2` usage / `E_NOT_FOUND` / `E_AMBIGUOUS_MAP` |
| `bp3 map check [<slug>] [--format json\|table]` | `json` (default), `table` | `0` clean (`errors == []`), `1` check errors, `2` usage / `E_NOT_FOUND` / `E_AMBIGUOUS_MAP` |
| `bp3 map wave [<slug>] [--format json\|table]` | `json` (default), `table` | `0` check clean (returns launch plan), `1` check errors (blocks unsafe launch), `2` usage / `E_NOT_FOUND` / `E_AMBIGUOUS_MAP` |

## Context & edge cases

- **`CONSTRAINTS.md` governance edit:** Update the `bp3 CLI` row in `CONSTRAINTS.md` to include `bp3 map` and append one Sign-off log row quoting the owner's 2026-11-30 words: `"yep go with the rec"` (after the `/teach` pitch for top-level `bp3 map` in `docs/quests/2026-11-30-quest-maps/QUEST.md`). Pass `--allow-protected` on `handoff` for `map.2`.
- **Read-only discipline:** `Quest_map_io` NEVER writes to git refs, SQLite, or the working tree. Always call `Gitx.current_root ()` after `Gitx.resolve_git_root ()`.
- **Folder slug consistency:** If `docs/maps/<dir>/map.json` has `"id"` different from `<dir>`, return `E_INVALID_SPEC` naming both values.
- **Zsh completion (`completions/_bp3`):** Add `map` to top-level command list, complete `list r diagram check wave -h --help` after `map`, complete `--format` values (`ascii mermaid json table`), and add `_bp3_maps` reading `bp3 map list` slugs dynamically.
- **`test/suites.tsv`:** Add row `map\tfixture\t./test/map.sh\t60\t0\t-\tsrc/map/*,src/quest/main.ml,bin/bp3,test/map.sh`.
