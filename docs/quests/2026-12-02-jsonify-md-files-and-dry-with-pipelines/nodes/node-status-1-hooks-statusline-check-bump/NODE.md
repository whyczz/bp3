---
node: status.1
---

# status.1 - hooks-statusline-check-bump

TL;DR
Recognize `quest.red-ink.json`, `quest.2b-reviewed.json`, `log.json`, and `feedback.json` in `hooks.ml`; update `scripts/agy-statusline` to scan active/landed `quest.json` via a single multi-file `jq` call behind the existing TTL + single-flight lock cache; validate `quest.json` `status` in `scripts/check-bump`.

## Acceptance gates

Design trace:

```text
agy PostToolUse write_file <draft>/docs/quests/q1/quest.red-ink.json
  -> session-to-statusline/<sid>.json: mode="red-ink", red_ink_path="docs/quests/q1/quest.red-ink.json"
scripts/agy-statusline on repo with 10 JSON-only quests (2 active)
  -> <= 1 jq invocation on cold scan; prints "WARN: 2 active quests"
jq '.status="landed"' docs/quests/q1/quest.json -> bound induct session drops to "bp3: idle"
./scripts/check-bump on JSON-only quest missing status or with status="wip" -> exit 1
```

Runnable goal block:
- **objective:** Per-session red-ink/induct statusline tracking, hook phase attribution, and `make lint` bump+status checks work seamlessly for JSON-only and legacy `QUEST.md` quests while keeping `agy-statusline` O(1) in subprocesses.
- **prove by:** `make check` (`test_hooks.ml` covering `quest.red-ink.json`, `quest.2b-reviewed.json`, draft-desk `cp quest.json quest.red-ink.json`, `feedback.json -> fin`, `log.json -> init`; `shellcheck` clean); `bash test/hooks.sh` (draft-desk `write_file`/`edit_file` and compound `cd+cp` on `quest.red-ink.json` write `session-to-statusline/<sid>.json` with `mode=red-ink`); `bash test/agy-statusline.sh` (active JSON-only quests scanned via <=1 `jq` call on cold scan, hybrid quest with status in `quest.json` not double-counted against `QUEST.md`, bound induct JSON-only quest drops to `idle` on `status=="landed"`, draft-desk `quest.red-ink.json` renders `[red-ink]`, legacy `QUEST.md` unchanged); `bash test/release.sh` (`scripts/check-bump` rejects invalid `quest.json` `status` and JSON-only quest missing `status`; passes legacy hybrid `quest.json` without `status` when `QUEST.md` exists).
- **done when:** `make check`, `test/hooks.sh`, `test/agy-statusline.sh`, and `test/release.sh` pass green with `shellcheck` clean and <=1 `jq` subprocess on cold active-quest scan.

## Diagram

```text
  PostToolUse (write/edit/cp quest.red-ink.json) -> hooks.ml -> session-to-statusline/<sid>.json
                                                                           |
  scripts/agy-statusline --------------------------------------------------+
    |-- bound induct landed check: quest.json (.status=="landed") > QUEST.md
    |-- scan_active_quests (behind TTL + single-flight lock):
    |     1x jq -rn over all docs/quests/*/quest.json -> (dir, has_status, is_active)
    |     1x grep -l '^status: active$' over legacy QUEST.md dirs without quest.json status
  scripts/check-bump:
    quest.json -> validate bump (always) + status enum (required when QUEST.md absent)
```

## Pseudocode

```python
def scan_active_quests_cold(quests_dir: Path) -> list[str]:
    active_json, has_json_status = single_jq_scan(glob(quests_dir / "*/quest.json"))
    fallback_mds = [
        quests_dir / d / "QUEST.md"
        for d in list_dirs(quests_dir)
        if d not in has_json_status and (quests_dir / d / "QUEST.md").exists()
    ]
    return sorted(set(active_json) | set(single_grep_l("^status: active$", fallback_mds)))
```

## Tables

| Field | Value |
|---|---|
| Intent | Wire JSON-only quest/red-ink/log/feedback support into `hooks.ml`, `scripts/agy-statusline`, and `scripts/check-bump`. |
| Kind | `code` |
| Lane | `standard` |
| Output | `src/quest/hooks.ml`, `scripts/agy-statusline`, `scripts/check-bump`, `test/unit/test_hooks.ml`, `test/hooks.sh`, `test/agy-statusline.sh`, `test/release.sh` |
| Depends on | `schema.1 - quest-json-and-icebox-core` |

## Prose

- Builds directly on `bp3/session-to-statusline/<sid>.json` from prerequisite `2026-12-02-statusline-red-ink-and-maps` (zero legacy `bp3/sessions/` code).
- Emitting `(dir, has_status, is_active)` from a single `jq -rn` pass prevents both N-fork regressions and hybrid quest double-counting.
