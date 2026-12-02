# Run log — 2026-12-01-fast-statusline

Branch: `quest/2026-12-01-fast-statusline`  
Mode: `/induct-yolo 2026-12-01-fast-statusline`

## Nodes

| Node | Wave | Lane | State | Cycles | Commit | Notes |
|---|---|---|---|---|---|---|
| `node-read-1-fast-quest-read` | 1 | standard | landed (`node_fin`) | 1 | `5d23663b` | c1 `ship` (0 findings, 2 minor follow-ups: `do_icebox` `--fast` forwarding, `test_render` real SHA; receipt 25/25, `red-first: red (ocaml)`, `brief_verbatim: 1`) |
| `node-status-1-fast-agy-statusline` | 2 | standard | in-progress | 2 | `d3917e01` (c1) | c1 mechanical `needs_fix`: resolve relative `--git-common-dir` against `$cwd` (not `$root`), require `[ -d "$common_dir" ]`, add nested-subdir test + minor follow-ups (`EXIT` trap / missing-ts reclaim, landed check before `scan_active_quests`, total `git <= 3` assertion) |

## Build notes

- **2026-12-01**: Quest framed on draft desk (`032d0c63`), landed onto `master`, initialized atomically via `bp3 q c 2026-12-01-fast-statusline --file docs/quests/2026-12-01-fast-statusline/quest.json`, authoring in `~/.bp3/desks/bp3-3951d199/quests/2026-12-01-fast-statusline`.
- **`read.1` measured speedup**: `bp3 q r 2026-11-30-quest-maps` dropped from `306.5 ms` -> `27.3 ms` (`11.2x`); `2026-11-23-warden-v0` dropped from `155.4 ms` -> `22.0 ms` (`7.1x`).
- **Mid-quest owner direction (2026-12-01)**: *"let's fix the root cause first, then we also improve the status line / ensure this thing doesn't scale per process, the cache should hopefully help with thjat"*. Implemented in `status.1` via shared per-repo cache under `<common_dir>/bp3/cache/` (`rollup-<quest>.tsv` + `active-<root>.tsv`, `BP3_STATUSLINE_CACHE_TTL` default `5s`), POSIX-atomic `mkdir` single-flight locks (stale-while-revalidate + >10s stale-lock reclaim), and pure-bash loose-ref fingerprinting (`0ms` invalidation on every `bp3 q` ref move).
- **`status.1` measured speedup (on 46-quest, 277-ref repo)**: active tick dropped from `407.7 ms` -> `99.4 ms` (cold miss) and `30.3 ms` (warm shared cache hit, `0` `bp3` forks, `0` `grep` forks, `0` `awk` forks, `0` `date` forks across all parallel `agy` processes).
