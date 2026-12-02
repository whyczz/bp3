---
node: hooks.1
---

# hooks.1 - session-to-statusline

TL;DR
Replace the ad-hoc `bp3/sessions/<sid>.json` writer in `src/quest/hooks.ml` with a typed `session_to_statusline` record stored strictly at `<git-common-dir>/bp3/session-to-statusline/<sid>.json` (**no legacy `bp3/sessions/` fallback**), expand `plan_agy_hooks_merge` in `src/skills/skills.ml` so `agy` `PreToolUse`/`PostToolUse` hooks match `"run_command|write_file|edit_file"`, and capture draft-desk `red-ink` (`write_file`, `edit_file`, and compound `cd + cp` shell commands for both quests and maps), Map commands/edits, `--base map/<m>` parent-map preservation across subsequent `bp3 q` calls, map-only repos, and clean unlinks on full release / map desk release / draft desk land or release.

## Acceptance gates

### Worked trace (design trace — fails today)

```text
# Today (v0.19.0):
# - src/skills/skills.ml:185 sets matcher="run_command" only
# - src/quest/hooks.ml:374 writes <git-common-dir>/bp3/sessions/<sid>.json with "desk": null
# - src/quest/hooks.ml:223 ignores cp, bp3 map, desk prepare --map, --base map/<m>, desk land --draft

# After hooks.1:
# 1. agy write_file on draft-desk QUEST.red-ink.md (cwd = main repo):
stdin: {"conversationId":"s1","hookEventName":"PostToolUse","cwd":"<repo>",
        "toolCall":{"name":"write_file","args":{"Path":"<draft-desk>/docs/quests/q1/QUEST.red-ink.md"}}}
  -> writes <common_dir>/bp3/session-to-statusline/s1.json:
     {"session_id":"s1","target_kind":"quest","quest":"q1","map":null,"mode":"red-ink",
      "desk":"<canon(draft-desk)>","red_ink_path":"docs/quests/q1/QUEST.red-ink.md","updated_ts":...}

# 2. Compound cd + cp inside run_command:
stdin: {"conversationId":"s2","hookEventName":"PostToolUse","cwd":"<repo>",
        "toolCall":{"name":"run_command","args":{"CommandLine":"cd <draft-desk> && cp docs/quests/q1/QUEST.md docs/quests/q1/QUEST.red-ink.md"}}}
  -> writes <common_dir>/bp3/session-to-statusline/s2.json with exact desk=<canon(draft-desk)>

# 3. Map-backed quest desk + subsequent bp3 q command preserves map="demo":
stdin: ... CommandLine="bp3 harness desk prepare --quest q1 --base map/demo"
  -> writes {target_kind:"quest", quest:"q1", map:"demo", mode:"induct", ...}
stdin: ... CommandLine="bp3 q q1 n n1 e handoff --commit abc --reason ok"
  -> updates updated_ts while PRESERVING map:"demo" (same quest q1)

# 4. Map session + partial vs full release:
stdin: ... CommandLine="bp3 map wave demo"
  -> writes {target_kind:"map", quest:null, map:"demo", mode:"map", desk:null, red_ink_path:null}
stdin: ... CommandLine="BP3_DECIDER=human bp3 release --map demo --partial"
  -> keeps session-to-statusline/<sid>.json (map still active)
stdin: ... CommandLine="BP3_DECIDER=human bp3 release --map demo"
  -> unlinks session-to-statusline/<sid>.json

# 5. Cross-repo path rejected:
stdin: ... write_file Path="<other-repo>/docs/quests/q9/QUEST.red-ink.md" (cwd="<repo>")
  -> bp3_common_dir(other-repo) != bp3_common_dir(repo) -> NO write into <repo>'s session-to-statusline/
```

### Goal block

```yaml
objective: >
  Track quest induct, quest/map draft-desk red-ink (write_file/edit_file/cp), map sessions,
  and map-backed quest sessions in a typed session_to_statusline table at
  <git-common-dir>/bp3/session-to-statusline/<sid>.json (zero bp3/sessions/ fallback), and
  wire agy PreToolUse/PostToolUse hooks for run_command|write_file|edit_file.
prove by:
  - make check (test_hooks.ml unit cases + QCheck2 session_to_statusline JSON round-trip law;
    test_skills.ml asserting plan_agy_hooks_merge matcher == "run_command|write_file|edit_file")
  - bash test/hooks.sh (self, host, and map-only repos: write_file/edit_file/cp draft-desk red-ink,
    cross-repo desk rejection, map commands/edits, zero-arg bp3 map r sole-active resolution,
    --base map/<m> preservation across bp3 q, partial vs full release --map, desk land|release --draft,
    SessionStart 24h prune, and zero files under bp3/sessions/)
  - bash test/skills.sh (global ~/.gemini/config/hooks.json installs matcher "run_command|write_file|edit_file"
    idempotently while preserving custom hooks)
done when: >
  make check, test/hooks.sh, and test/skills.sh pass green and git grep 'bp3/sessions' src/ returns 0 hits.
```

## Diagram

```text
agy / claude / pi hook JSON (stdin)
       |
       +-- PreToolUse / PostToolUse (matcher: run_command|write_file|edit_file)
       |       |
       |       v
       |   extract_session_action(~gate_root, ~command, ~file_path)
       |       |-- file_path match (docs/quests/<q>/QUEST.{red-ink,2b-reviewed}.md,
       |       |                    docs/quests/<q>/quest.{red-ink,2b-reviewed}.json,
       |       |                    docs/maps/<m>/map.{red-ink,2b-reviewed}.json,
       |       |                    docs/maps/<m>/map.json)
       |       |     -> extract (target_kind, slug, mode, desk_opt, red_ink_path_opt)
       |       |-- shell segments (threading cur_dir across `cd <dir>`):
       |       |     - cp ... <dst>                    -> same path extractor against cur_dir
       |       |     - bp3 map r|read|wave|check|diagram [<m>]  -> map bind (sole active if omitted)
       |       |     - bp3 harness desk|d prepare --map <m>     -> map bind
       |       |     - bp3 harness desk|d prepare --quest <q> [--base map/<m>] -> quest bind (+map)
       |       |     - bp3 q <q> ... / bp3 q c|r <q>   -> quest bind (preserve existing map if same q)
       |       |     - bp3 release <q> (non-dry-run)   -> clear quest
       |       |     - bp3 release --map <m> (non-dry-run, non-partial) -> clear map
       |       |     - bp3 harness desk|d release --map <m>     -> clear map
       |       |     - bp3 harness desk|d land|release --draft <slug> -> clear red-ink matching drafts/<slug>
       |       v
       |   verify desk_opt belongs to same bp3_common_dir as gate_root (reject foreign repos!)
       |       v
       |   atomic write/unlink <common_dir>/bp3/session-to-statusline/<sanitized_sid>.json
       |
       +-- SessionStart
               v
           prune > 86400s entries in <common_dir>/bp3/session-to-statusline/
```

## Pseudocode

```python
@dataclass(frozen=True)
class SessionToStatusline:
    session_id: str
    target_kind: Literal["quest", "map"]
    quest: str | None
    map: str | None                     # active map (target_kind="map") OR parent map (quest off --base map/<m>)
    mode: Literal["induct", "red-ink", "map"]
    desk: str | None                    # canonical worktree root when outside gate_root, else None
    red_ink_path: str | None            # repo-relative working-copy path, verified at ${desk:-$root}/$red_ink_path
    updated_ts: int

type SessionAction = (
    Bind(
        target_kind: Literal["quest", "map"],
        quest: str | None,
        map: str | None,
        mode: Literal["induct", "red-ink", "map"],
        desk: str | None,
        red_ink_path: str | None,
    )
    | BindSoleActiveMap                 # bp3 map r|wave|check|diagram with omitted <slug>
    | ClearQuest(quest: str)
    | ClearMap(map: str)
    | ClearDraft(draft_slug: str)
)

def split_prefix_and_rel(raw_path: str, marker: str) -> tuple[str | None, str] | None:
    """Split '/abs/desk/docs/quests/q1/...' into (desk='/abs/desk', tail='q1/...')."""
    ...

def extract_path_action(file_path: str) -> SessionAction | None:
    # 1. docs/quests/<q>/{QUEST.red-ink.md, QUEST.2b-reviewed.md, quest.red-ink.json, quest.2b-reviewed.json}
    #    -> Bind(target_kind="quest", quest=q, map=None, mode="red-ink", desk=prefix, red_ink_path=rel)
    # 2. docs/maps/<m>/{map.red-ink.json, map.2b-reviewed.json}
    #    -> Bind(target_kind="map", quest=None, map=m, mode="red-ink", desk=prefix, red_ink_path=rel)
    # 3. docs/maps/<m>/map.json
    #    -> Bind(target_kind="map", quest=None, map=m, mode="map", desk=prefix, red_ink_path=None)
    ...

def extract_session_action(command: str, file_path: str, *, base_dir: str = "") -> SessionAction | None:
    if (act := extract_path_action(file_path)) is not None:
        return act
    cur_dir = base_dir
    last: SessionAction | None = None
    for seg in split_shell_segments(command):
        toks = drop_env_prefix(tokenize_segment(seg))
        if toks[:1] == ["cd"] and len(toks) >= 2:
            cur_dir = resolve_cd(cur_dir, toks[1])
            continue
        if is_cp_bin(toks[:1]):
            dst = last_non_flag_arg(toks[1:])
            full_dst = join_if_rel(cur_dir, dst)
            if (cp_act := extract_path_action(full_dst)) is not None and cp_act.mode == "red-ink":
                last = cp_act
            continue
        if (bp3_act := extract_bp3_action(toks)) is not None:
            last = bp3_act
    return last

def update_session_to_statusline(gate_root: str, sid: str, event: str, ...) -> None:
    if not (has_quests_dir(gate_root) or has_maps_dir(gate_root)):
        return
    bp3_common = bp3_common_dir_of(gate_root)        # None if not git repo
    sdir = f"{bp3_common}/session-to-statusline"      # NO legacy sessions/ fallback
    if event == "SessionStart":
        prune_stale_sessions(sdir, now, ttl_s=86400)
        return
    # On Bind:
    # - normalize desk: if desk == canon(gate_root) -> None;
    #   else require bp3_common_dir_of(desk) == Some(bp3_common) (reject foreign repo!)
    # - if Bind(target_kind="quest", quest=q, map=None):
    #   read existing sdir/<sid>.json; if existing.target_kind == "quest" and existing.quest == q:
    #     preserve existing.map!
    # - atomic write session_to_statusline_to_json(rec)
    # On ClearQuest / ClearMap / ClearDraft (PostToolUse, not is_failure, not has_refusal):
    # - unlink sdir/<sid>.json only when stored record matches target
```

## Tables

### Node metadata

| Field | Value |
|---|---|
| Intent | Clean-cut `session_to_statusline` persistence + `agy` matcher expansion + draft-desk `red-ink`, `cp`, map, and parent-map hooks |
| Kind | `code` |
| Lane | `standard` |
| Output | Updated `src/quest/hooks.ml`, `src/skills/skills.ml`, `test/unit/test_hooks.ml`, `test/unit/test_skills.ml`, `test/hooks.sh`, `test/skills.sh` |
| Acceptance | Fails today (`skills.ml` matcher is `"run_command"`, `hooks.ml` writes `bp3/sessions/` with `"desk": null` and ignores `cp`/maps); passes when `make check`, `test/hooks.sh`, and `test/skills.sh` pass green |
| Depends on | none |

### Command & path extraction cases

| Input (`command` or `file_path`) | Extracted `SessionAction` |
|---|---|
| `write_file`/`edit_file` `<draft>/docs/quests/q1/QUEST.red-ink.md` | `Bind(quest, q1, None, red-ink, <draft>, docs/quests/q1/QUEST.red-ink.md)` |
| `write_file`/`edit_file` `<draft>/docs/quests/q1/quest.red-ink.json` | `Bind(quest, q1, None, red-ink, <draft>, docs/quests/q1/quest.red-ink.json)` |
| `write_file`/`edit_file` `<draft>/docs/maps/m1/map.red-ink.json` | `Bind(map, None, m1, red-ink, <draft>, docs/maps/m1/map.red-ink.json)` |
| `write_file`/`edit_file` `docs/maps/m1/map.json` | `Bind(map, None, m1, map, None, None)` |
| `cd <draft> && cp docs/quests/q1/QUEST.md docs/quests/q1/QUEST.red-ink.md` | `Bind(quest, q1, None, red-ink, <draft>, docs/quests/q1/QUEST.red-ink.md)` |
| `cp -p a.md /abs/desk/docs/maps/m1/map.2b-reviewed.json` | `Bind(map, None, m1, red-ink, /abs/desk, docs/maps/m1/map.2b-reviewed.json)` |
| `bp3 map r m1` / `bp3 map wave --format json m1` / `bp3 map check m1` / `bp3 map diagram m1` | `Bind(map, None, m1, map, None, None)` |
| `bp3 map r` / `bp3 map wave` (no slug) | `BindSoleActiveMap` -> binds sole `"status": "active"` map under `docs/maps/` if strictly 1 exists |
| `bp3 map list` / `bp3 map ls` | `None` (listing maps does not bind a session) |
| `bp3 harness desk prepare --map m1` (or `harness d` / `worktree`) | `Bind(map, None, m1, map, None, None)` |
| `bp3 harness desk prepare --quest q1 --base map/m1` (or `--base=map/m1`) | `Bind(quest, q1, Some m1, induct, None, None)` |
| `bp3 q q1 n n1 e handoff ...` (after `--base map/m1`) | `Bind(quest, q1, None, induct, ...)` -> preserves existing `map = Some m1` on disk! |
| `bp3 release q1` (no `--dry-run`, `--commit`, `--map`) | `ClearQuest q1` (PostToolUse success) |
| `bp3 release --map m1` (no `--dry-run`, no `--partial`) | `ClearMap m1` (PostToolUse success) |
| `bp3 release --map m1 --partial` | `None` (`--partial` keeps `map/m1` active) |
| `bp3 harness desk release --map m1` (or `harness d` / `worktree`) | `ClearMap m1` (PostToolUse success) |
| `bp3 harness desk land --draft red-ink-q1` / `release --draft red-ink-q1` | `ClearDraft "red-ink-q1"` (unlinks if stored `mode = "red-ink"` and `desk` ends with `/drafts/red-ink-q1`) |
| `write_file` `<foreign-repo>/docs/quests/q9/QUEST.red-ink.md` | Rejected at persistence gate (`bp3_common_dir` mismatch) -> no write |

## Prose

### Context and why

Three separate defects caused `/red-ink` to vanish on `agy`, and none of `v0.17.0`'s Map commands were wired into `hooks.ml`:
1. `src/skills/skills.ml:185` set `PreToolUse` and `PostToolUse` matchers to `"run_command"` only, even though `agy` natively supports regex pipe matchers (`"run_command|write_file|edit_file"`, documented in `agy-customizations/docs/hooks.md:115`) and `hooks.ml:76-87` already had `file_path_of` for `Path`/`TargetFile`.
2. `hooks.ml:223-245` ignored `cp`, so duplicating `QUEST.md` to `QUEST.red-ink.md` via bash produced no session record either.
3. `/red-ink` works inside `~/.bp3/desks/<repo>/drafts/red-ink-<slug>` while `agy`'s `cwd` stays on `master`, yet `hooks.ml:518` hardcoded `("desk", `Null)`.

Naming this record `session_to_statusline` and its directory `<git-common-dir>/bp3/session-to-statusline/` avoids overloading the first-class `bp3 map` noun and cleanly distinguishes it from `hooks.ml:587`'s unrelated `type binding` (used for `bp3-run-registry.json`).

### Edge cases

- **No legacy `bp3/sessions/` fallback (owner rule):** `session_to_statusline_dir_of` maps strictly to `<bp3_common>/session-to-statusline`. Neither `hooks.ml` nor `test/hooks.sh` reads or writes `<bp3_common>/sessions/`.
- **`file_path_of` defensive args:** Support `Path`, `TargetFile`, `AbsolutePath`, `path` in `toolCall.args` (agy) and `file_path`, `path` in `tool_input` (Claude Code).
- **Same-repo desk check for `quest-sessions/<q>.jsonl` too:** When `write_file`/`edit_file` hits a draft desk's `QUEST.red-ink.md` or `QUEST.md`, `path_within_root` at `hooks.ml:528` currently checks only `gate_root`, missing draft-desk edits for Warden's `quest-sessions` log. Allowing same-`bp3_common_dir` worktree paths (while still rejecting foreign repos) keeps `quest-sessions` consistent too without any extra complexity.
- **No `bp3_map` dependency cycle:** `src/quest/dune` keeps `bp3_quest` independent of `bp3_map`. Resolving `BindSoleActiveMap` in `hooks.ml` uses a tiny ~12-line helper reading `docs/maps/*/map.json` via `Yojson.Safe.from_file` and checking `Util.get_str j "status" "" = "active"` (returning `Some slug` iff strictly 1 active map exists).
- **`bp3 release --map <m>` vs `bp3 release <q>`:** `extract_release_action` must skip `--bump <v>`, `--target <v>`, `--remote <v>`, `--reason <v>`, `--tag <v>`, `--format <v>` value tokens so none of those values are misread as a positional `<quest>`, and handle `--map <m>` / `--map=<m>` before positional quest parsing.
- **Re-entrant guard & fail-open:** `hooks.ml` continues to return `{"decision":"allow"}` on `agy` `PreToolUse` and `{}` on `agy` `PostToolUse` (never blocking `write_file`, `edit_file`, or `run_command`), and ignores `PostToolUseFailure` / refusal errors on `Session_clear_*`.

### Test split

- **Known cases:**
  - `test/unit/test_hooks.ml`: table-driven unit tests for `extract_session_action` (all quest/map/draft/cp/release/land cases above), `file_path_of` (`Path`/`TargetFile`/`AbsolutePath`/`file_path`), `session_to_statusline_to_json`/`of_json`, and `extract_quest_phase`.
  - `test/unit/test_skills.ml`: assert `plan_agy_hooks_merge` sets `PreToolUse[0].matcher == "run_command|write_file|edit_file"` and `PostToolUse[0].matcher == "run_command|write_file|edit_file"`.
  - `test/hooks.sh` + `test/skills.sh`: end-to-end fixtures on self, host, and map-only repos (including real git worktree draft desk, cross-repo rejection, parent-map preservation, partial vs full map release, draft land/release clear, 24h TTL prune, and asserting `bp3/sessions/` is never created).
- **Property-based:**
  - `law_session_to_statusline_json_round_trips` (QCheck2 in `test/unit/test_hooks.ml`): generated `session_to_statusline` records across `"quest" | "map"` target kinds, optional `quest`/`map`/`desk`/`red_ink_path`, and timestamps round-trip identically through `session_to_statusline_to_json` -> `Yojson.Safe.to_string` -> `Yojson.Safe.from_string` -> `session_to_statusline_of_json`.
  - Existing `law_sanitize_session_id_prevents_path_traversal` and `law_hook_merges_are_idempotent_and_preserve_custom_keys` remain green.
