#!/usr/bin/env bash
# Disposable installations and registry only. No caller bindings or operational data.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
bin="$root/_build/default/src/quest/main.exe"
work=$(mktemp -d)
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
export HOME="$work/home" BP3_DB="$work/registry.db"
dir="$HOME/.config/bp3"
file="$dir/taste-bindings.json"
mkdir -p "$dir" "$HOME/bin"
cd "$work"
fail() { echo "FAIL: $*" >&2; exit 1; }
taste() { "$bin" taste "$@"; }
refuse() {
  local rc=$1 err=$2 actual=0
  shift 2
  taste "$@" >out 2>err || actual=$?
  [[ $actual == "$rc" ]] || fail "$* exit $actual instead of $rc: $(<out)"
  jq -se --arg err "$err" \
    'length==1 and .[0].ok==false and .[0].error.code==$err' out >/dev/null ||
    fail "$* expected $err/$rc, got $actual: $(<out)"
  ! grep -q PRIVATE out err || fail "private stream leaked"
}
manifest() {
  printf '{"version":1,"repo":"%s","lifecycle":"alpha","provides":[%s]}\n' "$1" "$2" >"$1/backpack.json"
}
declare_host() {
  manifest "$1" '"taste:provider","taste:offers:topics"'
}
"$bin" --help | grep -qF 'bp3 taste'
for verb in list status review compare; do
  taste --help | grep -qF "bp3 taste $verb"
  taste "$verb" -h | grep -qF "bp3 taste $verb"
done
refuse 2 E_USAGE next cap.topics
refuse 2 E_USAGE suggest cap.topics
taste list | jq -e '.providers==[]' >/dev/null
taste status | jq -e '.providers==[]' >/dev/null
[[ ! -e $BP3_DB ]] || fail "created registry"
for name in cap cap-test; do
  git init -q "$name"
  declare_host "$name"
  "$bin" repo add "$work/$name" --name "$name" >"$name.json"
  cat >"$HOME/bin/$name" <<'SH'
#!/bin/sh
echo launched >>"$HOME/launches"
SH
  chmod 700 "$HOME/bin/$name"
done

# Use the OCaml runtime's exact Unix.stat representation (including fractional seconds).
cat >identity.ml <<'ML'
let () =
  let s = Unix.stat Sys.argv.(1) in
  Printf.printf {|{"device":%d,"inode":%d,"size":%d,"mtime":%.17g,"ctime":%.17g}|}
    s.st_dev s.st_ino s.st_size s.st_mtime s.st_ctime
ML
binding() {
  local path=$1
  jq --arg path "$path" --argjson identity "$(ocaml -I +unix unix.cma identity.ml "$path")" \
    '.repo | {repo_id,canonical_root:.root_path,executable:$path,identity:$identity}' "$2.json"
}
approve_fixtures() {
  { binding "$HOME/bin/cap" cap; binding "$HOME/bin/cap-test" cap-test; } |
    jq -s '{version:1,bindings:.}' >"$file"
}
refuse 2 E_USAGE compare cap:topics
refuse 2 E_USAGE compare cap.1topic
refuse 2 E_USAGE compare cap..topics
refuse 2 E_NOT_FOUND compare cap.test.topics
refuse 2 E_NOT_FOUND compare missing.topics
refuse 2 E_UNKNOWN_TASTE compare cap.topic
refuse 2 E_UNBOUND_PROVIDER status cap
refuse 2 E_UNBOUND_PROVIDER compare cap-test.topics
for caps in '"taste:offers:topics"' '"taste:provider","taste:offers:a","taste:offers:a"' \
  '"taste:provider","taste:offers:2bad"' '"taste:provider","taste:offers:a:b"' \
  '"taste:provider","taste:offers:bad.name"'; do
  manifest cap "$caps"
  refuse 2 E_INVALID_CONFIG list
done
declare_host cap
approve_fixtures
cp "$file" good
taste list | jq -e '[.providers[].tastes[]]|sort==["cap-test.topics","cap.topics"]' >/dev/null
for filter in '.bindings+=.bindings' '.version=2' '.bindings[0].canonical_root="/wrong"' \
  '.bindings[0].identity.size+=1' '.bindings[0].executable="cap"' 'del(.bindings[0].identity.ctime)'; do
  jq "$filter" good >"$file"
  refuse 2 E_UNBOUND_PROVIDER status cap
done
for invalid in 's/"version":/version:/' 's/"version":/\/\*comment\*\/"version":/' 's/"version": 1,/"version": 1, "version": 1,/'; do
  sed "$invalid" good >"$file"
  refuse 2 E_UNBOUND_PROVIDER status cap
done
echo broken >"$file"
taste list --format=list | grep -qx cap.topics
refuse 2 E_UNBOUND_PROVIDER status cap
cp good "$file"
chmod 666 "$file"
refuse 2 E_UNBOUND_PROVIDER compare cap.topics
chmod 600 "$file"
chmod 777 "$dir"
refuse 2 E_UNBOUND_PROVIDER status cap
chmod 700 "$dir"
mv "$HOME/bin/cap" "$HOME/bin/original"
ln -s "$HOME/bin/original" "$HOME/bin/cap"
approve_fixtures
refuse 2 E_UNBOUND_PROVIDER status cap
rm "$HOME/bin/cap"
cp "$HOME/bin/original" "$HOME/bin/cap"
cp good "$file"
refuse 2 E_UNBOUND_PROVIDER status cap
[[ ! -e $HOME/launches ]] || fail "discovery or rejection launched a provider"
echo "PASS discovery: exact names, rejected declarations and bindings, zero launches"

cat >"$HOME/counts" <<'JSON'
{"version":1,"ok":true,"data":{"unit":"items","counts":{"flags":2,"samples":3,"routine":7,"confirmed":5,"pending":4,"gaps":1},"authorization":"enabled","execution":"running","freshness":"stale"}}
JSON
cat >"$HOME/report" <<'JSON'
{"version":1,"ok":true,"data":{"taste":"topics","version":3,"dataset":"held-out","baseline":"rules","candidate":"local-v1","total":10,"excluded":1,"pending":1,"abstained":1,"improved":3,"regressed":1,"still_passing":2,"still_failing":1}}
JSON
cat >host <<'SH'
#!/bin/sh
set -eu
name=${0##*/}
echo "$name $*" >>"$HOME/launches"
echo PRIVATE >&2
case "$*" in
  "taste review topics")
    [ -t 0 ] && [ -t 1 ] && [ -t 2 ] || exit 79
    # macOS ps pads pgid to width 5 vs tpgid width 4, so 1-4 digit PIDs fail string '='.
    [ "$(ps -o pgid= -p $$)" -eq "$(ps -o tpgid= -p $$)" ] || exit 80
    stty -echo -onlcr
    echo $$ >"$HOME/pid"
    echo "$name" >"$HOME/foreground"
    case $(cat "$HOME/$name.mode") in
      good) read -r response && [ "$response" = synthetic ] && exit 0; exit 78 ;;
      failed) exit 17 ;;
      orphan)
        set -m
        /bin/bash -c 'stty -echo -onlcr; kill -KILL "$PPID"; sleep 0.2'
        exit 82 ;;
      interrupt) kill -INT "$PPID"; exec sleep 15 ;;
      router-int) kill -INT "$(cat "$HOME/router-pid")"; exec sleep 15 ;;
    esac ;;
  "taste status --format json") golden=counts ;;
  "taste compare topics --format json") golden=report ;;
  *) exit 77 ;;
esac
case $(cat "$HOME/$name.mode") in
  good) cat "$HOME/$golden" ;;
  bad) cat "$HOME/bad" ;;
  failed) exit 17 ;;
  signal) kill -TERM $$ ;;
  conflict) cat "$HOME/$golden"; exit 1 ;;
  refusal) cat "$HOME/bad"; exit 1 ;;
  oversized) printf '%1048577s' ' '; exit 17 ;;
  noisy) printf '%65537s' ' ' >&2; cat "$HOME/$golden" ;;
  slow) echo $$ >"$HOME/slow"; exec sleep 30 ;;
esac
SH
for name in cap cap-test; do
  cp host "$HOME/bin/$name"
  chmod 700 "$HOME/bin/$name"
  echo good >"$HOME/$name.mode"
done
approve_fixtures
taste list --format list >/dev/null
[[ ! -e $HOME/launches ]] || fail "bound list launched a provider"
for name in cap cap-test; do
  "$HOME/bin/$name" taste compare topics --format json >native 2>/dev/null
  : >"$HOME/launches"
  taste compare "$name.topics" >out 2>err
  jq -e --slurpfile native native --arg name "$name" \
    '.ok and .repo==$name and .data==$native[0].data' out >/dev/null
  [[ $(<"$HOME/launches") == "$name taste compare topics --format json" ]] || fail "wrong host"
  [[ ! -s err ]] || fail "provider diagnostics escaped"
  taste status "$name" | jq -e --slurpfile native "$HOME/counts" \
    '.providers|length==1 and .[0].data==$native[0].data' >/dev/null
done
for name in cap cap-test; do
  taste compare "$name.topics" --format table | grep -qF held-out
  taste status "$name" --format=table | grep -qF running
done
script -q /dev/null "$bin" taste compare cap.topics </dev/null >table.out
grep -qF still_failing table.out || fail "TTY compare missing counts"
if grep -qF '"ok":' table.out; then fail "TTY compare emitted JSON"; fi
script -q /dev/null "$bin" taste compare cap.topics --format=json </dev/null >json.out
grep -qF '"total":10' json.out || fail "TTY compare JSON override"
[[ $(taste status --format=list | sort) == "$(printf 'cap\ncap-test')" ]] || fail "status IDs"
echo "PASS native parity: two hosts; flags=2 running/stale; total=10 improved=3 regressed=1"

echo bad >"$HOME/cap.mode"
for bad in PRIVATE '{"version":1' '{"version":1,"version":2,"ok":true}' \
  "$(cat "$HOME/report") {}" "$(sed 's/"ok":/ok:/' "$HOME/report")" \
  "$(sed 's/"total":10/"total":10,"total":10/' "$HOME/report")"; do
  echo "$bad" >"$HOME/bad"
  refuse 1 E_INVALID_RESPONSE compare cap.topics
done
for filter in '.data.total=11' '.data.taste="other"' '.data.raw="PRIVATE"' '.data.version=-1' \
  '.data.candidate="private text"' '.data.baseline=("x"*129)' '.data.pending=2147483648' \
  '.data.excluded=1.5' '.extra="PRIVATE"' 'del(.data.abstained)'; do
  jq "$filter" "$HOME/report" >"$HOME/bad"
  refuse 1 E_INVALID_RESPONSE compare cap.topics
done
for filter in '.data.counts.routine=-1' '.data.counts.extra=0' '.data.authorization=" enabled"' \
  '.data.unit="cases"' '.data.taste="topics"' 'del(.data.counts.flags)'; do
  jq "$filter" "$HOME/counts" >"$HOME/bad"
  refuse 1 E_INVALID_RESPONSE status cap
done
jq '.version=2' "$HOME/report" >"$HOME/bad"
refuse 1 E_PROTOCOL_VERSION compare cap.topics
echo '{"version":1,"ok":false,"error":{"code":"E_NO_TEST_CASES"}}' >"$HOME/bad"
refuse 1 E_INVALID_RESPONSE compare cap.topics
echo refusal >"$HOME/cap.mode"
refuse 1 E_NO_TEST_CASES compare cap.topics
for code in PRIVATE E_UNKNOWN_TASTE; do
  printf '{"version":1,"ok":false,"error":{"code":"%s"}}\n' "$code" >"$HOME/bad"
  refuse 1 E_INVALID_RESPONSE status cap
done
for mode in oversized noisy conflict; do
  echo "$mode" >"$HOME/cap.mode"
  refuse 1 E_INVALID_RESPONSE status cap
done
for mode in signal failed; do
  echo "$mode" >"$HOME/cap.mode"
  refuse 1 E_PROVIDER_FAILED status cap
done
echo failed >"$HOME/cap-test.mode"
refuse 1 E_PROVIDER_FAILED status cap-test
refuse 1 E_PROVIDER_FAILED status
jq -e '.error.facts.providers | length==2 and all(.available==false and (has("data")|not))' out >/dev/null
echo good >"$HOME/cap-test.mode"
echo slow >"$HOME/cap.mode"
taste status >out 2>err
jq -e '.ok and (.providers|length)==2 and
  any(.providers[]; .repo=="cap" and .available==false and .error.code=="E_TIMEOUT" and (has("data")|not)) and
  any(.providers[]; .repo=="cap-test" and .available and .data.counts.flags==2)' out >/dev/null
[[ ! -s err ]] || fail "timeout leaked stderr"
! kill -0 "$(<"$HOME/slow")" 2>/dev/null || fail "timed out child survived"
rm "$HOME/slow"
"$bin" taste status cap >out 2>err &
router=$!
for ((i=0;i<200;i++)); do [[ -s $HOME/slow ]] && break; sleep 0.02; done
[[ -s $HOME/slow ]] || fail "no child to cancel"
kill -TERM "$router"
rc=0
wait "$router" || rc=$?
[[ $rc == 1 ]] || fail "canceled exit $rc"
jq -e '.error.code=="E_PROVIDER_FAILED"' out >/dev/null
! kill -0 "$(<"$HOME/slow")" 2>/dev/null || fail "canceled child survived"
echo good >"$HOME/cap.mode"
echo "PASS wire: strict v1, bounded streams, sanitized errors, partial timeout, all unavailable, cancellation"

# The PTY is disposable. Compare termios inside it, before the supervising shell exits.
cat >terminal <<'SH'
#!/bin/bash
set -eu
bin=$1 mode=$2 name=$3
stty echo onlcr
before=$(stty -g)
foreground=$(ps -o tpgid= -p $$)
rc=0
case "$mode" in
  pipe-in) "$bin" taste review "$name.topics" </dev/null || rc=$? ;;
  pipe-out) "$bin" taste review "$name.topics" >redirect || rc=$?; cat redirect ;;
  *) /bin/bash -c 'echo $$ >"$HOME/router-pid"; exec "$@"' _ "$bin" taste review "$name.topics" 2>diagnostics || rc=$? ;;
esac
[[ $(ps -o tpgid= -p $$) -eq $foreground ]] || exit 82
after=$(stty -g)
[[ $after == "$before" ]] || { printf '%s\n%s\n' "$before" "$after" >modes; exit 81; }
printf 'restored:%s\n' "$rc"
: >restored
SH
terminal() {
  local mode=$1 input=$2 expected=$3 name=$4
  rm -f "$HOME/foreground" diagnostics restored
  : >"$HOME/launches"
  echo "$mode" >"$HOME/$name.mode"
  # The private answer belongs to the native PTY, not the confirmation prompt.
  {
    printf '%b' "$input"
    if [[ $mode == good ]]; then
      for ((i=0;i<200;i++)); do [[ -s $HOME/foreground || -e restored ]] && break; sleep 0.02; done
      [[ -e restored ]] || printf 'synthetic\n'
    fi
    # Keep input open until the supervising shell has verified restoration.
    # A fixed delay can hang up a busy PTY before the host reaches stty.
    for ((i=0;i<250;i++)); do
      [[ ! -e restored ]] || break
      sleep 0.02
    done
  } | script -q /dev/null bash ./terminal "$bin" "$mode" "$name" >terminal.out ||
    fail "$mode PTY exit $? $(<terminal.out) $(if [[ -f modes ]]; then cat modes; fi)"
  grep -q "restored:$expected" terminal.out || fail "$mode terminal state/exit: $(<terminal.out)"
  [[ ! -s diagnostics ]] || fail "review leaked to diagnostics"
  case $mode in
    pipe-*) grep -q E_NOT_INTERACTIVE terminal.out || fail "$mode wrong refusal" ;;
    failed|interrupt|router-int|orphan) grep -q E_PROVIDER_FAILED terminal.out || fail "$mode wrong failure" ;;
  esac
  case $mode in
    pipe-*|cancel|eof) [[ ! -s $HOME/launches ]] || fail "$mode launched a host" ;;
    *) [[ $(<"$HOME/launches") == "$name taste review topics" ]] || fail "$mode wrong host"
       [[ $(<"$HOME/foreground") == "$name" ]] || fail "$mode not foreground"
       for ((i=0;i<30;i++)); do ! kill -0 "$(<"$HOME/pid")" 2>/dev/null && break; sleep 0.02; done
       ! kill -0 "$(<"$HOME/pid")" 2>/dev/null || fail "$mode host survived" ;;
  esac
  echo good >"$HOME/$name.mode"
}
terminal pipe-in '' 2 cap
terminal pipe-out '' 2 cap
terminal cancel 'n\n' 0 cap
terminal eof '\004' 0 cap
terminal good 'yes\n' 0 cap
terminal good 'y\n' 0 cap-test
terminal failed 'y\n' 1 cap
terminal interrupt 'y\n' 1 cap
terminal router-int 'y\n' 1 cap
terminal orphan 'y\n' 1 cap
echo "PASS terminal: pipe-in/out refused, cancel/EOF zero launches, both foreground hosts, error, interrupt and orphan restored"

# Check proposed addresses and prerequisite edges, not machine-local registrations.
jq -e '
  .shared_context.metadata.host_followups as $hosts |
  [$hosts[] | [.repo,.quest,.requires,.tastes]] == [
    ["cap","2026-12-22-taste-messages",["bp3:bp3-taste"],["cap.segmentation","cap.topics"]],
    ["dewey","2026-12-22-taste-work-labels",
     ["bp3:bp3-taste","cap:2026-12-22-taste-messages"],["dewey.category","dewey.tags"]],
    ["esc3","2026-12-22-taste-activity-meaning",
     ["bp3:bp3-taste","cap:2026-12-22-taste-messages","esc3:2026-12-19-game-taxonomy-refactor"],
     ["esc3.meaning"]]
  ] and all($hosts[]; .proof | contains("compare offline"))
    and ($hosts[0].proof | contains("zero extra deliveries"))
    and ($hosts[1].proof | contains("profile isolation"))
    and ($hosts[2].proof | contains("without duplicating a log"))
' "$root/docs/maps/bp3-taste/map.json" >/dev/null
echo "PASS proposed handoffs: bp3 -> Cap -> Dewey / esc3 (+taxonomy)"
