---
node: cli.1
title: scratchpad-cli-completions-and-isolation
kind: code
lane: standard
status: proposed
---

# `cli.1 - scratchpad-cli-completions-and-isolation`

**TL;DR**
Wire top-level `bp3 scratchpad add|resolve|read <quest>` in `src/quest/main.ml`, add bash and zsh completions, and commit fixture suite `test/scratchpad.sh` (registered in `test/suites.tsv`) proving CLI contracts, 16-way concurrent writer safety, clean git status, and byte-identical cold-grader briefs.

## Acceptance gates (design trace)

```text
1. Add, upsert, read (json & md), resolve:
   bp3 scratchpad add q1 --node node-a-1 --kind gotcha --key k1 --refs src/a.ml,src/b.ml --body "watch out"
   -> exit 0, JSON ok=true, entry.id="sp-1", entry.active=true, entry.refs=["src/a.ml","src/b.ml"]
   echo '{"kind":"handoff","node":"node-a-1","body":"next step","refs":["Makefile"]}' \
     | bp3 scratchpad add q1 --json @-
   -> exit 0, JSON ok=true, entry.id="sp-2", entry.kind="handoff"
   bp3 scratchpad read q1 --active --format md -> exit 0, compact markdown listing sp-1 and sp-2
   bp3 scratchpad resolve q1 --key k1 --reason "done" -> exit 0, entry.active=false
   bp3 scratchpad read q1 --active --format json -> count=1, active_count=1, entries=[sp-2]

2. Error refusals:
   bp3 scratchpad add ../evil --body "x"              -> exit 2, E_USAGE
   bp3 scratchpad add q1 --kind bogus --body "x"      -> exit 2, E_USAGE
   bp3 scratchpad add q1                              -> exit 2, E_USAGE (missing --body or --json)
   bp3 scratchpad resolve q1 --key nonexistent        -> exit 2, E_NOT_FOUND

3. Concurrency + git cleanliness + cold-grader firewall:
   16 background `bp3 scratchpad add q1 --kind fact --body "worker-$i"` -> wait -> all 16 exit 0
   bp3 scratchpad read q1 -> 16 valid entries with 16 distinct IDs
   git status --short -> empty
   bp3 q q1 n node-a-1 brief > before.json; add scratchpad entries for node-a-1;
   bp3 q q1 n node-a-1 brief > after.json -> cmp before.json after.json exits 0 (byte-identical)
```

Runnable goal block:
- **objective:** Top-level `bp3 scratchpad add|resolve|read <quest>` works across all flags and formats, stays concurrency-safe under 16 parallel writers, leaves git clean, completes in bash/zsh, and is proven never to alter `bp3 q <quest> n <node> brief`.
- **prove by:** `make check`; `bash test/scratchpad.sh` (registered in `test/suites.tsv`); `bash test/completion.sh`.
- **done when:** `test/scratchpad.sh` passes all happy, refusal, 16-parallel-writer, clean-tree, and byte-identical brief isolation checks; `test/completion.sh` passes bash+zsh scratchpad completion checks; `make check` passes green.

## Diagram

```text
bp3 scratchpad <subcmd> <quest> [flags]
   |
   +--> add     --> validate slug/kind/body|--json -> Scratchpad_io.add     -> JSON verdict
   +--> resolve --> validate slug + --key|--id     -> Scratchpad_io.resolve -> JSON verdict
   +--> read    --> validate slug + filters        -> Scratchpad_io.read    -> JSON or Markdown
   |
   X  (NO link to Brief.render — verified by before/after byte comparison in test/scratchpad.sh)
```

## Pseudocode

```python
def dispatch_scratchpad(argv: list[str]) -> int:
    match argv:
        case ["-h" | "--help"] | []:
            print(HELP_SCRATCHPAD); return 0
        case ["add", *rest]:
            quest, opts = parse_add_flags(rest)   # --node, --kind, --key, --refs/--ref, --author, --body | --json
            check_slug(quest)                     # E_USAGE (exit 2)
            entry = scratchpad_io.add(quest, opts)
            print_json({"ok": True, "quest": quest, "entry": entry})
            return 0
        case ["resolve", *rest]:
            quest, opts = parse_resolve_flags(rest)  # --key | --id (exactly one), --reason
            check_slug(quest)
            entry = scratchpad_io.resolve(quest, opts)  # E_NOT_FOUND (exit 2) if missing
            print_json({"ok": True, "quest": quest, "entry": entry})
            return 0
        case ["read", *rest]:
            quest, opts = parse_read_flags(rest)  # --active, --node, --kind, --format json|md
            check_slug(quest)
            entries = scratchpad_io.read_folded(quest, opts)
            print_md(entries) if opts.fmt == "md" else print_json(...)
            return 0
        case _:
            usage("bp3 scratchpad subcommands: add, resolve, read")
```

## Spec table

| Field | Value |
|---|---|
| Intent | Wire `bp3 scratchpad add\|resolve\|read` CLI, shell completions, and concurrency + cold-grader isolation fixture suite. |
| Kind | `code` |
| Lane | `standard` |
| Output | `src/quest/main.ml` (`do_scratchpad`, `help_scratchpad`, `usage_text`, top-level dispatch), `completions/bp3.bash`, `completions/_bp3`, `test/completion.sh`, `test/scratchpad.sh`, `test/suites.tsv`. |
| Depends on | `core.1 - scratchpad-store-and-constraints` |

## Context & edge cases

- **`--json` input forms:** Accept inline JSON object (`--json '{"kind":"fact","body":"..."}'`) or stdin (`--json @-` or `--json -`). Reject combining `--json` with `--body` (`E_USAGE`). Allow CLI `--node`, `--kind`, `--key`, `--author` to override/fill missing optional fields or reject conflicts clearly — simplest clean contract: `--json` supplies the object (`body` required, `kind` optional defaulting `"fact"`, `node`/`key`/`refs`/`author` optional), and passing `--body` alongside `--json` is `E_USAGE`.
- **Quest existence:** Do NOT require the quest ledger branch (`refs/heads/bp3/quest/<q>`) to exist before `scratchpad add` or `read`! Authors may jot notes during `/red-ink` or before `bp3 q c` runs, and reading an empty scratchpad returns `count: 0, entries: []` (exit 0). Still strictly enforce `Store.valid_slug quest` (`E_USAGE` exit 2) and `Gitx.resolve_git_root ()`.
- **Worktree sharing proof in `test/scratchpad.sh`:** Add an entry from a `git worktree` (simulating a quest desk) and `read` it from the main repo root (and vice versa), proving `<git-common-dir>/bp3/scratchpad/<quest>.jsonl` is shared across desks.
- **`test/suites.tsv` row:** Register `scratchpad` as `fixture` (`./test/scratchpad.sh`, budget `60`, serial `0`, paths `src/*,bin/bp3,test/scratchpad.sh`). Make sure `test/scratchpad.sh` passes `shellcheck` (`make lint`).
- **Brief isolation:** Do not import `Scratchpad` or `Scratchpad_io` in `src/quest/brief.ml`; test `bp3 q <q> n <n> brief` byte-for-byte before and after adding `gotcha`, `handoff`, and `fact` entries targeting that exact node.
