---
node: chapters.1
---

# chapters.1 - chapter-pipeline-brief-check

TL;DR
Ship the shared pure **`Chapter`** pipeline (`src/quest/chapter.ml`: `Repo_ctx`, `Finding`, `Chapter.run`, `design_chapters`, `pre_grade_chapters`), expose `bp3 q check <quest>` (reusing existing `bp3 q` door — zero new top-level CLI surface), wire `pre_grade_chapters` into `handoff`, upgrade `Brief.render` to surgical JSON briefs (`grading.json` + node slice + `decisions[]`, preserving byte-identical historical `GRADING.md` `Brief.is_verbatim`), surface `.governance` in `bp3 config`, and add optional `--rule-ids` on `e grade` stamped onto `ledger.jsonl`.

## Acceptance gates

Design trace:

```text
$ bp3 q check demo --format json  # open critical red_chair finding -> exit 1, findings[0].chapter == "design.unresolved_red_chair"
$ bp3 q demo n n1 brief           # renders node acceptance + design + decisions[] + grading.json rules, cites constraints.json
$ bp3 q legacy n n1 brief         # historical commit with GRADING.md + CONSTRAINTS.md -> byte-identical Brief.is_verbatim == true
$ bp3 q demo n n1 e grade --verdict needs_fix --rule-ids constraints-signoff --reason "..." -> stamps rule_ids on ledger.jsonl
$ bp3 config | jq '.governance'   # -> {"constraints":true,"grading":true,"context":true,"context_claims":N,"stale_context_claims":[]}
```

Runnable goal block:
- **objective:** Ship one DRY `Chapter` pipeline powering design-time `bp3 q check <quest>`, pre-grade `handoff` filtering, surgical JSON grader briefs (with historical `Brief.is_verbatim` compatibility), ledger `rule_ids` on `e grade`, and read-only `bp3 config` governance health.
- **prove by:** `make check` (`test_chapter.ml` unit + QCheck2 laws over `design_chapters` and `pre_grade_chapters` across `alpha|beta|prod` × `micro|standard|high-blast-radius`, unresolved critical/major `red_chair` finding blocking, cited >90d `context.json` claim flagging while uncited >90d claim stays quiet, skill/src mixing detection; `test_brief.ml` verifying `grading.json` + `decisions[]` surgical brief and historical `GRADING.md` `Brief.is_verbatim` byte-identity); `bash test/g.sh` (`bp3 q check <quest>` exit 0/1 JSON+table, `e grade --rule-ids` recorded on `ledger.jsonl`, `bp3 q brief` over `grading.json` + `constraints.json` + `decisions[]`); `bash test/config.sh` (`bp3 config` `.governance` fields); `bash test/completion.sh` (`bp3 q check` and `--rule-ids`).
- **done when:** `make check`, `test/g.sh`, `test/config.sh`, and `test/completion.sh` pass green with zero new top-level CLI surfaces and 100% `Brief.is_verbatim` compatibility on legacy commits.

## Diagram

```text
  Repo_ctx (backpack.json + context.json [terms/rules/grading/claims] + quest.json + map.json + ledger)
     |
     +--> Chapter.check_quest (canonical 7 chapters) ---> bp3 q check <quest> [--chapter <id>] [--format json|table]
     |      |-- shape     (problem/goal/success_picture)
     |      |-- scope     (out[] non-goals on standard+; blast_radius gated by lifecycle)
     |      |-- contract  (inputs/outputs/error_codes on prod / high-blast-radius)
     |      |-- design    (alternatives_considered on standard+; failure_modes on prod; diagrams[].lines)
     |      |-- decisions (owner_words + date on every settled decision)
     |      |-- red_chair (0 open critical/major findings; valid followup_node ids; 0 open_questions; cited >90d claims)
     |      |-- nodes     (DAG + acceptance + step 6.6 skill-node isolation)
     |
     +--> Chapter.check_pre_grade ---> handoff (0-token deterministic filter before cold LLM grade)
     +--> Brief.render (surgical JSON slice: node + chapters.decisions[] + context.json#chapters.grading rules; legacy GRADING.md fallback)
     +--> e grade --rule-ids a,b  ---> ledger.jsonl rule_ids[]
```

## Pseudocode

```python
ChapterId = Literal["shape", "scope", "contract", "design", "decisions", "red_chair", "nodes"]

@dataclass(frozen=True)
class Finding:
    chapter: ChapterId                             # which quest chapter emitted this finding
    rule_id: str                                   # e.g. "chapter.unresolved_red_chair", "constraints-signoff"
    phase: Literal["design", "grade", "warden"]
    layer: Literal["deterministic", "llm"]
    severity: Literal["critical", "major", "minor"]
    target: str
    evidence_ref: str
    summary: str
    disposition: Literal["open", "settled", "followup_node", "waived"] = "open"

@dataclass(frozen=True)
class ChapterSpec:
    id: ChapterId
    required_for: Callable[[Lifecycle, Lane], bool]
    check: Callable[[RepoCtx, QuestSpec], list[Finding]]

def check_quest(ctx: RepoCtx, quest: QuestSpec, only: ChapterId | None = None) -> list[Finding]:
    specs = [s for s in ALL_CHAPTERS if only is None or s.id == only]
    return [f for s in specs for f in check_chapter(ctx, quest, s)]
```

## Tables

| Field | Value |
|---|---|
| Intent | Build shared `src/quest/chapter.ml`, `bp3 q check`, pre-grade checks, surgical JSON `Brief`, `e grade --rule-ids`, and `bp3 config` `.governance`. |
| Kind | `code` |
| Lane | `standard` |
| Output | `src/quest/chapter.ml`, `src/quest/brief.ml`, `src/quest/config.ml`, `src/quest/cli.ml`, `src/quest/main.ml`, `completions/{_bp3,bp3.bash}`, `test/unit/test_chapter.ml`, `test/unit/test_brief.ml`, `test/g.sh`, `test/config.sh`, `test/completion.sh` |
| Depends on | `gov.1 - repo-context-json-and-lint` |

## Prose

- Uses owner-chosen **`Chapter`** terminology everywhere (`src/quest/chapter.ml`, `Finding.chapter`, `design_chapters`, `pre_grade_chapters`).
- Anti-Goodhart invariant: `design.rfc_for_lifecycle` checks structural presence and referential integrity (e.g., `followup_node` exists in `nodes[]`), never prose word counts.
- `bp3 q check <quest>` lives under the existing `bp3 q` door so `CONSTRAINTS.md`/`constraints.json` CLI surfaces stay unchanged.
