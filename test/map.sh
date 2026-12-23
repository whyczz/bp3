#!/usr/bin/env bash
# Thin real-git smoke fixture for `bp3 map` worktree desks, merge/wave-pass
# checkpoints, `--branch` isolation, and `bp3 release --map` (clamp, Desk_missing,
# Doc_only lint + TTY stderr, --ack-session + replay, landed/canceled E_ILLEGAL_EDGE).
# Full SQLite/FSM/check/wave/shared_context/xrepo matrices live in test/unit/test_map.ml.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
bin="$root/_build/default/src/quest/main.exe"
[ -x "$bin" ] || { echo "build first: dune build src/quest/main.exe" >&2; exit 2; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
mk_q() { printf '{"version":1,"quest":"%s","status":"proposed","date":"2026-12-01","title":"%s","tldr":"t","bump":"%s","closes_tickets":%s,"chapters":{"nodes":[{"id":"n1","title":"n1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}\n' "$1" "$1" "$2" "${3:-[]}"; }

repo="$work/repo"; desks="$work/desks"; home="$work/home"
mkdir -p "$home" "$repo/plans" "$repo/docs/maps/demo" "$repo/docs/maps/can" "$repo/docs/quests/w1a" "$repo/docs/quests/w1b" "$repo/docs/quests/w2" "$repo/docs/icebox" "$desks"
cp "$root/plans/default.yaml" "$repo/plans/"
printf '{"version":1,"repo":"map-fx","lifecycle":"alpha"}\n' > "$repo/backpack.json"
printf '0.1.0\n' > "$repo/VERSION"
printf 'lint:\n\t@true\n' > "$repo/Makefile"
git -C "$repo" init -q -b master && git -C "$repo" config user.email t@t.t && git -C "$repo" config user.name t
bp3m() { (cd "$repo" && env -u BP3_ROOT HOME="$home" BP3_DESKS_DIR="$desks" BP3_DB="$work/bp3.sqlite" BP3_HARNESS=pi BP3_MODEL=gpt-5 "$bin" "$@"); }
refuse_m() {
  local want_rc=$1 code=$2 out rc=0; shift 2
  out=$(bp3m "$@" 2>&1) || rc=$?
  [ "$rc" -eq "$want_rc" ] || fail "$* expected rc=$want_rc got $rc: $out"
  echo "$out" | jq -e --arg c "$code" '.error.code == $c' >/dev/null || fail "$* expected $code: $out"
}
bp3m repo add "$repo" --name map-fx >/dev/null
t1=$(bp3m ticket add --to map-fx --from map-fx --kind feature --title "map ticket" | jq -r .ticket.id)

mk_q w1a patch "[$t1]" > "$repo/docs/quests/w1a/quest.json"
mk_q w1b major "[]" > "$repo/docs/quests/w1b/quest.json"
mk_q w2 patch "[]" > "$repo/docs/quests/w2/quest.json"
cat > "$repo/docs/maps/demo/map.json" <<'EOF'
{"version":1,"id":"demo","title":"Demo","tldr":"Two-wave map smoke.","context":"ctx","status":"proposed","tracks":[{"id":"c","title":"Core"}],"quests":[{"slug":"w1a","track":"c","summary":"W1a","depends_on":[],"owns":["src/a/**"]},{"slug":"w1b","track":"c","summary":"W1b","depends_on":[],"owns":["src/b/**"]},{"slug":"w2","track":"c","summary":"W2","depends_on":["w1a","w1b"],"owns":["src/c/**"]}]}
EOF
cat > "$repo/docs/maps/can/map.json" <<'EOF'
{"version":1,"id":"can","title":"Canceled","tldr":"t","context":"c","status":"proposed","tracks":[{"id":"c","title":"Core"}],"quests":[{"slug":"w1a","track":"c","summary":"W1a","depends_on":[],"owns":["src/a/**"]}]}
EOF
git -C "$repo" add -A && git -C "$repo" commit -qm "init map smoke" && git -C "$repo" tag -a v0.1.0 -m v0.1.0

# 1. Fail-closed + positive --branch <ref> isolation + canceled map release E_ILLEGAL_EDGE
git -C "$repo" checkout -qb draft/alt-dag
jq '.quests[0].summary = "Alt W1a"' "$repo/docs/maps/demo/map.json" > "$work/alt.json" && mv "$work/alt.json" "$repo/docs/maps/demo/map.json"
git -C "$repo" add docs/maps/demo/map.json && git -C "$repo" commit -qm "alt dag"
git -C "$repo" checkout -qb no-map-br && git -C "$repo" rm -q docs/maps/demo/map.json && git -C "$repo" commit -qm "drop map"
git -C "$repo" checkout -q master
bp3m map r demo --branch draft/alt-dag | jq -e '.ok and .map.source == "branch:draft/alt-dag:docs/maps/demo/map.json" and .quests[0].summary == "Alt W1a"' >/dev/null || fail "branch alt-dag"
refuse_m 2 E_NOT_FOUND map check demo --branch no-map-br
git -C "$repo" branch map/can
bp3m map start can >/dev/null && bp3m map cancel can --reason "drop" >/dev/null
BP3_DECIDER=human refuse_m 1 E_ILLEGAL_EDGE release --map can --no-gh

# 2. desk prepare --map auto-starts in SQLite; invalid --base refuses E_NOT_FOUND; premature w2 refused; concurrent w1a+w1b
refuse_m 2 E_NOT_FOUND harness desk prepare --quest w1a --base bogus-ref
MDESK=$(bp3m harness desk prepare --map demo | jq -r .path)
[ -d "$MDESK" ] && [ "$(git -C "$MDESK" rev-parse --abbrev-ref HEAD)" = "map/demo" ] || fail "map desk"
jq -e '.status == "proposed"' "$repo/docs/maps/demo/map.json" >/dev/null || fail "map.json dirtied"
base=$(git -C "$MDESK" rev-parse HEAD)
refuse_m 1 E_NOT_READY harness desk prepare --quest w2 --base map/demo
bp3m harness desk prepare --quest w1a --base map/demo > "$work/w1a.json" & p1=$!
bp3m harness desk prepare --quest w1b --base map/demo > "$work/w1b.json" & p2=$!
wait "$p1" "$p2" || fail "concurrent wave-1 starts"
bp3m map r demo | jq -e '([.map_events[] | select(.edge == "quest_started" and .wave == 1) | .quest] | sort) == ["w1a","w1b"]' >/dev/null || fail "concurrent quest_started"

# 3. Complete Wave 1, prove premature merge refusal, real merge, W_MAP_MERGE_DRIFT, dirty wave-pass refusal, wave-pass
for q in w1a w1b; do
  bp3m q c --file "docs/quests/$q/quest.json" >/dev/null
  qdesk=$(jq -r .path "$work/$q.json")
  mkdir -p "$qdesk/src/$q" && printf '%s\n' "$q" > "$qdesk/src/$q/f.txt"
  git -C "$qdesk" add -A && git -C "$qdesk" commit -qm "$q work"
  sha=$(git -C "$qdesk" rev-parse HEAD)
  (cd "$qdesk" && BP3_ROOT="$qdesk" BP3_DESKS_DIR="$desks" BP3_DB="$work/bp3.sqlite" "$bin" q "$q" n n1 e handoff --commit "$sha" --reason "done" >/dev/null)
  [ "$q" != w1a ] || refuse_m 1 E_NOT_READY map merged demo --quest w1a --commit "$sha" --reason early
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

# 4. E_MAP_INCOMPLETE while w2 open; complete w2 -> W_PRE_PROD_MAJOR_CLAMPED dry-run, Desk_missing, Doc_only + TTY stderr + --ack-session + replay + landed E_ILLEGAL_EDGE
BP3_DECIDER=human refuse_m 1 E_MAP_INCOMPLETE release --map demo --no-gh
bp3m q c --file docs/quests/w2/quest.json >/dev/null
q2desk=$(bp3m harness desk prepare --quest w2 --base map/demo | jq -r .path)
mkdir -p "$q2desk/src/c" && printf 'w2\n' > "$q2desk/src/c/f.txt"
git -C "$q2desk" add -A && git -C "$q2desk" commit -qm "w2 work"
sha2=$(git -C "$q2desk" rev-parse HEAD)
(cd "$q2desk" && BP3_ROOT="$q2desk" BP3_DESKS_DIR="$desks" BP3_DB="$work/bp3.sqlite" "$bin" q w2 n n1 e handoff --commit "$sha2" --reason "done" >/dev/null)
git -C "$MDESK" merge --no-ff -qm "merge w2" quest/w2
bp3m harness desk release --quest w2 >/dev/null
# Advance master with pure VERSION + icebox (Doc_only lint skip) and delete $MDESK (Desk_missing recovery)
printf '0.2.0\n' > "$repo/VERSION"
printf '{"version":1,"slug":"ib-side","status":"frozen","date":"2026-12-18","promoted":null,"title":"side"}\n' > "$repo/docs/icebox/ib-side.json"
git -C "$repo" add VERSION docs/icebox/ib-side.json && git -C "$repo" commit -qm "chore(release): v0.2.0" && git -C "$repo" tag -a v0.2.0 -m v0.2.0
rm -rf -- "$MDESK"
dry=$(bp3m release --map demo --dry-run --no-gh --no-deploy)
echo "$dry" | jq -e --argjson t "$t1" '.ok and .declared_bump == "major" and .bump == "minor" and .tag == "v0.3.0" and .closed_tickets == [$t] and any(.warnings[]; .code == "W_PRE_PROD_MAJOR_CLAMPED")' >/dev/null || fail "dry-run clamp: $dry"
dig=$(echo "$dry" | jq -r .preview_digest)
repo_real=$(cd "$repo" && pwd -P); pi_dir="$home/.pi/agent/sessions/--$(printf '%s' "${repo_real#/}" | tr '/' '-')--"; mkdir -p "$pi_dir"
ts=$(date -u -v+60S '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date -u -d '+60 seconds' '+%Y-%m-%dT%H:%M:%SZ')
printf '{"type":"session","id":"s-map","timestamp":"%s"}\n{"type":"message","timestamp":"%s","message":{"role":"toolResult","toolCallId":"m1","isError":false,"content":[{"type":"text","text":"{\\"ok\\":true,\\"map\\":\\"demo\\",\\"tag\\":\\"v0.3.0\\",\\"preview_digest\\":\\"%s\\"}"}]}}\n{"type":"message","timestamp":"%s","message":{"role":"user","content":[{"type":"text","text":"LGTM"}]}}\n' "$ts" "$ts" "$dig" "$ts" > "$pi_dir/2026-12-18_s-map.jsonl"
mv_out="$work/mv.out"
# shellcheck disable=SC2016 # intentional positional args inside sh -c
mv_err=$(cd "$repo" && env -u BP3_ROOT HOME="$home" BP3_DESKS_DIR="$desks" BP3_DB="$work/bp3.sqlite" BP3_HARNESS=pi BP3_MODEL=gpt-5 BP3_RELEASE_VERIFY_CMD=false script -q /dev/null sh -c '"$1" release --map demo --no-gh --no-deploy --ack-session s-map --ack-step 3 --preview-digest "$2" >"$3"' _ "$bin" "$dig" "$mv_out" </dev/null | tr -d '\r')
jq -e --argjson t "$t1" '.ok and .tag == "v0.3.0" and .drift_kind == "doc_only" and .verified_merged == "lint" and .approver == "human" and .executor.decider == "agent" and .map_status == "landed" and .closed_tickets == [$t]' "$mv_out" >/dev/null || fail "acked PTY release: $(cat "$mv_out")"
printf '%s\n' "$mv_err" | grep -qF "bp3 release: verify:" || fail "PTY stderr missing verify: $mv_err"
[ "$(sqlite3 "$work/bp3.sqlite" "SELECT decider FROM map_events WHERE map_slug='demo' AND edge='promote';")" = "agent" ] || fail "map_events.decider"
[ "$(sqlite3 "$work/bp3.sqlite" "SELECT approver || ':' || executor_decider FROM release_acks WHERE mode='map' AND target_id='demo';")" = "human:agent" ] || fail "release_acks"
refuse_m 1 E_ACK_REPLAY release --map demo --no-gh --no-deploy --ack-session s-map --ack-step 3 --preview-digest "$dig"
git -C "$repo" branch map/demo
BP3_DECIDER=human refuse_m 1 E_ILLEGAL_EDGE release --map demo --no-gh
[ "$(bp3m ticket read "$t1" | jq -r .ticket.status)" = "done" ] || fail "ticket not closed"
echo "map tests: ok"
