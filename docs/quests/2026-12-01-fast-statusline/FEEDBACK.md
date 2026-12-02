# Post-quest feedback & Warden audit — 2026-12-01-fast-statusline

Quest: [QUEST.md](QUEST.md)  
Run log: [LOG.md](LOG.md)  
Demo: [demo/demo.sh](demo/demo.sh) ([demo/demo.cast](demo/demo.cast))

## Human post-land feedback

- Mid-quest owner direction during `read.1` (`tx:ae030a39#step:183`): *"let's fix the root cause first, then we also improve the status line / ensure this thing doesn't scale per process, the cache should hopefully help with thjat"*. Folded into `status.1` via a shared per-repo cache (`<git-common-dir>/bp3/cache/`), POSIX-atomic `mkdir` single-flight locks, and 0 ms pure-bash loose-ref fingerprinting (`0` `bp3`/`grep`/`awk`/`date` forks on shared hits across parallel `agy` processes).
- **Warden runnable demo finding (`demo/demo.sh`):** Running `demo.sh` live caught a real concurrency race in `scripts/agy-statusline:149,155` (`acquire_lock`): when 5 concurrent cold-cache sessions raced, a peer releasing `$ldir` during `acquire_lock`'s 50 ms re-check leaked `No such file or directory` on stderr and triggered `stale=1` on the already-released lock dir, causing `bp3=2` instead of `bp3=1`. Fixed in `279ce5fd` (Proposal #1); `demo/demo.sh` and `demo/demo.cast` now pass 100% with `bp3=1 grep=1 awk=0 date=0` and zero stderr.

## Warden deterministic summary (`bp3 warden 2026-12-01-fast-statusline`)

- **Sessions scanned:** `4` (`ae030a39` author + `8cf54de1` `read.1` c1 grader + `c877580a` `status.1` c1 grader + `a6e88318` `status.1` c2 delta grader)
- **Planned gates:** `0` (`planned_gates: []`)
- **Human turns counted:** `2` (`step:183` mid-`read.1` shared-cache direction; `step:357` `/warden` invocation)
- **Counts:** `total: 4` (`by_layer`: `git: 2`, `session: 2`; `by_rule`: `cycle_outlier: 2`, `human_steer: 1`, `context_bloat: 1`)

| # | Rule | Layer | Severity | Node / Cycle | Observed | Evidence ref | Classification |
|---|---|---|---|---|---|---|---|
| 1 | `cycle_outlier` | `git` | `major` | `read.1` c1 | `320s` grade wall (`tool_s: 239s` > `300s` threshold) | `metrics:node-read-1-fast-quest-read:c1` | FP (approval-wait inflated `grade.wall_s`; model thinking only `81s`) |
| 2 | `cycle_outlier` | `git` | `major` | `status.1` c1 | `414s` grade wall (`tool_s: 358s` > `300s` threshold) | `metrics:node-status-1-fast-agy-statusline:c1` | FP (approval-wait inflated `grade.wall_s`; model thinking only `56s`; c2 `flash` delta grade ran in `187s` / `tool_s: 58s`) |
| 3 | `human_steer` | `session` | `major` | `read.1` c1 | `1` mid-node user input | `tx:ae030a39#step:183` | TP (quest framed and inducted immediately in one chain without confirming shared per-repo cache scope first) |
| 4 | `context_bloat` | `session` | `minor` | `status.1` c1 | `38` turns (`333k` tok > `30` turns) | `tx:ae030a39#step:295` | TP (diagnosis + framing + 2 nodes in one session + 8 turns isolating Test 13 FIFO stdin behavior) |

## Human-involvement patterns (`bp3 warden human-log 2026-12-01-fast-statusline`)

- `step:183` (`induct`, `read.1` c1): Owner stepped in while `make check-full` ran to require fixing the root cause first and ensuring statusline work does not scale per process via a shared cache. Lesson: when an owner chains `/quest` + `/induct-yolo` right after presenting two architectural options, confirm the chosen scope before starting `/induct-yolo`.
- `step:357` (`induct` -> `fin`): Owner invoked `warden` cleanly after the check-in report (`goal_fin`).

## Proposals (`<= 3`)

1. **Fix `acquire_lock` concurrent-release race + stderr leak + drop duplicate `status: landed` block (`scripts/agy-statusline`, `test/agy-statusline.sh`, 2 files)** — *recommended before release*
   - Cites live `demo/demo.sh` failure (`scripts/agy-statusline:149,155` stderr `No such file or directory` + `bp3=2` on 5-way concurrent cold race) and `status.1` c2 cold-grader follow-up #1 (`691b3c87`, duplicate landed check at lines 508–512).
   - Fix: wrap `< "$ldir/ts"` inside `{ IFS= read -r lts < "$ldir/ts"; } 2>/dev/null || true`, require `[ -d "$ldir" ]` before setting `stale=1` (returning `1` when a peer already released `$ldir`, and checking `[ -f "$rcache" ]`/`[ -f "$acache" ]` immediately before sleeping), remove duplicate lines 508–512, assert zero stderr on Test 8b in `test/agy-statusline.sh`, and re-record `demo/demo.cast` passing 100%.
2. **Forward `~skip_version_check:fl.fast` in `do_icebox` (`src/quest/main.ml`, `test/g.sh`, 2 files)**
   - Cites `read.1` c1 cold-grader follow-up #1 (`5d23663b`, `src/quest/main.ml:702`): `bp3 q icebox r --fast` parses `--fast` without forwarding `~skip_version_check:fl.fast` to `print_verdict`. Forwarding it (and pinning it in `test/g.sh`) makes `--fast` consistent across every `bp3 q` read verb.
3. **Induct already-framed `docs/quests/2026-11-29-grade-active-seconds/` (`grade.active_s` idle-gap filter)**
   - Cites Warden findings #1 & #2 (`metrics:node-read-1-fast-quest-read:c1` `320s` / `tool_s 239s` and `metrics:node-status-1-fast-agy-statusline:c1` `414s` / `tool_s 358s`): `BypassSandbox` user-approval waits on `~/.bp3/desks/` inflate raw `grade.wall_s` past `300s` and generate false-positive `cycle_outlier` alerts. Inducting the existing proposed quest solves this deterministically at the source (no prose rules added).

## Owner disposition

| Proposal | Disposition |
|---|---|
| 1. Fix `acquire_lock` concurrent-release race + stderr leak + drop duplicate landed block (`scripts/agy-statusline`, `test/agy-statusline.sh`) | `applied 279ce5fd` |
| 2. Forward `~skip_version_check:fl.fast` in `do_icebox` (`src/quest/main.ml`, `test/g.sh`) | `applied 3446930e` |
| 3. Induct `docs/quests/2026-11-29-grade-active-seconds/` for approval-wait-free `grade.active_s` | `quest docs/quests/2026-11-29-grade-active-seconds/QUEST.md` |
