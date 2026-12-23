#!/usr/bin/env bash
# Disposable installations and registry only. No caller bindings or operational data.
set -euo pipefail
bin=$(cd "$(dirname "$0")/.." && pwd -P)/_build/default/src/quest/main.exe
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
taste list | jq -e '.providers==[]' >/dev/null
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
# A valid binding reaches the execution boundary, not an authority refusal.
refuse 1 E_PROVIDER_FAILED status cap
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
