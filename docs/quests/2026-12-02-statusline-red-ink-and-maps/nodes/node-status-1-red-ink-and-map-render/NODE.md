---
node: status.1
---

# status.1 - red-ink-and-map-render

TL;DR
Update `scripts/agy-statusline` to read strictly from `<git-common-dir>/bp3/session-to-statusline/<sid>.json` (**no legacy `bp3/sessions/` fallback**), accept map-only repos (`docs/maps/` without `docs/quests/`), verify `red-ink` working copies against `${s_desk:-$root}/$s_rpath` (with traversal guards) for both quests and maps, render parent-map breadcrumbs (`bp3: map:<m> > <quest> [...]`) for map-backed quest sessions, render live map progress bars (from `session-to-statusline` or `map/<slug>` worktree fallback) using `bp3 map r <m> --fast` (with older-binary fallback) behind a shared single-flight cache `cache/map-<key>.tsv` + pure-bash `map_ref_stamp`, and lock every case with deterministic fixtures in `test/agy-statusline.sh`.

## Acceptance gates

### Worked trace (design trace — fails today)

```text
# Today (v0.19.0):
# - scripts/agy-statusline:278 exits without bp3 output if docs/quests/ is missing
# - scripts/agy-statusline:438 reads $common_dir/bp3/sessions/${sid}.json
# - scripts/agy-statusline:452 checks only [ -f "$root/$s_rpath" ] (fails for draft desks!)
# - scripts/agy-statusline has no map renderer or map/<slug> branch fallback

# After status.1:
# 1. Draft-desk quest red-ink from master cwd:
session-to-statusline/sA.json = {target_kind:"quest", quest:"q1", mode:"red-ink",
                                  desk:"<draft-desk>", red_ink_path:"docs/quests/q1/QUEST.red-ink.md"}
NO_COLOR=1 scripts/agy-statusline (sid=sA, cwd=<repo>)
  -> "bp3: q1 [red-ink] | ctx 200k/1.0M (20%)"
# Deleting <draft-desk>/docs/quests/q1/QUEST.red-ink.md -> immediately "bp3: idle | ctx 200k/1.0M (20%)"

# 2. Map red-ink from master cwd:
session-to-statusline/sB.json = {target_kind:"map", map:"demo", mode:"red-ink",
                                  desk:"<draft-desk>", red_ink_path:"docs/maps/demo/map.red-ink.json"}
  -> "bp3: map:demo [red-ink] | ctx 200k/1.0M (20%)"

# 3. Map mode (bound session OR unbound map/demo worktree):
session-to-statusline/sC.json = {target_kind:"map", map:"demo", mode:"map"}
  -> calls bp3 map r demo --fast once, caches in <common_dir>/bp3/cache/map-<key>.tsv
  -> "bp3: map:demo [███░░░░░] 2/5 (40%) | W1: 1 active, 2 in-map | ctx 200k/1.0M (20%)"

# 4. Map-backed quest session:
session-to-statusline/sD.json = {target_kind:"quest", quest:"q1", map:"demo", mode:"induct"}
  -> "bp3: map:demo > q1 [████░░░░] 1/2 (50%) | 2-second (handed_off c1) | 4m | ctx 200k/1.0M (20%)"

# 5. Clean cut (no legacy fallback):
<common_dir>/bp3/sessions/sLegacy.json exists, session-to-statusline/sLegacy.json absent
  -> "bp3: idle | ctx 200k/1.0M (20%)"

# 6. 5-way concurrent cold map cache:
5 parallel scripts/agy-statusline processes on map:demo
  -> all 5 print identical map progress bar, counting PATH shim sees bp3 == 1, stderr == 0 bytes
```

### Goal block

```yaml
objective: >
  Make scripts/agy-statusline render per-session quest induct, quest/map draft-desk red-ink,
  cached map progress bars (plus map/<slug> fallback), and map:<m> > <quest> breadcrumbs
  strictly from <git-common-dir>/bp3/session-to-statusline/<sid>.json (no legacy fallback),
  preserving O(1) fork bounds and fail-open exit 0.
prove by:
  - bash test/agy-statusline.sh (migrated existing tests + new cases: legacy bp3/sessions/
    ignored -> idle; draft-desk quest red-ink & delete -> idle; map red-ink; map mode counts/bar/
    blocked/all-merged/landed->idle; map/<slug> worktree fallback; map:<m> > <quest> breadcrumb;
    map-only repo without docs/quests/; 5-way concurrent cold map cache bp3==1 & 0 stderr;
    older-bp3 --fast fallback for map r; existing 50-quest fork-count caps still green)
  - git grep -n 'bp3/sessions' -- src/ scripts/ test/ (returns 0 matches)
  - make check-full (all lint, shellcheck, OCaml unit tests, and bash fixture suites pass 100%)
done when: >
  Zero bp3/sessions/ references remain in src/, scripts/, or test/, all new and existing
  test/agy-statusline.sh cases pass deterministically, and make check-full passes 100%.
```

## Diagram

```text
stdin JSON (bounded 2s read, 0 forks)
       |
       v
single jq pass (cwd, sid, tx, ctx, now_ep) + single git rev-parse (root, common_dir, branch)
       |
       +-- neither docs/quests nor docs/maps exists --> print ctx only, exit 0
       v
resolve session target:
  if had_sid_input:
    1. read $common_dir/bp3/session-to-statusline/${sid}.json   (NO legacy sessions/ fallback)
       - red-ink: verify safe rel s_rpath & [ -f "${s_desk:-$root}/$s_rpath" ]
         -> quest: "bp3: <quest> [red-ink]"
         -> map:   "bp3: map:<m> [red-ink]"
       - map:     target_kind="map", map_slug=s_map, mode="map"
       - induct:  target_kind="quest", quest=s_quest, parent_map=s_map, mode="induct"
    2. else branch fallback: quest/* -> quest induct | map/* -> map mode
    3. else -> print_idle
  else (legacy session-less caller):
    branch (quest/* | map/*) -> local red-ink glob -> active QUEST.md -> idle
       |
       +--> [mode == "red-ink"] --> print "bp3: <quest | map:<m>> [red-ink] | ctx" (exit 0)
       |
       +--> [target_kind == "map"]
       |      check cache/map-<key>.tsv (TTL + pure-bash map_ref_stamp + single-flight lock)
       |      miss -> bp3 map r <m> --fast (fallback: bp3 map r <m>) -> single jq -> atomic cache write
       |      if map_status in (landed, canceled) -> print_idle
       |      print "bp3: map:<m> [bar] <done>/<total> (<pct>%) | <wave_detail> | ctx"
       |
       +--> [target_kind == "quest"]
              existing cached rollup-<key>.tsv path (bp3 q r <quest> --fast)
              label = "map:<parent_map> > <quest>" if parent_map else "<quest>"
              print "bp3: <label> [bar] <landed>/<total> (<pct>%) | <node> | <wall> | ctx"
```

## Pseudocode

```python
def safe_rel_path(p: str) -> bool:
    return bool(p) and not p.startswith("/") and ".." not in p.split("/")

def verify_red_ink(root: str, desk: str, rpath: str) -> bool:
    if not safe_rel_path(rpath):
        return False
    base = desk if (desk.startswith("/") and is_dir(desk)) else root
    return is_file(f"{base}/{rpath}")

def map_ref_stamp(common_dir: str, root: str, map_slug: str, quest_csv: str) -> str:
    """Pure-bash (0-fork) fingerprint invalidating immediately on map/quest ref or map.json edits."""
    parts: list[str] = []
    if is_file(f"{common_dir}/refs/heads/map/{map_slug}"):
        parts.append("mb=" + read_line(f"{common_dir}/refs/heads/map/{map_slug}"))
    map_json = f"{root}/docs/maps/{map_slug}/map.json"
    if is_file(map_json):
        parts.append(f"mj={len(read_file(map_json))}")
    for q in quest_csv.split(","):
        if q:
            parts.append(f"{q}:{quest_ref_stamp(q)}")
    return "|".join(parts) or "__NONE__"

def format_map_detail(
    total: int,
    done: int,
    landed: int,
    in_map: int,
    blocked: int,
    active: int,
    rtp: int,          # ready_to_promote
    ready: int,
    waves_rem: int,
) -> str:
    if total > 0 and done == total and in_map > 0:
        return f"{C_GRN}{in_map} in-map (release ready){C_RST}"
    if total > 0 and landed == total:
        return f"{C_GRN}landed{C_RST}"
    bits: list[str] = []
    if blocked > 0:
        bits.append(f"{C_RED}{blocked} blocked{C_RST}")
    if active > 0:
        bits.append(f"{C_YLW}{active} active{C_RST}")
    if rtp > 0:
        bits.append(f"{C_CYN}{rtp} to-merge{C_RST}")
    if in_map > 0:
        bits.append(f"{C_GRN}{in_map} in-map{C_RST}")
    if not bits and ready > 0:
        bits.append(f"{C_CYN}{ready} ready{C_RST}")
    if not bits:
        return f"{C_DIM}idle{C_RST}"
    prefix = "W1: " if waves_rem > 0 else ""
    return prefix + ", ".join(bits)
```

## Tables

### Node metadata

| Field | Value |
|---|---|
| Intent | Clean-cut `session-to-statusline/` lookup, draft-desk `red-ink` resolution, cached Map renderer, and `map:<m> > <quest>` breadcrumb in `scripts/agy-statusline` |
| Kind | `code` |
| Lane | `standard` |
| Output | Updated `scripts/agy-statusline` and `test/agy-statusline.sh` |
| Acceptance | Fails today (`agy-statusline` reads `bp3/sessions/`, lacks `desk` lookup and map renderer); passes when `test/agy-statusline.sh`, zero `bp3/sessions` grep, and `make check-full` pass green |
| Depends on | `map.1 - fast-map-read`, `hooks.1 - session-to-statusline` |

### Statusline rendering matrix

| Session state | Rendered line (`NO_COLOR=1`) |
|---|---|
| Quest `red-ink` (in-repo or draft desk) | `bp3: <quest> [red-ink] \| ctx ...` |
| Map `red-ink` (in-repo or draft desk) | `bp3: map:<m> [red-ink] \| ctx ...` |
| Map mid-wave (active + in-map) | `bp3: map:<m> [███░░░░░] 2/5 (40%) \| W1: 1 active, 2 in-map \| ctx ...` |
| Map with blocked quest | `bp3: map:<m> [███░░░░░] 2/5 (40%) \| W1: 1 blocked, 2 in-map \| ctx ...` |
| Map proposed/ready (0 active) | `bp3: map:<m> [░░░░░░░░] 0/5 (0%) \| W1: 3 ready \| ctx ...` |
| Map all quests merged into `map/<m>` | `bp3: map:<m> [████████] 5/5 (100%) \| 5 in-map (release ready) \| ctx ...` |
| Map `status: landed` or `canceled` | `bp3: idle \| ctx ...` |
| Map-backed quest (`--base map/<m>`) | `bp3: map:<m> > <quest> [████░░░░] 1/2 (50%) \| <node> (<state> c<N>) \| <wall> \| ctx ...` |
| Plain quest induct | `bp3: <quest> [████░░░░] 1/2 (50%) \| <node> (<state> c<N>) \| <wall> \| ctx ...` |
| Unbound session on `map/<m>` worktree | Same as Map mode for `<m>` |
| Legacy `bp3/sessions/<sid>.json` only | `bp3: idle \| ctx ...` (ignored, no fallback) |

## Prose

### Context and why

`scripts/agy-statusline` already achieved sub-50ms warm latency and `O(1)` subprocess bounds in `v0.16.0` using `acquire_lock`/`release_lock` single-flight mutexes and pure-bash ref-stamps. Extending it cleanly to `session-to-statusline/`, draft desks, and Maps reuses the exact same concurrency primitives:

- **Single `jq` pass over `session-to-statusline/<sid>.json`:** Reads `target_kind`, `quest`, `map`, `mode`, `desk`, `red_ink_path` in one `@tsv` call (0 extra forks compared to today).
- **Single `jq` pass over `bp3 map r <m> --fast`:** Extracts `r_ok`, `map_status`, `total` (`quests - icebox - canceled`), `done` (`landed + landed_in_map`), `landed`, `in_map`, `blocked`, `active`, `rtp`, `ready`, `waves_rem`, and comma-joined runnable quest slugs `quest_csv` for `map_ref_stamp` in one `jq` invocation.
- **Zero-fork `map_ref_stamp`:** Reuses `quest_ref_stamp` on the cached `quest_csv` slugs plus loose ref `$common_dir/refs/heads/map/$map_slug` and `map.json` byte length (`$(<"$root/docs/maps/$map_slug/map.json")`). When a quest transitions or merges into `map/<m>`, the stamp mismatches in 0ms and triggers a single-flight refresh; when idle, parallel `agy` terminals serve straight from `cache/map-<key>.tsv` with `bp3 == 0`!

### Edge cases

- **No legacy `bp3/sessions/` fallback:** `sfile="$common_dir/bp3/session-to-statusline/${sid}.json"` only. Migrate all fixtures in `test/agy-statusline.sh` to `bp3/session-to-statusline/` and add an explicit regression test proving a file planted in `bp3/sessions/<sid>.json` is ignored (`bp3: idle`). (Historical `docs/quests/2026-12-01-fast-statusline/demo/demo.sh` is an archived landed-quest artifact and stays untouched.)
- **Map-only repos:** Change line 278's guard from `[ ! -d "$root/docs/quests" ]` to `[ ! -d "$root/docs/quests" ] && [ ! -d "$root/docs/maps" ]`. In map mode, skip `scan_active_quests` (active quest multi-branch warnings apply to quest mode, not map orchestration where multiple wave quests intentionally run in parallel on separate quest desks!).
- **Path-traversal safety on `s_rpath` and `s_desk`:** Reject `s_rpath` starting with `/` or containing `..`; only honor `s_desk` when it starts with `/` and `[ -d "$s_desk" ]`.
- **Fail-open on `bp3 map r` error (e.g., draft-only map):** If `r_ok != 1`, print `bp3: map:<m> | ctx ...` and exit `0` — never fail non-zero (`agy` disables statusLine after 30 failures).
- **Older binary fallback:** If `bp3 map r "$map_slug" --fast` emits empty output or `"E_USAGE"`, fall back once to `bp3 map r "$map_slug"`.
- **Zero stderr on lock contention:** Reuse `acquire_lock` / `release_lock` verbatim (including `{ ...; } 2>/dev/null || true` and `[ -d "$ldir" ]` stale checks fixed in `v0.16.0`).

### Test split

- **Known cases:** Deterministic fixtures in `test/agy-statusline.sh` covering every row of the rendering matrix, legacy `bp3/sessions/` rejection, draft-desk create & delete, map-only repo, 5-way concurrent cold map cache (`bp3 == 1`, `0` stderr bytes), older-bp3 `--fast` fallback, plus existing 50-quest fork-count caps and bounded stdin timeout.
- **Property-based:** Omitted for `status.1` — `scripts/agy-statusline` is a pure Bash presentation wrapper over deterministic `bp3` JSON outputs and pure OCaml state already covered by QCheck2 laws in `hooks.1` and `test_map.ml`; shellcheck + deterministic fixture matrix + 5-way concurrency stress test cover the bash surface directly.
