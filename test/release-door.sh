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
# Strictly scoped: BP3_DECIDER=human-approved-llm-yolo and human-lgtm-from-llm-session are rejected by bp3 release (E_HUMAN_REQUIRED)
if out=$(BP3_DECIDER=human-approved-llm-yolo run_bp3 "$r1" release q-nobump 2>&1); then fail "yolo decider allowed release"; fi
echo "$out" | jq -e '.error.code == "E_HUMAN_REQUIRED"' >/dev/null || fail "yolo decider release code: $out"; ok
if out=$(BP3_DECIDER=human-lgtm-from-llm-session run_bp3 "$r1" release q-nobump 2>&1); then fail "session lgtm decider allowed release"; fi
echo "$out" | jq -e '.error.code == "E_HUMAN_REQUIRED"' >/dev/null || fail "session lgtm decider release code: $out"; ok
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

# 14. Ticket #122: dry-run worktree_blockers + preview_digest, chat-LGTM acked release, pre-CAS retry, replay guard
ack_home="$work/ack_home"
ack_repo="$work/ack_repo"
ack_db="$work/ack_bp3.sqlite"
ack_desks="$work/ack_desks"
mkdir -p "$ack_home" "$ack_repo/plans" "$ack_repo/docs/quests/q-ack" "$ack_desks"
cp "$root"/plans/*.yaml "$ack_repo/plans/"
printf '{"version":1,"repo":"ack-fx","lifecycle":"alpha","execution":{"gate":"true"}}\n' > "$ack_repo/backpack.json"
printf '0.0.0\n' > "$ack_repo/VERSION"
cat > "$ack_repo/docs/quests/q-ack/quest.json" <<'EOF'
{
  "version": 1, "quest": "q-ack", "status": "proposed",
  "title": "Chat-LGTM Ack Release", "tldr": "End-to-end acked release fixture.",
  "bump": "minor",
  "chapters": {"nodes": [{"id": "n1", "title": "N1", "kind": "direct", "intent": "i", "output": "o",
    "acceptance": {"objective": "o", "prove_by": ["true"], "done_when": "d"}}]}
}
EOF
git -C "$ack_repo" init -q -b master
git -C "$ack_repo" config user.email "t@example.com"
git -C "$ack_repo" config user.name "Tester"
git -C "$ack_repo" add -A && git -C "$ack_repo" commit -qm "base ack repo"

ack_bp3() {
  (cd "$ack_repo" && env -u BP3_ROOT HOME="$ack_home" BP3_DB="$ack_db" BP3_DESKS_DIR="$ack_desks" BP3_HARNESS=pi BP3_MODEL=gpt-5 BP3_Q_BIN="$qbin" "$root/bin/bp3" "$@")
}

ack_bp3 q c q-ack --file docs/quests/q-ack/quest.json >/dev/null
qack_desk=$(ack_bp3 harness desk prepare --quest q-ack --base master | jq -r .path)
printf 'feature work\n' > "$qack_desk/feat.txt"
git -C "$qack_desk" add feat.txt && git -C "$qack_desk" commit -qm "feat: q-ack work"
qack_sha=$(git -C "$qack_desk" rev-parse HEAD)
(cd "$qack_desk" && env -u BP3_ROOT HOME="$ack_home" BP3_DB="$ack_db" BP3_DESKS_DIR="$ack_desks" BP3_HARNESS=pi BP3_MODEL=gpt-5 BP3_Q_BIN="$qbin" "$root/bin/bp3" q q-ack n n1 e handoff --commit "$qack_sha" --reason "done" >/dev/null)
# Advance master with a disjoint code commit so merge path exercises verify_merged_tree
printf 'master drift\n' > "$ack_repo/master-code.txt"
git -C "$ack_repo" add master-code.txt && git -C "$ack_repo" commit -qm "chore: disjoint master commit"

# 14a. Dirty checkout surfaced in --dry-run (deduplicated worktree_blockers[], ready_to_release=false) and fails E_DIRTY_TREE on apply
printf 'uncommitted\n' > "$ack_repo/dirty.tmp"
out_dirty_dry=$(ack_bp3 release q-ack --dry-run --no-gh --no-deploy) || fail "dirty dry-run should still exit 0: $out_dirty_dry"
echo "$out_dirty_dry" | jq -e '.ok == true and .dry_run == true and .ready_to_release == false and (.worktree_blockers | length) == 1 and .worktree_blockers[0].branch == "master" and .worktree_blockers[0].changed_count == 1 and (.preview_digest | test("^[0-9a-f]{32}$"))' >/dev/null || fail "dirty dry-run json: $out_dirty_dry"
dirty_digest=$(echo "$out_dirty_dry" | jq -r .preview_digest)
rc=0; out_dirty_apply=$(ack_bp3 release q-ack --no-gh --no-deploy --ack-session sess-ack-1 --ack-step 6 --preview-digest "$dirty_digest" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "dirty ack apply rc=$rc: $out_dirty_apply"
echo "$out_dirty_apply" | jq -e '.ok == false and .error.code == "E_DIRTY_TREE" and (.error.facts.worktree_blockers | length) == 1' >/dev/null || fail "dirty ack apply code: $out_dirty_apply"
rm -f "$ack_repo/dirty.tmp"

# 14b. Clean checkout -> ready_to_release=true + deterministic preview_digest
out_clean_dry=$(ack_bp3 release q-ack --dry-run --no-gh --no-deploy) || fail "clean dry-run failed: $out_clean_dry"
echo "$out_clean_dry" | jq -e '.ok == true and .ready_to_release == true and (.worktree_blockers | length) == 0 and .tag == "v0.1.0" and (.preview_digest | test("^[0-9a-f]{32}$"))' >/dev/null || fail "clean dry-run json: $out_clean_dry"
ack_digest=$(echo "$out_clean_dry" | jq -r .preview_digest)

# Create HOME-isolated Pi transcript fixture under $ack_home/.pi/agent/sessions/<pi-slug>/
ack_repo_real=$(cd "$ack_repo" && pwd -P)
pi_slug="--$(printf '%s' "${ack_repo_real#/}" | tr '/' '-')--"
pi_sdir="$ack_home/.pi/agent/sessions/$pi_slug"
mkdir -p "$pi_sdir"
pi_ts_after=$(date -u -v+60S '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date -u -d '+60 seconds' '+%Y-%m-%dT%H:%M:%SZ')
cat > "$pi_sdir/2026-12-18T12-00-00Z_sess-ack-1.jsonl" <<EOF
{"type":"session","id":"sess-ack-1","timestamp":"$pi_ts_after"}
{"type":"message","timestamp":"$pi_ts_after","message":{"role":"assistant","content":[{"type":"text","text":"Red Ink Slice 1 shape looks clean."}]}}
{"type":"message","timestamp":"$pi_ts_after","message":{"role":"user","content":[{"type":"text","text":"LGTM"}]}}
{"type":"message","timestamp":"$pi_ts_after","message":{"role":"toolResult","toolCallId":"c1","isError":false,"content":[{"type":"text","text":"{\"ok\":true,\"quest\":\"q-ack\",\"tag\":\"v0.1.0\",\"preview_digest\":\"$ack_digest\"}"}]}}
{"type":"message","timestamp":"$pi_ts_after","message":{"role":"assistant","content":[{"type":"text","text":"Release preview for q-ack v0.1.0 (preview_digest $ack_digest). Ready to ship?"}]}}
{"type":"message","timestamp":"$pi_ts_after","message":{"role":"user","content":[{"type":"text","text":"LGTM, ship it!"}]}}
{"type":"message","timestamp":"$pi_ts_after","message":{"role":"toolResult","toolCallId":"c2","isError":false,"content":[{"type":"text","text":"{\"ok\":true,\"quest\":\"q-ack\",\"tag\":\"v0.1.0\",\"preview_digest\":\"$ack_digest\"}"}]}}
{"type":"message","timestamp":"$pi_ts_after","message":{"role":"user","content":[{"type":"text","text":"\"LGTM\""}]}}
{"type":"message","timestamp":"$pi_ts_after","message":{"role":"toolResult","toolCallId":"c3","isError":false,"content":[{"type":"text","text":"{\"ok\":true,\"quest\":\"q-ack\",\"tag\":\"v0.1.0\",\"preview_digest\":\"$ack_digest\"}"}]}}
{"type":"message","timestamp":"$pi_ts_after","message":{"role":"user","content":[{"type":"text","text":"approve node-n1 human-actor"}]}}
EOF

# 14c. Usage & invalid ack rejections (latest, --publish-only + ack, generic earlier LGTM, quoted LGTM, node approval, assistant step, scope drift)
rc=0; out_lat=$(ack_bp3 release q-ack --no-gh --no-deploy --ack-session latest --ack-step 6 --preview-digest "$ack_digest" 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "latest rc=$rc: $out_lat"
echo "$out_lat" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "latest code: $out_lat"
rc=0; out_po=$(ack_bp3 release q-ack --publish-only --ack-session sess-ack-1 --ack-step 6 --preview-digest "$ack_digest" 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "publish-only + ack rc=$rc: $out_po"
echo "$out_po" | jq -e '.error.code == "E_USAGE"' >/dev/null || fail "publish-only + ack code: $out_po"
# Step 3: earlier generic Red Ink LGTM (no preceding release preview) -> E_ACK_INVALID
rc=0; out_gen=$(ack_bp3 release q-ack --no-gh --no-deploy --ack-session sess-ack-1 --ack-step 3 --preview-digest "$ack_digest" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "generic LGTM rc=$rc: $out_gen"
echo "$out_gen" | jq -e '.error.code == "E_ACK_INVALID" and .error.facts.reason == "missing_release_preview"' >/dev/null || fail "generic LGTM code: $out_gen"
# Step 5: assistant turn (not owner turn) -> E_ACK_INVALID
rc=0; out_asst=$(ack_bp3 release q-ack --no-gh --no-deploy --ack-session sess-ack-1 --ack-step 5 --preview-digest "$ack_digest" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "assistant step rc=$rc: $out_asst"
echo "$out_asst" | jq -e '.error.code == "E_ACK_INVALID" and .error.facts.reason == "not_owner_turn"' >/dev/null || fail "assistant step code: $out_asst"
# Step 8: quoted "LGTM" -> E_ACK_INVALID
rc=0; out_q=$(ack_bp3 release q-ack --no-gh --no-deploy --ack-session sess-ack-1 --ack-step 8 --preview-digest "$ack_digest" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "quoted LGTM rc=$rc: $out_q"
echo "$out_q" | jq -e '.error.code == "E_ACK_INVALID"' >/dev/null || fail "quoted LGTM code: $out_q"
# Step 10: node approval only -> E_ACK_INVALID
rc=0; out_na=$(ack_bp3 release q-ack --no-gh --no-deploy --ack-session sess-ack-1 --ack-step 10 --preview-digest "$ack_digest" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "node approval rc=$rc: $out_na"
echo "$out_na" | jq -e '.error.code == "E_ACK_INVALID" and .error.facts.reason == "node_approval_only"' >/dev/null || fail "node approval code: $out_na"
# Toggling --no-deploy changes scope -> E_STALE_WORLD
rc=0; out_sw=$(ack_bp3 release q-ack --no-gh --ack-session sess-ack-1 --ack-step 6 --preview-digest "$ack_digest" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "scope toggle rc=$rc: $out_sw"
echo "$out_sw" | jq -e '.error.code == "E_STALE_WORLD"' >/dev/null || fail "scope toggle code: $out_sw"

# 14d. Pre-CAS failure (verify_merged_tree fails) does NOT burn the ack; retry with passing verify succeeds!
rc=0; out_vf=$(BP3_RELEASE_VERIFY_CMD=false ack_bp3 release q-ack --no-gh --no-deploy --ack-session sess-ack-1 --ack-step 6 --preview-digest "$ack_digest" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "pre-CAS verify failure rc=$rc: $out_vf"
echo "$out_vf" | jq -e '.error.code == "E_VERIFY_FAILED"' >/dev/null || fail "pre-CAS verify failure code: $out_vf"
[ "$(sqlite3 "$ack_db" "SELECT COUNT(*) FROM release_acks;")" = "0" ] || fail "pre-CAS verify failure burned release_acks row!"

# 14e. Valid owner turn executes release WITHOUT BP3_DECIDER=human, recording approver & executor separately
out_ack_ok=$(BP3_RELEASE_VERIFY_CMD=true ack_bp3 release q-ack --no-gh --no-deploy --ack-session sess-ack-1 --ack-step 6 --preview-digest "$ack_digest") || fail "acked release failed: $out_ack_ok"
echo "$out_ack_ok" | jq -e --arg d "$ack_digest" \
  '.ok == true and .tag == "v0.1.0" and .approver == "human" and .executor.decider == "agent" and .executor.harness == "pi" and .executor.model == "gpt-5" and .ack.session_id == "sess-ack-1" and .ack.turn_step == 6 and .ack.preview_digest == $d' >/dev/null || fail "acked release json: $out_ack_ok"
ack_row_cnt=$(sqlite3 "$ack_db" "SELECT COUNT(*) FROM release_acks WHERE session_id='sess-ack-1' AND turn_step=6 AND approver='human' AND executor_decider='agent' AND mode='quest' AND target_id='q-ack' AND release_tag='v0.1.0';")
[ "$ack_row_cnt" = "1" ] || fail "expected 1 release_acks row, got $ack_row_cnt"
led_extra=$(sqlite3 "$ack_db" "SELECT json_extract(extra_json, '$.approver') || ':' || json_extract(extra_json, '$.executor.decider') || ':' || json_extract(extra_json, '$.ack.session_id') FROM ledger_events WHERE quest='q-ack' AND edge='promote';")
[ "$led_extra" = "human:agent:sess-ack-1" ] || fail "unexpected promote extra_json: $led_extra"

# 14f. Duplicate invocation after promote fails E_ACK_REPLAY
rc=0; out_rep=$(ack_bp3 release q-ack --no-gh --no-deploy --ack-session sess-ack-1 --ack-step 6 --preview-digest "$ack_digest" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "replay rc=$rc: $out_rep"
echo "$out_rep" | jq -e '.ok == false and .error.code == "E_ACK_REPLAY"' >/dev/null || fail "replay code: $out_rep"

# 14g. Commit drift on --commit acked release fails E_STALE_WORLD
out_c_dry=$(ack_bp3 release --commit HEAD --dry-run --no-gh --no-deploy) || fail "commit dry-run failed: $out_c_dry"
c_dig=$(echo "$out_c_dry" | jq -r .preview_digest)
c_head=$(git -C "$ack_repo" rev-parse HEAD)
printf 'drift commit\n' > "$ack_repo/drift2.txt"
git -C "$ack_repo" add drift2.txt && git -C "$ack_repo" commit -qm "chore: drift after dry-run"
rc=0; out_cd=$(ack_bp3 release --commit "$c_head" --no-gh --no-deploy --ack-session sess-ack-1 --ack-step 99 --preview-digest "$c_dig" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "commit drift rc=$rc: $out_cd"
echo "$out_cd" | jq -e '.error.code == "E_STALE_WORLD"' >/dev/null || fail "commit drift code: $out_cd"; ok

# Observe the real proposed commit after Git constructs it, before ref mutation.
(
  export HOME="$work/stamp-home" BP3_DB="$work/stamp.sqlite" BP3_DESKS_DIR="$work/stamp-desks"
  mkdir -p "$HOME" "$work/interpose"
  host="$work/stamp"
  make_host_repo "$host"
  cd "$host"
  mkdir -p docs/maps/stamp
  printf '%s\n' '{"version":1,"id":"stamp","title":"Stamp","context":"c","tldr":"t","status":"proposed","tracks":[{"id":"base","title":"Base"}],"quests":[{"slug":"piece","track":"base","summary":"s","owns":["work-piece.txt"]}]}' > docs/maps/stamp/map.json
  echo 0.0.0 > VERSION
  chmod +x VERSION
  git add . && git commit -qm frame
  original=$(git rev-parse HEAD)
  git switch -qc map/stamp
  land_one_node "$host" piece n1 "feat: include piece"
  source_sha=$(git rev-parse HEAD)
  git switch -q master
  REAL_GIT=$(command -v git)
  export REAL_GIT
  cat > "$work/interpose/git" <<'GIT'
#!/usr/bin/env bash
set -eu
args=("$@")
if [ "$1" = -C ]; then cd "$2"; shift 2; fi
if [ "$1" = update-ref ] && [ "$2" = --stdin ] && [ -n "${COMPETE:-}" ]; then
  # Make one real competing write immediately before the transaction.
  case $COMPETE in
    source) "$REAL_GIT" update-ref refs/heads/map/stamp master ;;
    target) "$REAL_GIT" update-ref refs/heads/master map/stamp ;;
    tag) "$REAL_GIT" tag v0.1.0 master ;;
  esac
fi
if [ "$1" = commit-tree ] && [ -n "${DAMAGE:-}" ]; then
  export GIT_INDEX_FILE="$HOME/stamp-index"
  "$REAL_GIT" read-tree "$2"
  path=docs/quests/piece/quest.json
  case $DAMAGE in
    bytes) oid=$("$REAL_GIT" show ":$path" | jq '.title="wrong"' | "$REAL_GIT" hash-object -w --stdin)
           "$REAL_GIT" update-index --cacheinfo "100644,$oid,$path" ;;
    mode) "$REAL_GIT" update-index --chmod=-x VERSION ;;
    parent) exec "$REAL_GIT" commit-tree "$2" -p master ;;
    missing) "$REAL_GIT" read-tree map/stamp ;;
    extra) "$REAL_GIT" update-index --force-remove README.md ;;
    subtree)
      empty=$("$REAL_GIT" mktree </dev/null)
      tree=$({ "$REAL_GIT" ls-tree "$2"; printf '040000 tree %s\tempty\n' "$empty"; } | "$REAL_GIT" mktree)
      exec "$REAL_GIT" commit-tree "$tree" "${@:3}" ;;
  esac
  exec "$REAL_GIT" commit-tree "$("$REAL_GIT" write-tree)" "${@:3}"
fi
exec "$REAL_GIT" "${args[@]}"
GIT
  chmod +x "$work/interpose/git"
  release_stamp() {
    PATH="$work/interpose:$PATH" BP3_DECIDER=human run_bp3 "$host" release --map stamp --no-gh --no-deploy
  }
  for damage in bytes mode parent missing extra subtree; do
    rc=0; out=$(DAMAGE=$damage release_stamp) || rc=$?
    [ "$rc" = 1 ] || fail "stamp $damage: $out"
    jq -e '.error.code=="E_VERIFY_FAILED"' <<<"$out" >/dev/null || fail "$damage: $out"
    [ "$(git rev-parse master)" = "$original" ] || fail "partial stamp"
    [ -z "$(git tag)" ] || fail "partial tag"
  done
  # The index writer cannot preserve an empty source subtree: refuse
  # rather than silently deleting it during the transformation.
  empty=$(git mktree </dev/null)
  tree=$({ git ls-tree map/stamp; printf '040000 tree %s\tkeep\n' "$empty"; } | git mktree)
  with_empty=$(git commit-tree "$tree" -p "$source_sha" -m "keep empty")
  git update-ref refs/heads/map/stamp "$with_empty" "$source_sha"
  rc=0; out=$(release_stamp) || rc=$?
  [ "$rc" = 1 ] || fail "deleted empty tree: $out"
  jq -e '.error.code=="E_VERIFY_FAILED"' <<<"$out" >/dev/null || fail "$out"
  [ "$(git rev-parse master)" = "$original" ] || fail "partial stamp"
  git update-ref refs/heads/map/stamp "$source_sha" "$with_empty"
  for race in source target tag; do
    rc=0; out=$(COMPETE=$race release_stamp) || rc=$?
    [ "$rc" = 1 ] || fail "race $race: $out"
    jq -e '.error.code=="E_STALE_WORLD" and .error.facts.attempts==1' <<<"$out" >/dev/null || fail "$out"
    case $race in
      source)
        [ "$(git rev-parse map/stamp)" = "$original" ] || fail "missing source race"
        git update-ref refs/heads/map/stamp "$source_sha" "$original" ;;
      target)
        [ "$(git rev-parse master)" = "$source_sha" ] || fail "target overwritten"
        git update-ref refs/heads/master "$original" "$source_sha" ;;
      tag)
        [ "$(git rev-parse v0.1.0)" = "$original" ] || fail "tag overwritten"
        git tag -d v0.1.0 >/dev/null ;;
    esac
    [ "$(git rev-parse master)" = "$original" ] || fail "unexpected target"
    [ "$(git rev-parse map/stamp)" = "$source_sha" ] || fail "unexpected source"
    [ -z "$(git tag)" ] || fail "unexpected tag"
  done
  # The source is still a host even when the clean caller looks like self.
  git switch -qc caller
  mkdir -p src/quest bin
  touch src/quest/marker bin/bp3
  git add . && git commit -qm caller
  release_stamp | jq -e '.ok' >/dev/null
  git switch -q master
  [ "$(git rev-parse master^)" = "$source_sha" ] || fail "wrong stamp parent"
  [ -x VERSION ] || fail "mode"
  grep -qx 0.1.0 VERSION || fail "version"
  jq -e '.status=="landed"' docs/quests/piece/quest.json >/dev/null
  jq -e '.status=="landed"' docs/maps/stamp/map.json >/dev/null
)
ok
# --- 15. Fast version-bump drift (#137) & conditional TTY stderr phase progress (#138) ---

# 15a. Host-mode stacked release after pure VERSION bump skips BP3_RELEASE_VERIFY_CMD=false (drift_kind=doc_only, verified_merged=lint)
r10="$work/stacked-host-ver"
make_host_repo "$r10"
printf '0.5.0\n' > "$r10/VERSION"
printf 'lint:\n\t@true\n' > "$r10/Makefile"
git -C "$r10" add VERSION Makefile && git -C "$r10" commit -qm "chore: host VERSION and Makefile lint"
git -C "$r10" tag -a v0.5.0 -m "v0.5.0"
base_r10=$(git -C "$r10" rev-parse master)

git -C "$r10" checkout -q -b quest/qh1 "$base_r10"
land_one_node "$r10" qh1 n1 "feat: qh1" "minor"
git -C "$r10" checkout -q -b quest/qh2 quest/qh1
land_one_node "$r10" qh2 n1 "feat: qh2 stacked" "minor"
git -C "$r10" checkout -q master

out_qh1=$(BP3_DECIDER=human run_bp3 "$r10" release qh1 --no-gh --no-deploy) || fail "qh1 release failed: $out_qh1"
echo "$out_qh1" | jq -e '.ok == true and .tag == "v0.6.0" and .strategy == "fast_forward"' >/dev/null || fail "qh1 json: $out_qh1"
[ "$(cat "$r10/VERSION")" = "0.6.0" ] || fail "qh1 VERSION mismatch"

# Stacked qh2: master drifted only by qh1/quest.json (status=landed) + pure VERSION 0.5.0->0.6.0 -> doc_only + fast lint!
out_qh2=$(BP3_RELEASE_VERIFY_CMD="false" BP3_DECIDER=human run_bp3 "$r10" release qh2 --no-gh --no-deploy 2>"$work/qh2.err") || fail "stacked host VERSION qh2 failed: $out_qh2"
echo "$out_qh2" | jq -e '.ok == true and .tag == "v0.7.0" and .strategy == "merge" and .drift_kind == "doc_only" and .verified_merged == "lint"' >/dev/null || fail "qh2 json: $out_qh2"
[ ! -s "$work/qh2.err" ] || fail "non-TTY stderr must emit 0 bytes, got: $(cat "$work/qh2.err")"
[ "$(cat "$r10/VERSION")" = "0.7.0" ] || fail "qh2 VERSION mismatch"; ok

# Host-mode negative: multi-line/corrupt VERSION drift fails closed to Code (E_VERIFY_FAILED)
m_r10=$(git -C "$r10" rev-parse master)
git -C "$r10" checkout -q -b quest/qh3 "$m_r10"
land_one_node "$r10" qh3 n1 "feat: qh3" "patch"
git -C "$r10" checkout -q master
printf '0.7.1\nextra\n' > "$r10/VERSION"
git -C "$r10" add VERSION && git -C "$r10" commit -qm "chore: corrupt multiline VERSION"
if out_qh3=$(BP3_RELEASE_VERIFY_CMD="false" BP3_DECIDER=human run_bp3 "$r10" release qh3 --no-gh --no-deploy 2>&1); then fail "corrupt VERSION drift accepted"; fi
echo "$out_qh3" | jq -e '.error.code == "E_VERIFY_FAILED" and .error.facts.drift_kind == "code"' >/dev/null || fail "corrupt VERSION code: $out_qh3"; ok

# 15b. Self-mode stacked release: pure bp3_version bump -> Doc_only (lint); non-version edit in gitx.ml -> Code (E_VERIFY_FAILED)
r11="$work/stacked-self-gitx"
make_host_repo "$r11"
mkdir -p "$r11/src/quest" "$r11/bin"
printf '(* header *)\nlet bp3_version = "0.2.0"\nlet helper = 1\n' > "$r11/src/quest/gitx.ml"
cp "$root/bin/bp3" "$r11/bin/bp3"
printf 'lint:\n\t@true\n' > "$r11/Makefile"
git -C "$r11" add . && git -C "$r11" commit -qm "chore: self repo base"
git -C "$r11" tag -a v0.2.0 -m "v0.2.0"
base_r11=$(git -C "$r11" rev-parse master)

git -C "$r11" checkout -q -b quest/qs1 "$base_r11"
land_one_node "$r11" qs1 n1 "feat: qs1" "minor"
git -C "$r11" checkout -q -b quest/qs2 quest/qs1
land_one_node "$r11" qs2 n1 "feat: qs2 stacked" "minor"
git -C "$r11" checkout -q master

out_qs1=$(BP3_DECIDER=human run_bp3 "$r11" release qs1 --no-gh --no-deploy) || fail "qs1 release failed: $out_qs1"
echo "$out_qs1" | jq -e '.ok == true and .tag == "v0.3.0"' >/dev/null || fail "qs1 json: $out_qs1"
grep -q 'let bp3_version = "0.3.0"' "$r11/src/quest/gitx.ml" || fail "qs1 gitx.ml not bumped"

# Stacked qs2 skips BP3_RELEASE_VERIFY_CMD=false with drift_kind=doc_only and verified_merged=lint
out_qs2=$(BP3_RELEASE_VERIFY_CMD="false" BP3_DECIDER=human run_bp3 "$r11" release qs2 --no-gh --no-deploy) || fail "stacked self gitx qs2 failed: $out_qs2"
echo "$out_qs2" | jq -e '.ok == true and .tag == "v0.4.0" and .strategy == "merge" and .drift_kind == "doc_only" and .verified_merged == "lint"' >/dev/null || fail "qs2 json: $out_qs2"
grep -q 'let bp3_version = "0.4.0"' "$r11/src/quest/gitx.ml" || fail "qs2 gitx.ml not bumped"; ok

# Non-version edit in src/quest/gitx.ml on master MUST fail closed to Code and trigger E_VERIFY_FAILED
m_r11=$(git -C "$r11" rev-parse master)
git -C "$r11" checkout -q -b quest/qs3 "$m_r11"
land_one_node "$r11" qs3 n1 "feat: qs3" "patch"
git -C "$r11" checkout -q master
printf '(* header *)\nlet bp3_version = "0.4.1"\nlet helper = 2\n' > "$r11/src/quest/gitx.ml"
git -C "$r11" add src/quest/gitx.ml && git -C "$r11" commit -qm "fix: real code change in gitx.ml"
if out_qs3=$(BP3_RELEASE_VERIFY_CMD="false" BP3_DECIDER=human run_bp3 "$r11" release qs3 --no-gh --no-deploy 2>&1); then fail "non-version gitx.ml edit accepted"; fi
echo "$out_qs3" | jq -e '.error.code == "E_VERIFY_FAILED" and .error.facts.drift_kind == "code"' >/dev/null || fail "non-version gitx.ml code: $out_qs3"; ok

# 15c. PTY-attached stderr emits phase lines strictly for executed phases while redirected stdout stays pure JSON; --dry-run stays quiet on PTY
bare_pty="$work/pty-bare.git"
git init -q --bare "$bare_pty"
r12="$work/pty-progress"
make_host_repo "$r12"
git -C "$r12" remote add origin "https://github.com/whyczz/demo-gh.git"
git -C "$r12" config "url.$bare_pty.insteadOf" "https://github.com/whyczz/demo-gh.git"
git -C "$r12" push -q -u origin master
mkdir -p "$work/gh-state-pty"
m_r12=$(git -C "$r12" rev-parse master)

# Prepare q-pty-merge (diverged code drift -> verify + cas + publish, no deploy)
git -C "$r12" checkout -q -b quest/q-pty-merge "$m_r12"
land_one_node "$r12" q-pty-merge n1 "feat: pty merge" "minor"
git -C "$r12" checkout -q master
echo "code drift" > "$r12/drift-code.txt"
git -C "$r12" add drift-code.txt && git -C "$r12" commit -qm "chore: code drift on master"
git -C "$r12" push -q origin master

# Helper: run bp3 release with stderr on a real PTY while redirecting stdout to a file.
run_pty_stderr() { # dir stdout_file args...
  local d=$1 out_f=$2; shift 2
  # shellcheck disable=SC2016 # intentional positional args inside sh -c
  (cd "$d" && BP3_ROOT="$d" script -q /dev/null sh -c 'bin=$1; out=$2; shift 2; "$bin" "$@" >"$out"' _ "$qbin" "$out_f" "$@" </dev/null) | tr -d '\r'
}

# --dry-run on PTY emits pure JSON and zero progress lines on stderr
bs=$(printf '\010')
pty_dry_out="$work/pty-dry.stdout"
pty_dry_err=$(run_pty_stderr "$r12" "$pty_dry_out" release q-pty-merge --dry-run)
pty_dry_err=$(printf '%s' "$pty_dry_err" | sed "1s/^\^D${bs}${bs}//")
jq -e '.ok == true and .dry_run == true' "$pty_dry_out" >/dev/null || fail "PTY dry-run stdout not clean JSON: $(cat "$pty_dry_out")"
if printf '%s\n' "$pty_dry_err" | grep -qF "bp3 release:"; then
  fail "PTY --dry-run emitted progress lines on stderr: $pty_dry_err"
fi; ok

# Real PTY release with merge + verify + GitHub publish + --no-deploy
pty_m_out="$work/pty-merge.stdout"
pty_m_err=$(BP3_DECIDER=human BP3_RELEASE_VERIFY_CMD="true" GH_STATE="$work/gh-state-pty" PATH="$work/fakebin:$PATH" \
  run_pty_stderr "$r12" "$pty_m_out" release q-pty-merge --no-deploy)
jq -e '.ok == true and .tag == "v0.1.0" and .strategy == "merge" and .verified_merged == "custom" and .release_kind == "github"' "$pty_m_out" >/dev/null || fail "PTY merge stdout not clean JSON: $(cat "$pty_m_out")"
printf '%s\n' "$pty_m_err" | grep -qF "bp3 release: verify:" || fail "PTY merge stderr missing verify tick: $pty_m_err"
printf '%s\n' "$pty_m_err" | grep -qF "bp3 release: cas:" || fail "PTY merge stderr missing cas tick: $pty_m_err"
printf '%s\n' "$pty_m_err" | grep -qF "bp3 release: publish:" || fail "PTY merge stderr missing publish tick: $pty_m_err"
if printf '%s\n' "$pty_m_err" | grep -qF "bp3 release: deploy:"; then
  fail "PTY merge --no-deploy emitted phantom deploy tick: $pty_m_err"
fi; ok

# Real PTY fast-forward release with --no-gh --no-deploy emits ONLY cas (zero verify/publish/deploy ticks)
land_one_node "$r12" q-pty-ff n1 "feat: pty ff" "patch"
pty_ff_out="$work/pty-ff.stdout"
pty_ff_err=$(BP3_DECIDER=human run_pty_stderr "$r12" "$pty_ff_out" release q-pty-ff --no-gh --no-deploy)
jq -e '.ok == true and .tag == "v0.1.1" and .strategy == "fast_forward"' "$pty_ff_out" >/dev/null || fail "PTY ff stdout not clean JSON: $(cat "$pty_ff_out")"
printf '%s\n' "$pty_ff_err" | grep -qF "bp3 release: cas:" || fail "PTY ff stderr missing cas tick: $pty_ff_err"
if printf '%s\n' "$pty_ff_err" | grep -qE "bp3 release: (verify|publish|deploy):"; then
  fail "PTY ff --no-gh --no-deploy emitted phantom skipped-phase tick: $pty_ff_err"
fi; ok

# Real PTY --publish-only emits ONLY publish (zero verify/cas/deploy ticks) while stdout stays pure JSON
pty_po_out="$work/pty-po.stdout"
pty_po_err=$(BP3_DECIDER=human GH_STATE="$work/gh-state-pty" PATH="$work/fakebin:$PATH" \
  run_pty_stderr "$r12" "$pty_po_out" release q-pty-ff --publish-only)
jq -e '.ok == true and .publish_only == true and .tag == "v0.1.1"' "$pty_po_out" >/dev/null || fail "PTY publish-only stdout not clean JSON: $(cat "$pty_po_out")"
printf '%s\n' "$pty_po_err" | grep -qF "bp3 release: publish:" || fail "PTY publish-only stderr missing publish tick: $pty_po_err"
if printf '%s\n' "$pty_po_err" | grep -qE "bp3 release: (verify|cas|deploy):"; then
  fail "PTY publish-only emitted phantom non-publish tick: $pty_po_err"
fi; ok

# Real PTY self-mode release WITH deploy enabled emits cas + deploy (zero verify/publish ticks)
mkdir -p "$r11/scripts"
printf '#!/usr/bin/env bash\nexit 0\n' > "$r11/scripts/install-bp3.sh"
chmod +x "$r11/scripts/install-bp3.sh"
git -C "$r11" add scripts/install-bp3.sh && git -C "$r11" commit -qm "chore: stub install script"
land_one_node "$r11" qs-deploy n1 "feat: deploy tick" "patch"
pty_dep_out="$work/pty-dep.stdout"
pty_dep_err=$(BP3_DECIDER=human PREFIX="$work/pty-prefix" BP3_RELEASE_ARTIFACT="$qbin" \
  run_pty_stderr "$r11" "$pty_dep_out" release qs-deploy --no-gh)
jq -e '.ok == true and .tag == "v0.4.1" and .deploy_status == "ok"' "$pty_dep_out" >/dev/null || fail "PTY deploy stdout not clean JSON: $(cat "$pty_dep_out")"
printf '%s\n' "$pty_dep_err" | grep -qF "bp3 release: cas:" || fail "PTY deploy stderr missing cas tick: $pty_dep_err"
printf '%s\n' "$pty_dep_err" | grep -qF "bp3 release: deploy:" || fail "PTY deploy stderr missing deploy tick: $pty_dep_err"
if printf '%s\n' "$pty_dep_err" | grep -qE "bp3 release: (verify|publish):"; then
  fail "PTY deploy emitted phantom verify/publish tick: $pty_dep_err"
fi; ok

# 15d. Piped non-TTY --progress streams flushed phase + elapsed heartbeat BEFORE child exits (#153),
#      preserves silent default non-TTY and silent --dry-run --progress, never leaks raw child output.
r12p="$work/piped-progress"
make_host_repo "$r12p"

# Help documents --progress with a Pi example
help_out=$(run_bp3 "$r12p" release --help)
printf '%s\n' "$help_out" | grep -qF -- "--progress" || fail "release --help missing --progress"
printf '%s\n' "$help_out" | grep -qF "Pi example:" || fail "release --help missing Pi example"; ok

# Prepare slow verification script gated by a sentinel file so we prove live observability BEFORE exit
cat > "$work/slow-verify.sh" <<'EOF'
#!/bin/sh
echo "RAW_SECRET_CHILD_LOG=hunter2"
echo "RAW_SECRET_STDERR=topsecret" >&2
touch "$VERIFY_STARTED"
i=0
while [ ! -f "$VERIFY_GO" ] && [ "$i" -lt 200 ]; do
  sleep 0.05
  i=$((i + 1))
done
rc=$(cat "$VERIFY_EXIT" 2>/dev/null || echo 0)
exit "$rc"
EOF
chmod +x "$work/slow-verify.sh"

# Helper: build a diverged quest on r12p that triggers code-drift verification
prep_diverged_quest() {
  local qname=$1 base_sha
  base_sha=$(git -C "$r12p" rev-parse master)
  git -C "$r12p" checkout -q -b "quest/$qname" "$base_sha"
  land_one_node "$r12p" "$qname" n1 "feat: $qname" "patch"
  git -C "$r12p" checkout -q master
  echo "drift-$qname" > "$r12p/drift-$qname.txt"
  git -C "$r12p" add "drift-$qname.txt" && git -C "$r12p" commit -qm "chore: drift $qname"
}

prep_diverged_quest q-pipe-prog

# --dry-run --progress emits 0 bytes on piped stderr (and PTY stderr)
dry_prog_out="$work/dry-prog.out"; dry_prog_err="$work/dry-prog.err"
(cd "$r12p" && BP3_ROOT="$r12p" "$qbin" release q-pipe-prog --dry-run --progress >"$dry_prog_out" 2>"$dry_prog_err" </dev/null)
jq -e '.ok == true and .dry_run == true' "$dry_prog_out" >/dev/null || fail "dry-run --progress stdout invalid: $(cat "$dry_prog_out")"
[ ! -s "$dry_prog_err" ] || fail "piped --dry-run --progress emitted stderr: $(cat "$dry_prog_err")"
# preview_digest matches with and without --progress
dry_plain_out="$work/dry-plain.out"
(cd "$r12p" && BP3_ROOT="$r12p" "$qbin" release q-pipe-prog --dry-run >"$dry_plain_out" 2>/dev/null </dev/null)
d_plain=$(jq -r '.preview_digest' "$dry_plain_out")
d_prog=$(jq -r '.preview_digest' "$dry_prog_out")
[ "$d_plain" = "$d_prog" ] || fail "preview_digest changed with --progress: $d_plain vs $d_prog"; ok

# Piped --progress on slow verify: observe BOTH phase update AND elapsed heartbeat BEFORE child finishes
v_started="$work/v1.started"; v_go="$work/v1.go"; v_exit="$work/v1.exit"
p_out="$work/pipe-prog.out"; p_err="$work/pipe-prog.err"
rm -f "$v_started" "$v_go" "$v_exit" "$p_out" "$p_err"
(cd "$r12p" && BP3_ROOT="$r12p" BP3_DECIDER=human BP3_RELEASE_HEARTBEAT_S=0.2 \
  VERIFY_STARTED="$v_started" VERIFY_GO="$v_go" VERIFY_EXIT="$v_exit" \
  BP3_RELEASE_VERIFY_CMD="sh $work/slow-verify.sh" \
  "$qbin" release q-pipe-prog --no-gh --no-deploy --progress >"$p_out" 2>"$p_err" </dev/null) &
rel_pid=$!

seen_hb=0
for _ in $(seq 1 80); do
  if [ -f "$p_err" ] \
     && grep -qF "bp3 release: verify: running custom (drift=code)..." "$p_err" \
     && grep -qE "bp3 release: verify: custom still running, elapsed [0-9]+s" "$p_err"; then
    seen_hb=1
    break
  fi
  sleep 0.05
done
# Verify child is STILL blocked (sentinel not created yet) when heartbeat was observed
[ "$seen_hb" -eq 1 ] || { touch "$v_go"; wait "$rel_pid" || true; fail "heartbeat not observed before child exit; stderr=$(cat "$p_err" 2>/dev/null)"; }
[ ! -f "$v_go" ] || fail "sentinel unexpectedly present"
echo 0 > "$v_exit"
touch "$v_go"
wait "$rel_pid" || fail "piped --progress release failed; stdout=$(cat "$p_out") stderr=$(cat "$p_err")"
jq -e '.ok == true and .tag == "v0.0.1" and .verified_merged == "custom"' "$p_out" >/dev/null || fail "piped --progress stdout not single JSON: $(cat "$p_out")"
grep -qF "bp3 release: cas:" "$p_err" || fail "piped --progress missing cas tick: $(cat "$p_err")"
if grep -qE "RAW_SECRET_CHILD_LOG|RAW_SECRET_STDERR|hunter2|topsecret|slow-verify\.sh" "$p_err"; then
  fail "piped --progress leaked raw child output or verify command to stderr: $(cat "$p_err")"
fi; ok

# Failure path with --progress: heartbeat observed before failing exit, stops cleanly, stdout stays single E_VERIFY_FAILED JSON
prep_diverged_quest q-pipe-fail
v2_started="$work/v2.started"; v2_go="$work/v2.go"; v2_exit="$work/v2.exit"
pf_out="$work/pipe-fail.out"; pf_err="$work/pipe-fail.err"
rm -f "$v2_started" "$v2_go" "$v2_exit" "$pf_out" "$pf_err"
(cd "$r12p" && BP3_ROOT="$r12p" BP3_DECIDER=human BP3_RELEASE_HEARTBEAT_S=0.2 \
  VERIFY_STARTED="$v2_started" VERIFY_GO="$v2_go" VERIFY_EXIT="$v2_exit" \
  BP3_RELEASE_VERIFY_CMD="sh $work/slow-verify.sh" \
  "$qbin" release q-pipe-fail --no-gh --no-deploy --progress >"$pf_out" 2>"$pf_err" </dev/null) &
rel_fail_pid=$!

seen_fail_hb=0
for _ in $(seq 1 80); do
  if [ -f "$pf_err" ] && grep -qE "bp3 release: verify: custom still running, elapsed [0-9]+s" "$pf_err"; then
    seen_fail_hb=1
    break
  fi
  sleep 0.05
done
[ "$seen_fail_hb" -eq 1 ] || { echo 1 > "$v2_exit"; touch "$v2_go"; wait "$rel_fail_pid" || true; fail "fail-path heartbeat not observed before exit"; }
echo 1 > "$v2_exit"
touch "$v2_go"
fail_rc=0; wait "$rel_fail_pid" || fail_rc=$?
[ "$fail_rc" -eq 1 ] || fail "expected exit 1 on failed verify, got $fail_rc"
jq -e '.ok == false and .error.code == "E_VERIFY_FAILED"' "$pf_out" >/dev/null || fail "fail-path stdout not E_VERIFY_FAILED JSON: $(cat "$pf_out")"
if grep -qE "RAW_SECRET_CHILD_LOG|hunter2" "$pf_err"; then
  fail "fail-path leaked raw child output to stderr: $(cat "$pf_err")"
fi; ok

# Default non-TTY without --progress emits 0 bytes on stderr even with slow verify
ps_out="$work/pipe-silent.out"; ps_err="$work/pipe-silent.err"
(cd "$r12p" && BP3_ROOT="$r12p" BP3_DECIDER=human BP3_RELEASE_HEARTBEAT_S=0.2 \
  BP3_RELEASE_VERIFY_CMD="sleep 0.35" \
  "$qbin" release q-pipe-fail --no-gh --no-deploy >"$ps_out" 2>"$ps_err" </dev/null)
jq -e '.ok == true and .tag == "v0.0.2"' "$ps_out" >/dev/null || fail "default silent piped release stdout invalid: $(cat "$ps_out")"
[ ! -s "$ps_err" ] || fail "default non-TTY release emitted stderr without --progress: $(cat "$ps_err")"; ok

# --- 16. Alpha MOVE FAST verb-removal fixture (#136): major->minor clamp + ## Breaking changes vs unchanged beta/prod ---
r13="$work/alpha-move-fast"
make_host_repo "$r13"
printf '{"version":1,"repo":"alpha-fx","lifecycle":"alpha","execution":{"gate":"true"}}\n' > "$r13/backpack.json"
printf '0.1.0\n' > "$r13/VERSION"
git -C "$r13" add backpack.json VERSION && git -C "$r13" commit -qm "chore: alpha backpack and VERSION"
git -C "$r13" tag -a v0.1.0 -m "v0.1.0"

# Alpha verb-removal quest: declared bump=major, NO blast_radius, NO compat shim -> ships in 1 authorized release
mkdir -p "$r13/docs/quests/q-drop-verb"
cat > "$r13/docs/quests/q-drop-verb/quest.json" <<'EOF'
{
  "version": 1, "quest": "q-drop-verb", "status": "proposed", "date": "2026-12-18",
  "title": "Remove legacy CLI verb", "tldr": "Drop deprecated verb cleanly with zero compat shim.",
  "bump": "major",
  "chapters": {"nodes": [{"id": "n1", "title": "drop-verb", "tldr": "Remove legacy verb directly without shim.", "kind": "direct", "intent": "remove verb", "output": "work.txt",
    "acceptance": {"objective": "verb removed", "prove_by": ["true"], "done_when": "green"}}]}
}
EOF
git -C "$r13" add docs/quests/q-drop-verb/ && git -C "$r13" commit -qm "docs: frame q-drop-verb"
run_bp3 "$r13" q c q-drop-verb --file docs/quests/q-drop-verb/quest.json >/dev/null
printf 'verb removed\n' > "$r13/work.txt"
git -C "$r13" add work.txt && git -C "$r13" commit -qm "feat!: remove legacy CLI verb"
drop_sha=$(git -C "$r13" rev-parse HEAD)
run_bp3 "$r13" q q-drop-verb n n1 e handoff --commit "$drop_sha" --reason "removed verb" >/dev/null
out_alpha=$(BP3_DECIDER=human run_bp3 "$r13" release q-drop-verb --no-gh --no-deploy) || fail "alpha verb-removal release failed: $out_alpha"
echo "$out_alpha" | jq -e '.ok == true and .lifecycle == "alpha" and .declared_bump == "major" and .bump == "minor" and .tag == "v0.2.0" and (.warnings | any(.code == "W_PRE_PROD_MAJOR_CLAMPED"))' >/dev/null || fail "alpha verb-removal json: $out_alpha"
alpha_notes=$(echo "$out_alpha" | jq -r .notes)
printf '%s\n' "$alpha_notes" | grep -qF "## Breaking changes" || fail "alpha notes missing Breaking changes: $alpha_notes"
printf '%s\n' "$alpha_notes" | grep -qF "clamped to minor under pre-prod lifecycle" || fail "alpha notes missing clamp detail: $alpha_notes"
awk '/^## Breaking changes$/{b=NR} /^## What changed$/{w=NR} END{exit !(b>0 && w>0 && b<w)}' <<< "$alpha_notes" || fail "Breaking changes must precede What changed: $alpha_notes"
# Minor alpha quest omits ## Breaking changes
land_one_node "$r13" q-minor-alpha n1 "feat: small polish" "minor"
out_alpha_minor=$(BP3_DECIDER=human run_bp3 "$r13" release q-minor-alpha --no-gh --no-deploy) || fail "alpha minor release failed: $out_alpha_minor"
echo "$out_alpha_minor" | jq -e '.ok == true and .tag == "v0.3.0" and (.notes | contains("## Breaking changes") | not)' >/dev/null || fail "alpha minor should omit Breaking changes: $out_alpha_minor"
# Prod major quest keeps major bump (0 clamp warning) and still emits ## Breaking changes
printf '{"version":1,"repo":"prod-fx","lifecycle":"prod","execution":{"gate":"true"}}\n' > "$r13/backpack.json"
git -C "$r13" add backpack.json && git -C "$r13" commit -qm "chore: switch to prod lifecycle"
land_one_node "$r13" q-prod-major n1 "feat!: prod breaking change" "major"
out_prod_major=$(BP3_DECIDER=human run_bp3 "$r13" release q-prod-major --no-gh --no-deploy) || fail "prod major release failed: $out_prod_major"
echo "$out_prod_major" | jq -e '.ok == true and .lifecycle == "prod" and .declared_bump == "major" and .bump == "major" and .tag == "v1.0.0" and ((.warnings // []) | any(.code == "W_PRE_PROD_MAJOR_CLAMPED") | not)' >/dev/null || fail "prod major json: $out_prod_major"
prod_notes=$(echo "$out_prod_major" | jq -r .notes)
printf '%s\n' "$prod_notes" | grep -qF "## Breaking changes" || fail "prod major notes missing Breaking changes: $prod_notes"
if printf '%s\n' "$prod_notes" | grep -qF "clamped to minor"; then fail "prod major notes must not mention clamp: $prod_notes"; fi
awk '/^## Breaking changes$/{b=NR} /^## What changed$/{w=NR} END{exit !(b>0 && w>0 && b<w)}' <<< "$prod_notes" || fail "prod Breaking changes must precede What changed: $prod_notes"; ok

# --- 17. Up-front auto-land release (#174): commit+ticket --auto, quest --auto, fail-closed guards, manual --ticket ---
r14="$work/auto-land-fx"
make_host_repo "$r14"
printf '{"version":1,"repo":"al-fx","lifecycle":"alpha","execution":{"gate":"test -f work-ok.txt"}}\n' > "$r14/backpack.json"
printf '{"version":1,"repo":"al-fx","summary":"fx","chapters":{"terms":[],"rules":{"languages":["bash"],"libraries":[],"cli_surfaces":[],"signoffs":[{"date":"2026-12-29","owner_words":"ok"}]},"grading":{"gate":"test -f work-ok.txt","severity_policy":"block_critical_major","rules":[]},"craft":{"rules":[]},"claims":[]}}\n' > "$r14/context.json"
printf 'ok\n' > "$r14/work-ok.txt"
printf '0.0.1\n' > "$r14/VERSION"
git -C "$r14" add backpack.json context.json work-ok.txt VERSION && git -C "$r14" commit -qm "chore: init alpha auto-land fixture"
git -C "$r14" tag -a v0.0.1 -m "v0.0.1"
run_bp3 "$r14" repo add "$r14" --name al-fx >/dev/null

# 17a. --commit <sha> --ticket <id> --auto runs trusted target execution.gate fresh even on fast-forward (ignoring BP3_RELEASE_VERIFY_CMD)
t1_id=$(BP3_DECIDER=human run_bp3 "$r14" ticket add --to al-fx --from al-fx --kind bug --auto-land --title "Fix parser" | jq -r '.ticket.id')
[ "$t1_id" -ge 1 ] || fail "ticket 1 id: $t1_id"
git -C "$r14" checkout -qb fix/t1
printf 'fix 1\n' > "$r14/fix1.txt"
git -C "$r14" add fix1.txt && git -C "$r14" commit -qm "fix: handle parser edge"
fix1_sha=$(git -C "$r14" rev-parse HEAD)
git -C "$r14" checkout -q master
before_m=$(git -C "$r14" rev-parse master)

# Dry-run surfaces auto_land.eligible=true and ticket_id
out_dr=$(run_bp3 "$r14" release --commit "$fix1_sha" --ticket "$t1_id" --dry-run --no-gh --no-deploy) || fail "commit ticket dry-run failed: $out_dr"
echo "$out_dr" | jq -e --argjson tid "$t1_id" '.ok == true and .dry_run == true and .ticket_id == $tid and .auto_land.eligible == true and (.auto_land.reasons | length == 0) and (.closed_tickets == [$tid])' >/dev/null || fail "commit ticket dry-run json: $out_dr"; ok

# Real --auto WITHOUT BP3_DECIDER=human and WITH poisoned BP3_RELEASE_VERIFY_CMD="false" must succeed using trusted execution.gate
out_ca=$(BP3_RELEASE_VERIFY_CMD="false" run_bp3 "$r14" release --commit "$fix1_sha" --ticket "$t1_id" --auto --no-gh --no-deploy) || fail "commit --auto failed: $out_ca"
echo "$out_ca" | jq -e --argjson tid "$t1_id" --arg pol "$before_m" '.ok == true and .approver == "policy:auto_land" and .verified_merged == "auto_gate" and .auto_land.policy_commit == $pol and .auto_land.ticket_id == $tid and .ticket_id == $tid and (.closed_tickets == [$tid]) and .tag == "v0.0.2"' >/dev/null || fail "commit --auto json: $out_ca"
tag_body=$(git -C "$r14" for-each-ref --format='%(contents)' refs/tags/v0.0.2)
printf '%s\n' "$tag_body" | grep -qF "Approver: policy:auto_land" || fail "v0.0.2 missing Approver trailer: $tag_body"
printf '%s\n' "$tag_body" | grep -qF "Ticket: #$t1_id" || fail "v0.0.2 missing Ticket trailer: $tag_body"
run_bp3 "$r14" ticket read "$t1_id" | jq -e '.ticket.status == "done"' >/dev/null || fail "ticket #$t1_id not closed"; ok

# 17b. Unopted ticket fails closed with E_AUTO_LAND_INELIGIBLE and 0 mutations
t2_id=$(run_bp3 "$r14" ticket add --to al-fx --from al-fx --kind bug --title "Unopted fix" | jq -r '.ticket.id')
git -C "$r14" checkout -qb fix/t2
printf 'fix 2\n' > "$r14/fix2.txt"
git -C "$r14" add fix2.txt && git -C "$r14" commit -qm "fix: unopted"
fix2_sha=$(git -C "$r14" rev-parse HEAD)
git -C "$r14" checkout -q master
before_m=$(git -C "$r14" rev-parse master)
if out_unopt=$(run_bp3 "$r14" release --commit "$fix2_sha" --ticket "$t2_id" --auto --no-gh --no-deploy 2>&1); then fail "unopted ticket auto-landed"; fi
echo "$out_unopt" | jq -e '.error.code == "E_AUTO_LAND_INELIGIBLE" and (.error.facts.reasons | index("work_item_not_opted_in") != null)' >/dev/null || fail "unopted error: $out_unopt"
[ "$(git -C "$r14" rev-parse master)" = "$before_m" ] || fail "unopted moved master"
run_bp3 "$r14" ticket read "$t2_id" | jq -e '.ticket.status == "open"' >/dev/null || fail "unopted closed ticket"; ok

# 17c. Manual --commit --ticket <id> (with BP3_DECIDER=human) closes the ticket and records approver=human
out_man=$(BP3_DECIDER=human run_bp3 "$r14" release --commit "$fix2_sha" --ticket "$t2_id" --no-gh --no-deploy) || fail "manual commit --ticket failed: $out_man"
echo "$out_man" | jq -e --argjson tid "$t2_id" '.ok == true and .approver == "human" and .ticket_id == $tid and (.closed_tickets == [$tid]) and .tag == "v0.0.3"' >/dev/null || fail "manual commit --ticket json: $out_man"
run_bp3 "$r14" ticket read "$t2_id" | jq -e '.ticket.status == "done"' >/dev/null || fail "manual commit --ticket did not close ticket"; ok

# 17d. <quest> --auto ships a cold-graded quest whose master:quest.json has auto_land=true
mkdir -p "$r14/docs/quests/q-al-ok"
cat > "$r14/docs/quests/q-al-ok/quest.json" <<'EOF'
{
  "version": 1, "quest": "q-al-ok", "status": "proposed", "date": "2026-12-29",
  "title": "Auto-landable quest", "tldr": "Low-blast-radius alpha quest.",
  "bump": "minor", "auto_land": true,
  "chapters": {"nodes": [{"id": "n1", "title": "work", "tldr": "Do safe work.", "kind": "direct", "intent": "do work", "output": "qwork.txt",
    "acceptance": {"objective": "done", "prove_by": ["true"], "done_when": "green"}}]}
}
EOF
git -C "$r14" add docs/quests/q-al-ok/ && git -C "$r14" commit -qm "docs: frame q-al-ok"
run_bp3 "$r14" q c q-al-ok --file docs/quests/q-al-ok/quest.json >/dev/null
git -C "$r14" checkout -qb quest/q-al-ok
printf 'quest work\n' > "$r14/qwork.txt"
git -C "$r14" add qwork.txt && git -C "$r14" commit -qm "feat: q-al-ok work"
q_ok_sha=$(git -C "$r14" rev-parse HEAD)
run_bp3 "$r14" q q-al-ok n n1 e handoff --commit "$q_ok_sha" --reason "done" >/dev/null
git -C "$r14" checkout -q master
out_qa=$(run_bp3 "$r14" release q-al-ok --auto --no-gh --no-deploy) || fail "quest --auto failed: $out_qa"
echo "$out_qa" | jq -e '.ok == true and .approver == "policy:auto_land" and .tag == "v0.1.0" and .verified_merged == "auto_gate"' >/dev/null || fail "quest --auto json: $out_qa"
tag_qbody=$(git -C "$r14" for-each-ref --format='%(contents)' refs/tags/v0.1.0)
printf '%s\n' "$tag_qbody" | grep -qF "Approver: policy:auto_land" || fail "v0.1.0 missing Approver trailer: $tag_qbody"; ok

# 17e. Candidate-only flip of quest.json#auto_land=true fails closed
mkdir -p "$r14/docs/quests/q-al-spoof"
cat > "$r14/docs/quests/q-al-spoof/quest.json" <<'EOF'
{
  "version": 1, "quest": "q-al-spoof", "status": "proposed", "date": "2026-12-29",
  "title": "Unopted quest", "tldr": "Quest with auto_land=false on master.",
  "bump": "minor", "auto_land": false,
  "chapters": {"nodes": [{"id": "n1", "title": "spoof", "tldr": "Try spoofing auto_land.", "kind": "direct", "intent": "spoof", "output": "spoof.txt",
    "acceptance": {"objective": "done", "prove_by": ["true"], "done_when": "green"}}]}
}
EOF
git -C "$r14" add docs/quests/q-al-spoof/ && git -C "$r14" commit -qm "docs: frame q-al-spoof"
run_bp3 "$r14" q c q-al-spoof --file docs/quests/q-al-spoof/quest.json >/dev/null
git -C "$r14" checkout -qb quest/q-al-spoof
sed 's/"auto_land": false/"auto_land": true/' "$r14/docs/quests/q-al-spoof/quest.json" > "$r14/docs/quests/q-al-spoof/quest.json.tmp"
mv "$r14/docs/quests/q-al-spoof/quest.json.tmp" "$r14/docs/quests/q-al-spoof/quest.json"
printf 'spoof\n' > "$r14/spoof.txt"
git -C "$r14" add docs/quests/q-al-spoof/quest.json spoof.txt && git -C "$r14" commit -qm "feat: spoof auto_land"
spoof_sha=$(git -C "$r14" rev-parse HEAD)
run_bp3 "$r14" q q-al-spoof n n1 e handoff --commit "$spoof_sha" --allow-protected --reason "spoof" >/dev/null
git -C "$r14" checkout -q master
before_m=$(git -C "$r14" rev-parse master)
if out_sp=$(run_bp3 "$r14" release q-al-spoof --auto --no-gh --no-deploy 2>&1); then fail "spoofed quest auto-landed"; fi
echo "$out_sp" | jq -e '.error.code == "E_AUTO_LAND_INELIGIBLE" and (.error.facts.reasons | index("work_item_not_opted_in") != null) and (.error.facts.reasons | index("quest_header_modified") != null)' >/dev/null || fail "spoof error: $out_sp"
[ "$(git -C "$r14" rev-parse master)" = "$before_m" ] || fail "spoof moved master"; ok

# 17f. Protected paths (backpack.json, Makefile), context.json#chapters.rules, and failing gate fail closed
t3_id=$(BP3_DECIDER=human run_bp3 "$r14" ticket add --to al-fx --from al-fx --kind bug --auto-land --title "Policy edit test" | jq -r '.ticket.id')
git -C "$r14" checkout -qb fix/protected
printf 'all:\n\ttrue\n' > "$r14/Makefile"
git -C "$r14" add Makefile && git -C "$r14" commit -qm "chore: edit Makefile"
mk_sha=$(git -C "$r14" rev-parse HEAD)
git -C "$r14" checkout -q master
if out_mk=$(run_bp3 "$r14" release --commit "$mk_sha" --ticket "$t3_id" --auto --no-gh --no-deploy 2>&1); then fail "Makefile edit auto-landed"; fi
echo "$out_mk" | jq -e '.error.code == "E_AUTO_LAND_INELIGIBLE" and (.error.facts.reasons | index("protected_path:Makefile") != null)' >/dev/null || fail "Makefile error: $out_mk"; ok

git -C "$r14" checkout -qb fix/bp-edit
printf '{"version":1,"repo":"al-fx","lifecycle":"alpha","execution":{"gate":"true"}}\n' > "$r14/backpack.json"
git -C "$r14" add backpack.json && git -C "$r14" commit -qm "chore: weaken gate in backpack"
bp_sha=$(git -C "$r14" rev-parse HEAD)
git -C "$r14" checkout -q master
if out_bp=$(run_bp3 "$r14" release --commit "$bp_sha" --ticket "$t3_id" --auto --no-gh --no-deploy 2>&1); then fail "backpack edit auto-landed"; fi
echo "$out_bp" | jq -e '.error.code == "E_AUTO_LAND_INELIGIBLE" and (.error.facts.reasons | index("protected_path:backpack.json") != null)' >/dev/null || fail "backpack error: $out_bp"; ok

# Renaming protected files (git mv backpack.json -> .bak) must NOT bypass protected-path guard (--no-renames)
git -C "$r14" checkout -qb fix/rename-bp
git -C "$r14" mv backpack.json backpack.json.bak
git -C "$r14" commit -qm "chore: rename backpack.json"
mv_sha=$(git -C "$r14" rev-parse HEAD)
git -C "$r14" checkout -q master
before_m=$(git -C "$r14" rev-parse master)
if out_mv=$(run_bp3 "$r14" release --commit "$mv_sha" --ticket "$t3_id" --auto --no-gh --no-deploy 2>&1); then fail "renamed backpack auto-landed"; fi
echo "$out_mv" | jq -e '.error.code == "E_AUTO_LAND_INELIGIBLE" and (.error.facts.reasons | index("protected_path:backpack.json") != null)' >/dev/null || fail "rename guard error: $out_mv"
[ "$(git -C "$r14" rev-parse master)" = "$before_m" ] || fail "rename guard moved master"
run_bp3 "$r14" ticket read "$t3_id" | jq -e '.ticket.status == "open"' >/dev/null || fail "rename guard closed ticket"; ok

# Declared bump: major on alpha quest (soft-clamped to minor) must still fail closed with major_bump_forbidden
mkdir -p "$r14/docs/quests/q-al-major"
cat > "$r14/docs/quests/q-al-major/quest.json" <<'EOF'
{
  "version": 1, "quest": "q-al-major", "status": "proposed", "date": "2026-12-29",
  "title": "Major alpha quest", "tldr": "Declared major must never auto-land.",
  "bump": "major", "auto_land": true,
  "chapters": {"nodes": [{"id": "n1", "title": "work", "tldr": "Breaking change.", "kind": "direct", "intent": "break", "output": "maj.txt",
    "acceptance": {"objective": "done", "prove_by": ["true"], "done_when": "green"}}]}
}
EOF
git -C "$r14" add docs/quests/q-al-major/ && git -C "$r14" commit -qm "docs: frame q-al-major"
run_bp3 "$r14" q c q-al-major --file docs/quests/q-al-major/quest.json >/dev/null
git -C "$r14" checkout -qb quest/q-al-major
printf 'maj\n' > "$r14/maj.txt"
git -C "$r14" add maj.txt && git -C "$r14" commit -qm "feat!: breaking"
maj_sha=$(git -C "$r14" rev-parse HEAD)
run_bp3 "$r14" q q-al-major n n1 e handoff --commit "$maj_sha" --reason "done" >/dev/null
git -C "$r14" checkout -q master
if out_mj=$(run_bp3 "$r14" release q-al-major --auto --no-gh --no-deploy 2>&1); then fail "major quest auto-landed"; fi
echo "$out_mj" | jq -e '.error.code == "E_AUTO_LAND_INELIGIBLE" and (.error.facts.reasons | index("major_bump_forbidden") != null)' >/dev/null || fail "major quest error: $out_mj"; ok

git -C "$r14" checkout -qb fix/ctx-rules
sed 's/"languages":\["bash"\]/"languages":["bash","python"]/' "$r14/context.json" > "$r14/context.json.tmp"
mv "$r14/context.json.tmp" "$r14/context.json"
git -C "$r14" add context.json && git -C "$r14" commit -qm "chore: edit context rules"
ctx_sha=$(git -C "$r14" rev-parse HEAD)
git -C "$r14" checkout -q master
if out_ctx=$(run_bp3 "$r14" release --commit "$ctx_sha" --ticket "$t3_id" --auto --no-gh --no-deploy 2>&1); then fail "context rules edit auto-landed"; fi
echo "$out_ctx" | jq -e '.error.code == "E_AUTO_LAND_INELIGIBLE" and (.error.facts.reasons | index("protected_context_chapters") != null)' >/dev/null || fail "context rules error: $out_ctx"; ok

# Failing trusted execution.gate (deleting work-ok.txt) -> E_VERIFY_FAILED with 0 mutations
git -C "$r14" checkout -qb fix/bad-gate
git -C "$r14" rm -q work-ok.txt && git -C "$r14" commit -qm "fix: break gate"
bad_sha=$(git -C "$r14" rev-parse HEAD)
git -C "$r14" checkout -q master
before_m=$(git -C "$r14" rev-parse master)
if out_bg=$(run_bp3 "$r14" release --commit "$bad_sha" --ticket "$t3_id" --auto --no-gh --no-deploy 2>&1); then fail "failing gate auto-landed"; fi
echo "$out_bg" | jq -e '.error.code == "E_VERIFY_FAILED"' >/dev/null || fail "failing gate error: $out_bg"
[ "$(git -C "$r14" rev-parse master)" = "$before_m" ] || fail "failing gate moved master"
run_bp3 "$r14" ticket read "$t3_id" | jq -e '.ticket.status == "open"' >/dev/null || fail "failing gate closed ticket"; ok

# 17g. Beta human-gated on_release deploy target & Prod lifecycle fail closed
printf '{"version":1,"repo":"al-fx","lifecycle":"beta","execution":{"gate":"test -f work-ok.txt"},"deployment":{"targets":[{"name":"svc","kind":"local_service","trigger":"on_release","deploy_cmd":["true"],"requires_human_in_beta_prod":true}]}}\n' > "$r14/backpack.json"
git -C "$r14" add backpack.json && git -C "$r14" commit -qm "chore: beta human-gated deploy"
git -C "$r14" checkout -qb fix/beta-ok
printf 'beta ok\n' > "$r14/beta-ok.txt"
git -C "$r14" add beta-ok.txt && git -C "$r14" commit -qm "fix: beta patch"
beta_sha=$(git -C "$r14" rev-parse HEAD)
git -C "$r14" checkout -q master
if out_bd=$(run_bp3 "$r14" release --commit "$beta_sha" --ticket "$t3_id" --auto --no-gh 2>&1); then fail "beta human deploy auto-landed"; fi
echo "$out_bd" | jq -e '.error.code == "E_AUTO_LAND_INELIGIBLE" and (.error.facts.reasons | index("beta_deploy_requires_human") != null)' >/dev/null || fail "beta deploy error: $out_bd"; ok

printf '{"version":1,"repo":"al-fx","lifecycle":"prod","execution":{"gate":"test -f work-ok.txt"}}\n' > "$r14/backpack.json"
git -C "$r14" add backpack.json && git -C "$r14" commit -qm "chore: switch to prod"
git -C "$r14" checkout -qb fix/prod-no
printf 'prod no\n' > "$r14/prod-no.txt"
git -C "$r14" add prod-no.txt && git -C "$r14" commit -qm "fix: prod patch"
prod_sha=$(git -C "$r14" rev-parse HEAD)
git -C "$r14" checkout -q master
if out_pr=$(run_bp3 "$r14" release --commit "$prod_sha" --ticket "$t3_id" --auto --no-gh --no-deploy 2>&1); then fail "prod commit auto-landed"; fi
echo "$out_pr" | jq -e '.error.code == "E_AUTO_LAND_INELIGIBLE" and (.error.facts.reasons | index("lifecycle_prod_forbidden") != null)' >/dev/null || fail "prod error: $out_pr"; ok

echo "release-door tests: ok ($checks checks)"
