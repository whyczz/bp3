# Feedback — `2026-11-30-quest-maps`

Post-quest audit & landing record (Warden). Plan of record stays in [QUEST.md](QUEST.md).

## Human post-land feedback

- Owner (2026-12-01): `"apply all 3 , makes sense"` — all 3 Warden proposals applied cleanly in `c4a083b4` (`make check-full` 26/26 green).

## Warden deterministic summary

Run: `./bin/bp3 warden 2026-11-30-quest-maps` (on tip `6e14d0a0`).

- **Counts:** `total: 10` (`by_layer`: `git: 8`, `session: 2`; `by_rule`: `cycle_outlier: 5`, `grade_inversion: 3`, `context_bloat: 2`)
- **Sessions scanned:** `9` · **`planned_gates`:** `[]` · **`human_turns_count`:** `30` · **`human_steer`:** `0`

| Rule | Layer | Sev | Node / Cycle | Observed | Evidence ref | Audit (TP / FP) |
|---|---|---|---|---|---|---|
| `grade_inversion` | `git` | major | `map.0` (all) | grade `2076s` vs author `435s` (`4.77x`) | `metrics:node-map-0-human-actor-kind` | **FP** — c2 wall (`1663s`) inflated by host idle/sleep (`grade.tool_s: 99s`; steps 0–44 took `128s`) + c2 author window `author_missing: 1` |
| `cycle_outlier` | `git` | major | `map.0` c2 | `1663s` grade wall (`> 300s`) | `metrics:node-map-0-human-actor-kind:c2` | **FP** — host idle/sleep gap after `06:04:16Z` (`grade.tool_s: 99s`) |
| `grade_inversion` | `git` | major | `map.1` (all) | grade `41209` vs author `32461` `tok_out` | `metrics:node-map-1-core-map-engine` | **TP (low)** — two cold grade rounds (c1 caught 2 real bugs via OCaml probe, c2 verified fix) |
| `cycle_outlier` | `git` | major | `map.1` c1 | `311s` grade wall (`> 300s`) | `metrics:node-map-1-core-map-engine:c1` | **FP (borderline)** — grazed `300s` by `11s` running `./scripts/receipt` + real OCaml probe that caught 2 bugs |
| `cycle_outlier` | `git` | major | `map.2` c1 | `311s` grade wall (`> 300s`) | `metrics:node-map-2-cli-desks-and-live-join:c1` | **FP (borderline)** — grazed `300s` by `11s` (`tool_s: 266s`) running 26-suite receipt + real git fixture probe |
| `cycle_outlier` | `git` | major | `map.3` c1 | `302s` grade wall (`> 300s`) | `metrics:node-map-3-release-map-door:c1` | **FP (borderline)** — grazed `300s` by `2s` (`tool_s: 260s`) running 26-suite receipt + conflict/verify adversarial probe |
| `grade_inversion` | `git` | major | `map.4` (all) | grade `494s` vs author `297s` (`1.66x`) | `metrics:node-map-4-map-skill-and-hooks` | **TP** — `test/worktree.sh` flaked on `parallel prepare P1` during `./scripts/receipt`, forcing a full re-run |
| `cycle_outlier` | `git` | major | `map.4` c1 | `494s` grade wall (`> 300s`) | `metrics:node-map-4-map-skill-and-hooks:c1` | **TP** — same `test/worktree.sh` flake + `manage_task` polling |
| `context_bloat` | `session` | minor | `map.1` c2 | `462k` tok (`4` turns, `> 400k`) | `tx:...661e5fe6.../transcript.jsonl#step:2772` | **TP (expected)** — long single session spanning `/red-ink` + `/induct-yolo` before auto-compaction |
| `context_bloat` | `session` | minor | `map.4` c1 | `51` turns (`240k` tok, `> 30`) | `tx:...2d6b8687.../transcript.jsonl#step:138` | **TP** — driven by `test/worktree.sh` flake re-run + `manage_task` polling |

## Human-involvement patterns (`bp3 warden human-log` / `query`)

Audited session `661e5fe6-6755-40e1-9f05-f4b4cab29c4a` steps `2502–3106`:

- **Zero mid-build steering:** `0` human interventions across all 6 `/induct-yolo` nodes (`planned_gates: []`, `0` `human_steer`).
- **Jargon / naming friction during `/red-ink` (3 turns):**
  - Step `2623–2625`: owner checked quest vocabulary (`shipped`/`completed` vs `landed`) -> unified map `status` to `QUEST.md`'s exact `proposed|active|landed|canceled`.
  - Step `2639`: owner asked for plain meaning of *"Commit-less human quests: unspecified -> pass landed_in_map ancestry vacuously"*.
  - Step `2643–2645`: owner asked `"what's shared_hotspots"` -> renamed to concrete `overlap_files`.
- **Design wins caught during `/red-ink`:** `map/<slug>` integration branch + `bp3 release --map` (steps `2502–2565`), strictly 1 wave at a time (step `2587`), and splitting `--kind human-actor` from `human-gate` (steps `2630–2634`).
- *(Note: `bp3 warden human-log 2026-11-30-quest-maps` also pulled in concurrent unrelated sessions `ae030a39` and `31a4f5cb` overlapping the wall clock; already scoped to sibling quest `2026-11-30-warden-accuracy-fixes`.)*

## Proposals (`<= 3`, ranked by ROI)

1. **Reject `{` / `}` brace syntax deterministically in `Quest_map.validate_glob` (Small fix, 2 files):**
   - **Evidence:** `map.4` grader (`2d6b8687`) probe showed `skills/map/SKILL.md:136` claims `bp3 map check` rejects `{a,b}` braces in `owns`, whereas `src/map/quest_map.ml` currently treats `{`/`}` as literal path characters and exits `0` (risking silent missed overlaps when migrating `ROADMAP.md` brace globs like `libs/{a,b}/**`).
   - **Target:** `src/map/quest_map.ml` (`parse_string` / `check` rejects `{` or `}` in `owns` and `overlap_files` with `E_INVALID_SPEC`) + `test/unit/test_map.ml`.
   - **Pruning check:** No prose added; makes existing `skills/map/SKILL.md:136` true deterministically.

2. **Fix `map/<slug>` `QUEST.md` status precedence & missing map desk check in `bp3 release --map` (Small fix, 2–3 files):**
   - **Evidence:** `map.3` grader (`2d505ca4`) follow-ups: (a) `Quest_map_io.read_quest_fm_status` reads `master` disk before `map_branch`, so canceling a quest on `map/<slug>` is masked by `master`'s `proposed` copy and fails `E_MAP_INCOMPLETE`; (b) `Map_release_io.map_desk_dirs` passes a manually deleted `map/<slug>` desk path into `check_clean_dir`, refusing `E_DIRTY_TREE` before `Worktree.cleanup_map`'s `Desk_missing` recovery runs.
   - **Target:** `src/map/quest_map_io.ml` (when `map_branch = Some br`, prefer `git_show_opt br` unless `master` is already `landed`), `src/map/map_release_io.ml` (guard `Sys.file_exists` before `check_clean_dir` on `map_wts`), + `test/map.sh`.
   - **Pruning check:** Zero prose changes; pure code + fixture tests.

3. **Retry `git worktree add` once on lock contention in `Worktree.do_create` (Small fix, 1 file):**
   - **Evidence:** `metrics:node-map-4-map-skill-and-hooks:c1` (`cycle_outlier` `494s`, `grade_inversion` `1.66x`, `tx:...2d6b8687...#step:138` `51` turns) caused by a transient `test/worktree.sh` `parallel prepare P1` flake (`E_WORKTREE: git worktree add failed`) under parallel `run-suites`.
   - **Target:** `src/quest/worktree.ml` (single short retry when `git worktree add` fails with `.git/config.lock` / worktree lock contention) — also hardens parallel `bp3 harness desk prepare` in multi-quest maps.
   - **Pruning check:** Zero prose changes; deterministic fix at the root.

## Owner disposition

| # | Proposal | Scope | Disposition |
|---|---|---|---|
| 1 | Reject `{`/`}` brace globs deterministically in `Quest_map` | Small (2 files) | `applied c4a083b4` |
| 2 | Fix `map/<slug>` `QUEST.md` status precedence & missing-desk guard | Small (3 files) | `applied c4a083b4` |
| 3 | Retry `git worktree add` once on lock contention in `Worktree` | Small (1 file) | `applied c4a083b4` |
