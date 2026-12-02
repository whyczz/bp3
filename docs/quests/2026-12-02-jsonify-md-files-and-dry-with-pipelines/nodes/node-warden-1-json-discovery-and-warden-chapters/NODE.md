---
node: warden.1
---

# warden.1 - json-discovery-and-warden-chapters

TL;DR
Wire JSON-only quest discovery, `feedback.json`, `log.json`, `quest.red-ink.json`, and status-only `quest.json` post-land diff filtering into Warden (`warden_io.ml`, `warden.ml`, `main.ml`), and add Warden Chapters on top of `Chapter` (`design_followup_unlanded`, surviving `open_questions`, cross-quest `feedback.json` rollups, and `rule_ids` telemetry).

## Acceptance gates

Design trace:

```text
$ bp3 warden json-only-proposed        # no QUEST.md, no ledger yet -> exit 0 (no E_NOT_FOUND)
$ bp3 warden                           # skips quest with feedback.json; flags multi_active_quest on 2 active quest.json
$ bp3 warden json-only-landed          # status-only quest.json flip + log.json/feedback.json -> 0 post_land_bugfix
                                       # post-land node edit in quest.json -> flags post_land_bugfix
$ bp3 warden q-missing-followup        # quest.json red_chair lists followup_node that never landed -> flags design_followup_unlanded
```

Runnable goal block:
- **objective:** Warden discovers and audits JSON-only quests, recognizes `feedback.json`/`log.json`/`quest.red-ink.json`, filters status-only `quest.json` flips without masking node rewrites, and runs new Warden Chapters for design-vs-ledger `red_chair` diligence and cross-quest `feedback.json` rollups.
- **prove by:** `make check` (`test_warden.ml` covering `multi_active_quest` with `evidence_ref = "repo:docs/quests"`, unlanded `red_chair` `followup_node` finding, surviving `open_questions` finding, cross-quest `feedback.json` recurring rule rollup, and grade `rule_ids` aggregation); `bash test/warden.sh` (JSON-only proposed quest passes `bp3 warden <q>` & `human-log`; two active JSON quests trigger `multi_active_quest`; `feedback.json` marks quest reviewed; status-only `quest.json` flip + `log.json`/`feedback.json` commits emit 0 `post_land_bugfix` while a node edit in `quest.json` flags `post_land_bugfix`; `infer_retro_phase` matches `quest.red-ink.json`, `quest.2b-reviewed.json`, `feedback.json`; design-vs-ledger chapter catches unlanded `red_chair` `followup_node`).
- **done when:** `make check` and `test/warden.sh` pass green with zero false positives and full legacy `FEEDBACK.md`/`QUEST.md` backward compatibility.

## Diagram

```text
  docs/quests/<q>/
    quest.json | QUEST.md        ---> quest_dirs() / has_quest_spec() / active_quests()
    feedback.json | FEEDBACK.md  ---> has_feedback() / infer_retro_phase() -> "fin"
    log.json | LOG.md            ---> is_status_only_path()
    quest.json post-land         ---> is_release_only_path OR is_status_only_json_diff(parent, sha)

  Warden Chapters (built on shared Chapter.t):
    |-- existing Layer 1/2 rules (JSON output backward-compatible)
    |-- warden.design_followup_unlanded  (quest.json red_chair followup_node vs ledger.jsonl)
    |-- warden.open_questions_survived   (non-empty open_questions at goal_fin)
    |-- warden.feedback_rollups          (cross-quest feedback.json recurring findings & rule_ids telemetry)
```

## Pseudocode

```python
def commit_is_status_only(quest: str, sha: str) -> bool:
    files = diff_tree_files(sha)
    if not files:
        return True
    if is_release_commit_subject(sha) and all(is_release_only_path(quest, f) for f in files):
        return True
    for f in files:
        if f == f"docs/quests/{quest}/quest.json":
            if not is_status_only_json_diff(git_show(f"{sha}^", f), git_show(sha, f)):
                return False
        elif not is_status_only_path(quest, f):
            return False
    return True
```

## Tables

| Field | Value |
|---|---|
| Intent | Wire JSON-only discovery/feedback/log/red-ink into Warden and add design-vs-ledger + `feedback.json` rollup Warden Chapters. |
| Kind | `code` |
| Lane | `standard` |
| Output | `src/warden/warden_io.ml`, `src/warden/warden.ml`, `src/quest/main.ml`, `test/unit/test_warden.ml`, `test/warden.sh` |
| Depends on | `chapters.1 - chapter-pipeline-brief-check` |

## Prose

- `Warden_io.has_quest_spec` replaces `has_quest_md` at `main.ml:1049,1182`, checking `quest.json` OR `QUEST.md`.
- `Warden.plug_multi_active_quest` emits `evidence_ref = "repo:docs/quests"` while keeping all existing `bp3 warden` top-level JSON keys backward-compatible.
- `feedback.json` rollup is strictly read-only and additive (surfaces recurring proposals/rule hit rates in `bp3 warden` JSON/table output so `/warden` can calibrate and prune noisy `grading.json` rules).
