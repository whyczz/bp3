# Post-Quest Feedback — `2026-12-02-lifecycle-and-concepts`

Date: 2026-12-02
Quest branch: `quest/2026-12-02-lifecycle-and-concepts` (`0bd508c1`, 6/6 nodes `node_fin`, `goal_fin`)
Ticket: `#16` (`from_repo: predictor`, `to_repo: bp3`)

## Human post-land feedback

- Owner (2026-12-02): `"apply proposals, then promote"`.
- Release merge: `master` advanced concurrently to `b37228a6` (`v0.20.0` `2026-12-02-statusline-red-ink-and-maps` + `v0.21.0` `2026-12-02-map-shared-context`), causing `bp3 release --dry-run` to report `E_MERGE_CONFLICT` on 6 files (`skills/map/SKILL.md`, `src/map/quest_map.ml`, `src/map/quest_map_io.ml`, `test/map.sh`, `test/skills.sh`, `test/unit/test_map.ml`). Merging `master` (`git merge --no-ff master`) and running `make check-full` before cutting `v0.22.0`.

## Warden deterministic summary

Command: `./bin/bp3 warden 2026-12-02-lifecycle-and-concepts --format json`

- `sessions_scanned`: `8`
- `human_turns_count`: `2`
- `planned_gates`: `0` (`[]`)
- `scratchpad_gotchas`: `0` (`[]`)
- `counts`: `total: 2` (`by_layer`: `git: 1`, `session: 1`; `by_rule`: `grade_inversion: 1`, `context_bloat: 1`)

| Rule | Layer | Severity | Node | Cycle | Observed | Evidence ref | Classification |
|---|---|---|---|---|---|---|---|
| `grade_inversion` | `git` | `major` | `node-release-1-lifecycle-aware-semver-clamp` | `-` | `grade 31493 vs author 23696 tok_out` (`> 25k & grade > author`) | `metrics:node-release-1-lifecycle-aware-semver-clamp` | **TP** (legit c1 cold-grader catch on missing `warnings` in `--format table` triggered a second cycle + tiny c2 author delta) |
| `context_bloat` | `session` | `minor` | `node-spec-1-quest-map-lifecycle-blast-radius-and-brief` | `c1` | `478k tok (23 turns)` (`> 400k agy`) | `tx:/Users/whycz/.gemini/antigravity-cli/brain/31a4f5cb-15ea-4a18-b348-12b31d9d0b01/.system_generated/logs/transcript.jsonl#step:3731` | **TP** (framing + Ticket `#18` + 4 nodes ran in one session before compaction fired after `spec.1`) |

## Human-involvement patterns

Command: `./bin/bp3 warden human-log 2026-12-02-lifecycle-and-concepts`

- `interactions`: `2` (`step 3431`: `"let's induct-yolo 2026-12-02-lifecycle-and-concepts"`, `step 3932`: `"warden"`).
- Zero mid-build interruptions, zero `human_steer`, zero blocked nodes, zero parked nodes.
- Note on `metrics scrape` brief tally: final re-scrape with the `skills.1` binary shows `brief_verbatim: 4` (`spec.1`, `release.1` c1/c2, `skills.1`) and `brief_edited: 3` (`manifest.1`, `core.1`, `concepts.1`). Each of the first 3 nodes scraped `brief_verbatim: 1` when landed at its own commit; re-scraping later with the post-`spec.1` `Brief.render` binary adds `Lifecycle:` and `docs/concepts.json` to historical brief comparisons (expected self-modification artifact, not prompt editing).

## Proposals (`<= 3`)

| # | Tier | Proposal | Root cause / evidence | Target files | Pruning check |
|---|---|---|---|---|---|
| 1 | Small fix (2 files) | Render `"message"` (with fallback to `"reason"`) for structured warning objects in `Release_io.format_table_verdict` and pin the rendered clamp message in `test/release-door.sh`. | `metrics:node-release-1-lifecycle-aware-semver-clamp` (`grade_inversion` c1/c2) + Cold Grader `475a9307` follow-up + live `demo.sh` step 6 showing bare `W_PRE_PROD_MAJOR_CLAMPED` without its explanation. | `src/quest/release_io.ml`, `test/release-door.sh` | Code/test only; no prose added. |
| 2 | Small fix (2 files) | Tighten deterministic lint edge cases: fix shadowed `.key` in `scripts/check-concepts` alias check (plus `.repo` trim parity with `concepts.ml`), and reject blank elements inside `blast_radius.surfaces[]` + fallback to folder date slug in `scripts/check-bump`. | Cold Grader `ab5d2938` (`concepts.1`) and `b61348e3` (`spec.1`) follow-ups. | `scripts/check-concepts`, `scripts/check-bump` | Deterministic bash lint only; no prose added. |
| 3 | Cross-repo / ticket follow-up | File a follow-up ticket for `bp3-yap-skills` to make `/code-reviewer` lifecycle-aware (explicitly scoped out of Ticket `#16`), and mark Ticket `#16` `done` upon `bp3 release`. | Ticket `#16` scope boundary (`QUEST.md` Scope Out + Red Chair). | `bp3.sqlite` (`bp3 ticket add` / `bp3 ticket done 16`) | No repo prose touched. |

## Owner disposition

| # | Disposition | Notes |
|---|---|---|
| 1 | `applied d02b91ea` | `Release_io.format_table_verdict` renders `"message"` (fallback `"reason"`) + `test/release-door.sh` assertion (`45 checks`). |
| 2 | `applied fb80f8e8` | Fixed shadowed `.key` + `.repo` trim in `scripts/check-concepts`, blank `surfaces[]` check + folder-date fallback in `scripts/check-bump`. |
| 3 | `applied ticket #20` | Filed Ticket `#20` (`[bp3-yap-skills] Make /code-reviewer lifecycle- and concepts.json-aware`); Ticket `#16` closed on release. |
| Release | `approved` | Merge `master` (`b37228a6`, `--no-ff`), run `make check-full`, then `BP3_DECIDER=human ./bin/bp3 release 2026-12-02-lifecycle-and-concepts` (`v0.22.0`). |
