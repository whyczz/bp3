---
node: cli.1
title: scratchpad-cli-completions-and-isolation
kind: code
lane: standard
status: proposed
---

# `cli.1 - scratchpad-cli-completions-and-isolation`

**TL;DR**
Wire per-quest `bp3 q <quest> scratchpad add|resolve|read` in `src/quest/main.ml`, add bash and zsh completions, and commit fixture suite `test/scratchpad.sh` (registered in `test/suites.tsv`) proving CLI contracts, 16-way concurrent writer safety, worktree sharing, clean git status, and byte-identical cold-grader briefs.

## Acceptance gates (design trace)

```text
1. Add, upsert, read (json & md), resolve:
   bp3 q q1 scratchpad add --node node-a-1 --kind gotcha --key k1 --refs src/a.ml,src/b.ml --body "watch out"
   -> exit 0, JSON ok=true, entry.id="sp-1", entry.active=true, entry.refs=["src/a.ml","src/b.ml"]
   echo '{"kind":"handoff","node":"node-a-1","body":"next step","refs":["Makefile"]}' \
     | bp3 q q1 scratchpad add --json @-
   -> exit 0, JSON ok=true, entry.id="sp-2", entry.kind="handoff"
   bp3 q q1 scratchpad read --active --format md -> exit 0, compact markdown listing sp-1 and sp-2
   bp3 q q1 scratchpad resolve --key k1 --reason "done" -> exit 0, entry.active=false
   bp3 q q1 scratchpad read --active --format json -> count=1, active_count=1, entries=[sp-2]

2. Error refusals:
   bp3 q ../evil scratchpad add --body "x"              -> exit 2, E_USAGE
   bp3 q q1 scratchpad add --kind bogus --body "x"      -> exit 2, E_USAGE
   bp3 q q1 scratchpad add                              -> exit 2, E_USAGE (missing --body or --json)
   bp3 q q1 scratchpad resolve --key nonexistent        -> exit 2, E_NOT_FOUND

3. Concurrency + worktree sharing + git cleanliness + cold-grader firewall:
   16 background `bp3 q q1 scratchpad add --kind fact --body "worker-$i"` -> wait -> all 16 exit 0
   bp3 q q1 scratchpad read -> 16 valid entries with 16 distinct IDs
   add from git worktree -> read from main repo sees entry
   git status --short -> empty
   bp3 q q1 n node-a-1 brief > before.json; add scratchpad entries for node-a-1;
   bp3 q q1 n node-a-1 brief > after.json -> cmp before.json after.json exits 0 (byte-identical)
```

Runnable goal block:
- **objective:** Per-quest `bp3 q <quest> scratchpad add|resolve|read` works across all flags and formats, stays concurrency-safe under 16 parallel writers, shares across worktrees, leaves git clean, completes in bash/zsh, and never alters `bp3 q <quest> n <node> brief`.
- **prove by:** `make check`; `bash test/scratchpad.sh` (registered in `test/suites.tsv`); `bash test/completion.sh`.
- **done when:** `test/scratchpad.sh` passes all happy, refusal, 16-parallel-writer, worktree-sharing, clean-tree, and byte-identical brief isolation checks; `test/completion.sh` passes bash+zsh scratchpad completion checks; `make check` passes green.

## Diagram

```text
bp3 q <quest> scratchpad <subcmd> [flags]
   |
   +--> add     --> validate slug/kind/body|--json -> Scratchpad_io.add     -> JSON verdict
   +--> resolve --> validate slug + --key|--id     -> Scratchpad_io.resolve -> JSON verdict
   +--> read    --> validate slug + filters        -> Scratchpad_io.read    -> JSON or Markdown
   |
   X  (NO link to Brief.render — verified by before/after byte comparison in test/scratchpad.sh)
```

## Pseudocode

```python
def do_scratchpad(quest: str, argv: list[str]) -> int:
    if not argv or argv[0] in ("-h", "--help"):
        print(HELP_SCRATCHPAD); return 0
    check_slug(quest)  # E_USAGE (exit 2)
    match argv:
        case ["add", *rest]:
            opts = parse_add_flags(rest)     # --node, --kind, --key, --refs/--ref, --author, --body | --json
            entry = scratchpad_io.add(quest, opts)
            print_json({"ok": True, "quest": quest, "entry": entry})
            return 0
        case ["resolve", *rest]:
            opts = parse_resolve_flags(rest) # --key | --id (exactly one), --reason
            entry = scratchpad_io.resolve(quest, opts)  # E_NOT_FOUND (exit 2) if missing
            print_json({"ok": True, "quest": quest, "entry": entry})
            return 0
        case ["read", *rest]:
            opts = parse_read_flags(rest)    # --active, --node, --kind, --format json|md
            entries = scratchpad_io.read_folded(quest, opts)
            print_md(entries) if opts.fmt == "md" else print_json(...)
            return 0
        case _:
            usage("bp3 q <quest> scratchpad subcommands: add, resolve, read")
```

## Spec table

| Field | Value |
|---|---|
| Intent | Wire `bp3 q <quest> scratchpad add\|resolve\|read` CLI inside `run_q`, shell completions, and concurrency + cold-grader isolation fixture suite. |
| Kind | `code` |
| Lane | `standard` |
| Output | `src/quest/main.ml` (`do_scratchpad`, `help_scratchpad`, `help_node_door`, `run_q` branch), `completions/bp3.bash`, `completions/_bp3`, `test/completion.sh`, `test/scratchpad.sh`, `test/suites.tsv`. |
| Depends on | `core.1 - scratchpad-store` |

## Context & edge cases

- **Mounted right beside `metrics` and `diagram` in `run_q` (`src/quest/main.ml`):**
  ```ocaml
  | _q :: "scratchpad" :: (h :: _) when is_help h -> print_string help_scratchpad; 0
  | _q :: "scratchpad" :: _ :: (h :: _) when is_help h -> print_string help_scratchpad; 0
  | quest :: "scratchpad" :: tail -> do_scratchpad quest tail
  ```
- **Also check `Store.reserved_slugs`:** Do NOT allow `"scratchpad"` as a bare quest slug if it would confuse `bp3 q <quest> ...`? Actually `"scratchpad"` is in position 2 (`quest :: "scratchpad" :: tail`), just like `"metrics"` and `"diagram"`, so check how `metrics` and `diagram` are handled in `completions/` (`_bp3_node_verbs`).
- **`--json` input forms:** Accept inline JSON object (`--json '{"kind":"fact","body":"..."}'`) or stdin (`--json @-` or `--json -`). Reject combining `--json` with `--body` (`E_USAGE`).
- **Quest existence:** Do NOT require `refs/heads/bp3/quest/<q>` to exist before `scratchpad add` or `read` (authors may jot notes before `bp3 q c` runs; reading an empty scratchpad returns `count: 0, entries: []`, exit 0). Still strictly enforce `Store.valid_slug quest` (`E_USAGE` exit 2).
- **Brief isolation:** Do not import `Scratchpad` or `Scratchpad_io` in `src/quest/brief.ml`; test `bp3 q <q> n <n> brief` byte-for-byte before and after adding `gotcha`, `handoff`, and `fact` entries targeting that exact node.
