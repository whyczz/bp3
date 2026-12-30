# bp3 — agent instructions

bp3 is a quest state engine. Work moves as clean git commits;
a small OCaml binary (the `bp3 q` door) is the only writer of
quest state. Read this before touching anything under the
quest storage tree (`docs/quests/`: one folder per quest; a
quest is the DAG of nodes it plans).

## The one rule

Never hand-edit generated quest state. Live quest/node state,
`ledger_events`, `metrics`, and `kv_config` live in the
machine-local SQLite WAL store (`~/.local/share/bp3/bp3.sqlite`,
overridable via `BP3_DB`) and are written only through `bp3 q`
and `bp3 db`. Never parse or edit `bp3.sqlite` by hand to decide
anything either: run `bp3 q r <quest>` (rollup) or
`bp3 q <quest> n <node> r` (single node, with ledger-projected
`revisions[]` and `grades[]`) and read its JSON verdict.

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
claim older than 90 days before citing it).

## Layout

```text
backpack.json            authored: repo manifest (version, repo, lifecycle, lifecycle_note, domain|domains [llm-tool, web-automation, rich-web-ui], tool, uses_tools, provides, requires, deployment.targets, planning.passes, execution.gate, execution.graders, warden, release)
context.json             authored: Repo Book (version 1; chapters: { terms, rules, grading, craft, claims }; checked by make lint)
docs/icebox/*.json       authored: frozen future-quest sketches
docs/quests/<quest>/     one folder per quest, flat, never moved
  quest.json             authored: Quest Book (version 1; status-immutable `proposed` during execution until `bp3 release` stamps `landed`; date, bump, optional `auto_land`, chapters: { nodes, shape, scope, contract, design, decisions, red_chair }; optional depth-2 node.chapters: { contract, design, decisions })
  feedback.json          authored: post-quest human feedback, Warden audit, proposals, disposition
~/.local/share/bp3/bp3.sqlite   GENERATED: machine-local SQLite WAL store (schema v7; `BP3_DB` override): repos, quests, nodes, ledger_events (append-only truth; projects revisions[] and grades[]), metrics, kv_config, commit_changes_cache, tickets (with owner-gated `auto_land`), maps, map_events, scratchpad_entries, quest_sessions, desks, red_ink_events, deployments, release_acks
plans/<type>.yaml        goal_type plans (default: up to ten review rounds)
src/quest/main.ml        the state engine + shared Chapter pipeline (OCaml, yojson + unix)
src/map/                 multi-quest Map engine (bp3_map: pure Quest_map + SQLite Map_store + Quest_map_io)
src/red_ink/             deterministic `/red-ink` slice FSM, circuit breaker, & CLI (bp3_red_ink: pure Red_ink + SQLite Red_ink_io)
src/warden/              two-layer deterministic Warden engine + Warden Chapters (bp3_warden)
src/db/                  machine-local SQLite WAL store, VACUUM INTO backups, integrity check, kv_config (bp3_db)
src/repo/                machine-local git repo registry (bp3_repo)
src/ticket/              cross-repo ticket queue (bp3_ticket)
src/tool/                composable `llm-tool` catalog, HTTP envelope & health/schema conformance checker, bounded teach-card compiler, and non-clobbering global skill installer (bp3_tool)
src/registry/            unified host registry & deployment plane (`bp3 registry` for 2A live-linked tools, 2B zero-shell service adapters, capability discovery, and SQLite v5 `deployments` ledger; bp3_registry)
src/log/                 read-only cross-repo activity feed (`bp3 log` over `bp3.sqlite` v5 + bounded read-only git history; bp3_log)
docs/maps/<slug>/        authored multi-quest map specs (map.json, version 1 with optional typed chapters; read-only `proposed` during execution until `bp3 release --map` stamps `landed` once)
docs/dossiers/           research records; they inform, never decide
```

`quest.json` and `map.json` stay status-immutable (`proposed`) during
execution while live `active` / `canceled` lifecycle lives in
`bp3.sqlite` (`bp3 q c` / `bp3 map start` activate; `bp3 q d` /
`bp3 map cancel` set SQLite `status = 'canceled'` without dirtying git)
until `bp3 release` stamps `"status": "landed"` once. Status is never a
folder; a quest's path survives its whole life.

## Commands

```sh
./bin/bp3 -C <dir> <cmd> ...   # global repeatable -C <dir> / -C=<dir> flag (like git -C; overrides ambient BP3_ROOT for desk targeting without cd)
./bin/bp3 init   # one-time repo setup: global CORE_SKILLS/hooks (+ local DEV_SKILLS in self mode), backpack.json & plans/
./bin/bp3 init-repo --lifecycle alpha|beta|prod [--domain llm-tool] [--domain web-automation] [--domain rich-web-ui]   # scaffold backpack.json (explicit lifecycle, zero default), optional composable domain context.json & plans/ in current repo
./bin/bp3 config                         # show resolved mode, backpack.json (lifecycle), context.json, and global paths
./bin/bp3 skills prune-local             # remove legacy repo-local generated skills & hooks
./bin/bp3 q c <quest> --type default   # create a quest
./bin/bp3 q c [<quest>] --file docs/quests/<quest>/quest.json [--prepare-desk [--base <ref>]]   # atomic declarative quest + nodes init (+ optional 1-shot desk prep returning {desk, ready[]}; E_INVALID_SPEC / E_LIFECYCLE_MISSING on invalid graph or missing blast_radius)
./bin/bp3 q check <quest> [--chapter <id>] [--format json|table]   # shared Chapter pipeline check over quest.json#chapters.<id> + context.json (preflight_research, 10 red-ink dims, node tldr & vague-name lint)
./bin/bp3 q <quest> c <node> [--kind code|direct|research|explore|human-gate|human-actor] [--target "..."] [--max-iterations N]
./bin/bp3 q r <quest>                  # rollup JSON/table/tree: nodes (with tldr, approval), states, legal edges, approvals, yolo_approvals
./bin/bp3 q <quest> n <node> r         # read one node (includes ledger-projected revisions[] and grades[])
./bin/bp3 q <quest> n <node> e handoff --commit <sha> [--prepare-grades [--attempt N]] [--allow-protected] [--outcome hit|missed|inconclusive] --reason "..."   # checks clean tree, dep ancestry (E_MISSING_ANCESTOR), protected/docs-only (E_PROTECTED_FILE / E_DOC_ONLY_NODE); --prepare-grades prepares detached grade desk + sibling brief files + 3-line prompt_stub
./bin/bp3 q <quest> n <node> e iterate --note "..."                    # explore iteration (refuses E_EXPLORE_BOUND at --max-iterations)
./bin/bp3 q approve [<quest> [<node>]] [--show] [--expect-seq <n>] [--commit <sha>] --reason "..."  # compact auto-resolved approve (or `bp3 q <quest> approve <node> --reason "..."`, short alias for `n <node> e approve --reason "..."`; human-gate: human, human-lgtm-from-llm-session, or yolo; human-actor: human or human-lgtm-from-llm-session after explicit owner LGTM in-session)
./bin/bp3 q <quest> n <node> e grade --verdict ship|needs_fix [--rule-ids a,b] [--release-desk <run_id>] --reason "..."   # auto-lands on ship under default land: auto; --release-desk verifies HEAD+clean before casting, releases desk, returns quest_ready + quest_fin
./bin/bp3 q <quest> n <node> e land --reason "..."                     # opt-in land: manual plans only
./bin/bp3 q <quest> n <node> brief [--role correctness|craft|red-chair] [--desk <path>] [--out <path>]   # role-scoped cold brief from the bound commit (context.json#chapters.grading / chapters.craft + quest.json); --out writes file + returns 3-line digest-verified prompt_stub
./bin/bp3 q <quest> metrics scrape|r   # collect, then read, what grades and author cycles cost
./bin/bp3 q <quest> scratchpad add|resolve|read [...]  # quest-scoped SQLite scratchpad (`scratchpad_entries` in bp3.sqlite; never committed, never in grader briefs; open gotchas surface in warden)
./bin/bp3 warden [<quest>] [--last N|--all] [--no-sessions] [--format json|table]  # two-layer deterministic audit + Warden Chapters + red-ink detectors (read-only)
./bin/bp3 warden human-log (<quest> | --session <id|latest>) [--phase red-ink]     # extract USER_INPUT + ask_question/AskUserQuestion TOOL_RESULT turns
./bin/bp3 red-ink start|tick|advance|back|resume|status|finish [...]               # deterministic SQLite v4 `/red-ink` slice FSM & 5/8-turn breaker (quests + recursive maps)
./bin/bp3 pass list|render <quest|map|red-ink> --stage <entry|exit> [...]          # render cold planning passes (`backpack.json#planning.passes`) to atomic briefs + 3-line prompt_stubs
./bin/bp3 tool list|teach|install|check [<tool>...] [...]                           # catalog, compile <=4KB LLM teach cards, install non-clobbering global SKILL.md, and verify HTTP JSON conformance of `domain="llm-tool"` repos
./bin/bp3 registry list|find|status|up|rollback|history [...]                       # unified host registry & deployment plane for 2A live-linked tools, 2B zero-shell service adapters, capability discovery (`provides[]`/`requires[]`), and `deployments` history
./bin/bp3 log [--last 7d] [--from ...] [--to ...] [--repo ...] [--kind ...] [--milestones] [--branches all|default] [--mine] [--author ...] [--limit N] [--format json|table]  # read-only cross-repo activity feed over `bp3.sqlite` v5 and registered repo git history (works outside git repos; never creates `BP3_DB`)
./bin/bp3 map list|ls|r|read|diagram|check|wave [<slug>] [--branch <ref>] [--format ...]  # multi-quest DAG, waves, and owns conflict checks (resolves active map from SQLite)
./bin/bp3 map start|unlock|merged|wave-pass|cancel <slug> [...]  # SQLite map FSM edges (`unlock` requires BP3_DECIDER=human; `map.json` stays read-only `proposed` until release)
./bin/bp3 release (<quest> | --map <slug> | --commit <sha> [--ticket <id>]) [--bump ...] [--ff-only] [--no-gh] [--no-deploy] [--dry-run | --auto] [--ack-session <id> --ack-step <n> --preview-digest <hex>]  # owner-gated, chat-LGTM-acked, or up-front `--auto` Tiered CAS promote, semver release, and post-tag on_release rollout (`--dry-run` surfaces `worktree_blockers[]`, `auto_land`, + `preview_digest`; `--auto` emits `approver: "policy:auto_land"`)
./bin/bp3 harness desk prepare|land|release --draft <slug> [--target <branch>]      # isolated draft worktree & CAS rebase land
./bin/bp3 harness desk prepare --map <slug> [--base <ref>]                          # isolated map/<slug> integration desk (auto-starts map in SQLite)
./bin/bp3 harness desk prepare --quest <quest> [--base <ref>]                       # isolated quest/<quest> desk (auto-records map quest_started when --base map/<slug>)
./bin/bp3 harness desk list [--quest <q>] [--all] [--format json|table|list]          # list open desks (SQLite `desks` table + live git state; `--all` spans all registered repos)
./bin/bp3 q d <quest> --reason "..."   # abort quest: sets SQLite quests.status='canceled' + ledger deleted without dirtying git
./bin/bp3 db info [--format json|table]                                             # machine-local SQLite control plane status
./bin/bp3 db check [--format json|table]                                            # integrity_check, foreign_key_check, cloud-sync warning, read-only sandbox_hint
./bin/bp3 db backup [--to <dir>] [--keep N]                                         # VACUUM INTO local APFS temp -> integrity_check -> snapshot + daily pruning
./bin/bp3 db config [get <k> | set <k> <v> | unset <k>] [--format json|table]       # whitelisted kv_config (backup_dir, backup_keep, setup_slow_s, depth_cap)
./bin/bp3 repo add|list|remove [...]                                                # local repo registry (auto-registered on bp3 init)
./bin/bp3 ticket add|list|read|claim|unclaim|done|dismiss|auto-land [...]           # cross-repo ticket queue (`add --auto-land` and `auto-land <id> --on|--off` require owner decider)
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
  involved"; was 3 since 2026-11-19): a `needs_fix` below the node's
  effective `cycle_cap` returns the node to todo for another round;
  one at the cap escalates to the human (`kind: "cycle_cap"`). Each
  human `e resume` (`BP3_DECIDER=human`) from a `cycle_cap` block
  doubles only that node's effective cap geometrically (`10 -> 20 ->
  40 -> 80`, Ticket #158), preserving cumulative cycle numbering and
  never doubling on unrelated blocks.
- Ledger is truth (`ledger_events` in `bp3.sqlite` is the sole stored
  state truth; `revisions[]` and `grades[]` are projected read-only;
  zero hidden `refs/heads/bp3/*` branches are created). Only clean
  commits move — dirty worktrees are never state.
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
- Standardized CLI output (#123): human-facing read/list/status doors
  auto-select aligned UTF-8 tables on TTY stdout (`Unix.isatty Unix.stdout`,
  never `stdin`) and single JSON when piped/redirected, with explicit
  `--format json|table|list` (`list` strictly on collection doors);
  machine-only and mutating write doors (`hooks`, `brief`, `pass render`,
  `db backup`, `db config set|unset`, `release`, `registry up|rollback`,
  `llm-tool` `health`/`schema`) stay JSON-by-default on TTYs. Pass explicit
  `--format json` when scripting inside an agent PTY.
- Three-point release-version provenance (#129): `bp3 release` only syncs
  `src/quest/gitx.ml` (self mode) or an existing tracked root `VERSION`
  file (never arbitrary downstream version literals); verify intended git
  tag, built release artifact, and installed `$PATH` binary independently
  even when `health` and `schema` agree (cross-repo handoff: update
  external `bp3-yap-skills/skills/expert-cli/SKILL.md`).
