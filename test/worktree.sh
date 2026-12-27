#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'chmod -R u+w "$work" 2>/dev/null || true; rm -rf "$work"' EXIT
mkdir -p "$work/repo/bin"
cp "$root/bin/bp3" "$work/repo/bin/"
cp "$root/_build/default/src/quest/main.exe" "$work/repo/g-bin"
cd "$work/repo"
git init -q -b master
git config user.email t@t.t; git config user.name t
echo base > a.txt; git add .; git commit -qm base
SHA=$(git rev-parse HEAD)

export BP3_HARNESS=muse-code BP3_MODEL=test-model
export BP3_DESKS_DIR="$work/desks"
export BP3_DB="${BP3_DB:-$work/bp3.sqlite}"
# Since mvp.6 this door is the documented alias of bp3 harness desk;
# this file is its full regression suite (desk parity checked below).
wt() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 worktree "$@"; }
hdesk() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 harness desk "$@"; }

fail() { echo "FAIL: $*" >&2; exit 1; }

# Independent repos, databases and desk roots. Join both before cleanup.
(
# --- derive: exact central path under $BP3_DESKS_DIR/<repo>-<hash8>/runs/... ---
out=$(wt derive demo node-a R1)
p0=$(echo "$out" | jq -r '.path')
echo "$out" | jq -e '.ok == true' >/dev/null || fail "derive ok: $out"
case "$p0" in
  "$work/desks/repo-"*/runs/demo/node-a/R1) ;;
  *) fail "derive central path shape: $out" ;;
esac
repo_dir="${p0%/runs/demo/node-a/R1}"
repo_key="${repo_dir##*/}"
[[ "$repo_key" =~ ^repo-[0-9a-f]{8}$ ]] || fail "derive repo_key shape: $repo_key"
[ ! -e "$work/repo/.bp3" ] || fail "derive created repo .bp3/"

# derive is pure and total over generated slugs, and never escapes the root
for q in demo quest-2 a; do
  for e in node-a node-9 z; do
    for r in R1 run-2 20261114t221957z-handoff-x-c1; do
      p=$(wt derive "$q" "$e" "$r" | jq -r '.path')
      [ "$p" = "$repo_dir/runs/$q/$e/$r" ] || fail "derive generated: $p"
      case "/$p/" in *"/../"*) fail "derive escapes root: $p" ;; esac
    done
  done
done

# escaping or malformed components are refused, always as E_USAGE
for bad in ".." "." "a/b" 'a\b' ".dot" "a..b" "-dash" ""; do
  if out=$(wt derive demo node-a "$bad" 2>&1); then fail "derive accepted run id: [$bad]"; fi
  echo "$out" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null || fail "derive escape code [$bad]: $out"
done
if out=$(wt derive demo ../evil R1 2>&1); then fail "derive accepted escaping node"; fi
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "derive node escape code: $out"

# --- create on a branch; inspect reads it back ---
p1=$(wt derive demo node-a R1 | jq -r '.path')
out=$(wt create "$p1" --branch bp3/node/demo/node-a)
echo "$out" | jq -e '.ok == true and .ref == "bp3/node/demo/node-a" and .dirty == false' >/dev/null || fail "create branch: $out"
[ -f "$p1/a.txt" ] || fail "worktree files missing"
[ "$(git -C "$p1" branch --show-current)" = "bp3/node/demo/node-a" ] || fail "branch not checked out"
out=$(wt inspect "$p1")
echo "$out" | jq -e '.ok == true and .ref == "bp3/node/demo/node-a" and .dirty == false and .changed_count == 0' >/dev/null || fail "inspect clean: $out"

# existing path and already-checked-out branch: clean refusals, no raw git error
if out=$(wt create "$p1" --branch other-branch 2>&1); then fail "create on existing path accepted"; fi
echo "$out" | jq -e '.ok == false and .error.code == "E_EXISTS"' >/dev/null || fail "existing path code: $out"
p2=$(wt derive demo node-a R2 | jq -r '.path')
if out=$(wt create "$p2" --branch bp3/node/demo/node-a 2>&1); then fail "create on checked-out branch accepted"; fi
echo "$out" | jq -e '.ok == false and .error.code == "E_BRANCH_CHECKED_OUT"' >/dev/null || fail "checked-out code: $out"
case "$out" in *fatal*) fail "raw git error leaked: $out" ;; esac
[ ! -e "$p2" ] || fail "refused create left a worktree"
if out=$(wt create "$p2" --branch master 2>&1); then fail "create on main-worktree branch accepted"; fi
echo "$out" | jq -e '.error.code == "E_BRANCH_CHECKED_OUT"' >/dev/null || fail "main branch code: $out"

# --- create --commit twice: two detached worktrees at the same sha ---
pa=$(wt derive demo node-a GA | jq -r '.path')
pb=$(wt derive demo node-a GB | jq -r '.path')
out=$(wt create "$pa" --commit "$SHA")
echo "$out" | jq -e --arg s "$SHA" '.ok == true and .ref == $s' >/dev/null || fail "create commit A: $out"
out=$(wt create "$pb" --commit "$SHA")
echo "$out" | jq -e --arg s "$SHA" '.ok == true and .ref == $s' >/dev/null || fail "create commit B: $out"
[ "$(git -C "$pa" rev-parse HEAD)" = "$SHA" ] || fail "detached A at wrong sha"
[ "$(git -C "$pb" rev-parse HEAD)" = "$SHA" ] || fail "detached B at wrong sha"
out=$(wt inspect "$pa")
echo "$out" | jq -e --arg s "$SHA" '.ref == $s and .dirty == false' >/dev/null || fail "inspect detached: $out"
if out=$(wt create "$(wt derive demo node-a GC | jq -r '.path')" --commit deadbeefdeadbeef 2>&1); then fail "create on missing commit accepted"; fi
echo "$out" | jq -e '.ok == false' >/dev/null || fail "missing commit not refused: $out"
case "$out" in *fatal*) fail "raw git error leaked: $out" ;; esac

# --- remove after an edit: refused inside the primitive, edit intact ---
echo edited >> "$p1/a.txt"
out=$(wt inspect "$p1")
echo "$out" | jq -e '.dirty == true and .changed_count >= 1' >/dev/null || fail "inspect dirty: $out"
if out=$(wt remove "$p1" 2>&1); then fail "dirty remove accepted without --force"; fi
echo "$out" | jq -e '.ok == false and .error.code == "E_DIRTY_TREE"' >/dev/null || fail "dirty remove code: $out"
[ -d "$p1" ] || fail "dirty remove deleted the worktree"
grep -q edited "$p1/a.txt" || fail "dirty remove lost the edit"
out=$(wt remove "$p1" --force)
echo "$out" | jq -e '.ok == true and .removed == true' >/dev/null || fail "force remove: $out"
[ ! -e "$p1" ] || fail "force remove left the worktree"

# --- a dirty worktree is never removed without --force, for any edit kind ---
for kind in modified untracked staged; do
  pk=$(wt derive demo node-a "edit-$kind" | jq -r '.path')
  wt create "$pk" --commit "$SHA" >/dev/null
  case "$kind" in
    modified) echo x >> "$pk/a.txt" ;;
    untracked) echo x > "$pk/new-$kind.txt" ;;
    staged) echo x > "$pk/new-$kind.txt"; git -C "$pk" add "new-$kind.txt" ;;
  esac
  if out=$(wt remove "$pk" 2>&1); then fail "dirty ($kind) remove accepted"; fi
  echo "$out" | jq -e '.error.code == "E_DIRTY_TREE"' >/dev/null || fail "dirty ($kind) code: $out"
  [ -d "$pk" ] || fail "dirty ($kind) worktree deleted"
  out=$(wt remove "$pk" --force)
  echo "$out" | jq -e '.ok == true' >/dev/null || fail "dirty ($kind) force remove: $out"
  [ ! -e "$pk" ] || fail "dirty ($kind) force remove left worktree"
done

# --- clean remove without --force; detached pair removed the same way ---
out=$(wt remove "$pa")
echo "$out" | jq -e '.ok == true and .removed == true' >/dev/null || fail "clean remove: $out"
[ ! -e "$pa" ] || fail "clean remove left the worktree"
out=$(wt remove "$pb")
echo "$out" | jq -e '.ok == true' >/dev/null || fail "clean remove B: $out"
if out=$(wt remove "$pb" 2>&1); then fail "remove of missing worktree accepted"; fi
echo "$out" | jq -e '.ok == false and .error.code == "E_NOT_FOUND"' >/dev/null || fail "missing remove code: $out"
if out=$(wt inspect "$pb" 2>&1); then fail "inspect of missing worktree accepted"; fi
echo "$out" | jq -e '.error.code == "E_NOT_FOUND"' >/dev/null || fail "missing inspect code: $out"

# --- bookkeeping: prepare is idempotent per Run ID ---
out=$(wt prepare demo node-a --run RA)
pa_path=$(wt derive demo node-a RA | jq -r '.path')
echo "$out" | jq -e --arg p "$pa_path" '.ok == true and .run_id == "RA" and .path == $p and .ref == "bp3/node/demo/node-a"' >/dev/null || fail "prepare RA: $out"
[ -f "$pa_path/a.txt" ] || fail "prepared worktree files missing"
[ ! -e "$work/repo/.bp3" ] || fail "prepare RA created repo .bp3/"
out=$(wt prepare demo node-a --run RA)
echo "$out" | jq -e --arg p "$pa_path" '.ok == true and .existing == true and .path == $p' >/dev/null || fail "prepare RA again (existing): $out"
[ "$(git worktree list --porcelain | grep -c '^worktree ')" = "2" ] || fail "prepare twice made extra worktrees"

# check recomputes dirty/stale live by Run ID
out=$(wt check --run RA)
echo "$out" | jq -e '.ok == true and .dirty == false and .ref == "bp3/node/demo/node-a" and .stale_s >= 0' >/dev/null || fail "check RA clean: $out"
echo stray >> "$pa_path/a.txt"
out=$(wt check --run RA)
echo "$out" | jq -e '.dirty == true' >/dev/null || fail "check RA dirty: $out"
if out=$(wt check 2>&1); then fail "check without a Run ID accepted"; fi
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "check no-run code: $out"

# exit and release refuse a dirty worktree; record stays intact
if out=$(cd "$pa_path" && BP3_Q_BIN="$work/repo/g-bin" "$work/repo/bin/bp3" worktree exit 2>&1); then fail "dirty exit accepted"; fi
echo "$out" | jq -e '.error.code == "E_DIRTY_TREE"' >/dev/null || fail "dirty exit code: $out"
[ -d "$pa_path" ] || fail "dirty exit deleted the worktree"
if out=$(wt release --run RA 2>&1); then fail "dirty release accepted"; fi
echo "$out" | jq -e '.error.code == "E_DIRTY_TREE"' >/dev/null || fail "dirty release code: $out"
out=$(wt check --run RA)
echo "$out" | jq -e '.ok == true' >/dev/null || fail "record lost after dirty release: $out"

# force release removes worktree and record (no tombstone)
out=$(wt release --run RA --force)
echo "$out" | jq -e '.ok == true and .released == true' >/dev/null || fail "force release RA: $out"
[ ! -e "$pa_path" ] || fail "force release left the worktree"
if out=$(wt check --run RA 2>&1); then fail "check after release accepted"; fi
echo "$out" | jq -e '.error.code == "E_NOT_FOUND"' >/dev/null || fail "check released code: $out"
out=$(wt prepare demo node-a --run RA)
echo "$out" | jq -e '.ok == true and (.existing // false) == false' >/dev/null || fail "re-prepare after release (tombstone?): $out"

# exit from inside a clean worktree (without pinned BP3_ROOT) releases it and prints conductor_path = main_root
out=$(cd "$pa_path" && env -u BP3_ROOT "$work/repo/g-bin" worktree exit)
conductor=$(cd "$work/repo" && pwd -P)
echo "$out" | jq -e --arg c "$conductor" '.ok == true and .released == true and .conductor_path == $c' >/dev/null || fail "clean exit: $out"
[ ! -e "$pa_path" ] || fail "clean exit left the worktree"
if out=$(wt check --run RA 2>&1); then fail "check after exit accepted"; fi

# --path override is recorded under the same Run ID
override="$work/override-wt"
out=$(wt prepare demo node-a --run RO --path "$override")
echo "$out" | jq -e --arg p "$override" '.ok == true and .path == $p' >/dev/null || fail "prepare override: $out"
out=$(wt check --run RO)
echo "$out" | jq -e --arg p "$override" '.ok == true and .path == $p and .dirty == false' >/dev/null || fail "check override by Run ID: $out"
out=$(wt release --run RO)
echo "$out" | jq -e '.ok == true and .released == true' >/dev/null || fail "release override: $out"
[ ! -e "$override" ] || fail "release left the override worktree"

# prepare --commit gives a detached worktree addressable by Run ID
out=$(wt prepare demo node-a --run RC --commit "$SHA")
echo "$out" | jq -e --arg s "$SHA" '.ok == true and .ref == $s and .detached == true' >/dev/null || fail "prepare commit: $out"
out=$(wt release RC)
echo "$out" | jq -e '.ok == true and .released == true' >/dev/null || fail "release positional Run ID: $out"

# parallel detached prepares store every record in SQLite desks table (zero .meta/*.json files)
for i in 1 2 3 4 5; do
  ( wt prepare demo node-a --run "P$i" --commit "$SHA" > "$work/par-P$i.json" ) &
done
wait
[ ! -e "$repo_dir/.meta" ] || fail "parallel prepares created central .meta/"
for i in 1 2 3 4 5; do
  jq -e '.ok == true' "$work/par-P$i.json" >/dev/null || fail "parallel prepare P$i: $(cat "$work/par-P$i.json")"
  [ "$(sqlite3 "$BP3_DB" "SELECT COUNT(*) FROM desks WHERE run_id='P$i';")" = "1" ] || fail "parallel prepare P$i missing from SQLite desks"
  out=$(wt check --run "P$i")
  echo "$out" | jq -e '.ok == true and .dirty == false' >/dev/null || fail "parallel check P$i: $out"
done
[ ! -e "$work/repo/.bp3" ] || fail "parallel prepares created repo .bp3/"
out=$(wt list)
echo "$out" | jq -e '[.worktrees[] | select(.run_id | startswith("P"))] | length == 5' >/dev/null || fail "parallel list: $out"
for i in 1 2 3 4 5; do
  out=$(wt release --run "P$i")
  echo "$out" | jq -e '.ok == true and .released == true' >/dev/null || fail "parallel release P$i: $out"
  [ "$(sqlite3 "$BP3_DB" "SELECT COUNT(*) FROM desks WHERE run_id='P$i';")" = "0" ] || fail "parallel release P$i left SQLite desks row"
done
[ ! -e "$repo_dir/.meta" ] || fail "parallel lifecycle created central .meta/"

# list shows every record plus run & quest orphans flagged; --quest filters
out=$(wt prepare demo node-a --run RL)
echo "$out" | jq -e '.ok == true' >/dev/null || fail "prepare RL: $out"
porph=$(wt derive demo node-a ORPH | jq -r '.path')
wt create "$porph" --commit "$SHA" >/dev/null
qorph="$repo_dir/quests/orphq"
wt create "$qorph" --commit "$SHA" >/dev/null
out=$(wt list)
echo "$out" | jq -e '[.worktrees[] | select(.run_id == "RL" and (.orphan == false))] | length == 1' >/dev/null || fail "list record RL: $out"
echo "$out" | jq -e '[.worktrees[] | select(.run_id == "ORPH" and .orphan == true)] | length == 1' >/dev/null || fail "list orphan ORPH: $out"
echo "$out" | jq -e '[.worktrees[] | select(.run_id == "quest-orphq" and .quest == "orphq" and .node == "(quest)" and .orphan == true)] | length == 1' >/dev/null || fail "list quest orphan: $out"
out=$(wt list --quest nope)
echo "$out" | jq -e '.worktrees == []' >/dev/null || fail "list quest filter: $out"
out=$(wt release --run RL)
echo "$out" | jq -e '.ok == true' >/dev/null || fail "release RL: $out"
out=$(wt remove "$porph")
echo "$out" | jq -e '.ok == true' >/dev/null || fail "remove run orphan cleanup: $out"
out=$(wt remove "$qorph")
echo "$out" | jq -e '.ok == true' >/dev/null || fail "remove quest orphan cleanup: $out"
out=$(wt list)
echo "$out" | jq -e '.worktrees == []' >/dev/null || fail "list after all released: $out"
if out=$(wt release --run GONE 2>&1); then fail "release of unknown Run ID accepted"; fi
echo "$out" | jq -e '.error.code == "E_NOT_FOUND"' >/dev/null || fail "release unknown code: $out"

# --- quest-level desk + sibling grade desk non-nesting + worktree-context list + harness desk parity ---
out=$(hdesk prepare --quest demoq)
qpath="$repo_dir/quests/demoq"
echo "$out" | jq -e --arg p "$qpath" '.ok == true and .quest == "demoq" and .node == "(quest)" and .path == $p and .ref == "quest/demoq"' >/dev/null || fail "quest prepare: $out"
[ -d "$qpath" ] || fail "quest desk missing on disk"
out=$(hdesk prepare --quest demoq)
echo "$out" | jq -e '.ok == true and .existing == true' >/dev/null || fail "quest prepare idempotent: $out"
gout=$(hdesk prepare demoq node-a --run grade-node-a-c1-a1 --commit "$SHA")
gpath="$repo_dir/runs/demoq/node-a/grade-node-a-c1-a1"
echo "$gout" | jq -e --arg p "$gpath" '.ok == true and .path == $p and .detached == true' >/dev/null || fail "grade prepare: $gout"
case "$gpath" in "$qpath"/*) fail "grade desk nested inside quest desk: $gpath" ;; esac
[ -z "$(git -C "$qpath" status --short)" ] || fail "quest desk dirty while grade desk open"
# calling list from inside quest desk (without BP3_ROOT) resolves the exact same central bucket
wt_list=$(cd "$qpath" && env -u BP3_ROOT "$work/repo/g-bin" worktree list)
main_list=$(hdesk list)
[ "$(echo "$wt_list" | jq -c '[.worktrees[].run_id]')" = "$(echo "$main_list" | jq -c '[.worktrees[].run_id]')" ] \
  || fail "desk list inside worktree differs: $wt_list vs $main_list"
echo "$main_list" | jq -e '[.worktrees[].run_id] | index("quest-demoq") != null and index("grade-node-a-c1-a1") != null' >/dev/null || fail "both desks in list: $main_list"
out=$(hdesk release --run grade-node-a-c1-a1)
echo "$out" | jq -e '.ok == true and .released == true' >/dev/null || fail "grade release: $out"
echo stray > "$qpath/stray.txt"
if out=$(hdesk release --quest demoq 2>&1); then fail "dirty quest release accepted"; fi
rm "$qpath/stray.txt"
out=$(hdesk release --quest demoq)
echo "$out" | jq -e '.ok == true and .released == true' >/dev/null || fail "quest release: $out"
[ ! -d "$qpath" ] || fail "quest desk not removed"
[ ! -e "$work/repo/.bp3" ] || fail "central desks created repo .bp3/"

# --- legacy .bp3/desks/ read+release fallback (zero-cliff upgrade, never written to) ---
mkdir -p "$work/repo/.bp3/desks" "$work/repo/.bp3/worktrees"
git worktree add -q --detach "$work/repo/.bp3/worktrees/legq" "$SHA"
printf '{"run_id":"LEGACY1","quest":"legq","node":"(quest)","path":".bp3/worktrees/legq","ref":"%s","detached":true,"created_ts":1700000000}\n' "$SHA" \
  > "$work/repo/.bp3/desks/LEGACY1.json"
out=$(wt list)
echo "$out" | jq -e '[.worktrees[] | select(.run_id == "LEGACY1" and .missing == false and .orphan == false)] | length == 1' >/dev/null || fail "legacy list: $out"
# verify legacy record is also visible from inside a new central worktree (without BP3_ROOT)
cpath=$(wt prepare demo node-a --run NEW1 --commit "$SHA" | jq -r '.path')
[ ! -e "$work/repo/.bp3/desks/NEW1.json" ] || fail "new prepare wrote to legacy .bp3/desks/"
wt_leg=$(cd "$cpath" && env -u BP3_ROOT "$work/repo/g-bin" worktree list)
echo "$wt_leg" | jq -e '[.worktrees[] | select(.run_id == "LEGACY1")] | length == 1' >/dev/null || fail "legacy list from central worktree: $wt_leg"
out=$(cd "$cpath" && env -u BP3_ROOT "$work/repo/g-bin" worktree release --run LEGACY1)
echo "$out" | jq -e '.ok == true and .released == true and .removed == true' >/dev/null || fail "legacy release from worktree: $out"
[ ! -e "$work/repo/.bp3/desks/LEGACY1.json" ] || fail "legacy release left .bp3/desks/LEGACY1.json"
[ ! -e "$work/repo/.bp3/worktrees/legq" ] || fail "legacy release left .bp3/worktrees/legq"
wt release --run NEW1 >/dev/null

# --- draft desks: prepare|release|land --draft + target_dirty + CAS rebase + conflict abort ---
out=$(hdesk list)
echo "$out" | jq -e '.ok == true and .target_branch == "master" and .target_dirty == false' >/dev/null || fail "desk list clean target: $out"
echo dirty >> "$work/repo/a.txt"
out=$(hdesk list)
echo "$out" | jq -e '.target_branch == "master" and .target_dirty == true' >/dev/null || fail "desk list dirty target: $out"
git -C "$work/repo" checkout -- a.txt

# prepare --draft is idempotent, sibling under drafts/<slug>, zero repo .bp3/
out=$(hdesk prepare --draft icebox-demo)
dpath="$repo_dir/drafts/icebox-demo"
echo "$out" | jq -e --arg p "$dpath" '.ok == true and .run_id == "draft-icebox-demo" and .quest == "icebox-demo" and .node == "(draft)" and .path == $p and .ref == "draft/icebox-demo" and .detached == false' >/dev/null || fail "draft prepare: $out"
[ -d "$dpath" ] || fail "draft desk missing on disk"
out=$(hdesk prepare --draft icebox-demo)
echo "$out" | jq -e '.ok == true and .existing == true' >/dev/null || fail "draft prepare idempotent: $out"

# land --draft with 0 commits ahead -> E_NOT_READY
if out=$(hdesk land --draft icebox-demo 2>&1); then fail "land 0-ahead accepted"; fi
echo "$out" | jq -e '.error.code == "E_NOT_READY" and .error.facts.commits_ahead == 0' >/dev/null || fail "land 0-ahead code: $out"

# dirty draft -> release and land both refuse E_DIRTY_TREE
echo wip > "$dpath/draft1.md"
if out=$(hdesk release --draft icebox-demo 2>&1); then fail "dirty draft release accepted"; fi
echo "$out" | jq -e '.error.code == "E_DIRTY_TREE"' >/dev/null || fail "dirty draft release code: $out"
if out=$(hdesk land --draft icebox-demo 2>&1); then fail "dirty draft land accepted"; fi
echo "$out" | jq -e '.error.code == "E_DIRTY_TREE"' >/dev/null || fail "dirty draft land code: $out"

# release --draft --force from inside the draft desk itself succeeds (no E_MAIN_WORKTREE) and keeps branch
out=$(cd "$dpath" && env -u BP3_ROOT "$work/repo/g-bin" worktree release --draft icebox-demo --force)
echo "$out" | jq -e '.ok == true and .released == true and .removed == true' >/dev/null || fail "in-desk force draft release: $out"
[ ! -d "$dpath" ] || fail "force draft release left desk"
git -C "$work/repo" show-ref --verify --quiet refs/heads/draft/icebox-demo || fail "release deleted draft branch"

# re-prepare reuses draft/icebox-demo cleanly; commit draft1.md; happy fast-forward land (unmoved target)
out=$(hdesk prepare --draft icebox-demo)
echo "$out" | jq -e '.ok == true and (.existing // false) == false' >/dev/null || fail "re-prepare draft: $out"
echo "draft one" > "$dpath/draft1.md"
git -C "$dpath" add draft1.md && git -C "$dpath" commit -qm "docs: draft1"
# dirty target checkout blocks land --draft with E_DIRTY_TREE
echo dirty >> "$work/repo/a.txt"
if out=$(hdesk land --draft icebox-demo 2>&1); then fail "land onto dirty master accepted"; fi
echo "$out" | jq -e '.error.code == "E_DIRTY_TREE"' >/dev/null || fail "dirty target land code: $out"
git -C "$work/repo" checkout -- a.txt
out=$(hdesk land --draft icebox-demo)
echo "$out" | jq -e --arg c "$conductor" '.ok == true and .draft == "icebox-demo" and .branch == "draft/icebox-demo" and .target == "master" and .rebased == false and .attempts == 1 and .landed == true and .released == true and .branch_deleted == true and .conductor_path == $c' >/dev/null || fail "ff draft land: $out"
[ ! -d "$dpath" ] || fail "land left draft desk"
[ ! -e "$repo_dir/.meta/draft-icebox-demo.json" ] || fail "land left draft meta"
if git -C "$work/repo" show-ref --verify --quiet refs/heads/draft/icebox-demo; then fail "land left draft branch"; fi
[ -f "$work/repo/draft1.md" ] || fail "master checkout not synced after ff draft land"
[ -z "$(git -C "$work/repo" status --short)" ] || fail "master dirty after ff draft land"

# rebased land --draft invoked from INSIDE draft desk while an active quest desk is open (zero starvation!)
hdesk prepare --quest active-q >/dev/null
qactive="$repo_dir/quests/active-q"
echo qwork > "$qactive/qwork.txt"
git -C "$qactive" add qwork.txt && git -C "$qactive" commit -qm "feat: active quest work"
out=$(hdesk prepare --draft quest-two)
dpath2="$repo_dir/drafts/quest-two"
echo "draft two" > "$dpath2/draft2.md"
git -C "$dpath2" add draft2.md && git -C "$dpath2" commit -qm "docs: draft2"
# Advance master with a disjoint commit
echo "other master doc" > "$work/repo/other.md"
git -C "$work/repo" add other.md && git -C "$work/repo" commit -qm "docs: other"
out=$(cd "$dpath2" && env -u BP3_ROOT "$work/repo/g-bin" worktree land --draft quest-two)
echo "$out" | jq -e --arg c "$conductor" '.ok == true and .draft == "quest-two" and .rebased == true and .attempts == 1 and .landed == true and .released == true and .branch_deleted == true and .conductor_path == $c' >/dev/null || fail "rebased in-desk draft land: $out"
[ ! -d "$dpath2" ] || fail "rebased land left draft desk"
[ -f "$work/repo/draft2.md" ] && [ -f "$work/repo/other.md" ] || fail "master missing files after rebased draft land"
[ -z "$(git -C "$work/repo" status --short)" ] || fail "master dirty after rebased draft land"
hdesk release --quest active-q >/dev/null

# rebase conflict -> clean rebase --abort -> E_MERGE_CONFLICT, draft desk stays clean & unconflicted
out=$(hdesk prepare --draft conflict-d)
dpathc="$repo_dir/drafts/conflict-d"
echo "draft-side" > "$dpathc/a.txt"
git -C "$dpathc" add a.txt && git -C "$dpathc" commit -qm "docs: draft conflict"
echo "master-side" > "$work/repo/a.txt"
git -C "$work/repo" add a.txt && git -C "$work/repo" commit -qm "docs: master conflict"
before_m=$(git -C "$work/repo" rev-parse master)
if out=$(hdesk land --draft conflict-d 2>&1); then fail "conflicting draft land accepted"; fi
echo "$out" | jq -e '.error.code == "E_MERGE_CONFLICT"' >/dev/null || fail "conflict land code: $out"
[ "$(git -C "$work/repo" rev-parse master)" = "$before_m" ] || fail "conflict land moved master"
[ -z "$(git -C "$dpathc" status --short)" ] || fail "conflict land left draft desk dirty / mid-rebase"
[ ! -d "$(git -C "$dpathc" rev-parse --git-path rebase-merge)" ] || fail "conflict land left rebase-merge dir"
hdesk release --draft conflict-d >/dev/null

# CAS contention: locked refs/heads/master.lock -> E_STALE_WORLD after 3 attempts
out=$(hdesk prepare --draft race-d)
dpathr="$repo_dir/drafts/race-d"
echo "race" > "$dpathr/race.md"
git -C "$dpathr" add race.md && git -C "$dpathr" commit -qm "docs: race"
before_m=$(git -C "$work/repo" rev-parse master)
mkdir -p "$work/repo/.git/refs/heads"
: > "$work/repo/.git/refs/heads/master.lock"
if out=$(hdesk land --draft race-d 2>&1); then
  rm -f "$work/repo/.git/refs/heads/master.lock"
  fail "locked CAS draft land accepted"
fi
rm -f "$work/repo/.git/refs/heads/master.lock"
echo "$out" | jq -e '.error.code == "E_STALE_WORLD" and .error.facts.attempts == 3' >/dev/null || fail "CAS lock code: $out"
[ "$(git -C "$work/repo" rev-parse master)" = "$before_m" ] || fail "locked CAS moved master"
hdesk release --draft race-d >/dev/null

# --target <non-HEAD branch>: lands onto target, leaves master unmoved, CAS-deletes draft branch
git -C "$work/repo" branch other-target
before_m=$(git -C "$work/repo" rev-parse master)
out=$(hdesk prepare --draft nonhead-d)
dpath_nh="$repo_dir/drafts/nonhead-d"
echo "nonhead" > "$dpath_nh/nonhead.md"
git -C "$dpath_nh" add nonhead.md && git -C "$dpath_nh" commit -qm "docs: nonhead"
out=$(hdesk land --draft nonhead-d --target other-target)
echo "$out" | jq -e '.ok == true and .target == "other-target" and .landed == true and .released == true and .branch_deleted == true' >/dev/null || fail "non-HEAD target land: $out"
[ "$(git -C "$work/repo" rev-parse master)" = "$before_m" ] || fail "non-HEAD land moved master"
[ "$(git -C "$work/repo" rev-parse other-target)" = "$(echo "$out" | jq -r '.commit')" ] || fail "non-HEAD target ref mismatch"
if git -C "$work/repo" show-ref --verify --quiet refs/heads/draft/nonhead-d; then fail "non-HEAD land left draft branch"; fi
git -C "$work/repo" branch -D other-target >/dev/null

# .gitignore covers review scratch patterns in repo root
for pat in '*.red-ink.md' '*.2b-reviewed.md' '*.2b-reviewed.md.snapshot'; do
  grep -qxF "$pat" "$root/.gitignore" || fail ".gitignore missing $pat"
done

# --- empty parent dir pruning on desk release (clean.1) ---
p_a=$(wt prepare ptest1 node-a --run PA1 --commit "$SHA" | jq -r '.path')
p_b=$(wt prepare ptest2 node-b --run PB1 --commit "$SHA" | jq -r '.path')
wt release --run PA1 >/dev/null
[ ! -e "$(dirname "$p_a")" ] || fail "empty runs/ptest1/node-a not pruned"
[ ! -e "$(dirname "$(dirname "$p_a")")" ] || fail "empty runs/ptest1 not pruned"
[ -d "$p_b" ] || fail "sibling desk ptest2 was harmed by parent pruning"
wt release --run PB1 >/dev/null
[ -d "$repo_dir" ] || fail "repo_desks_dir itself was removed by parent pruning"

# --- bp3 harness desk prune [--dry-run] (clean.2) ---
# 1. Missing record in legacy .bp3/desks/
mkdir -p "$work/repo/.bp3/desks" "$work/repo/.bp3/worktrees/old-stub/exp-1"
printf '{"run_id":"MISSING1","quest":"oldq","node":"(quest)","path":".bp3/worktrees/oldq","ref":"quest/oldq","detached":false,"created_ts":1700000000}\n' \
  > "$work/repo/.bp3/desks/MISSING1.json"
# 2. Clean landed desk (quest.json status: landed on master, with an unmerged commit so quest_is_terminal is genuinely exercised)
mkdir -p "$work/repo/docs/quests/landedq"
printf '{"version":1,"quest":"landedq","status":"landed","title":"landedq","tldr":"t","bump":"patch","chapters":{"nodes":[]}}\n' > "$work/repo/docs/quests/landedq/quest.json"
git add docs/quests/landedq/quest.json && git commit -qm "docs: landedq"
SHA2=$(git rev-parse HEAD)
landed_desk=$(hdesk prepare --quest landedq | jq -r '.path')
echo "unmerged on landedq" > "$landed_desk/landed-wip.txt"
git -C "$landed_desk" add landed-wip.txt && git -C "$landed_desk" commit -qm "wip on landedq"
# 3. Clean merged desk (branch quest/mergedq is ancestor of master)
merged_desk=$(hdesk prepare --quest mergedq | jq -r '.path')
# 4. Active unmerged quest desk + active detached grade desk (MUST KEEP both)
active_desk=$(hdesk prepare --quest activeq | jq -r '.path')
echo "wip commit" > "$active_desk/active.txt"
git -C "$active_desk" add active.txt && git -C "$active_desk" commit -qm "feat: activeq wip"
active_sha=$(git -C "$active_desk" rev-parse HEAD)
grade_active=$(hdesk prepare activeq node-a --run grade-active-c1-a1 --commit "$active_sha" | jq -r '.path')
# 5. Dirty landed desk (MUST KEEP)
mkdir -p "$work/repo/docs/quests/dirtyq"
printf '{"version":1,"quest":"dirtyq","status":"landed","title":"dirtyq","tldr":"t","bump":"patch","chapters":{"nodes":[]}}\n' > "$work/repo/docs/quests/dirtyq/quest.json"
git add docs/quests/dirtyq/quest.json && git commit -qm "docs: dirtyq"
dirty_desk=$(hdesk prepare --quest dirtyq | jq -r '.path')
echo "uncommitted" > "$dirty_desk/unsaved.txt"
# 6. Empty central stub dir
mkdir -p "$repo_dir/runs/emptyq/node-x"

# Unknown flag refused with E_USAGE
if out=$(hdesk prune --bogus 2>&1); then fail "prune --bogus accepted"; fi
echo "$out" | jq -e '.ok == false and .error.code == "E_USAGE"' >/dev/null || fail "prune --bogus code: $out"

# --dry-run previews exact plan without mutating disk
dry=$(hdesk prune --dry-run)
echo "$dry" | jq -e '.ok == true and .dry_run == true and (.released | sort) == ["MISSING1","quest-landedq","quest-mergedq"]' >/dev/null || fail "prune dry-run released: $dry"
echo "$dry" | jq -e '([.kept[] | select(.run_id == "quest-dirtyq" and .reason == "dirty")] | length) == 1' >/dev/null || fail "prune dry-run kept dirty: $dry"
echo "$dry" | jq -e '([.kept[] | select(.run_id == "quest-activeq" and .reason == "active")] | length) == 1' >/dev/null || fail "prune dry-run kept active: $dry"
echo "$dry" | jq -e '([.kept[] | select(.run_id == "grade-active-c1-a1" and .reason == "active")] | length) == 1' >/dev/null || fail "prune dry-run kept active grade: $dry"
echo "$dry" | jq -e '(.deleted_branches | sort) == ["quest/mergedq"]' >/dev/null || fail "prune dry-run deleted_branches: $dry"
[ -f "$work/repo/.bp3/desks/MISSING1.json" ] && [ -d "$landed_desk" ] && [ -d "$merged_desk" ] || fail "prune --dry-run mutated disk"
[ -d "$repo_dir/runs/emptyq/node-x" ] || fail "prune --dry-run deleted empty stub dir"

# Real prune cleans dead/landed/merged desks, merged branches, and empty central + legacy .bp3/ dirs
out=$(hdesk prune)
echo "$out" | jq -e '.ok == true and .dry_run == false and (.released | sort) == ["MISSING1","quest-landedq","quest-mergedq"] and (.deleted_branches | sort) == ["quest/mergedq"]' >/dev/null || fail "prune real: $out"
[ ! -e "$work/repo/.bp3" ] || fail "prune left empty legacy .bp3/ behind"
[ ! -e "$landed_desk" ] && [ ! -e "$merged_desk" ] || fail "prune left terminal desks on disk"
[ ! -e "$repo_dir/runs/emptyq" ] || fail "prune left empty central stub dir"
if git show-ref --verify --quiet refs/heads/quest/mergedq; then fail "prune left quest/mergedq branch"; fi
git show-ref --verify --quiet refs/heads/quest/landedq || fail "prune deleted unmerged quest/landedq branch"
# Active quest, active grade desk, and dirty desk MUST remain intact
[ -d "$active_desk" ] && [ -d "$grade_active" ] && [ -f "$dirty_desk/unsaved.txt" ] || fail "prune harmed active or dirty desk"
# Clean up remaining fixture desks
hdesk release --run grade-active-c1-a1 >/dev/null
hdesk release --quest activeq >/dev/null
rm "$dirty_desk/unsaved.txt"
hdesk release --quest dirtyq >/dev/null
: "$SHA2"

# --- JSON-only quest.json terminal detection in bp3 harness desk prune (release.1) ---
mkdir -p "$work/repo/docs/quests/json-can" "$work/repo/docs/quests/json-land" "$work/repo/docs/quests/json-act"
printf '{"version":1,"quest":"json-can","status":"canceled","title":"C","tldr":"t","bump":"patch","chapters":{"nodes":[]}}\n' > "$work/repo/docs/quests/json-can/quest.json"
printf '{"version":1,"quest":"json-land","status":"landed","title":"L","tldr":"t","bump":"patch","chapters":{"nodes":[]}}\n' > "$work/repo/docs/quests/json-land/quest.json"
printf '{"version":1,"quest":"json-act","status":"active","title":"A","tldr":"t","bump":"patch","chapters":{"nodes":[]}}\n' > "$work/repo/docs/quests/json-act/quest.json"
git add docs/quests/json-can/quest.json docs/quests/json-land/quest.json docs/quests/json-act/quest.json && git commit -qm "docs: json prune fixtures"
jcan_desk=$(hdesk prepare --quest json-can | jq -r '.path')
echo "unmerged commit on canceled json quest" > "$jcan_desk/can.txt"
git -C "$jcan_desk" add can.txt && git -C "$jcan_desk" commit -qm "wip on canceled"
jland_desk=$(hdesk prepare --quest json-land | jq -r '.path')
echo "unmerged commit on landed json quest" > "$jland_desk/land.txt"
git -C "$jland_desk" add land.txt && git -C "$jland_desk" commit -qm "wip on landed"
jact_desk=$(hdesk prepare --quest json-act | jq -r '.path')
echo "active commit" > "$jact_desk/act.txt"
git -C "$jact_desk" add act.txt && git -C "$jact_desk" commit -qm "wip on active"
jdry=$(hdesk prune --dry-run)
echo "$jdry" | jq -e '.ok == true and (.released | sort) == ["quest-json-can","quest-json-land"] and ([.kept[] | select(.run_id == "quest-json-act" and .reason == "active")] | length) == 1' >/dev/null || fail "json prune dry-run: $jdry"
jout=$(hdesk prune)
echo "$jout" | jq -e '.ok == true and (.released | sort) == ["quest-json-can","quest-json-land"]' >/dev/null || fail "json prune real: $jout"
[ ! -e "$jcan_desk" ] && [ ! -e "$jland_desk" ] && [ -d "$jact_desk" ] || fail "json prune disk mismatch"
hdesk release --quest json-act >/dev/null

# --- desks.1: default /tmp/bp3-desks, simulated reboot auto-prune, legacy ~/.bp3/desks fallback ---
def_path=$(env -u BP3_DESKS_DIR BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 harness desk derive demo node-a R1 | jq -r '.path')
case "$def_path" in
  /tmp/bp3-desks/repo-*/runs/demo/node-a/R1) ;;
  *) fail "default desks dir should be /tmp/bp3-desks: $def_path" ;;
esac

# Simulated macOS reboot: delete quest desk directory on disk while git worktree registration remains stale
rb_path=$(hdesk prepare --quest rebootq | jq -r '.path')
echo "committed before reboot" > "$rb_path/survived.txt"
git -C "$rb_path" add survived.txt && git -C "$rb_path" commit -qm "feat: before reboot"
rm -rf "$rb_path"
[ ! -d "$rb_path" ] || fail "simulated reboot failed to remove desk"
rb_out=$(hdesk prepare --quest rebootq)
echo "$rb_out" | jq -e --arg p "$rb_path" '.ok == true and .existing == true and .path == $p' >/dev/null || fail "reboot auto-prune rebuild: $rb_out"
[ -f "$rb_path/survived.txt" ] || fail "reboot rebuild lost committed branch work"
hdesk release --quest rebootq >/dev/null

# Legacy ~/.bp3/desks/<repo_key>/.meta/ read+release fallback (never written to)
leg_home="$work/legacy-home"
leg_home_bucket="$leg_home/.bp3/desks/$repo_key"
mkdir -p "$leg_home_bucket/.meta" "$leg_home_bucket/runs/legq/n1"
git worktree add -q --detach "$leg_home_bucket/runs/legq/n1/HOMELEG1" "$SHA"
printf '{"run_id":"HOMELEG1","quest":"legq","node":"n1","path":"%s","ref":"%s","detached":true,"created_ts":1700000000}\n' \
  "$leg_home_bucket/runs/legq/n1/HOMELEG1" "$SHA" > "$leg_home_bucket/.meta/HOMELEG1.json"
out=$(HOME="$leg_home" hdesk list)
echo "$out" | jq -e '[.worktrees[] | select(.run_id == "HOMELEG1" and .missing == false and .orphan == false)] | length == 1' >/dev/null || fail "legacy home list: $out"
out=$(HOME="$leg_home" hdesk release --run HOMELEG1)
echo "$out" | jq -e '.ok == true and .released == true and .removed == true' >/dev/null || fail "legacy home release: $out"
[ ! -e "$leg_home_bucket/.meta/HOMELEG1.json" ] || fail "legacy home release left meta"
[ ! -e "$leg_home_bucket/runs/legq/n1/HOMELEG1" ] || fail "legacy home release left desk"

# --- runtime.1: cross-repo bp3 harness desk list --all ---
repo2="$work/repo2"
mkdir -p "$repo2/bin"
cp "$root/bin/bp3" "$repo2/bin/"
git -C "$repo2" init -q -b master
git -C "$repo2" config user.email t@t.t; git -C "$repo2" config user.name t
echo base2 > "$repo2/b.txt"
git -C "$repo2" add . && git -C "$repo2" commit -qm base2

r1_desk=$(hdesk prepare --quest cross-q1 | jq -r '.path')
r2_desk=$(cd "$repo2" && BP3_ROOT="$repo2" BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 harness desk prepare --quest cross-q2 | jq -r '.path')
echo "dirty2" > "$r2_desk/dirty.txt"
all_out=$(hdesk list --all)
echo "$all_out" | jq -e '.ok == true and .all == true and ([.worktrees[] | select(.run_id == "quest-cross-q1" and .repo == "repo" and .dirty == false and .missing == false)] | length == 1) and ([.worktrees[] | select(.run_id == "quest-cross-q2" and .repo == "repo2" and .dirty == true and .missing == false)] | length == 1)' >/dev/null \
  || fail "cross-repo desk list --all: $all_out"
all_filt=$(hdesk list --all --quest cross-q2)
echo "$all_filt" | jq -e '.ok == true and .all == true and (.worktrees | length) == 1 and .worktrees[0].run_id == "quest-cross-q2"' >/dev/null \
  || fail "cross-repo desk list --all --quest filter: $all_filt"
rm "$r2_desk/dirty.txt"
hdesk release --quest cross-q1 >/dev/null
(cd "$repo2" && BP3_ROOT="$repo2" BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 harness desk release --quest cross-q2 >/dev/null)
[ ! -e "$repo_dir/.meta" ] || fail "cross-repo desks created .meta/"
: "$r1_desk"

# --- Ticket #37(3): bp3 harness desk prune surfaces W_WORKTREE_PRUNE_FAILED on EPERM ---
eperm_desk=$(hdesk prepare --quest epermq | jq -r '.path')
mv "$eperm_desk" "$work/moved-epermq"
[ ! -e "$eperm_desk" ] || fail "failed to move epermq desk aside"
chmod 555 "$work/repo/.git/worktrees/epermq" "$work/repo/.git/worktrees"
eperm_out=$(hdesk prune)
chmod 755 "$work/repo/.git/worktrees" "$work/repo/.git/worktrees/epermq"
echo "$eperm_out" | jq -e '.ok == true and (.warnings | length) == 1 and .warnings[0].code == "W_WORKTREE_PRUNE_FAILED" and (.warnings[0].stale_desks | length) >= 1 and (.deleted_branches | index("quest/epermq")) == null' >/dev/null \
  || fail "desk prune EPERM warning: $eperm_out"
git show-ref --verify --quiet refs/heads/quest/epermq || fail "desk prune deleted branch while stale registration survived"
# Once .git/worktrees is writable again, desk prune clears the stale registration with zero warnings
recover_out=$(hdesk prune)
echo "$recover_out" | jq -e '.ok == true and (has("warnings") | not)' >/dev/null \
  || fail "desk prune recovery had unexpected warnings: $recover_out"
if git worktree list --porcelain | grep -q "epermq"; then
  fail "desk prune recovery left stale epermq worktree entry"
fi
git branch -d quest/epermq >/dev/null

# --- Ticket #54: sandbox read-only .git/worktrees fallback on desk release ---
ro_desk=$(hdesk prepare --quest rorelq | jq -r '.path')
chmod 555 "$work/repo/.git/worktrees/rorelq" "$work/repo/.git/worktrees"
ro_out=$(hdesk release --quest rorelq)
chmod 755 "$work/repo/.git/worktrees" "$work/repo/.git/worktrees/rorelq"
echo "$ro_out" | jq -e '.ok == true and .released == true and .removed == true and .metadata_pending == true and (.warning | contains("W_WORKTREE_METADATA_PENDING"))' >/dev/null \
  || fail "sandbox desk release metadata_pending: $ro_out"
[ ! -e "$ro_desk" ] || fail "sandbox desk release left desk directory behind"
[ "$(sqlite3 "$BP3_DB" "SELECT COUNT(*) FROM desks WHERE run_id='quest-rorelq';")" = "0" ] \
  || fail "sandbox desk release leaked SQLite desk row"
hdesk prune >/dev/null
hdesk list --quest rorelq | jq -e '(.worktrees | length) == 0' >/dev/null \
  || fail "desk prune did not clear pending worktree metadata"
git branch -d quest/rorelq >/dev/null

# --- Ticket #75: bp3 harness desk prune protects active map-* desks and never deletes same-slug quest/<slug> ---
mkdir -p "$work/repo/docs/maps/activemap" "$work/repo/docs/maps/termmap"
cat > "$work/repo/docs/maps/activemap/map.json" <<'EOF'
{"version":1,"map":"activemap","title":"Active Map","tldr":"Keep active map desk alive during desk prune.","status":"proposed","tracks":[{"id":"t1","quests":[]}]}
EOF
cat > "$work/repo/docs/maps/termmap/map.json" <<'EOF'
{"version":1,"map":"termmap","title":"Terminal Map","tldr":"Release terminal map desk cleanly during desk prune.","status":"landed","tracks":[{"id":"t1","quests":[]}]}
EOF
git add docs/maps/activemap/map.json docs/maps/termmap/map.json && git commit -qm "docs: map prune fixtures"
# Create a same-slug quest/termmap branch at master to prove releasing map-termmap NEVER deletes quest/termmap
git branch quest/termmap master
# 1. Active 0-commit map desk (map/activemap sits right at master, maps.status='active' in SQLite)
act_map_desk=$(hdesk prepare --map activemap | jq -r '.path')
# 2. Terminal (landed) 0-commit map desk
term_map_desk=$(hdesk prepare --map termmap | jq -r '.path')
sqlite3 "$BP3_DB" "UPDATE maps SET status='landed' WHERE slug='termmap';"
mp_dry=$(hdesk prune --dry-run)
echo "$mp_dry" | jq -e '.ok == true and ([.kept[] | select(.run_id == "map-activemap" and .reason == "active")] | length) == 1 and (.released | index("map-termmap")) != null and (.deleted_branches | index("map/termmap")) != null and (.deleted_branches | index("quest/termmap")) == null' >/dev/null \
  || fail "map prune dry-run mismatch: $mp_dry"
mp_real=$(hdesk prune)
echo "$mp_real" | jq -e '.ok == true and ([.kept[] | select(.run_id == "map-activemap" and .reason == "active")] | length) == 1 and (.released | index("map-termmap")) != null and (.deleted_branches | index("map/termmap")) != null and (.deleted_branches | index("quest/termmap")) == null' >/dev/null \
  || fail "map prune real mismatch: $mp_real"
[ -d "$act_map_desk" ] || fail "desk prune removed active map desk"
[ ! -e "$term_map_desk" ] || fail "desk prune left terminal map desk on disk"
git show-ref --verify --quiet refs/heads/map/activemap || fail "desk prune deleted active map/activemap branch"
if git show-ref --verify --quiet refs/heads/map/termmap; then fail "desk prune left terminal merged map/termmap branch"; fi
git show-ref --verify --quiet refs/heads/quest/termmap || fail "desk prune erroneously deleted same-slug quest/termmap branch"
# 3. Missing-path (rebooted) active map desk clears stale record WITHOUT deleting active map/activemap branch
rm -rf "$act_map_desk"
mp_reboot=$(hdesk prune)
echo "$mp_reboot" | jq -e '.ok == true and (.released | index("map-activemap")) != null and (.deleted_branches | index("map/activemap")) == null' >/dev/null \
  || fail "rebooted active map prune deleted branch: $mp_reboot"
git show-ref --verify --quiet refs/heads/map/activemap || fail "rebooted active map prune deleted map/activemap branch"
# 4. Canceled map desk is released (deleting map/canmap while preserving same-slug quest/canmap),
#    and SQLite-absent proposed map.json fallback keeps the map desk alive.
mkdir -p "$work/repo/docs/maps/canmap" "$work/repo/docs/maps/propmap"
cat > "$work/repo/docs/maps/canmap/map.json" <<'EOF'
{"version":1,"map":"canmap","title":"Canceled Map","tldr":"Release canceled map desk cleanly.","status":"canceled","tracks":[{"id":"t1","quests":[]}]}
EOF
cat > "$work/repo/docs/maps/propmap/map.json" <<'EOF'
{"version":1,"map":"propmap","title":"Proposed Map","tldr":"Keep proposed map desk alive when SQLite row absent.","status":"proposed","tracks":[{"id":"t1","quests":[]}]}
EOF
git add docs/maps/canmap/map.json docs/maps/propmap/map.json && git commit -qm "docs: canceled and proposed map fixtures"
git branch quest/canmap master
can_map_desk=$(hdesk prepare --map canmap | jq -r '.path')
sqlite3 "$BP3_DB" "UPDATE maps SET status='canceled' WHERE slug='canmap';"
prop_map_desk=$(hdesk prepare --map propmap | jq -r '.path')
sqlite3 "$BP3_DB" "DELETE FROM maps WHERE slug='propmap';"
mp_can=$(hdesk prune)
echo "$mp_can" | jq -e '.ok == true and (.released | index("map-canmap")) != null and (.deleted_branches | index("map/canmap")) != null and (.deleted_branches | index("quest/canmap")) == null and ([.kept[] | select(.run_id == "map-propmap" and .reason == "active")] | length) == 1' >/dev/null \
  || fail "canceled/proposed map prune mismatch: $mp_can"
[ ! -e "$can_map_desk" ] && [ -d "$prop_map_desk" ] || fail "canceled/proposed map disk mismatch"
git show-ref --verify --quiet refs/heads/quest/canmap || fail "canceled map prune deleted same-slug quest/canmap"
hdesk release --map propmap >/dev/null
# Clean up fixture branches
git branch -d map/activemap map/propmap quest/termmap quest/canmap >/dev/null

# Deferred preparation: failed desk acquisition spends a number, not a revision.
mkdir -p plans
cp "$root/plans/default.yaml" plans/
printf '%s\n' '{"version":1,"repo":"desk-fx","lifecycle":"alpha","execution":{"gate":"./gate"}}' > backpack.json
printf '%s\n' '#!/bin/sh' 'test -f a.txt' > gate
chmod +x gate
git add plans/default.yaml backpack.json gate
git commit -qm 'commit approved review policy'
review() { BP3_Q_BIN="$work/repo/g-bin" ./bin/bp3 q "$@"; }
review c retryq >/dev/null
review retryq c node-retry >/dev/null
echo next >> a.txt
git commit -qam candidate
candidate=$(git rev-parse HEAD)
retry() { review retryq n node-retry "$@"; }
retry e handoff --commit "$candidate" --reason ready >/dev/null
retry r | jq -e '.preparation.next_attempt == 1 and (.revisions|length)==1' >/dev/null
hdesk prepare foreign node-retry --run grade-node-retry-c1-a1 --commit "$candidate" >/dev/null
if out=$(retry prepare-grades --attempt 1); then fail "adopted foreign run"; fi
jq -e '.error.code=="E_WORKTREE" and .error.facts.handoff_committed and .error.facts.next_attempt==2' <<<"$out" >/dev/null
if retry prepare-grades --attempt 1 >/dev/null; then fail "reused reservation"; fi
retry r | jq -e '.preparation.status=="reserved" and .preparation.next_attempt==2' >/dev/null
brief_dir="$repo_dir/briefs/retryq/node-retry"
mkdir -p "$brief_dir"
touch "$brief_dir/c1-a2-correctness.md"
if out=$(retry prepare-grades --attempt 2); then fail "overwrote pre-existing brief"; fi
jq -e '.error.facts.handoff_committed and .error.facts.next_attempt==3' <<<"$out" >/dev/null
retry r | jq -e '.preparation.next_attempt==3' >/dev/null
prep=$(retry prepare-grades --attempt 3)
dir=$(jq -r .grade_prep.binding.directory <<<"$prep")
if retry prepare-grades --attempt 4 >/dev/null; then fail "lost dispatch history"; fi
retry r | jq -e '.preparation.next_attempt==4' >/dev/null
jq '.grade_prep.binding | {binding:.id,launches:[.roles[] | {role,model,brief_digest,child_id:("child-"+.role)}]}' <<<"$prep" > "$dir/dispatch.json"
prep4=$(retry prepare-grades --attempt 4)
echo "$prep4" | jq -e '.grade_prep.binding.previous | index("child-correctness")!=null' >/dev/null
retry r | jq -e '.preparation.status=="prepared" and .preparation.next_attempt==5 and (.revisions|length)==1' >/dev/null

dir4=$(jq -r .grade_prep.binding.directory <<<"$prep4")
jq '.grade_prep.binding | {binding:.id,launches:[.roles[] | {role,model,brief_digest,child_id:"not-launched"}]}' <<<"$prep4" > "$dir4/dispatch.json"
rm "$dir/dispatch.json"
if out=$(retry prepare-grades --attempt 5); then fail "forgot oldest launch"; fi
jq -e '.error.code=="E_HUMAN_REQUIRED" and .error.facts.next_attempt==5' <<<"$out" >/dev/null

# A scratch owner rebind cannot silently turn a Book node into an ad hoc node.
mkdir -p docs/quests/rebind
printf '%s\n' '{"version":1,"quest":"rebind","status":"proposed","date":"2026-12-18","title":"Rebind","tldr":"Preserve review.","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"node-book-1-keep","title":"Keep","tldr":"Keep gate.","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["./gate"],"done_when":"d"}}]}}' > docs/quests/rebind/quest.json
git add docs/quests/rebind/quest.json
git commit -qm 'declare node'
review c --file docs/quests/rebind/quest.json >/dev/null
book() { review rebind n node-book-1-keep e "$@"; }
book block --reason test >/dev/null
BP3_DECIDER=human book resume --commit "$candidate" --reason fixture >/dev/null
echo change >> a.txt
git commit -qam 'change'
if out=$(book handoff --commit "$(git rev-parse HEAD)" --prepare-grades --reason test); then fail "lost declaration"; fi
jq -e '.error.code=="E_HUMAN_REQUIRED" and .error.facts.next_attempt==1' <<<"$out" >/dev/null

) &
desks_pid=$!

# Interrupt the actual wave writer at both Git boundaries. No DB edits,
# production fault flags or test-only allocation path.
(
  cd "$work"
  mkdir -p review/{docs/maps/last,docs/quests/sink,plans} review-bin review-home
  cd review
  export HOME="$work/review-home" BP3_ROOT="$PWD" BP3_DB="$work/review.sqlite" BP3_DESKS_DIR="$work/review-desks"
  review_bin="$root/_build/default/src/quest/main.exe"
  cp "$root/plans/default.yaml" plans/
  # shellcheck source=test/grade-evidence.sh
  source "$root/test/grade-evidence.sh"
  git init -qb master
  git config user.email t@t.t; git config user.name t
  fixture_policy review
  echo 'echo "checks: ok 1/1"' >>fixture-gate
  cat >docs/maps/last/map.json <<'EOF'
{"version":1,"id":"last","title":"Last","context":"c","status":"proposed","tldr":"t",
 "tracks":[{"id":"integration","title":"Last"}],
 "quests":[{"slug":"sink","track":"integration","summary":"b","owns":["final"]}]}
EOF
  cat >docs/quests/sink/quest.json <<'EOF'
{"version":1,"quest":"sink","status":"proposed","date":"2026-11-30","title":"Sink","tldr":"t","bump":"patch",
 "chapters":{"nodes":[{"id":"one","title":"one","kind":"code","intent":"i","output":"o",
  "acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}
EOF
  git add .; git commit -qm approved
  git switch -qc map/last
# Exercise all terminal interruption boundaries using the real Git child.
terminal_cases() {
  local source="$work/terminal-template" real scenario base dir run desk first second original_path=$PATH
  local BP3_ROOT BP3_DB BP3_DESKS_DIR
  real=$(command -v git)
  mkdir "$work/start-bin"
  cat >"$work/start-bin/git" <<'GIT'
#!/bin/sh
set -eu
stop() { kill -9 "$(cat "$base/pid")"; exit 1; }
if test "$scenario" = reserve && test -f "$base/armed"; then stop; fi
if test "$scenario" = locked; then
  for lock in "$base"/repo/.git/worktrees/*/HEAD.lock; do
    if test -f "$lock" && test -f "${lock%/*}/index.lock"; then stop; fi
  done
fi
case " $* " in
  *' show-ref --verify --quiet refs/heads/quest/sink ') touch "$base/armed" ;;
  *' rev-parse --verify refs/heads/quest/sink ')
    if test "$scenario" = retire && test ! -e "$desk" && test -f .git/refs/heads/quest/sink.lock; then stop; fi ;;
  *' worktree add '*)
    case "$scenario" in
      activation)
        if PATH="$original" "$candidate" map start last >"$base/activation"; then exit 1; fi ;;
      seed) stop ;;
      allocate) "$real" "$@"; stop ;;
      swap)
        "$real" branch -D quest/sink >"$base/swapped"
        "$real" branch quest/sink master ;;
      cancel|dirty|drift|replace|retire)
        "$real" "$@"
        if test "$scenario" = dirty; then echo keep >"$desk/local"; fi
        if test "$scenario" != cancel && test "$scenario" != dirty; then
          "$real" commit --allow-empty -qm drift
        else
          PATH="$original" "$candidate" map cancel last --reason race >"$base/canceled"
        fi
        exit 0 ;;
    esac ;;
esac
exec "$real" "$@"
GIT
  chmod +x "$work/start-bin/git"
  for scenario in reserve seed allocate locked init cancel dirty drift replace retire foreign activation; do
    base="$work/start-$scenario"
    dir="$base/repo"
    mkdir "$base"; cp -R "$source" "$dir"
    cd "$dir"
    # shellcheck disable=SC2031 # Each child deliberately owns its own repository and ledger.
    export BP3_ROOT="$dir" BP3_DB="$base/db" BP3_DESKS_DIR="$base/desks"
    if test "$scenario" = activation; then
      original="$original_path" PATH="$work/start-bin:$PATH" real="$real" scenario="$scenario" \
        candidate="$review_bin" base="$base" "$review_bin" worktree prepare --quest sink --base map/last >/dev/null
      jq -e '.error.code=="E_STALE_WORLD"' "$base/activation" >/dev/null
      "$review_bin" map r last | jq -e '.map_events==[]' >/dev/null
      continue
    fi
    "$review_bin" map start last >/dev/null
    run=$("$review_bin" worktree derive sink one R1 | jq -er .path)
    desk="${run%/runs/*}/quests/sink"
    init=(q c --file docs/quests/sink/quest.json --base map/last)
    start=(harness d prepare --quest sink --base map/last)
    case "$scenario" in
      init|foreign)
        "$review_bin" "${init[@]}" | jq -e '.dispatch==false' >/dev/null
        test ! -e "$desk"
        if test "$scenario" = foreign; then
          git worktree add -q -b quest/sink "$desk" HEAD
          if "$review_bin" "${start[@]}" >/dev/null; then fail "adopted foreign checkout"; fi
          git -C "$desk" status --porcelain
          continue
        fi ;;
      *)
        if original="$original_path" PATH="$work/start-bin:$PATH" real="$real" scenario="$scenario" \
           candidate="$review_bin" base="$base" desk="$desk" \
           bash -c 'echo $$ >"$base/pid"; exec "$@"' _ "$review_bin" "${init[@]}" --prepare-desk >"$base/refused"; then
          fail "unexpected dispatch at $scenario"
        fi
        "$review_bin" map r last | jq -e '
          ([.map_events[]|select(.edge=="wave_start" and .quest=="sink")]|length)==1 and
          all(.map_events[];.edge!="quest_started")' >/dev/null
        if test "$scenario" = reserve; then
          if "$review_bin" q r sink >/dev/null; then fail "seeded before reservation"; fi
        else
          "$review_bin" q r sink | jq -e '(.nodes|length)==1' >/dev/null
        fi
        case "$scenario" in
          dirty) grep -q keep "$desk/local"; continue ;;
          drift|cancel|replace|retire)
            test ! -e "$desk"
            test "$(git rev-parse quest/sink)" = "$(git rev-parse master)"
            if test "$scenario" = cancel; then continue; fi
            git reset --hard -q master
            if test "$scenario" = retire; then
              test -f .git/refs/heads/quest/sink.lock
              test .git/refs/heads/quest/sink.lock -ef .git/bp3-terminal-*/locked
            elif test "$scenario" = replace; then
              if PATH="$work/start-bin:$PATH" real="$real" scenario=swap base="$base" \
                "$review_bin" "${start[@]}" >"$base/refused"; then fail "dispatched on replacement ref"; fi
              test -s "$base/swapped"; test -f "$desk/.git"
              if "$review_bin" "${start[@]}" >/dev/null; then fail "adopted replacement on retry"; fi
              "$review_bin" map r last | jq -e 'all(.map_events[];.edge!="quest_started")' >/dev/null
              test "$(git -C "$desk" rev-parse HEAD)" = "$(git rev-parse master)"
              continue
            elif test "$scenario" = drift; then
              git worktree add -q "$base/competitor" quest/sink
              echo keep >>"$base/competitor/fixture-gate"
              if "$review_bin" "${start[@]}" >/dev/null; then fail "reclaimed busy branch"; fi
              test "$(git -C "$base/competitor" rev-parse HEAD)" = "$(git rev-parse master)"
              grep -q keep "$base/competitor/fixture-gate"
              git -C "$base/competitor" restore fixture-gate
              git worktree remove "$base/competitor"
              echo foreign >.git/refs/heads/quest/sink.lock
              if "$review_bin" "${start[@]}" >"$base/locked"; then fail "ignored foreign ref lock"; fi
              grep -q foreign .git/refs/heads/quest/sink.lock
              rm .git/refs/heads/quest/sink.lock
            fi ;;
          locked)
            admin=$(git -C "$desk" rev-parse --absolute-git-dir)
            test "$admin/HEAD.lock" -ef "$admin/locked"
            test "$admin/index.lock" -ef "$admin/locked" ;;
          allocate)
            admin=$(git -C "$desk" rev-parse --absolute-git-dir)
            echo foreign >"$admin/index.lock"
            if "$review_bin" "${start[@]}" >/dev/null; then fail "ignored foreign lock"; fi
            grep -q foreign "$admin/index.lock"
            rm "$admin/index.lock" ;;
          *) test ! -e "$desk" ;;
        esac ;;
    esac
    if test "$scenario" = init; then
      "$review_bin" "${start[@]}" >"$base/first" &
    else
      "$review_bin" "${init[@]}" --prepare-desk >"$base/first" &
    fi
    first=$!
    "$review_bin" "${init[@]}" --prepare-desk >"$base/second" &
    second=$!
    wait "$first"; wait "$second"
    jq -se 'map(.dispatch)|sort==[false,true]' "$base/first" "$base/second" >/dev/null
    "$review_bin" "${start[@]}" | jq -e '.dispatch==false and .existing' >/dev/null
    "$review_bin" map r last | jq -e '
      ([.map_events[]|select(.edge=="quest_started")]|length)==1' >/dev/null
    test "$(git -C "$desk" rev-parse HEAD)" = "$(git rev-parse map/last)"
  done
}
cp -R "$PWD" "$work/terminal-template"
terminal_cases &
terminal_pid=$!

  "$review_bin" map start last >/dev/null
  "$review_bin" q c --file docs/quests/sink/quest.json --base map/last >/dev/null
  git switch -qc quest/sink
  echo yes >final
  mkdir nested; ln -s ../final nested/link
  git add final nested; git commit -qm final
  "$review_bin" q sink n one e handoff --commit HEAD --reason built >/dev/null
  # shellcheck disable=SC2329
  review_q() { "$review_bin" q "$@"; }
  fixture_grade review_q sink n one e grade --verdict ship --reason fixture >/dev/null
  git switch -q map/last; git merge -q --no-ff -m assembled quest/sink
  sha=$(git rev-parse HEAD)
  "$review_bin" map merged last --quest sink --commit "$sha" --reason assembled >/dev/null
  index="$work/phase"
  wave=(map wave-pass last --wave 1 --commit "$sha" --reason fixture --evidence "$index")
  review_gate() {
    echo '{"phase":"open"}' >"$index"
    "$review_bin" "${wave[@]}" >"$work/open"
    dir=$(jq -er .directory "$work/open")
    mkdir -p "$dir"
    jq --arg out "$(./fixture-gate)" '{attempt,binding,command:.candidate.gate,exit:0,output:$out,
       head_before:.candidate.source,head_after:.candidate.source,clean_before:true,clean_after:true}' "$work/open" >"$dir/gate.json"
    jq '{binding,revision:.candidate.source,baseline:.candidate.reference,series:[]}' "$work/open" >"$dir/checks.json"
    jq --arg a "$(shasum -a 256 "$dir/gate.json"|awk '{print $1}')" --arg b "$(shasum -a 256 "$dir/checks.json"|awk '{print $1}')" \
      '{binding,files:{"gate.json":$a,"checks.json":$b}}' "$work/open" >"$dir/retained.json"
    jq '{phase:"gate",attempt,gate:"gate.json",checks:"checks.json"}' "$work/open" >"$index"
  }
  review_gate
  real=$(command -v git)
  cat >"$work/review-bin/git" <<'EOF'
#!/bin/sh
await_file() {
  n=0
  while test ! -e "$1"; do
    n=$((n+1))
    if test "$n" -gt 500; then echo "timeout waiting for $1" >&2; exit 1; fi
    sleep .02
  done
}
if test -n "$dirty" && test -e "$dirty/review.md" && test ! -e "$dirty/changed"; then
  echo changed >>"$dirty/desk/final"
  touch "$dirty/changed"
fi
case " $* " in
  *' --git-common-dir '*)
    if test -n "$contender"; then touch "$contender/ready"; fi ;;
  *' status '*)
    if test -n "$swap" && test "$2" = "$swap/desk"; then
      "$real" "$@" && "$real" -C "$swap/desk" switch -qc '(detached)' HEAD
      exit $?
    fi
    if test -n "$late$race$stage" && test "${2##*/}" = desk; then
      admin=$("$real" -C "$2" rev-parse --absolute-git-dir) || exit 1
      if test ! -e "$admin/index.lock"; then exec "$real" "$@"; fi
    fi
    if test -n "$late" && test "$2" = "$late/desk"; then
      "$real" "$@" || exit 1
      echo preserve >"$late/desk/private.ignored"
      exit 0
    fi
    if test -n "$race" && test "$2" = "$race/desk"; then
      touch "$race/fenced"
      await_file "$race/go"
      "$real" "$@" || exit 1
      if "$real" -C "$2" switch -qc late HEAD 2>"$race/switch"; then
        touch "$race/switched"
      fi
      if "$real" -C "$2" update-ref --no-deref HEAD master 2>"$race/conflict"; then
        touch "$race/switched"
      fi
      exit 0
    fi
    if test -n "$stage" && test "$2" = "$stage/desk"; then
      "$real" "$@" || exit 1
      if "$real" worktree move "$2" "$stage/moved" 2>"$stage/blocked"; then
        "$real" worktree move "$stage/foreign" "$2" || exit 1
      fi
      if "$real" -C "$2" rm --cached final >"$stage/output" 2>"$stage/conflict"; then
        touch "$stage/staged"
      fi
      exit 0
    fi
    if test -n "$drift" && test -f "$drift/review.md" && test "$2" = "$drift/desk"; then
      "$real" update-ref refs/heads/master "$tip" || exit 1
    fi ;;
  *' rev-parse --absolute-git-dir ')
    if test "$nested" = pointer || test "$nested" = regular; then
      if test "$2" != .; then exec "$real" "$@"; fi
      "$real" "$@" || exit 1
      mv .git "$replace/pointer" || exit 1
      if test "$nested" = regular; then
        mv "$replace/linked/.git" "$replace/linked/notes" . || exit 1
        exec "$real" -C "$replace/other" worktree repair "$replace/desk" >/dev/null
      fi
      mkdir .git || exit 1
      exec "$real" -C "$replace/other" worktree move "$replace/linked" "$replace/desk/.git/new"
    fi
    if test -n "$replace" && test "$2" = "$replace/desk"; then
      "$real" "$@" || exit 1
      test -f "$admin/locked" && test -f "$admin/HEAD.lock" && test -f "$admin/index.lock" || exit 1
      if test "$nested" = yes; then
        "$real" -C "$replace/other" worktree move "$replace/linked" "$2/nested/new"
      else
        mv "$2" "$replace/original" && "$real" -C "$replace/other" worktree move "$replace/linked" "$2"
      fi
      exit $?
    fi ;;
  *' worktree list --porcelain -z '*)
    if test -n "$rewrite"; then
      # A writer can retain an open pointer across the rename. Rewrite
      # the same inode after validation; no replacement via mv.
      mv "$rewrite/linked/.git" "$rewrite/linked/notes" "$rewrite/desk/" || exit 1
      "$real" -C "$rewrite/other" worktree repair "$rewrite/desk" >/dev/null || exit 1
      for pointer in "$rewrite"/.dispose-*/registration; do
        test -f "$pointer" || exit 1
        cat "$rewrite/desk/.git" >"$pointer" || exit 1
      done
      mv "$rewrite/desk/.git" "$rewrite/old-pointer" || exit 1
    fi
    if test -n "$held"; then
      touch "$held/write"
      await_file "$held/written"
    fi
    if test -n "$edit"; then
      for file in "$edit"/.dispose-*/files/final; do test -f "$file" || exit 1; done
      touch -r "$file" "$edit/time" || exit 1
      echo new >"$file" && touch -r "$edit/time" "$file" || exit 1
    fi
    if test -n "$reuse"; then
      "$real" worktree prune --expire now || exit 1
      "$real" worktree add -q --detach "$reuse/desk" master || exit 1
      echo retain >"$reuse/desk/private.ignored"
    fi
    if test -n "$retiring"; then
      "$real" worktree prune --expire now || exit 1
      touch "$retiring/removed"
      kill -KILL "$(cat "$writer")"
      exit 1
    fi
    ;;
esac
if test -n "$race"; then
  case " $* " in
    *' worktree list --porcelain -z '*)
      "$real" "$@" || exit 1
      "$real" update-ref refs/heads/master HEAD
      exit $? ;;
  esac
fi
if test -e "$cut"; then
  kill -KILL "$(cat "$writer")"
  exit 1
fi
exec "$real" "$@"
EOF
  chmod +x "$work/review-bin/git"
  interrupt() {
    PATH="$work/review-bin:$PATH" real="$real" cut="$dir/$1" writer="$work/writer" \
      bash -c 'echo $$ >"$writer"; exec "$@"' _ "$review_bin" "${wave[@]}" >"$work/lost" && fail "did not interrupt $1"
    test -e "$dir/$1" && test ! -s "$work/lost"
  }
  if PATH="$work/review-bin:$PATH" real="$real" dirty="$dir" "$review_bin" "${wave[@]}" >"$work/refused"; then
    fail "dispatched after late edit"
  fi
  grep -q changed "$dir/desk/final"
  jq -e '.error.code=="E_WORKTREE" and .prompt_stub==null' "$work/refused" >/dev/null
  review_gate
  approved=$(git rev-parse master)
  if PATH="$work/review-bin:$PATH" real="$real" drift="$dir" tip="$sha" "$review_bin" "${wave[@]}" >"$work/refused"; then
    fail "dispatched after ref drift"
  fi
  test "$(git rev-parse master)" = "$sha"
  jq -e '.error.code=="E_STALE_WORLD" and .prompt_stub==null' "$work/refused" >/dev/null
  git branch -f master "$approved"
  review_gate
  interrupt desk/.git
  test ! -e "$dir/review.md"
  admin=$(git -C "$dir/desk" rev-parse --absolute-git-dir)
  interrupt review.md
  cp "$dir/review.md" "$work/original"
  "$review_bin" "${wave[@]}" | jq -e '.dispatch and .pending and .prompt_stub' >/dev/null
  cmp "$dir/review.md" "$work/original"
  test "$admin" = "$(git -C "$dir/desk" rev-parse --absolute-git-dir)"
  if "$review_bin" "${wave[@]}" >"$work/retry"; then fail "redispatched"; fi
  jq -e '.ok==false and .prompt_stub==null' "$work/retry" >/dev/null
  echo '{"phase":"open"}' >"$index"
  if "$review_bin" "${wave[@]}" >/dev/null; then fail "unknown delivery"; fi
  echo '{"child_id":"not-launched"}' >"$dir/dispatch.json"
  echo dirty >>"$dir/desk/final"
  if "$review_bin" "${wave[@]}" >/dev/null; then fail "discarded dirty desk"; fi
  grep -q dirty "$dir/desk/final"

  review_gate
  "$review_bin" "${wave[@]}" >/dev/null
  echo '{"child_id":"not-launched"}' >"$dir/dispatch.json"
  echo '{"phase":"open"}' >"$index"
  if PATH="$work/review-bin:$PATH" real="$real" swap="$dir" "$review_bin" "${wave[@]}" >"$work/refused"; then
    fail "discarded unrelated checkout"
  fi
  jq -e '.error.code=="E_WORKTREE"' "$work/refused" >/dev/null
  test "$(git -C "$dir/desk" branch --show-current)" = '(detached)'

  abandon_review() {
    review_gate
    "$review_bin" "${wave[@]}" >/dev/null
    echo '{"child_id":"not-launched"}' >"$dir/dispatch.json"
    echo '{"phase":"open"}' >"$index"
  }
  abandon_review
  echo '*.ignored' >>.git/info/exclude
  if PATH="$work/review-bin:$PATH" real="$real" late="$dir" "$review_bin" "${wave[@]}" >"$work/refused"; then
    fail "discarded late ignored file"
  fi
  jq -e '.error.code=="E_WORKTREE"' "$work/refused" >/dev/null
  grep -q preserve "$dir/desk/private.ignored"
  abandon_review
  # Retire leaves, not the containing directory: a late registration
  # under that directory must never travel into the archive.
  if stat -c '%i' . >/dev/null 2>&1; then
    inode() { stat -c '%i' "$1"; }
  else
    inode() { stat -f '%i' "$1"; }
  fi
  nested_id=$(inode "$dir/desk/nested")
  (
    cd "$dir/desk"
    touch "$dir/holding"
    for _ in {1..500}; do
      if test -e "$dir/write"; then
        echo preserve >private.ignored
        touch "$dir/written"
        exit 0
      fi
      sleep .02
    done
    fail "timeout waiting for retained cwd write signal"
  ) &
  holder=$!
  for _ in {1..500}; do
    test ! -e "$dir/holding" || break
    sleep .02
  done
  test -e "$dir/holding" || fail "timeout waiting for retained cwd"
  if PATH="$work/review-bin:$PATH" real="$real" held="$dir" "$review_bin" "${wave[@]}" >"$work/refused"; then
    fail "missed write through retained working directory"
  fi
  wait "$holder"
  jq -e '.error.code=="E_WORKTREE"' "$work/refused" >/dev/null
  grep -q preserve "$dir/desk/private.ignored"
  test "$nested_id" != "$(inode "$dir"/.dispose-*/files/nested)"
  test -L "$dir"/.dispose-*/files/nested/link
  test -f "$dir"/.dispose-*/registration
  abandon_review
  if PATH="$work/review-bin:$PATH" real="$real" edit="$dir" "$review_bin" "${wave[@]}" >"$work/refused"; then
    fail "missed same-size edit with restored timestamp"
  fi
  jq -e '.error.code=="E_WORKTREE"' "$work/refused" >/dev/null
  grep -qx new "$dir"/.dispose-*/files/final
  abandon_review
  if PATH="$work/review-bin:$PATH" real="$real" reuse="$dir" "$review_bin" "${wave[@]}" >"$work/refused"; then
    fail "accepted reused retirement path"
  fi
  jq -e '.error.code=="E_WORKTREE"' "$work/refused" >/dev/null
  grep -qx retain "$dir/desk/private.ignored"
  test "$(git -C "$dir/desk" rev-parse HEAD)" = "$approved"
  abandon_review
  admin=$(git -C "$dir/desk" rev-parse --absolute-git-dir)
  echo busy >"$admin/index.lock"
  if "$review_bin" "${wave[@]}" >"$work/refused"; then fail "ignored busy index"; fi
  jq -e '.error.code=="E_WORKTREE"' "$work/refused" >/dev/null
  grep -qx busy "$admin/index.lock"
  test -f "$dir/desk/final"
  abandon_review
  admin=$(git -C "$dir/desk" rev-parse --absolute-git-dir)
  if PATH="$work/review-bin:$PATH" real="$real" retiring="$dir" writer="$work/writer" \
      bash -c 'echo $$ >"$writer"; exec "$@"' _ "$review_bin" "${wave[@]}" >"$work/lost"; then
    fail "expected interrupted retirement"
  fi
  test -f "$dir/removed"
  git worktree add -q --detach "$dir/desk" master
  test "$admin" = "$(git -C "$dir/desk" rev-parse --absolute-git-dir)"
  test -f "$dir"/.dispose-*/registration
  for archive in "$dir"/.dispose-*/files; do
    test ! -e "$archive/.git" && test -L "$archive/nested/link"
    if git -C "$archive" rev-parse --absolute-git-dir >/dev/null 2>&1; then fail "stale registration"; fi
  done
  if "$review_bin" "${wave[@]}" >"$work/refused"; then fail "accepted unrelated replacement"; fi
  jq -e '.error.code=="E_WORKTREE"' "$work/refused" >/dev/null
  test "$admin" = "$(git -C "$dir/desk" rev-parse --absolute-git-dir)"
  git worktree remove "$dir/desk"
  abandon_review
  git worktree add -q --detach "$dir/foreign" master
  foreign=$(git -C "$dir/foreign" rev-parse --absolute-git-dir)
  echo staged >"$dir/foreign/notes"
  git -C "$dir/foreign" add notes
  echo unstaged >"$dir/foreign/notes"
  PATH="$work/review-bin:$PATH" real="$real" stage="$dir" "$review_bin" "${wave[@]}" >/dev/null
  test ! -e "$dir/moved"
  grep -qi locked "$dir/blocked"
  test "$foreign" = "$(git -C "$dir/foreign" rev-parse --absolute-git-dir)"
  test staged = "$(git -C "$dir/foreign" show :notes)"
  grep -qx unstaged "$dir/foreign/notes"
  test ! -e "$dir/staged"
  grep -q index.lock "$dir/conflict"
  test ! -e "$dir/desk"

  for nested in no yes pointer regular rewrite; do
  abandon_review
  admin=$(git -C "$dir/desk" rev-parse --absolute-git-dir)
  git clone -q --local . "$dir/other"
  git -C "$dir/other" worktree add -q --relative-paths --detach "$dir/linked" HEAD
  foreign=$(git -C "$dir/linked" rev-parse --absolute-git-dir)
  echo staged >"$dir/linked/notes"
  git -C "$dir/linked" add notes
  echo unstaged >"$dir/linked/notes"
  replace="$dir"
  rewrite=
  if test "$nested" = rewrite; then
    replace=
    rewrite="$dir"
    pointer_id=$(inode "$dir/desk/.git")
  fi
  if PATH="$work/review-bin:$PATH" real="$real" replace="$replace" rewrite="$rewrite" admin="$admin" nested="$nested" "$review_bin" "${wave[@]}" >"$work/refused"; then
    fail "accepted raw checkout replacement"
  fi
  jq -e '.error.code=="E_WORKTREE"' "$work/refused" >/dev/null
  original="$dir/original"
  replacement="$dir/desk"
  if test "$nested" = yes; then
    original="$dir/desk"
    replacement="$dir/desk/nested/new"
  fi
  if test "$nested" = rewrite; then
    test "$pointer_id" = "$(inode "$dir/desk/.git")" || fail "lost rewritten registration"
    test "$pointer_id" = "$(inode "$dir"/.dispose-*/registration)"
    cmp "$dir/old-pointer" "$replacement/.git"
  elif test "$nested" = pointer || test "$nested" = regular; then
    if test "$nested" = pointer; then replacement="$dir/desk/.git/new"; fi
    grep -Fx "gitdir: $admin" "$dir/pointer" >/dev/null
    test -f "$dir"/.dispose-*/registration
    test ! -s "$dir"/.dispose-*/registration
  else
    test "$admin" = "$(git -C "$original" rev-parse --absolute-git-dir)"
    test ! -e "$dir"/.dispose-*/registration || fail "split foreign registration"
  fi
  if test "$nested" != rewrite; then test -f "$admin/locked" || fail "lost owner lock"; fi
  test ! -e "$admin/HEAD.lock" && test ! -e "$admin/index.lock" || fail "wrong lock lifetime"
  git -C "$dir/other" worktree prune --expire now
  test -f "$replacement/.git" || fail "split foreign registration"
  test "$foreign" = "$(git -C "$replacement" rev-parse --absolute-git-dir)"
  test staged = "$(git -C "$replacement" show :notes)"
  grep -qx unstaged "$replacement/notes"
  done

  review_gate
  "$review_bin" "${wave[@]}" >"$work/pending"
  jq --slurpfile op "$work/open" '{attempt,pending,binding:$op[0].binding,brief_digest,child_id:"race"}' \
    "$work/pending" >"$dir/dispatch.json"
  jq '{child_id:"race",brief_digest,answer:{role:"red-chair",binding:.desk,verdict:"ship",
        assumption:"terminal produces final",probe:"trace final into fixture-gate",observation:"final exists",
        proof:{kind:"source",path:"final",first:1,last:1,excerpt:"yes"},uncertainty:"other inputs",
        findings:[]}}' "$work/pending" >"$dir/review.json"
  jq --arg a "$(shasum -a 256 "$dir/dispatch.json" | awk '{print $1}')" \
     --arg b "$(shasum -a 256 "$dir/review.json" | awk '{print $1}')" \
     '{binding,files:{"dispatch.json":$a,"review.json":$b}}' "$work/open" >"$dir/review-retained.json"
  jq '{attempt,phase:"review",review:"review.json"}' "$work/open" >"$index"
  PATH="$work/review-bin:$PATH" real="$real" race="$dir" "$review_bin" "${wave[@]}" >"$work/result" &
  reviewer=$!
  for _ in {1..250}; do
    test ! -e "$dir/fenced" || break
    sleep .02
  done
  test -e "$dir/fenced" || { touch "$dir/go"; fail "did not reach cleanup"; }
  (
    PATH="$work/review-bin:$PATH" real="$real" contender="$dir" "$review_bin" worktree remove "$dir/desk" >/dev/null || :
    # The retired record now names this path until ordinary Git maintenance.
    git worktree prune --expire now
    "$review_bin" worktree create "$dir/desk" --commit "$sha" >"$work/new"
    touch "$dir/replaced"
  ) &
  replacer=$!
  for _ in {1..250}; do
    test ! -e "$dir/ready" || break
    sleep .02
  done
  touch "$dir/go"
  test -e "$dir/ready"
  if wait "$reviewer"; then fail "passed after target drift"; fi
  wait "$replacer"
  test -f "$dir/replaced"
  test -f "$dir/desk/final"
  test ! -e "$dir/switched"
  grep -q 'HEAD.lock' "$dir/conflict"
  jq -e '.error.code=="E_STALE_WORLD"' "$work/result" >/dev/null
  "$review_bin" map r last | jq -e 'all(.map_events[];.edge!="wave_pass")' >/dev/null
  wait "$terminal_pid"
) &
reviews_pid=$!
rc=0
wait "$desks_pid" || rc=1
wait "$reviews_pid" || rc=1
test "$rc" = 0 || fail "desk or review fixtures failed"

echo "worktree tests: ok"
