#!/usr/bin/env bash
# Thin black-box wrapper smoke for `scripts/migrate-md-to-json`.
# Full lossless conversion, hybrid merge, icebox, README preservation, and two-step matrices live in test/unit/test_cli_control.ml.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
script="$root/scripts/migrate-md-to-json"
bp3="$root/bin/bp3"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export BP3_DB="${BP3_DB:-$tmp/bp3.sqlite}"
repo="$tmp/sample"
mkdir -p "$repo/docs/quests/2026-11-20-alpha"
git -C "$repo" init -q && git -C "$repo" config user.email t@t.t && git -C "$repo" config user.name t
printf '{"version":1,"repo":"sample","lifecycle":"alpha","execution":{"gate":"make check-full"}}\n' > "$repo/backpack.json"
printf '# Constraints\nOCaml only.\n' > "$repo/CONSTRAINTS.md"
printf -- '---\nstatus: landed\ndate: 2026-11-20\nbump: minor\n---\n# Alpha\nProse.\n' > "$repo/docs/quests/2026-11-20-alpha/QUEST.md"

"$script" "$repo" --include-root --delete-md --dry-run | jq -e '.ok and .dry_run and .counts.quests_converted == 1' >/dev/null
[ ! -f "$repo/context.json" ] && [ -f "$repo/CONSTRAINTS.md" ]
"$script" "$repo" --include-root --delete-md | jq -e '.ok and .counts.files_written > 0 and .counts.files_deleted > 0' >/dev/null
[ ! -e "$repo/CONSTRAINTS.md" ] && [ -f "$repo/context.json" ] && [ -f "$repo/docs/quests/2026-11-20-alpha/quest.json" ]
(cd "$repo" && "$bp3" config | jq -e '.ok and .context.present and .context.repo == "sample"') >/dev/null
"$script" "$repo" --include-root --delete-md | jq -e '.ok and .counts.files_written == 0 and .counts.files_deleted == 0' >/dev/null
echo "migrate-md: PASS"
