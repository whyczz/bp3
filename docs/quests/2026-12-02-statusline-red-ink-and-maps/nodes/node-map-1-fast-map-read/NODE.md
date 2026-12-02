---
node: map.1
---

# map.1 - fast-map-read

TL;DR
Add a read-only `--fast` flag to `bp3 map r|read [<slug>] [--branch <ref>] [--format json|table] [--fast]` in `src/map/quest_map_io.ml` that skips the repo-wide `version_ahead()` scan (`~skip_version_check:true`) and skips `Quest_map.check` glob-overlap DP and icebox file reads while keeping the `Quest_map.evaluate` rollup identical to default `bp3 map r`. Refuse `--fast` on all other `bp3 map` verbs (`list|ls|diagram|check|wave`) and duplicate `--fast` with `E_USAGE` (exit 2), and update `help_map`, `completions/_bp3`, `completions/bp3.bash`, `test/map.sh`, and `test/completion.sh`.

## Acceptance gates

### Worked trace (design trace — fails today)

```text
# Today (v0.19.0):
$ ./bin/bp3 map r demo --fast
{"ok":false,"error":{"code":"E_USAGE","message":"unknown flag in bp3 map r: --fast"}}   # exit 2

# After map.1 (fixture repo with map demo + promoted icebox + unrelated quest other stamped 99.0.0):
$ ./bin/bp3 map r demo
{"ok":true,"map":{"id":"demo",...},"quests":[...],"waves":[["q-human","q1","q2"],["q3"]],
 "warnings":[{"code":"W_ICEBOX_PROMOTED",...},{"code":"W_VERSION_AHEAD",...}],...}

$ ./bin/bp3 map r demo --fast
{"ok":true,"map":{"id":"demo",...},"quests":[...],"waves":[["q-human","q1","q2"],["q3"]],
 "warnings":[],...}   # identical rollup fields, 0 repo-wide scans, 0 glob-overlap DP

$ ./bin/bp3 map r demo --fast --fast       -> E_USAGE (exit 2)
$ ./bin/bp3 map check demo --fast          -> E_USAGE (exit 2)
$ ./bin/bp3 map wave demo --fast           -> E_USAGE (exit 2)
$ ./bin/bp3 map diagram demo --fast        -> E_USAGE (exit 2)
$ ./bin/bp3 map list --fast                -> E_USAGE (exit 2)
```

### Goal block

```yaml
objective: >
  Add read-only --fast to bp3 map r|read so statusline callers fetch live map rollups in O(map)
  without triggering repo-wide version_ahead() ledger scans or Quest_map.check glob-overlap DP,
  while keeping default bp3 map r unchanged and refusing --fast on other bp3 map verbs.
prove by:
  - make check (dune build src/quest/main.exe + dune test green)
  - bash test/map.sh (fixture with promoted icebox warning + unrelated 99.0.0 quest ledger line:
    default bp3 map r emits W_ICEBOX_PROMOTED and W_VERSION_AHEAD; bp3 map r --fast emits matching
    map/quests/waves/ready/in_flight/ready_to_promote/landed_in_map/landed/canceled/starved/icebox
    with warnings == [] and no W_VERSION_AHEAD; bp3 map r --format table --fast works; duplicate
    --fast and bp3 map check|wave|diagram|list --fast exit 2 with E_USAGE)
  - bash test/completion.sh (bash and zsh include --fast for bp3 map r|read and omit --fast for bp3 map check)
done when: >
  make check, test/map.sh, and test/completion.sh all pass green with the new --fast parity,
  warning-skip, E_USAGE refusal, and completion assertions.
```

## Diagram

```text
bp3 map r|read [<slug>] [--branch <ref>] [--format json|table] [--fast]
       |
       v
parse_target_flags (~allow_fast:true)
       |-- duplicate --fast OR --fast on check|wave|diagram|list --> E_USAGE (exit 2)
       v
resolve_map + resolve_map_branch
       |
       v
collect_facts (~fast)
       |-- fast=false: quest ledgers + icebox disk reads (missing/promoted)
       |-- fast=true : quest ledgers only (skip icebox disk reads)
       v
Quest_map.evaluate spec facts  (identical ev in both modes)
       |
       +-- fast=false -> Quest_map.check spec facts -> Render.print_verdict ~skip_version_check:false
       +-- fast=true  -> empty check_result (warnings=[]) -> Render.print_verdict ~skip_version_check:true
```

## Pseudocode

```python
@dataclass(frozen=True)
class TargetFlags:
    slug: str | None
    branch: str | None
    fmt: str
    fast: bool          # only legal when allow_fast=True (bp3 map r|read)

def parse_target_flags(
    args: list[str],
    *,
    allowed_fmts: list[str],
    default_fmt: str,
    cmd: str,
    allow_fast: bool = False,
) -> TargetFlags:
    slug = branch = None
    fmt, fmt_set, fast = default_fmt, False, False
    i = 0
    while i < len(args):
        tok = args[i]
        if tok == "--fast":
            if not allow_fast:
                usage(f"--fast is only supported on bp3 map r|read (not {cmd})")
            if fast:
                usage("duplicate flag --fast")
            fast = True
            i += 1
        elif tok == "--format":
            ... # existing validation
        elif tok == "--branch":
            ... # existing validation
        elif tok.startswith("-"):
            usage(f"unknown flag in bp3 map {cmd}: {tok}")
        else:
            ... # existing single positional slug
    return TargetFlags(slug=slug, branch=branch, fmt=fmt, fast=fast)

def load_and_evaluate(root: str, slug_opt: str | None, branch_opt: str | None, *, fast: bool = False):
    lm = resolve_map(root, slug_opt)
    map_branch = resolve_map_branch(lm.lm_slug, branch_opt)
    facts = collect_facts(root, lm.lm_spec, map_branch, fast=fast)  # fast skips icebox file reads
    ev = evaluate(lm.lm_spec, facts)
    if fast:
        ck = CheckResult(ck_ok=True, ck_errors=[], ck_warnings=[], ck_waves=ev.ev_waves)
    else:
        ck = check(lm.lm_spec, facts)                               # glob-overlap DP + ref/icebox checks
    return (lm, facts, ev, ck)

def do_read(args: list[str]) -> int:
    f = parse_target_flags(args, allowed_fmts=["json", "table"], default_fmt="json", cmd="r", allow_fast=True)
    lm, _, ev, ck = load_and_evaluate(current_root(), f.slug, f.branch, fast=f.fast)
    if f.fmt == "table":
        print(render_table_rollup(ev))
    else:
        Render.print_verdict(rollup_json(lm.lm_path, ev, ck), fmt="json", skip_version_check=f.fast)
    return 0
```

## Tables

### Node metadata

| Field | Value |
|---|---|
| Intent | Add read-only `--fast` to `bp3 map r\|read` skipping `version_ahead()` and `Quest_map.check` DP/icebox reads, plus completions and tests |
| Kind | `code` |
| Lane | `standard` |
| Output | Updated `src/map/quest_map_io.ml`, `completions/_bp3`, `completions/bp3.bash`, `test/map.sh`, `test/completion.sh` |
| Acceptance | Fails today (`E_USAGE: unknown flag in bp3 map r: --fast`); passes when `make check`, `test/map.sh`, and `test/completion.sh` pass green |
| Depends on | none |

### Cases

| Case | Expected outcome |
|---|---|
| `bp3 map r <slug> --fast` (JSON) | Exit `0`; all rollup fields match default `bp3 map r <slug>`; `.warnings == []`; no `W_VERSION_AHEAD` even when an unrelated quest carries `bp3_version: "99.0.0"` |
| `bp3 map read --fast` (auto-selected sole active map) | Exit `0`; resolves sole active map identically to `bp3 map read` |
| `bp3 map r <slug> --format table --fast` | Exit `0`; prints identical table rollup |
| `bp3 map r <slug> --fast --fast` | Exit `2`, `error.code == "E_USAGE"` |
| `bp3 map check\|wave\|diagram\|list --fast` | Exit `2`, `error.code == "E_USAGE"` |
| `bp3 map r ""` completion (bash & zsh) | Includes `--fast` alongside `--branch`, `--format` |
| `bp3 map check ""` completion (bash & zsh) | Omits `--fast` |

## Prose

### Context and why

`src/map/quest_map_io.ml:386-393` currently handles `bp3 map r|read` by calling `load_and_evaluate` (which unconditionally runs `Quest_map.check` — including `O(quests^2 * globs^2)` 3D dynamic programming `globs_overlap`/`seg_overlap` and reading every `docs/icebox/*.md` file) and then `Render.print_verdict ~fmt:"json"` without `~skip_version_check:true` (which scans every quest ledger in the repo's git history via `Store.version_ahead ()`).

That matches the exact bottleneck `v0.16.0` solved for `bp3 q r --fast`: statusbar polling needs live map state (`map.status`, `quests`, `waves`, `ready`, `in_flight`, `ready_to_promote`, `landed_in_map`, `landed`, `canceled`, `starved`) and never needs glob-overlap linting or repo-wide version warnings. Keeping `--fast` strictly opt-in on `bp3 map r|read` preserves 100% backwards compatibility for humans and CI calling `bp3 map r`, `bp3 map check`, and `bp3 map wave`.

### Edge cases

- **Optional parameters stay backwards-compatible for other callers:** `src/quest/release_io.ml` calls `Quest_map_io.load_and_evaluate`. Giving `load_and_evaluate` and `collect_facts` an optional `?(fast = false)` parameter ensures zero breakage for `release_io.ml` or any existing caller.
- **No schema divergence:** Passing an empty `check_result` (`ck_warnings = []`) into `Quest_map.rollup_json` ensures every JSON key (`ok`, `map`, `tracks`, `quests`, `waves`, `ready`, `in_flight`, `ready_to_promote`, `landed_in_map`, `landed`, `canceled`, `starved`, `icebox`, `warnings`) remains present and identically typed.
- **Completion bijection (`test/completion.sh`):** `_bp3_flags` already contains `--fast` (from `v0.16.0`). Splitting `r|read` from `diagram|check|wave` in `completions/_bp3` (line 140) and `completions/bp3.bash` (line 144) adds `--fast` to `bp3 map r|read` without suggesting it for `bp3 map check|wave|diagram`.

### Test split

- **Known cases:** Deterministic fixture tests in `test/map.sh` (parity with default `bp3 map r`, planted `99.0.0` `W_VERSION_AHEAD` + `W_ICEBOX_PROMOTED` skip proof, table format, duplicate `--fast` and non-read verb `E_USAGE` refusals) + bash/zsh completion traces in `test/completion.sh`.
- **Property-based:** Omitted for `map.1` — `--fast` is a single boolean flag on existing pure `Quest_map.evaluate` (whose laws are already tested in `test/unit/test_map.ml`); the behavioral contract is exact parity on `Quest_map.evaluate` + absence of `W_VERSION_AHEAD`/`Quest_map.check` diagnostics, which the fixture proves directly.
