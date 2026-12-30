---
name: red-ink
description: "Walk an existing Quest Book or Map Book slice by slice through deterministic `bp3 red-ink` rails and the uniform Pass Sandwich (3-agent Entry Pass, per-slice Simplicity & Density interview to 100% confidence with explicit owner LGTM, 2-agent Cold Exit Pass, and Auto-Warden HCI audit). Use for Socratic design review of an existing quest or recursive map. Not for one-shot adversarial review (red-chair), authoring a new design (design), or interviewing a blank request (ask)."
---

# Red ink

```text
artifact (quest.json or map.json + framed proposed quests)
  |
  +-> ENTRY PASS (`bp3 pass render red-ink --stage entry --quest <q>|--map <m>`): [codebase-spirit] || [external-sota] || [simplifier]
  |       (auto-skips populated preflight_research / simplifier.* unless --force; fan out non-skipped prompt_stubs verbatim)
  v
  bp3 red-ink start (--quest <q> | --map <m> [--map-only])  --> .red-ink.json working copies (originals untouched)
  |
  walk: shape (10k-ft) -> output -> inputs -> [context.json#chapters.craft] -> data -> state -> functions -> layout -> names -> concepts -> plan [-> plan:<q1>..plan:<qk>] -> settled
  |     per slice: Observe -> [Orient (+ Simplicity/Density) -> Decide -> Act -> IIUC -> bp3 red-ink tick]*
  |     settled: Slice TL;DR (before -> after) -> [wait: owner LGTM] -> bp3 red-ink advance --owner-quote "<verbatim>"
  v
  EXIT PASS (`bp3 pass render red-ink --stage exit --quest <q>|--map <m>`): [red-chair] || [simplifier] (+ custom)
  |     settle critical/major findings (reopen slice or append concern node) -> bp3 red-ink finish <target>
  v
  POST PASS (Auto-Warden HCI Audit): bp3 warden <target> + bp3 warden human-log --phase red-ink
```

```python
def red_ink(target_flag, target, map_only=False):
    ep = run(f"bp3 pass render red-ink --stage entry {target_flag}")   # auto-skips populated preflight/simplifier
    parallel([invoke_subagent(p.model, p.prompt_stub) for p in ep.passes if not p.skipped])  # Pi: bp3_subagent(action="run", ...)
    run(f"bp3 red-ink start {target_flag}") # creates quest.red-ink.json (or map.red-ink.json + proposed quest copies)
    preflight = run("bp3 q check <quest>")  # or bp3 map check <m>; NEVER skips any chapter
    for slice in slices:                    # quest: shape..plan; map: shape..plan, plan:<q1>..plan:<qk>
        if slice == "data":
            load_craft_rules("context.json#chapters.craft")
        observe(slice, preflight, icebox_hits)
        while not (confident_100pct(slice) and owner.model_clear(slice)):
            orient_with_simplicity_density(slice)  # Rich Hickey Simple Made Easy + craft.simple-made-easy-density
            decisions = ask_owner(slice)           # 0 Qs if airtight; 1..N rounds via AskUserQuestion
            apply_edits(copy, decisions)
            res = run(f"bp3 red-ink tick {target}")
            if res.action == "PAUSE_AND_REFLECT":  # 8 turns | 2 pivots | 2 back oscillations
                pause_reframe_and_resume(target)   # bp3 red-ink resume --diagnosis ... --owner-quote ...
            playback_iiuc(slice)
        emit_slice_tldr_before_after(slice)
        quote = wait_for_owner_lgtm()              # CLI refuses empty --owner-quote (E_ILLEGAL_EDGE)
        run(f"bp3 red-ink advance {target} --owner-quote {quote!r}")
    ex = run(f"bp3 pass render red-ink --stage exit {target_flag}")
    exit_findings = parallel([invoke_subagent(p.model, p.prompt_stub) for p in ex.passes if not p.skipped])
    resolve_or_reopen(exit_findings)               # records in chapters.red_chair.findings[]
    run(f"bp3 red-ink finish {target}")            # validates + atomically adopts (--cancel discards)
    run_auto_warden_hci_audit(target)              # bp3 warden + human-log --phase red-ink
```

Scope: active in git repos with `backpack.json` at root (or when explicitly invoked to bootstrap via `bp3 init-repo --lifecycle alpha|beta|prod`); stay dormant in non-bp3 repos.

## When this fires

| Case | Fire |
|---|---|
| `/red-ink`, "walk me through this quest/map design" | this skill |
| one-shot adversarial pass, no loop | `red-chair` |
| written four-pass review the owner reads alone | `red-chair-design` |
| no design exists yet / request unclear | `design` / `ask` |

## Uniform middleware pass sandwich

`/red-ink` runs the same composable middleware pipeline as `/quest` and `/map` (grounded in `engineering-canon.hickey-simple-made-easy` and `craft.simple-made-easy-density`):

| Stage | Middleware passes | Contract & skip rule |
|---|---|---|
| **Entry Pass** | `bp3 pass render red-ink --stage entry (--quest <q> \| --map <m>)` (`backpack.json#planning.passes.entry`) | Deterministically auto-skips `codebase-spirit`/`external-sota` when `preflight_research` is populated and `simplifier` when `simplifier.*` is recorded (pass `--force` to override). Fan out non-skipped 3-line `prompt_stub`s verbatim in parallel; also search `docs/icebox/*.json` for related frozen sketches. |
| **Core Work** | Deterministic `bp3 red-ink` SQLite v4 FSM + 10-slice Socratic interview (+ `plan:<quest>` sub-slices in Map Mode) | Every slice runs `Observe -> Orient (+ 1-question Simplicity & Density check) -> Decide -> Act -> IIUC -> bp3 red-ink tick`, then pauses for verbatim owner LGTM before `bp3 red-ink advance --owner-quote`. |
| **Exit Pass** | `bp3 pass render red-ink --stage exit (--quest <q> \| --map <m>)` (`backpack.json#planning.passes.exit`) | Reads `.red-ink.json` working copies automatically; fan out returned 3-line `prompt_stub`s verbatim in parallel BEFORE `bp3 red-ink finish`. Record cuts in `chapters.red_chair.findings[]` (`simplifier.*` / `craft.simple-made-easy-density`, zero new chapters). |
| **Post Pass** | `[auto-warden-hci]` (`bp3 warden <target>` + `bp3 warden human-log --phase red-ink` / `--session latest`) | Surface concrete ranked HCI improvements back into `/quest`, `/map`, `/red-ink`, `context.json`, and `bp3` CLI (file `bp3 ticket add --to bp3` from host repos). |

## Deterministic `bp3 red-ink` CLI & Map Mode

Never hold slice cursors, turn counts, or LGTM gates in LLM willpower — drive `bp3 red-ink` (backed by one append-only SQLite v4 table `red_ink_events`):

| Command | Role |
|---|---|
| `bp3 red-ink start (--quest <q> \| --map <m> [--map-only])` | Snapshots `quest.json -> quest.red-ink.json` (or `map.json -> map.red-ink.json` + wave-ordered framed `proposed` quest copies; `landed`, `canceled`, and `icebox` entries stay read-only), emits read-only derived `downstream_dependents[]` on `--quest`, and opens the session at `shape`. |
| `bp3 red-ink tick <target> [--pivot <note>]` | Records a turn; warns at 5 turns (`WARN_SLOW_SLICE`) and trips `PAUSE_AND_REFLECT` at 8 turns / 2 pivots / 2 back oscillations (`pivots` never auto-trip on Slice 1 edits). |
| `bp3 red-ink advance <target> --owner-quote "<quote>"` | Refuses `E_ILLEGAL_EDGE` if quote is blank or breaker is active; records verbatim quote (verified later by Warden `red_ink_lgtm_unverified` against `USER_INPUT` + `ask_question` `TOOL_RESULT`) and advances to next slice (alias `--owner-lgtm`). |
| `bp3 red-ink back <target> --to <slice> --reason "<why>"` | Jumps back to any earlier slice in `slices[]` (increments back/oscillation counts). |
| `bp3 red-ink resume <target> --diagnosis "<why>" --owner-quote "<quote>"` | Clears `PAUSE_AND_REFLECT` only after owner diagnosis + direction. |
| `bp3 red-ink status [<target>] [--format json\|table\|handoff]` | Inspects current slice, counters, breaker, live `artifact_sha256` (+ map `graph_digest`), and LGTM history (auto-selects sole active session when `<target>` omitted); `--format handoff` emits a bounded compaction summary for `/compact` between slices. |
| `bp3 red-ink finish <target> [--cancel]` | Pre-validates every working copy with `bp3 q check <q> --file <copy>` / `bp3 map check --file <copy>` (strict flags, verifying resolved `file` + `digest` / `graph_digest`), refuses `E_INVALID_SPEC` on blocking findings, and atomically adopts copies over originals (`--cancel` discards copies). |

**Map Mode (`--map <m>`):** `start --map <m>` deterministically expands all framed `proposed` quests in wave order into `[shape..plan; plan:<q1>; plan:<q2>; ...; settled]` (`--map-only` omits `plan:<q*>`). Review map-level `chapters: { shape?, contract?, design?, decisions?, red_chair? }` first, validate uncommitted edits with `bp3 map check <m> --file docs/maps/<m>/map.red-ink.json` (confirming `graph_digest`), carry long interviews across `/compact` with `bp3 red-ink status <m> --format handoff`, then walk each `plan:<q>` sub-slice uniformly before one atomic `bp3 red-ink finish <m>` and `bp3 warden <m>` + `bp3 warden human-log <m> --phase red-ink`.

## The walk

Ground Round 1 `Observe` in:
1. `bp3 config` (`lifecycle`, `lifecycle_note`, `domains`, `uses_tools`, `repo_config.planning.passes`, `repo_config.execution.graders`, and Repo Book `context.json` — `chapters.terms`, `chapters.rules`, `chapters.grading`, `chapters.craft`, `chapters.claims`), resolving effective lifecycle (`quest > map > repo`, zero implicit defaults): **`alpha`** is **MOVE FAST** — prefer the simplest breaking change with zero compat shims, migration helpers, or rollback busywork (`blast_radius` skipped; breaking changes ride `minor` under `W_PRE_PROD_MAJOR_CLAMPED` with `## Breaking changes` in release notes; ship before dogfooding via the installed command while keeping explicit owner approval for destructive data/config changes), **`beta`** requires `blast_radius.surfaces` + `backwards_compat`, **`prod`** adds `rollback` (`beta`/`prod` unchanged). When `domain="llm-tool"`, `web-automation`, or `rich-web-ui` (composable via `domains[]`) or `uses_tools` is set, verify the Dewey 4-class HTTP JSON contract (`bp3 tool check`, `bp3 tool teach`), `web-automation` least-privilege/vault/plan-apply/428 rails, `rich-web-ui` pure-OCaml embedded assets/offline Svelte 5+TS Vite/CSRF+CSP/teardown + mobile-first (`<768px / 768..1279px / >=1280px`, `390px` zero horizontal overflow without root `overflow-x: hidden`, input-safe Vim shortcuts, `domain.missing_ui_wireframe`), non-micro `contract` inputs/outputs + `error_codes`, and `design.failure_modes` (for `web-automation` / `rich-web-ui`) even in `alpha`.
2. `bp3 q check <quest> [--file <path>]` (or `bp3 map check <m>`): strict flag parsing returning resolved `file` + `digest` (refuses unknown flags `E_USAGE`, missing/dir `--file` `E_NOT_FOUND`, or mismatched `spec.quest` `E_INVALID_SPEC`); seeds Layer 1 findings across `chapters: { nodes, shape, scope, contract, design, decisions, red_chair }` (preflight research, node `tldr`/vague names, `chapter.legacy_prove_by`/`chapter.invalid_prove_by_cmd`, advisory `Minor` `chapter.embedded_owner_signoff` for un-gated pre-code owner signoffs, stale `>90d` claims, avoided aliases, unresolved `red_chair` findings).
   - **Mandatory per-chapter invariant:** NEVER skip a chapter even when `bp3 q check <quest>` exits `0`. Always sanity-check and red-chair EVERY chapter no matter what.
   - **Round 1 stale-constraint challenge (`craft.challenge-stale-constraints`):** actively challenge prior assumptions, icebox sketches, and alpha constraints against current repo truth and SOTA before accepting the baseline.
3. **Design-first craft gate (`context.json#chapters.craft`):** right after `Output` and `Inputs` settle and BEFORE walking `Internals: data -> state -> functions -> layout -> names -> concepts -> Plan (nodes)`, read `context.json#chapters.craft` so clean FP/railway shapes, `craft.explicit-over-implicit`, and load-bearing simplicity win before naming hardens bad abstractions.

Start Slice 1 (`Shape (10k-ft)`) by leading with **The 10k-ft TL;DR**: (1) **one plain-English sentence** explaining what the quest/map is and why it exists (including lifecycle posture), (2) a **compact numbered ASCII end-to-end flow diagram** (`input -> core stages -> output/feedback loop` with module anchors — plus, for UI / `rich-web-ui` quests, a **Slice 1 ASCII UI wireframe** showing mobile `<768px` and desktop `>=1280px` breakpoints from `chapters.design.diagrams[]`, with an optional zero-dep static `docs/quests/<quest>/mockup.html` only if the owner asks to test layout feel), and (3) **3–4 "Why it is built this way" bullets** — BEFORE diving into: (4) **1-line Reality Check** (`downstream_dependents` from `bp3 red-ink start` + `existing_overlap` with sibling repo tools/modules and why build now instead of reusing), (5) **PRFAQ-style Demo** (2–4 concrete day-to-day traces labeled `design trace`), (6) **mechanism bet** (rules vs LLM vs hybrid + concrete artifact), and (7) **opening attack** (strongest 2-sentence attack + top Simplifier cut).

| Slice | Question it answers |
|---|---|
| Shape (10k-ft) | The 10k-ft TL;DR (1-sentence summary, numbered ASCII flow diagram + Slice 1 ASCII UI wireframe for UI/`rich-web-ui` + optional `mockup.html`, 3–4 "Why it is built this way" bullets), 1-line Reality Check (`downstream_dependents` + `existing_overlap`), PRFAQ-style Demo, core mechanism, preflight_research, stale-constraint challenge |
| Output | calls, verdict shapes, error codes, exits |
| Inputs | args, flags, env, config, files |
| Internals: data | shapes, schemas, SQLite tables (can any table/field be deleted?) |
| Internals: state | lifecycle, stored vs derived (pure fold over mutable cache?) |
| Internals: functions | edges, pure core vs thin I/O shell |
| Internals: layout | repo file/directory layout (`before -> after` tree) |
| Internals: names | every CLI verb, flag, table, primitive (`naming` architectural mental models), and term reconciled with code/data |
| Internals: concepts | coined vocabulary reconciled against `context.json#chapters.terms` |
| Plan (nodes) | concrete descriptive node names + 1-line `tldr`, DAG railway, failing-today acceptance & test split (`plan:<q>` sub-slices in Map Mode); lift mandatory pre-code owner signoffs into explicit upstream `human-gate`/`human-actor` nodes (`chapter.embedded_owner_signoff`), and in `beta`/`prod` **require a trailing `human-actor` node** whenever a quest introduces new external accounts, webhooks, Discord/Slack channels, secrets, or host-side config keys (in `alpha`, keep `human-actor` strictly for destructive data/config mutations or irreducible external credentials/secrets/money — never optional migrations or temp-desk owner smoke tests) |

### Challenge each Quest Book, even when Entry skips

**Inputs → design: what did the owner actually review?** If behavior depends on a reviewed component design or a mandatory measurement, require a complete
snapshot and a quest-level `chapters.design.blueprint.pin`, even in alpha. Help alone needs neither. Check for removed obligations, too:

1. Trace the last approval to independent review evidence naming the exact Book commit and pin. Read `docs/quests/<q>/quest.json` and its named blob
   at **that SHA**, not the working copy, current branch tip or proposed
   digest. With no trustworthy baseline, review the entire proposed binding afresh; never assume it is unchanged.
2. Verify each declared pin against its own snapshot. Compare the approved pair with the proposed `.red-ink.json` and exact candidate bytes. Require
   a regular file, Book-relative `blueprints/blueprint.vN.json`, matching version and SHA-256 of unmodified bytes. Stop on missing, invalid or
   mismatched data; a broken pin is not removal. Reject downgrades and changed bytes under the same version.
3. Compare all components, facets and scoped checks side by side, including deletions, workload, metric, direction, limit, repeats, spread and
   contributors. Trace inherited plus local references per node. Check both
   effective `correctness_radius` and `perf_radius` (resource exposure) for every pinned node; one never predicts the other.
4. Record the baseline SHA and pin (or lack of evidence), changed scopes and affected nodes in `chapters.decisions`. Reopen affected slices for fresh
   owner review, even for reference or rating changes under an unchanged pin.
   Adding, removing or replacing a pin requires review even with no semantic difference. Recheck after edits and verify the adopted Book and snapshot
   together at the planning commit before landing. Neither `q check` nor `red-ink finish` proves byte identity or approval.

Example: the approved SHA's v1 caps `queue/scan` at 100. A complete v2 repinned to 10000 passes byte verification but changes the budget under the
same ID. Reopen the workload decision for every referring node; an unrelated `archive/scan` does not inherit the new limit.

**Plan and each `plan:<q>`: can one part fail independently?** Require one responsibility and a test that fails today per implementation node. Split a
query from unrelated help: test ten correct rows within the scan budget and independently test the option appears in `--help`. Keep a required record
field with its constructors only with a reason in `chapters.decisions` (neither half compiles alone) and a test (build callers and assert the new
value from each constructor). Aim for five minutes of review, 120 changed authored lines and four files, not hard limits. Count generated, fixture and
mechanical churn separately. Learning value may suggest a split, never a risk rating or a wait for a reader.

## Round shape & 100% confidence gate (per slice)

| Phase | Carries |
|---|---|
| Observe | research artifact & codebase first; cite exact paths/lines; define new jargon inline on first use |
| Orient | 2–4 real tensions/tradeoffs + mandatory **1-question Simplicity & Density check** (*"What flag, table, field, abstraction, or prose line here can we delete or de-complect?"*) — or *"0 gaps found"* if airtight |
| Decide | non-obvious questions scoped to this slice with concrete options + recommended answer and one-line why (use `AskUserQuestion` / `ask_question` when available); **Zero questions is valid** (never invent busywork) |
| Act + Tick | apply settled edits to `.red-ink.json`, run `bp3 red-ink tick <target> [--pivot "<note>"]`, and obey `PAUSE_AND_REFLECT` immediately if tripped |
| IIUC + Slice TL;DR | playback settled/changed/open, then emit `Slice-settled TL;DR (\`before -> after\`)` |

### 100% confidence gate (per slice)

- Stop interviewing a slice only when both sides share an exact mental model with zero unasked load-bearing tradeoffs.
- **Zero questions is valid** on airtight slices; many rounds are valid when a mental model is fuzzy — unless `bp3 red-ink tick` returns `PAUSE_AND_REFLECT`, in which case STOP questioning, diagnose why the slice is spinning, and run `bp3 red-ink resume` after owner direction.
- **Explicit owner LGTM before advancing:** after `Act + IIUC + Slice TL;DR`, pause and require explicit owner confirmation (`lgtm` / `okay` / `next`), then pass the verbatim quote to `bp3 red-ink advance <target> --owner-quote "<quote>"` (never fabricate quotes — Warden checks them against transcript `human_turns`).

### Slice-settled TL;DR (`before -> after`)

```text
### Slice settled: <Slice> — TL;DR (before -> after)
- <topic>: <before> -> <after>
- Deferred: <item> (owner / docs/icebox/...)   # omit if none
```

## Exit Pass, Nodes, & Exit Pack

When `plan` (and all `plan:<q>` slices in Map Mode) settle:
1. Run the **Exit Pass** via `bp3 pass render red-ink --stage exit (--quest <q> | --map <m>)` and fan out returned `prompt_stub`s verbatim in parallel (`red-chair` \|\| `simplifier` + any custom passes) over the settled `.red-ink.json`. Closing Red Chair always runs `quest` step 7's two fixed passes: the **constraints pass** against `context.json#chapters.rules` (additions need owner's words) and the **common-sense pass** against `context.json#chapters.claims`. Record all findings/cuts in `chapters.red_chair.findings[]` (`simplifier.*` / `craft.simple-made-easy-density`) and decisions in `chapters.decisions[]`.
2. Every **critical or major** finding must either reopen the attacked slice (`bp3 red-ink back`) or append a **concern node** (minors go to Deliberately open).
3. Run `bp3 red-ink finish <target>` (validates via `bp3 q check` / `bp3 map check` and adopts working copies atomically). Settled quests emit `docs/quests/<quest>/quest.json` (`version: 1`) by default so `/induct` initializes atomically via `bp3 q c [<quest>] --file <path>`.
4. Run the **Post Pass** Auto-Warden HCI Audit (`bp3 warden <target>` + `bp3 warden human-log --phase red-ink`) and present the Exit Pack:

| # | Exit Pack Item | Contents |
|---|---|---|
| 1 | Decision record & Paths | before -> after per settled decision + adopted file path(s) |
| 2 | Deliberately open & Icebox | deferred items (owner or `docs/icebox/<date>-<slug>.json`) + icebox entries consulted |
| 3 | Exit Pass (Red Chair \|\| Simplifier) | findings, cuts applied, what survived, and `bp3 q check` / `bp3 map check` exit `0` |
| 4 | Proposed nodes & Acceptance gates | concrete names + `tldr`, failing-today `Acceptance gates` (`objective`, `prove_by: {cmds, checks}`, `done_when`, `trace`), and known-case + property-based test split |
| 5 | Auto-Warden HCI Audit | `bp3 warden` + `human-log --phase red-ink` findings and ranked HCI proposals for bp3 planning infra |

| Node part | Carries |
|---|---|
| Acceptance gates | up front: worked trace (`observed` or `design trace`) + runnable `objective`, `prove_by: {cmds, checks}` (literal shell commands in `cmds`, optional when `execution.gate` suffices; behavioral/probe checks in `checks`), `done_when` that fails today |
| Tests | both **known cases** and **property-based** laws (or explicit one-line omission rationale) + quest-level functional cases |

## Rules

| Rule | Why |
|---|---|
| Clean-runway guard: if on `master`/`main`, run `bp3 harness desk prepare --draft red-ink-<slug>` first; on settle/adopt, commit cleanly and run `bp3 harness desk land --draft red-ink-<slug>` | multi-turn reviews and `.red-ink.json` copies never dirty `master` (`E_DIRTY_TREE`) |
| Drive `bp3 red-ink` CLI (`start/tick/advance/back/resume/finish`); never skip chapters or fabricate `--owner-quote` | deterministic SQLite v4 rails + Warden Layer 1/2 verification replace prose willpower |
| Reconcile names with code/data (`Internals: names`) and `context.json#chapters.terms` (`Internals: concepts`) | two spellings for one concept means the decision is still open |
| Stateless skill; expert index: CLI designs -> `expert-cli`, UI / `rich-web-ui` designs -> `expert-ui` | SQLite `red_ink_events`, `.red-ink.json`, and transcript carry all memory |
