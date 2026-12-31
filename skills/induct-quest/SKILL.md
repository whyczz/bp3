---
name: induct-quest
description: "Run one bp3 quest unattended by default inside the current session — author each node here, grade each commit with one fresh grader in the background from the brief bp3 renders, cast verdicts at the cast boundary, re-read."
---

# Induct Quest

Use when routed from `/induct <quest> [budget]` or invoked directly (`/induct-quest <quest> [budget]`) to run one bp3 quest **unattended under no-human rails by default**. One quest. One output: the Check-in report (`node_fin`, parked nodes, `yolo_approvals`, eager follow-ups applied, owed decisions), with every step done in this session except the grade judgment.

Use `induct-quest-yolo` to run one quest this way with no human present (legacy alias — unattended no-human rails are now default here; use `induct-human-in-loop` for interactive confirmation pauses), `induct-map` to run remaining waves of a quest map, `warden` once the quest reaches `goal_fin` to run the diligence gate and post-quest audit, and `using-bp3` for one hand-cast edge.

Scope: active in git repos with `backpack.json` at root (or when explicitly invoked to bootstrap via `bp3 init-repo`); stay dormant in non-bp3 repos.

## Pre-flight & boundary compaction (Tickets #39, #60, #73)

- **Before starting (post-`/red-ink` or post-`/red-chair`):** when chaining `/induct` right after `/red-ink` or `/red-chair` in the same session, recommend running `/compact` or opening a fresh session first so long planning/review transcript history does not trigger `context_bloat`.
- **Between heavy nodes (`node_fin` boundary):** on multi-node quests or when context approaches `80%` of the harness window, checkpoint cleanly at `node_fin` with `/compact` before starting the next node.
- **Re-hydrate from SQLite, never memory:** when compacting, preserve the quest slug and desk path, then immediately re-read live state via `bp3 q r <quest>` (and `bp3 q <quest> scratchpad read --active --format md` when scratchpad entries exist).

## Procedure

1. Run `bp3 q r <quest>`. **Health check before initialization or recovery:**
   for a trusted Quest Book run `bp3 q check <quest> --probe --format json`
   before creating state, preparing or restoring a desk, or resuming work.
   Use the exact book to be executed: on recovery use the quest desk's
   copy or pass `--file <path>` for a snapshot from the quest branch if
   the desk is missing. Only genuinely bookless legacy quests skip this.
   This includes the static `bp3 q check <quest> [--file <path>]` checks
   and returns the resolved `file` and `digest`. Recheck if the book changes.
   Require exit 0 and `ok:true`. Otherwise stop, report the diagnostic and
   remediation, and retry the check after repair. Never auto-install, run
   remediation text, or block a node for a failed prerequisite.

   If the initial read returns `E_NOT_FOUND` and
   `docs/quests/<quest>/quest.json` exists, initialize the quest, create
   all declared node branches, and prepare the quest desk in **one shot**
   with
   `bp3 q c [<quest>] --file docs/quests/<quest>/quest.json --prepare-desk [--base <ref>]`
   (returns `{desk, ready[]}` — zero extra `q r` or `desk prepare` calls;
   otherwise `bp3 q r <quest>` must answer JSON, or stop). Prepare the quest desk
   (`bp3 harness desk prepare --quest <quest>`) if not already prepared by
   `--prepare-desk`, and author only inside it (desks live centrally under
   `/tmp/bp3-desks/` in self and host modes; override via `BP3_DESKS_DIR`,
   with automatic stale-worktree recovery after reboot).
   One session per quest: this session runs this quest and no other.
   For live invariants, gotchas, or
   worker handoffs that should survive compaction without dirtying git,
   write `bp3 q <quest> scratchpad add ...` (close via `scratchpad resolve`)
   and reload right after compaction with
   `bp3 q <quest> scratchpad read --active --format md`; it lives in
   `bp3.sqlite` (`scratchpad_entries`, never committed) and never enters
   cold-grader briefs (`bp3 q <quest> n <node> brief`; see
   `bp3 q <quest> scratchpad --help`).
2. On every read, in this order:
   - each `handed_off` node: reconcile its recorded preparation and dispatch
     before starting a grader. If there is no job for the current attempt
     (running, or finished with its verdict not yet cast): start one
     fresh batch in the background only for a known unlaunched attempt;
   - when nothing is being authored, take the first `todo` node in
     `ready` order and follow its `kind`:
     - `code` (default) — **main session holds full context and just codes**:
       read its acceptance gates from `quest.json` and front-load all
       owned source + test files in one parallel `read_file` batch;
       edit complete coherent slices before building (use
       `write_file(Overwrite=true)` when rewriting >40% of a file and
       a small python/sed script for mechanical multi-file renames);
       run the **fast inner loop** (`make check` plus touched `test/*.sh`)
       until green. Inspect any scoped proposal; the coordinator owns the
       diff, checks, clean commit and handoff. When `backpack.json#execution.fast_gate`
       is configured, intermediate `code` nodes (with a downstream `code`
       dependent in `quest.json`) hand off after `fast_gate` (`make check` plus
       touched `test/*.sh`), while tail `code` nodes (Code-subgraph sinks,
       including those followed only by `human-actor`/`direct`/`research` nodes)
       and single-tier repos run full `execution.gate` (`make check-full` plus
       `./scripts/red-first HEAD` on test fixes in bp3) before handoff.
       Stop on failure. Cast the 1-shot
       `bp3 q <quest> n <node> e handoff --commit <sha> --prepare-grades --reason "..."`
       (when running as a map worker under an active owner-authorized
       `/induct <map> --skip-verify --reason "<text>"`, pass
       `BP3_DECIDER=human-lgtm-from-llm-session` with
       `--skip-verify --skip-verify-map <map> --skip-verify-reason "<text>"`
       on `code` node handoff; never self-invoke or inherit across restarts;
       pass `--allow-protected` only when the node intentionally
       updates a protected governance path; otherwise `E_PROTECTED_FILE`
       refuses it), with the quest and node spelled out (or set as
       variables in the same command), so the scrape finds the author's
       window. The independent correctness gate is still required;
     - `direct`: run fast verification, commit clean, and cast `e handoff`
       (auto-lands directly without a cold grader; `E_PROTECTED_FILE`
       still applies);
     - `research`: write the sourced report under `docs/` and sharpen
       downstream `todo` entries in `quest.json` as needed
       (never touch non-`docs/` paths -> `E_DOC_ONLY_NODE`, nor quest
       metadata / own or non-`todo` entries -> `E_PROTECTED_FILE`),
       commit clean, and
       cast `e handoff` (auto-lands; convention: follow with a
       `human-gate` node);
     - `explore`: run bounded experiments under
       `docs/quests/<q>/explores/<node>/` toward `--target`, logging
       attempts with `e iterate --note "..."` (stops at
       `--max-iterations` with `E_EXPLORE_BOUND`), optionally sharpen
       downstream `todo` entries in `quest.json`,
       commit clean (`docs/` only ->
       `E_DOC_ONLY_NODE`), and close with
       `e handoff --commit <sha> --outcome hit|missed|inconclusive --reason "..."`
       (auto-lands; convention: follow with a `human-gate` node);
     - `human-gate`: as a map worker, park any decision requiring the owner
       in `todo` and return the exact request to the map controller for its
       batched handoff. Never use unattended approval for a required decision.
       For delegated decisions and standalone quests, by default (no-human
       rails), make the decision and cast
       `BP3_DECIDER=human-approved-llm-yolo bp3 q <quest> approve <node> --reason "..."`
       (short alias for `n <node> e approve`; never `BP3_DECIDER=human`, and never pass
       `human-approved-llm-yolo` to `human-actor`, `bp3 release`, `resume`, or `delete`),
       justifying options considered, rationale, and reversibility in the quest scratchpad
       (`bp3 q <quest> scratchpad add --kind decision ...`) and the Check-in report
       (surfaced in `bp3 q r <quest>` under `yolo_approvals`). Under `/induct-human-in-loop`,
       stop and present the decision to the owner using compact `bp3 q approve --show`
       and a paste-safe `BP3_DECIDER=human bp3 q approve` block (or explicit
       `bp3 q <quest> approve <node> --reason "..."` when >1 pending approvals exist);
       if the owner replies with explicit LGTM in-session asking you to record it, cast
       `BP3_DECIDER=human-lgtm-from-llm-session bp3 q approve --expect-seq "$SEQ" --commit "$SHA" --reason "..."`
       (never autonomous; persisted distinctly in ledger, `bp3 q r` `approvals[]`, and Warden `planned_gates[].decider`).
       Planned owner waits and decisions belong in `--kind human-gate` nodes (surfaced in Warden
       `planned_gates`, `0` `human_steer`); keep `e block` strictly for
       unplanned blockers;
     - `human-actor`: ALWAYS park in `todo` for the owner (never cast
       `human-approved-llm-yolo` — refuses `E_HUMAN_REQUIRED` — never cast
       `human-lgtm-from-llm-session` autonomously without explicit owner LGTM in-session,
       and never cast `e block`,
       so Warden counts it under `planned_gates` with `0` `human_steer`); keep independent
       ready nodes moving and present the irreducible physical, hardware, AV, secret, or
       money action in the Check-in report with compact `bp3 q approve --show` and a
       paste-safe fenced `bash` block (`--expect-seq` + `--commit` CAS check, or explicit
       `bp3 q <quest> approve <node> --reason "..."` when >1 approvals are pending). Once
       the owner confirms completion and gives explicit LGTM in-session asking the agent to
       approve, cast `BP3_DECIDER=human-lgtm-from-llm-session bp3 q approve --expect-seq "$SEQ" --commit "$SHA" --reason "..."`
       (never spoof `BP3_DECIDER=human`):

```bash
bp3 q approve --show
```

```bash
! BP3_DECIDER=human bp3 q approve \
  --expect-seq "$SEQ" \
  --commit "$SHA" \
  --reason "verified physical action"
```
   - at the **cast boundary** (right after that handoff, or when
     nothing is left to author), collect complete attempts in handoff
     order. Prepare, retry and cast only at these author boundaries;
     never split another node's metrics window. Submit ONE
     `e grade --evidence FILE [--release-desk <run_id>] --reason "..."`
     per decision. Read `quest_ready` and `quest_fin`; ship auto-lands directly on
     default `land: auto` plans (only cast `e land --reason "..."` if a
     `land: manual` plan stopped in `approved`);
   - `blocked`: park by default (so other ready nodes keep moving, reporting
     the owed decision in the Check-in report — include `blocked.kind`,
     `cycle`, `cycle_cap`, and `next_escalation_cycle` from status/inbox);
     under `/induct-human-in-loop`, stop and report the owed decision
     immediately. When a node is blocked by review cycle cap exhaustion
     (`kind: "cycle_cap"`), a human `BP3_DECIDER=human ... e resume` doubles
     only that node's effective `cycle_cap` geometrically (`10 -> 20 -> 40 -> 80`,
     preserving cumulative cycle numbers and independent sibling caps; unrelated
     manual blocks never double and never auto-unblock). When the owner unblocks
     a node after merging a signed scope or rule change, present a paste-safe
     `e resume --commit <sha>` block so the next grading brief splits
     `Signed scope delta` from `Author delta` and `handoff` enforces descendant
     ancestry:

```bash
! BP3_DECIDER=human bp3 q "$QUEST" n "$NODE" e resume \
  --commit "$SHA" \
  --reason "merged signed scope update"
```
   Wait for a grader only when nothing is left to author.
3. Use `grade_prep` / `quest_ready` / `quest_fin` returned by the 1-shot
   edges (or re-read `bp3 q r <quest>` after manual edges). A refusal is
   information: re-read, never retry unchanged (e.g. `E_MISSING_ANCESTOR`
   on `handoff` means rebase or merge the named landed dependency commits
   first). When integrating landed dependencies or parallel-node work hits
   a Git conflict in unattended mode, examine the merge base, both diffs,
   and node contracts, resolve to preserve both intents (additive or
   semantic — never silently take a side or drop work), verify cleanly,
   and hand off for fresh cold grading; escalate/park only on contradictory
   contracts, scope/owner decisions, uncertain history, or unresolved
   verification failures (under `/induct-human-in-loop`, pause for owner
   confirmation on integration conflicts).
4. Loop until no node is ready and no grader is running, or the optional
   stated budget (in grades or wall minutes) is spent; run
   `bp3 q <quest> metrics scrape` ONCE at quest completion
   (before `warden`). As a map worker, use the controller's Stage A rules
   instead of the standalone closing steps below: run diligence, demo, audit
   and feedback once, limit fixes to its scope, and return results and waits
   to the controller. Never seek a per-quest release or preview on a map.
   For a standalone quest, when all nodes reach `node_fin` (`goal_fin`),
   automatically run `/warden` prep (Ticket #33) AND **eagerly apply
   concrete, verified, `owns`-scoped follow-ups and proposals (Ticket #63)**:
   diligence gate, Landing IIUC + `bp3 release <quest> --dry-run`
   (surfacing `ready_to_release`, `worktree_blockers[]`, `auto_land`, and `preview_digest`), runnable
   `demo/demo.sh` (+ `demo.cast` when `asciinema` is installed),
   deterministic `bp3 warden <quest>` audit + `bp3 warden human-log <quest>`,
   `feedback.json`, and eager execution of concrete, verified follow-ups
   (small repo polish, deferred `[minor]` grader `FOLLOW-UPS`, and cross-repo
   items filed via `bp3 ticket add --to bp3`) rather than leaving them as
   prose-only lists — while keeping `bp3 release <quest>` strictly behind
   explicit owner approval (either up-front `auto_land: true` via `bp3 release <quest> --auto`
   when `--dry-run` reports `auto_land.eligible == true`, owner chat LGTM bound via
   `--ack-session`/`--ack-step`/`--preview-digest`, or manual
   `BP3_DECIDER=human bp3 release <quest>`) and owner-signed stack rules
   (`context.json#chapters.rules`) strictly owner-gated. In `lifecycle: alpha`
   (MOVE FAST, Ticket #136), separate code shipping from live-machine mutation:
   do NOT block shipping on temp-desk owner smoke tests or optional migrations;
   once automated gates pass and single-shot release authorization is given,
   `bp3 release <quest>` lands, tags, pushes, and installs in one shot with no
   secondary push prompts, owner dogfoods the installed command post-release,
   and any unrun live checks stay explicit (never marked complete by release);
   `beta`/`prod` and destructive data/config approvals stay unchanged.

`ready` already means every dependency has landed, so a node
authored while another is graded never depends on it. Casting
only at the cast boundary keeps every author window holding one
node's work: a window runs from the quest's latest edge to the
handoff, so a cast in the middle of authoring would cut it short.

## Grade: the author never judges

This session wrote the commit, so it never forms the verdict, and
it never words the grader's brief either.

- **Grade desk & brief-by-file (1-shot default)**: each grade runs in
  its own detached checkout at the bound commit, never in the author's
  desk. Passing `--prepare-grades [--attempt N]` on `e handoff` prepares
  `grade-<node>-c<cycle>-a<attempt>`, resolves `repo_config.execution.graders`
  (`backpack.json#execution.graders`) for the node's lane (`micro`, `standard`,
  `high-blast-radius`, or `mechanical_delta` on `c2+` after a verified
  all-mechanical rejection), writes each role's verbatim brief to a
  sibling file under `<repo_desks_dir>/briefs/...` (never inside the
  grade desk), and returns `grade_prep.roles[]` with `{role, model,
  brief_path, brief_digest, prompt_stub}`. Pass each role's 3-line
  `prompt_stub` verbatim to `invoke_subagent` (NEVER paste 8 KB full
  briefs into coordinator context — the grader reads `brief_path` cold).
  Attempts count from `a1`; a grade dispatched again gets the next
  attempt via `bp3 q <quest> n <node> prepare-grades --attempt N`.
  Use the node read's `preparation.next_attempt` for deferred or replacement
  preparation. If `handoff_committed=true`, never repeat handoff. Re-read
  after races: reservation spends the number even if publication fails.
  Only the latest prepared binding is usable. A raw desk or standalone
  `brief --role <role> --desk <grade desk path>` is inspection only; keep
  its `brief` text verbatim, adding nothing and leaving nothing
  out. Never substitute it for a prepared stub.
- **The brief is bp3's (role-scoped)**: `correctness` | `craft` | `red-chair`
  investigate independently against the approved basis, not candidate
  policy. Use the pinned bp3 executable for advisory code lookup, not
  the checkout wrapper. Lookup failure waives nothing. Craft traces a
  caller under `context.json#chapters.craft`; red-chair traces a
  counterexample (`red-chair.*`). Both are static, with exact committed
  excerpts. Only correctness runs commands for proof. Follow the
  approved `context.json#chapters.grading` rules.
- **Parallel specialist fan-out (subagent available)** (Claude Code's
  Agent tool, Antigravity's `invoke_subagent`, Pi's `bp3_subagent` with
  `action: "start"`/`"wait"`, `brief_path`, `brief_digest`, `tier`, `thinking`,
  `tools: "read,bash"`): spawn ALL roles returned
  in `grade_prep.roles[]` (configured in `repo_config.execution.graders.<lane>`)
  in ONE single parallel tool-call batch in the background,
  sharing the same detached read-only grade desk (safe because only
  `correctness` runs builds/tests). When multiple nodes are ready in
  parallel, serialize concurrent full-suite `correctness` gate runs
  (`./scripts/receipt` / `make check-full`) across desks so host CPU load
  does not spike and flake PTY or shell suites (keep each node's static
  `craft` / `red-chair` specialists parallel with its own `correctness`
  grader). Each grader reads its `brief_path`,
  returns its verdict as data, and makes no `bp3 q` calls (pure grade);
  one fresh grader per `(attempt, role)`, never reused across commits.
  Default `backpack.json#execution.graders` model tiers when omitted:
  - `micro` / docs / skill nodes -> `correctness`: `Model: "flash"`
  - `standard` nodes -> `Model: "flash"` (`correctness`: `"flash"`, `craft`: `"flash"`)
  - `high-blast-radius` nodes -> `correctness`: `"flash"`, `craft`: `"pro"`, `red-chair`: `"pro"`
  - `c2+` mechanical delta re-grades after verified mechanical blockers
    -> `correctness`: `Model: "flash"`. Delta never drops mandatory checks.
- **Direct collection**: use the registered `grade_prep.binding.directory`
  outside the desk. Before reading answers, write `dispatch.json` once:
  `{binding: binding.id, launches: [{role, model, brief_digest, child_id}]}`.
  Copy role, instructed model and digest from preparation. For example,
  let C be the actual correctness session ID returned by Pi start, not
  the batch job ID or a value printed by a child. Record C even on
  interruption; use `not-launched` only for proven pre-spawn failure.
  Keep all dispatch records through cycle closure. On wait, match the
  direct return for C to its launch and save the exact JSON bytes as
  `correctness.json` (likewise `<role>.json` for every specialist).
  Each answer's binding is the exact desk path, not the packet ID.
  Never infer results from transcripts, stderr, examples or author runs.
- **Capture**: correctness checks clean detached HEAD, then runs the
  approved node gate once: on intermediate `code` nodes when
  `backpack.json#execution.fast_gate` is configured, run `fast_gate`
  directly (e.g. `make check`, no `./scripts/receipt` or `red-first`);
  on tail `code` nodes and single-tier repos, run full `execution.gate`
  once (in bp3 unset `BP3_RECEIPT_GATE`, run
  `./scripts/receipt` once, no second make or red-first). On a busy bp3
  host, bound suite concurrency in the executing environment where
  supported (e.g. `BP3_SUITE_JOBS=2 ./scripts/receipt`). An export in
  the handoff shell does not configure a separate grader. Never edit
  the stub or change the gate. Capture full HEAD separately from the
  four receipt lines. Then cover every remaining
  acceptance check, pinned workload and an independent probe. Retain C's
  actual external captures as `captures.json`:
  `{binding: binding.id, child_id: C, head: fullSHA, receipt_override: null, runs: [{command, exit, output, checks, probe}]}`.
  Gate first, raw output untrimmed, checks list the exact covered commands
  (including the gate if required); mark the distinct probe true. Run
  proof's receipt is SHA-256 of output. For pinned workloads also retain
  `workload.json` and `measurements.json` with paired samples, environment,
  offered load and recovery timing against the approved baseline.
  Record probe cost (elapsed seconds) and lookup bytes per attempt in the
  check-in, outside the strict packet. Without verifiable direct captures
  and child IDs the harness cannot cast.
- **Retention**: hash exact bytes as collected; seal `retained.json` once
  as `{binding: binding.id, files: {filename: SHA256, ...}}` for dispatch,
  answers, captures and any workload pair. Never rehash from a later index.
  Store `evidence.json` beside it: `{version: 1, binding: binding.id, commit: fullSHA, results: ["correctness.json", ...], captures: "captures.json"}`
  plus `workload: "workload.json"` only when required. Use regular files
  with those names, no links. This checks consistency, not the honesty
  of the trusted coordinator or another process with its permissions.
- **Missing proof**: `missing_verdict: true`, even an exit-zero
  `empty_verdict`, is not a failure verdict. Preserve dispatch, retry
  once with a fresh registered attempt and **all** roles, fresh IDs and
  captures; never splice attempts. If history is lost or uncertain, park
  for block and human resume. Never invent a child or grade.
- **Single aggregated cast**: bp3 derives verdict, rule union and fix
  class. Only unanimous ship with all mandatory checks passed ships.
  Complete verified failure forces needs_fix even on unanimous ship;
  missing or inconsistent evidence refuses either decision. Mechanical
  requires all blockers mechanical and all mandatory checks passed.
  Omit `--rule-ids`, `--verdict` and `--mechanical`: assertions only.
- **Severity gate (read-only grader)**: the grader never edits
  code and reports `needs_fix` ONLY for `[critical]` or `[major]`
  findings (broken gate, proven bug, unjustified test deletion or
  weakening, vacuous test, or `context.json#chapters.rules` violation).
  `[minor]` findings alone ship; record follow-ups in the check-in.
- **pi grader**: only with direct launch and capture support, pass the
  exact prepared stub as the cold brief from the grade desk:
  `pi -p --tools read,bash --session-id <fresh id> "<cold brief>"`.
  The stub points to the rendered brief, whose first line names the node id
  and the commit's first 7 characters; that is how the scrape
  joins it. `--tools read,bash` keeps pi's edit and write tools
  off, and the brief still says no edits, no commits and no
  `bp3 q` calls. One
  session per grade: a fresh `--session-id` each time, never
  reused. A printed verdict alone cannot authorize a cast.
- **Verify, then cast**: before casting a verdict, check its grade
  desk. `git rev-parse HEAD` must print the bound commit, and
  `git status --short` must print nothing. Then cast the verdict
  through the trusted executable:
  `bp3 q <quest> n <node> e grade --evidence FILE --release-desk <run_id> --reason "..."`.
  FILE is the registered evidence.json path. Even without cleanup the
  desk is validated. Cleanup must match and runs only after consumption;
  on cleanup warning re-read and reconcile, never recast. On `E_WORKTREE`
  the verdict is void: cast nothing, keep the desk for the owner,
  and start the next attempt in a fresh desk.
- **Measure once at quest end.** After the final node lands (before
  running `warden`), run
  `bp3 q <quest> metrics scrape`. It finds the grader by the brief's
  first line (partitioning parallel specialist transcripts by their
  `[<role>]` marker, legacy untagged -> `correctness`, summing
  token/tool/turn/error spend across roles, taking max `wall_s` and
  max `context_end`, and marking `ambiguous` only when >= 2 transcripts
  claim the same role), and each author window by its handoff cast. It writes
  wall, active and tool seconds for authors, and wall and tool
  seconds for graders, and counts `brief_verbatim` or
  `brief_edited`. Per-cycle rosters resolve historically (so `c2+`
  `mechanical_delta` cycles expect `correctness` only), partial
  specialist coverage surfaces in `metrics r` (`coverage`,
  `partial_grades`) and `bp3 warden` (`coverage_gap`), failed joins
  expose exact invariants in `role_joins[].reason`, and
  `PI_SESSION_ID`-bound `codemode` handoffs join strictly by
  `session_id`. The scrape writes `bp3.sqlite` `metrics` samples and
  moves no edge; it is evidence, never a gate: a `mismatched` grade
  is reported, and so is an edited brief; neither changes the
  verdict or blocks the land.
- **No subagent tool**: park at `handed_off`; report the commit, gate
  output and diff stat. No substitute verdict.
- `needs_fix` below the cycle cap is weather: fix here, commit,
  hand off again, fresh grader. At the cycle cap the node escalates
  to `blocked`; never take a scope change autonomously, and note
  that human attestation comes only from actual human words.
- **Constraints are the owner's.** The grader brief names
  `context.json` (`chapters.rules` is the owner-signed stack). A commit that adds a language, library
  or surface outside it, or that changes the stack without a
  new dated **owner-words row** in its Sign-off log (`signoffs[]`),
  is `needs_fix`, **owner class**: never cast that finding as a routine fix. On `E_HUMAN_REQUIRED` (owner class or untrusted policy),
  no grade was consumed. Separately block and park with a
  `/teach` pitch. Only human resume can rebind to an independently
  reviewed ancestor; retry cannot change policy.

## Default no-human rails

Unattended no-human rails are on by default (layer `/induct-human-in-loop` to pause for owner confirmation instead):

- **Never attest as human**: `BP3_DECIDER=human` is never set (keep `BP3_DECIDER` unset everywhere except `human-approved-llm-yolo` on `human-gate` `approve`, or `human-lgtm-from-llm-session` on `human-gate`/`human-actor` `approve` strictly after explicit owner LGTM in-session). Never take `resume` or `delete`, never promote, never push unprompted. Promote only via up-front `bp3 release <quest> --auto` (when trusted `master:quest.json` has `auto_land: true` and `--dry-run` reports `auto_land.eligible: true`, recording `approver: "policy:auto_land"`), verified chat-LGTM ack (`--ack-session`, `--ack-step`, `--preview-digest`, never `latest`), or the owner's own manual `BP3_DECIDER=human bp3 release`, which in `alpha` executes land, tag, push, and install in one shot without repeated approval prompts.
- **Paste-safe human commands (Ticket #131)**: format every human-facing `approve`, `resume`, or manual `release` command as a short fenced `bash` block with trailing `\` (zero trailing spaces) on every non-final line, `!` strictly on line 1 for Pi (never repeated on continuation lines), and intact quoted arguments so narrow terminals paste and run it as one single command.
- **Park, never page**: park `human-actor` (in `todo`, never `e block`), `blocked` nodes, constraints-class `needs_fix` (with `/teach` pitch), scope/acceptance-gate edits, or missing subagent tool (use pi only when named, else park at `handed_off`; never self-grade). Independent ready nodes keep moving; parking starves only dependents.
- **Budget**: optional stated budget in grades or wall minutes; when spent, start no new author step or grade, cast finished verdicts at the next cast boundary, and stop.

## Check-in report

Read from `bp3 q r <quest>`, `bp3 q <quest> metrics r`, the last `bp3 q <quest> metrics scrape` output, and `bp3 harness desk list` (never from memory):

- nodes at `node_fin` (with rounds), parked nodes (including `human-actor` in `todo`), and `yolo_approvals` (options, rationale, reversibility);
- eager follow-ups applied (with verified SHAs) and cross-repo tickets filed (`bp3 ticket add --to bp3`), plus any remaining owner-only proposals;
- metrics readout (`author.wall_s`, `author.active_s`, grade wall, `grade.tool_s`, `brief_verbatim` / `brief_edited`) and desks still open;
- `/warden` prep readout (diligence gate, Landing IIUC + `bp3 release --dry-run` `ready_to_release`/`worktree_blockers[]`/`auto_land`/`preview_digest`, demo output, `bp3 warden` findings, `feedback.json`) and whether the quest is ready for up-front `bp3 release <quest> --auto`, chat-LGTM acked `bp3 release`, or manual owner `BP3_DECIDER=human bp3 release <quest>`.

```bash
! BP3_DECIDER=human bp3 release "$QUEST"
```

## Rules

- One quest per session; one node being authored at a time;
  grades may run in the background, each in its own grade desk.
- A verdict binds to the exact commit graded; a commit changed
  after the grader saw it gets a new grade.
- Clean commits only; a dirty tree is never state.
- Never attest (`BP3_DECIDER` stays unset), never `resume` or
  `delete`, never promote: `goal_fin` stays the owner gate.
- State moves only through `bp3 q`; never edit `bp3.sqlite` by
  hand.
