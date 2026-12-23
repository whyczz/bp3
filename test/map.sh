#!/usr/bin/env bash
# Thin real-git smoke fixture for `bp3 map` worktree desks, merge/wave-pass
# checkpoints, `--branch` isolation, and `bp3 release --map`.
# Full SQLite/FSM/check/wave/shared_context/xrepo matrices live in test/unit/test_map.ml.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
bin="$root/_build/default/src/quest/main.exe"
[ -x "$bin" ] || { echo "build first: dune build src/quest/main.exe" >&2; exit 2; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
mk_q() { printf '{"version":1,"quest":"%s","status":"proposed","date":"2026-12-01","title":"%s","tldr":"t","bump":"%s","closes_tickets":%s,"chapters":{"nodes":[{"id":"n1","title":"n1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}\n' "$1" "$1" "$2" "${3:-[]}"; }

repo="$work/repo"; desks="$work/desks"
mkdir -p "$repo/plans" "$repo/docs/maps/demo" "$repo/docs/quests/w1a" "$repo/docs/quests/w1b" "$repo/docs/quests/w2" "$desks"
cp "$root/plans/default.yaml" "$repo/plans/"
printf '{"version":1,"repo":"map-fx","lifecycle":"alpha"}\n' > "$repo/backpack.json"
printf '0.0.0\n' > "$repo/VERSION"
git -C "$repo" init -q -b master && git -C "$repo" config user.email t@t.t && git -C "$repo" config user.name t
bp3m() { (cd "$repo" && BP3_ROOT="$repo" BP3_DESKS_DIR="$desks" BP3_DB="$work/bp3.sqlite" "$bin" "$@"); }
refuse_m() {
  local want_rc=$1 code=$2 out rc=0; shift 2
  out=$(bp3m "$@" 2>&1) || rc=$?
  [ "$rc" -eq "$want_rc" ] || fail "$* expected rc=$want_rc got $rc: $out"
  echo "$out" | jq -e --arg c "$code" '.error.code == $c' >/dev/null || fail "$* expected $code: $out"
}
bp3m repo add "$repo" --name map-fx >/dev/null
t1=$(bp3m ticket add --to map-fx --from map-fx --kind feature --title "map ticket" | jq -r .ticket.id)

mk_q w1a patch "[$t1]" > "$repo/docs/quests/w1a/quest.json"
mk_q w1b minor "[]" > "$repo/docs/quests/w1b/quest.json"
mk_q w2 patch "[]" > "$repo/docs/quests/w2/quest.json"
cat > "$repo/docs/maps/demo/map.json" <<'EOF'
{"version":1,"id":"demo","title":"Demo","tldr":"Two-wave map smoke.","context":"ctx","status":"proposed","tracks":[{"id":"c","title":"Core"}],"quests":[{"slug":"w1a","track":"c","summary":"W1a","depends_on":[],"owns":["src/a/**"]},{"slug":"w1b","track":"c","summary":"W1b","depends_on":[],"owns":["src/b/**"]},{"slug":"w2","track":"c","summary":"W2","depends_on":["w1a","w1b"],"owns":["src/c/**"]}]}
EOF
git -C "$repo" add -A && git -C "$repo" commit -qm "init map smoke"

# 1. Fail-closed --branch <ref> isolation (branch with rewritten DAG vs branch missing map.json)
git -C "$repo" checkout -qb no-map-br && git -C "$repo" rm -q docs/maps/demo/map.json && git -C "$repo" commit -qm "drop map"
git -C "$repo" checkout -q master
git -C "$repo" checkout -qb draft/alt-dag
sed 's/"W1a"/"Alt W1a"/' "$repo/docs/maps/demo/map.json" > "$work/alt.json" && mv "$work/alt.json" "$repo/docs/maps/demo/map.json"
git -C "$repo" add docs/maps/demo/map.json && git -C "$repo" commit -qm "alt dag"
git -C "$repo" checkout -q master
refuse_m 2 E_NOT_FOUND map check demo --branch no-map-br
bp3m map r demo --branch draft/alt-dag | jq -e '.ok and .map.source == "branch:draft/alt-dag:docs/maps/demo/map.json"' >/dev/null || fail "branch r"

# 2. desk prepare --map auto-starts in SQLite (map.json stays proposed); invalid --base refuses E_NOT_FOUND
refuse_m 2 E_NOT_FOUND harness desk prepare --quest w1a --base bogus-ref
MDESK=$(bp3m harness desk prepare --map demo | jq -r .path)
[ -d "$MDESK" ] || fail "map desk missing"
[ "$(git -C "$MDESK" rev-parse --abbrev-ref HEAD)" = "map/demo" ] || fail "map desk branch"
jq -e '.status == "proposed"' "$repo/docs/maps/demo/map.json" >/dev/null || fail "map.json dirtied"
base=$(git -C "$MDESK" rev-parse HEAD)

# 3. Premature wave-2 launch refused (E_NOT_READY); concurrent wave-1 sibling starts record quest_started
refuse_m 1 E_NOT_READY harness desk prepare --quest w2 --base map/demo
bp3m harness desk prepare --quest w1a --base map/demo > "$work/w1a.json" & p1=$!
bp3m harness desk prepare --quest w1b --base map/demo > "$work/w1b.json" & p2=$!
wait "$p1" "$p2" || fail "concurrent wave-1 starts"
bp3m map r demo | jq -e '([.map_events[] | select(.edge=="quest_started" and .wave==1) | .quest] | sort) == ["w1a","w1b"]' >/dev/null || fail "sibling quest_started"

# 4. Complete Wave 1, prove premature merge refusal, real merge + W_MAP_MERGE_DRIFT + wave-pass barrier
for q in w1a w1b; do
  bp3m q c --file "docs/quests/$q/quest.json" >/dev/null
  qdesk=$(jq -r .path "$work/$q.json")
  mkdir -p "$qdesk/src/$q" && printf '%s\n' "$q" > "$qdesk/src/$q/f.txt"
  git -C "$qdesk" add -A && git -C "$qdesk" commit -qm "$q work"
  sha=$(git -C "$qdesk" rev-parse HEAD)
  (cd "$qdesk" && BP3_ROOT="$qdesk" BP3_DESKS_DIR="$desks" BP3_DB="$work/bp3.sqlite" "$bin" q "$q" n n1 e handoff --commit "$sha" --reason "done" >/dev/null)
  if [ "$q" = w1a ]; then
    refuse_m 1 E_NOT_READY map merged demo --quest w1a --commit "$sha" --reason early
  fi
  git -C "$MDESK" merge --no-ff -qm "merge $q" "quest/$q"
  msha=$(git -C "$MDESK" rev-parse HEAD)
  bp3m map merged demo --quest "$q" --commit "$msha" --reason integrated >/dev/null
  bp3m harness desk release --quest "$q" >/dev/null
done
git -C "$MDESK" reset -q --hard "$base"
bp3m map check demo | jq -e 'any(.warnings[]; .code == "W_MAP_MERGE_DRIFT")' >/dev/null || fail "W_MAP_MERGE_DRIFT"
git -C "$MDESK" reset -q --hard "$msha"
touch "$MDESK/dirty.tmp"
refuse_m 1 E_DIRTY_TREE map wave-pass demo --wave 1 --commit "$msha" --reason dirty
rm -f "$MDESK/dirty.tmp"
bp3m map wave-pass demo --wave 1 --commit "$msha" --reason "w1 green" | jq -e '.ok and .next_wave == 2' >/dev/null || fail "wave-pass"

# 5. Incomplete map release refuses E_MAP_INCOMPLETE; complete Wave 2 -> dry-run + full release + cleanup + ticket close
BP3_DECIDER=human refuse_m 1 E_MAP_INCOMPLETE release --map demo --no-gh
bp3m q c --file docs/quests/w2/quest.json >/dev/null
q2desk=$(bp3m harness desk prepare --quest w2 --base map/demo | jq -r .path)
mkdir -p "$q2desk/src/c" && printf 'w2\n' > "$q2desk/src/c/f.txt"
git -C "$q2desk" add -A && git -C "$q2desk" commit -qm "w2 work"
sha2=$(git -C "$q2desk" rev-parse HEAD)
(cd "$q2desk" && BP3_ROOT="$q2desk" BP3_DESKS_DIR="$desks" BP3_DB="$work/bp3.sqlite" "$bin" q w2 n n1 e handoff --commit "$sha2" --reason "done" >/dev/null)
git -C "$MDESK" merge --no-ff -qm "merge w2" quest/w2
bp3m harness desk release --quest w2 >/dev/null
bp3m release --map demo --dry-run --no-gh | jq -e --argjson t "$t1" '.ok and .bump == "minor" and .tag == "v0.1.0" and .closed_tickets == [$t]' >/dev/null || fail "dry-run"
out=$(BP3_DECIDER=human bp3m release --map demo --no-gh)
echo "$out" | jq -e --argjson t "$t1" '.ok and .tag == "v0.1.0" and .map_status == "landed" and (.promoted_quests | sort) == ["w1a","w1b","w2"] and .branch_deleted == true and .closed_tickets == [$t]' >/dev/null || fail "full release: $out"
jq -e '.status == "landed"' "$repo/docs/maps/demo/map.json" >/dev/null || fail "map.json not landed"
[ ! -d "$MDESK" ] || fail "map desk survived release"
[ "$(cat "$repo/VERSION")" = "0.1.0" ] || fail "VERSION not bumped"
[ "$(bp3m ticket read "$t1" | jq -r .ticket.status)" = "done" ] || fail "ticket not closed"
echo "map tests: ok"
