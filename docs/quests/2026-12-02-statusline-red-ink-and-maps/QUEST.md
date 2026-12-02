---
status: proposed
home_repo: bp3
date: 2026-12-02
bump: minor
---

# Per-Session Statusline for Red-Ink and Maps (`session_to_statusline`)

TL;DR
Fix all three compounding bugs that hide `/red-ink` sessions on `agy`'s statusbar (hook matcher dropping `write_file`/`edit_file`, `cp` working copies ignored by `hooks.ml`, and draft-desk working copies missing on `master`'s `cwd`) and add fast per-session Map tracking and rendering (`bp3: map:<m> [...]` and `bp3: map:<m> > <quest> [...]`), backed by a clean-cut typed `session_to_statusline` record at `<git-common-dir>/bp3/session-to-statusline/<sid>.json` (**no legacy `bp3/sessions/` fallback**) and an `O(map)` `bp3 map r --fast` read mode with single-flight caching.

ELI5
When you open several terminals in `bp3`, each terminal's statusbar should show what *that specific session* is doing — whether it is red-inking a quest inside a draft desk, building a quest, or orchestrating a multi-quest map. Today, `/red-ink` disappears on `agy` because `agy` only tells `bp3` about shell commands (not file edits), `bp3` ignores `cp`, and `bp3` forgets which draft folder holds the `.red-ink.md` copy; meanwhile maps aren't tracked on the statusbar at all. This quest fixes every piece cleanly in one typed per-session table (`session-to-statusline/`) and adds a fast cached map reader so parallel terminals stay instant and never time out.

## Terms

| Term | Meaning (exact code / data spelling) |
|---|---|
| `session_to_statusline` | Typed OCaml record in `src/quest/hooks.ml` storing one session's active statusline target (`sts_session_id`, `sts_target_kind`, `sts_quest`, `sts_map`, `sts_mode`, `sts_desk`, `sts_red_ink_path`, `sts_updated_ts`). |
| `session-to-statusline/` | Machine-local directory `<canon(git-common-dir)>/bp3/session-to-statusline/` holding `<sanitized_sid>.json` files; clean-cut replacement for `bp3/sessions/` with **zero legacy fallback**. |
| `target_kind` | JSON field `"quest" \| "map"` inside `<sid>.json` discriminating whether the session is bound to a quest or a multi-quest map. |
| `mode` | JSON field `"induct" \| "red-ink" \| "map"` inside `<sid>.json` selecting the statusbar renderer. |
| `desk` | JSON field (`string \| null`) holding the canonical worktree/draft-desk root when a `red-ink` working copy lives outside `gate_root` (e.g. `~/.bp3/desks/<repo>/drafts/red-ink-<slug>`); verified to share `git-common-dir` with `gate_root`. |
| `red_ink_path` | JSON field (`string \| null`) holding the repo-relative working copy path (e.g. `docs/quests/<q>/QUEST.red-ink.md`, `docs/quests/<q>/QUEST.2b-reviewed.md`, `docs/quests/<q>/quest.red-ink.json`, `docs/maps/<m>/map.red-ink.json`, or `map.2b-reviewed.json`), verified at `${s_desk:-$root}/$s_rpath`. |
| `bp3 map r --fast` | Read-only flag on `bp3 map r\|read` (`src/map/quest_map_io.ml`) that skips repo-wide `version_ahead()` scans (`~skip_version_check:true`) and `Quest_map.check` glob-overlap DP / icebox disk reads while keeping `Quest_map.evaluate` rollup counts and waves identical. |
| `map_ref_stamp` | Pure-bash (0-fork) cache fingerprint in `scripts/agy-statusline` over `refs/heads/map/<m>`, loose refs of the map's quests (`refs/heads/bp3/quest/<q>` and `node/<q>/*`), and `docs/maps/<m>/map.json` byte size for instant cache invalidation. |
| `cache/map-<key>.tsv` | Shared single-flight map rollup cache at `<common_dir>/bp3/cache/map-<key>.tsv` guarded by `acquire_lock`/`release_lock` (`O(1)` `bp3` calls across parallel `agy` terminals). |
| `plan_agy_hooks_merge` | Pure hook planner in `src/skills/skills.ml` generating `~/.gemini/config/hooks.json` with `"matcher": "run_command\|write_file\|edit_file"` on `PreToolUse` and `PostToolUse`. |

## Inputs

| Input | Source & Precedence |
|---|---|
| Hook event stdin JSON | `agy` (`conversationId`, `hookEventName`, `cwd`, `toolCall.name`, `toolCall.args.{CommandLine,Path,TargetFile,AbsolutePath,path}`), Claude Code (`session_id`, `hook_event_name`, `tool_input.{command,file_path,path}`), or Pi. |
| Statusline stdin JSON | `agy` `statusLine` payload (`cwd` / `workspace.current_dir`, `session_id // conversation_id // conversationId`, `transcript_path`, `context_window.*`), read via bounded `read -r -t 2 -d ''`. |
| Session record | `<canon(git-common-dir)>/bp3/session-to-statusline/<sanitized_sid>.json` (precedence 1 when a session ID is present; **no fallback** to `bp3/sessions/`). |
| Git branch fallback | `quest/<slug>` or `map/<slug>` from single `git -C "$cwd" rev-parse --show-toplevel --git-common-dir --abbrev-ref HEAD` (precedence 2 when unbound). |
| Map rollup JSON | `bp3 map r <m> --fast` (falling back to `bp3 map r <m>` if an older binary returns `E_USAGE`), cached at `<common_dir>/bp3/cache/map-<key>.tsv` (`BP3_STATUSLINE_CACHE_TTL`, default `5`s). |
| CLI flags | `bp3 map r\|read [<slug>] [--branch <ref>] [--format json\|table] [--fast]` (`--fast` refused with `E_USAGE` on `list\|ls\|diagram\|check\|wave` or if duplicated). |

## Outputs

| Output | Shape / Contract |
|---|---|
| `bp3 map r <slug> --fast` | Same JSON schema as `bp3 map r <slug>` (`ok`, `map`, `tracks`, `quests`, `waves`, `ready`, `in_flight`, `ready_to_promote`, `landed_in_map`, `landed`, `canceled`, `starved`, `icebox`) with `warnings: []` and no `W_VERSION_AHEAD`; exit `0` (`E_USAGE` exit `2` on invalid verbs / duplicate flag). |
| `<common_dir>/bp3/session-to-statusline/<sid>.json` | Atomic JSON file (`session_id`, `target_kind`, `quest`, `map`, `mode`, `desk`, `red_ink_path`, `updated_ts`); unlinked on matching full release / map desk release / draft desk land or release, and pruned after 24h on `SessionStart`. |
| `~/.gemini/config/hooks.json` (`bp3` block) | `PreToolUse` and `PostToolUse` matcher updated from `"run_command"` to `"run_command\|write_file\|edit_file"` on `bp3 skills install`. |
| Statusline — quest red-ink | `bp3: <quest> [red-ink] \| ctx ...` (even when `cwd` is `master` and working copy lives in a draft desk). |
| Statusline — map red-ink | `bp3: map:<m> [red-ink] \| ctx ...`. |
| Statusline — map progress | `bp3: map:<m> [███░░░░░] <done>/<total> (<pct>%) \| W1: <detail> \| ctx ...` (drops to `bp3: idle` when map status is `landed` or `canceled`). |
| Statusline — map-backed quest | `bp3: map:<m> > <quest> [████░░░░] <landed>/<total> (<pct>%) \| <node> \| <wall> \| ctx ...`. |
| Statusline — unbound / legacy-only | `bp3: idle \| ctx ...` (legacy files under `bp3/sessions/` are ignored; always exits `0` fail-open). |

## Acceptance gates (design trace)

### End-to-end worked trace (design trace — fails today)

```text
# 0. Today's failures (verified on master 54919e82, v0.19.0):
#    - src/skills/skills.ml:185 wires matcher="run_command" only (write_file/edit_file never hit bp3 q hooks)
#    - src/quest/hooks.ml:223-245 ignores cp, bp3 map, desk prepare --map, desk prepare --quest --base map/<m>, desk land --draft
#    - src/quest/hooks.ml:518 hardcodes "desk": null and writes bp3/sessions/<sid>.json
#    - src/map/quest_map_io.ml:322-393 rejects --fast with E_USAGE and runs version_ahead() + Quest_map.check on every bp3 map r
#    - scripts/agy-statusline:438-452 reads bp3/sessions/, checks only $root/$s_rpath, and has no map renderer

# 1. Session A runs /red-ink on quest q1 in a draft desk from master cwd:
agy PostToolUse write_file Path=<draft-desk>/docs/quests/q1/QUEST.red-ink.md (cwd=<repo>)
  -> hooks.ml verifies bp3_common_dir(draft-desk) == bp3_common_dir(repo)
  -> writes <common_dir>/bp3/session-to-statusline/sess-A.json:
     {"session_id":"sess-A","target_kind":"quest","quest":"q1","map":null,"mode":"red-ink",
      "desk":"<draft-desk>","red_ink_path":"docs/quests/q1/QUEST.red-ink.md","updated_ts":...}
agy-statusline (sid=sess-A, cwd=<repo>)
  -> checks [ -f "<draft-desk>/docs/quests/q1/QUEST.red-ink.md" ] -> true!
  -> prints: bp3: q1 [red-ink] | ctx 120k/1.0M (12%)

# 2. Session A finishes /red-ink and lands the draft desk:
agy PostToolUse run_command 'bp3 harness desk land --draft red-ink-q1'
  -> hooks.ml unlinks <common_dir>/bp3/session-to-statusline/sess-A.json
agy-statusline (sid=sess-A, cwd=<repo>) -> prints: bp3: idle | ctx 120k/1.0M (12%)

# 3. Session B orchestrates map demo on master cwd:
agy PostToolUse run_command 'bp3 map wave demo'
  -> writes session-to-statusline/sess-B.json: {target_kind:"map", map:"demo", mode:"map", ...}
agy-statusline (sid=sess-B, cwd=<repo>)
  -> calls bp3 map r demo --fast once, caches in cache/map-<key>.tsv
  -> prints: bp3: map:demo [███░░░░░] 2/5 (40%) | W1: 1 active, 2 in-map | ctx 80k/1.0M (8%)

# 4. Session C builds quest q1 off map/demo:
agy PostToolUse run_command 'bp3 harness desk prepare --quest q1 --base map/demo'
agy PostToolUse run_command 'bp3 q q1 n n1 e handoff --commit <sha> --reason ok'
  -> hooks.ml preserves map="demo" on same-quest q1 update
agy-statusline (sid=sess-C, cwd=<repo>)
  -> prints: bp3: map:demo > q1 [████░░░░] 1/2 (50%) | n2 (todo c1) | 4m | ctx 200k/1.0M (20%)

# 5. Session D has ONLY an old legacy file in bp3/sessions/sess-D.json:
agy-statusline (sid=sess-D, cwd=<repo>) -> ignores bp3/sessions/, prints: bp3: idle | ctx ...
```

### Verification block

```yaml
objective: >
  Make /red-ink (including draft desks and cp) and multi-quest Maps render accurately
  per session on scripts/agy-statusline using the clean-cut session_to_statusline table
  at <git-common-dir>/bp3/session-to-statusline/<sid>.json (no legacy fallback) and
  cached O(map) bp3 map r --fast rollups.
prove by:
  - make check (dune build, lint, shellcheck, check-skills, unit + QCheck2 tests)
  - bash test/map.sh (bp3 map r --fast parity, W_VERSION_AHEAD & check skip, E_USAGE on non-read verbs)
  - bash test/hooks.sh (session-to-statusline across agy/claude, write_file/edit_file/cp, draft desks, maps, parent-map preservation, clean release/draft unlinks)
  - bash test/skills.sh (agy hooks.json installs matcher "run_command|write_file|edit_file")
  - bash test/agy-statusline.sh (draft-desk quest/map red-ink, map mode, map/<slug> fallback, map:<m> > <quest> breadcrumb, legacy bp3/sessions/ ignored, 5-way concurrent cold map cache bp3==1 & 0 stderr, older-bp3 fallback)
  - bash test/completion.sh (bash + zsh map r --fast completions)
  - git grep -n 'bp3/sessions' -- src/ scripts/ test/ (0 hits)
  - make check-full (all suites green)
done when: >
  Every command above exits 0, zero bp3/sessions/ references exist in src/, scripts/, or test/,
  and all new per-session red-ink and map cases pass deterministically.
```

## Goal and why

After shipping `v0.16.0` (fast statusline) and `v0.17.0` (multi-quest Maps), two daily-driver gaps immediately bit live sessions:

1. **`/red-ink` is invisible on `agy`'s statusbar** due to three compounding bugs:
   - `src/skills/skills.ml:185` configures `agy`'s `PreToolUse` / `PostToolUse` hook matcher as `"run_command"` only — so `write_file` and `edit_file` calls on `QUEST.red-ink.md` never invoke `bp3 q hooks`.
   - `src/quest/hooks.ml:223-245` only inspects `bp3` commands inside `run_command` — so creating a working copy via `cp ... QUEST.red-ink.md` (or `cd <draft> && cp ...`) is also silently dropped.
   - `/red-ink` runs inside an isolated draft desk (`~/.bp3/desks/<repo>/drafts/red-ink-<slug>`), while `agy`'s `cwd` stays on `master`. Because `hooks.ml:518` hardcodes `"desk": null` and `scripts/agy-statusline:452` checks only `[ -f "$root/$s_rpath" ]`, even a written binding drops straight to `bp3: idle`.
2. **Multi-quest Maps (`v0.17.0`) have no statusbar presence**:
   - `hooks.ml` ignores `bp3 map ...`, `desk prepare --map <m>`, `desk prepare --quest <q> --base map/<m>`, `release --map <m>`, and `docs/maps/<m>/map*.json`.
   - `bp3 map r` currently runs `Store.version_ahead ()` (O(all-repo-history) ledger scans) and `Quest_map.check` (glob-overlap DP) on every call — too slow to call uncached from a 5-second-timeout statusbar across parallel terminals.
   - `scripts/agy-statusline` cannot render map progress bars, map red-ink, or parent-map breadcrumbs (`map:<m> > <quest>`).

The owner explicitly chose the name `session_to_statusline` / `<git-common-dir>/bp3/session-to-statusline/<sid>.json` (avoiding collision with the first-class `bp3 map` noun) and mandated **no legacy fallback** to `bp3/sessions/`.

## Success picture

- Starting `/red-ink` in an `agy` session (via `write_file`, `edit_file`, or `cp` — either in-repo or in a draft desk) immediately shows `bp3: <quest> [red-ink]` (or `bp3: map:<m> [red-ink]`) in *only that session's* statusbar, and drops cleanly to `bp3: idle` when the working copy is adopted or the draft desk lands/releases.
- Running `bp3 map r|wave|check|diagram`, preparing a `map/<m>` desk, or editing `docs/maps/<m>/map.json` immediately shows `bp3: map:<m> [bar] <done>/<total> (<pct>%) | W1: ...` for that session, powered by cached `bp3 map r <m> --fast` with `O(1)` subprocesses across parallel terminals.
- Running a quest off `--base map/<m>` renders `bp3: map:<m> > <quest> [bar] ...` and preserves the `map:<m>` parent breadcrumb across subsequent `bp3 q <q>` commands.
- Zero code or tests read or write `<git-common-dir>/bp3/sessions/` — clean cut to `session-to-statusline/`.

## Scope

| In | Out |
|---|---|
| `bp3 map r\|read --fast` (`src/map/quest_map_io.ml`, completions, `test/map.sh`, `test/completion.sh`) | Changing `bp3 map check`, `wave`, `diagram`, or `list` semantics (they refuse `--fast` with `E_USAGE`) |
| Typed `session_to_statusline` record & `<git-common-dir>/bp3/session-to-statusline/<sid>.json` in `src/quest/hooks.ml` with **no legacy `bp3/sessions/` fallback** | Backwards-compatible fallback to `bp3/sessions/` (explicitly rejected by owner) |
| `plan_agy_hooks_merge` matcher expansion to `"run_command\|write_file\|edit_file"` in `src/skills/skills.ml` | Adding `read_file` or `PreInvocation` hooks or `/red-chair` tracking (explicitly out of scope; owner clarified `/red-ink`) |
| Draft-desk `desk` resolution + same-repo `git-common-dir` verification for `write_file`/`edit_file`/`cp` (quest & map red-ink) | Arbitrary non-git file tracking outside the current repository's worktrees |
| Per-session Map tracking, `--base map/<m>` parent-map breadcrumb preservation, and map-only repo support (`docs/maps/`) | Editing any skill prompt markdown under `skills/` (zero skill markdown files mention `bp3/sessions/` or need changes) |
| Cached map renderer (`cache/map-<key>.tsv` + `map_ref_stamp`), draft-desk `red-ink` check, and `map/<slug>` branch fallback in `scripts/agy-statusline` | Storing statusline bindings in `bp3.sqlite` or running a background daemon |

## Human touchpoints

Irreducible human actions only (every check and fixture runs deterministically via scripts):

| Touchpoint | Why only the human can do it |
|---|---|
| Approve quest / start `/induct` (or `/induct-yolo`) | Owner decides when to spend compute on implementation. |
| Promote & release (`BP3_DECIDER=human bp3 release 2026-12-02-statusline-red-ink-and-maps`) | Owner-gated promotion & release; auto-runs `bp3 skills install` to refresh `~/.gemini/config/hooks.json`. |
| Restart already-open `agy` sessions after release (optional, for live reload) | Running `agy` processes load `~/.gemini/config/hooks.json` at session startup; only the human owns their open terminals. |

## Nodes

### Milestone: map

| Node | TL;DR |
|---|---|
| [map.1 - fast-map-read](nodes/node-map-1-fast-map-read/NODE.md) | Add read-only `--fast` to `bp3 map r\|read` skipping `version_ahead()` and `Quest_map.check` DP/icebox reads, plus completions & tests (`test/map.sh`, `test/completion.sh`). |

### Milestone: hooks

| Node | TL;DR |
|---|---|
| [hooks.1 - session-to-statusline](nodes/node-hooks-1-session-to-statusline/NODE.md) | Clean-cut `session_to_statusline` table at `<git-common-dir>/bp3/session-to-statusline/<sid>.json`, expand `agy` hooks matcher to `run_command\|write_file\|edit_file`, capture draft-desk `red-ink` (`write_file`/`edit_file`/`cp`), maps, parent-map breadcrumbs, and release/draft cleanup. |

### Milestone: status

| Node | TL;DR |
|---|---|
| [status.1 - red-ink-and-map-render](nodes/node-status-1-red-ink-and-map-render/NODE.md) | Switch `scripts/agy-statusline` strictly to `session-to-statusline/` (no legacy fallback), resolve draft-desk `red-ink` for quests & maps, render cached `bp3 map r --fast` progress bars + `map/<slug>` fallback + `map:<m> > <quest>` breadcrumbs, and lock concurrency/fallback tests in `test/agy-statusline.sh`. |

## Scorecard

| Dimension | Today (`v0.19.0`, `54919e82`) | Target | Verified by |
|---|---|---|---|
| `agy` `red-ink` via `write_file`/`edit_file` in draft desk | Invisible (`bp3: idle`) — matcher drops file tools & `desk` is `null` | `bp3: <quest> [red-ink]` on that session only | `test/skills.sh`, `test/hooks.sh`, `test/agy-statusline.sh` |
| `agy` `red-ink` via `cd <draft> && cp ... QUEST.red-ink.md` | Invisible (`bp3: idle`) — `cp` ignored | `bp3: <quest> [red-ink]` with exact draft `desk` | `test/unit/test_hooks.ml`, `test/hooks.sh`, `test/agy-statusline.sh` |
| Map statusbar rendering (session + `map/<slug>` worktree) | Unsupported (`bp3: idle`) | `bp3: map:<m> [bar] <done>/<total> (<pct>%) \| ...` | `test/agy-statusline.sh` |
| Map-backed quest breadcrumb (`--base map/<m>`) | Lost (`bp3: <quest>`) | `bp3: map:<m> > <quest> [bar] ...` preserved across `bp3 q` | `test/hooks.sh`, `test/agy-statusline.sh` |
| `bp3 map r --fast` unrelated-quest scan & glob DP | Runs `version_ahead()` + `Quest_map.check` on every call | Skips both; matches `Quest_map.evaluate` rollup | `test/map.sh` |
| 5-way concurrent cold map statusline ticks | Uncached (5× full scans) | `bp3 == 1` invocation, `0` bytes stderr | `test/agy-statusline.sh` |
| Legacy `bp3/sessions/` fallback | Active | `0` code/test references; legacy files ignored (`bp3: idle`) | `git grep`, `test/hooks.sh`, `test/agy-statusline.sh` |

## Risks and red chair

### Constraints pass (`CONSTRAINTS.md`)

- **Languages:** OCaml (`src/map/quest_map_io.ml`, `src/quest/hooks.ml`, `src/skills/skills.ml`, `test/unit/*.ml`) + Bash (`scripts/agy-statusline`, `completions/*`, `test/*.sh`) — 100% inside the signed stack.
- **Libraries:** Only existing `yojson`, `unix`, `str`, `jq` — 0 new dependencies.
- **Surfaces:** Only existing `bp3 map`, `bp3 q hooks`, `bp3 skills install`, and `scripts/agy-statusline` (`bp3 map` signed off in `v0.17.0`; `--fast` mirrors `bp3 q r --fast` from `v0.16.0`) — 0 new CLI surfaces.
- **Verdict:** Clean — no `/teach` pitch or `CONSTRAINTS.md` sign-off required.

### Common-sense pass (`CONTEXT.md`)

- Checked `CONTEXT.md` (claims dated 2026-11-19 / 2026-11-24 — < 90 days old as of 2026-12-02).
- **Q2 Storage (`CONTEXT.md`):** *"Daemons that sync state draw complaints. bp3: no daemon."* Another team might persist session bindings in SQLite (`bp3.sqlite`) or an in-memory status daemon. We keep one atomic JSON file per session under `<git-common-dir>/bp3/session-to-statusline/<sid>.json` plus single-flight TSV caches under `<git-common-dir>/bp3/cache/` so parallel terminals read state in <2ms via `jq` + pure-bash ref-stamps without spawning `bp3` or contending on a database write lock.

### Red-chair findings (design + source prompt)

Every critical and major finding is settled directly in the node specs (zero parked prose risks):

1. **[Major — settled in `hooks.1`] Subsequent `bp3 q <q>` commands wiping out the parent-map breadcrumb (`map:<m> > <q>`):**
   - *Attack:* After `bp3 harness desk prepare --quest q1 --base map/demo` sets `map = "demo"`, the very next `bp3 q q1 n n1 e handoff` has no `--base` flag and would clobber `map` back to `null`.
   - *Settlement:* When `hooks.ml` writes a `quest` binding with `sts_map = None`, it reads any existing `session-to-statusline/<sid>.json`; if `sts_target_kind = "quest"` and `sts_quest = Some q`, it preserves the existing `sts_map`. Switching to another quest clears `sts_map`.
2. **[Major — settled in `hooks.1`] Cross-repo file edits polluting the current repo's `session-to-statusline/`:**
   - *Attack:* Once `write_file|edit_file` hits `bp3 q hooks` and `desk` is extracted from absolute paths, editing `/other-repo/docs/quests/q9/QUEST.red-ink.md` while `cwd` is `repo-A` would bind `repo-A` to `repo-B`'s quest.
   - *Settlement:* Whenever extracted `desk` differs from `gate_root`, `hooks.ml` requires `bp3_common_dir_of desk = bp3_common_dir_of gate_root` (passes for all git worktrees / `~/.bp3/desks/` drafts of the same repo; rejects any foreign repo).
3. **[Major — settled in `hooks.1`] Compound `cd <draft-desk> && cp docs/quests/<q>/QUEST.md docs/quests/<q>/QUEST.red-ink.md` hiding the draft desk root:**
   - *Attack:* Parsing each shell segment in isolation sees only relative `docs/quests/<q>/QUEST.red-ink.md` and leaves `desk = null`, reproducing the exact draft-desk bug when `cwd` is `master`.
   - *Settlement:* `hooks.ml` tracks a running `cur_dir` across `split_shell_segments` (updating on `cd <dir>`) and resolves relative `cp` destination paths against `cur_dir` before extracting `(target_kind, slug, desk, red_ink_path)`.
4. **[Major — settled in `map.1` + `status.1`] Calling bare `bp3 map r` from `agy-statusline` reintroducing `v0.16.0`'s `SIGKILL` timeout storm:**
   - *Attack:* Default `bp3 map r` scans every quest ledger in git history (`version_ahead()`) and runs `O(quests^2 * globs^2)` glob-overlap DP; 5 parallel terminals would spike CPU/wall time past `agy`'s 5s kill limit.
   - *Settlement:* `map.1` adds `bp3 map r --fast` (skipping `version_ahead()`, `Quest_map.check` DP, and icebox reads) and `status.1` caches map rollups in `cache/map-<key>.tsv` behind `acquire_lock`/`release_lock` + pure-bash `map_ref_stamp`, proven by a 5-way concurrent cold-start fixture (`bp3 == 1`, 0 stderr).
5. **[Major — settled in `hooks.1` + `status.1`] Clean cut off `bp3/sessions/` with zero legacy fallback + stale global `hooks.json` matcher:**
   - *Attack:* Leaving any silent read/write to `bp3/sessions/` violates the owner's "no legacy fallback" call; forgetting to update `skills.ml` leaves `~/.gemini/config/hooks.json` stuck on `"run_command"`.
   - *Settlement:* Both `hooks.1` and `status.1` switch strictly to `session-to-statusline/` with regression tests proving planted `bp3/sessions/<sid>.json` files are ignored (`bp3: idle`) and `git grep 'bp3/sessions' src/ scripts/ test/` returns 0 hits. `hooks.1` updates `plan_agy_hooks_merge` so `bp3 skills install` (and `bp3 release`) refreshes `~/.gemini/config/hooks.json`.
6. **[Minor — accepted tradeoff] Manually deleted worktrees leave a dormant `<sid>.json` until next command or 24h `SessionStart` prune:**
   - Harmless because `red-ink` verifies `[ -f "${s_desk:-$root}/$s_rpath" ]` every tick and landed quests/maps auto-idle immediately.

## Open questions

None — all scope, naming (`session_to_statusline` / `session-to-statusline/`), clean-cut ("no legacy fallback"), and design questions were settled with the owner on 2026-12-02.

## Node diagram

```text
Wave 1 (independent, parallelizable):
  +---------------------------+        +-----------------------------------+
  | map.1 - fast-map-read     |        | hooks.1 - session-to-statusline   |
  | bp3 map r|read --fast     |        | session_to_statusline record,     |
  | (skip version_ahead + DP) |        | agy matcher + draft/cp/map hooks  |
  +-------------+-------------+        +-----------------+-----------------+
                |                                        |
                +-------------------+--------------------+
                                    |
                                    v
Wave 2:
                +----------------------------------------+
                | status.1 - red-ink-and-map-render      |
                | agy-statusline: session-to-statusline, |
                | draft red-ink, cached map bar &        |
                | map:<m> > <quest> breadcrumb           |
                +----------------------------------------+
```
