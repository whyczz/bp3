---
name: induct-yolo
description: "Route /induct-yolo to unattended single-quest execution (induct-quest-yolo) or one unattended wave of a bp3 quest map (induct-map-yolo)."
---

# Induct, no human (router)

Scope: active in git repos with `backpack.toml` at root (or when explicitly invoked to bootstrap via `bp3 init-repo`); stay dormant in non-bp3 repos.

Dispatch `/induct-yolo [target] [budget]` without duplicating either procedure:

| Target | Route |
|---|---|
| `docs/maps/<target>/map.json` exists (or `<target>` omitted and `bp3 map r` resolves the sole `"active"` map) | load and follow `induct-map-yolo` (`skills/induct-map-yolo/SKILL.md`) |
| `docs/quests/<target>/` exists or `bp3 q r <target>` succeeds | load and follow `induct-quest-yolo` (`skills/induct-quest-yolo/SKILL.md`) |
| matches both, matches neither, or `<target>` omitted with 0 or >1 active maps | stop and ask the owner which quest or map to run (`bp3 map list`, `bp3 q r`) |

For interactive execution with a human present, use `induct`.
