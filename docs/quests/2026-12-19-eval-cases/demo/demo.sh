#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../../../.." && pwd)
scratch=$(mktemp -d) || exit 1
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
cp "$root/dune-project" .
cp -R "$root/evals" .
echo '+ dune build @install && dune install --prefix <scratch>/prefix bp3'
dune build @install
dune install --prefix "$scratch/prefix" bp3

cat > replay.ml <<'OCAML'
open Bp3.Evals

module Routing = struct
  type prediction = string * string list
  type answer = string * string list option
  type difference = Route | Tags

  let differences (route, tags) (expected, required) =
    let routes = if route = expected then [] else [Route] in
    match required with
    | Some labels when labels <> tags -> routes @ [Tags]
    | _ -> routes
end

module Eval = Make (Routing)
let r1 = { case_id = Case_id "c1"; run_id = Run_id "r1"; prediction = "plan", ["x"] }
let r2 = { r1 with run_id = Run_id "r2"; prediction = "lift", ["x"] }
let at_three run = run, Revision 3
let answer = Some ("lift", None)

let check label expected actual =
  if expected <> actual then failwith label;
  print_endline label

let () =
  check "r1 before review: Pending" Pending (Eval.score r1.prediction None);
  check "r2 ignoring tags: Pass" Pass (Eval.score r2.prediction answer);
  check "r2 expecting no tags: Fail Tags" (Fail (Routing.Tags, []))
    (Eval.score r2.prediction (Some ("lift", Some [])));
  check "r1 vs r1 without an answer: Error Same_run" (Error Same_run)
    (Eval.compare ~before:(at_three r1) ~after:(at_three r1) ~answer:None);
  check "r1 vs replay r2 at revision 3: Ok Improved" (Ok Improved)
    (Eval.compare ~before:(at_three r1) ~after:(at_three r2) ~answer)
OCAML

echo '+ ocamlc -I prefix/lib/bp3/evals bp3.cma replay.ml -o replay && ./replay'
ocamlc -I prefix/lib/bp3/evals bp3.cma replay.ml -o replay
./replay
