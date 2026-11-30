---
node: warden.1
title: surface-scratchpad-gotchas-in-warden
kind: code
lane: standard
status: proposed
---

# `warden.1 - surface-scratchpad-gotchas-in-warden`

**TL;DR**
Surface unresolved (`active = true`) scratchpad `kind = "gotcha"` entries as read-only metadata in `bp3 warden <quest>` (and repo sweeps): attach `qe_scratchpad_gotchas` to `Warden.quest_evidence`, render `"scratchpad_gotchas"` in `Warden.to_json`, and note the count in `Warden.to_table` — without creating defect findings or mutating state.

## Acceptance gates (design trace)

```text
1. Quest has 1 active gotcha, 1 resolved gotcha, and 1 active fact in .git/bp3/scratchpad/q1.jsonl:
   bp3 warden q1 --no-sessions --format json
   -> .ok == true
   -> .counts.total == 0   (scratchpad gotchas are read-only metadata, NEVER defect findings)
   -> .scratchpad_gotchas | length == 1
   -> .scratchpad_gotchas[0] == {
        "quest": "q1", "id": "sp-1", "node": "node-a-1", "key": "mac-symlink",
        "ts": "...", "author": "...", "body": "...", "refs": ["src/quest/hooks.ml"]
      }

2. Table output:
   bp3 warden q1 --no-sessions --format table
   -> "warden (quest): 0 findings across 1 quest(s), 0 session(s) scanned (1 open gotcha)\n"
   (and when findings exist, emits a concise trailing "open gotchas (1):" digest or header line)

3. After resolving the gotcha:
   bp3 scratchpad resolve q1 --key mac-symlink
   bp3 warden q1 --no-sessions --format json
   -> .scratchpad_gotchas == []

4. Standalone session scope (bp3 warden --session <id>):
   -> .scratchpad_gotchas == [] (empty, unaffected).
```

Runnable goal block:
- **objective:** `bp3 warden` reads quest scratchpads read-only and exposes unresolved `gotcha` entries in `scratchpad_gotchas` JSON and table output without mutating state or inflating finding counts.
- **prove by:** `make check` (`test_warden.ml` unit tests for `scratchpad_gotchas_of`, `to_json`, `to_table`, verifying active `gotcha` inclusion, resolved/non-gotcha exclusion, and unchanged `counts.total`); `bash test/warden.sh` (fixture with active `gotcha`, resolved `gotcha`, and active `fact` under `.git/bp3/scratchpad/<q>.jsonl`).
- **done when:** Active `gotcha` entries appear in `bp3 warden <quest>` JSON `.scratchpad_gotchas` and table output, resolved or non-`gotcha` entries are excluded, `counts.total` stays unchanged, and `make check` + `test/warden.sh` pass green.

## Diagram

```text
Warden_io.load_quest q
   |-> Scratchpad_io.read_folded q (read-only; [] if missing)
   |-> Scratchpad.active_gotchas entries
   v
Warden.quest_evidence { ..., qe_scratchpad_gotchas }
   |
   +--> Warden.run ev          (unchanged plugs — 0 findings added from scratchpad)
   +--> Warden.to_json ev fs   (adds "scratchpad_gotchas": [...] alongside "planned_gates")
   +--> Warden.to_table ev fs  (appends open-gotcha count suffix when > 0)
```

## Pseudocode

```python
@dataclass(frozen=True)
class WardenGotcha:
    quest: str
    id: str
    node: str
    key: str | None
    ts: str
    author: str
    body: str
    refs: list[str]

def scratchpad_gotchas_of(ev: Evidence) -> list[WardenGotcha]:
    out: list[WardenGotcha] = []
    for qe in ev.ev_quests:
        for e in qe.qe_scratchpad_gotchas:
            if e.active and e.kind == "gotcha":
                out.append(WardenGotcha(
                    quest=qe.qe_quest, id=e.id, node=e.node, key=e.key,
                    ts=e.ts, author=e.author, body=e.body, refs=e.refs,
                ))
    return out
```

## Spec table

| Field | Value |
|---|---|
| Intent | Surface unresolved scratchpad `gotcha` entries read-only in `bp3 warden` JSON and table outputs. |
| Kind | `code` |
| Lane | `standard` |
| Output | `qe_scratchpad_gotchas` field + `scratchpad_gotchas_of` / `to_json` / `to_table` updates in `src/warden/warden.ml`, read-only wiring in `src/warden/warden_io.ml`, unit tests in `test/unit/test_warden.ml`, and fixture assertions in `test/warden.sh`. |
| Depends on | `core.1 - scratchpad-store-and-constraints` |

## Context & edge cases

- **Strict read-only guarantee:** `Warden_io.load_quest` calls `Scratchpad_io.read_folded q`, which returns `[]` when `<git-common-dir>/bp3/scratchpad/<quest>.jsonl` does not exist and never creates directories or lock files.
- **No dependency cycle:** `src/warden/dune` already depends one-way on `bp3_quest`, where `Scratchpad` and `Scratchpad_io` live (`core.1`), so zero new dune library edges are required.
- **Backwards compatibility of existing `test_warden.ml` helpers:** Default `?(scratchpad_gotchas = [])` on `mk_quest` in `test/unit/test_warden.ml` so every existing Warden unit test stays clean; when `scratchpad_gotchas = []`, `to_table` output is byte-identical to before (zero suffix added for 0 gotchas), and `to_json` emits `"scratchpad_gotchas": []` (just like `"planned_gates": []`).
- **Session scope (`--session <id>`):** `load_session_evidence` sets `qe_scratchpad_gotchas = []`, emitting `"scratchpad_gotchas": []` without touching repo scratchpad files.
- **Note on parallelizability with `cli.1`:** `warden.1` depends only on `core.1` (not `cli.1`). Its fixture test in `test/warden.sh` can seed `.git/bp3/scratchpad/<q>.jsonl` directly (or via `bp3 scratchpad` if `cli.1` has already landed) so `warden.1` and `cli.1` can be authored independently without colliding.
