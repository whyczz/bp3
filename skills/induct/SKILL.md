---
name: induct
description: "Route /induct to unattended single-quest execution (induct-quest) or one unattended wave of a bp3 quest map (induct-map) by default."
---

# Induct (router)

Scope: active in git repos with `backpack.json` at root (or when explicitly invoked to bootstrap via `bp3 init-repo`); stay dormant in non-bp3 repos.

Dispatch `/induct [target] [budget]` without duplicating either procedure (unattended no-human rails are the default):

| Target | Route |
|---|---|
| `docs/maps/<target>/map.json` exists (or `<target>` omitted and `bp3 map r` resolves the sole `"active"` map) | load and follow `induct-map` (`skills/induct-map/SKILL.md`) |
| `docs/quests/<target>/` exists or `bp3 q r <target>` succeeds | load and follow `induct-quest` (`skills/induct-quest/SKILL.md`) |
| matches both, matches neither, or `<target>` omitted with 0 or >1 active maps | stop and ask the owner which quest or map to run (`bp3 map list`, `bp3 q r`) |

For interactive execution with human confirmation pauses, use `induct-human-in-loop` (`skills/induct-human-in-loop/SKILL.md`).
