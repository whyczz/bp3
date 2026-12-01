---
node: map.0
id: node-map-0-human-actor-kind
kind: code
lane: standard
depends_on: []
---

# map.0 - human-actor-kind

TL;DR
Add `--kind human-actor` (`Store.Human_actor`, `"human-actor"`) across `src/quest/{store,quest_spec,main}.ml`, `src/warden/warden.ml`, and `completions/_bp3`: same `approve`/`block`/`delete` lifecycle as `human-gate`, except `e approve` strictly requires `BP3_DECIDER=human` and refuses `BP3_DECIDER=human-approved-llm-yolo` with `E_HUMAN_REQUIRED`; Warden counts both `human-gate` and `human-actor` as `planned_gates` (`0` `human_steer`).

## Acceptance gates

### Design trace

1. Create node via `bp3 q demo c gate-av --kind human-actor` (or via `quest.json` `"kind": "human-actor"`).
2. `bp3 q demo n gate-av r` -> `kind: "human-actor"`, `state: "todo"`, `legal_edges: ["approve", "block", "delete"]`.
3. `BP3_DECIDER=human-approved-llm-yolo bp3 q demo n gate-av e approve --reason "yolo"` -> exits `1` with `E_HUMAN_REQUIRED` (state unchanged: `todo`).
4. `BP3_DECIDER=human bp3 q demo n gate-av e approve --reason "ran AV command"` -> exits `0`, `state: "landed"`, `fin: "node_fin"`.
5. `bp3 warden demo` -> surfaces `gate-av` in `planned_gates` with `0` `human_steer` findings.

### Runnable goal block

- **Objective:** `bp3 q` supports `--kind human-actor` (CLI and `quest.json` v1), strictly enforces `BP3_DECIDER=human` on `approve` (refusing `human-approved-llm-yolo` with `E_HUMAN_REQUIRED`), and Warden classifies `human-actor` as `planned_gates` (`0` `human_steer`).
- **Prove by:**
  - `make check` (`test_store.ml`, `test_quest_spec.ml`, `test_warden.ml`)
  - `bash test/g.sh` and `bash test/completion.sh`
- **Done when:** All unit, `g.sh`, and completion assertions for `human-actor` pass and `make check` exits `0`.

## Diagram

```text
  node kind: human-actor (todo)
      ├── BP3_DECIDER=human-approved-llm-yolo e approve ──► E_HUMAN_REQUIRED (stays todo!)
      ├── BP3_DECIDER unset e approve                   ──► E_HUMAN_REQUIRED (stays todo!)
      └── BP3_DECIDER=human e approve --reason "..."    ──► landed (Warden: planned_gates, 0 human_steer)
```

## Mechanism (Python pseudocode)

```python
NodeKind = Literal["code", "direct", "research", "explore", "human-gate", "human-actor"]

def approve_edge(kind: NodeKind, decider: Decider) -> Result:
    if kind == "human-gate":
        if decider not in ("human", "human-approved-llm-yolo"):
            return Err("E_HUMAN_REQUIRED")
        return Ok("landed")
    if kind == "human-actor":
        if decider != "human":              # strictly human only — never yolo!
            return Err("E_HUMAN_REQUIRED")
        return Ok("landed")
    return Err("E_ILLEGAL_EDGE")
```

## Tables

| Field | Value |
|---|---|
| Intent | Add `Human_actor` (`"human-actor"`) node kind enforced by OCaml engine & recognized by Warden `planned_gates` |
| Kind | `code` |
| Lane | `standard` |
| Output | `src/quest/{store,quest_spec,main}.ml`, `src/warden/warden.ml`, `completions/_bp3`, `test/unit/{test_store,test_quest_spec,test_warden}.ml`, `test/g.sh` |
| Acceptance | `make check`, `bash test/g.sh`, `bash test/completion.sh` green |
| Depends on | none |

## Context & edge cases

- **Why distinct from `human-gate`:** `human-gate` models reversible design/judgment calls an LLM can safely take under `/induct*-yolo` (`BP3_DECIDER=human-approved-llm-yolo`); `human-actor` models irreducible physical/AV/secret/money actions an LLM literally cannot execute.
- **Test split:** Known cases in `test_store.ml`, `test_quest_spec.ml`, `test_warden.ml`, and `test/g.sh` exhaustively test all 3 deciders (`agent`, `human-approved-llm-yolo`, `human`). Property-based tests omitted (exhaustive finite 3-decider domain).
- **Warden (`src/warden/warden.ml`):** Ensure every check for `node_kind = "human-gate"` (both `planned_gates` extraction and `human_steer` suppression) accepts `"human-actor"` identically.
