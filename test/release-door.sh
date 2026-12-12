#!/usr/bin/env bash
# Fixture suite for top-level `bp3 release` (quest-promote-release cli.1):
# quest mode, --commit mode, atomic CAS (E_NOT_FAST_FORWARD + E_STALE_WORLD),
# GitHub Release vs local annotated tag, --publish-only recovery, --dry-run,
# --no-gh, self-mode gitx.ml sync + Warden 0 FP, host-mode VERSION sync.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
checks=0
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { checks=$((checks + 1)); }

qbin="$root/_build/default/src/quest/main.exe"
[ -x "$qbin" ] || fail "missing built binary $qbin"

export BP3_HARNESS=agy BP3_MODEL=test-model
export BP3_DESKS_DIR="$work/desks"
export BP3_DB="${BP3_DB:-$work/bp3.sqlite}"
unset BP3_DECIDER || true

make_host_repo() { # dir
  local d=$1
  mkdir -p "$d/plans"
  cp "$root"/plans/*.yaml "$d/plans/"
  git -C "$d" init -q -b master
  git -C "$d" config user.email t@t.t
  git -C "$d" config user.name "Test User"
  echo base > "$d/README.md"
  git -C "$d" add .
  git -C "$d" commit -qm "chore: base"
}

run_bp3() { # dir args...
  local d=$1; shift
  (cd "$d" && BP3_ROOT="$d" "$qbin" "$@")
}

# Verify top-level bin/bp3 wrapper dispatches `release`
out=$(BP3_Q_BIN="$qbin" "$root/bin/bp3" release -h) || fail "bin/bp3 release -h failed"
echo "$out" | grep -q "bp3 release" || fail "bin/bp3 release -h text: $out"; ok

land_one_node() { # dir quest node commit_msg [bump]
  local d=$1 q=$2 n=$3 msg=$4 bump=${5:-minor}
  run_bp3 "$d" q c "$q" --type direct >/dev/null
  run_bp3 "$d" q "$q" c "$n" >/dev/null
  mkdir -p "$d/docs/quests/$q"
  if [ "$bump" = "MISSING" ]; then
    printf '{"version":1,"quest":"%s","status":"active","date":"2026-11-23","title":"%s title","tldr":"Summary for %s.","chapters":{"nodes":[{"id":"%s","title":"N","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}\n' "$q" "$q" "$q" "$n" > "$d/docs/quests/$q/quest.json"
  else
    printf '{"version":1,"quest":"%s","status":"active","date":"2026-11-23","title":"%s title","tldr":"Summary for %s.","bump":"%s","chapters":{"nodes":[{"id":"%s","title":"N","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}\n' "$q" "$q" "$q" "$bump" "$n" > "$d/docs/quests/$q/quest.json"
  fi
  git -C "$d" add "docs/quests/$q/quest.json"
  git -C "$d" commit -qm "docs: frame $q"
  echo "$msg" >> "$d/work-$q.txt"
  git -C "$d" add .
  git -C "$d" commit -qm "$msg"
  local sha
  sha=$(git -C "$d" rev-parse HEAD)
  run_bp3 "$d" q "$q" n "$n" e handoff --commit "$sha" --reason "handoff" >/dev/null
}

# --- 1. Help & preflight refusals ---
r1="$work/host-local"
make_host_repo "$r1"

out=$(run_bp3 "$r1" release -h) || fail "release -h failed"
echo "$out" | grep -q "bp3 release" || fail "release -h text: $out"; ok

# Non-existent quest -> E_NOT_FOUND (exit 2)
if out=$(BP3_DECIDER=human run_bp3 "$r1" release nope 2>&1); then fail "unknown quest accepted"; fi
echo "$out" | jq -e '.error.code == "E_NOT_FOUND"' >/dev/null || fail "unknown quest code: $out"; ok

# Quest with unlanded node -> E_NOT_READY
run_bp3 "$r1" q c q-pending --type default >/dev/null
run_bp3 "$r1" q q-pending c n1 >/dev/null
if out=$(BP3_DECIDER=human run_bp3 "$r1" release q-pending 2>&1); then fail "pending quest accepted"; fi
echo "$out" | jq -e '.error.code == "E_NOT_READY" and (.error.facts.pending_nodes | index("n1") != null)' >/dev/null || fail "pending code: $out"; ok

# Deleted quest -> E_ILLEGAL_EDGE
run_bp3 "$r1" q c q-del --type default >/dev/null
run_bp3 "$r1" q d q-del --reason "drop" >/dev/null
if out=$(BP3_DECIDER=human run_bp3 "$r1" release q-del 2>&1); then fail "deleted quest accepted"; fi
echo "$out" | jq -e '.error.code == "E_ILLEGAL_EDGE"' >/dev/null || fail "deleted code: $out"; ok

# Commit mismatch & --bump none on --commit
if out=$(BP3_DECIDER=human run_bp3 "$r1" release --commit deadbeef9999 2>&1); then fail "bad commit accepted"; fi
echo "$out" | jq -e '.error.code == "E_COMMIT_MISMATCH"' >/dev/null || fail "bad commit code: $out"; ok

base_sha=$(git -C "$r1" rev-parse HEAD)
if out=$(BP3_DECIDER=human run_bp3 "$r1" release --commit "$base_sha" --bump none 2>&1); then fail "commit bump none accepted"; fi
echo "$out" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "commit bump none code: $out"; ok

# --- 2. Dry-run & human gate & dirty tree & missing bump ---
land_one_node "$r1" q-nobump n1 "feat: nobump" "MISSING"
# Strictly scoped: BP3_DECIDER=human-approved-llm-yolo is rejected by bp3 release (E_HUMAN_REQUIRED)
if out=$(BP3_DECIDER=human-approved-llm-yolo run_bp3 "$r1" release q-nobump 2>&1); then fail "yolo decider allowed release"; fi
echo "$out" | jq -e '.error.code == "E_HUMAN_REQUIRED"' >/dev/null || fail "yolo decider release code: $out"; ok
if out=$(BP3_DECIDER=human run_bp3 "$r1" release q-nobump 2>&1); then fail "missing bump accepted"; fi
echo "$out" | jq -e '.error.code == "E_BUMP_MISSING"' >/dev/null || fail "missing bump code: $out"; ok

# Dry-run works WITHOUT BP3_DECIDER, mutates nothing, and warns W_NO_REPO_CONFIG when backpack.toml is absent
before_head=$(git -C "$r1" rev-parse master)
out=$(run_bp3 "$r1" release q-nobump --bump minor --dry-run) || fail "dry-run failed: $out"
echo "$out" | jq -e '.ok == true and .dry_run == true and .version == "0.1.0" and .tag == "v0.1.0" and .release_kind == "git_tag" and .warnings[0].code == "W_NO_REPO_CONFIG"' >/dev/null || fail "dry-run json: $out"
[ "$(git -C "$r1" rev-parse master)" = "$before_head" ] || fail "dry-run moved master"
[ -z "$(git -C "$r1" tag -l)" ] || fail "dry-run created tag"; ok

# Missing BP3_DECIDER=human -> E_HUMAN_REQUIRED
if out=$(run_bp3 "$r1" release q-nobump --bump minor 2>&1); then fail "non-human accepted"; fi
echo "$out" | jq -e '.error.code == "E_HUMAN_REQUIRED"' >/dev/null || fail "human code: $out"; ok

# Dirty tree -> E_DIRTY_TREE
echo dirty >> "$r1/README.md"
if out=$(BP3_DECIDER=human run_bp3 "$r1" release q-nobump --bump minor 2>&1); then fail "dirty tree accepted"; fi
echo "$out" | jq -e '.error.code == "E_DIRTY_TREE"' >/dev/null || fail "dirty code: $out"
git -C "$r1" checkout -- README.md; ok

# --- 3. Local-only untagged host repo release -> v0.1.0, QUEST.md landed, clean status, idempotent refusal ---
out=$(BP3_DECIDER=human run_bp3 "$r1" release q-nobump --bump minor) || fail "local quest release failed: $out"
echo "$out" | jq -e '.ok == true and .mode == "quest" and .version == "0.1.0" and .tag == "v0.1.0" and .release_kind == "git_tag" and .dry_run == false' >/dev/null || fail "local quest json: $out"
[ "$(git -C "$r1" cat-file -t v0.1.0)" = "tag" ] || fail "v0.1.0 not annotated"
[ "$(git -C "$r1" rev-parse 'v0.1.0^{commit}')" = "$(git -C "$r1" rev-parse master)" ] || fail "v0.1.0 != master"
[ -z "$(git -C "$r1" status --short)" ] || fail "tree dirty after release: $(git -C "$r1" status --short)"
jq -e '.status == "landed"' "$r1/docs/quests/q-nobump/quest.json" >/dev/null || fail "quest.json not flipped to landed"
git -C "$r1" tag -l --format='%(contents)' v0.1.0 | grep -q 'Summary for q-nobump.' || fail "tag missing TL;DR"
git -C "$r1" tag -l --format='%(contents)' v0.1.0 | grep -q 'feat: nobump' || fail "tag missing node bullet"; ok

# Second run -> E_ALREADY_PROMOTED
if out=$(BP3_DECIDER=human run_bp3 "$r1" release q-nobump --bump minor 2>&1); then fail "double release accepted"; fi
echo "$out" | jq -e '.error.code == "E_ALREADY_PROMOTED" and .error.facts.tag == "v0.1.0"' >/dev/null || fail "already promoted: $out"; ok

# --- 4. Commit-hash bugfix release (default patch -> v0.1.1) + major bump (v1.0.0) + quest bump: none ---
echo fix1 >> "$r1/README.md"; git -C "$r1" add .; git -C "$r1" commit -qm "fix: tiny bug"
fix_sha=$(git -C "$r1" rev-parse HEAD)
out=$(BP3_DECIDER=human run_bp3 "$r1" release --commit "$fix_sha") || fail "commit patch release failed: $out"
echo "$out" | jq -e '.ok == true and .mode == "commit" and .bump == "patch" and .previous_tag == "v0.1.0" and .version == "0.1.1" and .tag == "v0.1.1" and .release_kind == "git_tag"' >/dev/null || fail "commit patch json: $out"
git -C "$r1" tag -l --format='%(contents)' v0.1.1 | grep -q 'fix: tiny bug' || fail "commit tag missing subject"; ok

# Table format preview works cleanly
out=$(run_bp3 "$r1" release --commit "$fix_sha" --bump major --dry-run --format table) || fail "table dry-run failed"
echo "$out" | grep -q "v1.0.0" || fail "table missing v1.0.0"; ok

# Quest with bump: none promotes with no tag
land_one_node "$r1" q-none n1 "docs: typo" "none"
out=$(BP3_DECIDER=human run_bp3 "$r1" release q-none) || fail "bump none failed: $out"
echo "$out" | jq -e '.ok == true and .bump == "none" and .tag == null and .release_kind == "none"' >/dev/null || fail "bump none json: $out"
[ "$(git -C "$r1" tag -l 'v*' | wc -l | tr -d ' ')" = "2" ] || fail "bump none created a tag"; ok

# --- 5. Parallel quests CAS: merge-tree auto-merge, --ff-only, doc-only vs code verify, conflicts, E_STALE_WORLD ---
r2="$work/parallel"
make_host_repo "$r2"
export BP3_DESKS_DIR="$work/desks-rel"
m0=$(git -C "$r2" rev-parse master)

# Branch quest/q1 and quest/q2 off M0 (disjoint files)
git -C "$r2" checkout -q -b quest/q1 "$m0"
land_one_node "$r2" q1 n1 "feat: q1" "minor"
git -C "$r2" checkout -q -b quest/q2 "$m0"
land_one_node "$r2" q2 n1 "feat: q2" "minor"
q2_graded_sha=$(git -C "$r2" rev-parse quest/q2)
git -C "$r2" checkout -q master

# q1 releases first via fast-forward -> v0.1.0
out=$(BP3_DECIDER=human run_bp3 "$r2" release q1) || fail "q1 release failed: $out"
echo "$out" | jq -e '.ok == true and .tag == "v0.1.0" and .strategy == "fast_forward" and .drift_kind == "none" and .attempts == 1' >/dev/null || fail "q1 json: $out"; ok

# q2 --dry-run previews merge strategy read-only without mutating master
before_m=$(git -C "$r2" rev-parse master)
out=$(run_bp3 "$r2" release q2 --dry-run) || fail "q2 dry-run failed: $out"
echo "$out" | jq -e '.ok == true and .dry_run == true and .tag == "v0.2.0" and .strategy == "merge" and .drift_kind == "code" and .conflicts == []' >/dev/null || fail "q2 dry-run json: $out"
[ "$(git -C "$r2" rev-parse master)" = "$before_m" ] || fail "q2 dry-run moved master"; ok

# q2 --ff-only still refuses E_NOT_FAST_FORWARD
if out=$(BP3_DECIDER=human run_bp3 "$r2" release q2 --ff-only 2>&1); then fail "ff-only q2 accepted"; fi
echo "$out" | jq -e '.error.code == "E_NOT_FAST_FORWARD"' >/dev/null || fail "ff-only code: $out"; ok

# q2 with failing BP3_RELEASE_VERIFY_CMD on code drift refuses E_VERIFY_FAILED, leaves master & worktrees clean
wt_before=$(git -C "$r2" worktree list --porcelain | grep -c '^worktree ')
if out=$(BP3_RELEASE_VERIFY_CMD="false" BP3_DECIDER=human run_bp3 "$r2" release q2 2>&1); then fail "failing verify q2 accepted"; fi
echo "$out" | jq -e '.error.code == "E_VERIFY_FAILED" and .error.facts.drift_kind == "code"' >/dev/null || fail "verify fail code: $out"
[ "$(git -C "$r2" rev-parse master)" = "$before_m" ] || fail "failed verify moved master"
[ "$(git -C "$r2" worktree list --porcelain | grep -c '^worktree ')" = "$wt_before" ] || fail "failed verify leaked ephemeral worktree"; ok

# Atomic CAS lock on refs/tags/v0.2.0 -> retries 3x and fails E_STALE_WORLD with master unchanged
mkdir -p "$r2/.git/refs/tags"
: > "$r2/.git/refs/tags/v0.2.0.lock"
if out=$(BP3_RELEASE_VERIFY_CMD="true" BP3_DECIDER=human run_bp3 "$r2" release q2 2>&1); then
  rm -f "$r2/.git/refs/tags/v0.2.0.lock"
  fail "locked CAS accepted"
fi
rm -f "$r2/.git/refs/tags/v0.2.0.lock"
echo "$out" | jq -e '.error.code == "E_STALE_WORLD" and .error.facts.attempts == 3' >/dev/null || fail "stale world code: $out"
[ "$(git -C "$r2" rev-parse master)" = "$before_m" ] || fail "atomic CAS moved master despite tag lock!"; ok

# Retry q2 with passing verify succeeds via 2-parent merge commit, preserving exact graded SHA as HEAD^2!
out=$(BP3_RELEASE_VERIFY_CMD="test -f work-q1.txt && test -f work-q2.txt" BP3_DECIDER=human run_bp3 "$r2" release q2) || fail "q2 cas merge failed: $out"
echo "$out" | jq -e '.ok == true and .previous_tag == "v0.1.0" and .tag == "v0.2.0" and .strategy == "merge" and .drift_kind == "code" and .verified_merged == "custom" and .attempts == 1' >/dev/null || fail "q2 cas merge json: $out"
[ "$(git -C "$r2" rev-parse master^2)" = "$q2_graded_sha" ] || fail "q2 graded SHA not preserved as master^2"
[ -f "$r2/work-q1.txt" ] && [ -f "$r2/work-q2.txt" ] || fail "master checkout missing merged files"
[ -z "$(git -C "$r2" status --short)" ] || fail "master dirty after cas merge"
[ "$(git -C "$r2" worktree list --porcelain | grep -c '^worktree ')" = "$wt_before" ] || fail "cas merge leaked ephemeral worktree"; ok

# Doc-only drift on master (docs/icebox/*.md): code verify command is NOT invoked!
m2=$(git -C "$r2" rev-parse master)
git -C "$r2" checkout -q -b quest/q3 "$m2"
land_one_node "$r2" q3 n1 "feat: q3" "patch"
git -C "$r2" checkout -q master
mkdir -p "$r2/docs/icebox"
echo "frozen idea" > "$r2/docs/icebox/2026-11-25-side.md"
git -C "$r2" add docs/icebox/2026-11-25-side.md && git -C "$r2" commit -qm "docs(icebox): side"
out=$(BP3_RELEASE_VERIFY_CMD="false" BP3_DECIDER=human run_bp3 "$r2" release q3) || fail "doc-only drift q3 failed: $out"
echo "$out" | jq -e '.ok == true and .tag == "v0.2.1" and .strategy == "merge" and .drift_kind == "doc_only" and .verified_merged == "skipped_no_gate"' >/dev/null || fail "doc-only drift json: $out"
[ -f "$r2/docs/icebox/2026-11-25-side.md" ] && [ -f "$r2/work-q3.txt" ] || fail "doc-only merge missing files"; ok

# Textual merge conflict -> E_MERGE_CONFLICT with conflicting path in facts.conflicts, master untouched
m3=$(git -C "$r2" rev-parse master)
git -C "$r2" checkout -q -b quest/q4 "$m3"
echo "quest-line" > "$r2/README.md"
land_one_node "$r2" q4 n1 "feat: conflict q4" "patch"
git -C "$r2" checkout -q master
echo "master-line" > "$r2/README.md"
git -C "$r2" add README.md && git -C "$r2" commit -qm "docs: master conflict"
before_m=$(git -C "$r2" rev-parse master)
if out=$(BP3_DECIDER=human run_bp3 "$r2" release q4 2>&1); then fail "conflicting q4 accepted"; fi
echo "$out" | jq -e '.error.code == "E_MERGE_CONFLICT" and (.error.facts.conflicts | index("README.md") != null)' >/dev/null || fail "conflict code: $out"
[ "$(git -C "$r2" rev-parse master)" = "$before_m" ] || fail "conflict release moved master"; ok

# Doc-only drift WITH Makefile lint: target -> runs make lint (fails E_VERIFY_FAILED on red lint, passes verified_merged=="lint" on green lint)
r2_lint="$work/parallel-lint"
make_host_repo "$r2_lint"
printf 'lint:\n\t@test -f ok-lint\n' > "$r2_lint/Makefile"
git -C "$r2_lint" add Makefile && git -C "$r2_lint" commit -qm "chore: add lint target"
ml0=$(git -C "$r2_lint" rev-parse master)
git -C "$r2_lint" checkout -q -b quest/ql1 "$ml0"
land_one_node "$r2_lint" ql1 n1 "feat: ql1" "patch"
git -C "$r2_lint" checkout -q master
mkdir -p "$r2_lint/docs/icebox"
echo "note" > "$r2_lint/docs/icebox/2026-11-25-lint-test.md"
git -C "$r2_lint" add docs/icebox/2026-11-25-lint-test.md && git -C "$r2_lint" commit -qm "docs(icebox): lint test"
before_ml=$(git -C "$r2_lint" rev-parse master)
wt_ml_before=$(git -C "$r2_lint" worktree list --porcelain | grep -c '^worktree ')
if out=$(BP3_DECIDER=human run_bp3 "$r2_lint" release ql1 2>&1); then fail "failing doc_only lint accepted"; fi
echo "$out" | jq -e '.error.code == "E_VERIFY_FAILED" and .error.facts.drift_kind == "doc_only" and .error.facts.verify_mode == "lint"' >/dev/null || fail "doc_only lint fail json: $out"
[ "$(git -C "$r2_lint" rev-parse master)" = "$before_ml" ] || fail "failing doc_only lint moved master"
[ "$(git -C "$r2_lint" worktree list --porcelain | grep -c '^worktree ')" = "$wt_ml_before" ] || fail "failing doc_only lint leaked worktree"
# Now add ok-lint on quest/ql1 and verify doc_only lint passes with verified_merged=="lint"
git -C "$r2_lint" checkout -q quest/ql1
: > "$r2_lint/ok-lint"
git -C "$r2_lint" add ok-lint && git -C "$r2_lint" commit -qm "fix: satisfy lint"
git -C "$r2_lint" checkout -q master
out=$(BP3_DECIDER=human run_bp3 "$r2_lint" release ql1) || fail "passing doc_only lint failed: $out"
echo "$out" | jq -e '.ok == true and .strategy == "merge" and .drift_kind == "doc_only" and .verified_merged == "lint"' >/dev/null || fail "doc_only lint pass json: $out"
[ "$(git -C "$r2_lint" worktree list --porcelain | grep -c '^worktree ')" = "$wt_ml_before" ] || fail "passing doc_only lint leaked worktree"; ok

# --- 6. GitHub remote mode (bare remote + insteadOf + stubbed gh) + --no-gh + --publish-only ---
bare="$work/gh-bare.git"
git init -q --bare "$bare"
r3="$work/gh-repo"
make_host_repo "$r3"
git -C "$r3" remote add origin "https://github.com/whyczz/demo-gh.git"
git -C "$r3" config "url.$bare.insteadOf" "https://github.com/whyczz/demo-gh.git"
git -C "$r3" push -q -u origin master

mkdir -p "$work/fakebin"
cat > "$work/fakebin/gh" <<'GH'
#!/usr/bin/env bash
state=${GH_STATE:?}
mode=${GH_MODE:-ok}
case "$1 $2" in
  "release view") [ -f "$state/$3" ] ;;
  "release create")
    [ "$mode" = "fail" ] && { echo "simulated gh auth error" >&2; exit 1; }
    mkdir -p "$state"
    [ ! -f "$state/$3" ] || exit 1
    printf '%s\n' "$@" > "$state/$3"
    echo "https://github.com/whyczz/demo-gh/releases/tag/$3"
    ;;
  *) echo "unexpected gh: $*" >&2; exit 1 ;;
esac
GH
chmod +x "$work/fakebin/gh"
mkdir -p "$work/gh-state"

# Happy GitHub Release
land_one_node "$r3" q-gh1 n1 "feat: gh1" "minor"
out=$(GH_STATE="$work/gh-state" PATH="$work/fakebin:$PATH" BP3_DECIDER=human run_bp3 "$r3" release q-gh1) || fail "gh release failed: $out"
echo "$out" | jq -e '.ok == true and .tag == "v0.1.0" and .release_kind == "github" and .repo == "whyczz/demo-gh" and .release_url == "https://github.com/whyczz/demo-gh/releases/tag/v0.1.0"' >/dev/null || fail "gh json: $out"
[ -f "$work/gh-state/v0.1.0" ] || fail "gh create not called"
[ "$(git -C "$bare" rev-parse 'v0.1.0^{commit}')" = "$(git -C "$r3" rev-parse master)" ] || fail "tag not pushed to remote"; ok

# --no-gh skips push and gh
land_one_node "$r3" q-nogh n1 "feat: nogh" "patch"
out=$(GH_STATE="$work/gh-state" PATH="$work/fakebin:$PATH" BP3_DECIDER=human run_bp3 "$r3" release q-nogh --no-gh) || fail "no-gh failed: $out"
echo "$out" | jq -e '.ok == true and .tag == "v0.1.1" and .release_kind == "git_tag" and .repo == null' >/dev/null || fail "no-gh json: $out"
[ ! -f "$work/gh-state/v0.1.1" ] || fail "--no-gh still called gh"; ok

# Failed gh -> E_GH_FAILED {local_tagged: true}, then --publish-only recovers!
land_one_node "$r3" q-recover n1 "feat: recover" "minor"
if out=$(GH_MODE=fail GH_STATE="$work/gh-state" PATH="$work/fakebin:$PATH" BP3_DECIDER=human run_bp3 "$r3" release q-recover 2>&1); then fail "failed gh accepted"; fi
echo "$out" | jq -e '.error.code == "E_GH_FAILED" and .error.facts.local_tagged == true and .error.facts.tag == "v0.2.0"' >/dev/null || fail "gh fail json: $out"
out=$(GH_MODE=ok GH_STATE="$work/gh-state" PATH="$work/fakebin:$PATH" BP3_DECIDER=human run_bp3 "$r3" release q-recover --publish-only) || fail "publish-only failed: $out"
echo "$out" | jq -e '.ok == true and .publish_only == true and .tag == "v0.2.0" and .release_kind == "github"' >/dev/null || fail "publish-only json: $out"
grep -q "Summary for q-recover." "$work/gh-state/v0.2.0" || fail "publish-only notes missing TL;DR"; ok

# Duplicate publish-only -> E_RELEASE_EXISTS
if out=$(GH_MODE=ok GH_STATE="$work/gh-state" PATH="$work/fakebin:$PATH" BP3_DECIDER=human run_bp3 "$r3" release q-recover --publish-only 2>&1); then fail "duplicate publish accepted"; fi
echo "$out" | jq -e '.error.code == "E_RELEASE_EXISTS"' >/dev/null || fail "release exists code: $out"; ok

# --- 7. Self-mode gitx.ml sync + scripts/release-check + Warden 0 post_land_bugfix ---
r4="$work/self-repo"
make_host_repo "$r4"
mkdir -p "$r4/src/quest" "$r4/bin" "$r4/scripts"
printf 'let bp3_version = "0.2.0"\n' > "$r4/src/quest/gitx.ml"
cp "$root/bin/bp3" "$r4/bin/bp3"
cp "$root/scripts/release-check" "$r4/scripts/release-check"
git -C "$r4" add .
git -C "$r4" commit -qm "chore: self files"
git -C "$r4" tag -a v0.2.0 -m "bp3 v0.2.0"

land_one_node "$r4" q-self n1 "feat: major self" "major"
out=$(BP3_DECIDER=human run_bp3 "$r4" release q-self --no-install) || fail "self release failed: $out"
echo "$out" | jq -e '.ok == true and .previous_tag == "v0.2.0" and .version == "1.0.0" and .tag == "v1.0.0"' >/dev/null || fail "self release json: $out"
grep -q 'let bp3_version = "1.0.0"' "$r4/src/quest/gitx.ml" || fail "gitx.ml not updated to 1.0.0"
rc_out=$("$r4/scripts/release-check") || fail "release-check failed after self release"
[ "$rc_out" = "1.0.0" ] || fail "release-check printed $rc_out (expected 1.0.0)"
w_out=$(run_bp3 "$r4" warden q-self --no-sessions) || fail "warden failed: $w_out"
plb=$(echo "$w_out" | jq -r '.counts.by_rule.post_land_bugfix // 0')
[ "$plb" = "0" ] || fail "warden flagged post_land_bugfix=$plb on release commit: $w_out"; ok

# --- 8. Host repo with tracked VERSION file ---
r5="$work/host-ver"
make_host_repo "$r5"
printf '0.5.0\n' > "$r5/VERSION"
git -C "$r5" add VERSION && git -C "$r5" commit -qm "chore: version file"
git -C "$r5" tag -a v0.5.0 -m "v0.5.0"
land_one_node "$r5" q-ver n1 "feat: bump version file" "minor"
out=$(BP3_DECIDER=human run_bp3 "$r5" release q-ver) || fail "host VERSION release failed: $out"
[ "$(cat "$r5/VERSION")" = "0.6.0" ] || fail "VERSION not updated to 0.6.0: $(cat "$r5/VERSION")"; ok

# --- 9. manifest.2: [release].target honored when --target omitted, overridden by --target, clears W_NO_REPO_CONFIG ---
r6="$work/host-target"
make_host_repo "$r6"
git -C "$r6" branch main
printf '{"version":1,"repo":"host-target","lifecycle":"alpha","release":{"target":"main"}}\n' > "$r6/backpack.json"
git -C "$r6" add backpack.json && git -C "$r6" commit -qm "chore: backpack"
land_one_node "$r6" q-tgt n1 "feat: manifest target" "minor"
out=$(run_bp3 "$r6" release q-tgt --dry-run) || fail "manifest target dry-run failed: $out"
echo "$out" | jq -e '.ok == true and .target == "main" and (has("warnings") | not)' >/dev/null || fail "manifest target json: $out"; ok
out_ovr=$(run_bp3 "$r6" release q-tgt --target master --dry-run) || fail "override target dry-run failed: $out_ovr"
echo "$out_ovr" | jq -e '.ok == true and .target == "master"' >/dev/null || fail "override target json: $out_ovr"; ok

# --- 10. Post-release auto-cleanup (desk-auto-cleanup clean.1) ---
r7="$work/auto-clean"
make_host_repo "$r7"

# 10a. Clean quest desk + clean grade desk, --dry-run preview, then release from INSIDE quest desk
qdesk=$(run_bp3 "$r7" worktree prepare --quest q-clean | jq -r '.path')
land_one_node "$qdesk" q-clean n1 "feat: clean desk work" "minor"
qsha=$(git -C "$qdesk" rev-parse HEAD)
gdesk=$(run_bp3 "$r7" worktree prepare q-clean n1 --run grade-n1-c1-a1 --commit "$qsha" | jq -r '.path')

# --dry-run previews both desks + branch_deleted:true without removing anything
dry=$(run_bp3 "$r7" release q-clean --dry-run) || fail "clean dry-run failed: $dry"
echo "$dry" | jq -e '.ok == true and .dry_run == true and (.released_desks | sort) == ["grade-n1-c1-a1","quest-q-clean"] and .kept_desks == [] and .branch_deleted == true' >/dev/null || fail "clean dry-run json: $dry"
[ -d "$qdesk" ] && [ -d "$gdesk" ] || fail "dry-run removed desks!"
git -C "$r7" show-ref --verify --quiet refs/heads/quest/q-clean || fail "dry-run deleted branch!"; ok

# Real release invoked FROM INSIDE the quest desk (no BP3_ROOT)
out=$(cd "$qdesk" && env -u BP3_ROOT BP3_DECIDER=human "$qbin" release q-clean --no-gh --no-install) || fail "release from quest desk failed: $out"
echo "$out" | jq -e '.ok == true and (.released_desks | sort) == ["grade-n1-c1-a1","quest-q-clean"] and .kept_desks == [] and .branch_deleted == true' >/dev/null || fail "clean release json: $out"
[ ! -e "$qdesk" ] || fail "quest desk still exists after release"
[ ! -e "$(dirname "$qdesk")" ] || fail "empty quests/ parent dir not pruned"
[ ! -e "$gdesk" ] || fail "grade desk still exists after release"
[ ! -e "$(dirname "$gdesk")" ] || fail "empty runs/<q>/<n> parent dir not pruned"
[ ! -e "$(dirname "$(dirname "$gdesk")")" ] || fail "empty runs/<q> parent dir not pruned"
if git -C "$r7" show-ref --verify --quiet refs/heads/quest/q-clean; then fail "merged quest/q-clean branch still exists"; fi; ok

# 10b. Dirty quest desk is preserved (never --force deleted), W_DESK_DIRTY_KEPT emitted, release still exits 0
qdirty=$(run_bp3 "$r7" worktree prepare --quest q-dirty | jq -r '.path')
land_one_node "$qdirty" q-dirty n1 "feat: dirty desk work" "patch"
echo "unsaved wip" > "$qdirty/wip.txt"
out=$(BP3_DECIDER=human run_bp3 "$r7" release q-dirty --no-gh --no-install) || fail "dirty-desk release failed: $out"
echo "$out" | jq -e '.ok == true and .released_desks == [] and (.kept_desks | length) == 1 and .kept_desks[0].run_id == "quest-q-dirty" and .kept_desks[0].reason == "dirty" and .branch_deleted == false and (.warnings | index("W_DESK_DIRTY_KEPT") != null)' >/dev/null || fail "dirty release json: $out"
[ -f "$qdirty/wip.txt" ] || fail "dirty desk file lost!"
git -C "$r7" show-ref --verify --quiet refs/heads/quest/q-dirty || fail "branch deleted while dirty desk still holds it!"; ok

# 10c. Missing quest desk on disk: --dry-run and real release both prune worktree registration and delete merged quest/<q> branch
qmiss=$(run_bp3 "$r7" worktree prepare --quest q-miss | jq -r '.path')
land_one_node "$qmiss" q-miss n1 "feat: missing desk work" "patch"
rm -rf "$qmiss"
dry_miss=$(run_bp3 "$r7" release q-miss --dry-run) || fail "missing dry-run failed: $dry_miss"
echo "$dry_miss" | jq -e '.ok == true and .dry_run == true and .released_desks == ["quest-q-miss"] and .kept_desks == [] and .branch_deleted == true' >/dev/null || fail "missing dry-run json: $dry_miss"
out_miss=$(BP3_DECIDER=human run_bp3 "$r7" release q-miss --no-gh --no-install) || fail "missing release failed: $out_miss"
echo "$out_miss" | jq -e '.ok == true and .released_desks == ["quest-q-miss"] and .kept_desks == [] and .branch_deleted == true' >/dev/null || fail "missing release json: $out_miss"
if git -C "$r7" show-ref --verify --quiet refs/heads/quest/q-miss; then fail "merged quest/q-miss branch left behind after missing-desk release"; fi; ok

# 10d. --commit release leaves cleanup fields empty
echo "hotfix" >> "$r7/README.md"
git -C "$r7" add README.md && git -C "$r7" commit -qm "fix: hotfix"
hsha=$(git -C "$r7" rev-parse HEAD)
out_c=$(BP3_DECIDER=human run_bp3 "$r7" release --commit "$hsha" --no-gh --no-install) || fail "commit release failed: $out_c"
echo "$out_c" | jq -e '.ok == true and .released_desks == [] and .kept_desks == [] and .branch_deleted == false' >/dev/null || fail "commit release cleanup fields: $out_c"; ok

# --- 11. release.1: pre-prod major->minor soft-clamp (W_PRE_PROD_MAJOR_CLAMPED), explicit --bump major override, prod major ---
r8="$work/lc-release"
make_host_repo "$r8"
printf '{"version":1,"repo":"lc-release","lifecycle":"alpha"}\n' > "$r8/backpack.json"
git -C "$r8" add backpack.json && git -C "$r8" commit -qm "chore: alpha backpack"
git -C "$r8" tag -a v0.1.0 -m "v0.1.0"
land_one_node "$r8" q-alpha-maj n1 "feat: alpha rewrite" "major"
# Dry-run clamps major -> minor with W_PRE_PROD_MAJOR_CLAMPED
out_cl=$(run_bp3 "$r8" release q-alpha-maj --dry-run) || fail "alpha clamp dry-run failed: $out_cl"
echo "$out_cl" | jq -e '.ok == true and .lifecycle == "alpha" and .lifecycle_source == "repo" and .declared_bump == "major" and .bump == "minor" and .tag == "v0.2.0" and any(.warnings[]; (type == "object") and .code == "W_PRE_PROD_MAJOR_CLAMPED")' >/dev/null || fail "alpha clamp json: $out_cl"; ok
# Table output shows lifecycle, declared_bump, and W_PRE_PROD_MAJOR_CLAMPED
tbl_cl=$(run_bp3 "$r8" release q-alpha-maj --dry-run --format table) || fail "alpha clamp table failed"
grep -qF "lifecycle" <<< "$tbl_cl" || fail "table missing lifecycle: $tbl_cl"
grep -qF "declared_bump" <<< "$tbl_cl" || fail "table missing declared_bump: $tbl_cl"
grep -qF "W_PRE_PROD_MAJOR_CLAMPED" <<< "$tbl_cl" || fail "table missing W_PRE_PROD_MAJOR_CLAMPED: $tbl_cl"
grep -qF "Clamped declared major bump to minor" <<< "$tbl_cl" || fail "table missing clamp message: $tbl_cl"; ok
# Explicit --bump major bypasses clamp (cuts v1.0.0 with 0 clamp warnings)
out_ovr=$(run_bp3 "$r8" release q-alpha-maj --bump major --dry-run) || fail "explicit major dry-run failed: $out_ovr"
echo "$out_ovr" | jq -e '.ok == true and .declared_bump == "major" and .bump == "major" and .tag == "v1.0.0" and (has("warnings") | not)' >/dev/null || fail "explicit major override json: $out_ovr"; ok
# Real explicit --bump major cuts v1.0.0; beta still clamps major -> minor; prod cuts v2.0.0
out_real=$(BP3_DECIDER=human run_bp3 "$r8" release q-alpha-maj --bump major --no-gh --no-install) || fail "real v1.0.0 release failed: $out_real"
echo "$out_real" | jq -e '.ok == true and .tag == "v1.0.0"' >/dev/null || fail "real v1.0.0 tag: $out_real"; ok
printf '{"version":1,"repo":"lc-release","lifecycle":"beta"}\n' > "$r8/backpack.json"
git -C "$r8" add backpack.json && git -C "$r8" commit -qm "chore: flip to beta"
land_one_node "$r8" q-beta-maj n1 "feat: beta rewrite" "major"
out_beta=$(run_bp3 "$r8" release q-beta-maj --dry-run) || fail "beta clamp dry-run failed: $out_beta"
echo "$out_beta" | jq -e '.ok == true and .lifecycle == "beta" and .lifecycle_source == "repo" and .declared_bump == "major" and .bump == "minor" and .tag == "v1.1.0" and any(.warnings[]; (type == "object") and .code == "W_PRE_PROD_MAJOR_CLAMPED")' >/dev/null || fail "beta clamp json: $out_beta"; ok
printf '{"version":1,"repo":"lc-release","lifecycle":"prod"}\n' > "$r8/backpack.json"
git -C "$r8" add backpack.json && git -C "$r8" commit -qm "chore: flip to prod"
land_one_node "$r8" q-prod-maj n1 "feat: prod breaking" "major"
out_prod=$(run_bp3 "$r8" release q-prod-maj --dry-run) || fail "prod major dry-run failed: $out_prod"
echo "$out_prod" | jq -e '.ok == true and .lifecycle == "prod" and .lifecycle_source == "repo" and .declared_bump == "major" and .bump == "major" and .tag == "v2.0.0" and (has("warnings") | not)' >/dev/null || fail "prod major json: $out_prod"; ok

# --- 12. JSON-first quest release: JSON-only, hybrid (flips both), and legacy QUEST.md ---
r9="$work/json-release"
make_host_repo "$r9"
printf '{"version":1,"repo":"json-release","lifecycle":"alpha"}\n' > "$r9/backpack.json"
git -C "$r9" add backpack.json && git -C "$r9" commit -qm "chore: alpha backpack"

# 12a. JSON-only quest (no QUEST.md): reads bump/title/tldr from quest.json, flips quest.json -> landed preserving chapters/extra keys, cites quest.json
mkdir -p "$r9/docs/quests/q-json-only"
cat > "$r9/docs/quests/q-json-only/quest.json" <<'EOF'
{
  "version": 1,
  "quest": "q-json-only",
  "status": "active",
  "title": "Pure JSON Quest",
  "tldr": "JSON-only release summary.",
  "bump": "minor",
  "chapters": {
    "shape": {"problem": "keep this intact"},
    "nodes": [
      {"id": "n1", "title": "N1", "kind": "direct", "intent": "i", "output": "o",
       "acceptance": {"objective": "o", "prove_by": ["p"], "done_when": "d"}}
    ]
  },
  "custom_meta": 42
}
EOF
git -C "$r9" add docs/quests/q-json-only/quest.json && git -C "$r9" commit -qm "docs: frame q-json-only"
run_bp3 "$r9" q c --file docs/quests/q-json-only/quest.json >/dev/null
echo "json work" > "$r9/json-work.txt"
git -C "$r9" add json-work.txt && git -C "$r9" commit -qm "feat: json only work"
jsha=$(git -C "$r9" rev-parse HEAD)
run_bp3 "$r9" q q-json-only n n1 e handoff --commit "$jsha" --reason "done" >/dev/null
out_jo=$(BP3_DECIDER=human run_bp3 "$r9" release q-json-only --no-gh --no-install) || fail "json-only release failed: $out_jo"
echo "$out_jo" | jq -e '.ok == true and .bump == "minor" and .tag == "v0.1.0" and (.notes | contains("Pure JSON Quest")) and (.notes | contains("JSON-only release summary.")) and (.notes | contains("Quest: `docs/quests/q-json-only/quest.json`"))' >/dev/null || fail "json-only release json: $out_jo"
jq -e '.status == "landed" and .chapters.shape.problem == "keep this intact" and .custom_meta == 42' "$r9/docs/quests/q-json-only/quest.json" >/dev/null || fail "json-only quest.json not flipped cleanly"
[ ! -e "$r9/docs/quests/q-json-only/QUEST.md" ] || fail "json-only release created QUEST.md"; ok

# 12b. Stray legacy QUEST.md beside quest.json: quest.json wins and flips to landed while QUEST.md is ignored/untouched
mkdir -p "$r9/docs/quests/q-hybrid"
cat > "$r9/docs/quests/q-hybrid/quest.json" <<'EOF'
{
  "version": 1,
  "quest": "q-hybrid",
  "status": "active",
  "title": "Hybrid JSON Title",
  "tldr": "Hybrid JSON tldr.",
  "bump": "minor",
  "chapters": {
    "nodes": [
      {"id": "n1", "title": "N1", "kind": "direct", "intent": "i", "output": "o",
       "acceptance": {"objective": "o", "prove_by": ["p"], "done_when": "d"}}
    ]
  }
}
EOF
printf -- '---\nstatus: active\ndate: 2026-12-02\nbump: patch\n---\n\n# Old MD Title\n\nTL;DR\nOld MD tldr.\n' > "$r9/docs/quests/q-hybrid/QUEST.md"
git -C "$r9" add docs/quests/q-hybrid/ && git -C "$r9" commit -qm "docs: frame q-hybrid"
run_bp3 "$r9" q c --file docs/quests/q-hybrid/quest.json >/dev/null
echo "hybrid work" > "$r9/hybrid-work.txt"
git -C "$r9" add hybrid-work.txt && git -C "$r9" commit -qm "feat: hybrid work"
hsha2=$(git -C "$r9" rev-parse HEAD)
run_bp3 "$r9" q q-hybrid n n1 e handoff --commit "$hsha2" --reason "done" >/dev/null
out_hy=$(BP3_DECIDER=human run_bp3 "$r9" release q-hybrid --no-gh --no-install) || fail "hybrid release failed: $out_hy"
echo "$out_hy" | jq -e '.ok == true and .bump == "minor" and .tag == "v0.2.0" and (.notes | contains("Hybrid JSON Title")) and (.notes | contains("Hybrid JSON tldr.")) and (.notes | contains("Quest: `docs/quests/q-hybrid/quest.json`"))' >/dev/null || fail "hybrid release json: $out_hy"
jq -e '.status == "landed"' "$r9/docs/quests/q-hybrid/quest.json" >/dev/null || fail "hybrid quest.json not landed"
grep -q '^status: active$' "$r9/docs/quests/q-hybrid/QUEST.md" || fail "stray legacy QUEST.md should be ignored and untouched"; ok

# 12c. Read-only BP3_DB preflight refuses E_DB_ERROR BEFORE advancing master or creating a tag (zero split-brain)
mkdir -p "$r9/docs/quests/q-ro"
cat > "$r9/docs/quests/q-ro/quest.json" <<'EOF'
{
  "version": 1,
  "quest": "q-ro",
  "status": "proposed",
  "title": "Read-Only DB Preflight",
  "tldr": "Verify release refuses before git CAS when bp3.sqlite is read-only.",
  "bump": "patch",
  "chapters": {
    "nodes": [
      {"id": "n1", "title": "N1", "kind": "direct", "intent": "i", "output": "o",
       "acceptance": {"objective": "o", "prove_by": ["p"], "done_when": "d"}}
    ]
  }
}
EOF
git -C "$r9" add docs/quests/q-ro/ && git -C "$r9" commit -qm "docs: frame q-ro"
run_bp3 "$r9" q c --file docs/quests/q-ro/quest.json >/dev/null
echo "ro work" > "$r9/ro-work.txt"
git -C "$r9" add ro-work.txt && git -C "$r9" commit -qm "feat: ro work"
ro_sha=$(git -C "$r9" rev-parse HEAD)
run_bp3 "$r9" q q-ro n n1 e handoff --commit "$ro_sha" --reason "done" >/dev/null
master_before=$(git -C "$r9" rev-parse refs/heads/master)
tags_before=$(git -C "$r9" tag -l)
chmod 0444 "$BP3_DB"
rc_ro=0; out_ro=$(BP3_DECIDER=human run_bp3 "$r9" release q-ro --no-gh --no-install 2>&1) || rc_ro=$?
chmod 0644 "$BP3_DB"
[ "$rc_ro" -ne 0 ] || fail "release succeeded against 0444 read-only BP3_DB: $out_ro"
echo "$out_ro" | jq -e '.ok == false and .error.code == "E_DB_ERROR"' >/dev/null || fail "read-only DB code: $out_ro"
[ "$(git -C "$r9" rev-parse refs/heads/master)" = "$master_before" ] || fail "read-only DB release moved master before failing!"
[ "$(git -C "$r9" tag -l)" = "$tags_before" ] || fail "read-only DB release created tag before failing!"
# Once writable again, the same release succeeds cleanly
out_ro_ok=$(BP3_DECIDER=human run_bp3 "$r9" release q-ro --no-gh --no-install) || fail "release after restoring DB perms failed: $out_ro_ok"
echo "$out_ro_ok" | jq -e '.ok == true and .tag == "v0.2.1"' >/dev/null || fail "restored DB release json: $out_ro_ok"; ok

# 13. closes_tickets: dry-run preview, atomic post-CAS closure, non-fatal skips, --commit omission, pre-CAS E_INVALID_SPEC
t_open=$(run_bp3 "$r9" ticket add --to json-release --from json-release --kind feature --title "open ticket" | jq -r .ticket.id)
t_claimed=$(run_bp3 "$r9" ticket add --to json-release --from json-release --kind bug --title "claimed ticket" | jq -r .ticket.id)
run_bp3 "$r9" ticket claim "$t_claimed" --by worker >/dev/null
t_done=$(run_bp3 "$r9" ticket add --to json-release --from json-release --kind note --title "done ticket" | jq -r .ticket.id)
run_bp3 "$r9" ticket "done" "$t_done" --reason "already done" >/dev/null
t_dism=$(run_bp3 "$r9" ticket add --to json-release --from json-release --kind note --title "dismissed ticket" | jq -r .ticket.id)
run_bp3 "$r9" ticket dismiss "$t_dism" --reason "wontfix" >/dev/null
mkdir -p "$r9/docs/quests/q-tickets"
cat > "$r9/docs/quests/q-tickets/quest.json" <<EOF
{
  "version": 1,
  "quest": "q-tickets",
  "status": "proposed",
  "title": "Auto-close tickets test",
  "tldr": "Verifies closes_tickets dry-run preview and post-CAS closure.",
  "bump": "patch",
  "closes_tickets": [$t_open, $t_claimed, $t_done, $t_dism, 99999],
  "chapters": {
    "nodes": [
      {"id": "n1", "title": "N1", "kind": "direct", "intent": "i", "output": "o",
       "acceptance": {"objective": "o", "prove_by": ["p"], "done_when": "d"}}
    ]
  }
}
EOF
git -C "$r9" add docs/quests/q-tickets/ && git -C "$r9" commit -qm "docs: frame q-tickets"
run_bp3 "$r9" q c --file docs/quests/q-tickets/quest.json >/dev/null
echo "ticket work" > "$r9/ticket-work.txt"
git -C "$r9" add ticket-work.txt && git -C "$r9" commit -qm "feat: ticket work"
qt_sha=$(git -C "$r9" rev-parse HEAD)
run_bp3 "$r9" q q-tickets n n1 e handoff --commit "$qt_sha" --reason "done" >/dev/null
# Dry-run previews closed_tickets & skipped_tickets without mutating tickets
out_ct_dry=$(run_bp3 "$r9" release q-tickets --dry-run --no-gh --no-install) || fail "closes_tickets dry-run failed: $out_ct_dry"
echo "$out_ct_dry" | jq -e --argjson a "$t_open" --argjson b "$t_claimed" --argjson c "$t_done" --argjson d "$t_dism" \
  '.ok == true and .dry_run == true and .closed_tickets == [$a,$b] and .skipped_tickets == [{"id":$c,"reason":"already_done"},{"id":$d,"reason":"already_dismissed"},{"id":99999,"reason":"not_found"}]' >/dev/null || fail "closes_tickets dry-run json: $out_ct_dry"
tbl_ct_dry=$(run_bp3 "$r9" release q-tickets --dry-run --no-gh --no-install --format table)
grep -qF "closed_tickets" <<< "$tbl_ct_dry" || fail "table missing closed_tickets: $tbl_ct_dry"
grep -qF "skipped_tickets" <<< "$tbl_ct_dry" || fail "table missing skipped_tickets: $tbl_ct_dry"
[ "$(run_bp3 "$r9" ticket read "$t_open" | jq -r .ticket.status)" = "open" ] || fail "dry-run mutated open ticket"
[ "$(run_bp3 "$r9" ticket read "$t_claimed" | jq -r .ticket.status)" = "claimed" ] || fail "dry-run mutated claimed ticket"
# Real release closes open & claimed tickets with resolution reason and skips terminal/missing non-fatally
out_ct_rel=$(BP3_DECIDER=human run_bp3 "$r9" release q-tickets --no-gh --no-install) || fail "closes_tickets release failed: $out_ct_rel"
echo "$out_ct_rel" | jq -e --argjson a "$t_open" --argjson b "$t_claimed" --argjson c "$t_done" --argjson d "$t_dism" \
  '.ok == true and .tag == "v0.2.2" and .closed_tickets == [$a,$b] and .skipped_tickets == [{"id":$c,"reason":"already_done"},{"id":$d,"reason":"already_dismissed"},{"id":99999,"reason":"not_found"}]' >/dev/null || fail "closes_tickets release json: $out_ct_rel"
run_bp3 "$r9" ticket read "$t_open" | jq -e '.ticket.status == "done" and .ticket.resolution_reason == "Landed q-tickets (v0.2.2)"' >/dev/null || fail "open ticket not closed with expected reason"
run_bp3 "$r9" ticket read "$t_claimed" | jq -e '.ticket.status == "done" and .ticket.resolution_reason == "Landed q-tickets (v0.2.2)"' >/dev/null || fail "claimed ticket not closed with expected reason"
# --commit mode omits closed_tickets and skipped_tickets
out_cm_dry=$(run_bp3 "$r9" release --commit HEAD --dry-run --no-gh --no-install) || fail "commit dry-run failed: $out_cm_dry"
echo "$out_cm_dry" | jq -e '.ok == true and (has("closed_tickets") | not) and (has("skipped_tickets") | not)' >/dev/null || fail "--commit mode leaked ticket fields: $out_cm_dry"
# Malformed closes_tickets fails E_INVALID_SPEC pre-CAS without advancing master or creating a tag
mkdir -p "$r9/docs/quests/q-bad-ct"
cat > "$r9/docs/quests/q-bad-ct/quest.json" <<'EOF'
{
  "version": 1, "quest": "q-bad-ct", "status": "proposed",
  "title": "Bad closes_tickets", "tldr": "t", "bump": "patch",
  "chapters": {"nodes": [{"id": "n1", "title": "N1", "kind": "direct", "intent": "i", "output": "o",
    "acceptance": {"objective": "o", "prove_by": ["p"], "done_when": "d"}}]}
}
EOF
git -C "$r9" add docs/quests/q-bad-ct/ && git -C "$r9" commit -qm "docs: frame q-bad-ct"
run_bp3 "$r9" q c --file docs/quests/q-bad-ct/quest.json >/dev/null
jq '.closes_tickets = [0, 5, 5]' "$r9/docs/quests/q-bad-ct/quest.json" > "$r9/docs/quests/q-bad-ct/quest.json.tmp"
mv "$r9/docs/quests/q-bad-ct/quest.json.tmp" "$r9/docs/quests/q-bad-ct/quest.json"
git -C "$r9" add docs/quests/q-bad-ct/quest.json && git -C "$r9" commit -qm "chore: corrupt closes_tickets"
bad_ct_sha=$(git -C "$r9" rev-parse HEAD)
run_bp3 "$r9" q q-bad-ct n n1 e handoff --commit "$bad_ct_sha" --allow-protected --reason "done" >/dev/null
m_before_bad=$(git -C "$r9" rev-parse refs/heads/master)
t_before_bad=$(git -C "$r9" tag -l)
rc_bad_ct=0; out_bad_ct=$(BP3_DECIDER=human run_bp3 "$r9" release q-bad-ct --no-gh --no-install 2>&1) || rc_bad_ct=$?
[ "$rc_bad_ct" -eq 1 ] || fail "malformed closes_tickets rc=$rc_bad_ct: $out_bad_ct"
echo "$out_bad_ct" | jq -e '.ok == false and .error.code == "E_INVALID_SPEC"' >/dev/null || fail "malformed closes_tickets code: $out_bad_ct"
[ "$(git -C "$r9" rev-parse refs/heads/master)" = "$m_before_bad" ] || fail "malformed closes_tickets moved master!"
[ "$(git -C "$r9" tag -l)" = "$t_before_bad" ] || fail "malformed closes_tickets created tag!"; ok

echo "release-door tests: ok ($checks checks)"
