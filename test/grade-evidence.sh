#!/usr/bin/env bash
# Source for scratch repositories only. Role answers are test data; desk,
# binding, source, command output and consumption come from the real CLI.
fixture_policy() {
  printf '{"version":1,"repo":"%s","lifecycle":"alpha","execution":{"gate":"./fixture-gate"}}\n' "$1" > backpack.json
  printf '%s\n' '#!/bin/sh' 'grep -qx pass gate.input' > fixture-gate
  chmod +x fixture-gate
  echo pass > gate.input
  git add backpack.json fixture-gate gate.input
}

fixture_packet() (
  set -eu -o pipefail
  unset BP3_RECEIPT_GATE
  binding=$1 verdict=$2 mechanical=$3 rules=$4
  dir=$(jq -er .directory <<<"$binding")
  desk=$(jq -er .desk <<<"$binding")
  cd "$dir"
  jq '{binding:.id,launches:[.roles[]|{role,model,brief_digest,child_id:("fixture-"+.role+"-"+.brief_digest)}]}' <<<"$binding" > dispatch.json
  git -C "$desk" rev-parse HEAD > revision.txt
  head -n 1 "$desk/backpack.json" > excerpt
  gate=$(jq -er .gate_command <<<"$binding")
  case "$gate" in ./fixture-gate|./fixture-fast-gate|true) ;; *) echo "unexpected fixture gate: $gate" >&2; exit 1;; esac
  rc=0
  (cd "$desk" && "$gate") > out 2>&1 || rc=$?
  jq --arg gate "$gate" --argjson rc "$rc" --rawfile head revision.txt --rawfile output out --slurpfile dispatch dispatch.json '
    {binding:.id,child_id:($dispatch[0].launches[]|select(.role=="correctness").child_id),
     head:($head|rtrimstr("\n")),receipt_override:null,
     runs:[{command:.gate_command,exit:$rc,output:$output,checks:[.basis.acceptance[]|select(.==$gate)],probe:false},
           {command:"git rev-parse HEAD",exit:0,output:$head,checks:[],probe:true}]}' <<<"$binding" > captures.json
  jq -r '.basis.acceptance[]' <<<"$binding" > checks
  while IFS= read -r check; do
    [ "$check" != "$gate" ] || continue
    case "$check" in
      'test -f core.txt'|'test -f doc.txt'|'make check'|'true') ;;
      *) echo "unexpected fixture check: $check" >&2; exit 1;;
    esac
    rc=0
    (cd "$desk" && sh -c "$check") > out 2>&1 || rc=$?
    jq --arg check "$check" --argjson rc "$rc" --rawfile output out \
      '.runs += [{command:$check,exit:$rc,output:$output,checks:[$check],probe:false}]' captures.json > next
    mv next captures.json
  done < checks
  if [ "$verdict" = needs_fix ] && [ -z "$rules" ]; then rules=fixture.blocker; fi
  files=(dispatch.json captures.json)
  for role in $(jq -r '.roles[].role' <<<"$binding"); do
    jq --arg role "$role" --arg verdict "$verdict" --arg rules "$rules" --argjson mech "$mechanical" --rawfile line excerpt '
      def owner: if startswith("craft.") then "craft" elif startswith("red-chair.") then "red-chair" else "correctness" end;
      [$rules|split(",")[]|select(owner==$role)|{rule:.,severity:(if $verdict=="ship" then "minor" else "major" end),
        mechanical:$mech,owner_class:false,detail:"scratch review finding"}] as $fs |
      {role:$role,binding:.desk,verdict:(if $fs==[] then "ship" else $verdict end),findings:$fs,
       assumption:"the candidate declares its own gate",probe:"read the committed manifest",
       observation:$line,proof:{kind:"source",path:"backpack.json",first:1,last:1,excerpt:($line|rtrimstr("\n"))},
       uncertainty:"source alone cannot establish gate success"}' <<<"$binding" > "$role.json"
    files+=("$role.json")
  done
  shasum -a 256 "${files[@]}" | jq -Rn --arg id "$(jq -r .id <<<"$binding")" \
    '{binding:$id,files:([inputs|split("  ")|{key:.[1],value:.[0]}]|from_entries)}' > retained.json
  jq '{version:1,binding:.id,commit,results:[.roles[]|.role+".json"],captures:"captures.json"}' <<<"$binding" > evidence.json
  echo "$dir/evidence.json"
)

# Pass a function which accepts q arguments, then the original q arguments.
fixture_grade() (
  set -eu -o pipefail
  cli=$1; shift
  quest=$1 node=$3
  args=("$@")
  case "$2" in n) shift 5;; u|update) shift 4;; *) exit 2;; esac
  mechanical=false rules='' verdict=ship release=''
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --mechanical) mechanical=true; shift;;
      --verdict) verdict=$2; shift 2;;
      --rule-ids) rules=$2; shift 2;;
      --release-desk) release=$2; shift 2;;
      *) shift 2;;
    esac
  done
  if [ -n "$release" ]; then
    binding=$("$cli" "$quest" n "$node" r | jq -ec .preparation.binding)
  else
    prep=$("$cli" "$quest" n "$node" prepare-grades --attempt 1) || { echo "$prep" >&2; exit 1; }
    binding=$(jq -ec .grade_prep.binding <<<"$prep")
    args+=(--release-desk "$(jq -er .run_id <<<"$binding")")
  fi
  packet=$(fixture_packet "$binding" "$verdict" "$mechanical" "$rules")
  "$cli" "${args[@]}" --evidence "$packet"
)

fixture_main() (
  set -eu -o pipefail
  root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
  bin="$root/_build/default/src/quest/main.exe"
  w=$(mktemp -d); trap 'if [ -n "${w:-}" ] && [ -d "$w" ]; then find "$w" -delete; fi' EXIT
  export BP3_DB="$w/fx.sqlite" BP3_DESKS_DIR="$w/desks" BP3_ROOT="$w/repo" BP3_HARNESS=pi BP3_MODEL=fixture HOME="$w"
  mkdir -p "$w/repo/plans"
  cd "$w/repo"; cp "$root/plans/default.yaml" plans/
  git init -q -b master; git config user.email test@example.com; git config user.name test
  fixture_policy fx
  git add .; git commit -qm base
  q() { "$bin" q "$@"; }
  projection() { q "$@" | jq -cS '{state,cycle,commit,revisions,grades,preparation,evidence}'; }
  refuse() {
    local node=$1 expected=$2 why=$3 before rc=0 want=1
    shift 3
    before=$(projection demo n "$node" r)
    q demo "$@" >"$w/error" 2>&1 || rc=$?
    if [ "$expected" = E_USAGE ]; then want=2; fi
    if [ "$rc" != "$want" ] || ! jq -e --arg c "$expected" --arg r "$why" \
      '.error.code==$c and ($r=="" or .error.facts.reason==$r)' "$w/error" >/dev/null; then
      printf 'expected %s %s (%s) from %s, got %s: %s\n' "$expected" "$why" "$want" "$*" "$rc" "$(<"$w/error")" >&2
      return 1
    fi
    [ "$before" = "$(projection demo n "$node" r)" ]
  }
  q c demo >/dev/null; q demo c task >/dev/null
  echo change > change; git add .; git commit -qm change
  q demo u task handoff --commit HEAD --reason go >/dev/null
  for form in 'n task e' 'u task' 'update task'; do
    read -ra edge <<<"$form"
    q demo "${edge[@]}" grade --help | grep -qE 'grade +--evidence FILE'
    for verdict in ship needs_fix; do
      refuse task E_INVALID_SPEC missing "${edge[@]}" grade --verdict "$verdict" --reason bare
    done
  done
  refuse task E_USAGE '' u task grade --reason missing --evidence
  refuse task E_USAGE '' update task grade --reason twice --evidence a --evidence b
  refuse task E_USAGE '' n task e block --evidence a --reason misplaced
  fixture_grade q demo update task grade --verdict needs_fix --reason blocker | jq -e '.state=="todo" and .cycle==2 and .released' >/dev/null
  refuse task E_ILLEGAL_EDGE '' n task prepare-grades --attempt 1
  jq -e '.error.facts.handoff_committed==false' "$w/error" >/dev/null
  q demo n task r | jq -e '.grades[0].verdict=="needs_fix" and .evidence[0].status=="verified"' >/dev/null
  echo fixed >> change; git commit -qam fixed
  binding=$(q demo n task e handoff --commit HEAD --prepare-grades --reason retry | jq -ec .grade_prep.binding)
  old=$(fixture_packet "$binding" ship false "")
  binding=$(q demo n task prepare-grades --attempt 2 | jq -ec .grade_prep.binding)
  packet=$(fixture_packet "$binding" ship false "")
  desk=$(jq -er .desk <<<"$binding")
  run=$(jq -er .run_id <<<"$binding")
  refuse task E_INVALID_SPEC replay u task grade --reason superseded --evidence "$old"
  refuse task E_INVALID_SPEC missing n task e grade --reason bare --mechanical --release-desk "$run" --verdict needs_fix
  refuse task E_INVALID_SPEC invalid_proof u task grade --reason wrong --evidence "$packet" --release-desk wrong
  refuse task E_INVALID_SPEC invalid_proof update task grade --reason mismatch --evidence "$packet" --verdict needs_fix
  cp "${packet%/*}/correctness.json" "$w/original"
  echo '{}' > "${packet%/*}/correctness.json"
  refuse task E_INVALID_SPEC invalid_proof n task e grade --reason changed --evidence "$packet"
  mv "$w/original" "${packet%/*}/correctness.json"
  touch "$desk/dirty"
  refuse task E_WORKTREE '' u task grade --reason dirty --evidence "$packet"
  rm "$desk/dirty"

  # Fail only common-directory discovery. Never fall back to a second lock.
  mkdir "$w/shim"
  export REAL_GIT
  REAL_GIT=$(command -v git)
  printf '%s\n' '#!/bin/sh' 'case "$*" in *--git-common-dir*) exit 1;; esac' \
    "exec \"\$REAL_GIT\" \"\$@\"" > "$w/shim/git"
  chmod +x "$w/shim/git"
  rc=0
  PATH="$w/shim:$PATH" "$bin" harness desk release --run "$run" >"$w/error" 2>&1 || rc=$?
  [ "$rc" = 1 ]
  jq -e '.error.code=="E_WORKTREE" and (.error.guidance|contains("common Git directory"))' "$w/error" >/dev/null
  [ "$(find "$w" -name desks.lock | wc -l)" -eq 1 ]
  [ -d "$desk" ]

  race() { q demo n task e grade --evidence "$packet" --reason race; }
  race > "$w/a" 2>&1 & a=$!
  race > "$w/b" 2>&1 & b=$!
  ra=0 rb=0
  wait "$a" || ra=$?
  wait "$b" || rb=$?
  [ "$((ra+rb))" = 1 ]
  jq -se 'map(select(.state=="landed" and .verdict=="ship"))|length==1' "$w/a" "$w/b" >/dev/null
  jq -se 'map(select(.error.code=="E_STALE_WORLD" or (.error.code=="E_INVALID_SPEC" and .error.facts.reason=="replay")))|length==1' "$w/a" "$w/b" >/dev/null
  q demo n task r | jq -e '.state=="landed" and [.grades[].verdict]==["needs_fix","ship"] and
    [.evidence[].status]==["verified","verified"] and (.revisions|length)==2' >/dev/null
  refuse task E_INVALID_SPEC replay update task grade --reason replay --evidence "$packet"
  [ -d "$desk" ]
  expected=$(projection demo n task r)
  for form in 'n task read' 'n task' 'r task' 'read task' 'r task --fast'; do
    read -ra args <<<"$form"
    [ "$expected" = "$(projection demo "${args[@]}")" ]
  done

  # The candidate cannot opt out. Cleanup failure comes after consumption.
  q demo c cleanup >/dev/null
  printf 'goal_type: default\nmax_cycles: 10\ngrade:\n  required: false\nland: auto\n' > plans/default.yaml
  git commit -qam skip
  binding=$(q demo u cleanup handoff --commit HEAD --allow-protected --prepare-grades --reason skip | jq -ec .grade_prep.binding)
  packet=$(fixture_packet "$binding" ship false "")
  desk=$(jq -er .desk <<<"$binding")
  git worktree lock "$desk"
  q demo update cleanup grade --evidence "$packet" --reason verified --release-desk "$(jq -er .run_id <<<"$binding")" |
    jq -e '.state=="landed" and .verdict=="ship" and .released==false and .release_error.code=="E_WORKTREE"' >/dev/null
  git worktree unlock "$desk"
  refuse cleanup E_INVALID_SPEC replay n cleanup e grade --reason replay --evidence "$packet"

  # Missing approved gate: preserve inspection, never borrow the candidate's
  # manifest or skip plan. Retry cannot authorize a policy change.
  cp "$root/plans/default.yaml" plans/
  printf '{"version":1,"repo":"fx","lifecycle":"alpha"}\n' > backpack.json
  git commit -qam ungated
  q c absent >/dev/null; q absent c task >/dev/null
  git restore --source=HEAD~1 -- plans/default.yaml backpack.json
  git commit -qam substitute
  q absent u task handoff --commit HEAD --allow-protected --reason inspect | jq -e '.state=="handed_off"' >/dev/null
  before=$(projection absent n task r)
  jq -e '.preparation.basis.untrusted_policy and .preparation.binding==null' <<<"$before" >/dev/null
  for form in 'prepare-grades --attempt 1' 'e grade --verdict ship --reason claim --evidence fake'; do
    read -ra args <<<"$form"
    rc=0
    q absent n task "${args[@]}" >"$w/error" 2>&1 || rc=$?
    [ "$rc" = 1 ]
    jq -e '.error.code=="E_HUMAN_REQUIRED" and .error.facts.reason=="untrusted_policy"' "$w/error" >/dev/null
    [ "$before" = "$(projection absent n task r)" ]
  done
  # Only a genuine non-graded node may skip. The supplied file is not the
  # approved Book, and the checkout no longer controls landing policy.
  cp "$root/plans/default.yaml" plans/
  mkdir -p docs/quests/declared docs/quests/genuine
  book=docs/quests/declared/quest.json
  printf '%s\n' '{"version":1,"quest":"declared","status":"proposed","title":"Kind","tldr":"Kind","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"task","title":"Task","kind":"code","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}' > "$book"
  jq '.chapters.nodes[0].kind="direct"' "$book" > "$w/substitute.json"
  jq '.quest="genuine"' "$w/substitute.json" > docs/quests/genuine/quest.json
  git restore --source=HEAD~1 -- backpack.json
  git add docs plans backpack.json; git commit -qm declarations
  q c --file "$w/substitute.json" >/dev/null
  q c --file docs/quests/genuine/quest.json >/dev/null
  printf 'goal_type: default\nmax_cycles: 10\ngrade:\n  required: true\nland: manual\n' > plans/default.yaml
  git commit -qam manual
  rc=0
  q declared u task handoff --commit HEAD --reason substituted >"$w/error" 2>&1 || rc=$?
  [ "$rc" = 1 ]
  jq -e '.error.code=="E_HUMAN_REQUIRED" and .error.facts.reason=="untrusted_policy"' "$w/error" >/dev/null
  q declared n task r | jq -e '.state=="todo" and .grades==[]' >/dev/null
  q genuine u task handoff --commit HEAD --reason genuine | jq -e '.state=="landed"' >/dev/null
  # Substitution must not work through the separate approval door either.
  mkdir -p docs/quests/claimed docs/quests/planned
  jq '.quest="claimed"' "$book" > docs/quests/claimed/quest.json
  jq '.chapters.nodes[0].kind="human-gate"' docs/quests/claimed/quest.json > "$w/gate.json"
  jq '.quest="planned"' "$w/gate.json" > docs/quests/planned/quest.json
  git add docs; git commit -qm gates
  q c --file "$w/gate.json" >/dev/null
  q c --file docs/quests/planned/quest.json >/dev/null
  before=$(projection claimed n task r)
  rc=0
  BP3_DECIDER=human-approved-llm-yolo q claimed approve task --reason substituted >"$w/error" 2>&1 || rc=$?
  [ "$rc" = 1 ]
  jq -e '.error.code=="E_HUMAN_REQUIRED" and .error.facts.reason=="untrusted_policy"' "$w/error" >/dev/null
  [ "$before" = "$(projection claimed n task r)" ]
  BP3_DECIDER=human-approved-llm-yolo q planned approve task --reason genuine | jq -e '.state=="landed"' >/dev/null

  # Structured prove_by.{cmds, checks}: actionable missing-acceptance diagnostic + gate-only cmds:[] ship.
  cp "$root/plans/default.yaml" plans/
  fixture_policy fx
  mkdir -p docs/quests/structpb
  cat > docs/quests/structpb/quest.json <<'JSON'
{"version":1,"quest":"structpb","status":"proposed","title":"StructPB","tldr":"Structured prove_by e2e","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[
  {"id":"cmd-node","title":"CmdNode","kind":"code","intent":"i","output":"core.txt","acceptance":{"objective":"o","prove_by":{"cmds":["test -f core.txt"],"checks":["verify prose ignored by ocaml"]},"done_when":"d"}},
  {"id":"gate-only","title":"GateOnly","kind":"code","intent":"i","output":"doc.txt","acceptance":{"objective":"o","prove_by":{"cmds":[],"checks":["verify gate-only prose"]},"done_when":"d"}}
]}}
JSON
  git add plans/default.yaml docs/quests/structpb/quest.json; git commit -qm structpb-book
  q c --file docs/quests/structpb/quest.json >/dev/null
  echo ok > core.txt; echo doc > doc.txt
  git add core.txt doc.txt; git commit -qm structpb-work
  # Missing command capture reports exact 'missing acceptance: test -f core.txt' with reason='invalid_proof'.
  binding=$(q structpb n cmd-node e handoff --commit HEAD --prepare-grades --reason go | jq -ec .grade_prep.binding)
  packet=$(fixture_packet "$binding" ship false "")
  dir=$(jq -er .directory <<<"$binding")
  jq '.runs |= map(select(.command != "test -f core.txt"))' "$dir/captures.json" > "$dir/captures.tmp"
  mv "$dir/captures.tmp" "$dir/captures.json"
  (cd "$dir" && shasum -a 256 dispatch.json captures.json correctness.json craft.json | \
    jq -Rn --arg id "$(jq -r .id <<<"$binding")" \
      '{binding:$id,files:([inputs|split("  ")|{key:.[1],value:.[0]}]|from_entries)}' > retained.json)
  rc=0
  q structpb n cmd-node e grade --evidence "$packet" --reason missing-cmd >"$w/error" 2>&1 || rc=$?
  [ "$rc" = 1 ]
  jq -e '.error.code=="E_INVALID_SPEC" and .error.facts.reason=="invalid_proof" and (.error.facts.details | index("missing acceptance: test -f core.txt") != null)' "$w/error" >/dev/null
  # Fresh attempt with test -f core.txt captured ships cleanly while ignoring prove_by.checks prose.
  binding=$(q structpb n cmd-node prepare-grades --attempt 2 | jq -ec .grade_prep.binding)
  packet=$(fixture_packet "$binding" ship false "")
  q structpb n cmd-node e grade --evidence "$packet" --release-desk "$(jq -er .run_id <<<"$binding")" --reason ship-cmd | \
    jq -e '.state=="landed" and .verdict=="ship"' >/dev/null
  # Gate-only code node (cmds: []) ships once gate + probe pass.
  binding=$(q structpb n gate-only e handoff --commit HEAD --prepare-grades --reason go | jq -ec .grade_prep.binding)
  packet=$(fixture_packet "$binding" ship false "")
  q structpb n gate-only e grade --evidence "$packet" --release-desk "$(jq -er .run_id <<<"$binding")" --reason ship-gate-only | \
    jq -e '.state=="landed" and .verdict=="ship"' >/dev/null

  # Two-tier gate: intermediate Code node uses fast_gate, tail Code node (even before human-actor) uses full gate;
  # candidate cannot weaken execution.gate, weaken fast_gate, or add a dummy downstream Code node;
  # mechanical_delta preserves tail full gate; tail node can enable fast_gate without self-parking.
  cp "$root/plans/default.yaml" plans/
  fixture_policy fx
  printf '%s\n' '#!/bin/sh' 'grep -qx fast fast.input' > fixture-fast-gate
  chmod +x fixture-fast-gate
  echo fast > fast.input
  printf '{"version":1,"repo":"fx","lifecycle":"alpha","execution":{"gate":"./fixture-gate","fast_gate":"./fixture-fast-gate"}}\n' > backpack.json
  mkdir -p docs/quests/twotier
  cat > docs/quests/twotier/quest.json <<'JSON'
{"version":1,"quest":"twotier","status":"proposed","title":"TwoTier","tldr":"Two-tier gate e2e","bump":"minor","lifecycle":"alpha","chapters":{"nodes":[
  {"id":"mid","node":"m.1","title":"Mid","kind":"code","depends_on":[],"intent":"i","output":"core.txt","acceptance":{"objective":"o","prove_by":{"cmds":[],"checks":["fast ok"]},"done_when":"d"}},
  {"id":"tail","node":"t.1","title":"Tail","kind":"code","depends_on":["mid"],"intent":"i","output":"doc.txt","acceptance":{"objective":"o","prove_by":{"cmds":[],"checks":["full ok"]},"done_when":"d"}},
  {"id":"ack","node":"a.1","title":"Ack","kind":"human-actor","depends_on":["tail"],"intent":"i","output":"ack","acceptance":{"objective":"o","prove_by":{"checks":["owner ack"]},"done_when":"d"}}
]}}
JSON
  git add plans/default.yaml backpack.json fixture-gate fixture-fast-gate gate.input fast.input docs/quests/twotier/quest.json
  git commit -qm twotier-book
  q c --file docs/quests/twotier/quest.json >/dev/null
  # Tamper 1: intermediate node weakens execution.gate -> refused untrusted_policy (gate changed)
  printf '{"version":1,"repo":"fx","lifecycle":"alpha","execution":{"gate":"true","fast_gate":"./fixture-fast-gate"}}\n' > backpack.json
  git commit -qam tamper-full-gate
  q twotier n mid e handoff --commit HEAD --allow-protected --reason tamper-full >/dev/null
  rc=0
  q twotier n mid prepare-grades --attempt 1 >"$w/error" 2>&1 || rc=$?
  [ "$rc" = 1 ]
  jq -e '.error.code=="E_HUMAN_REQUIRED" and .error.facts.reason=="untrusted_policy"' "$w/error" >/dev/null
  BP3_DECIDER=human q twotier n mid e block --reason reset-tamper >/dev/null
  BP3_DECIDER=human q twotier n mid e resume --reason reset-tamper >/dev/null
  git reset -q --hard HEAD~1
  # Tamper 2: intermediate node weakens fast_gate -> refused untrusted_policy (gate changed)
  printf '{"version":1,"repo":"fx","lifecycle":"alpha","execution":{"gate":"./fixture-gate","fast_gate":"true"}}\n' > backpack.json
  git commit -qam tamper-fast-gate
  q twotier n mid e handoff --commit HEAD --allow-protected --reason tamper-fast >/dev/null
  rc=0
  q twotier n mid prepare-grades --attempt 1 >"$w/error" 2>&1 || rc=$?
  [ "$rc" = 1 ]
  jq -e '.error.code=="E_HUMAN_REQUIRED" and .error.facts.reason=="untrusted_policy"' "$w/error" >/dev/null
  BP3_DECIDER=human q twotier n mid e block --reason reset-fast >/dev/null
  BP3_DECIDER=human q twotier n mid e resume --reason reset-fast >/dev/null
  git reset -q --hard HEAD~1
  # Legitimate intermediate mid runs fast_gate (./fixture-fast-gate, is_tail=false) and ships
  echo mid-work >> core.txt
  git commit -qam mid-work
  binding=$(q twotier n mid e handoff --commit HEAD --prepare-grades --reason mid-go | jq -ec .grade_prep.binding)
  jq -e '.gate_command=="./fixture-fast-gate" and .basis.gate=="./fixture-fast-gate" and .basis.is_tail==false' <<<"$binding" >/dev/null
  packet=$(fixture_packet "$binding" ship false "")
  q twotier n mid e grade --evidence "$packet" --release-desk "$(jq -er .run_id <<<"$binding")" --reason mid-ship | \
    jq -e '.state=="landed" and .verdict=="ship"' >/dev/null
  # Tail node (before human-actor) runs full gate (./fixture-gate, is_tail=true);
  # even if candidate tries adding a dummy downstream Code node in quest.json, approved is_tail stays true!
  jq '.chapters.nodes += [{"id":"dummy","node":"z.1","title":"Dummy","kind":"code","depends_on":["tail"],"intent":"i","output":"z.txt","acceptance":{"objective":"o","prove_by":{"cmds":[],"checks":["z"]},"done_when":"d"}}]' docs/quests/twotier/quest.json > "$w/q.tmp"
  mv "$w/q.tmp" docs/quests/twotier/quest.json
  echo tail-work >> doc.txt
  git commit -qam tail-dummy-downgrade-attempt
  binding=$(q twotier n tail e handoff --commit HEAD --allow-protected --prepare-grades --reason tail-c1 | jq -ec .grade_prep.binding)
  jq -e '.gate_command=="./fixture-gate" and .basis.gate=="./fixture-gate" and .basis.is_tail==true' <<<"$binding" >/dev/null
  # Mechanical needs_fix on tail -> cycle 2 mechanical_delta preserves tail full gate!
  packet=$(fixture_packet "$binding" needs_fix true "fixture.mech")
  q twotier n tail e grade --evidence "$packet" --release-desk "$(jq -er .run_id <<<"$binding")" --reason tail-mech | \
    jq -e '.state=="todo" and .cycle==2' >/dev/null
  git restore --source=HEAD~1 -- docs/quests/twotier/quest.json
  echo tail-fix >> doc.txt
  git commit -qam tail-fix
  binding=$(q twotier n tail e handoff --commit HEAD --allow-protected --prepare-grades --reason tail-c2 | jq -ec .grade_prep.binding)
  jq -e '.gate_command=="./fixture-gate" and .basis.gate=="./fixture-gate" and .basis.lane=="mechanical_delta" and .basis.is_tail==true' <<<"$binding" >/dev/null
  packet=$(fixture_packet "$binding" ship false "")
  q twotier n tail e grade --evidence "$packet" --release-desk "$(jq -er .run_id <<<"$binding")" --reason tail-ship | \
    jq -e '.state=="landed" and .verdict=="ship"' >/dev/null
  # Single-tier quest tail node adding fast_gate in backpack.json (enable.1 pattern) never self-parks!
  printf '{"version":1,"repo":"fx","lifecycle":"alpha","execution":{"gate":"./fixture-gate"}}\n' > backpack.json
  mkdir -p docs/quests/enablefg
  cat > docs/quests/enablefg/quest.json <<'JSON'
{"version":1,"quest":"enablefg","status":"proposed","title":"EnableFG","tldr":"Tail node enables fast_gate","bump":"minor","lifecycle":"alpha","chapters":{"nodes":[
  {"id":"enable","node":"e.1","title":"Enable","kind":"code","depends_on":[],"intent":"i","output":"backpack.json","acceptance":{"objective":"o","prove_by":{"cmds":[],"checks":["fast_gate enabled"]},"done_when":"d"}}
]}}
JSON
  git add backpack.json docs/quests/enablefg/quest.json
  git commit -qm enablefg-book
  q c --file docs/quests/enablefg/quest.json >/dev/null
  printf '{"version":1,"repo":"fx","lifecycle":"alpha","execution":{"gate":"./fixture-gate","fast_gate":"./fixture-fast-gate"}}\n' > backpack.json
  git commit -qam enablefg-work
  binding=$(q enablefg n enable e handoff --commit HEAD --allow-protected --prepare-grades --reason enable-go | jq -ec .grade_prep.binding)
  jq -e '.gate_command=="./fixture-gate" and .basis.gate=="./fixture-gate" and .basis.is_tail==true' <<<"$binding" >/dev/null
  packet=$(fixture_packet "$binding" ship false "")
  q enablefg n enable e grade --evidence "$packet" --release-desk "$(jq -er .run_id <<<"$binding")" --reason enable-ship | \
    jq -e '.state=="landed" and .verdict=="ship"' >/dev/null

  echo 'grade-evidence: aliases, frozen policy and kind, approval, retry, replay, cleanup, both verdicts and exactly one winning cast'
)

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then fixture_main; fi
