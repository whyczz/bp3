#!/usr/bin/env bash
# Pi extension TypeScript unit tests (Node native --test runner, zero npm deps).
# When BP3_PI_EXT_VERIFY_DIR is set, also imports every entrypoint declared in
# that installed directory's package.json and asserts a default function export.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

shopt -s nullglob
tests=(extensions/bp3/test/*.test.ts)
if [ ${#tests[@]} -eq 0 ]; then
  echo "pi-ext: FAIL no extensions/bp3/test/*.test.ts files found" >&2
  exit 1
fi

# The writer test creates its own map, ledger and worktrees with this build.
# No fallback to the installed bp3 or the operator's database.
writer_bin="$root/_build/default/src/quest/main.exe"
[ -x "$writer_bin" ] || { echo 'pi-ext: build src/quest/main.exe first' >&2; exit 1; }
BP3_WRITER_TEST_BIN="$writer_bin" node --test "${tests[@]}"

if [ -n "${BP3_PI_EXT_VERIFY_DIR:-}" ]; then
  node --input-type=module -e '
    import fs from "node:fs";
    import path from "node:path";
    import { pathToFileURL } from "node:url";
    const dir = process.env.BP3_PI_EXT_VERIFY_DIR;
    const pkg = JSON.parse(fs.readFileSync(path.join(dir, "package.json"), "utf8"));
    const entries = pkg.pi?.extensions ?? [];
    if (!Array.isArray(entries) || entries.length === 0) {
      throw new Error("no pi.extensions declared in " + dir);
    }
    for (const rel of entries) {
      const mod = await import(pathToFileURL(path.resolve(dir, rel)).href);
      if (typeof mod.default !== "function") {
        throw new Error("missing default export function in " + rel);
      }
    }
  '
fi
