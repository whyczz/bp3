---
node: skills.1
id: node-skills-1-map-and-induct-map-shared-context
kind: code
lane: micro
status: proposed
depends_on:
  - map.1
---

# skills.1 - map-and-induct-map-shared-context

## TL;DR

Update `skills/map/SKILL.md` to document optional `shared_context` (`prose`, `diagrams[].lines`, `metadata`) for authoring and `ROADMAP.md` migration, update `skills/induct-map/SKILL.md` Step 5 to read `bp3 map r <slug>` once and inject non-null `map.shared_context` + `map.refs` into every parallel Wave 1 quest subagent brief (inherited automatically by `skills/induct-map-yolo/SKILL.md`), and lock both contracts in `test/skills.sh`.

## Acceptance gates

### Worked trace (design trace)

1. Owner runs `/map` to author a map or migrate `docs/ROADMAP.md`:
   - `skills/map/SKILL.md` instructs placing cross-cutting architecture prose, ASCII/Mermaid `diagrams[].lines`, and typed registries (`metadata`) into `shared_context` inside `docs/maps/<slug>/map.json` (instead of creating a duplicate `CONTEXT.md`), and keeping external long-form docs in `refs[]`.
2. Coordinator runs `/induct-map <slug>` (or `/induct-map-yolo <slug>`):
   - Step 5 runs `bp3 map r <slug>` once before fanning out wave quest subagents; when `.map.shared_context` is non-null, the coordinator includes `map.shared_context` (prose, diagrams, metadata) plus `map.refs` in each parallel quest subagent's brief so desks stay aligned on shared contracts.
3. Verification:
   - `./scripts/check-skills` exits `0`.
   - `bash test/skills.sh` passes including explicit assertions on `skills/map/SKILL.md` and `skills/induct-map/SKILL.md` `shared_context` contracts.
   - `make check-full` passes 100%.

### Goal block

- **objective:** Teach `/map` to author `shared_context` in `map.json` and `/induct-map` (plus `/induct-map-yolo`) to inject `map.shared_context` + `map.refs` into every parallel quest subagent brief, verified by skill checks and `make check-full`.
- **prove by:**
  - `./scripts/check-skills`
  - `bash test/skills.sh`
  - `make check-full`
- **done when:** Both skill files document the exact `shared_context` contract, `test/skills.sh` asserts them, `./scripts/check-skills` passes, and `make check-full` passes 100%.

## Diagram

```text
skills/map/SKILL.md                     skills/induct-map/SKILL.md
  │                                       │  (inherited by induct-map-yolo)
  ▼                                       ▼
Schema v1 + Field rules +               Step 5: bp3 map r <slug>
ROADMAP.md migration:                     │
  cross-cutting prose,                    └── if .map.shared_context != null:
  diagrams[].lines,                           inject prose, diagrams, metadata
  typed metadata tables                       + map.refs into every wave
  ──► map.json.shared_context                 quest subagent brief
```

## Pseudocode (Python)

```python
def build_wave_subagent_brief(map_rollup: dict[str, Any], quest_slug: str, desk: str) -> str:
    m = map_rollup["map"]
    sections = [f"Run quest {quest_slug} in desk {desk}."]
    if m.get("refs"):
        sections.append("Map refs: " + ", ".join(m["refs"]))
    sc = m.get("shared_context")
    if sc is not None:
        sections.append("Map shared_context (authoritative cross-track contracts):")
        sections.append(json_pretty(sc))          # prose + diagrams[].lines + metadata
    return "\n\n".join(sections)
```

## Fields

| Field | Value |
|---|---|
| Intent | Update `/map` and `/induct-map` skills for `shared_context` authoring and wave-brief injection, with `test/skills.sh` coverage |
| Kind | `code` |
| Lane | `micro` |
| Output | `skills/map/SKILL.md`, `skills/induct-map/SKILL.md`, `test/skills.sh` |
| Acceptance | `./scripts/check-skills`, `bash test/skills.sh`, `make check-full` |
| Depends on | `map.1` |

## Edge cases & prose

- **Core skill placement rule:** `map` and `induct-map` are `CORE_SKILLS` (never rendered repo-locally under `.agents/skills`, `.claude/skills`, or `.pi/skills`; `test/skills.sh` enforces this). Only edit `skills/map/SKILL.md` and `skills/induct-map/SKILL.md` in git; global installation happens via `bp3 skills install` / `bp3 release`.
- **`induct-map-yolo` inheritance:** `skills/induct-map-yolo/SKILL.md` explicitly delegates its numbered procedure to `skills/induct-map/SKILL.md`, so updating Step 5 in `skills/induct-map/SKILL.md` covers both interactive and unattended wave runs without duplicating prose.
- **Zero-shared-context maps:** When `.map.shared_context` is `null`, Step 5 still passes `map.context` and `map.refs` (if non-empty) without failing or emitting noise.
