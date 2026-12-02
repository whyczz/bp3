---
node: schema.1
---

# schema.1 - quest-json-and-icebox-core

TL;DR
Add all JSON artifact constants to `Layout`, protect `constraints.json` and `grading.json` in `Store.default_protected_files` (keeping `context.json` writable), add JSON icebox support (`docs/icebox/*.json` with legacy `*.md` fallback) to `Store`, extend `Quest_spec` with additive optional `status`/`date`/RFC slots/`red_chair.findings[]` and pure status/rewriter/diff helpers, lock top-level metadata in `json_diff_violations`, and stop `bp3 q c --file` from synthesizing `QUEST.md` onto `bp3/quest/<q>`.

## Acceptance gates

Design trace:

```text
$ bp3 q c --file docs/quests/json-demo/quest.json  # no QUEST.md on disk
  -> exit 0; bp3/quest/json-demo holds quest.json + ledger.jsonl only (zero synthetic QUEST.md)
Quest_spec.resolve_status ~quest_json_raw:(Some legacy_no_status) ~quest_md_raw:(Some "---\nstatus: landed\n---")
  -> Some "landed"  (falls through when quest.json omits status)
Quest_spec.rewrite_quest_status_json ~new_status:"landed" raw
  -> sets/inserts "status": "landed" preserving RFC slots, red_chair.findings[], and unknown keys
Store.protected_violations ["constraints.json"; "grading.json"; "context.json"]
  -> ["constraints.json"; "grading.json"]
$ bp3 q icebox r json-idea  # reads docs/icebox/2026-12-02-json-idea.json alongside legacy *.md
```

Runnable goal block:
- **objective:** Establish typed JSON v1 schemas and pure helpers for `quest.json` and `docs/icebox/*.json`, protect governance JSON paths, and make `bp3 q c --file` cleanly JSON-only without breaking any existing hybrid or legacy `.md` files.
- **prove by:** `make check` (`test_layout.ml`, `test_store.ml` covering protected `constraints.json`/`grading.json` + writable `context.json` + JSON/MD icebox parsing & duplicate-stem precedence + malformed JSON degradation, `test_quest_spec.ml` covering `status` enum, additive RFC & `red_chair.findings[]` parsing, QCheck2 `rewrite_quest_status_json` preserving arbitrary extra keys, `resolve_status` fallback, `is_status_only_json_diff`, and `json_diff_violations` refusing metadata edits); `bash test/g.sh` (JSON-only `bp3 q c --file` with zero `QUEST.md` on `bp3/quest/<q>`, `--scaffold` honoring `spec.status`, and `bp3 q icebox r` over mixed `.json` + `.md`).
- **done when:** `make check` and `test/g.sh` pass green, all existing hybrid `quest.json` files without `status` still parse cleanly, `rewrite_quest_status_json` preserves arbitrary extra keys, and `bp3 q c --file` without `--scaffold` creates zero `QUEST.md` commits on the quest state branch.

## Diagram

```text
  quest.json raw ----+---> Quest_spec.parse_string ---> validates version, status?, date?, RFC?, red_chair?, nodes[]
                     +---> resolve_status(quest_json_raw, quest_md_raw)   # JSON.status > QUEST.md.status
                     +---> rewrite_quest_status_json(new_status)          # preserves all other keys
                     +---> is_status_only_json_diff(before, after)        # true iff only top-level status changed

  docs/icebox/*.json | *.md ---> Store.parse_icebox_entry / list_icebox_entries (.json wins on duplicate stem)
```

## Pseudocode

```python
@dataclass(frozen=True)
class RedChairFinding:
    id: str                                        # e.g. "rc.1"
    rule_id: str                                   # e.g. "llm:engineering" | "chapter.stale_context"
    layer: Literal["deterministic", "llm"]
    severity: Literal["critical", "major", "minor"]
    claim: str
    evidence: str
    disposition: Literal["open", "settled", "followup_node", "deferred"]
    resolution: str | None

@dataclass(frozen=True)
class QuestChapters:                               # nested under quest.json "chapters": { ... }
    shape: ShapeChapter | None = None              # problem, goal, success_picture
    scope: ScopeChapter | None = None              # in[], out[] (non-goals)
    contract: ContractChapter | None = None        # inputs[], outputs[], error_codes[]
    design: DesignChapter | None = None            # data_models, state_machine, functions, diagrams[], alternatives_considered[], failure_modes[]
    decisions: list[Decision] = ()                 # [{topic, before, after, owner_words, date}]
    red_chair: RedChairChapter | None = None       # findings[], open_questions[], context_citations[]

def resolve_status(quest_json_raw: str | None, quest_md_raw: str | None) -> str | None:
    if quest_json_raw and (st := extract_status_from_raw(quest_json_raw)):
        return st
    return parse_quest_md_frontmatter_status(quest_md_raw) if quest_md_raw else None

def parse_icebox_entry(slug: str, text: str) -> IceboxEntry:
    return parse_icebox_json(slug, text) if text.lstrip().startswith("{") else parse_icebox_md(slug, text)
```

## Tables

| Field | Value |
|---|---|
| Intent | Add JSON constants, protected paths, JSON icebox parsing, additive `quest.json` RFC/`red_chair`/status helpers, and JSON-only `bp3 q c --file`. |
| Kind | `code` |
| Lane | `standard` |
| Output | `src/quest/layout.ml`, `src/quest/store.ml`, `src/quest/quest_spec.ml`, `src/quest/main.ml`, `test/unit/test_layout.ml`, `test/unit/test_store.ml`, `test/unit/test_quest_spec.ml`, `test/g.sh` |
| Depends on | none |

## Prose

- `Layout` adds `quest_json_file = "quest.json"`, `log_json_file = "log.json"`, `feedback_json_file = "feedback.json"`, `icebox_json_file = "icebox.json"`, and `context_json_file = "context.json"` alongside legacy `.md` constants.
- `Store.default_protected_files` retains `["GRADING.md"; "CONSTRAINTS.md"; "scripts/receipt"; "scripts/red-first"]`; section-level protection for `context.json#chapters.{rules,grading}` is wired in `gov.1` so `chapters.{terms,claims}` stay writable.
- `Quest_spec.json_diff_violations` compares top-level JSON minus `"nodes"` so `Research`/`Explore` nodes may edit only non-self `todo` node entries and cannot silently mutate `status`, `decisions`, or `red_chair`.
