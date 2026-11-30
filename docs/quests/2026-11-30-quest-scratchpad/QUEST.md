---
status: proposed
home_repo: bp3
date: 2026-11-30
bump: minor
---

# Quest Scratchpad (`2026-11-30-quest-scratchpad`)

**TL;DR**
Add a quest-scoped, append-only, `Unix.lockf`-guarded JSONL scratchpad stored at `<git-common-dir>/bp3/scratchpad/<quest>.jsonl`, operated through top-level `bp3 scratchpad add|resolve|read <quest>` (owner-signed `CONSTRAINTS.md` surface), surfaced read-only for unresolved `gotcha` entries in `bp3 warden <quest>`, and strictly isolated from cold-grader briefs.

**ELI5**
During a long `/induct` or `/induct-yolo` run, an author session can cross 400k+ tokens and compact — or hand off to another worker — losing live invariants, tricky build gotchas, and half-finished TODOs unless it pollutes git commits with temporary markdown notes. `bp3 scratchpad` gives authors a fast, typed, concurrency-safe notepad stored inside `.git/bp3/` (shared across all desks, invisible to `git status`/`git diff`, and strictly off-limits to cold graders so reviews stay independent). Unresolved `gotcha` entries also show up in `bp3 warden <quest>` so recurring friction turns into post-quest harness fixes.

## Context

Implements open **Ticket `#13`** (`predictor`, filed `2026-11-27` after `2026-11-25-house-spec-ir` where an unattended `/induct-yolo` author session crossed 462k tokens across 5 nodes before compaction).

### Owner design decisions (2026-11-30)

| Question | Owner's exact words | Locked decision |
|---|---|---|
| CLI surface (`CONSTRAINTS.md`) | `"Top-level bp3 scratchpad add|resolve|read <quest> (matches Ticket #13 text; adds bp3 scratchpad to CONSTRAINTS.md Surfaces with your sign-off)"` | Top-level `bp3 scratchpad`; `core.1` updates `CONSTRAINTS.md` Surfaces + Sign-off log quoting these words. |
| Storage backend | `"Append-only Unix.lockf JSONL at <git-common-dir>/bp3/scratchpad/<quest>.jsonl (shared across all desks like quest-sessions, zero git diff, sandbox-friendly)"` | `<git-common-dir>/bp3/scratchpad/<quest>.jsonl` + `.lock` via OCaml `Unix.lockf` (`F_LOCK`). |
| Warden surfacing | `"Include Warden surfacing in v1 (expose unresolved gotcha entries as read-only metadata in bp3 warden <quest>)"` | `warden.1` surfaces active `gotcha` entries in `bp3 warden <quest>` JSON (`scratchpad_gotchas`) and table header without adding findings. |

Close Ticket `#13` via `bp3 ticket done` upon landing/promotion.

## Terms

| Term | Meaning & exact spelling |
|---|---|
| `bp3 scratchpad` | Top-level CLI door (`add`, `resolve`, `read`) added to `CONSTRAINTS.md` Surfaces (`bp3 CLI`). |
| `scratchpad.jsonl` | Per-quest append-only JSONL file at `<git-common-dir>/bp3/scratchpad/<quest>.jsonl` (sibling `.jsonl.lock` for `Unix.lockf`). |
| `kind` | Typed entry category: `fact \| gotcha \| handoff \| todo \| decision` (default `fact` on `add`). |
| `key` | Optional latest-wins upsert key (`--key <k>`); adding with an existing `key` supersedes prior state (and reopens if previously resolved). |
| `id` | Deterministic monotonic entry ID (`sp-1`, `sp-2`, ...) assigned under lock on append, allowing unkeyed entries to be resolved via `--id`. |
| `active` | Boolean state (`true` on `add`, `false` on `resolve`); `--active` filters `read` to live entries only. |
| `scratchpad_gotchas` | Read-only JSON array on `bp3 warden` output containing active `kind="gotcha"` scratchpad entries for the audited quest(s). |

## Inputs

| Input | Source & precedence |
|---|---|
| `bp3 scratchpad add <quest> [...]` | Flags `--node`, `--kind` (default `fact`), `--key`, `--refs <a,b>` / `--ref <p>`, `--author` (default `Store.identity ()`), plus mutually exclusive `--body <text>` or `--json <raw\|@->`. |
| `bp3 scratchpad resolve <quest> (--key <k> \| --id <id>) [--reason <text>]` | Resolves an existing entry (by key or id) by appending an `active: false` record; `E_NOT_FOUND` (exit 2) if absent. |
| `bp3 scratchpad read <quest> [--active] [--node <n>] [--kind <k>] [--format json\|md]` | Reads folded entries from `<git-common-dir>/bp3/scratchpad/<quest>.jsonl` (returns empty list if file does not exist yet). |
| `<git-common-dir>/bp3/scratchpad/<quest>.jsonl` | Shared across main repo and all worktree desks via `Gitx.git_common_dir ()` (`Unix.realpath`). |

## Outputs

| Output | Shape |
|---|---|
| `bp3 scratchpad add` JSON | `{"ok": true, "quest": "<q>", "entry": {id, ts, node, author, kind, key, body, refs, active: true}}` (exit `0`). |
| `bp3 scratchpad resolve` JSON | `{"ok": true, "quest": "<q>", "entry": {id, ts, node, author, kind, key, body, refs, active: false, resolved_at, resolution}}` (exit `0`). |
| `bp3 scratchpad read` JSON / Markdown | JSON: `{"ok": true, "quest": "<q>", "count": N, "active_count": M, "entries": [...]}`. Markdown (`--format md`): compact compaction-reload digest grouped/labeled by `[kind]` with `key`, `node`, `refs`, and `body`. |
| Error verdicts | `E_USAGE` (exit `2`) on invalid slug/kind/flags/JSON; `E_NOT_FOUND` (exit `2`) on resolve of unknown key/id; `E_IO` (exit `1`) on filesystem failure. |
| `bp3 warden <quest>` JSON / table | Adds read-only `"scratchpad_gotchas": [...]` array (active `kind="gotcha"` entries only) and table header suffix `"(N open gotchas)"` when `N > 0`; zero effect on `findings` or `counts`. |
| Cold-grader brief (`bp3 q <q> n <n> brief`) | Strictly unchanged — zero reads of `Scratchpad` or `Scratchpad_io`. |

## Acceptance gates (design trace)

```text
1. Author writes invariants & gotchas across compaction:
   bp3 scratchpad add q-demo --node node-a-1 --kind gotcha --key mac-symlink \
     --refs src/quest/hooks.ml --body "Use canon_path_deep on nonexistent targets"
   -> appends sp-1 to .git/bp3/scratchpad/q-demo.jsonl under Unix.lockf; git status --short is empty.
   bp3 scratchpad add q-demo --node node-a-1 --kind gotcha --key mac-symlink \
     --body "Use canon_path_deep for /var -> /private/var"
   -> appends sp-2; fold keeps latest active state for key "mac-symlink".
   bp3 scratchpad read q-demo --active --format md
   -> renders compact reload summary showing only latest active entry (sp-2).

2. Cold-grader isolation (hard rail):
   bp3 q q-demo n node-a-1 brief > before.json
   bp3 scratchpad add q-demo --node node-a-1 --kind handoff --body "SECRET AUTHOR HINT"
   bp3 q q-demo n node-a-1 brief > after.json
   -> diff before.json after.json is empty (byte-for-byte identical).

3. Concurrent writers (16 parallel processes):
   16 subshells concurrently run bp3 scratchpad add q-demo --kind fact --body "note-$i"
   -> all 16 exit 0, JSONL has 16 intact valid JSON lines with 16 distinct sequential IDs.

4. Warden surfacing + resolution:
   bp3 warden q-demo -> JSON .scratchpad_gotchas has length 1 (mac-symlink), .counts.total unchanged.
   bp3 scratchpad resolve q-demo --key mac-symlink --reason "fixed in hooks.ml"
   bp3 warden q-demo -> JSON .scratchpad_gotchas has length 0.
```

**Checks that prove it:**
- `make check` (`scripts/check-constraints`, `dune build`, `dune test` including `test_scratchpad.ml` and `test_warden.ml`)
- `make check-full` (all suites including `test/scratchpad.sh`, `test/warden.sh`, `test/completion.sh`, `test/skills.sh`)

## Goal and why

Give long-running and multi-author quest sessions a structured, deterministic, git-clean working memory that survives context compactions and feeds recurring `gotcha` items into `bp3 warden` — without ever polluting commits or contaminating cold-grader independence.

## Success picture

- `CONSTRAINTS.md` documents `bp3 scratchpad` with the owner's 2026-11-30 sign-off row and `scripts/check-constraints` passes.
- `bp3 scratchpad add|resolve|read <quest>` handles flags, `--json`, upsert `--key`, `--id` resolve, `--active`/`--node`/`--kind` filters, and `--format json|md`.
- 16 concurrent writers append cleanly under `Unix.lockf` with zero torn lines; working tree stays clean (`git status --short` empty).
- `bp3 q <quest> n <node> brief` is proven byte-identical before and after scratchpad writes.
- `bp3 warden <quest>` surfaces active `gotcha` entries read-only in `scratchpad_gotchas` with zero defect-count inflation.
- Skills (`induct`, `induct-yolo`, `warden`, `using-bp3`) and guides (`AGENTS.md`, `CLAUDE.md`) document the workflow cleanly and `make check-full` passes 100%.

## Scope

| In | Out |
|---|---|
| `CONSTRAINTS.md` Surfaces + Sign-off log update for `bp3 scratchpad` | Storing scratchpad in `bp3.sqlite` or committing it to git refs/branches |
| Pure `Scratchpad` (`src/quest/scratchpad.ml`) + locked `Scratchpad_io` (`src/quest/scratchpad_io.ml`) | Auto-pruning or expiring scratchpad files on `bp3 release` (keep history readable post-land) |
| Top-level `bp3 scratchpad add\|resolve\|read` in `src/quest/main.ml` + bash/zsh completions | Emitting Warden defect findings (`Major`/`Minor`) from scratchpad entries (read-only metadata only) |
| Read-only `scratchpad_gotchas` metadata in `bp3 warden <quest>` JSON and table header | Injecting scratchpad text into cold-grader briefs (explicitly forbidden) |
| `test/unit/test_scratchpad.ml`, `test/scratchpad.sh` (in `test/suites.tsv`), `test/warden.sh`, `test/completion.sh` | Cross-repo global scratchpads (strictly quest-scoped per repo) |
| Separate skill/guide node (`skills.1`) updating `induct`, `induct-yolo`, `warden`, `using-bp3`, `AGENTS.md`, `CLAUDE.md`, `test/skills.sh` | Changing `ledger.jsonl`, `state.yaml`, or `metrics.jsonl` schemas |

## Human touchpoints

None during build — all three design decisions and `CONSTRAINTS.md` sign-off were given by the owner on 2026-11-30. Human promotes via `bp3 release` and closes Ticket `#13`.

## Nodes

### Milestone: core

| Node | Kind | Lane | Intent | Depends on | Record |
|---|---|---|---|---|---|
| `core.1 - scratchpad-store-and-constraints` | `code` | `standard` | Record `bp3 scratchpad` sign-off in `CONSTRAINTS.md`, build pure `Scratchpad` codec/fold/render (`src/quest/scratchpad.ml`), `Unix.lockf` store (`src/quest/scratchpad_io.ml`), and unit/QCheck2 tests. | none | [NODE.md](nodes/node-core-1-scratchpad-store-and-constraints/NODE.md) |

### Milestone: cli

| Node | Kind | Lane | Intent | Depends on | Record |
|---|---|---|---|---|---|
| `cli.1 - scratchpad-cli-completions-and-isolation` | `code` | `standard` | Wire top-level `bp3 scratchpad add\|resolve\|read` in `main.ml`, add bash/zsh completions, and prove concurrent safety + cold-grader brief isolation in `test/scratchpad.sh`. | `core.1 - scratchpad-store-and-constraints` | [NODE.md](nodes/node-cli-1-scratchpad-cli-completions-and-isolation/NODE.md) |

### Milestone: warden

| Node | Kind | Lane | Intent | Depends on | Record |
|---|---|---|---|---|---|
| `warden.1 - surface-scratchpad-gotchas-in-warden` | `code` | `standard` | Surface active `gotcha` scratchpad entries read-only in `bp3 warden <quest>` JSON (`scratchpad_gotchas`) and table header without creating defect findings. | `core.1 - scratchpad-store-and-constraints` | [NODE.md](nodes/node-warden-1-surface-scratchpad-gotchas-in-warden/NODE.md) |

### Milestone: skills

| Node | Kind | Lane | Intent | Depends on | Record |
|---|---|---|---|---|---|
| `skills.1 - document-scratchpad-in-skills-and-guides` | `code` | `micro` | Document `bp3 scratchpad`, compaction reload, cold-grader isolation, and Warden `scratchpad_gotchas` in skills, `AGENTS.md`, `CLAUDE.md`, and `test/skills.sh`. | `cli.1 - scratchpad-cli-completions-and-isolation`, `warden.1 - surface-scratchpad-gotchas-in-warden` | [NODE.md](nodes/node-skills-1-document-scratchpad-in-skills-and-guides/NODE.md) |

## Scorecard

| Metric | Target |
|---|---|
| Upsert & fold laws | 200+ QCheck2 cases pass for roundtrip, latest-wins upsert, resolve, and filter laws |
| Concurrent writes | 16 parallel `bp3 scratchpad add` writers -> 16 valid JSONL lines, 0 torn writes, 16 unique IDs |
| Git cleanliness | `git status --short` empty after `add` and `resolve` |
| Cold-grader firewall | `bp3 q <q> n <n> brief` byte-identical before and after scratchpad writes |
| Warden surfacing | Active `gotcha` entries appear in `scratchpad_gotchas`; resolved/non-gotcha excluded; `counts.total` unchanged |
| Gate | `make check-full` 100% green |

## Risks and red chair

### Constraints pass (`CONSTRAINTS.md`)
- **Languages/libraries added:** none (`stdlib`, `unix` (`Unix.lockf`), `yojson`, `ounit2`, `qcheck-core` are already in `CONSTRAINTS.md`).
- **Surface added:** `bp3 scratchpad` added to `CONSTRAINTS.md` Surfaces (`bp3 CLI`). Owner signed off explicitly on 2026-11-30 (quoted verbatim in Context above); `core.1` names `CONSTRAINTS.md` in its `Output` and appends the Sign-off log row alongside the Surfaces update.

### Common-sense pass (`CONTEXT.md`)
- `CONTEXT.md` Q2: *"Agents are less likely to inappropriately change or overwrite JSON files compared to Markdown files"* (Anthropic long-running harnesses), and concurrent writers need serialized writes (`Unix.lockf` on append-only JSONL avoids daemons while staying repo-local and greppable). `CONTEXT.md` Review loops: *"Reviewers aren't told who wrote the code, because that can bias it"* — directly motivates the hard cold-grader brief isolation rail.

### Source red-chair pass (attacking Ticket `#13`)
1. **[Major — settled in design] Ticket `#13` said `scratchpad.jsonl next to ledger.jsonl`, but `ledger.jsonl` lives on an orphan git branch (`refs/heads/bp3/quest/<q>`), not the working tree.**
   - *Attack:* Writing `scratchpad.jsonl` into `docs/quests/<q>/` would dirty `git status` and fail `handoff`'s clean-tree gate; writing to git refs on every author note would create git-ref lock contention across parallel writers.
   - *Settlement:* Store at `<git-common-dir>/bp3/scratchpad/<quest>.jsonl` with sibling `.jsonl.lock` (`Unix.lockf`), matching `.git/bp3/quest-sessions/<quest>.jsonl` — shared across desks, invisible to git diffs, sandbox-friendly.
2. **[Major — settled in design] Top-level `bp3 scratchpad` requires explicit `CONSTRAINTS.md` sign-off and node `Output` listing.**
   - *Attack:* Without owner sign-off and explicit `CONSTRAINTS.md` in `core.1` `Output`, a cold grader will reject the commit as an owner-class violation (`Brief.rules`).
   - *Settlement:* Owner signed off explicitly on 2026-11-30; `core.1` names `CONSTRAINTS.md` in its `Output` and records the Sign-off log row verbatim.
3. **[Major — settled in design] Path traversal via `<quest>` slug and torn/corrupt lines from a killed process.**
   - *Attack:* Passing `../../evil` as `<quest>` could write outside `.git/bp3/scratchpad/`; a partial line from a crashed writer could break `read` or `bp3 warden`.
   - *Settlement:* Enforce `Store.valid_slug quest` (`E_USAGE` exit 2) before path derivation; `Scratchpad.parse_jsonl` skips malformed lines resiliently without crashing reads; writes hold `Unix.lockf F_LOCK` and write a single newline-terminated JSON line.
4. **[Major — settled in design] Accidental leakage of author scratchpad notes into cold-grader briefs.**
   - *Attack:* If `Brief` or a shared quest-view helper ever includes scratchpad entries, cold graders lose independence.
   - *Settlement:* `Brief` (`src/quest/brief.ml`) never touches `Scratchpad` or `Scratchpad_io`, and `cli.1` commits an automated byte-equality test in `test/scratchpad.sh`.

## Open questions

None — all design decisions and `CONSTRAINTS.md` sign-off settled on 2026-11-30.

## Node diagram

```text
          [core.1 - scratchpad-store-and-constraints]
           (CONSTRAINTS.md sign-off, Scratchpad pure,
            Scratchpad_io Unix.lockf, test_scratchpad.ml)
                       /                 \
                      v                   v
[cli.1 - scratchpad-cli-completions-    [warden.1 - surface-scratchpad-
 and-isolation]                          gotchas-in-warden]
 (main.ml CLI, bash/zsh completions,     (Warden.quest_evidence + to_json/
  test/scratchpad.sh: 16x concurrent +    to_table read-only gotchas,
  byte-identical brief isolation)         test_warden.ml + test/warden.sh)
                       \                 /
                        v               v
          [skills.1 - document-scratchpad-in-skills-and-guides]
           (induct, induct-yolo, warden, using-bp3,
            AGENTS.md, CLAUDE.md, test/skills.sh)
```
