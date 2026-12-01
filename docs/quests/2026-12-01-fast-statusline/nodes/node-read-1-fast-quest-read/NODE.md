---
node: read.1
title: fast-quest-read
kind: code
lane: standard
status: proposed
---

# `read.1 - fast-quest-read`

**TL;DR**
Add a read-only `--fast` flag and `created_at` top-level field to `bp3 q r` so hot polling callers (`agy-statusline`) get an `O(nodes in quest)` rollup with zero `git diff-tree` calls and zero repo-wide `version_ahead ()` ledger scans, while keeping default `bp3 q r` 100% backwards-compatible.

## Acceptance gates (design trace)

```text
1. Default vs --fast on quest with committed node + unrelated 99.0.0 quest:
   - Fixture creates quest `demo` (node `n1` handed off at commit <sha>) and quest `other`
     (node `o1` stamped with bp3_version "99.0.0").
   - `bp3 q r demo` -> ok=true, created_at == <demo ledger line 1 ts>,
     nodes[0].changes != null, warnings contains "W_VERSION_AHEAD".
   - `bp3 q r demo --fast` -> ok=true, created_at == <demo ledger line 1 ts>,
     nodes[0].changes == null, warnings absent (no unrelated-quest ledger scan).
   - `bp3 q demo r --fast` and `bp3 q demo n n1 r --fast` behave identically (changes == null, no W_VERSION_AHEAD).

2. --fast rejected on write verbs:
   - `bp3 q c q2 --fast` -> ok=false, error.code == "E_USAGE" (exit 2)
   - `bp3 q demo c n2 --fast` -> ok=false, error.code == "E_USAGE" (exit 2)
   - `bp3 q demo n n1 e block --reason x --fast` -> ok=false, error.code == "E_USAGE" (exit 2)
   - `bp3 q d demo --reason x --fast` -> ok=false, error.code == "E_USAGE" (exit 2)

3. Completions & help:
   - `completions/_bp3` and `completions/bp3.bash` include `--fast` in `_bp3_flags`.
   - `bp3 q r -h` / `bp3 q demo -h` document `--fast`.
```

Runnable goal block:
- **objective:** `bp3 q r <quest> --fast` returns the quest rollup with `created_at`, sets `nodes[].changes` to `null` without running `git diff-tree`, scopes node ref lookup to `<quest>`, and skips the repo-wide `version_ahead ()` scan while default `bp3 q r <quest>` preserves full output and write verbs refuse `--fast` with `E_USAGE`.
- **prove by:** `make check` (`test_render.ml` unit tests for `first_ts_of_text` and `node_json ~include_changes:false`; `test_main.ml` tests for `--fast` flag parsing and duplicate refusal); `bash test/g.sh` (fixture with committed node + unrelated `99.0.0` quest comparing default vs `--fast` and checking `E_USAGE` on writes); `bash test/completion.sh`.
- **done when:** `bp3 q r <quest> --fast`, `bp3 q <quest> r --fast`, and `bp3 q <quest> n <node> r --fast` omit `W_VERSION_AHEAD` from unrelated quests, set `changes: null`, and emit `created_at`; default `bp3 q r` retains `changes` and `W_VERSION_AHEAD`; write verbs refuse `--fast` with `E_USAGE`; `make check`, `test/g.sh`, and `test/completion.sh` pass green.

## Diagram

```text
bp3 q r <quest> [--fast]
   |
   +--> Cli.parse_flags -> fl.fast : bool  (write verbs -> E_USAGE if fl.fast)
   |
   +--> Render.quest_view ~include_changes:(not fl.fast) ~scoped_nodes:fl.fast quest
   |      |-- Store.fold_quest quest -> (tip, qs, qt, deps, qtext)
   |      |     `-- created_at = first_ts_of_text qtext (0 extra git calls)
   |      |-- if scoped_nodes then Store.list_nodes_direct quest
   |      |   else Store.list_nodes quest
   |      `-- for each node: node_json ~include_changes ...
   |            (false -> changes: null, 0 git diff-tree forks)
   |
   `--> Render.print_verdict ~fmt:fl.fmt ~skip_version_check:fl.fast verdict
          (true -> skips Store.version_ahead () full-repo scan)
```

## Pseudocode

```python
@dataclass(frozen=True)
class Flags:
    # ... existing fields ...
    fast: bool = False  # --fast: read-only O(quest) rollup, no diff-tree or repo-wide version scan

def first_ts_of_text(ledger_text: str) -> str | None:
    for line in ledger_text.splitlines():
        line = line.strip()
        if not line:
            continue
        ts = parse_json_str_field(line, "ts")
        if ts:
            return ts
        return None
    return None

def list_nodes_direct(quest: str) -> list[str]:
    prefixes = [
        f"refs/heads/bp3/node/{quest}/",
        f"refs/heads/bp3/exp/{quest}/",
    ]
    refs = git_for_each_ref(prefixes)  # single scoped git call, O(nodes in quest)
    return dedup_strip_prefixes(refs, prefixes)

def quest_view(quest: str, *, include_changes: bool = True, scoped_nodes: bool = False) -> dict:
    _, qs, _, _, qtext = fold_quest(quest)
    nodes = list_nodes_direct(quest) if scoped_nodes else list_nodes(quest)
    created_at = first_ts_of_text(qtext)
    node_objs = [node_json(quest, n, include_changes=include_changes) for n in nodes]
    return {..., "created_at": created_at, "nodes": node_objs}

def print_verdict(v: dict, *, fmt: str, skip_version_check: bool = False) -> None:
    version_ahead_active = False if skip_version_check else (version_ahead() is not None)
    emit(fmt, merge_warnings(v, version_ahead_active=version_ahead_active))
```

## Spec table

| Field | Value |
|---|---|
| Intent | Add `--fast` read mode, `created_at`, and scoped `list_nodes_direct` to `bp3 q r` without breaking existing reads/writes. |
| Kind | `code` |
| Lane | `standard` |
| Output | `src/quest/cli.ml`, `src/quest/store.ml`, `src/quest/render.ml`, `src/quest/main.ml`, `completions/_bp3`, `completions/bp3.bash`, `test/unit/test_render.ml`, `test/unit/test_main.ml`, `test/g.sh`, `test/completion.sh`. |
| Depends on | none |

## Context & edge cases

- **`bp3 q r` with flags and no quest slug (`bp3 q r --fast` / `bp3 q r --format json`):** In `src/quest/main.ml`, `"r", quest :: tail` splits flags from positionals; handle `pos = []` (list all quests honoring `fl.fast` and `fl.fmt`), `pos = [q]` (read single quest honoring `fl.fast` and `fl.fmt`), and `pos = _ :: _ :: _` (`usage`). Likewise in `"r", node :: tail` under `quest :: verb_raw :: rest`: handle `pos = []` (read `quest` honoring `fl.fast` and `fl.fmt`) and `pos = [e]` (read node `e` honoring `fl.fast` and `fl.fmt`).
- **Write-verb guard:** Add a small helper `reject_fast fl` (if `fl.fast` then `usage "--fast is only valid on read verbs"`) called on `do_quest_create`, `do_quest_delete`, `do_node_create`, `do_node_delete`, `do_node_dep`, `do_update` so `--fast` can never silently bypass `E_VERSION_AHEAD` or confuse a write command.
- **Zero-commit / empty ledger:** If `first_ts_of_text qtext` finds no valid JSON `"ts"` string, emit `("created_at", `Null)` cleanly.
- **Test synchronization:** `test/completion.sh` asserts a strict bijection between every `"--flag"` parsed in `Cli.parse_flags` and `_bp3_flags` in both `completions/_bp3` and `completions/bp3.bash`; updating both completion files in this node keeps `test/completion.sh` green.
