---
node: map.1
id: node-map-1-shared-context-schema-and-render
kind: code
lane: standard
status: proposed
depends_on: []
---

# map.1 - shared-context-schema-and-render

## TL;DR

Add an optional, strictly validated `shared_context` (`prose`, `diagrams[]`, `metadata`) record to `Quest_map` in `src/map/quest_map.ml`, emit it in `bp3 map r|read` (JSON, table, and `--fast`) and `bp3 map diagram` (ASCII, Mermaid comments, JSON), update `docs/designs/map-spec-v1.md`, and prove every contract with OUnit2 + QCheck2 unit tests (`test/unit/test_map.ml`), E2E fixtures (`test/map.sh`), and `test/agy-statusline.sh`.

## Acceptance gates

### Worked trace (design trace)

1. Existing `map.json` without `shared_context`:
   - `bp3 map check` -> exit `0`, `errors: []`.
   - `bp3 map r` -> `.map.shared_context == null`; `--format table`, `diagram --format ascii`, and `diagram --format mermaid` outputs remain unchanged.
   - `bp3 map diagram --format json` -> `.shared_diagrams == []`, `.rollup.map.shared_context == null`.
2. `map.json` with `predictor`-shaped `shared_context` (`prose`, 2 indented ASCII `diagrams[].lines` including blank lines, `metadata` with `lifecycle`, `pipelines[]`, `datasets[]`):
   - `bp3 map check` -> exit `0`.
   - `bp3 map r --format json` and `bp3 map r --fast` -> identical `.map.shared_context` preserving verbatim line indentation and nested `metadata`.
   - `bp3 map r --format table` -> quest table followed by `shared_context:` with `prose`, each `[ascii] <title>` + indented verbatim lines, and concise `metadata` summary (`lifecycle: "alpha"`, `pipelines: [7 items]`, `datasets: [10 items]`).
   - `bp3 map diagram --format ascii` -> appends `shared_diagrams:` with `[ascii] <title>` + indented lines.
   - `bp3 map diagram --format mermaid` -> stays valid `graph LR` with `%% shared_diagram [ascii]: <title>` comments only.
   - `bp3 map diagram --format json` -> emits both top-level `.shared_diagrams` (length 2) and `.rollup.map.shared_context`.
3. Invalid `shared_context` variants (unknown key `"diagram"`, unknown diagram key `"body"`, `format: "svg"`, `metadata: []`, `title: ""`, `lines: []`, `lines: ["   "]`):
   - `bp3 map check` -> exit `1` with `error.code == "E_INVALID_SPEC"` naming the exact field error.
4. `Quest_map.rewrite_map_status_json ~new_status:Map_landed`:
   - Preserves `shared_context` JSON value identically (`Yojson.Safe.equal`).

### Goal block

- **objective:** Parse, strictly validate, serialize, and render optional `shared_context` in `bp3 map` across JSON, table, ASCII, Mermaid, and `--fast` modes without breaking backwards compatibility or `agy-statusline`.
- **prove by:**
  - `make check` (`test/unit/test_map.ml`: unit cases + QCheck2 round-trip property for `shared_context`, verbatim indentation/blank-line preservation, unknown-key/type rejections, `rewrite_map_status_json` preservation, and table/ASCII/Mermaid rendering)
  - `bash test/map.sh` (E2E fixtures covering valid `shared_context` across `check`, `r`, `r --fast`, `r --format table`, `diagram --format ascii|mermaid|json`, plus `E_INVALID_SPEC` refusal)
  - `bash test/agy-statusline.sh` (statusline fast map read stays green)
- **done when:** All unit, QCheck2, map E2E, and statusline checks pass with `docs/designs/map-spec-v1.md` updated to match.

## Diagram

```text
docs/maps/<slug>/map.json
         │
         ▼
Quest_map.parse_json
  ├── shared_context omitted | null  ──► None
  └── shared_context {prose?, diagrams?, metadata?}
         │  (strict key check on shared_context & diagrams[i];
         │   verbatim lines[]; open JSON object for metadata)
         ├── invalid ──► Error [...] ──► E_INVALID_SPEC (exit 1)
         └── valid   ──► Some shared_context
                             │
         ┌───────────────────┼────────────────────┬────────────────────┐
         ▼                   ▼                    ▼                    ▼
  bp3 map r (json/--fast)  bp3 map r (table)  diagram (ascii/mmd)  diagram (json)
  .map.shared_context      prose + diagrams   ascii: shared_       .shared_diagrams
  (verbatim JSON)          + 1-line metadata    diagrams section   + .rollup.map
                           key summaries      mmd: %% comments       .shared_context
```

## Pseudocode (Python)

```python
@dataclass(frozen=True)
class MapDiagram:
    title: str                                  # non-empty trimmed string
    format: Literal["ascii", "mermaid"]         # closed variant: Diagram_ascii | Diagram_mermaid
    lines: list[str]                            # non-empty, >= 1 non-ws line; verbatim indentation

@dataclass(frozen=True)
class SharedContext:
    prose: str                                  # optional, default ""
    diagrams: list[MapDiagram]                  # optional, default []
    metadata: dict[str, Any]                    # optional JSON object, default {}

ALLOWED_SC_KEYS = {"prose", "diagrams", "metadata"}
ALLOWED_DIAG_KEYS = {"title", "format", "lines"}

def parse_shared_context(root: dict[str, Any], errs: list[str]) -> SharedContext | None:
    raw = root.get("shared_context")
    if raw is None:
        return None
    if not isinstance(raw, dict):
        errs.append("shared_context must be an object or null")
        return None
    for k in raw:
        if k not in ALLOWED_SC_KEYS:
            errs.append(f"shared_context has unknown field: {k}")
    prose = parse_opt_trimmed_str(raw.get("prose"), "shared_context.prose", errs)
    diagrams = parse_diagrams(raw.get("diagrams"), errs)
    metadata = parse_opt_object(raw.get("metadata"), "shared_context.metadata", errs)
    return SharedContext(prose=prose, diagrams=diagrams, metadata=metadata)

def summarize_metadata_value(v: Any) -> str:
    if isinstance(v, list):
        return f"[{len(v)} items]"
    if isinstance(v, dict):
        return f"{{{len(v)} keys}}"
    return json_compact(v)                      # string/int/float/bool/null inline
```

## Fields

| Field | Value |
|---|---|
| Intent | Add typed `shared_context` schema, strict validation, JSON/table/diagram rendering, spec docs, and full unit + E2E tests |
| Kind | `code` |
| Lane | `standard` |
| Output | `src/map/quest_map.ml`, `src/map/quest_map_io.ml`, `docs/designs/map-spec-v1.md`, `test/unit/test_map.ml`, `test/map.sh` |
| Acceptance | `make check`, `bash test/map.sh`, `bash test/agy-statusline.sh` |
| Depends on | none |

## Edge cases & prose

- **Blank & indented lines in `diagrams[].lines`:** Do NOT trim elements or reject `""` inside `lines`; ASCII art depends on leading spaces and blank separator lines. Reject only non-string elements, empty arrays `[]`, or arrays containing exclusively whitespace lines.
- **Empty `shared_context: {}`:** Valid (`prose = ""`, `diagrams = []`, `metadata = []`). JSON emits `{"prose":"","diagrams":[],"metadata":{}}`; `render_table_rollup` skips printing an empty `shared_context:` header when all three are empty.
- **Mermaid safety:** `render_mermaid` never dumps raw ASCII boxes or raw nested Mermaid graphs into `graph LR`; it emits `%% shared_diagram [<format>]: <title>` comments only (sanitizing newlines if any).
- **Zero-diagram backwards compatibility:** When `shared_context` is `None` or `sc_diagrams = []`, `render_ascii` and `render_mermaid` emit byte-for-byte identical output to before.
- **Release status rewrite:** `Quest_map.rewrite_map_status_json` operates on the raw JSON `` `Assoc `` and touches only `"status"`, so `shared_context` survives `bp3 release --map` untouched; lock this with a unit test.
