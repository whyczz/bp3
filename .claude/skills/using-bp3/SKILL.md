---
name: using-bp3
description: "Operate bp3 correctly in this repo: quest folders, bp3 q edges, ledger discipline, and verification, for any Controller or Worker session."
---
<!-- GENERATED from skills/using-bp3/SKILL.md by: bp3 skills install --harness=claude. Edit the source, then re-run. -->

# Using bp3

Use when working in the bp3 repo and the task touches quest
state: starting a quest, advancing one, recording a review or a
blocker, landing, or recovering after a dead session. Invoked by
a human, Controller, or Worker by name (`/using-bp3`,
`$using-bp3`). One output: bp3 operations performed through
`bp3 q`, with state read from its JSON verdicts.

Use `quest` instead to frame a new quest's intent and shape,
including its Quest Book `quest.json` (chapters + nodes). To run a whole quest,
use `induct`, the default: this session authors each
node, and fresh graders judge each commit in the background
from the brief `bp3 q <quest> n <node> brief` renders (unattended
no-human rails are the default; use `induct-human-in-loop` for
interactive confirmation pauses).
General coding in this repo does not need this skill.

## Procedure

1. Read state first: `./bin/bp3 q r <quest>` (the slim rollup),
   `./bin/bp3 q r` (every quest), `./bin/bp3 q <quest> n <node> r`
   (one node, including chronological `revisions[]` and `grades[]`
   projected read-only from `bp3.sqlite` `ledger_events`), and
   `./bin/bp3 q check <quest> [--file <path>] [--chapter <id>] [--format json|table]`
   (strict flags returning resolved `file` + `digest`; deterministic Chapter
   pipeline over `quest.json#chapters.<id>` + Repo Book `context.json`,
   including `chapters.shape.preflight_research`, all 10 `/red-ink`
   dimensions, required single-line node `tldr`, concrete descriptive node
   names, Major `chapter.intermediate_pins_full_gate` lint when `execution.fast_gate`
   is set, and advisory `Minor` `chapter.embedded_owner_signoff` lint for
   un-gated pre-code owner signoffs; `bp3 q r <quest>` surfaces node `tldr`
   in JSON/table/tree output). Never query or edit `bp3.sqlite` by hand to
   decide anything.
2. Start a quest with `./bin/bp3 q c <quest> --type <goal_type>`,
   then each node with
   `./bin/bp3 q <quest> c <node> [--kind code|direct|research|explore|human-gate|human-actor]`
   (`explore` nodes require `--target "<goal>"` and accept
   `--max-iterations <n>`), **or** initialize the whole quest and all
   nodes atomically from a declarative schema-v1 `quest.json` with
   `./bin/bp3 q c [<quest>] --file docs/quests/<quest>/quest.json [--prepare-desk [--base <ref>]]`
   (`--prepare-desk` also prepares the central quest desk under `/tmp/bp3-desks/` — override via `BP3_DESKS_DIR` — and returns `{desk, ready[]}`; requires `chapters.nodes[]` with optional depth-2 `node.chapters: { contract, design, decisions }` — flat DAG, nested `node.chapters.nodes` is forbidden; pre-validates the full DAG and stage-gated `blast_radius` under
   explicit `quest > map > repo` lifecycle resolution — refusing
   `E_INVALID_SPEC` or `E_LIFECYCLE_MISSING` with zero partial rows;
   `alpha` skips `blast_radius`, `beta` requires `surfaces` +
   `backwards_compat`, `prod` requires `+ rollback`; when `quest.json` is
   committed, `bp3 q ... brief [--role correctness|craft|red-chair] [--out <path>]` renders structured acceptance,
   `Lifecycle:`, `Blast radius:`, `node.chapters.{contract, design, decisions}`,
   `chapters.decisions[]`, and
   `context.json#chapters.grading` (for `correctness`) or `context.json#chapters.craft` (for `craft`) straight
   from the bound commit — with `--out <path>` returning a 3-line digest-verified `prompt_stub` — and `handoff` protects `quest.json` and `context.json` under
   `E_PROTECTED_FILE`, with `Research`/`Explore` allowed to edit only
   non-self `todo` node entries inside `chapters.nodes[]`). `backpack.json#execution.graders` (exposed via
   `bp3 config` `.repo_config.execution.graders`) configures parallel specialist
   grader roles (`correctness`, `craft`, `red-chair`) per lane, and optional
   `backpack.json#execution.fast_gate` runs the fast inner-loop gate on
   intermediate `code` nodes while reserving full `execution.gate`
   (`./scripts/receipt`) for tail `code` nodes (sinks of the `code` subgraph). The
   engine derives rule IDs from checked evidence, not caller assertions. Legacy
   `--rule-ids` only asserts the derived union. Live quest/node state is
   written transactionally to `~/.local/share/bp3/bp3.sqlite` (`BP3_DB`
   override) with zero hidden `refs/heads/bp3/*` branches and never dirties
   the working tree; `quest.json` stays status-immutable (`proposed`) during
   execution until `bp3 release` stamps `status: landed` once, and
   `./bin/bp3 q d <quest> --reason "..."` aborts a quest by setting SQLite
   `quests.status = 'canceled'` without dirtying git. `quest.json` and
   `feedback.json` are authored (live ledger, metrics, scratchpad, sessions,
   desks, `red_ink_events`, `deployments`, and `release_acks` live in `bp3.sqlite`, schema v7). `goal_type` is the plan in
   `plans/` (default: up to ten review rounds). Who executes (the
   engine) is not a `bp3 q` flag.
3. Dependencies are set at create with `--depends-on` (quest
   deps by quest name on `q c`; node deps, same quest, on
   `q <quest> c <node>`) and recorded in the ledger. `handoff`
   refuses (`E_DEPENDENCY`, `facts.blocked_by`) until every
   node dependency is `landed` or `deleted` (a quest dependency:
   it has nodes, all `landed` or `deleted`, and is not itself
   deleted), and refuses (`E_MISSING_ANCESTOR`, `facts.missing`)
   if any landed node dependency carrying a commit is not a git
   ancestor of `--commit`. Node deps can be redeclared later with
   `q <quest> dep <node> --depends-on <a,b> --reason <why>`.
4. Take only legal moves: the verdict JSON's `legal_edges`
   lists them, cast as `./bin/bp3 q <quest> n <node> e <edge>`.
   Default happy path for `code` nodes is two edges (`land: auto`):
   from `todo`, `handoff --commit <sha> --prepare-grades --reason "..."`
   binds the approved basis and returns `handed_off`, a detached desk
   and `grade_prep.roles[].prompt_stub`. For deferred preparation or
   interruption read `bp3 q <quest> n <node> r` and at an author boundary
   use `bp3 q <quest> n <node> prepare-grades --attempt N` with the
   recorded next attempt. Never repeat a committed handoff. A new
   reservation supersedes the old attempt; a standalone brief cannot.
   Follow induct-quest's direct collection protocol: dispatch all roles
   with exact stubs, record launch IDs before wait, retain unchanged
   answers and actual correctness captures with exact-byte hashes.
   Missing role? Keep dispatch history and retry the whole roster fresh.
   Without verifiable captures do not cast. Submit only
   `bp3 q <quest> n <node> e grade --evidence FILE [--release-desk <run_id>] --reason "..."`
   with the registered evidence.json. Same guard through `u` and `update`.
   The engine checks the clean bound desk even without cleanup, derives
   one verdict and consumes once. Ship lands directly (or `approved` ->
   `land` under `land: manual`); a verified mandatory failure forces
   `needs_fix`. Missing proof is not a failed check. Cleanup runs after
   commit; on warning re-read, never recast. Untrusted policy or owner
   findings require separate block and human resume, not a retry with
   different policy. Standalone `verify` is retired (`E_USAGE`).
   Use `block` from any of the three active states (todo, handed_off,
   approved) for unplanned blockers. `handoff` refuses edits to protected
   governance paths (`context.json`, `quest.json`, `scripts/receipt`,
   `scripts/red-first`) with
   `E_PROTECTED_FILE` unless `--allow-protected` is passed.
   Non-`code` node flavors:
   - `direct`: `handoff --commit <sha>` auto-lands directly without a
     cold grade.
   - `research`: `handoff --commit <sha>` auto-lands; refuses any
     non-`docs/` path (`E_DOC_ONLY_NODE`) and quest metadata or own/non-`todo`
     node entries in `quest.json` (`E_PROTECTED_FILE`), while allowing updates to
     downstream `todo` node entries in `quest.json`.
   - `explore`: `e iterate --note "<what>"` logs bounded attempts
     (refuses `E_EXPLORE_BOUND` once `--max-iterations` is reached);
     `handoff --commit <sha> --outcome hit|missed|inconclusive`
     enforces the same docs-only + downstream-`todo` rules and
     auto-lands.
   - `human-gate`: `bp3 q approve [<quest> [<node>]] --reason "<why>"` (or
     explicit `bp3 q <quest> approve <node> --reason "<why>"`, short alias for
     `e approve --reason "<why>"`) lands with no commit
     when `BP3_DECIDER=human` (direct terminal), `BP3_DECIDER=human-lgtm-from-llm-session`
     (agent-recorded **only after explicit owner LGTM in-session**, never autonomous),
     or `BP3_DECIDER=human-approved-llm-yolo`
     under default unattended `induct` (surfaced in `bp3 q r <quest>`
     `yolo_approvals`; all approvals surface with their distinct `decider` in
     `bp3 q r <quest>` `approvals[]` / `nodes[].approval` and `bp3 warden`
     `planned_gates[].decider`). Model planned owner decisions and waits as
     `--kind human-gate` nodes (surfaced in `bp3 warden`
     `planned_gates`, `0` `human_steer`); reserve `e block` strictly
     for unplanned mid-node blockers (`Major human_steer`).
   - `human-actor`: inspect the sole pending approval with
     `bp3 q approve --show [--format json|table]` (`{ok, quest, node, kind, tldr, desk, seq, head_commit}`)
     and land under `BP3_DECIDER=human` (direct terminal) or
     `BP3_DECIDER=human-lgtm-from-llm-session` (**only after explicit owner LGTM
     in-session**, never autonomous) with optional `--expect-seq <n>`
     and `--commit <sha>` CAS checks (refuses `human-approved-llm-yolo` with
     `E_HUMAN_REQUIRED`; `E_STALE_WORLD`/`E_COMMIT_MISMATCH` on drift;
     surfaced distinctly in ledger, `bp3 q r` `approvals[]`, and `bp3 warden`
     `planned_gates[].decider` with `0` `human_steer`;
     format manual owner commands as paste-safe fenced `bash` blocks with trailing `\`
     and `!` strictly on line 1 for Pi):

```bash
! BP3_DECIDER=human bp3 q approve \
  --expect-seq "$SEQ" \
  --commit "$SHA" \
  --reason "verified physical action"
```

   `resume` is strictly human-only (`BP3_DECIDER=human`) and accepts optional
   `--commit <sha>` (`e resume --commit <sha> --reason "<why>"`)
   to bind an owner scope-merge baseline without overwriting `nodes.last_commit`
   (splits `Signed scope delta` vs `Author delta` in grading briefs and enforces
   descendant ancestry at `handoff`):

```bash
! BP3_DECIDER=human bp3 q "$QUEST" n "$NODE" e resume \
  --commit "$SHA" \
  --reason "merged signed scope update"
```

   `delete` (`./bin/bp3 q <quest> d <node>`) is the owner's
   call (the engine requires a human only to delete a blocked
   node). Every move, `d` included, needs `--reason` (or `--note` for
   `iterate`); it is
   recorded on the move's ledger line. Verdicts bind to the exact
   current commit. A `needs_fix` below the node's effective `cycle_cap`
   returns the node to todo; at the cap it escalates to blocked
   (`kind: "cycle_cap"`) — do not work around it. A human `e resume`
   (`BP3_DECIDER=human`) from a `cycle_cap` block doubles only that
   node's effective cap geometrically (`10 -> 20 -> 40 -> 80`), keeps
   cumulative cycle numbering, and surfaces `cycle_cap` +
   `next_escalation_cycle` in status and blocked diagnostics (unrelated
   manual `block` resumes do not double the cap). A `--mechanical`
   `needs_fix` (an exact file, line and text fix, no judgment call)
   requires verified all-mechanical blockers and all checks passed; it
   returns to todo at any cycle and never blocks (flags cannot select it).
5. Commit work before handing it off. Only clean commits move:
   `handoff` refuses any dirty working tree (`E_DIRTY_TREE`),
   quest folders included, and binds only a commit that exists
   (`E_COMMIT_MISMATCH`).
6. Recover from the ledger, not from memory: after a dead
   session, `bp3 q r <quest>` rebuilds state from `bp3.sqlite`
   `ledger_events`. Transcripts and tapes are evidence, never
   state, and tape is never parsed into facts.
7. Verify with `make check` while working and on intermediate `code`-node
   handoffs/grades when `execution.fast_gate` is configured, and with full
   `execution.gate` (`make check-full` / `./scripts/receipt`) on tail `code`
   nodes, single-tier repos, and release (the full gate); report exactly what
   ran.
8. Measure with `./bin/bp3 q <quest> metrics r`: what each grade
   and author cycle cost (wall, tool calls, tokens), each
   cycle's time in todo and handed_off, per-cycle specialist
   `coverage` (`expected_roles`, `measured_roles`, `missing_roles`,
   `complete`) plus rollup `partial_grades` (projected from
   cycle-aware `mechanical_delta` rosters and `grade.role.<role>`
   samples, with missing roles surfaced in `bp3 warden`
   `coverage_gap`), and node and quest
   roll-ups. `./bin/bp3 q <quest> metrics scrape` collects from
   Claude Code, pi, and agy transcripts and is safe to re-run; it
   joins `PI_SESSION_ID`-bound `codemode` handoffs strictly by
   `session_id` (zero legacy fallback when bound), isolates clean
   exit-0 no-text runs as `status: "empty_verdict"` so one fresh
   retry joins cleanly, reports exact violated invariants in
   `role_joins[].reason` (`bad_usage`, `missing_tool_result`,
   `report_mismatch`, `time_window`, `commit_mismatch`,
   `digest_mismatch`), and exits 1
   when a number could not be checked and was not written (a
   grade transcript that disagrees with the harness report, or
   an author window holding a usage-less line), which is
   a finding to report, not a failed step. Its samples
   live in `bp3.sqlite` `metrics`, GENERATED like `ledger_events`:
   never hand-edit it.
9. Promote and release only on explicit owner go (manual `BP3_DECIDER=human`,
   verified chat-LGTM ack via `--ack-session <id> --ack-step <n> --preview-digest <digest>`,
   or up-front `--auto` on an eligible opted-in alpha/beta quest or `--commit --ticket <id>`):
   - Preview first: `./bin/bp3 release (<quest> | --map <slug> | --commit <sha> [--ticket <id>]) --dry-run`
     is read-only and surfaces `ready_to_release`, deduplicated
     `worktree_blockers[]` (`Worktree.inspect_info`), `auto_land: {eligible, reasons}`,
     and deterministic `preview_digest` (binding repo, target, SHAs, tag, `--no-gh`,
     `--no-deploy`, `--ticket`, and remote).
   - Up-front auto-land (`--auto`, Ticket #174): for low-blast-radius `alpha`/`beta`
     quests (`master:quest.json` `auto_land: true`) or owner-opted bugfix tickets
     (`bp3 ticket add --auto-land` / `bp3 ticket auto-land <id> --on`), run
     `./bin/bp3 release <quest> --auto` or `./bin/bp3 release --commit <sha> --ticket <id> --auto`
     with `BP3_DECIDER` unset. Reads `backpack.json` (`release.auto_land` kill switch,
     `execution.gate`) and `quest.json` strictly from `refs/heads/<target>`, runs the
     trusted gate fresh even on fast-forward, refuses ineligible/prod/major/protected
     edits with `E_AUTO_LAND_INELIGIBLE`, and records `approver: "policy:auto_land"`
     (in verdict JSON, ledger promote, git tag trailers, and `bp3 log --kind release`).
   - Chat-LGTM acked release (Ticket #122): after the owner replies LGTM in chat
     to that `--dry-run` preview, the agent may execute with `BP3_DECIDER` unset
     using `--ack-session <id> --ack-step <n> --preview-digest <digest>` (refuses
     `--ack-session latest` and `--publish-only` with `E_USAGE`, dirty checkouts
     with `E_DIRTY_TREE`, scope/SHA drift with `E_STALE_WORLD`, invalid/generic
     turns with `E_ACK_INVALID`, and duplicate turns with `E_ACK_REPLAY`; claims
     append-only SQLite v7 `release_acks` post-verify with pre-CAS rollback and
     records `approver: "human"` separately from `executor` and `map_events.decider`):

```bash
./bin/bp3 release "$QUEST" \
  --ack-session "$SESSION_ID" \
  --ack-step "$STEP" \
  --preview-digest "$DIGEST"
```

   - Manual owner release (paste-safe fenced `bash` blocks; trailing `\` with zero
     trailing spaces, `!` strictly on line 1 for Pi):
     - Quest promotion: `BP3_DECIDER=human ./bin/bp3 release <quest>`
       (override level with `--bump major|minor|patch|none`, force local tag with
       `--no-gh`, skip post-tag rollout/install with `--no-deploy` (`--no-install`
       alias), or recover failed GitHub publishing with manual `--publish-only`);
       in `alpha` or `beta` effective lifecycle, declared `bump: major` is
       soft-clamped to `minor` with `W_PRE_PROD_MAJOR_CLAMPED` unless explicit
       `--bump major` is passed. After promotion, release atomically auto-closes
       open/claimed tickets declared in `quest.json#closes_tickets` post-CAS
       (emitting `closed_tickets`, non-fatal `skipped_tickets`, and
       `W_TICKET_CLOSE_FAILED` on DB error; previewed read-only on `--dry-run`,
       omitted on `--commit`), then auto-releases clean quest/grade desks and
       deletes merged local `quest/<slug>` branches (skipping dirty desks).

```bash
! BP3_DECIDER=human ./bin/bp3 release "$QUEST"
```
   - Sweep leftover desks/branches anytime with
     `./bin/bp3 harness desk prune [--dry-run]`, and inspect open desks
     across all registered repos with `./bin/bp3 harness desk list [--quest <q>] [--all] [--format json|table|list]`.
   - Map promotion: `BP3_DECIDER=human ./bin/bp3 release --map <slug>`
     atomically CAS-merges `map/<slug>` onto `master` once the full map is
     complete, rolls up max semver bump across promoted `landed_in_map`
     quests (soft-clamping declared `major -> minor` with
     `W_PRE_PROD_MAJOR_CLAMPED` under `alpha`/`beta` map/repo lifecycle
     unless `--bump major` is passed), stamps promoted `quest.json`s and
     `map.json` to `landed` once, appends ledger `promote` edges, rolls up
     and auto-closes promoted quests' `closes_tickets` post-CAS, tags, and
     deletes `map/<slug>` desk & branch.
   - Small bugfix release (no quest): `BP3_DECIDER=human ./bin/bp3
     release --commit <sha>` (defaults to `--bump patch`).
   - **Release-version provenance (#129):** `bp3 release` only syncs
     `src/quest/gitx.ml` (self mode) or an existing tracked root `VERSION`
     file — it never rewrites arbitrary downstream language version literals.
     Never trust agreeing `<bin> health` and `<bin> schema` probes alone;
     verify three points independently: (1) intended git tag / source,
     (2) built release artifact version, and (3) installed `$PATH` binary
     version (`command -v <bin>`). See `RELEASING.md`.
   - In self mode, tagged releases refresh `$PREFIX` (`share/bp3/RELEASE`)
     and user-global `CORE_SKILLS` + hooks in `~/` (`~/.claude`,
     `~/.gemini/config`, `~/.pi/agent`, `~/.codex`, `~/.muse`). Host repos
     activate via `backpack.json` (`bp3 init-repo --lifecycle alpha|beta|prod`,
     inspect with `bp3 config` — which surfaces Repo Book `context.json`
     (`chapters.terms`, `chapters.rules`, `chapters.grading`, `chapters.claims`),
     linted by `scripts/check-constraints`
     and `scripts/check-concepts` / `make lint`)
     and remove legacy local skill copies with `bp3 skills prune-local`
     (`SessionStart` emits read-only `W_LOCAL_SKILLS_LEGACY` instead of
     auto-committing). `bp3 warden` flags `missing_repo_config` when
     `backpack.json` is absent, surfaces `human-gate` approvals in
     `planned_gates`, and exposes `bp3 warden human-log (<quest> |
     --session <id|latest>) [--phase red-ink]` (covering AGY `USER_INPUT`
     + `ask_question` / `AskUserQuestion` `TOOL_RESULT` on draft desks)
     and `bp3 warden query <session-id|latest> --around <step>` for
     full-session human involvement auditing, plus Layer 1/2 red-ink rules
     (`red_ink_slice_thrash`, `red_ink_baseline_rewrite`,
     `red_ink_lgtm_unverified`, `red_ink_tick_drift`). See `RELEASING.md`.
10. Cross-repo SQLite control plane (`~/.local/share/bp3/bp3.sqlite`, `BP3_DB` override):
    - `./bin/bp3 db info [--format json|table]` — DB path, WAL status, and counts.
    - `./bin/bp3 db check [--format json|table]` — `PRAGMA integrity_check`, `foreign_key_check`, cloud-sync warning, and read-only `sandbox_hint`.
    - `./bin/bp3 db backup [--to <dir>] [--keep N]` — `VACUUM INTO` local APFS temp -> `integrity_check` -> atomic snapshot copy + daily pruning.
    - `./bin/bp3 db config [get <k> | set <k> <v> | unset <k>] [--format json|table]` — whitelisted `kv_config` (`backup_dir`, `backup_keep`, `setup_slow_s`, `depth_cap`).
    - `./bin/bp3 repo add [<path>] [--name <slug>] | list | remove <name>` —
      local repo registry (`bp3 init` / `bp3 skills install` / `bp3 init-repo` auto-register).
    - `./bin/bp3 ticket add|list|read|claim|unclaim|done|dismiss|auto-land` — cross-repo
      ticket queue (`./bin/bp3 ticket list --to bp3` checks incoming tickets from
      host repos; host repos file via `bp3 ticket add --to bp3 ...`; `--auto-land`
      and `auto-land <id> --on|--off` require `BP3_DECIDER=human` or `human-lgtm-from-llm-session`).
11. Multi-quest maps (`docs/maps/<slug>/map.json` read-only blueprint with optional typed `chapters: { shape?, contract?, design?, decisions?, red_chair? }` + SQLite `maps`/`map_events` FSM):
    - `./bin/bp3 map list|ls [--format json|table]` — list all repo maps.
    - `./bin/bp3 map r|read|diagram|check|wave [<slug>] [--branch <ref>] [--format ...]` —
      auto-selects the sole SQLite `"active"` map, validates cycles/deps/same-wave
      `owns` overlaps (`overlap_files`) plus typed `map.json#chapters`, and computes the Wave 1 launch plan.
    - `./bin/bp3 map start|unlock|merged|wave-pass|cancel <slug> [...]` —
      SQLite map FSM edges (`start` is idempotent on active maps; `unlock`
      requires `BP3_DECIDER=human`; `landed`/`canceled` are strictly terminal).
    - `./bin/bp3 harness desk prepare --map <slug> [--base <ref>]`,
      `--quest <q> --base map/<slug>`, and `release --map <slug> [--force]` —
      stage multi-wave work on `map/<slug>` without touching `master`
      (`desk prepare --map` auto-starts the map in SQLite; `--base map/<slug>`
      auto-records `quest_started`).
12. Quest scratchpad (SQLite `scratchpad_entries` table in `bp3.sqlite`, schema v4):
    - `./bin/bp3 q <quest> scratchpad add|resolve|read` (see `--help`) persists
      live invariants, gotchas, and handoffs across worktrees without dirtying
      git or creating lockfiles; reload right after compaction or worker
      handoff with `./bin/bp3 q <quest> scratchpad read --active --format md`.
    - Isolation rail: scratchpad entries are never committed and never enter
      cold-grader briefs (`bp3 q <quest> n <node> brief`); unresolved `gotcha`
      entries surface read-only in `bp3 warden <quest>` (`scratchpad_gotchas`).
13. Deterministic `/red-ink` slice FSM (`bp3 red-ink`, single append-only SQLite v4 table `red_ink_events`):
    - `./bin/bp3 red-ink start (--quest <q> | --map <m> [--map-only])` — snapshots `.red-ink.json` working copies (recursive wave-ordered `plan:<q>` slices for framed `proposed` quests on `--map`) and starts at `shape`.
    - `./bin/bp3 red-ink tick <target> [--pivot "<note>"]` — records a turn and evaluates the 5/8-turn + 2-pivot + 2-back circuit breaker (`WARN_SLOW_SLICE` / `PAUSE_AND_REFLECT`).
    - `./bin/bp3 red-ink advance <target> --owner-quote "<quote>"` — refuses blank quotes or active breaker (`E_ILLEGAL_EDGE`) and advances to the next slice (alias `--owner-lgtm`).
    - `./bin/bp3 red-ink back <target> --to <slice> --reason "<why>"`, `resume <target> --diagnosis "<why>" --owner-quote "<quote>"`, `status [<target>] [--format json|table]`, and `finish <target> [--cancel]` (pre-checks & adopts working copies by default; `--cancel` discards).
14. Planning middleware passes (`bp3 pass`, configured under `backpack.json#planning.passes.{entry,exit}`):
    - `./bin/bp3 pass list [--format json|table]` — inspect resolved Entry/Exit planning passes (defaults: `entry = [codebase-spirit, external-sota, simplifier]`, `exit = [red-chair, simplifier]`; custom repo lenses use safe repo-relative `prompt_file`).
    - `./bin/bp3 pass render <quest|map|red-ink> --stage <entry|exit> [--quest <q> | --map <m>] [--intent <text>] [--force]` — writes atomic sibling cold briefs under `/tmp/bp3-desks/.../briefs/passes/` and returns digest-verified 3-line `prompt_stub`s (`red-ink` Entry auto-skips populated `preflight_research` / `simplifier.*` unless `--force`).
15. Composable repo domains (`llm-tool`, `web-automation`, `rich-web-ui` via `backpack.json#domain` or `domains[]`, optional `tool: {bin?, skill?}`, host `uses_tools`, and `bp3 tool`):
    - `./bin/bp3 init-repo --lifecycle alpha|beta|prod [--domain llm-tool] [--domain web-automation] [--domain rich-web-ui]` — creates `backpack.json` (single `domain` or multi-domain `domains[]`) and seeds a lint-valid default `context.json` composed from pure domain fragments (`llm-tool` Dewey 4-class HTTP JSON envelope; `web-automation` API-first, least-privilege profiles, out-of-band vault auth, dry-run plan/apply redaction, and 428/human-actor hard stops; `rich-web-ui` pure-OCaml embedded static assets, offline Svelte 5+TS Vite build outside `libs/`, `dockview-core`/`lightweight-charts` unmount teardown, server-authoritative monotonic `rev`, and CSRF/CSP/no-`innerHTML` rails; refuses `E_EXISTS` on conflicting domains; never clobbers an existing `context.json`).
    - `./bin/bp3 tool list [--format json|table]` — live catalog of registered repos declaring `llm-tool` (including multi-domain `["llm-tool", "web-automation"]`) from `bp3 repo list` (works outside git repos).
    - `./bin/bp3 tool teach [<tool>...] [--format md|json] [--offline]` — compiles a bounded (`<=4KB`, `<=24` verbs) LLM invocation card from live `<bin> schema` (or `context.json` fallback); resolves `backpack.json#uses_tools` when `<tool>` is omitted.
    - `./bin/bp3 tool install [<tool>...] [--harness=pi|claude|codex|muse|agy|all]` — installs non-clobbering global YAML-frontmattered `SKILL.md` files (disjoint from `bp3 skills install` pruning; refuses `E_PROTECTED_FILE` on unowned files).
    - `./bin/bp3 tool check [<tool>...] [--format json|table]` — runs 4 fixed checks (`binary`, `health`, `schema`, `context`) verifying Dewey 4-class HTTP JSON envelope + exit-code parity (exit `0` all pass, `1` fail, `2` usage/not-found).
16. Unified host registry & deployment plane (`bp3 registry`, composable `backpack.json` `tool.{aliases, build, skills_dir, pi_extension}`, symmetric root `provides[]`/`requires[]`, `deployment.targets[]`, and SQLite v5 `deployments` ledger):
    - `./bin/bp3 registry list [--type tool|service] [--format json|table]` — machine-local fleet inventory of registered tools (`type=tool`) and services (`type=service`); works outside git repos and never creates `BP3_DB`.
    - `./bin/bp3 registry find [<query>] [--provides <cap|prefix*>] [--type tool|service] [--format json|table]` — Data-Plane capability discovery over strict `<ns>:<name>[:<fmt>]` `provides[]` (exact > prefix > keyword, wired first) returning `wired`, `bin_resolved`, `teach_cmd`, and `remediation_cmd`.
    - `./bin/bp3 registry status [<name>...] [--type tool|service] [--probe] [--format json|table]` — checks 2A tool symlinks (`~/.local/bin`, `~/.pi/agent/extensions`) + per-repo `SKILL.md` markers, 2B service latest deployment vs git tag, and `requires[]` provider satisfaction; `--probe` adds bounded 5s live health checks (`<bin> health` / `target.verify_cmd`).
    - `./bin/bp3 registry up (<name>... | --all) [--type tool|service] [--target <t>] [--ref <v>] [--build] [--force] [--harness=...] [--no-check] [--dry-run] [--format json|table]` — 2A atomic tool linking + multi-skill `skills_dir` install + 4/4 check, or 2B lifecycle-gated (`E_HUMAN_REQUIRED` in `beta`/`prod`) and ledger-verified (`promote_from` -> `E_PROMOTE_UNMET`) zero-shell service rollout (`--dry-run` emits pure plan with zero subprocesses).
    - `./bin/bp3 registry rollback <name> --target <t> [--to <ref>] [--dry-run] [--format json|table]` — runs zero-shell `rollback_cmd` (+ optional `verify_cmd`) exporting `BP3_DEPLOY_REF` + optional `target.ref_env` when `--to` is set and records `rolled_back` in `deployments`.
    - `./bin/bp3 registry history [<name>] [--target <t>] [--last N] [--format json|table]` — read-only query over `bp3.sqlite#deployments` (never creates `BP3_DB`).
    - `bp3 release` (`<quest>`, `--commit`, `--map`) invokes `on_release` tool/service rollouts after desk cleanup unless `--no-deploy` (`--no-install` alias) or `BP3_RELEASE_NO_DEPLOY=1` is set, preserving cut git tags and emitting `local_tagged: true`, `deploy_status: "failed"`, and `retry_commands[]` on failure.
17. Cross-repo activity feed (`bp3 log`, read-only projection over `bp3.sqlite` schema v5 and registered repos' git history):
    - `./bin/bp3 log [--last <N>d|<N>h] [--from <iso|date>] [--to <iso|date>] [--repo <name>]... [--kind release|commit|quest|red_ink|map|deploy|ticket]... [--milestones] [--branches all|default] [--mine] [--author <id>]... [--limit N] [--format json|table]` — works inside or outside git repos, opens `BP3_DB` strictly read-only (never creates an absent DB; emits `W_DB_ABSENT`), defaults to `--last 7d`, `--branches all`, and auto-format (`table` on TTY stdout, `json` on pipe/redirect), and links quest-backed releases (`meta.quest`) and quest-attributed commits (`ledger_events.commit_sha`).
    - Filters & flags: supports `--flag val` and `--flag=val`; refuses duplicate single-value/boolean flags (`E_USAGE`, exit `2`); `--milestones` selects all 6 non-commit kinds; `--mine` fails closed (`W_IDENTITY_UNSET`, 0 commits) when a repo lacks `git config user.email`/`user.name`; `BP3_LOG_GIT_TIMEOUT_S` (`1.0..60.0`, default `5.0`) bounds per-repo read-only git calls (exit `0` ok with optional `warnings[]`, `1` DB error `E_DB_BUSY`/`E_DB_ERROR`, `2` usage/unknown `--repo`).
18. Standardized CLI output convention & script migration (#123):
    - Human-facing read/list/status doors (`q r`, `q icebox r`, `q check`, `config`, `db info|check|config [get]`, `repo list`, `ticket list|read`, `harness desk list`, `pass list`, `warden`, `warden human-log|query`, `map list|r|check|wave`, `tool list|check`, `registry list|find|status|history`, `log`) auto-select aligned UTF-8 tables (`Db.format_table`) when `Unix.isatty Unix.stdout` is true (never inferred from `stdin`) and existing single JSON when piped or redirected.
    - Explicit `--format json|table|list` (accepting both `--format <v>` and `--format=<v>`, fail-fast `E_USAGE` exit `2` on invalid, missing, or duplicate flags before side effects) overrides auto in either direction; `--format list` (one stable ID per line, empty stdout on empty results) is allowed strictly on collection-listing doors (`q r`, `q icebox r`, `harness desk list`, `pass list`, `repo list`, `ticket list`, `map list`/`ls`, `tool list`, `registry list|find`) and refused `E_USAGE` on scalar/single-record/mutating doors.
    - Machine-only and mutating write doors (`hooks`, `brief`, `pass render`, `db backup`, `db config set|unset`, `release`, `registry up|rollback`, `llm-tool` `health`/`schema`) stay unconditionally single-JSON by default even on interactive TTYs.
    - Script & agent migration: pass explicit `--format json` on read/list/status commands when running inside an agent PTY (for example `bp3 harness desk list --format json` or `bp3 q r --format json`). External cross-repo handoff (#129): mirror this TTY-table/piped-JSON/`NO_COLOR` convention and the three-point release-version provenance checklist into `bp3-yap-skills/skills/expert-cli/SKILL.md`.
19. Codemode-friendly CLI (`bp3 -C <dir>`) & Pi codemode bridge (`tools.bp3.*`):
    - `./bin/bp3 -C <dir> <cmd>` (or `-C=<dir>`, repeatable left-to-right like `git -C`) runs any subcommand in `<dir>` and overrides ambient `BP3_ROOT`, eliminating shell `cd` desk wrappers (`hooks.ml` and bash/zsh completions skip/forward `-C` automatically).
    - Inside Pi codemode scripts, prefer `tools.bp3.run({ args, cwd?, timeout_s? })` over `tools.bash` + `JSON.parse`: returns structured `{ ok, exit_code, data, stdout, stderr }` (`PI_SESSION_ID` injected, `BP3_ROOT` cleared on explicit `cwd`, shared FSM/hook/deferred-compact parity, and `Pi_tx` `data`-wrapper attribution).
    - Prefer `tools.bp3.read_json({ path, cwd? })` to read JSON books (`quest.json`, `map.json`, `context.json`, up to 2 MiB) directly into JS objects without chunk-read loops or hoarding snapshots in `store()`.
    - The Pi extension automatically prunes `codemode-store` on the active branch when serialized size exceeds `700K` chars (evicting oldest `>=8K` blobs down to `<=500K` while sparing small helpers).

## Rules

- Never hand-edit `bp3.sqlite` (`quests`, `nodes`, `ledger_events`, `metrics`). If a move was
  not taken through `bp3 q`, it did not happen.
- `quest.json` stays status-immutable (`proposed`) during execution; live
  `active` / `canceled` lifecycle lives in `bp3.sqlite` until `bp3 release`
  stamps `"status": "landed"` once. Status is never a folder; quest paths
  never move.
- A reviewer who refactors produces a new commit; it needs its
  own handoff and a fresh grade.
- Teach before building on a new quest or design: concept,
  before, change, after, bites, transfer cues — then the nod.
- Instructions only: this skill holds no state and writes no
  Board, ledger, or state itself; `bp3 q` does that.
