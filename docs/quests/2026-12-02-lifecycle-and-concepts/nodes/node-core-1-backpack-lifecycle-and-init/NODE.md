---
node: core.1
---

# core.1 - backpack-lifecycle-and-init

## TL;DR

Add required explicit `lifecycle` (`alpha | beta | prod`) and optional `lifecycle_note` to `Backpack` (`backpack.json`), require `--lifecycle alpha|beta|prod` when `bp3 init-repo` creates a manifest, surface both in `bp3 config`, dogfood `"lifecycle": "alpha"` in `bp3`'s own `backpack.json`, and update completions and synthetic test manifests.

## Acceptance gates

Design trace:

```text
$ bp3 init-repo                                    # fresh repo -> exit 2, E_USAGE (--lifecycle required)
$ bp3 init-repo --lifecycle alpha                  # -> exit 0, creates backpack.json (<= 15 lines) with "lifecycle": "alpha"
$ bp3 init-repo                                    # second run with valid backpack.json -> exit 0, manifest_created: false, unchanged
$ bp3 config | jq '.repo_config.lifecycle'         # -> "alpha"
$ printf '{"version":1,"repo":"x"}\n' > backpack.json && bp3 config  # -> exit 1, E_INVALID_CONFIG ("missing required key: lifecycle")
```

Runnable goal block:
- **objective:** Make explicit repo lifecycle mandatory in `backpack.json` and `bp3 init-repo` with zero implicit defaults.
- **prove by:** `make check-full`; `dune test` (`test_backpack.ml` covers `alpha|beta|prod` parsing, missing `lifecycle` rejection, `lifecycle_note`, and `<= 15`-line QCheck2 round-trip); `./test/install.sh`; `./test/config.sh`; `./test/completion.sh`.
- **done when:** `make check-full` exits `0`, `bp3`'s `backpack.json` declares `"lifecycle": "alpha"` in `<= 15` lines, and both `Backpack.parse` and `bp3 init-repo` refuse missing lifecycle with zero silent defaults.

## Diagram

```text
bp3 init-repo [--lifecycle alpha|beta|prod] [--lifecycle-note "..."]
   |
   +-- backpack.json exists?
   |     +-- yes -> Backpack.load_opt (must have valid lifecycle) -> idempotent ok
   |     +-- no  -> --lifecycle present?
   |                  +-- no  -> exit 2 (E_USAGE, zero silent default)
   |                  +-- yes -> render backpack.json (<=15 lines) -> ok
   |
backpack.json -> Backpack.parse -> Ok { version=1; repo; lifecycle; lifecycle_note; ... }
                                -> Error "missing required key: lifecycle" -> E_INVALID_CONFIG
```

## Pseudocode

```python
Lifecycle = Literal["alpha", "beta", "prod"]

@dataclass(frozen=True)
class BackpackConfig:
    version: int
    repo: str
    lifecycle: Lifecycle                  # required; never defaulted
    lifecycle_note: str | None = None     # optional 1-line cost-of-change note
    grade_gate: str | None = None
    warden_grade_wall_s: int | None = None
    release_target: str | None = None

def parse_backpack(text: str) -> BackpackConfig | Error:
    # parse version, repo, lifecycle, lifecycle_note + grade/warden/release from JSON
    if lifecycle is None:
        return Error("missing required key: lifecycle")
    if lifecycle not in ("alpha", "beta", "prod"):
        return Error(f"invalid lifecycle {lifecycle!r} (expected alpha|beta|prod)")
    return BackpackConfig(...)

def init_repo(lifecycle: Lifecycle | None, lifecycle_note: str | None) -> Verdict:
    if exists("backpack.json"):
        validate_existing("backpack.json")   # E_INVALID_CONFIG if missing lifecycle
        return ensure_plans_and_register(manifest_created=False)
    if lifecycle is None:
        raise UsageError("--lifecycle alpha|beta|prod is required when creating backpack.json")
    write_file("backpack.json", render(default_config(repo, target, lifecycle, lifecycle_note)))
    return ensure_plans_and_register(manifest_created=True)
```

## Tables

| Field | Value |
|---|---|
| Intent | Require explicit `lifecycle` in `backpack.json` and `bp3 init-repo`, surface in `bp3 config`, dogfood in `bp3`. |
| Kind | `code` |
| Lane | `standard` |
| Output | `src/quest/backpack.ml`, `src/quest/main.ml`, `src/quest/config.ml`, `src/quest/names.ml`, `backpack.json`, `completions/{_bp3,bp3.bash}`, `test/unit/test_backpack.ml`, updated fixture manifests |
| Acceptance | `make check-full` exits 0; missing `lifecycle` fails `E_INVALID_CONFIG`; `bp3 init-repo` create without `--lifecycle` fails `E_USAGE`. |
| Depends on | `manifest.1 - backpack-json-migration` |

## Prose

- **Explicit over implicit (owner 2026-12-02):** Never fabricate a default lifecycle when creating or parsing `backpack.json`. If an existing `backpack.json` lacks `lifecycle`, `Backpack.parse` fails loud with `E_INVALID_CONFIG` naming `missing required key: lifecycle`.
- **Line cap:** `test_backpack.ml` enforces `Backpack.render cfg <= 15` lines via QCheck2; adding `"lifecycle"` (and optional `"lifecycle_note"`) at the top level keeps `bp3`'s own `backpack.json` `<= 15` lines.
- **Fixture updates:** Existing shell/unit test fixtures that plant synthetic `backpack.json` files (`test/unit/test_backpack.ml`, `test/map.sh`, `test/release-door.sh`, `test/g.sh`, `test/receipt.sh`, `test/warden.sh`, `test/install.sh`, `test/hooks.sh`, `test/config.sh`, `test/release-sync.sh`) are updated to include explicit `"lifecycle": "alpha"` (or `--lifecycle alpha` in `test/install.sh`), plus new negative assertions proving missing `lifecycle` fails cleanly.
- **Completions & flags:** Add `Names.flag_lifecycle = "--lifecycle"` and `Names.flag_lifecycle_note = "--lifecycle-note"` and wire `--lifecycle` (`alpha|beta|prod`) into `completions/_bp3` and `completions/bp3.bash` for `bp3 init-repo`.
