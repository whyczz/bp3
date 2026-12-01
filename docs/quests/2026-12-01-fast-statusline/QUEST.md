---
status: proposed
home_repo: bp3
date: 2026-12-01
bump: minor
---

# Fast Statusline (`2026-12-01-fast-statusline`)

**TL;DR**
Fix `agy` statusline `SIGKILL` timeouts (`command failed: signal: killed (stderr: )`) by adding an `O(quest)` read-only `--fast` mode + `created_at` field to `bp3 q r` and cutting `scripts/agy-statusline` from ~70 subprocess forks (~408 ms idle) down to <= 6 outer forks with bounded stdin reading.

**ELI5**
`agy` refreshes the custom statusline up to every 300 ms and kills it with `SIGKILL` if any single tick takes more than 5 seconds. Today, every single tick of `scripts/agy-statusline` spawns ~70 separate processes (including one `grep` per historical quest folder — 46 today and growing) and calls `bp3 q r <quest>`, which silently deserializes *every* historical quest/node ledger across all 277 `refs/heads/bp3/*` refs just to check `W_VERSION_AHEAD`, plus runs `git diff-tree` per node for file lists the statusline throws away. Under build or multi-agent load, that blows past 5 seconds and `agy` kills it. This quest makes both `bp3 q r --fast` and `scripts/agy-statusline` `O(active quest)` and tiny.

## Context

Observed on 2026-11-30 / 2026-12-01 in live `agy` sessions:
```text
⚠ Statusline error:
     command failed: signal: killed (stderr: )
```
Measured breakdown on an idle machine (2026-12-01, 46 `docs/quests/*/QUEST.md` files, 277 `refs/heads/bp3/*` refs, active quest `2026-11-30-quest-maps`):
- Full `scripts/agy-statusline` (active): **407.7 ms** (~280–408 ms) — already exceeding `agy`'s 300 ms debounce.
- Full `scripts/agy-statusline` (idle): **120.9 ms**.
- `for qf in docs/quests/*/QUEST.md; do grep -q ...` (46 sequential `grep` forks): **95.7 ms** (vs single `grep -l`: **8.0 ms**).
- `bp3 q r 2026-11-30-quest-maps`: **139.1 ms** (`2026-11-23-warden-v0`: **242.9 ms**) due to `Render.print_verdict` -> `Store.version_ahead ()` -> `newest_bp3_version ()` scanning all 277 bp3 refs + per-node `commit_changes` (`git diff-tree`).
- Redundant outer forks: 4× `awk` (ctx bar), 6× `jq` (including 3× on the same `$rollup`), 4× `git`, 2× `date`, 1× `cat`, 1× `head`, plus unbounded `cat` on stdin.

## Terms

| Term | Meaning & exact spelling |
|---|---|
| `--fast` | Read-only boolean flag on `bp3 q r [<quest>]`, `bp3 q <quest> r [<node>]`, and `bp3 q <quest> n <node> r` (parsed in `Cli.flags.fast`): skips per-node `commit_changes` (`changes: null`), scopes node ref listing to the target quest's prefixes, and skips the repo-wide `Store.version_ahead ()` scan. Refused with `E_USAGE` on write verbs. |
| `created_at` | Top-level JSON field (`string \| null`) emitted by `Render.quest_view` carrying the first ledger entry's `"ts"` string from the quest ledger (`null` if absent), avoiding an extra `git show refs/heads/bp3/quest/<quest>:...` call in `scripts/agy-statusline`. |
| `list_nodes_direct` | Scoped ref-listing helper in `src/quest/store.ml` running `git for-each-ref` only on `refs/heads/bp3/node/<q>/` and legacy `refs/heads/bp3/exp/<q>/` instead of all of `refs/heads/bp3/`. |
| `first_ts_of_text` | Pure helper in `src/quest/render.ml` extracting the `"ts"` string from the first non-empty JSONL line of a ledger string (`string option`). |
| `agy-statusline` | Custom statusline script at `scripts/agy-statusline` (installed to `$PREFIX/share/bp3/scripts/agy-statusline`) wired into `~/.gemini/antigravity-cli/settings.json`. |

## Inputs

| Input | Source & precedence |
|---|---|
| `--fast` CLI flag | Passed to `bp3 q r [<quest>] --fast`, `bp3 q <quest> r [<node>] --fast`, or `bp3 q <quest> n <node> r --fast` (parsed via `Cli.parse_flags`; duplicate `--fast` or use on write verbs refuses `E_USAGE`, exit 2). |
| `agy` statusLine JSON payload | Read from `stdin` by `scripts/agy-statusline` via bounded bash `IFS= read -r -t 2 -d '' payload \|\| true` (never blocks indefinitely on an unclosed pipe). |
| Session binding JSON | `<canon(git_common_dir)>/bp3/sessions/<sid>.json` (unchanged precedence from `2026-11-25-session-scoped-statusline`). |

## Outputs

| Output | Shape |
|---|---|
| `bp3 q r <quest>` (default) | Backwards-compatible rollup JSON with new optional top-level `created_at` (`string \| null`), non-null `nodes[].changes`, and repo-wide `W_VERSION_AHEAD` check preserved. |
| `bp3 q r <quest> --fast` | Same rollup JSON (`ok`, `quest`, `state`, `created_at`, `nodes`, `ready`, `rollup`, `fin`, ...), with `nodes[].changes = null` and no repo-wide `version_ahead ()` scan. |
| `completions/_bp3`, `completions/bp3.bash` | Include `--fast` in `_bp3_flags`. |
| `scripts/agy-statusline` stdout | Identical single-line ANSI output (`bp3: <quest> [...] \| <node> \| <wall> \| ctx ...` or `bp3: idle \| ctx ...`), using `<= 6` outer subprocesses on active ticks (and `0` `awk` / `0` `date` / `<= 1` `grep` / `<= 1` outer `git`). |

## Acceptance gates (design trace)

```text
1. Fast OCaml read (read.1):
   Repo has quest `demo` (1 committed node) + unrelated quest `other` stamped with `bp3_version: "99.0.0"`.
   - bp3 q r demo        -> ok=true, created_at="<iso>", nodes[0].changes != null, warnings includes "W_VERSION_AHEAD"
   - bp3 q r demo --fast -> ok=true, created_at="<iso>", nodes[0].changes == null, warnings absent (0 unrelated-quest scans, 0 git diff-tree calls)
   - bp3 q c foo --fast  -> ok=false, error.code == "E_USAGE" (exit 2)

2. Lean statusline (status.1):
   50-quest fixture repo (50 QUEST.md files + unrelated 99.0.0 quest) invokes scripts/agy-statusline under a counting PATH shim.
   - Outer forks: grep <= 1, awk == 0, date == 0, outer git <= 1, jq <= 3
   - Output matches expected progress bar, active node, wall time, and ctx usage
   - Older mock `bp3` rejecting `--fast` falls back cleanly to `bp3 q r <quest>` and still prints full statusline
   - Unclosed stdin pipe finishes in ~2s (exits 0) instead of blocking until agy's 5s SIGKILL
```

**Checks that prove it:**
- `make check` (`test_render.ml`, `test_main.ml`, `shellcheck`, `check-constraints`, `check-bump`, `check-gates`)
- `make check-full` (all suites including `test/g.sh`, `test/completion.sh`, `test/agy-statusline.sh`, `test/install.sh`)

## Goal and why

Make `agy-statusline` fast enough (~25–40 ms idle, `O(active quest)`) that parallel `agy` sessions and heavy builds never trip `agy`'s 5-second `SIGKILL` timeout, without adding caches/daemons or weakening `bp3`'s write-side version guards.

## Success picture

- `bp3 q r <quest> --fast` runs strictly `O(nodes in <quest>)` with zero `git diff-tree` forks and zero unrelated-quest ledger scans, while exposing `created_at`.
- Default `bp3 q r <quest>` keeps full `.changes` and `W_VERSION_AHEAD` semantics unchanged (100% backwards-compatible).
- `scripts/agy-statusline` runs with `<= 1` `grep`, `0` `awk`, `0` `date`, `<= 1` outer `git`, `<= 3` `jq`, bounded 2s stdin read, and automatic fallback for older `bp3` binaries.
- Deterministic fork-count and version-scan regression tests lock the speedup against future regressions without flaky wall-clock assertions.
- `make check-full` passes 100%.

## Scope

| In | Out |
|---|---|
| `--fast` flag on `bp3 q` read verbs (`r` / `read`) + `E_USAGE` refusal on write verbs | Changing `E_VERSION_AHEAD` write guard or default `bp3 q r` `W_VERSION_AHEAD` behavior |
| `created_at` field on `Render.quest_view` JSON + scoped `Store.list_nodes_direct` | Migrating quest storage to SQLite (separate quest) |
| Help text + `completions/_bp3` / `completions/bp3.bash` updates for `--fast` | Adding a disk TTL cache or background daemon (unnecessary once runtime is ~30 ms) |
| Refactoring `scripts/agy-statusline` (single `grep -l`, 1 `git rev-parse`, 0 `awk`, 0 `date`, 1 rollup `jq`, bounded `read -t 2`, `--fast` + fallback) | Editing any skills (`skills/`) |
| Unit, fixture, completion, and deterministic fork-count regression tests | Modifying `agy` settings schema or `install-bp3.sh` |

## Human touchpoints

None during build (pure OCaml + Bash + deterministic tests; zero secrets, zero external services, zero skill edits, zero `CONSTRAINTS.md` additions). Human reviews and promotes via `BP3_DECIDER=human bp3 release 2026-12-01-fast-statusline`.

## Nodes

### Milestone: read

| Node | Kind | Lane | Intent | Depends on | Record |
|---|---|---|---|---|---|
| `read.1 - fast-quest-read` | `code` | `standard` | Add `--fast` read mode, `created_at`, and scoped `list_nodes_direct` to `bp3 q r`, plus completions and unit/fixture tests. | none | [NODE.md](nodes/node-read-1-fast-quest-read/NODE.md) |

### Milestone: status

| Node | Kind | Lane | Intent | Depends on | Record |
|---|---|---|---|---|---|
| `status.1 - fast-agy-statusline` | `code` | `standard` | Eliminate the fork storm and unbounded stdin `cat` in `scripts/agy-statusline`, adopt `bp3 q r --fast` with fallback, and add deterministic fork-count tests. | `read.1 - fast-quest-read` | [NODE.md](nodes/node-status-1-fast-agy-statusline/NODE.md) |

## Scorecard

| Metric | Target |
|---|---|
| Outer forks in `scripts/agy-statusline` (50-quest repo, active) | `grep <= 1`, `awk == 0`, `date == 0`, outer `git <= 1`, `jq <= 3` (down from ~66 outer forks) |
| `bp3 q r <quest> --fast` git/ledger work | `0` `git diff-tree` calls, `0` unrelated-quest ledger reads (`O(nodes in quest)`) |
| Unclosed stdin pipe behavior | Fails open (`exit 0`) within ~2s (never blocks until `agy`'s 5s `SIGKILL`) |
| Backwards compatibility | Default `bp3 q r` keeps `.changes` + `W_VERSION_AHEAD`; `agy-statusline` falls back if `bp3` lacks `--fast` |
| Gate | `make check-full` 100% green |

## Risks and red chair

### Constraints pass (`CONSTRAINTS.md`)
- Languages, libraries, surfaces added: **none**. Uses existing OCaml (`stdlib`, `unix`, `yojson`, `ounit2`), Bash (`posix`, `git`, `jq`), and existing `completions/` + `bp3 q` CLI surface.

### Common-sense pass (`CONTEXT.md`)
- Grounded in `CONTEXT.md` bp3 lesson (2026-11-18: "Measure before you plan") and Review loops ("Deterministic checks beat model judgment"): we profiled the real 408 ms tick before framing, avoid introducing a stateful TTL cache / daemon (`CONTEXT.md` Q2: "no daemon"), and pin the optimization with deterministic fork counters + unrelated-quest `99.0.0` proofs instead of flaky timing assertions.

### Source red-chair pass (attacking the framing & prompt)
1. **[Major — settled in design] What if `scripts/agy-statusline` runs against an older installed `bp3` binary on `$PATH` that does not yet recognize `--fast`?**
   - *Attack:* If a user updates the script before upgrading `$PREFIX/bin/bp3` (or in a host repo with an older binary), `bp3 q r <quest> --fast` fails with `E_USAGE` (`unknown flag: --fast`) and the statusline degrades to dropping progress/node details.
   - *Settlement:* `status.1` tries `"$bp3_bin" q r "$quest" --fast` first; if empty or `.ok != true`, it falls back once to `"$bp3_bin" q r "$quest"` (and retains a fallback wall-time path only when `.created_at` is missing). Locked by a mock-older-`bp3` fixture test in `test/agy-statusline.sh`.
2. **[Major — settled in design] Does `--fast` weaken `E_VERSION_AHEAD` write safety or break existing `W_VERSION_AHEAD` callers?**
   - *Attack:* Skipping `version_ahead ()` globally would break `test/g.sh:925-951` and weaken stale-binary warnings.
   - *Settlement:* `read.1` keeps default `bp3 q r` and all writes 100% unchanged; `--fast` is strictly opt-in on read verbs and explicitly refuses `E_USAGE` on write verbs (`c`/`u`/`d`/`e`/`dep`).
3. **[Major — settled in design] Does `list_nodes q` still scan all refs under `refs/heads/bp3/` when `--fast` is set?**
   - *Attack:* Even without `version_ahead ()`, `Store.list_nodes` calls `git for-each-ref refs/heads/bp3/` over every quest ref in the repo.
   - *Settlement:* `read.1` adds `Store.list_nodes_direct q` passing `refs/heads/bp3/node/<q>/` and legacy `refs/heads/bp3/exp/<q>/` directly to `git for-each-ref`, keeping `bp3 q r <quest> --fast` strictly `O(nodes in <quest>)`.
4. **[Major — settled in design] Unborn `git` repo (`git init` with 0 commits) or macOS bash 3.2 portability traps.**
   - *Attack:* `git rev-parse --show-toplevel --git-common-dir --abbrev-ref HEAD` exits 128 on an unborn HEAD; `read -t 0.5` fails on macOS `/bin/bash` 3.2 (integer seconds only); `jq` `fromdateiso8601` might encounter empty/null timestamps.
   - *Settlement:* `status.1` uses integer `-t 2` (`IFS= read -r -t 2 -d '' payload || true`), falls back to `--show-toplevel --git-common-dir` if `--abbrev-ref HEAD` fails, and wraps `fromdateiso8601` in `try (...) catch -1` inside `jq`.
5. **[Minor — settled in design] Could a future edit quietly re-introduce a fork loop inside `scripts/agy-statusline`?**
   - *Settlement:* `status.1` adds a deterministic 50-quest `PATH`-shim invocation counter in `test/agy-statusline.sh` asserting `grep <= 1`, `awk == 0`, `date == 0`, outer `git <= 1`, `jq <= 3`.

## Open questions

None — all design decisions settled above.

## Node diagram

```text
[read.1 - fast-quest-read]
  (Cli --fast flag + E_USAGE on writes,
   Store.list_nodes_direct,
   Render.quest_view created_at & ~include_changes:false,
   Render.print_verdict ~skip_version_check:true,
   completions + unit/g.sh/completion.sh tests)
                      |
                      v
[status.1 - fast-agy-statusline]
  (bounded read -t 2 stdin, single grep -l,
   1 git rev-parse, 0 awk / 0 date,
   bp3 q r --fast + older-binary fallback,
   single rollup jq + 50-quest fork-count regression test)
```
