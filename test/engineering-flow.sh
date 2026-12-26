#!/usr/bin/env bash
# Real CLI, refs, evidence and comparison. Child answers and owner turns are
# deterministic fixtures, not live review or authority outside this scratch host.
set -euo pipefail
if [[ ${1:-} != isolated || -n ${HOME:-} || -n ${GIT_DIR:-} || -n ${GIT_WORK_TREE:-} ]]; then
  exec env -i PATH="$PATH" TMPDIR="${TMPDIR:-/tmp}" bash "$0" isolated
fi
root=$(cd "$(dirname "$0")/.." && pwd -P)
bin="$root/_build/default/src/quest/main.exe"
# shellcheck source=/dev/null
source "$root/test/grade-evidence.sh"
work=$(mktemp -d)
work=$(cd "$work" && pwd -P)
cleanup() {
  local child
  for child in $(jobs -pr); do kill "$child" 2>/dev/null || :; done
  rm -rf "$work"
}
trap cleanup EXIT
export BP3_DB="$work/state.sqlite" BP3_DESKS_DIR="$work/desks" HOME="$work/home"
export BP3_COMPLETIONS_DIR="$work/completions" BP3_GLOBAL_HOME="$work/global" PREFIX="$work/install"
export BP3_HARNESS=pi BP3_MODEL=fixture PI_SESSION_ID=flow-coordinator
mkdir -p "$HOME" "$PREFIX" "$BP3_COMPLETIONS_DIR" "$BP3_GLOBAL_HOME" "$work/repo/plans"
cd "$work/repo"
cp "$root/plans/default.yaml" plans/
git init -q -b master
git config user.email flow@example.org
git config user.name Fixture
fail() { printf 'engineering-flow: %s\n' "$*" >&2; exit 1; }
cli() {
  local response rc=0
  response=$(BP3_ROOT="$PWD" "$bin" "$@") || rc=$?
  if (( rc != 0 )); then printf '%s\n' "$response" >&2; fi
  printf '%s\n' "$response"
  return "$rc"
}
q() { cli q "$@"; }
release() { cli release --map flow --no-gh --no-deploy "$@"; }
refuse() {
  local expected=$1 rc=0
  shift
  "$@" >"$work/error" 2>"$work/err" || rc=$?
  if [[ $rc != 1 ]] || ! jq -e --arg code "$expected" '.error.code==$code' "$work/error" >/dev/null; then
    fail "expected $expected from $*, got $rc: $(<"$work/error")"
  fi
}
digest() { shasum -a 256 <"$1" | awk '{print $1}'; }
events() { cli map r flow | jq -ec '.map_events'; }
grade() {
  PI_SESSION_ID=fixture-writer q last n "$1" e handoff --commit HEAD --reason built >/dev/null
  fixture_grade q last n "$1" e grade --verdict ship --reason fixture |
    jq -e '.state=="landed" and .released' >/dev/null
  q last n "$1" r | jq -e '.evidence[0].status=="verified"' >/dev/null
}

# A producer and a consumer. Only the assembled version must agree. The
# inherited budget counts records scanned in one read of the version file.
mkdir -p docs/maps/flow docs/quests/core/blueprints docs/quests/last
fixture_policy flow
printf '%s\n' 'v0' >protocol
cat >fixture-gate <<'GATE'
#!/bin/sh
set -eu
if test -n "${CONTROL:-}"; then
  echo started >"$CONTROL/running"
  read -r command <"$CONTROL/finish"
  test "$command" = finish
fi
if test -f reader && ! cut -d: -f1 reader | cmp -s protocol -; then
  echo 'protocol mismatch'; exit 1
fi
echo 'checks: ok 1/1'
GATE
cat >docs/maps/flow/map.json <<'BOOK'
{"version":1,"id":"flow","title":"Join","context":"fixture","status":"proposed","tldr":"Version match",
 "tracks":[{"id":"producer","title":"First"},{"id":"integration","title":"Last"}],
 "quests":[{"slug":"core","track":"producer","summary":"version","owns":["protocol"]},
           {"slug":"last","track":"integration","summary":"reader","depends_on":["core"],"owns":["reader"]}]}
BOOK
blueprint=docs/quests/core/blueprints/blueprint.v1.json
cat >"$blueprint" <<BOOK
{"version":1,"components":[{"id":"wire","facets":[],"checks":[{
 "id":"scan","metric":{"name":"logical_scans","comparison":"absolute"},
 "direction":"at_most","limit":1,"repeats":3,"max_spread":0,
 "workload":{"operation":"read","fixture":"$(digest protocol)","environment":"$(digest fixture-gate)",
 "phase":"warm","load":{"volume":1,"concurrency":1,"mix":[{"operation":"read","weight":100}]}},
 "contributors":[{"quest":"core","node":"publish"}]}]}]}
BOOK
cat >docs/quests/core/quest.json <<BOOK
{"version":1,"quest":"core","status":"proposed","date":"2026-12-18","title":"Version","tldr":"publish","bump":"minor",
 "chapters":{"design":{"correctness_radius":"low","perf_radius":"high","blueprint":{
 "pin":{"path":"blueprints/blueprint.v1.json","sha256":"$(digest "$blueprint")"},
 "components":["wire"],"checks":[{"component":"wire","check":"scan"}]}},
 "nodes":[{"id":"publish","title":"Version","kind":"direct","intent":"publish","output":"protocol",
 "acceptance":{"objective":"publish","prove_by":["./fixture-gate"],"done_when":"version present"}}]}}
BOOK
cat >docs/quests/last/quest.json <<'BOOK'
{"version":1,"quest":"last","status":"proposed","date":"2026-12-18","title":"Consume","tldr":"read","bump":"patch",
 "chapters":{"nodes":[{"id":"consume","title":"Reader","kind":"code","intent":"match","output":"reader",
 "notes":["correction:align","correction:validate","correction:tighten"],
 "acceptance":{"objective":"read","prove_by":["./fixture-gate"],"done_when":"versions match"}}]}}
BOOK
git add .
git commit -qm approved
T=$(git rev-parse HEAD)
git switch -qc map/flow

# Emulate only the pre-policy reader: it treated integration as an ordinary
# track. Same-length name, same topology, actual commits and actual CLI
# writers. No fixture ever supplies an event, pass result or database row.
legacy_start() (
  export REAL_GIT MAP_OBJECT
  REAL_GIT=$(command -v git)
  MAP_OBJECT=$(git rev-parse HEAD:docs/maps/flow/map.json)
  mkdir "$work/legacy"
  cat >"$work/legacy/git" <<'SH'
#!/bin/sh
case "$*" in
  *"cat-file blob $MAP_OBJECT"|*"show "*":docs/maps/flow/map.json") "$REAL_GIT" "$@" | awk '{gsub(/integration/,"aggregation");print}';;
  *"status --porcelain"*) "$REAL_GIT" "$@" | awk '!/docs\/maps\/flow\/map\.json$/';;
  *) exec "$REAL_GIT" "$@";;
esac
SH
  chmod +x "$work/legacy/git"
  # Only the coordinator checkout mirrors this legacy view. Keep actual
  # node commits and their trees independent of the fixture adapter.
  legacy() (
    awk '{gsub(/integration/,"aggregation");print}' docs/maps/flow/map.json >"$work/plain"
    cp "$work/plain" docs/maps/flow/map.json
    trap 'git restore docs/maps/flow/map.json' EXIT
    PATH="$work/legacy:$PATH" cli "$@"
  )
  legacy map start flow >/dev/null
  legacy q c --file docs/quests/core/quest.json --base map/flow >/dev/null
  git switch -qc quest/core
  echo v1 >protocol
  git commit -qam publish
  ./fixture-gate >/dev/null
  q core n publish e handoff --commit HEAD --reason publish >/dev/null
  git switch -q map/flow
  git merge -q --no-ff -m first quest/core
  legacy map merged flow --quest core --commit HEAD --reason first >/dev/null
  ./fixture-gate >/dev/null
  legacy map wave-pass flow --wave 1 --commit HEAD --reason prior |
    jq -e '.next_wave==2' >/dev/null
  legacy q c last --file docs/quests/last/quest.json --prepare-desk --base map/flow >"$work/start"
)
legacy_start
H=$(git rev-parse HEAD)
desk=$(jq -er .desk "$work/start")
[[ $(git -C "$desk" rev-parse HEAD) == "$H" ]]
one_start() {
  events | jq -e --arg h "$H" '
    ([.[]|select(.edge=="start")]|length)==1 and
    ([.[]|select(.edge=="quest_started" and .quest=="last")]|map([.commit_sha,.wave]))==[[$h,2]]' >/dev/null
}
one_start
(cd "$desk"; echo v1:original >reader; git add reader; git commit -qm consume; grade consume)
original=$(git -C "$desk" rev-parse HEAD)
[[ $(git rev-parse map/flow) == "$H" ]]
events | jq -e 'all(.[];.decider!="bp3.policy")' >/dev/null
cli map start flow >/dev/null
events | jq -e '[.[]|select(.decider=="bp3.policy")]|length==1' >/dev/null

# Consume the published action column, not keywords inferred from chat.
# Both skills must supply exactly one transition for every scripted turn.
held=no
authorized=no
turn() {
  local input=$1 expected=$2 skill action
  if [[ $held == yes && $input != 'explicit resume' ]]; then input='outstanding hold'; fi
  for skill in induct-map induct-human-in-loop; do
    action=$(awk -F ' *[|] *' -v key="$input" '$2==key {print $3}' "$root/skills/$skill/SKILL.md")
    [[ $action == "$expected" ]] || fail "$skill: $input gave '$action', expected $expected"
  done
  case "$action" in
    'hold after check') held=pending;;
    hold) [[ $held == yes ]];;
    revalidate)
      [[ $held == yes && $(git rev-parse HEAD) == "$S" && $(git rev-parse master) == "$T" ]]
      [[ -z $(git status --porcelain) ]]
      events | cmp "$work/held" -
      held=no;;
    authorize) [[ $held == no ]]; authorized=yes;;
    correct|continue) [[ $held == no ]];;
    *) fail "unknown action $action";;
  esac
}

# One actual pass through the declared gate per opening. Synchronize the
# pause with a running process; no sleeps, polling, or signal interruption.
run_gate() {
  local pid
  rc=0
  if [[ $1 == pause ]]; then
    events >"$work/held"
    mkfifo "$work/running" "$work/finish"
    CONTROL="$work" ./fixture-gate >"$work/output" 2>&1 &
    pid=$!
    read -r marker <"$work/running"
    [[ $marker == started ]]
    turn 'explicit hold during gate' 'hold after check'
    echo finish >"$work/finish"
    wait "$pid" || rc=$?
  else
    ./fixture-gate >"$work/output" 2>&1 || rc=$?
  fi
  if [[ $held == pending ]]; then
    [[ $rc == 0 ]]
    grep -qx 'checks: ok 1/1' "$work/output" || fail 'interrupted gate'
    held=yes
    turn 'no reader' hold
    turn 'unanswered question' hold
    turn 'explicit release approval' hold
    [[ $authorized == no && ! -e "$dir/desk" ]]
    turn 'explicit resume' revalidate
    [[ $authorized == no ]]
    refuse E_HUMAN_REQUIRED release
  fi
}

seal() (
  local out=$1
  shift
  cd "$dir"
  shasum -a 256 "$@" | jq -Rn --arg binding "$(jq -er .binding "$work/open")" \
    '{binding:$binding,files:([inputs|split("  ")|{key:.[1],value:.[0]}]|from_entries)}' >"$out"
)
measure() {
  local rev
  jq -e '.candidate.checks|length==1 and .[0].quest=="core" and .[0].check=="scan"' "$work/open" >/dev/null
  for _ in 1 2 3; do
    for rev in "$T" "$S"; do
      git show "$rev:protocol" | awk 'END{print NR}'
    done
  done >"$work/scans"
  jq --slurpfile values "$work/scans" --slurpfile bp "$blueprint" '
    def sample($v): $bp[0].components[0].checks[0].workload |
      {fixture,environment,operation,phase,concurrency:.load.concurrency,
       offered:[{operation,count:1}],value:$v};
    {binding,revision:.candidate.source,baseline:.candidate.reference,
     series:[.candidate.checks[] + {unit:"count",pairs:[range(3) as $i |
       {index:($i+1),baseline:sample($values[$i*2]),candidate:sample($values[$i*2+1])}]}]}' \
    "$work/open" >"$dir/checks.json"
}
index="$work/phase"
submit() {
  [[ $held == no ]] || fail 'advanced while held'
  cli map wave-pass flow --wave "$wave" --commit "$S" --reason fixture --evidence "$index"
}
gate() {
  local before checks=null
  S=$(git rev-parse HEAD)
  echo '{"phase":"open"}' >"$index"
  submit >"$work/open"
  jq -e --arg s "$S" --arg t "$T" '.event=="wave_start" and (.candidate |
    .source==$s and .target==$t and .reference==$t and .gate=="./fixture-gate")' "$work/open" >/dev/null
  dir=$(jq -er .directory "$work/open")
  mkdir -p "$dir"
  before=$(git rev-parse HEAD)
  [[ $before == "$S" && -z $(git status --porcelain) ]]
  run_gate "$1"
  [[ -z $(git status --porcelain) && $held == no && $(git rev-parse HEAD) == "$S" ]]
  jq --arg before "$before" --arg after "$(git rev-parse HEAD)" --rawfile output "$work/output" --argjson rc "$rc" \
    '{attempt,binding,command:.candidate.gate,exit:$rc,output:$output,head_before:$before,
      head_after:$after,clean_before:true,clean_after:true}' "$work/open" >"$dir/gate.json"
  if [[ $wave == 1 ]]; then
    seal retained.json gate.json
  else
    measure
    checks='"checks.json"'
    seal retained.json gate.json checks.json
  fi
  jq --argjson checks "$checks" '{phase:"gate",attempt,gate:"gate.json",checks:$checks}' "$work/open" >"$index"
}
wave=1
gate prior
submit | jq -e --arg h "$H" '.event=="wave_pass" and .commit==$h and .next_wave==2' >/dev/null
# A legacy start is not a new-engine reservation. No duplicate dispatch
# through the projection or direct desk request after explicit bootstrap.
cli map wave flow --branch map/flow >"$work/wave" || jq -e '.ok==false' "$work/wave" >/dev/null
jq -e '(.launchable|type)=="array" and all(.launchable[];.slug!="last")' "$work/wave" >/dev/null
refuse E_NOT_READY cli harness desk prepare --quest last --base map/flow
one_start

# Inject a bad integration resolution. Both parents passed; the first
# assembled tree disagrees and must never obtain a review desk or a pass.
wave=2
git merge -q --no-ff --no-commit quest/last
echo v2:loose >reader
git commit -qam combine
cli map merged flow --quest last --commit HEAD --reason combined >/dev/null
gate mismatch
[[ $rc == 1 ]]
grep -qx 'protocol mismatch' "$work/output"
refuse E_VERIFY_FAILED submit
[[ ! -e "$dir/desk" ]]
refuse E_NOT_READY release --dry-run

# Fixes are fresh evidenced nodes, never edits to the parked map desk.
correct() {
  local prior=$S
  turn 'accepted correction' correct
  if [[ -e $work/packet ]]; then mv "$work/packet" "$work/retired"; fi
  q last c "$1" --kind code --depends-on consume | jq -e '.deps==["consume"]' >/dev/null
  refuse E_NOT_READY release --dry-run
  (
    cd "$desk"
    git merge -q --ff-only "$prior"
    echo "$2" >reader
    git commit -qam "$1"
    grade "$1"
  )
  git merge -q --no-ff -m "$1" quest/last
  [[ $(git rev-parse HEAD^1) == "$prior" && $(git rev-parse HEAD^2) == "$(git rev-parse quest/last)" ]]
  cli map merged flow --quest last --commit HEAD --supersedes "$prior" --reason "$1" |
    jq -e '.event=="quest_merged"' >/dev/null
  refuse E_NOT_READY release --dry-run
}

# Fixture child traces the actual integrated consumer. Gate checks version;
# this challenge also rejects accepting unvalidated payloads ("loose").
challenge() {
  local child=$1 review line
  submit >"$work/pending"
  jq -e --slurpfile op "$work/open" '.event=="review_pending" and .dispatch and
    .attempt==$op[0].attempt and (.prompt_stub|split("\n")|length)==4' "$work/pending" >/dev/null
  review=$(jq -er .desk "$work/pending")
  [[ $(git -C "$review" rev-parse HEAD) == "$S" ]]
  [[ $(openssl dgst -md5 <"$(jq -er .brief_path "$work/pending")" | awk '{print $NF}') == "$(jq -er .brief_digest "$work/pending")" ]]
  jq --arg child "$child" --slurpfile op "$work/open" \
    '{attempt,pending,binding:$op[0].binding,brief_digest,child_id:$child}' "$work/pending" >"$dir/dispatch.json"
  line=$(<"$review/reader")
  [[ ${line%%:*} == "$(<"$review/protocol")" ]]
  jq --arg child "$child" --arg line "$line" '
    ($line|endswith(":loose")) as $loose |
    {child_id:$child,brief_digest,answer:{role:"red-chair",binding:.desk,
      verdict:(if $loose then "needs_fix" else "ship" end),
      assumption:"consumer requires validation",probe:"compare protocol to reader version and policy",
      observation:$line,proof:{kind:"source",path:"reader",first:1,last:1,excerpt:$line},
      uncertainty:"other payloads",findings:(if $loose then [{rule:"red-chair.policy",severity:"major",
        mechanical:false,owner_class:false,detail:"unvalidated input"}] else [] end)}}' \
      "$work/pending" >"$dir/review.json"
  seal review-retained.json dispatch.json review.json
  jq '{phase:"review",attempt,review:"review.json"}' "$work/open" >"$index"
}
ship() {
  gate "$1"
  if [[ $1 == reading ]]; then turn 'unfinished reading' continue; else turn 'no reader' continue; fi
  challenge "$2"
  submit >"$work/pass"
  jq -e --slurpfile op "$work/open" '.event=="wave_pass" and .technical_eligibility and
    .attempt==$op[0].attempt and .next_wave==3' "$work/pass" >/dev/null
  release --dry-run >"$work/preview"
  jq -e --arg s "$S" --arg t "$T" --slurpfile pass "$work/pass" '
    .ready_to_release and .commit==$s and .target_tip==$t and .strategy=="fast_forward" and
    .reviewed_pass==$pass[0].proof and (.stamp_plan|length)==3' "$work/preview" >/dev/null
}

correct align v1:loose
gate pause
challenge fixture-block
refuse E_VERIFY_FAILED submit
refuse E_NOT_READY release --dry-run
correct validate v1:checked
ship absent fixture-checked
turn 'no reader' continue

# Packet is a view of T..S, not the handoff patch. Reconstruct only after
# ship; the evidence link points to the separate retained proof.
packet() {
  local live=$1
  cli code read last consume --commit "$original" >"$work/node"
  git diff "$T..$S" >"$work/combined"
  jq -e --arg c "$original" '.commit==$c and any(.key_hunks[];
    .path=="reader" and (.excerpt|contains("+v1:original")))' "$work/node" >/dev/null
  grep -Fxq "+$live" "$work/combined"
  if grep -Fq '+v1:original' "$work/combined"; then fail 'historical hunk leaked'; fi
  jq -n --arg t "$T" --arg s "$S" --arg live "$live" --rawfile diff "$work/combined" \
    '{target:$t,source:$s,quest:"last",node:"consume",superseded:"v1:original",live:$live,diff:$diff}' >"$work/packet"
  jq -er .proof "$work/pass" >"$work/evidence-link"
}
packet v1:checked
refuse E_HUMAN_REQUIRED release
correct tighten v1:strict
[[ -f "$work/retired" && ! -e "$work/packet" ]]
ship reading fixture-strict
packet v1:strict
jq -e --slurpfile old "$work/retired" '.source!=$old[0].source and .diff!=$old[0].diff' "$work/packet" >/dev/null
events >"$work/before"
for input in 'unfinished reading' 'unanswered question'; do
  turn "$input" continue
  [[ $authorized == no ]]
  refuse E_HUMAN_REQUIRED release
done
events | cmp "$work/before" -
one_start

# The simulated owner authorizes a scratch release, but T moves before
# execution. Even putting it back cannot unspend the proof.
turn 'explicit release approval' authorize
[[ $authorized == yes && $held == no ]]
git branch -f master "$H"
BP3_DECIDER=human refuse E_STALE_WORLD release
authorized=no
git branch -f master "$T"
refuse E_NOT_READY release --dry-run
[[ -z $(git tag) ]]
mv "$work/preview" "$work/spent"
ship absent fixture-renewed
jq -e --slurpfile old "$work/spent" '
  .commit==$old[0].commit and .target_tip==$old[0].target_tip and
  .reviewed_pass!=$old[0].reviewed_pass' "$work/preview" >/dev/null

# No packet available: offer the raw diff and still require separate consent.
rm "$work/packet"
if [[ ! -s "$work/packet" ]]; then git diff "$T..$S" >"$work/fallback"; fi
cmp "$work/combined" "$work/fallback"
turn 'no reader' continue
refuse E_HUMAN_REQUIRED release
turn 'explicit release approval' authorize
[[ $authorized == yes && $held == no ]]
BP3_DECIDER=human release >"$work/result"
jq -e --slurpfile p "$work/preview" --arg tip "$(git rev-parse master)" '
  .ok and .preview_digest==$p[0].preview_digest and .commit==$tip and .tag==$p[0].tag' "$work/result" >/dev/null
[[ $(git rev-parse master^) == "$S" ]]
[[ $(git rev-parse "$(jq -er .tag "$work/result")^{commit}") == "$(git rev-parse master)" ]]
[[ -z $(find "$PREFIX" "$BP3_COMPLETIONS_DIR" "$BP3_GLOBAL_HOME" -mindepth 1 -print) ]]
echo 'engineering-flow: bootstrap, failed gate, blocking review, graded corrections, optional reading, drift and scratch release passed (fixture children)'
