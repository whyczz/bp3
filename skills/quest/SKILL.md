---
name: quest
description: "Turn a known intent into an auto-red-inked bp3 Quest Book at docs/quests/<date>-<slug>/quest.json via the uniform Pass Sandwich (3-agent Entry Pass, all 10 /red-ink dimensions, concrete node names + tldr, 2-agent Cold Exit Pass, and `bp3 q check`)."
---

# Quest

```text
known intent
  |
  +-> ENTRY PASS (`bp3 pass render quest --stage entry --intent "..."`): [codebase-spirit] || [external-sota] || [simplifier] (+ custom)
  v
  CORE WORK: draft auto-red-inked quest.json across all 10 /red-ink dims + concrete node names & 1-line tldrs
  |
  +-> EXIT PASS (`bp3 pass render quest --stage exit --quest <quest>`): [red-chair] || [simplifier] (+ custom)
  v
  bp3 q check <quest> (exit 0) -> [POST PASS: auto-warden-hci if multi-turn] -> owner approves -> /induct
```

```python
def quest(intent):
    assert known(intent)                      # fuzzy goal -> ask()
    play_back_iiuc(intent)                    # when two reads exist
    pf_passes = run("bp3 pass render quest --stage entry --intent ...")
    pf = parallel([invoke_subagent(p.model, p.prompt_stub) for p in pf_passes.passes if not p.skipped])  # Pi: bp3_subagent(action="run", ...)
    draft = write_quest_book_10_red_ink_dims(intent, pf)  # preflight_research, demo, layout, names, concepts, node tldrs
    ex_passes = run("bp3 pass render quest --stage exit --quest <quest>")
    findings = parallel([invoke_subagent(p.model, p.prompt_stub) for p in ex_passes.passes if not p.skipped])
    apply_cuts_and_record(draft, findings)    # chapters.red_chair.findings[] (simplifier.* + constraints/common-sense)
    assert run("bp3 q check <quest>").ok      # deterministic Chapter pipeline gate
    run_auto_warden_hci_if_multi_turn(draft)  # bp3 warden + human-log
    return draft                              # governs after human approval
```

One output: a validated, auto-red-inked Quest Book (`docs/quests/<date>-<slug>/quest.json`) ready for `/red-ink` or `/induct`.

Scope: active in git repos with `backpack.json` at root (or when explicitly invoked to bootstrap via `bp3 init-repo --lifecycle alpha|beta|prod`); stay dormant in non-bp3 repos.

## When this fires

| Case | Fire |
|---|---|
| "frame this as a quest", `/quest` | this skill |
| goal or success test still fuzzy | `ask` first |
| component design, no Quest shape | `design` |
| idea shelved / advancing existing state | `icebox` / `using-bp3` |

## Uniform middleware pass sandwich

`/quest` runs the same composable middleware pipeline as `/map` and `/red-ink`:

| Stage | Middleware passes | Output / gate |
|---|---|---|
| **Entry Pass** | `bp3 pass render quest --stage entry --intent "<intent>"` (configured in `backpack.json#planning.passes.entry`; default `[codebase-spirit]` \|\| `[external-sota]` \|\| `[simplifier]`; fan out returned 3-line `prompt_stub`s verbatim in parallel) | Populates `chapters.shape.preflight_research` (`mode: "full"`, or `mode: "waived"` strictly for `<= 2` micro/direct nodes or `from_map`) and challenges stale constraints (`craft.challenge-stale-constraints`). |
| **Core Work** | Auto-red-inked 10-dimension Quest Book draft (`quest.json`) | Covers all 10 `/red-ink` slices upfront (`shape` + `demo[]`, `scope`, `contract`, `design` + `layout[]`, `names[]`, `concepts[]`, `decisions`, `red_chair`, `nodes[]`) with concrete node names + single-line `tldr` (20..160 chars). |
| **Exit Pass** | `bp3 pass render quest --stage exit --quest <quest>` (configured in `backpack.json#planning.passes.exit`; default `[red-chair]` \|\| `[simplifier]`; fan out returned 3-line `prompt_stub`s verbatim in parallel) | Audits the drafted `quest.json` against `craft.simple-made-easy-density` (Rich Hickey Simple Made Easy) + constraints/common-sense passes; records cuts in `chapters.red_chair.findings[]` (`simplifier.*`); verified by `bp3 q check <quest>`. |
| **Post Pass** | `[auto-warden-hci]` (if multi-turn framing occurred) | Run `bp3 warden <quest>` + `bp3 warden human-log <quest>` to catch planning friction early. |

## Procedure

| # | Step | Gate before moving on |
|---|---|---|
| 0 | Clean-runway guard: if on `master`/`main`, run `bp3 harness desk prepare --draft quest-<slug>` before writing any file (skip if already in `quest/*` or `draft/*`) | draft desk active; on approval, commit cleanly and run `bp3 harness desk land --draft quest-<slug>` |
| 1 | Sync: play the intent back (iiuc) when it can be read two ways | human confirms the read |
| 2 | Research the ground (Entry Pass — run `bp3 pass render quest --stage entry --intent "<intent>"` and fan out all non-skipped `prompt_stub`s in parallel): inspect `bp3 config` (`lifecycle`, `lifecycle_note`, `domains`, `uses_tools`, `repo_config.planning.passes`, `repo_config.execution.graders`, Repo Book `context.json` — `chapters.terms`, `chapters.rules`, `chapters.grading`, `chapters.craft`, `chapters.claims`), home repo, `docs/quests/`, `docs/icebox/`, `bp3 map r`, `bp3 tool list`/`bp3 tool teach` (when `uses_tools` or `domain="llm-tool"` applies), and external SOTA; challenge stale constraints (`craft.challenge-stale-constraints`) | `chapters.shape.preflight_research` populated with verified repo paths + SOTA refs (or strict `waived` for `<= 2` micro/direct nodes or `from_map`); effective lifecycle (`quest > map > repo`) and domains (`llm-tool`, `web-automation`, `rich-web-ui`) known |
| 3 | Ask only questions whose answers change the shape: home repo, success picture, lane, first node | rest become explicit assumptions or open questions |
| 3.5 | Craft rules before internals: read `context.json#chapters.craft` right after settling Inputs & Outputs and BEFORE Data -> State -> Functions -> Layout -> Names -> Concepts -> Plan so clean FP/railway shapes, Applicative decoding, `craft.explicit-over-implicit`, and Hickey simplicity/density win before naming hardens bad abstractions | proposed data, state, function, layout, and name designs conform to `context.json#chapters.craft` |
| 4 | Names first (with `naming` — bp3 vocabulary + architectural mental models, reconciled against `context.json#chapters.terms`) | every CLI verb, flag, state, table, and term defined cleanly before nodes spend it |
| 5 | Draft the auto-red-inked Quest Book `docs/quests/<date>-<slug>/quest.json` (`version: 1`, `status: "proposed"`, `date`, `bump: major \| minor \| patch \| none` per `RELEASING.md`, optional `lifecycle: alpha \| beta \| prod`, stage-gated `blast_radius`, and `chapters: { nodes, shape, scope, contract, design, decisions, red_chair }` with `shape.preflight_research`, `shape.demo[]`, `design.{layout[], names[], concepts[]}`, and optional depth-2 `node.chapters: { contract, design, decisions }`; nested `node.chapters.nodes` is forbidden). Resolve lifecycle via `quest > map > repo` (refuse `E_LIFECYCLE_MISSING` if unresolved): `alpha` is **MOVE FAST** — prefer the simplest breaking change with zero compat shims, migration helpers, or rollback busywork, skip `blast_radius`, and call out breaks via `## Breaking changes` in release notes (non-micro domain quests — `domain="llm-tool"`, `web-automation`, and/or `rich-web-ui` — still require `contract` inputs/outputs + `error_codes` (`domain.missing_error_codes`), `web-automation` / `rich-web-ui` also require `design.failure_modes`, and `rich-web-ui` or UI quests include a Slice 1 ASCII UI wireframe for mobile `<768px` + desktop `>=1280px` mobile-first layout in `chapters.design.diagrams[]` (`domain.missing_ui_wireframe`, dispatching UI review to `expert-ui`, with optional static `docs/quests/<quest>/mockup.html` only when requested)), `beta` requires `surfaces` + `backwards_compat`, `prod` requires `+ rollback`; `bp3 release` soft-clamps pre-prod `major -> minor` (`W_PRE_PROD_MAJOR_CLAMPED`) unless `--bump major`. Leave SQLite (`bp3.sqlite`) uninitialized until `/induct` (`quest.json` stays status-immutable `proposed` until `bp3 release` stamps `landed` once) | `quest.json` passes `bp3 q check <quest>` cleanly with zero open questions |
| 6 | Break into **2–4 node wide DAGs** with concrete descriptive node names (never `sub.1`/`node.1`/`part-1`), required 1-line `tldr` (20..160 chars, non-duplicate of title), and failing-today acceptance; mark docs/skills-only nodes `lane: micro` | a check that cannot fail gets rewritten; `chapter.missing_node_tldr` and `chapter.vague_node_name` clean |
| 6.5 | Apply **Readable nodes and material designs** below, even if Entry skipped. Settle design and acceptance before coding; repeat after any Exit cuts | unsettled nodes go through `/red-ink` before `/induct` |
| 6.6 | Skill changes ride as their own node: any touch to `skills/` gets a dedicated skill-change node (zero `src/` or `scripts/` edits) | never fold skill edits into a code node or edit inline during framing (except explicit `/add-yap-skill` or `/add-bp3-skill`) |
| 6.7 | Human touchpoints are irreducible: name only what a human must give (approval, secret, money, judgment); script everything a machine can observe so a live run is one command the human starts and the approval they give | never ask a human to do low-value clicks/typing a script can check |
| 7 | Exit Pass: run `bp3 pass render quest --stage exit --quest <quest>` and fan out returned `prompt_stub`s verbatim in parallel (`red-chair` \|\| `simplifier` + any custom passes) on every chapter plus two fixed passes recorded in `chapters.red_chair` (`simplifier.*` cuts + `craft.simple-made-easy-density`) and checked with `bp3 q check <quest>`. The **constraints pass**: does the plan add a language, library or surface outside `context.json#chapters.rules`? Each addition needs a `/teach` pitch and the owner's words before approval. The **common-sense pass**: how would another team build this (`context.json#chapters.claims`), and why do we differ? Re-run a claim's saved search first when it is older than 90 days | cuts applied, both fixed passes recorded, `bp3 q check <quest>` exits `0` |
| 7.5 | Red-chair the source itself (icebox entry or owner prompt): every **critical or major** concern is either settled by a recorded design change or appended as a **follow-up node** whose acceptance proves it | zero critical/major concerns left in prose |

## Readable nodes and material designs

Give each implementation node **one responsibility and a test that fails today**; split independently provable behavior (e.g. query scan budget vs unrelated `--help`), or record in `chapters.decisions` the invariant a split would break (e.g. a required record field with its constructors). Aim for 5 minutes of review, ~120 authored lines, and ~4 files (guidance, not quotas; estimate generated/fixture churn separately; learning value never sets risk or gates).

**Material work** (behavior depending on a reviewed component design or mandatory measurement; even in alpha; help alone needs neither):
1. Write `blueprints/blueprint.vN.json` relative to the Quest Book (start at 1, bump for replacements, no patches): components with `id`, `facets`, `checks` (`id`, `workload`, `metric`, `direction`, `limit`, `repeats`, `max_spread`, `contributors`). Pin `chapters.design.blueprint` (`pin: {path, sha256}`, `components[]`, `checks: [{component, check}]`); nodes only add references (never repin or set local thresholds).
2. Rate `chapters.design.correctness_radius` and `perf_radius` independently (`low`|`medium`|`high`|`critical`) on quest or node design; never infer from size/lane or substitute for `blast_radius`.
3. Commit snapshot and pinned Book together; before landing verify the regular Git blob (exact path/version, 64-hex SHA-256, referenced pairs). `bp3 q check` checks structure only; take changed obligations through `/red-ink`.

## Promotion from the icebox

When framing from `docs/icebox/<date>-<slug>.json`: verify the stated trigger fired, treat the entry as research input (re-decide every assumption under `craft.challenge-stale-constraints`), copy it **verbatim** to `docs/quests/<quest>/icebox.json`, **delete the original entry from `docs/icebox/` right away**, and record its origin in `chapters.shape`. If the quest is later canceled, restore the entry from git history with `promoted:` set.

## Nodes & kinds

Display name: `<milestone>.<number> - <slug>` (ID `node-<milestone>-<number>-<slug>`, `"node": "<milestone>.<number>"`, concrete descriptive slug + single-line `"tldr"`). Full output, structured `acceptance: {objective, prove_by: {cmds, checks}, done_when, trace}` (literal single-line shell commands in `cmds` — omit full `execution.gate` / `./scripts/receipt` on intermediate `code` nodes when `execution.fast_gate` is configured so intermediate nodes run `fast_gate` while tail `code` nodes run full `execution.gate` — and behavioral/probe criteria in `checks`), and optional depth-2 `node.chapters: {contract, design, decisions}` live in `quest.json#chapters.nodes[]`.

| Kind | Lifecycle & contract | When to use |
|---|---|---|
| `code` | `todo -> handed_off -> landed` (cold grade; `E_PROTECTED_FILE` unless `--allow-protected`) | Default for implementation, refactor, and skill nodes |
| `direct` | `todo -> landed` on verified `handoff` (no AI grade; `E_PROTECTED_FILE` active) | Tiny verified fixes or mechanical chores |
| `research` | `todo -> landed` on docs-only `handoff` (`E_DOC_ONLY_NODE` outside `docs/`; may refine downstream `todo` entries in `quest.json`) | External/codebase research grounding downstream specs |
| `explore` | `e iterate --note` (`E_EXPLORE_BOUND` at `--max-iterations`) -> `handoff --outcome hit\|missed\|inconclusive` (docs-only) | Bounded hands-on prototypes/benchmarks toward `--target` |
| `human-gate` | `e approve --reason` (`BP3_DECIDER=human`, `human-lgtm-from-llm-session` after explicit in-session owner LGTM, or `human-approved-llm-yolo` under default unattended `induct`) | Decision checkpoints; place a `human-gate` after `research` or `explore` nodes that refine specs |
| `human-actor` | `e approve --reason` under `BP3_DECIDER=human` or `human-lgtm-from-llm-session` after explicit in-session owner LGTM (refuses yolo with `E_HUMAN_REQUIRED`; Warden `planned_gates`) | Irreducible physical, AV, hardware, secret, or money actions; in `beta`/`prod` **require a trailing `human-actor` node** whenever a quest introduces new external accounts, webhooks, Discord/Slack channels, secrets, or host-side config keys so unattended `/induct` pauses before demo/release (in `alpha`, keep `human-actor` strictly for destructive data/config mutations or irreducible external credentials/secrets/money — never optional migrations, non-destructive host config, or temp-desk owner smoke tests) |

## Declarative `quest.json` (`version: 1`, single source of truth)

**External CLI health checks (#72).** Declare only commands that must already work before the quest starts in optional top-level `prerequisites` (0–8; omit if none) using only these two shapes (`data.status` `ok`|`healthy`), plus single-line `remediation`:
```json
"prerequisites": [
  {"argv":["bp3","tool","list","--format","json"],"remediation":"Upgrade the installed bp3 to a build with tool support."},
  {"argv":["margin","health"],"remediation":"Check the registered Margin installation."}
]
```
Never probe the unbuilt feature or arbitrary commands; planning runs static `bp3 q check`, `/induct` adds `--probe`.

**Default for new quests:** author `docs/quests/<quest>/quest.json`, validate via `bp3 q check <quest> [--chapter <id>]`, and initialize SQLite atomically at `/induct` via `bp3 q c [<quest>] --file docs/quests/<quest>/quest.json` (validates full DAG + stage-gated `blast_radius`, refusing `E_INVALID_SPEC` / `E_LIFECYCLE_MISSING` with zero partial rows). Live execution history (`revisions[]`, `grades[]`), `scratchpad_entries`, and `red_ink_events` live solely in `bp3.sqlite`; post-quest review lives in `feedback.json`.

```json
{
  "version": 1,
  "quest": "YYYY-MM-DD-<slug>",
  "status": "proposed",
  "date": "YYYY-MM-DD",
  "title": "<Quest name>",
  "tldr": "<what will be true when this Quest lands>",
  "bump": "minor",
  "lifecycle": "alpha",
  "auto_land": true,
  "closes_tickets": [69, 70],
  "chapters": {
    "shape": {
      "problem": "...", "goal": "...", "demo": ["$ bp3 ... -> ..."], "success_picture": ["..."],
      "preflight_research": { "mode": "full", "summary": "...", "files_read": ["src/..."], "sota_refs": [{ "source": "https://...", "takeaway": "..." }], "constraints_challenged": ["..."] }
    },
    "scope": { "in": ["..."], "out": ["..."] },
    "contract": { "inputs": ["..."], "outputs": ["..."], "error_codes": ["..."] },
    "design": {
      "summary": "...", "data_models": ["..."], "state_machine": ["..."], "functions": ["..."],
      "layout": ["..."], "names": ["..."], "concepts": ["..."], "pseudocode": ["..."],
      "diagrams": [{ "title": "...", "format": "ascii", "lines": ["..."] }],
      "alternatives_considered": [{ "option": "...", "why_rejected": "..." }],
      "failure_modes": [{ "scenario": "...", "mitigation": "..." }]
    },
    "decisions": [{ "topic": "...", "before": "...", "after": "...", "owner_words": "...", "date": "YYYY-MM-DD" }],
    "red_chair": { "findings": [], "open_questions": [], "context_citations": [] },
    "nodes": [{
      "id": "node-<milestone>-<number>-<slug>", "node": "<milestone>.<number>", "title": "<slug>",
      "tldr": "<single-line 20..160 char node summary>", "kind": "code", "lane": "standard", "depends_on": [],
      "intent": "...", "output": "...",
      "chapters": { "contract": { "inputs": [], "outputs": [], "error_codes": [] }, "design": { "summary": "...", "pseudocode": [] }, "decisions": [] },
      "acceptance": { "objective": "...", "prove_by": { "cmds": ["..."], "checks": ["..."] }, "done_when": "...", "trace": ["..."] }
    }]
  }
}
```

Required top-level fields: `version: 1`, `quest`, `status: proposed | active | landed | canceled`, `date`, `title`, `tldr`, `bump: major | minor | patch | none` (optional `lifecycle: alpha | beta | prod`, optional `auto_land: bool` — default `true` for low-blast-radius `alpha`/`beta` infra quests with no `high-blast-radius` nodes or `major` bump, `false` otherwise; read strictly from committed `master:quest.json` by `bp3 release --auto`, optional `closes_tickets: [positive unique int, ...]` auto-closed post-CAS on `bp3 release <quest>` and rolled up on `bp3 release --map`).

At `landed`, run `warden` to record `feedback.json` and the Landing IIUC.

## Traps

| Case | Move |
|---|---|
| acceptance reads like a hope | rewrite until it fails today |
| red-chair concern parked in prose | Risks is not a parking lot: settle in the design or append a follow-up node (step 7.5) |
| vague node names (`sub.1`, `node.1`) or missing `tldr` | rename concretely and add a crisp 1-line `tldr` (`bp3 q check` rejects vague/missing) |
| framing session edits a skill inline | stop; put it in a dedicated `skills.1` node (step 6.6) |
| human asked to run scriptable checks | script it; keep human touchpoints irreducible (step 6.7) |
| legacy `prove_by: [...]` array or prose in `prove_by.cmds` | use `{"cmds": [...], "checks": [...]}` (omit `cmds` when `execution.gate` suffices; `bp3 q check` rejects legacy arrays and malformed `cmds`) |
| intermediate `code` node pins full `execution.gate` or `./scripts/receipt` under `fast_gate` | leave full gate for tail `code` nodes (`bp3 q check` flags Major `chapter.intermediate_pins_full_gate`) |
