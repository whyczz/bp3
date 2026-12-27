#!/usr/bin/env bash
# shellcheck disable=SC2016 # Literal jq variables, not shell expansions.
# Runnable no-Make host demo. All repositories, probes and state live in scratch.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
bin=$root/_build/default/src/quest/main.exe
export BP3_Q_BIN=$bin
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
work=$(cd "$work" && pwd -P)
export HOME=$work/home BP3_DB=$work/state/test.sqlite
mkdir "$HOME" "$work/outside"
unset BP3_ROOT GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
host="$work/foreign host "
book=docs/quests/queue
pin=$book/blueprints/blueprint.v1.json
mkdir -p "$host/$book/blueprints" "$host/sub"
cd "$host"
git init -q
git config user.name fixture
git config user.email fixture@example.invalid
printf '%s\n' '{"version":1,"repo":"foreign","lifecycle":"alpha","execution":{"gate":"touch gate-ran"},"uses_tools":["sample"]}' > backpack.json
jq '{version,repo:"foreign",summary:"Queue fixture",chapters:{terms:.chapters.terms,rules:.chapters.rules,grading:.chapters.grading}} |
  .chapters.grading.gate.command="touch grading-ran"' "$root/context.json" > context.json
jq -n '
  def check($id;$metric): {id:$id,direction:"at_most",limit:10,max_spread:1,repeats:2,
    workload:{operation:"read",phase:"mixed",fixture:("a"*64),environment:("b"*64),
      load:{volume:10,concurrency:2,mix:[{operation:"read",weight:80},{operation:"write",weight:20}]}},
    metric:{name:$metric,comparison:"absolute"},contributors:[{quest:"queue",node:"node-query-1"}]};
  {version:1,components:[{id:"queue",facets:["cli","unlisted"],
    checks:[check("scan";"logical_scans"),check("latency";"latency")]}]}' > "$pin"
digest=$(shasum -a 256 "$pin" | cut -d' ' -f1)
jq -n --arg sha "$digest" '
  def checks($key): {checks:[{component:"queue",check:$key}]};
  {version:1,quest:"queue",home_repo:"foreign",title:"Queue",tldr:"Demo",bump:"none",chapters:{
    design:{correctness_radius:"low",perf_radius:"high",blueprint:(checks("scan") +
      {pin:{path:"blueprints/blueprint.v1.json",sha256:$sha}})},
    nodes:[{id:"node-query-1",title:"Query",intent:"Read",output:"Row",
      chapters:{design:{blueprint:checks("latency")}},
      acceptance:{objective:"Bound",prove_by:["probe"],done_when:"ok"}}]}}' > "$book/quest.json"
mkdir -p docs/quests/legacy
jq 'del(.chapters.design,.chapters.nodes[].chapters) | .quest="legacy"' "$book/quest.json" > docs/quests/legacy/quest.json
[[ ! -e Makefile ]]
git add . && git commit -qm queue
sha=$(git rev-parse HEAD)
ref=$(git rev-parse "HEAD:$pin")
cli=$bin
where=$host/sub
scope=(--quest queue --node node-query-1)

# Capture a single verdict even on refusals. No database interpretation.
call() {
  local expected=$1 rc=0
  shift
  (cd "$where" && "$cli" code "$@") > "$work/out" || rc=$?
  if [[ $rc != "$expected" ]] || ! jq -se 'length==1 and (.[0].ok|type=="boolean")' "$work/out" >/dev/null; then
    printf 'unexpected exit/output (%s) from %s code %s\n' "$rc" "$cli" "$*" >&2
    head -c 500 "$work/out" >&2
    exit 1
  fi
}
expect() { jq -e "$@" "$work/out" >/dev/null || { jq '{error,required,gaps}' "$work/out" >&2; exit 1; }; }
refuse() {
  local error=$2
  call "$1" "${@:3}"
  expect --arg e "$error" '.ok==false and .error.code==$e and (has("entries") or has("entry")|not)'
}
lookup() {
  call 0 "$@"
  expect --arg sha "$sha" '.ok and .repo=="foreign" and .commit==$sha and .authority=="advisory"'
}
snapshot() {
  git --no-optional-locks --no-lazy-fetch status --porcelain=v1 --untracked-files=all
  git show-ref --head
  find . -name .git -prune -o -type f -exec shasum -a 256 {} + | sort
  if [[ -d $work/state ]]; then
    find "$work/state" -print | sort
    find "$work/state" -type f -exec shasum -a 256 {} + | sort
  else echo absent; fi
}
unchanged() {
  snapshot > "$work/after"
  diff -u "$work/before" "$work/after"
  [[ ! -e gate-ran && ! -e grading-ran && ! -e sub/gate-ran && ! -e sub/grading-ran ]]
}

snapshot > "$work/before"
for cli in "$bin" "$root/bin/bp3"; do
  where=$work/outside
  for flag in -h --help; do
    (cd "$where" && "$cli" code "$flag") > "$work/help"
    grep -Fq 'bp3 code list' "$work/help"
    grep -Fq 'bp3 code show ID' "$work/help"
    (cd "$where" && "$cli" code read "$flag") | grep -F 'bp3 code read Q N [--commit SHA]' >/dev/null
    for verb in list show; do
      (cd "$where" && "$cli" code "$verb" "$flag") > "$work/help"
      grep -Fq "bp3 code $verb" "$work/help"
      grep -Fq -- '--quest Q [--node N]' "$work/help"
      if [[ $verb == list ]]; then grep -Fq 'coding|testing|profiling|reference' "$work/help"; fi
    done
  done
  refuse 2 E_NOT_FOUND list
  refuse 2 E_NOT_FOUND show cli-exits
  refuse 2 E_USAGE list --node alone
  where=$host/sub
  unset BP3_ROOT
  lookup list
  expect '[.entries[].id]==["cli-exits","cli-layout","cli-limit","cli-scan","ocaml-alloc","ocaml-decode","ocaml-layout","ocaml-names"] and
    all(.entries[]; .version==1 and .source!=null and (has("example")|not)) and .scope=="unrestricted"'
  lookup show cli-exits
  export BP3_ROOT=$root
  lookup show cli-exits
  expect '.entry.id=="cli-exits" and .entry.host_tools.uses_tools==["sample"]'
  lookup list "${scope[@]}" --kind testing
  expect --arg pin "$pin" --arg sha "$sha" --arg digest "$digest" '
    [.entries[].id]==["cli-exits"] and [.gaps[].facet]==["unlisted"] and
    .required["execution.gate"]=="touch gate-ran" and .required["grading.gate"]=="touch grading-ran" and
    .required.acceptance[0].prove_by==["probe"] and [.required.checks[].check]==["latency","scan"] and
    all(.required.checks[]; .definition=={path:$pin,sha256:$digest,commit:$sha} and .referrers==["node-query-1"])'
  cp "$work/out" "$work/scoped"
  lookup show ocaml-layout "${scope[@]}"
  expect --slurpfile listed "$work/scoped" '.entry.relevance=="outside_scope" and .required==$listed[0].required and
    ([.entry.example,.entry.counterexample,.entry.rationale,.entry.reference,.entry.probe]|all(length>0))'
  lookup list --quest legacy
  expect '.entries==[] and .gaps[0].nodes==["node-query-1"] and .required.acceptance[0].objective=="Bound"'
  refuse 2 E_USAGE list --quest ../other
  refuse 2 E_USAGE show cli-exits --kind testing
  refuse 2 E_USAGE read
  refuse 2 E_USAGE list --commit HEAD
  refuse 2 E_NOT_FOUND list --quest absent
  refuse 2 E_NOT_FOUND list --quest queue --node missing
  refuse 2 E_NOT_FOUND show unknown
  unchanged
done
printf 'bp3 code list: 8 IDs; --quest queue --node node-query-1 --kind testing: cli-exits + scan,latency\nbp3 code show ocaml-layout: outside_scope; required unchanged\n'
cli=$bin
GIT_DIR="$root/.git" GIT_WORK_TREE="$root" GIT_TRACE="$host/trace" lookup list
[[ ! -e trace ]]
lookup list
cp "$work/out" "$work/list"
: > "$work/details"
while read -r id; do
  lookup show "$id"
  expect --arg id "$id" '.entry.id==$id'
  jq -c .entry "$work/out" >> "$work/details"
done < <(jq -r '.entries[].id' "$work/list")
summary_bytes=$(jq -c .entries "$work/list" | wc -c)
detail_bytes=$(jq -cs . "$work/details" | wc -c)
(( summary_bytes < detail_bytes ))
printf 'summaries: %d bytes; details: %d bytes\n' "$summary_bytes" "$detail_bytes"
unchanged

# An existing state directory, including opaque sidecars, must also stay untouched.
mkdir "$work/state"
for suffix in '' -wal -shm; do printf 'untouched%s' "$suffix" > "$BP3_DB$suffix"; done
printf '\n' >> "$pin"
git commit -qm newline -- "$pin"
snapshot > "$work/before"
refuse 1 E_INVALID_SPEC list "${scope[@]}"
refuse 1 E_INVALID_SPEC show unknown "${scope[@]}"
lookup_commit=$(git rev-parse HEAD)
call 0 list
expect --arg c "$lookup_commit" '.ok and .commit==$c'
unchanged
printf 'snapshot newline: E_INVALID_SPEC/1; detach at original SHA to recover\n'
git checkout -q --detach "$sha"
git replace "$ref" "$(git rev-parse "$lookup_commit:$pin")"
printf '{}\n' > backpack.json
printf '{}\n' > context.json
printf '{}\n' > "$book/quest.json"
snapshot > "$work/before"
for cli in "$bin" "$root/bin/bp3"; do
  unset BP3_ROOT
  lookup list "${scope[@]}" --kind testing
  cmp "$work/out" "$work/scoped"
  export BP3_ROOT=$root
  lookup show ocaml-layout "${scope[@]}"
  refuse 2 E_NOT_FOUND show unknown
  unchanged
done

# Missing local object in a promisor clone: no lazy fetch, no partial answer.
git replace -d "$ref" >/dev/null
git restore backpack.json context.json "$book/quest.json"
git clone -q --bare . "$work/upstream"
printf '#!/bin/sh\ntouch "%s/fetched"\nexit 1\n' "$work" > "$work/upload"
chmod +x "$work/upload"
git remote add origin "$work/upstream"
git config remote.origin.promisor true
git config remote.origin.partialclonefilter blob:none
git config remote.origin.uploadpack "$work/upload"
rm ".git/objects/${ref:0:2}/${ref:2}"
objects() { find .git/objects -type f -exec shasum -a 256 {} + | sort; }
objects > "$work/objects"
snapshot > "$work/before"
for cli in "$bin" "$root/bin/bp3"; do
  refuse 1 E_INVALID_SPEC list "${scope[@]}"
  refuse 1 E_INVALID_SPEC show cli-exits "${scope[@]}"
  unchanged
done
objects > "$work/current"
cmp "$work/objects" "$work/current"
[[ ! -e $work/fetched ]]
# Positive control: the local transport really is wired to the marker.
git ls-remote origin >/dev/null 2>&1 || true
[[ -e $work/fetched ]]
printf 'code-lookup: ok (binary + wrapper, no Makefile, no gate, no fetch, no mutation)\n'


# A second host has real handoffs but no catalog, Makefile or installed skills.
unset BP3_ROOT
where=$work/reader
export BP3_DB=$work/reader.sqlite
cli=$bin
mkdir "$where"
cd "$where"
git init -q -b master
git config user.name fixture
git config user.email fixture@example.invalid
cp -R "$root/plans" .
echo '{"version":1,"repo":"reader","lifecycle":"alpha","execution":{"gate":"test -f guard"}}' > backpack.json
printf 'keep\nremove guard\n' > guard
echo 'guard diff=sentinel' > .gitattributes
git add .
git commit -qm original
first=$(git rev-parse HEAD)
refuse 2 E_NOT_FOUND read demo node-test
[[ ! -e $BP3_DB ]]
q() { BP3_ROOT="$where" "$bin" q "$@"; }
q c demo >/dev/null
q demo c node-test >/dev/null
refuse 2 E_NOT_FOUND read demo node-test
edge() { q demo n node-test e "$@" >/dev/null; }
edge handoff --commit "$first" --reason original
edge block --reason retry
BP3_DECIDER=human edge resume --reason fixture
git switch -qc side
echo side > side
git add side
git commit -qm side
side=$(git rev-parse HEAD)
git switch -q master
echo keep > guard
git update-index --add --cacheinfo "160000,$first,link"
mkdir link
git add guard
git commit -qm delete
retry=$(git rev-parse HEAD)
edge handoff --commit "$retry" --reason removal
edge block --reason merge
BP3_DECIDER=human edge resume --reason fixture
git merge --no-ff --no-commit side
git update-index --cacheinfo "160000,$side,link"
git commit -qm merge
merge=$(git rev-parse HEAD)
edge handoff --commit "$merge" --reason combined
git commit --allow-empty -qm unrelated
git tag -am tag annotated "$first"
git config diff.ignoreSubmodules all
git config diff.submodule log
git config diff.external "touch $work/helper"
git config diff.sentinel.textconv "touch $work/helper"
desk=$work/linked
git worktree add -q --detach "$desk" HEAD
echo dirty >> "$desk/guard"
state() {
  q demo n node-test r | jq -Sc '{state,cycle,commit,revisions,grades,legal_edges}'
  git --no-optional-locks -C "$desk" status --porcelain
  git show-ref --head
  shasum "$desk/guard" "$desk/backpack.json"
}
state > "$work/prior"
where=$desk
compare_patch() {
  git diff-tree -r --no-commit-id -M --no-ext-diff --no-textconv --no-color \
    --ignore-submodules=none --submodule=short --binary -p "$@" -- > "$work/patch"
  jq -j .full_diff "$work/out" | cmp - "$work/patch"
}
for cli in "$bin" "$root/bin/bp3"; do
  GIT_DIR="$host/.git" GIT_WORK_TREE="$host" BP3_ROOT="$root" call 0 read demo exp-test
  expect --arg m "$merge" --arg p "$retry" --arg a "$first" --arg b "$side" '
    .commit==$m and .first_parent==$p and .cycle==3 and .reported_intent=="combined" and
    (.full_diff|contains("link") and contains($a) and contains($b))'
  compare_patch "$retry" "$merge"
  call 0 read demo node-test --commit "$first"
  expect --arg c "$first" '.commit==$c and .cycle==1 and .first_parent=="root" and .reported_intent=="original"'
  compare_patch --root "$first"
  call 0 read demo node-test --commit "$(echo "$retry" | tr a-f A-F)"
  expect --arg c "$retry" '.commit==$c and .cycle==2 and .reported_intent=="removal" and
    any(.key_hunks[]; .path=="guard" and (.excerpt|contains("-remove guard")))'
  compare_patch "$first" "$retry"
done
cli=$bin
refuse 2 E_USAGE read ../demo node-test
refuse 2 E_USAGE read demo bad/node
refuse 2 E_USAGE read demo node-test --kind testing
refuse 2 E_USAGE read demo node-test --commit "$first" --commit "$retry"
for id in HEAD HEAD~1 "${first:0:7}" "$first$first"; do
  refuse 2 E_USAGE read demo node-test --commit "$id"
done
for id in annotated HEAD:guard 'HEAD^{tree}'; do
  refuse 2 E_NOT_FOUND read demo node-test --commit "$(git rev-parse "$id")"
done
refuse 2 E_NOT_FOUND read demo node-test --commit 0000000000000000000000000000000000000000
refuse 1 E_COMMIT_MISMATCH read demo node-test --commit "$side"
refuse 2 E_NOT_FOUND read absent node-test
refuse 2 E_NOT_FOUND read demo absent
mkdir "$work/probe"
export REAL_GIT
REAL_GIT=$(command -v git)
cat > "$work/probe/git" <<'PROBE'
#!/bin/sh
case " $* " in
  *' diff-tree '*)
    case "$PROBE" in
      timeout) exec sleep 10 ;;
      overflow) exec dd if=/dev/zero bs=1048576 count=17 ;;
      failure) echo partial; exit 1 ;;
    esac ;;
esac
exec "$REAL_GIT" "$@"
PROBE
chmod +x "$work/probe/git"
for mode in timeout overflow failure; do
  PATH="$work/probe:$PATH" PROBE=$mode refuse 1 E_INVALID_SPEC read demo node-test
  expect 'has("full_diff")|not'
done
echo "$merge" > .git/shallow
obj=".git/objects/${retry:0:2}/${retry:2}"
mv "$obj" "$work/parent"
refuse 2 E_NOT_FOUND read demo node-test
mv "$work/parent" "$obj"
rm .git/shallow
where=$work/reader
state > "$work/post"
cmp "$work/prior" "$work/post"
[[ ! -e $work/helper && ! -e Makefile ]]
printf 'code read: root, deletion, first-parent merge and refusals; unchanged state\n'
