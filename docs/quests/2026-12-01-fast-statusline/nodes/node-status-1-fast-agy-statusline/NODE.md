---
node: status.1
title: fast-agy-statusline
kind: code
lane: standard
status: proposed
---

# `status.1 - fast-agy-statusline`

**TL;DR**
Refactor `scripts/agy-statusline` to eliminate its ~66 outer subprocess forks and unbounded stdin `cat`, switch it onto `bp3 q r <quest> --fast` (with backwards-compatible fallback), and lock the speedup with deterministic 50-quest fork-count, fallback, and bounded-stdin regression tests in `test/agy-statusline.sh`.

## Acceptance gates (design trace)

```text
1. Active-quest tick on 50-quest repo under counting PATH shim:
   - Repo has 50 docs/quests/*/QUEST.md files + unrelated 99.0.0 quest + active bound session `sess-A`.
   - scripts/agy-statusline executes:
     * stdin read via bash builtin `IFS= read -r -t 2 -d '' payload || true` (0 forks)
     * 1 jq pass parsing stdin JSON + computing integer pct_int & used_tok
     * 1 git rev-parse --show-toplevel --git-common-dir --abbrev-ref HEAD
     * 1 jq pass reading session JSON
     * 0 forks for QUEST.md landed check (pure bash read)
     * 1 grep -l '^status: active$' across docs/quests/*/QUEST.md (instead of 50 forks)
     * 1 bp3 q r <quest> --fast call
     * 1 jq pass parsing rollup + computing wall_s from created_at via fromdateiso8601 + now
   - Counts asserted: grep <= 1, awk == 0, date == 0, outer git <= 1, jq <= 3.
   - Output matches exact progress bar, active node, wall time, and ctx string.

2. Idle session fast-exit:
   - Session with no bound quest and non-quest branch exits via `print_idle`
     without running `grep -l` over docs/quests/*/QUEST.md or calling `bp3 q r`.

3. Older-bp3 backwards compatibility:
   - Mock `bp3` wrapper rejects `--fast` with exit 2 (`unknown flag: --fast`) and answers normal `q r <quest>`.
   - scripts/agy-statusline detects non-ok `--fast` output, retries `bp3 q r <quest>` once,
     and renders full progress bar + active node cleanly.

4. Bounded stdin read (unclosed pipe):
   - Pipe keeps stdin open for 5s without writing EOF.
   - scripts/agy-statusline times out its `read -t 2` cleanly, exits 0 in < 4s,
     never hanging until agy's 5s SIGKILL.
```

Runnable goal block:
- **objective:** `scripts/agy-statusline` preserves all existing output formats while eliminating the fork storm (`grep <= 1`, `awk == 0`, `date == 0`, outer `git <= 1`, `jq <= 3` on a 50-quest fixture), bounding stdin reads to 2s, and adopting `bp3 q r <quest> --fast` with older-binary fallback.
- **prove by:** `bash test/agy-statusline.sh` (all existing checks + 50-quest PATH-shim fork counter + older-`bp3` `--fast` fallback test + unclosed stdin pipe test); `make check-full`.
- **done when:** All existing and new `test/agy-statusline.sh` assertions pass green, `shellcheck scripts/agy-statusline test/agy-statusline.sh` is clean, and `make check-full` passes 100%.

## Diagram

```text
stdin (JSON, 2s bash read timeout, 0 forks)
  |
  v
[1] jq: cwd, sid, tx, pct_int, size, used_tok, tot_tok
  |-- bash int math: fmt_tokens -> ctx_str (0 awk forks)
  |
  v
[2] git -C "$cwd" rev-parse --show-toplevel --git-common-dir --abbrev-ref HEAD
  |-- (unborn HEAD fallback: --show-toplevel --git-common-dir)
  |-- resolve canonical common_dir & bp3_bin
  |
  v
[3] jq (if session file exists): s_quest, s_mode, s_rpath
  |-- resolve (quest, mode); if had_sid_input=1 and quest=="" -> print_idle (0 grep, 0 bp3)
  |
  v
[4] single grep -l '^status: active$' docs/quests/*/QUEST.md -> active_count, active_quest
  |-- if red-ink -> print red-ink & exit 0
  |-- if quest=="" -> print_idle
  |-- pure-bash landed check on QUEST.md -> print_idle if landed
  |
  v
[5] bp3 q r "$quest" --fast  (fallback once to `bp3 q r "$quest"` if non-ok)
  |
  v
[6] single jq over $rollup: ok, q_state, total, landed, cur_node, cur_state, cur_cycle, wall_s
  `-- render one compact ANSI line, exit 0
```

## Pseudocode

```python
def fmt_tokens_bash_int(n: int) -> str:
    if n >= 1_000_000:
        tenths = (n * 10 + 500_000) // 1_000_000
        return f"{tenths // 10}.{tenths % 10}M"
    if n >= 1_000:
        return f"{(n + 500) // 1_000}k"
    return str(n)

def read_rollup(bp3_bin: str, quest: str) -> str:
    out = run([bp3_bin, "q", "r", quest, "--fast"])
    if not out or '"ok":true' not in out.replace(" ", ""):
        out = run([bp3_bin, "q", "r", quest])  # fallback for older bp3 binaries
    return out

def single_jq_rollup(rollup_json: str) -> tuple[bool, str, int, int, str, str, int, int]:
    # One jq pass extracts ok, state, total, landed, cur_node, cur_state, cur_cycle,
    # and wall_s = try ((now | floor) - (.created_at | fromdateiso8601)) catch -1
    ...
```

## Spec table

| Field | Value |
|---|---|
| Intent | Make `scripts/agy-statusline` fast, `O(active quest)`, and resilient to unclosed stdin pipes and older `bp3` binaries. |
| Kind | `code` |
| Lane | `standard` |
| Output | `scripts/agy-statusline`, `test/agy-statusline.sh`. |
| Depends on | `read.1 - fast-quest-read` |

## Context & edge cases

- **macOS `/bin/bash` 3.2 compatibility:** `read -t` only accepts integer seconds in bash 3.2 (`-t 2`, never `-t 0.5`). `IFS= read -r -t 2 -d '' payload || true` returns immediately at EOF with exit code 1 while populating `payload`, and times out cleanly after 2 seconds if a pipe stays open.
- **Unborn `git` repo:** If `git -C "$cwd" rev-parse --show-toplevel --git-common-dir --abbrev-ref HEAD` fails (e.g. fresh `git init` with 0 commits), retry without `--abbrev-ref HEAD` so `root` and `common_dir` still resolve.
- **Pure-bash `QUEST.md` landed check:** Use `qf="$root/docs/quests/$quest/QUEST.md"` and `case $'\n'"$(<"$qf")"$'\n' in *$'\nstatus: landed\n'*) print_idle ;; esac` (0 forks, identical line-anchored semantics to `grep -q '^status: landed$'`).
- **Multi-active `WARN` parity:** When `had_sid_input=0` (legacy session-less caller), run the single `grep -l` before resolving `$quest` so `$active_quest` still works as fallback #3; when `had_sid_input=1`, resolve `$quest` from session file / `quest/*` branch first and only run the single `grep -l` if `$quest` is non-empty (since `print_idle` never displays `$warn_part`).
- **Counting PATH shim in `test/agy-statusline.sh`:** Wrap `grep`, `awk`, `date`, `git`, and `jq` in a temp dir prepended to `PATH` that appends one line per invocation to a log file and `exec`s the real binary. Because the shim only intercepts outer-script calls (or if `git` is also called inside `bp3`, distinguish or count outer vs total — note `bp3` also invokes `git` via `PATH`, so account cleanly for `bp3`'s 2 internal `git` calls or wrap `bp3` separately: outer `git <= 1`, total `git <= 3` including `bp3`'s `for-each-ref` + `cat-file --batch`!). Being exact about outer vs total `git` invocations avoids any ambiguity in the test!
- **Wall-time fallback for older `bp3` binaries:** If `wall_s` is `-1` (e.g. older `bp3` binary without `created_at`), leave `wall_part=""` (or skip spawning extra git+jq forks on the fallback path) — `test/agy-statusline.sh` checks wall time on the normal `--fast` path via `bp3`'s `created_at` and checks progress bar + active node on the older-`bp3` fallback test.
