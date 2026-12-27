---
name: induct
description: "Route /induct to unattended single-quest execution (induct-quest) or all remaining waves of a bp3 map (induct-map) by default."
---

# Induct (router)

Scope: active in git repos with `backpack.json` at root (or when explicitly invoked to bootstrap via `bp3 init-repo`); stay dormant in non-bp3 repos.

Dispatch `/induct [target] [budget] [--one-wave] [--skip-verify --reason "<text>"]`: unattended no-human rails are the default.
Required owner decisions still pause the run. Parse flags separately from
the target and budget. Both named and sole active maps run **all remaining waves**
by default. Forward `--one-wave` to `induct-map` only when requested; reject it
for a single quest. Forward `--skip-verify --reason "<text>"` to `induct-map`
only when explicitly invoked by the owner on a **named** map with a nonblank
`--reason` (reject missing/blank `--reason`, omitted map target, single-quest
targets, or autonomous self-invocation; never inherit across restarts or
release). Preserve the original budget and single-quest behavior.

| Target | Route |
|---|---|
| `docs/maps/<target>/map.json` exists (or `<target>` omitted and `bp3 map r` resolves the sole `"active"` map) | load and follow `induct-map` (`skills/induct-map/SKILL.md`) |
| `docs/quests/<target>/` exists or `bp3 q r <target>` succeeds | load and follow `induct-quest` (`skills/induct-quest/SKILL.md`) |
| matches both, matches neither, or `<target>` omitted with 0 or >1 active maps | stop and ask the owner which quest or map to run (`bp3 map list`, `bp3 q r`) |

For interactive execution with human confirmation pauses, use `induct-human-in-loop` (`skills/induct-human-in-loop/SKILL.md`).

## Optional scoped author (explicit opt-in via this router only)

Direct `/induct-quest` stays inline. For `/induct` with a scoped author request, give the quest coordinator only this author-step option (on a map, forward it to the relevant quest coordinator). Never start a second induction loop, concurrent author or background writer.

- **Select:** one ready code node in the coordinator's clean, exclusive registered map quest desk. Require a reviewed dispatch ancestor, unchanged Books and one regular tracked text target listed literally in both node output and exclusive map owns. Keep mandatory acceptance and pinned checks intact. Optionally pull a relevant example via `bp3 code list --quest Q --node N --kind testing` then `bp3 code show ID --quest Q --node N`. Advice is neither stack permission nor proof. Include only requested relevant details in the instruction.
- **Supported Pi example:** only if the installed `bp3_subagent` advertises `writer` and isolation is verified (fresh tool-less leaf, no MCP, extensions, skills or context files), substitute actual values in `{"action":"run","tasks":[{"mode":"leaf","cwd":"/registered/desk","prompt":"Tighten the upper bound and preserve zero","writer":{"quest":"Q","node":"N","base":"FULL_CLEAN_HEAD","path":"src/limit.ts"}}]}`. No tools, session, checkpoint or grader fields. The parent supplies source, intent and required evidence in a complete ≤64 KiB packet. Expect `transfer=packet` with reason; count `inherited` only with a trusted isolated frozen author checkpoint, verified fork witness and digest. No production producer assumed.
- **Inline example:** old extension, unsupported scope, oversized packet or unavailable isolation before dispatch → report `inline` and why, use the scoped facts locally without sending a writer task. AGY without verified isolated fork stays inline; `--continue` and `--conversation` are not forks.
- **Return:** compare session, binding, transfer evidence, before/after hashes, actual unstaged diff and intended edit; verify unchanged HEAD, index and all other files. A refused binding, busy desk, failed or uncertain delegation or unexpected diff stops handoff: preserve evidence, reconcile before continuing, never retry inline or reset automatically. Only the coordinator resumes normal verification, clean commit and handoff under `induct-quest`. Never pass the packet, witness or author conclusions to graders.
