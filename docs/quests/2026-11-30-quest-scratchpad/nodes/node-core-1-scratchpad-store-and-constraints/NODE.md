---
node: core.1
title: scratchpad-store
kind: code
lane: standard
status: proposed
---

# `core.1 - scratchpad-store` (node ID `node-core-1-scratchpad-store-and-constraints`)

**TL;DR**
Build the pure `Scratchpad` module (`src/quest/scratchpad.ml`) for typed JSONL codec, latest-wins key folding, filtering, and JSON/Markdown rendering, and `Scratchpad_io` (`src/quest/scratchpad_io.ml`) for `Unix.lockf`-serialized storage at `<git-common-dir>/bp3/scratchpad/<quest>.jsonl`, with full unit and QCheck2 coverage. *(Node slug preserved from initial registration; zero `CONSTRAINTS.md` edits needed since CLI mounts inside existing `bp3 q <quest> scratchpad`.)*

## Acceptance gates (design trace)

```text
1. Keyed upsert + resolve fold:
   add(id="sp-1", kind="gotcha", key="k1", body="v1", active=true)
   add(id="sp-2", kind="gotcha", key="k1", body="v2", active=true)
   add(id="sp-3", kind="fact",   key=None, body="f1", active=true)
   -> fold -> [sp-2 (active=true), sp-3 (active=true)]   (latest-wins on key="k1")
   resolve(key="k1", resolution="fixed") -> appends sp-4 (active=false, kind="gotcha", body="v2")
   -> fold -> [sp-4 (active=false), sp-3 (active=true)]
   -> filter ~active:true -> [sp-3]
   -> active_gotchas -> []

2. Unkeyed resolve by id:
   resolve(id="sp-3", resolution="done") -> appends sp-5 (active=false, resolves_id="sp-3")
   -> fold -> [sp-4 (active=false), sp-5 (active=false)]
   -> resolve(key="missing") -> Error `Not_found

3. Path & lock safety:
   Scratchpad_io.path_for "../evil" -> rejects invalid slug (Store.valid_slug = false)
   Scratchpad_io.add / resolve -> acquires Unix.lockf F_LOCK on <quest>.jsonl.lock,
   reads next id under lock, writes one JSON line + '\n', flushes, unlocks in Fun.protect.
```

Runnable goal block:
- **objective:** Pure `Scratchpad` codec/fold/filter/render and `Unix.lockf`-locked `<git-common-dir>/bp3/scratchpad/<quest>.jsonl` storage pass all unit and QCheck2 laws with zero `CONSTRAINTS.md` edits.
- **prove by:** `make check` (`scripts/check-constraints`, `dune build`, `dune test` running `test/unit/test_scratchpad.ml`: JSONL roundtrip, keyed upsert latest-wins, reopen after resolve, resolve by `--key` and `--id`, missing target error, invalid slug guard, malformed-line skip, `--active`/`--node`/`--kind` filters, `active_gotchas`, JSON + Markdown rendering, and QCheck2 fold idempotence law).
- **done when:** All `test_scratchpad.ml` unit and QCheck2 laws pass green and `make check` passes with zero `CONSTRAINTS.md` changes.

## Diagram

```text
src/quest/scratchpad.ml (pure — zero I/O)
  entry <-> Yojson.Safe.t (JSONL line)
  fold : entry list -> entry list           (keyed latest-wins + id-targeted resolves)
  filter : ?active -> ?node -> ?kind -> entry list -> entry list
  active_gotchas : entry list -> entry list
  to_json / read_to_json / read_to_md
         |
         v
src/quest/scratchpad_io.ml (locked I/O — Unix.lockf)
  <git-common-dir>/bp3/scratchpad/<quest>.jsonl       (append-only data)
  <git-common-dir>/bp3/scratchpad/<quest>.jsonl.lock  (exclusive F_LOCK)
```

## Pseudocode

```python
Kind = Literal["fact", "gotcha", "handoff", "todo", "decision"]

@dataclass(frozen=True)
class Entry:
    id: str                      # "sp-1", "sp-2", ... assigned under lock
    ts: str                      # RFC3339 UTC timestamp
    node: str                    # "" if quest-wide, else canonical node slug
    author: str                  # Store.identity () or --author
    kind: Kind                   # fact | gotcha | handoff | todo | decision
    key: str | None              # optional latest-wins upsert key
    body: str                    # non-empty note body
    refs: list[str]              # referenced repo paths
    active: bool                 # true on add, false on resolve
    resolved_at: str | None      # set on resolve lines
    resolution: str | None       # optional --reason on resolve lines
    resolves_id: str | None      # set when resolving an unkeyed entry by --id

def fold(raw: list[Entry]) -> list[Entry]:
    slots: list[Entry] = []
    by_key: dict[str, int] = {}
    by_id: dict[str, int] = {}
    for e in raw:
        if e.key is not None and e.key in by_key:
            idx = by_key[e.key]
            slots[idx] = e
            by_id[e.id] = idx
        elif e.resolves_id is not None and e.resolves_id in by_id:
            idx = by_id[e.resolves_id]
            slots[idx] = e
            by_id[e.id] = idx
        else:
            idx = len(slots)
            slots.append(e)
            by_id[e.id] = idx
            if e.key is not None:
                by_key[e.key] = idx
    return slots
```

## Spec table

| Field | Value |
|---|---|
| Intent | Build pure `Scratchpad` and `Unix.lockf` `Scratchpad_io` modules with full unit/QCheck2 coverage. |
| Kind | `code` |
| Lane | `standard` |
| Output | `src/quest/layout.ml` (`scratchpad_dir` helper), `src/quest/names.ml` (verb constants), `src/quest/scratchpad.ml`, `src/quest/scratchpad_io.ml`, `test/unit/test_scratchpad.ml`, `test/unit/dune`. |
| Depends on | none |

## Context & edge cases

- **Zero `CONSTRAINTS.md` edits:** Because `bp3 q <quest> scratchpad` mounts inside the existing `bp3 q` quest door and uses only `stdlib`/`unix`/`yojson`/`ounit2`/`qcheck-core`, `CONSTRAINTS.md` stays untouched.
- **Resolving an entry preserves metadata:** Copy `prev.node`, `prev.kind`, `prev.key`, `prev.body`, `prev.refs` onto the resolution line while setting `active = false`, `resolved_at = Some now`, `resolution = reason_opt`, and (when unkeyed) `resolves_id = Some prev.id`.
- **Re-opening a resolved key:** Calling `add --key k --body "..."` after `resolve --key k` appends a new line with `active = true` and `resolved_at = None`, cleanly reopening key `k`.
- **Malformed lines:** `Scratchpad.parse_jsonl text` skips blank and unparseable lines without raising.
- **Read-only guarantee on `read`:** `Scratchpad_io.read_folded` returns `[]` without creating directories or lock files when `<quest>.jsonl` is absent.
- **Locking discipline:** Open `<quest>.jsonl.lock` with `[O_CREAT; O_RDWR] 0o644`, acquire `Unix.lockf fd Unix.F_LOCK 0`, read-next-id + write line + flush, and unlock/close inside `Fun.protect ~finally`.
