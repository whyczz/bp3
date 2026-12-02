---
node: release.1
---

# release.1 - json-first-release-map-prune

TL;DR
Wire JSON-first quest metadata (`bump`, `title`, `tldr`, `status`) and atomic `status -> "landed"` rewrites into `release_io.ml`, `map_release_io.ml`, `quest_map_io.ml`, and `worktree.ml` (`desk prune`), flipping both `quest.json` and `QUEST.md` whenever both exist.

## Acceptance gates

Design trace:

```text
$ BP3_DECIDER=human bp3 release json-only-q  # no QUEST.md -> exit 0, quest.json status == "landed", notes cite quest.json
$ bp3 map r demo                             # JSON-only quests on disk & map/demo -> exact waves & statuses
$ BP3_DECIDER=human bp3 release --map demo --partial -> max_bump from quest.json first; flips promoted quest.json -> "landed"
$ bp3 harness desk prune                     # detects JSON-only canceled/landed quest as terminal via quest.json
```

Runnable goal block:
- **objective:** Make quest release, map release, map live-status evaluation, and desk pruning work end-to-end on JSON-only quests (no `QUEST.md`) while staying 100% compatible with hybrid and legacy `QUEST.md`-only quests.
- **prove by:** `make check` (`test_release.ml` + unit tests); `bash test/release-door.sh` (JSON-only release flips `quest.json -> "landed"` preserving extra keys & cites `quest.json`; hybrid flips BOTH `quest.json` and `QUEST.md`; legacy `QUEST.md`-only unchanged); `bash test/map.sh` (JSON-only map quests read status from `quest.json` on `map/<slug>` & disk; `release --map [--partial]` reads `max_bump` from `quest.json` first and flips promoted `quest.json -> "landed"`; hybrid without `quest.json` status falls back to `QUEST.md`; `W_ICEBOX_PROMOTED` works on `docs/icebox/*.json`); `bash test/worktree.sh` (`desk prune` detects JSON-only canceled/landed quest as terminal).
- **done when:** `make check`, `test/release-door.sh`, `test/map.sh`, and `test/worktree.sh` all pass green across JSON-only, hybrid, and legacy quests.

## Diagram

```text
  release_io / map_release_io:
    quest.json (primary) -> fallback QUEST.md (absent or omitted field)
    plumbing commit: rewrite_quest_status_json("landed") + set_quest_status_landed (if QUEST.md present)

  quest_map_io / worktree.quest_is_terminal:
    Quest_spec.resolve_status(quest.json, QUEST.md)  # map/<slug> > disk (unless disk == landed)
```

## Pseudocode

```python
def flip_landed_files(base_tree: GitRef, quest: str) -> list[tuple[str, str]]:
    out = []
    if (raw := git_show(base_tree, f"docs/quests/{quest}/quest.json")) is not None:
        upd = rewrite_quest_status_json(raw, "landed")
        if upd != raw:
            out.append((f"docs/quests/{quest}/quest.json", upd))
    if (md := git_show(base_tree, f"docs/quests/{quest}/QUEST.md")) is not None:
        upd = set_quest_status_landed(md)
        if upd != md:
            out.append((f"docs/quests/{quest}/QUEST.md", upd))
    return out
```

## Tables

| Field | Value |
|---|---|
| Intent | Wire JSON-first status/metadata and `-> "landed"` rewrites into `release_io.ml`, `map_release_io.ml`, `quest_map_io.ml`, and `worktree.ml`. |
| Kind | `code` |
| Lane | `standard` |
| Output | `src/quest/release_io.ml`, `src/map/map_release_io.ml`, `src/map/quest_map_io.ml`, `src/quest/worktree.ml`, `test/unit/test_release.ml`, `test/release-door.sh`, `test/map.sh`, `test/worktree.sh` |
| Depends on | `schema.1 - quest-json-and-icebox-core` |

## Prose

- `release_io.ml` and `map_release_io.ml` flip precedence so `quest.json` wins over `QUEST.md` per field (`bump`, `title`, `tldr`, `status`), updating `E_BUMP_MISSING` guidance to mention `quest.json` / `QUEST.md`.
- `quest_map_io.ml` already delegates icebox reading to `Store.parse_icebox_entry` (updated in `schema.1`), so `W_ICEBOX_PROMOTED` works automatically on `docs/icebox/*.json`.
