---
name: induct-quest
description: "Run one bp3 quest inside the current session — author each node here, grade each commit with one fresh grader in the background from the brief bp3 renders, cast verdicts at the cast boundary, re-read."
---

# Induct Quest

Use when routed from `/induct <quest>` or invoked directly (`/induct-quest <quest>`) to run one bp3 quest. One quest. One output: the `induct` report (`node_fin`, blocked, owed decisions), with every step done in this session except the grade judgment.

Use `induct-quest-yolo` to run one quest this way with no human present, `induct-map` to run one wave of a quest map, `warden` once the quest reaches `goal_fin` to run the diligence gate and post-quest audit, and `using-bp3` for one hand-cast edge.

Scope: active in git repos with `backpack.json` at root (or when explicitly invoked to bootstrap via `bp3 init-repo`); stay dormant in non-bp3 repos.

## Procedure

1. Run `bp3 q r <quest>`. If it returns `E_NOT_FOUND` and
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
   One session per quest: this session runs this quest and no other (if
   chaining right after a long `/red-ink`, `/compact` or open a fresh session
   first to avoid `context_bloat`). Run
   `bp3 q check <quest>` up front when the quest uses `quest.json` chapters
   to verify zero blocking chapter gaps. For live invariants, gotchas, or
   worker handoffs that should survive compaction without dirtying git,
   write `bp3 q <quest> scratchpad add ...` (close via `scratchpad resolve`)
   and reload right after compaction with
   `bp3 q <quest> scratchpad read --active --format md`; it lives in
   `bp3.sqlite` (`scratchpad_entries`, never committed) and never enters
   cold-grader briefs (`bp3 q <quest> n <node> brief`; see
   `bp3 q <quest> scratchpad --help`).
2. On every read, in this order:
   - each `handed_off` node with no grader for its current attempt
     (running, or finished with its verdict not yet cast): start one
     in the background (Grade, below);
   - when nothing is being authored, take the first `todo` node in
     `ready` order and follow its `kind`:
     - `code` (default) — **main session holds full context and just codes**:
       read its acceptance gates from `quest.json` and front-load all
       owned source + test files in one parallel `read_file` batch;
       edit complete coherent slices before building (use
       `write_file(Overwrite=true)` when rewriting >40% of a file and
       a small python/sed script for mechanical multi-file renames);
       run the **fast inner loop** (`make check` plus touched `test/*.sh`)
       until green, commit clean, and cast the 1-shot
       `bp3 q <quest> n <node> e handoff --commit <sha> --prepare-grades --reason "..."`
       (pass `--allow-protected` only when the node intentionally
       updates a protected governance path; otherwise `E_PROTECTED_FILE`
       refuses it), with the quest and node spelled out (or set as
       variables in the same command), so the scrape finds the author's
       window. Do **not** run the heavy full-repo suite in the author
       loop — the parallel cold `correctness` verifier owns 100% of
       heavy verification (`./scripts/receipt` / `make check-full`,
       `./scripts/red-first`, and `prove_by`) on the bound commit;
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
     - `human-gate`: stop and present the decision to the owner so they
       can run `BP3_DECIDER=human bp3 q <quest> approve <node> --reason "..."`
       (short alias for `n <node> e approve`; under `induct-quest-yolo`, see
       `skills/induct-quest-yolo/SKILL.md` for
       `BP3_DECIDER=human-approved-llm-yolo`). Planned owner waits and
       decisions belong in `--kind human-gate` nodes (surfaced in Warden
       `planned_gates`, `0` `human_steer`); keep `e block` strictly for
       unplanned blockers;
     - `human-actor`: stop and present the irreducible physical, hardware,
       AV, secret, or money action so the owner can run
       `BP3_DECIDER=human bp3 q <quest> approve <node> --reason "..."`
       (short alias for `n <node> e approve`; strictly refuses
       `human-approved-llm-yolo` with `E_HUMAN_REQUIRED`;
       leave the node in `todo`, never cast `e block`, so Warden counts it
       under `planned_gates` with `0` `human_steer`);
   - at the **cast boundary** (right after that handoff, or when
     nothing is left to author), wait for all parallel specialist roles
     spawned for a finished attempt, aggregate their verdicts into ONE
     1-shot
     `e grade --verdict ship|needs_fix [--mechanical] [--rule-ids <union>] --release-desk <run_id> --reason "..."`
     edge in handoff order (`--release-desk` verifies `HEAD == bound_commit`
     and clean desk BEFORE casting, refuses `E_WORKTREE` without casting
     if dirty/mismatched, casts, releases the desk, and returns
     `quest_ready` and `quest_fin`; `needs_fix` iff ANY role returns
     `[critical]` or `[major]`; `ship` iff ALL roles return `ship`; pass
     the union of cited `context.json#chapters.grading`,
     `context.json#chapters.craft`, and `red-chair.*` rule IDs in
     `--rule-ids`) — `grade --verdict ship` auto-lands directly on
     default `land: auto` plans (only cast `e land --reason "..."` if a
     `land: manual` plan stopped in `approved`);
   - `blocked`: stop and report the owed decision.
   Wait for a grader only when nothing is left to author.
3. Use `grade_prep` / `quest_ready` / `quest_fin` returned by the 1-shot
   edges (or re-read `bp3 q r <quest>` after manual edges). A refusal is
   information: re-read, never retry unchanged (e.g. `E_MISSING_ANCESTOR`
   on `handoff` means rebase or merge the named landed dependency commits
   first).
4. Loop until no node is ready and no grader is running, or one
   blocks; run `bp3 q <quest> metrics scrape` ONCE at quest completion
   (before `warden`). When all nodes reach `node_fin` (`goal_fin`),
   automatically run the **read-only/prep half of `/warden`** (Ticket #33)
   before handing off to the owner: diligence gate, Landing IIUC +
   `bp3 release <quest> --dry-run`, runnable `demo/demo.sh` (+ `demo.cast`
   when `asciinema` is installed), deterministic `bp3 warden <quest>` audit
   + `bp3 warden human-log <quest>`, `feedback.json`, and ranked proposals
   for owner disposal — keeping `BP3_DECIDER=human bp3 release <quest>`
   strictly behind explicit owner approval.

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
  `high-blast-radius`, or `mechanical_delta` on `c2+` after a
  `--mechanical` `needs_fix`), writes each role's verbatim brief to a
  sibling file under `<repo_desks_dir>/briefs/...` (never inside the
  grade desk), and returns `grade_prep.roles[]` with `{role, model,
  brief_path, brief_digest, prompt_stub}`. Pass each role's 3-line
  `prompt_stub` verbatim to `invoke_subagent` (NEVER paste 8 KB full
  briefs into coordinator context — the grader reads `brief_path` cold).
  Attempts count from `a1`; a grade dispatched again gets the next
  attempt, so it never inherits a leftover desk. Manual fallback when
  preparing a retry desk separately:
  `bp3 harness desk prepare <quest> <node> --run grade-<node>-c<cycle>-a<attempt> --commit <sha>`.
  Then render each role brief with
  `bp3 q <quest> n <node> brief --role <role> --desk <grade desk path> --out <path>`
  (or inline `bp3 q <quest> n <node> brief --desk <grade desk path>` and pass
  its `brief` text verbatim, adding nothing and leaving nothing
  out — extract with `jq -j .brief`, not `jq -r`, so trailing newlines
  stay intact).
- **The brief is bp3's (role-scoped)**: `bp3 q` renders each configured
  role (`correctness` | `craft` | `red-chair`) strictly from the bound
  commit. The scrape checks either the exact 3-line digest-verified
  `prompt_stub` or the full inline brief verbatim, counting any added
  prose or altered digest as `brief_edited`. Only `correctness` executes
  `./scripts/receipt`, `./scripts/red-first`, builds, and acceptance
  probes (with `context.json#chapters.grading` naming the repo gate
  `make check-full`); `craft` runs pure read-only static review strictly
  against `context.json#chapters.craft` rule IDs; `red-chair` runs pure
  read-only static adversarial review (`red-chair.*` rule IDs); no
  author rationale enters any brief.
- **Parallel specialist fan-out (subagent available)** (Claude Code's
  Agent tool, Antigravity's `invoke_subagent`, Pi's `bp3_subagent` with
  `action: "start"`/`"wait"`, `brief_path`, `brief_digest`, `tier`, `thinking`,
  `tools: "read,bash"`): spawn ALL roles returned
  in `grade_prep.roles[]` (configured in `repo_config.execution.graders.<lane>`)
  in ONE single parallel tool-call batch in the background,
  sharing the same detached read-only grade desk (safe because only
  `correctness` runs builds/tests). Each grader reads its `brief_path`,
  returns its verdict as data, and makes no `bp3 q` calls (pure grade);
  one fresh grader per `(attempt, role)`, never reused across commits.
  Default `backpack.json#execution.graders` model tiers when omitted:
  - `micro` / docs / skill nodes -> `correctness`: `Model: "flash"`
  - `standard` nodes -> `Model: "flash"` (`correctness`: `"flash"`, `craft`: `"flash"`)
  - `high-blast-radius` nodes -> `correctness`: `"flash"`, `craft`: `"pro"`, `red-chair`: `"pro"`
  - `c2+` mechanical delta re-grades (`mechanical_delta`, following a `--mechanical`
    `needs_fix`) -> `correctness`: `Model: "flash"`
- **Single aggregated cast**: at the cast boundary, wait for EVERY
  specialist role spawned for the attempt and collapse all role verdicts
  into ONE 1-shot
  `bp3 q <quest> n <node> e grade --verdict ship|needs_fix [--mechanical] [--rule-ids <union>] --release-desk <run_id> --reason "..."`
  edge (`needs_fix` iff ANY role returned `[critical]` or `[major]`;
  `ship` iff ALL roles returned `ship`; set `--mechanical` only when
  every `needs_fix` role reported `MECHANICAL: yes`; pass the union of
  cited `chapters.grading`, `chapters.craft`, and `red-chair.*` rule
  IDs in `--rule-ids`).
- **Severity gate (read-only grader)**: the grader never edits
  code and casts `needs_fix` ONLY for `[critical]` or `[major]`
  findings (broken gate, proven bug, unjustified test deletion or
  weakening, vacuous test, or `context.json#chapters.rules` violation).
  `[minor]` findings ship with follow-ups logged under `FOLLOW-UPS`
  rather than bouncing the node.
- **pi grader** (when the owner names pi as the grader runtime):
  run one headless pi per grade from the grade desk,
  `pi -p --tools read,bash --session-id <fresh id> "<cold brief>"`.
  The cold brief is the rendered brief, whose first line names the node id
  and the commit's first 7 characters; that is how the scrape
  joins it. `--tools read,bash` keeps pi's edit and write tools
  off, and the brief still says no edits, no commits and no
  `bp3 q` calls. One
  session per grade: a fresh `--session-id` each time, never
  reused. The verdict is the printed text, cast as returned. The
  scrape reads the session from `~/.pi/agent/sessions/` and counts
  it as `self_checked`.
- **Verify, then cast**: before casting a verdict, check its grade
  desk. `git rev-parse HEAD` must print the bound commit, and
  `git status --short` must print nothing. Then cast the verdict
  verbatim, bound to that commit, and release the desk (`e grade
  --release-desk <run_id>` enforces this automatically before casting,
  refusing `E_WORKTREE` without casting if dirty or mismatched). Otherwise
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
  `brief_edited`. The scrape writes `bp3.sqlite` `metrics` samples and
  moves no edge; it is evidence, never a gate: a `mismatched` grade
  is reported, and so is an edited brief; neither changes the
  verdict or blocks the land.
- **No subagent tool**: stop at `handed_off` and show the owner
  the commit, the gate output, and the diff stat; the owner
  judges, this session casts.
- `needs_fix` below the cycle cap is weather: fix here, commit,
  hand off again, fresh grader. At the cycle cap the node escalates
  to `blocked`; never take a scope change autonomously, and note
  that human attestation comes only from actual human words.
- **Constraints are the owner's.** The grader brief names
  `context.json` (`chapters.rules` is the owner-signed stack). A commit that adds a language, library
  or surface outside it is `needs_fix`, **owner class**: never
  a mechanical fix. This session does not fix it; it stops and
  pitches the addition to the owner (`/teach`), and
  `induct-quest-yolo` parks it. A diff to `context.json#chapters.rules` without a
  new dated **owner-words row** in its Sign-off log (`signoffs[]`) is
  `needs_fix`.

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
