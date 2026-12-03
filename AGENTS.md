# bp3 — agent instructions

bp3 is a quest state engine. Work moves as clean git commits;
a small OCaml binary (the `bp3 q` door) is the only writer of
quest state. Read this before touching anything under the
quest storage tree (`docs/quests/`: one folder per quest; a
quest is the DAG of nodes it plans).

## The one rule

Never hand-edit generated quest state. `state.yaml` and
`ledger.jsonl` in a quest folder, and `metrics.jsonl` in a node
folder, are written only through `bp3 q`. Never parse them by
hand to decide anything either:
run `bp3 q r <quest>` and read its JSON verdict.

## Repo Book (`context.json`)

[context.json](context.json) is the single Repo Book with five
chapters: `terms` (typed glossary and avoided aliases), `rules`
(the owner-signed stack — languages, libraries, and CLI surfaces;
adding any takes a `/teach` pitch and a new dated owner-words entry
in `signoffs[]`; `make lint` enforces it), `grading` (deterministic
gate, severity policy, and rule IDs rendered into `correctness` briefs),
`craft` (repo-specific code-craft rules read design-first in `/quest`
and `/red-ink` before internals and enforced by static `craft` graders),
and `claims` (sourced and dated external harness facts; re-check any
claim older than 90 days before citing it). Legacy `CONSTRAINTS.md`,
`CONTEXT.md`, `GRADING.md`, and `docs/concepts.json` remain
read-only compatible for older repos and historical commits.

## Layout

```text
backpack.json            authored: repo manifest (version, repo, lifecycle, lifecycle_note, grade.gate, grade.roles, warden, release)
context.json             authored: Repo Book (version 1; chapters: { terms, rules, grading, craft, claims }; checked by make lint)
docs/icebox/*.json       authored: frozen future-quest sketches (legacy *.md read-only compatible)
docs/quests/<quest>/     one folder per quest, flat, never moved
  quest.json            authored: Quest Book (version 1; status, date, bump, chapters: { shape, scope, contract, design, decisions, red_chair }, nodes[])
  log.json              authored: living run log (legacy LOG.md read-only compatible)
  feedback.json         authored: post-quest human feedback, Warden audit, proposals, disposition (legacy FEEDBACK.md read-only compatible)
  QUEST.md              legacy/optional: markdown view (read-only compatible or generated via --scaffold)
  fsm.yaml               authored: the plan (from plans/ at init)
  state.yaml             GENERATED: stage, commit, cycle (a cache)
  ledger.jsonl           GENERATED: every move, append-only (truth)
  runs/<id>/             tape.log (verbatim), notes.md (lessons)
plans/<type>.yaml        goal_type plans (default: up to ten review rounds)
src/quest/main.ml        the state engine + shared Chapter pipeline (OCaml, yojson + unix)
src/map/                 multi-quest Map engine (bp3_map: pure Quest_map + read-only Quest_map_io)
src/warden/              two-layer deterministic Warden engine + Warden Chapters (bp3_warden)
src/db/                  machine-local SQLite WAL store (bp3_db)
src/repo/                machine-local git repo registry (bp3_repo)
src/ticket/              cross-repo ticket queue (bp3_ticket)
docs/maps/<slug>/        authored multi-quest map specs (map.json, version 1)
docs/dossiers/           research records; they inform, never decide
nodes/ inside each quest folder: one record per node, plus
  metrics.jsonl          GENERATED: grade and author cost samples (bp3 q <quest> metrics)
```

Status is a field in `quest.json` (or legacy `QUEST.md` frontmatter)
(`proposed | active | landed | canceled`), never a folder.
A quest's path must survive its whole life: node records and
other repos point at it.

## Commands

```sh
./bin/bp3 init   # one-time repo setup: global CORE_SKILLS/hooks (+ local DEV_SKILLS in self mode), backpack.json & plans/
./bin/bp3 init-repo --lifecycle alpha|beta|prod   # scaffold backpack.json (explicit lifecycle, zero default) & plans/ in current repo
./bin/bp3 config                         # show resolved mode, backpack.json (lifecycle), context.json (or legacy docs/concepts.json), and global paths
./bin/bp3 skills prune-local             # remove legacy repo-local generated skills & hooks
./bin/bp3 q c <quest> --type default   # create a quest
./bin/bp3 q c [<quest>] --file docs/quests/<quest>/quest.json [--scaffold]   # atomic declarative quest + nodes init (E_INVALID_SPEC / E_LIFECYCLE_MISSING on invalid graph or missing blast_radius)
./bin/bp3 q check <quest> [--chapter <id>] [--format json|table]   # shared Chapter pipeline check over quest.json + context.json
./bin/bp3 q <quest> c <node> [--kind code|direct|research|explore|human-gate] [--target "..."] [--max-iterations N]
./bin/bp3 q r <quest>                  # rollup JSON: nodes, states, legal edges, yolo_approvals
./bin/bp3 q <quest> n <node> r         # read one node
./bin/bp3 q <quest> n <node> e handoff --commit <sha> [--allow-protected] [--outcome hit|missed|inconclusive] --reason "..."   # checks clean tree, dep ancestry (E_MISSING_ANCESTOR), protected/docs-only (E_PROTECTED_FILE / E_DOC_ONLY_NODE)
./bin/bp3 q <quest> n <node> e iterate --note "..."                    # explore iteration (refuses E_EXPLORE_BOUND at --max-iterations)
./bin/bp3 q <quest> n <node> e approve --reason "..."                  # human-gate approval (BP3_DECIDER=human or human-approved-llm-yolo)
./bin/bp3 q <quest> n <node> e grade --verdict ship|needs_fix [--rule-ids a,b] --reason "..."   # auto-lands on ship under default land: auto
./bin/bp3 q <quest> n <node> e land --reason "..."                     # opt-in land: manual plans only
./bin/bp3 q <quest> n <node> brief [--role correctness|craft|red-chair] [--desk <path>]   # role-scoped cold brief from the bound commit (context.json#chapters.grading / chapters.craft + quest.json)
./bin/bp3 q <quest> metrics scrape|r   # collect, then read, what grades and author cycles cost
./bin/bp3 q <quest> scratchpad add|resolve|read [...]  # quest-scoped non-git JSONL scratchpad (never committed, never in grader briefs; open gotchas surface in warden)
./bin/bp3 warden [<quest>] [--last N|--all] [--no-sessions] [--format json|table]  # two-layer deterministic audit + Warden Chapters (read-only)
./bin/bp3 map list|ls|r|read|diagram|check|wave [<slug>] [--branch <ref>] [--format ...]  # multi-quest DAG, waves, and owns conflict checks (read-only)
./bin/bp3 release (<quest> | --map <slug> [--partial] | --commit <sha>) [--bump ...] [--ff-only] [--no-gh] [--dry-run]  # owner-gated Tiered CAS promote & semver release
./bin/bp3 harness desk prepare|land|release --draft <slug> [--target <branch>]      # isolated draft worktree & CAS rebase land
./bin/bp3 harness desk prepare --map <slug> [--base <ref>]                          # isolated map/<slug> integration desk
./bin/bp3 harness desk prepare --quest <quest> [--base <ref>]                       # isolated quest/<quest> desk (optionally branched off map/<slug>)
./bin/bp3 db info [--format json|table]                                             # machine-local SQLite control plane status
./bin/bp3 repo add|list|remove [...]                                                # local repo registry (auto-registered on bp3 init)
./bin/bp3 ticket add|list|read|claim|unclaim|done|dismiss [...]                     # cross-repo ticket queue
dune build src/quest/main.exe          # (make check does this)
make check                             # inner loop: lint, dune build, dune test (seconds)
make check-full                        # grade/land gate: check + all suites in suites.tsv
```

Two independent dimensions: `goal_type` is the plan (stages and
gates, YAML in `plans/`), `engine` is who executes (single,
master-subagents, panes, workflows). A reviewer who refactors
takes a fix edge and produces a new commit; verdicts always bind
to the exact commit reviewed.

## Working agreements

- Teach before building: when a quest or design is new, teach the
  concepts back to the human (concept, before, change, after,
  bites, transfer cues) and get the nod before implementation.
- Up to ten review rounds by default (`max_cycles: 10`, owner
  2026-11-21: "increase the rounds to 10, i do not want to be
  involved"; was 3 since 2026-11-19): a `needs_fix` below the cap
  returns the node to todo for another round; one at the cap
  escalates to the human.
- Ledger is truth; `state.yaml` is its cache. Refused moves are
  ledgered too. Only clean commits move — dirty worktrees are
  never state.
- Tape is evidence, never parsed into facts. Ledger lines are
  emitted deliberately at the moment a fact happens.
- Integration branch is `master`. Keep `master` clean: multi-turn
  planning (`/quest`, `/red-ink`) uses `bp3 harness desk prepare --draft`
  and lands via `land --draft`; `/icebox` commits directly on `master`
  only when `target_dirty == false` (else draft desk). Quest work lives
  on `quest/<slug>` branches until the human promotes it. Commits
  use the bp3 format (TL;DR, For humans, For LLMs) via `/commit`.
- Verify with `make check` while working and `make check-full`
  before handoff (the grade/land gate); say plainly what was not run.
  Never claim a gate passed that was dropped or skipped.
