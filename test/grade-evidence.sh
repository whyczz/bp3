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
  case "$gate" in ./fixture-gate|true) ;; *) echo "unexpected fixture gate: $gate" >&2; exit 1;; esac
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
  q c demo >/dev/null; q demo c task >/dev/null
  echo change > change; git add .; git commit -qm change
  q demo u task handoff --commit HEAD --reason go >/dev/null
  fixture_grade q demo update task grade --verdict needs_fix --reason blocker | jq -e '.state=="todo" and .cycle==2 and .released' >/dev/null
  q demo n task r | jq -e '.grades[0].verdict=="needs_fix" and .evidence[0].status=="verified"' >/dev/null
  echo fixed >> change; git commit -qam fixed
  binding=$(q demo n task e handoff --commit HEAD --prepare-grades --reason retry | jq -ec .grade_prep.binding)
  packet=$(fixture_packet "$binding" ship false "")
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
  echo 'grade-evidence: verified both verdicts and exactly one winning cast'
)

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then fixture_main; fi
