# Quest Log — 2026-12-02-craft-chapter-and-specialist-graders

## Mode

`/induct-yolo` (`skills/induct-quest-yolo/SKILL.md`) in isolated quest desk
`/Users/whycz/.bp3/desks/bp3-3951d199/quests/2026-12-02-craft-chapter-and-specialist-graders`
on branch `quest/2026-12-02-craft-chapter-and-specialist-graders`.

## `human-approved-llm-yolo` Decisions

### `node-yap-1-code-writer-craft-and-fp-default` (`yap.1`, `human-gate`)

- **Decision:** Approved via `BP3_DECIDER=human-approved-llm-yolo` after filing
  cross-repo follow-up **Ticket `#26`** (`[bp3-yap-skills] Update /code-writer for context.json#chapters.craft and railway/FP defaults`).
- **Options considered:**
  1. Mutate the foreign repository `/Users/whycz/m/bp3-yap-skills/skills/code-writer/SKILL.md`
     directly during `bp3`'s unattended quest run.
  2. File a tracked follow-up ticket (`#26`) in `bp3.sqlite` specifying all
     required `/code-writer` changes (read `context.json#chapters.craft` first,
     default to railway `Result`/`Option` + functional pipelines + explicit
     exception matching when absent, retire stale `raise(Verdict)` and mutable
     `exp_state` OCaml snippets, verify with `make check`, and run `yap install`)
     as explicitly permitted by `yap.1`'s acceptance criteria.
- **Rationale:** Option 2 preserves single-repo desk isolation (never mutating a
  foreign repo outside its own branch/desk without owner presence) while meeting
  `yap.1`'s stated `done_when` contract and leaving a concrete tracked ticket
  for the companion repo.
- **Reversibility:** Fully reversible — the owner can apply the companion
  `/code-writer` update in `/Users/whycz/m/bp3-yap-skills` either before or
  after promoting this quest (`bp3 release`), then close Ticket `#26`.

## Non-Owner Execution Decisions

- **`roles.1` (Cycle 1 -> 2):** Fixed `[craft.applicative-json-decode]` in
  `src/quest/backpack.ml` and `[red-chair.missing-acceptance-tests]` in
  `test/unit/test_{metrics,warden,backpack}.ml` + `completions/{_bp3,bp3.bash}`
  + `test/completion.sh`; passed 3/3 unanimous `ship` on Cycle 2.
- **`hygiene.1` (Cycle 1 -> 2 -> 3):**
  - Cycle 1 -> 2: Hoisted shared `Json_decode.req_non_empty_string` and
    `Json_decode.string_list_field` (removing duplicated `assoc_opt` / helper
    copies across 4 parsers), propagated `Worktree.do_remove` in
    `do_land_draft`, hardened `Gitx.read_file_or` / `batch_query` /
    `commit_files_r` / `head_sha_r`, and switched commit prefix from
    `refactor(ocaml):` to `fix(ocaml):` with new unit tests so
    `scripts/red-first` passed (`red (ocaml)`).
  - Cycle 2 -> 3: Added pure `Worktree.finalize_land_draft` called with
    `release_record r false` so post-CAS cleanup failures preserve desk
    metadata and draft branch while returning `landed: true`, `released: false`,
    `branch_deleted: false`, and `--force` recovery guidance; hardened
    `Skills_io.read_file`; passed 3/3 unanimous `ship` on Cycle 3.
