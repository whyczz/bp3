# bp3 Map Spec v1 (`docs/maps/<slug>/map.json`)

Canonical specification for first-class multi-quest chains (**Maps**) in `bp3`, plus a migration guide for converting a hand-maintained `docs/ROADMAP.md` into `docs/maps/<slug>/map.json`.

---

## 1. Design contract

1. **One folder per map:** `docs/maps/<slug>/map.json` (mirrors `docs/quests/<slug>/quest.json`).
2. **JSON-only source of truth:** `tldr`, `context`, `refs`, and optional structured `shared_context` (`prose`, `diagrams[]`, `metadata`) live inline in `map.json` — no separate `MAP.md` or `CONTEXT.md` required. Human diagrams and tables render on demand via `bp3 map diagram` and `bp3 map r --format table`.
3. **Authored intent only — zero live status:** `map.json` NEVER stores quest runtime state (`proposed`, `active`, `blocked`, `ready_to_promote`, `landed`, `canceled`). `bp3 map` derives live status at read time from `docs/quests/<slug>/`, `bp3 q` state branches, and `docs/icebox/`.
4. **Read-only CLI:** `bp3 map list|r|diagram|check|wave` never mutates git refs, SQLite, or the working tree.

---

## 2. Schema (`version: 1`)

```json
{
  "version": 1,
  "id": "2026-11-30-post-v050",
  "title": "Post-v0.5.0 Multi-Track Quest Chain",
  "tldr": "Four parallel tracks from v0.5.0 strategy foundation through micro-live ramp.",
  "context": "Track 0 lands shared strategy primitives first so Tracks 2 and 3 fan out with disjoint owned surfaces. Track 1 ops runs concurrently from day one. Shared landing-time files (cli.ml, README.md) are serialized at bp3 release time.",
  "refs": [
    "docs/concepts.json"
  ],
  "shared_context": {
    "prose": "Shared cross-track architecture invariants and lifecycle posture.",
    "diagrams": [
      {
        "title": "Layered Pipeline Pattern",
        "format": "ascii",
        "lines": [
          "Layer 3: Pure Domain Core",
          "               ^",
          "Layer 2: Typed Port Edge",
          "               v",
          "Layer 1: Thin Edge I/O"
        ]
      }
    ],
    "metadata": {
      "lifecycle": "alpha",
      "pipelines": [
        {"track": "0.1", "module": "Desk.Fsm_stepper.Pipeline"}
      ]
    }
  },
  "status": "active",
  "lifecycle": "alpha",
  "overlap_files": [
    "README.md",
    "docs/CONCEPTS.md",
    "house/cmd/predictor/cli.ml",
    "house/cmd/predictor/predictor.ml",
    "house/cmd/predictor/dune"
  ],
  "tracks": [
    {
      "id": "foundation",
      "title": "Track 0: Foundation",
      "context": "Core strategy primitives unlocking Tracks 2 and 3."
    },
    {
      "id": "ops",
      "title": "Track 1: Host Ops & Alerts",
      "context": "Mac mini remote ops, Discord alerts, supervisor deploy."
    },
    {
      "id": "strategy",
      "title": "Track 2: Strategy Factory",
      "context": "Historical/live data packs, journal retro, prompt-to-strategy."
    },
    {
      "id": "traders",
      "title": "Track 3: Traders & Risk",
      "context": "Trader catalog, live drawdown kill switch, L2 replay."
    },
    {
      "id": "live",
      "title": "Track 4: Micro-Live Ramp",
      "context": "1-contract prod micro-fills gated on paper bake + owner go."
    }
  ],
  "quests": [
    {
      "slug": "2026-11-30-strategy-foundation",
      "label": "0.1",
      "track": "foundation",
      "summary": "Position timing/peak, Perp OHLCV bars, PIT Inputs.datasets, pure Trigger registry.",
      "depends_on": [],
      "owns": [
        "libs/strategies/position/**",
        "libs/strategies/perp/**",
        "libs/strategies/inputs/**",
        "libs/strategies/trigger/**",
        "libs/desk/spec.ml",
        "libs/desk/ledger.ml",
        "libs/desk/fsm_stepper.ml",
        "libs/backtest/source_bars.ml",
        "libs/backtest/eval.ml"
      ]
    },
    {
      "slug": "2026-11-30-mini-remote-ops",
      "label": "1.0",
      "track": "ops",
      "manual": true,
      "summary": "Physical NY Mac mini bring-up and house/MINI.md runbook (4 human-gate nodes).",
      "depends_on": [],
      "owns": [
        "house/MINI.md"
      ]
    },
    {
      "slug": "2026-11-30-ops-mini-and-alerts",
      "label": "1.1",
      "track": "ops",
      "summary": "Host config, Tailscale workbench, Discord webhooks + dead-man ping, build-ahead deploy.",
      "depends_on": [],
      "owns": [
        "libs/ui/discord/**",
        "house/cmd/alerts/**",
        "house/cmd/supervisor/**",
        "house/house.json",
        "libs/ui/web/**"
      ]
    },
    {
      "slug": "2026-11-30-journal-trade-analyzer",
      "label": "2.2",
      "track": "strategy",
      "summary": "Mine manual trade fills into desk candidates.",
      "depends_on": [],
      "owns": [
        "libs/journal/analyze.ml",
        "house/cmd/retro/**"
      ]
    },
    {
      "slug": "2026-11-30-data-packs",
      "label": "2.1",
      "track": "strategy",
      "summary": "BTC/SPX bars, nflverse PBP, balldontlie, Odds API + live in-game state.",
      "depends_on": [
        "2026-11-30-strategy-foundation"
      ],
      "owns": [
        "libs/feeds/reference_bars/**",
        "libs/feeds/sports_stats/**",
        "libs/feeds/sports_live/**",
        "house/cmd/feeds/**"
      ]
    },
    {
      "slug": "2026-11-30-trader-catalog",
      "label": "3.1",
      "track": "traders",
      "summary": "perp_bracket, perp_trail_vol, binary_fixed_risk, binary_tp_sl, registry.",
      "depends_on": [
        "2026-11-30-strategy-foundation"
      ],
      "owns": [
        "libs/strategies/trade/**"
      ]
    },
    {
      "slug": "2026-11-30-live-drawdown-kill-switch",
      "label": "3.2",
      "track": "traders",
      "summary": "Throttled/Drawdown_halted states, persisted courier halt, mechanism kills, resume.",
      "depends_on": [
        "2026-11-30-strategy-foundation",
        "2026-11-24-kalshi-demo-courier"
      ],
      "owns": [
        "libs/desk/fsm_stepper.ml",
        "libs/courier/**",
        "house/control/**",
        "house/cmd/house/house_resume.ml"
      ]
    },
    {
      "slug": "2026-11-30-prompt-to-strategy",
      "label": "2.3",
      "track": "strategy",
      "summary": "Bayes triggers, Workbench matrix launcher, /pitch skill + HypothesisCard.",
      "depends_on": [
        "2026-11-30-strategy-foundation",
        "2026-11-30-data-packs",
        "2026-11-30-trader-catalog"
      ],
      "owns": [
        "libs/strategies/trigger/**",
        "libs/strategies/predict/**",
        "docs/hypotheses/**",
        "libs/ui/web/**"
      ]
    },
    {
      "slug": "backup-prune-ssd",
      "label": "1.2",
      "track": "ops",
      "summary": "Prune/archive old feed captures when SSD pressure hits threshold.",
      "depends_on": [
        "2026-11-30-ops-mini-and-alerts"
      ],
      "owns": [],
      "icebox": [
        "docs/icebox/2026-11-24-backup-prune-ssd.md"
      ],
      "trigger": "Local past/feeds/ exceeds 10 GB or low-disk < 5 GB fires"
    },
    {
      "slug": "tiny-live-ramp",
      "label": "4.0",
      "track": "live",
      "summary": "1-contract prod micro-fills, slippage audit, 24h-gated ramp.",
      "depends_on": [
        "2026-11-30-prompt-to-strategy",
        "2026-11-30-live-drawdown-kill-switch"
      ],
      "owns": [],
      "icebox": [
        "docs/icebox/2026-11-24-tiny-live-ramp.md"
      ],
      "trigger": "Honest --holdout KEEP + Tier-2 graduation + 3.2 proven on Demo + owner sign-off"
    }
  ]
}
```

### Field reference

| Level | Field | Type | Required | Rule |
|---|---|---|---|---|
| Root | `version` | `int` | yes | Must be `1`. |
| Root | `id` | `string` | yes | Valid bp3 slug (`Store.valid_slug`, rejecting `Store.reserved_slugs` and `bp3 map` verbs `list\|ls\|r\|read\|diagram\|check\|wave`); MUST match enclosing folder name `docs/maps/<id>/map.json`. |
| Root | `title` | `string` | yes | Non-empty human title. |
| Root | `tldr` | `string` | yes | Non-empty 1–2 line summary. |
| Root | `context` | `string` | yes | Non-empty strategic context, invariants, and non-goals. |
| Root | `refs` | `string[]` | no (default `[]`) | Repo-relative paths to dossiers, ADRs, or design docs. |
| Root | `shared_context` | `SharedContext \| null` | no (default `null`) | Optional structured cross-track context object accepting ONLY keys `prose` (optional `string`, default `""`), `diagrams` (optional `MapDiagram[]`, default `[]`), and `metadata` (optional open JSON object `{}`, default `{}`). Unknown keys or bad field types fail `bp3 map check` with `E_INVALID_SPEC`. |
| Diagram | `title` | `string` | yes (per item) | Non-empty human title for a diagram inside `shared_context.diagrams[]`. Unknown diagram keys fail `E_INVALID_SPEC`. |
| Diagram | `format` | `"ascii" \| "mermaid"` | yes (per item) | Closed diagram format (`ascii` or `mermaid`). |
| Diagram | `lines` | `string[]` | yes (non-empty) | Ordered array of diagram lines preserved verbatim (leading indentation and blank separator lines kept intact; requires at least one non-whitespace line) so diagrams need zero `\n` escaping. |
| Root | `status` | `"proposed" \| "active" \| "landed" \| "canceled"` | yes | Map-level lifecycle (exact `QUEST.md` vocabulary). `bp3 map r\|read\|diagram\|check\|wave` with no `<slug>` auto-selects the sole `"active"` map. Full `bp3 release --map <slug>` flips `"active"` -> `"landed"` (`--partial` keeps `"active"`; `"canceled"` retires an abandoned map). |
| Root | `lifecycle` | `"alpha" \| "beta" \| "prod"` | no (inherits `backpack.json`) | Optional product lifecycle override for the map (e.g. an `"alpha"` feature map inside a `"prod"` repo, paving the road to feature flags). Resolves via `quest > map > repo` with zero implicit defaults. `bp3 map r\|wave\|diagram` surface `effective_lifecycle`, `bp3 map check` enforces each quest's stage-gated `blast_radius` (`E_INVALID_SPEC` / `E_LIFECYCLE_MISSING`), and `bp3 release --map` soft-clamps pre-prod declared `major -> minor` (`W_PRE_PROD_MAJOR_CLAMPED`) unless explicit `--bump major` is passed. |
| Root | `overlap_files` | `string[]` | no (default `[]`) | Landing-time shared paths/globs excluded from same-wave `E_OWNS_OVERLAP`. |
| Root | `tracks` | `Track[]` | yes (non-empty) | Each track has unique valid-slug `id`, non-empty `title`, optional `context` (default `""`). |
| Root | `quests` | `MapQuest[]` | yes | Ordered list of quest/icebox entries in the map. |
| Quest | `slug` | `string` | yes | Valid bp3 slug, unique in `quests[]`. Matches `docs/quests/<slug>/` once framed. |
| Quest | `label` | `string \| null` | no (default `null`) | Optional short display label (`"0.1"`, `"2.3"`). |
| Quest | `track` | `string` | yes | Must match a track `id` in `tracks[]` (else `E_UNKNOWN_TRACK`). |
| Quest | `summary` | `string` | yes | Non-empty one-line summary. |
| Quest | `depends_on` | `string[]` | no (default `[]`) | Quest slugs in this map OR existing external quests in `docs/quests/` / `bp3 q` (else `E_UNKNOWN_DEP`). No self-deps or cycles (`E_CYCLE`). |
| Quest | `owns` | `string[]` | no (default `[]`) | Flat repo-relative path globs (`*`, `?`, `**`; no `{a,b}` brace expansion; trailing `/` normalizes to `/**`). |
| Quest | `manual` | `bool` | no (default `false`) | `true` marks owner/hardware-run quests so `bp3 map wave` routes them to `manual_ready` instead of unattended `launchable`. |
| Quest | `icebox` | `string[]` | no (default `[]`) | One or more `docs/icebox/*.md` paths for frozen slots. |
| Quest | `trigger` | `string \| null` | no (default `null`) | Promotion trigger condition for frozen icebox slots. |

---

## 3. Live status derivation (read-only)

For each `quest` in `map.json`, `bp3 map` computes live status in strict precedence order:

1. `docs/quests/<slug>/QUEST.md` frontmatter `status: canceled` -> **`canceled`**
2. `docs/quests/<slug>/QUEST.md` frontmatter `status: landed` -> **`landed`**
3. `bp3 q` state exists (`Store.fold_quest slug`):
   - `rollup = "deleted"` -> **`canceled`**
   - `rollup = "blocked"` -> **`blocked`**
   - `rollup = "landed"`:
     - if a map integration branch `map/<map-slug>` (or explicit `--branch <ref>`) exists AND every landed node commit (or `quest/<slug>` tip) is an ancestor of that branch -> **`landed_in_map`** (unlocks downstream waves on `map/<map-slug>` without touching `master`!)
     - else if `QUEST.md` frontmatter is `active` or `proposed` (not yet promoted to `master` or merged into `map/<map-slug>`) -> **`ready_to_promote`**
     - else -> **`landed`**
   - otherwise -> **`active`**
4. `docs/quests/<slug>/quest.json` or `QUEST.md` exists on disk -> **`proposed`**
5. `entry.icebox` is non-empty -> **`icebox`**
6. Otherwise -> **`planned`**

### Wave & launch semantics

- **Explicit `--branch <ref>`:** fails loud with `E_NOT_FOUND` (exit `2`) if `<ref>` does not exist in git; omitted auto-detects `refs/heads/map/<slug>` when present, else `null`.
- **Satisfied dependencies:** `landed` (on `master`) and `landed_in_map` (merged onto `map/<map-slug>`) both satisfy downstream `depends_on`. `ready_to_promote` holds Wave N+1 until merged into `map/<map-slug>` or promoted onto `master`.
- **`waves`:** Topological parallel layers over unfinished runnable quests (`active`, `ready_to_promote`, `proposed`, `planned`). Keeping `active` and `ready_to_promote` in Wave 1 ensures `E_OWNS_OVERLAP` protects running desks against newly starting siblings.
- **`ready`:** Wave 1 quests whose status is `proposed` or `planned`.
- **`bp3 map wave` partitions Wave 1 into:**
  - `launchable`: Wave 1 quests with `status = "proposed"` and `manual = false` (ready for `/induct-map` parallel desks).
  - `manual_ready`: Wave 1 quests with `status = "proposed"` and `manual = true` (owner-driven).
  - `in_flight`: Wave 1 quests currently `active` / `blocked` / `ready_to_promote`.
  - `needs_framing`: Wave 1 quests with `status = "planned"` (need `/quest` before running).
  - `landed_in_map`: quests already merged onto `map/<map-slug>`, awaiting final map promotion to `master`.

---

## 4. Path glob overlap & `overlap_files`

- **Normalization:** Trim whitespace, strip leading `./`, turn trailing `/` into `/**` (`libs/ui/discord/` == `libs/ui/discord/**`).
- **Wildcards:** `*` and `?` match within a single path segment (never cross `/`); `**` matches 0 or more whole path segments.
- **Same-wave check (`E_OWNS_OVERLAP`):** For every wave `w` and every pair of distinct quests `(A, B)` in `w`, check every non-hotspot glob pair `(ga in A.owns, gb in B.owns)`. If any path can match both `ga` and `gb`, `bp3 map check` and `bp3 map wave` fail with exit `1`.
- **Hotspot suppression:** A glob `g` is suppressed by `overlap_files` iff `g` equals a hotspot pattern (after normalization) OR `g` is a concrete path (no `*`/`?`) matched by a hotspot glob. Broad wildcards like `**` are never silently suppressed by a single-file hotspot.

---

## 5. CLI surface & exit codes

| Command | Purpose | Exits |
|---|---|---|
| `bp3 map list\|ls [--format json\|table]` | List all maps under `docs/maps/*/map.json` with counts | `0` ok, `2` usage |
| `bp3 map r\|read [<slug>] [--branch <ref>] [--format json\|table] [--fast]` | Live rollup including `.map.shared_context` (`null` when omitted; `--format table` renders prose, verbatim diagram lines, and 1-line metadata key summaries; `--fast` preserves identical rollup JSON modulo `.warnings`) | `0` ok, `1` `E_INVALID_SPEC`, `2` usage / `E_NOT_FOUND` / `E_AMBIGUOUS_MAP` |
| `bp3 map diagram [<slug>] [--branch <ref>] [--format ascii\|mermaid\|json]` | Generated DAG diagram with tracks, live status, waves, icebox (`--format ascii` appends `shared_diagrams:` when present; `--format mermaid` emits safe `%% shared_diagram` comments; `--format json` includes `.shared_diagrams` and `.rollup.map.shared_context`) | `0` ok, `1` `E_INVALID_SPEC`, `2` usage / not-found / ambiguous |
| `bp3 map check [<slug>] [--branch <ref>] [--format json\|table]` | Validate spec, acyclicity, refs, icebox sync, same-wave `owns` overlap | `0` clean, `1` check errors, `2` usage / not-found / ambiguous |
| `bp3 map wave [<slug>] [--branch <ref>] [--format json\|table]` | Hard-gated Wave 1 launch plan (`launchable`, `manual_ready`, `in_flight`, `needs_framing`, `waiting_promotion`, `landed_in_map`, `next_wave_preview`) | `0` check clean, `1` check errors (refuses launch), `2` usage / not-found / ambiguous |
| `bp3 release --map <slug> [--partial] [--bump ...] [--dry-run] [--no-gh]` | Atomic CAS merge `map/<slug>` -> `master`, flip every `landed_in_map` quest's `QUEST.md` to `status: landed` + ledger `promote`, auto-compute max bump (`major > minor > patch > none`, default `minor`), tag, delete `map/<slug>` desk & branch | `0` ok, `1` `E_HUMAN_REQUIRED` / `E_MAP_INCOMPLETE` / `E_NOT_READY` / `E_MERGE_CONFLICT` / `E_VERIFY_FAILED`, `2` usage / not-found |

---

## 6. Migrating a `docs/ROADMAP.md` (e.g. `predictor`) onto Maps

1. **Create map folder on a draft desk:**
   ```sh
   bp3 harness desk prepare --draft map-post-v050
   mkdir -p docs/maps/2026-11-30-post-v050
   ```
2. **Translate sections 1:1:**
   - Roadmap overview / invariants -> root `tldr`, `context`, `refs`.
   - Cross-cutting architecture prose, ASCII/Mermaid diagrams, and shared contract tables (pipelines, canonical datasets, registries) -> root `shared_context` (`prose`, `diagrams[].lines`, `metadata`).
   - Track headers -> `tracks[]`.
   - Quest table rows -> `quests[]` (`slug` = folder under `docs/quests/`, `label` = `"0.1"`, `depends_on` = full quest slugs including already-landed prereqs like `2026-11-24-kalshi-demo-courier`).
   - Manual/hardware quests (e.g. `1.0 mini-remote-ops`) -> set `"manual": true`.
   - `Primary Owned Surface` column -> expand brace syntax (`libs/strategies/{position,perp}/`) into flat `owns[]` entries (`"libs/strategies/position/**"`, `"libs/strategies/perp/**"`).
   - `Shared landing-time hotspots` note -> root `overlap_files[]`.
   - `Frozen Backlog` table -> `quests[]` entries with `"icebox": ["docs/icebox/..."]` and `"trigger": "..."`.
3. **Validate & inspect:**
   ```sh
   bp3 map check
   bp3 map diagram --format ascii
   bp3 map wave
   ```
4. **Retire or replace `docs/ROADMAP.md`** (optional: delete it or replace with a 3-line pointer to `bp3 map diagram` so it cannot drift).
5. **Run Wave 1:** Invoke `/induct` or `/induct-yolo` (umbrella routers that dispatch to `/induct-map` / `/induct-map-yolo` when targeting a map). Each quest runs on its isolated desk, runs Stage A per-quest `/warden` (applying small `<= 2`-file proposals strictly inside its own `owns` surface + tests; parking governance/shared/multi-file proposals), and the wave ends with **one unified Stage B E2E Wave Warden** for the human (`<= 3` deduplicated wave proposals + sequential `bp3 release <slug>` list). Once you dispose proposals and promote Wave 1, invoke `/induct` / `/induct-yolo` again for Wave 2.

---

## 7. Integration Branch (`map/<slug>`), Worktrees, and Promotion

- **Main checkout (`master`) stays untouched** for the entire multi-wave run.
- **Map integration branch & desk:** Create `map/<slug>` off `master` via `bp3 harness desk prepare --map <slug>` (worktree at `~/.bp3/desks/<repo>/maps/<slug>/`).
- **One branch + one worktree per Wave `k` quest:** Coordinator prepares desks **serially** off `map/<slug>` before fanning out parallel subagents:
  - `bp3 harness desk prepare --quest <q1> --base map/<slug>` -> branch `quest/<q1>` at `~/.bp3/desks/<repo>/quests/<q1>/`
  - `bp3 harness desk prepare --quest <q2> --base map/<slug>` -> branch `quest/<q2>` at `~/.bp3/desks/<repo>/quests/<q2>/`
- **Isolated ledger refs & grader desks:** Each quest's ledger lives on its own git refs (`bp3/quest/<q>`, `bp3/node/<q>/*`), and cold graders run in detached read-only worktrees bound to exact node commit SHAs.
- **Human gates vs. human actors inside a wave:**
  - `human-gate` (judgment/design choice): under `/induct-map-yolo`, per-quest subagents inherit `induct-quest-yolo` (`BP3_DECIDER=human-approved-llm-yolo`, logged in `LOG.md` & surfaced in Stage B `yolo_approvals`).
  - `human-actor` (irreducible physical/AV/secret/money action): enforced by `bp3 q` (`E_HUMAN_REQUIRED` on `human-approved-llm-yolo`); strictly requires `BP3_DECIDER=human`. Under `/induct-map-yolo`, the quest pauses/parks cleanly at `todo` (never `e block` — Warden counts it as `planned_gates`, `0` `human_steer`) while independent wave siblings keep moving, and Stage B surfaces the owed action for the owner.
- **One wave at a time onto `map/<slug>` (batch wave barrier):** `/induct-map` and `/induct-map-yolo` **always run one wave per invocation** (no `--all-waves` multi-wave loop in v1). After all quests in the current wave finish (or park on block) and complete Stage A per-quest `/warden` (applying bounded `<= 2`-file fixes strictly inside each quest's `owns` surface under yolo), merge each finished `quest/<q>` serially into `map/<slug>` using `git merge --no-ff quest/<q>` (NEVER `rebase`, preserving every ledger-bound graded SHA), run `make check-full` once on `map/<slug>`, release merged quest desks, and stop with Stage B **E2E Wave Warden** for the human. Those quests now resolve as `landed_in_map`, so re-invoking `/induct` or `/induct-yolo` launches the next wave off the updated `map/<slug>` (inheriting any approved Warden fixes). Dynamic quest-by-quest relaxing without a wave barrier is frozen in `docs/icebox/2026-11-30-dynamic-map-relaxing.md`.
- **Final promotion to `master` (owner gate, ONCE at the end):** After all waves finish on `map/<slug>`, Stage B runs **one unified E2E Map Warden** over `map/<slug>` vs `master` (`<= 3` deduplicated proposals). On owner go, promote the whole map atomically via `BP3_DECIDER=human bp3 release --map <slug> [--bump <minor|patch>]`: CAS-merges `map/<slug>` onto `master`, flips every `landed_in_map` quest's `QUEST.md` to `status: landed` and records its ledger `promote` edge, tags the release, and deletes the `map/<slug>` desk and branch.
- **Partial failure inside a wave:** If one quest blocks, park its track and keep independent tracks moving — merge finished siblings into `map/<slug>`, continue unblocked tracks, and surface the blocked quest + its `starved` dependents in Stage B E2E Map Warden.
