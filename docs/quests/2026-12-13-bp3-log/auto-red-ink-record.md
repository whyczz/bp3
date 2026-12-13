# Auto Red-Ink Record: `2026-12-13-bp3-log`

- **Date:** 2026-12-13
- **Lens:** `expert-cli` (headless `/auto-red-ink` walk)
- **Original snapshot:** `docs/quests/2026-12-13-bp3-log/quest.json` at git commit `d259f067d5a70bc312f46ca977ccb6a9c416e049`
- **Adoption status:** **Owner-settled on 2026-12-13** (`owner_words: "lets take your recommendations, then land"`). Shadow decisions S1–S9 and Unsettled Q1–Q3 (Option A on all three) are locked in `quest.json#chapters.decisions[2]`.

---

## Decision Record (Shadow Decisions S1–S9)

| ID | Slice | Lens Rule / Source Evidence | Before -> After |
|---|---|---|---|
| **S1** | `shape` | `auto-red-ink` Slice 1 separation of concerns + generic primitives | Verified clean (no edit): read-only telemetry (`bp3 log`) is un-complected from mutations, carries zero `esc3` coupling, and extracts generic primitives (`Db.with_db_readonly`, `Db.format_utc_iso`, `Gitx.run_argv_timeout`) reused by `bp3_registry` and `bp3_tool`. |
| **S2** | `output` | `expert-cli` Verdicts & Refusals (`src/quest/gitx.ml:8-16`, `src/registry/registry_cli.ml:413-437`) | Before: refusal format under `--format table` was implicit and transient SQLite `BUSY`/`LOCKED` was lumped with corrupt `E_DB_ERROR`. After: locked JSON refusal output via `Gitx.unwrap_cli_result` across all formats, split `E_DB_BUSY` (retryable lock) from `E_DB_ERROR` (corrupt/`<v5`), and documented exit codes in `help_log`. |
| **S3** | `inputs` | `expert-cli` Args & Flags fail-loud (`src/registry/registry_cli.ml:29-38`) | Before: `--mine` with unset `git config user.email`/`user.name` collapsed to `filters = []` (silently matching all authors!); duplicate single-value flags other than `--format` and `--flag=val` syntax were unspecified. After: typed `author_filter = Unfiltered \| Match of string list` (`Match []` fails closed with `W_IDENTITY_UNSET` + 0 commits), required `--flag=val` parity, refused duplicates on all single-value/boolean flags (`E_USAGE` exit 2), and supported `-h`/`--help` anywhere. |
| **S4** | `data` | Source truth (`src/quest/util.ml:49-76`) | Before: `quest.json` typed `Util.epoch_of_iso` as `string -> int option`, which would break existing `float option` callers (`metrics.ml`, `warden.ml`). After: kept `Util.epoch_of_iso : string -> float option` 100% backwards-compatible and added `Util.epoch_int_of_iso_or_date : end_of_day:bool -> string -> int option` for exact integer UTC epochs. |
| **S5** | `data` | Source truth (`src/db/db.ml:309-321`) | Before: `bp3.sqlite#quests` stores `slug` without `title`, leaving `quest` `started`/`landed`/`canceled` events with raw slugs in `ev_title`. After: added per-invocation lenient `Release.parse_quest_json` title enrichment (at most 1 read per `(repo, slug)`, fallback to `slug`). |
| **S6** | `state` | Source truth (`src/db/db.ml:648-651`) & SQLite WAL read-only semantics | Before: `Db.with_db_readonly` did not explicitly forbid write pragmas (`PRAGMA journal_mode = WAL`, which fails with `SQLITE_READONLY` on read-only handles). After: locked `Db.with_db_readonly` to run ONLY `PRAGMA busy_timeout = 5000;` with `Fun.protect` close and zero write pragmas or `migrate`. |
| **S7** | `fn` | Source truth (`src/registry/registry_io.ml:140-224`, `src/tool/tool_io.ml:71-155`) | Before: `Gitx.run_argv_timeout` lacked `~unset_keys`, merged/discarded stderr modes, and `Truncate` vs `Abort` cap modes needed by `Registry_io` and `Tool_io`. After: parameterized `Gitx.run_argv_timeout` with `~stderr_mode:(\`Separate \| \`Merge \| \`Discard)`, `~cap_mode:(\`Unbounded \| \`Truncate of int \| \`Abort of int)`, `?cwd`, `?overrides`, `?unset_keys`, and thin compatibility wrappers preserving exact existing error text in `Registry_io` and `Tool_io`. |
| **S8** | `fn` | `expert-cli` Internals/fn ("A tool that shells out to git states which calls it makes and why each is safe") | Before: git invocations were scattered across prose. After: enumerated strictly 5 read-only zero-shell `git -C <root>` calls (`rev-parse --git-dir`, `config user.email\|user.name`, `for-each-ref refs/tags`, `log --branches --diff-filter=A -- docs/quests/*/quest.json`, `log <refs> --no-merges --use-mailmap --numstat`) all running with `GIT_TERMINAL_PROMPT=0`, bounded timeout, and zero index/ref mutations. |
| **S9** | `names` | `expert-cli` Names ("one concept, one word, one spelling everywhere") | Before: `quest` (`started`/`canceled`) and `ticket` (`done`/`dismissed`) used past-tense `meta.event` while `red_ink` (`start`/`finish`/`cancel`) and `map` (`start`/`wave_pass`/`promote`/`cancel`) used present-tense SQLite edge verbs. After: normalized all `meta.event` values to past-tense domain facts (`started`, `finished`, `canceled`, `wave_passed`, `promoted`, `scoped`, `landed`, `done`, `dismissed`). |

---

## Unsettled Questions — Owner-Settled (2026-12-13)

All three questions below were settled by the owner on 2026-12-13 (`"lets take your recommendations, then land"`), locking Option A across Q1, Q2, and Q3:

1. **Q1 — Exit code class for transient `E_DB_BUSY` (`1` vs `3`):**
   - *Option A (least-committal shadow choice in adopted copy):* Exit `1` with distinct `error.code = "E_DB_BUSY"` — matches `bp3`'s existing `0/1/2` CLI convention across `db`, `repo`, `registry`, and `main.ml`; callers distinguish retryable vs corrupt via `error.code`.
   - *Option B:* Exit `3` for `E_DB_BUSY` — matches `esc3` / `esc3-ingest`'s 4-class `0/1/2/3` convention so subprocess wrappers retry strictly on exit code `3` without parsing JSON.
   - *What changes:* `Log_cli` exit code on SQLite `BUSY`/`LOCKED`, `help_log`, and `test/log.sh`.

2. **Q2 — Lower-bound `--since` committer-date buffer on `git log --numstat` for very large repos:**
   - *Option A (least-committal shadow choice in adopted copy):* Pass no `--since` and no `--until` to `git log`, filtering `[from_s, to_s]` purely on `%at` in OCaml (100% immune even to artificial backdated `GIT_COMMITTER_DATE` fixtures; fast for normal repos under 5s timeout).
   - *Option B:* Pass `--since=<from_s - 86400>` (24h committer-date safety buffer) on the commit `git log --numstat` call — since rebases/cherry-picks move `%ct` forward (`%ct >= %at`), this prevents full-history `--numstat` scans on 10,000+ commit repos without dropping rebased commits.
   - *What changes:* One flag passed to `git log --numstat` in `src/log/log_io.ml` and backdated-committer-date fixture expectations in `test/unit/test_log.ml`.

3. **Q3 — `meta.event` verb tense (`started|finished|canceled|wave_passed|promoted` vs raw SQLite edge names):**
   - *Option A (shadow choice S9 in adopted copy):* Normalized past-tense domain facts across all kinds (`quest`, `red_ink`, `map`, `ticket`) so `"started"` and `"canceled"` never have two spellings.
   - *Option B:* Emit raw SQLite column strings (`start`, `finish`, `cancel`, `wave_pass`, `promote`) verbatim for `red_ink` and `map` to match `bp3.sqlite` schemas 1:1.
   - *What changes:* `Log` SQLite-to-event mapping in `src/log/log_io.ml` and downstream `esc3` `plugins/ingest/bp3` match arms.
