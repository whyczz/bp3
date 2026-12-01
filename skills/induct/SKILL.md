---
name: induct
description: "Route /induct to one bp3 quest (induct-quest) or one wave of a bp3 quest map (induct-map)."
---

# Induct (router)

Scope: active in git repos with `backpack.toml` at root (or when explicitly invoked to bootstrap via `bp3 init-repo`); stay dormant in non-bp3 repos.

Dispatch `/induct [target]` without duplicating either procedure:

| Target | Route |
|---|---|
| `docs/maps/<target>/map.json` exists (or `<target>` omitted and `bp3 map r` resolves the sole `"active"` map) | load and follow `induct-map` (`skills/induct-map/SKILL.md`) |
| `docs/quests/<target>/` exists or `bp3 q r <target>` succeeds | load and follow `induct-quest` (`skills/induct-quest/SKILL.md`) |
| matches both, matches neither, or `<target>` omitted with 0 or >1 active maps | stop and ask the owner which quest or map to run (`bp3 map list`, `bp3 q r`) |

For unattended execution with no human present, use `induct-yolo`.
