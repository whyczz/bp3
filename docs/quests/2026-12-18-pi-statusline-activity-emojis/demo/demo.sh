#!/usr/bin/env bash
# Runnable sandbox demo for 2026-12-18-pi-statusline-activity-emojis.
# Never touches repo state or ~/.local/share/bp3/bp3.sqlite.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../../../.." && pwd)

echo "=== Demo: Verified Quest Activity Emojis in bp3 Pi Statusline ==="
echo "Repo root: $ROOT"

node --input-type=module - "$ROOT" <<'EOF'
import assert from "node:assert/strict";
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import { pathToFileURL } from "node:url";

const [root] = process.argv.slice(2);
const scratch = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "bp3-statusline-demo-")));
try {
  console.log(`Scratch dir: ${scratch}`);
  const fsm = await import(pathToFileURL(path.join(root, "extensions/bp3/fsm.ts")).href);
  const sl = await import(pathToFileURL(path.join(root, "extensions/bp3/statusline.ts")).href);

  const desk = {
    runId: "quest-zellij",
    quest: "2026-12-18-zellij-owns-tiling-and-tabs",
    path: path.join(scratch, "desk"),
    ref: "quest/2026-12-18-zellij-owns-tiling-and-tabs",
    isDraft: false,
  };
  const resolved = { desk, boundToCwd: false, activeQuestCount: 2 };

  const show = (label, actual, expected) => {
    console.log(`  [${label}] ${actual}`);
    assert.equal(actual, expected, `${label} mismatch`);
  };

  console.log("\n1) Happy path — all 6 verified emojis + (+N), map, red-ink, and landed+deleted ✅:");
  const makeSnap = (questJson, mapJson = null, redInkJson = null) =>
    fsm.parseFsmVerdicts(resolved, questJson, mapJson, redInkJson);

  const todoSnap = makeSnap(
    {
      ok: true,
      quest: "zellij-owns-tiling-and-tabs",
      state: "proposed",
      rollup: "active",
      ready: ["node"],
      nodes: [{ node: "node", kind: "code", state: "todo", cycle: 1, legal_edges: ["handoff"] }],
    },
    { ok: true, map: { id: "pi-native", status: "active" }, wave: 1 },
    { ok: true, target_slug: "pi-native", current_slice: "design", turns_in_slice: 2, breaker_state: "ok", finished: false, canceled: false },
  );
  show(
    "working ⏳",
    sl.renderStatusline(todoSnap, "osx-layouts", { busy: true }),
    "bp3(osx-layouts): ⏳ zellij-owns-tiling-and-tabs [node:todo] (+1) | map:pi-native w1 | red-ink:design(2)",
  );

  const gradingSnap = makeSnap({
    ok: true,
    quest: "zellij-owns-tiling-and-tabs",
    state: "proposed",
    rollup: "active",
    ready: [],
    nodes: [{ node: "node", kind: "code", state: "handed_off", cycle: 1, legal_edges: ["grade"] }],
  });
  show(
    "grading 🔍",
    sl.renderStatusline(gradingSnap, "osx-layouts"),
    "bp3(osx-layouts): 🔍 zellij-owns-tiling-and-tabs [node:handed_off] (+1)",
  );

  const fixingSnap = makeSnap({
    ok: true,
    quest: "zellij-owns-tiling-and-tabs",
    state: "proposed",
    rollup: "active",
    ready: ["node"],
    nodes: [{ node: "node", kind: "code", state: "todo", cycle: 2, legal_edges: ["handoff"] }],
  });
  show(
    "fixing 🔧",
    sl.renderStatusline(fixingSnap, "osx-layouts", { busy: false }),
    "bp3(osx-layouts): 🔧 zellij-owns-tiling-and-tabs [node:todo] (+1)",
  );

  const humanSnap = makeSnap({
    ok: true,
    quest: "zellij-owns-tiling-and-tabs",
    state: "proposed",
    rollup: "active",
    ready: ["gate"],
    nodes: [{ node: "gate", kind: "human-gate", state: "todo", cycle: 1, legal_edges: ["approve"] }],
  });
  show(
    "awaiting human 🟡",
    sl.renderStatusline(humanSnap, "osx-layouts"),
    "bp3(osx-layouts): 🟡 zellij-owns-tiling-and-tabs [gate:todo] (+1)",
  );

  const blockedSnap = makeSnap({
    ok: true,
    quest: "zellij-owns-tiling-and-tabs",
    state: "proposed",
    rollup: "active",
    ready: [],
    nodes: [{ node: "node", kind: "code", state: "blocked", cycle: 2, legal_edges: ["resume"] }],
  });
  show(
    "blocked 🛑",
    sl.renderStatusline(blockedSnap, "osx-layouts"),
    "bp3(osx-layouts): 🛑 zellij-owns-tiling-and-tabs [node:blocked] (+1)",
  );

  const finishedSnap = makeSnap({
    ok: true,
    quest: "zellij-owns-tiling-and-tabs",
    state: "proposed",
    rollup: "landed",
    ready: [],
    nodes: [
      { node: "n1", kind: "code", state: "landed", cycle: 1, legal_edges: [] },
      { node: "n2", kind: "code", state: "deleted", cycle: 1, legal_edges: [] },
    ],
  });
  show(
    "finished unlanded ✅ (landed + deleted)",
    sl.renderStatusline(finishedSnap, "osx-layouts"),
    "bp3(osx-layouts): ✅ zellij-owns-tiling-and-tabs [fin] (+1)",
  );

  console.log("\n2) Negative / refusal path — zero guessing without verified evidence:");
  show(
    "idle todo (no ⏳)",
    sl.renderStatusline(todoSnap, "osx-layouts", { busy: false }),
    "bp3(osx-layouts): zellij-owns-tiling-and-tabs [node:todo] (+1) | map:pi-native w1 | red-ink:design(2)",
  );
  const futureGateSnap = makeSnap({
    ok: true,
    quest: "zellij-owns-tiling-and-tabs",
    state: "proposed",
    rollup: "active",
    ready: ["n1"],
    nodes: [
      { node: "n1", kind: "code", state: "todo", cycle: 1, legal_edges: ["handoff"] },
      { node: "g1", kind: "human-gate", state: "todo", cycle: 1, legal_edges: ["approve"] },
    ],
  });
  show(
    "future human-gate (no 🟡)",
    sl.renderStatusline(futureGateSnap, "osx-layouts"),
    "bp3(osx-layouts): zellij-owns-tiling-and-tabs [n1:todo] (+1)",
  );
  show(
    "ask_question on code node (🟡 keeps [node:todo])",
    sl.renderStatusline(
      makeSnap({
        ok: true,
        quest: "zellij-owns-tiling-and-tabs",
        state: "proposed",
        rollup: "active",
        ready: ["node"],
        nodes: [{ node: "node", kind: "code", state: "todo", cycle: 1, legal_edges: ["handoff"] }],
      }),
      "osx-layouts",
      { busy: true, awaitingInput: true },
    ),
    "bp3(osx-layouts): 🟡 zellij-owns-tiling-and-tabs [node:todo] (+1)",
  );

  const landedSnap = makeSnap({
    ok: true,
    quest: "zellij-owns-tiling-and-tabs",
    state: "landed",
    rollup: "landed",
    ready: [],
    nodes: [{ node: "n1", kind: "code", state: "landed", cycle: 1, legal_edges: [] }],
  });
  show(
    "confirmed landing clears ✅ -> idle",
    sl.renderStatusline(landedSnap, "osx-layouts"),
    "bp3(osx-layouts): idle",
  );

  console.log("\n3) Narrow & ultra-narrow grapheme-safe compaction:");
  const datedSnap = makeSnap(
    {
      ok: true,
      quest: "2026-12-18-zellij-owns-tiling-and-tabs",
      state: "proposed",
      rollup: "active",
      ready: [],
      nodes: [{ node: "node", kind: "code", state: "handed_off", cycle: 1, legal_edges: ["grade"] }],
    },
    { ok: true, map: { id: "pi-native", status: "active" }, wave: 1 },
    { ok: true, target_slug: "pi-native", current_slice: "design", turns_in_slice: 2, breaker_state: "ok", finished: false, canceled: false },
  );
  for (const w of [90, 60, 40, 20, 10, 6, 0]) {
    const out = sl.renderStatusline(datedSnap, "osx-layouts", { maxWidth: w });
    const cols = sl.displayWidth(out);
    console.log(`  [maxWidth=${String(w).padStart(2)}] cols=${String(cols).padStart(2)} -> ${JSON.stringify(out)}`);
    assert.ok(cols <= w, `displayWidth ${cols} > ${w}`);
  }

  console.log("\nDEMO_OK");
} finally {
  fs.rmSync(scratch, { recursive: true, force: true });
}
EOF
