#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../../../.." && pwd)
scratch=$(mktemp -d)
trap 'find "$scratch" -depth -delete' EXIT
cd "$scratch"
cp "$root/dune-project" .
cp -R "$root/evals" .
printf '%s\n' '(executable (name replay) (libraries bp3.evals))' > dune
cat > replay.ml <<'OCAML'
open Bp3.Evals
open Bp3.Export

let run = { case_id = Case_id "c1"; run_id = Run_id "r1"; prediction = "keep" }
let reviewed = { run; revision = Revision 1; answer = Some "lift" }
let approve format observation =
  { observation; grant = Some { stamp = stamp_of observation; format } }

let check label expected actual =
  if actual <> expected then failwith label;
  print_endline label

let denied label candidate =
  let encode _ _ = failwith "unauthorized encoder call" in
  let batch = Result.get_ok (project_sft ~encode [candidate]) in
  check label (Ok "") (sft_jsonl batch)

let () =
  denied "No grant: zero bytes, zero encoder calls" { observation = reviewed; grant = None };
  let allowed = approve Sft reviewed in
  let encode _ completion = Ok { prompt = "plan"; completion } in
  let batch = Result.get_ok (project_sft ~encode [allowed]) in
  let line = {|{"prompt":"plan","completion":"lift"}|} in
  check ("Sft: " ^ line) (Ok (line ^ "\n")) (sft_jsonl batch);
  let replay = { reviewed with run = { run with run_id = Run_id "r2" } } in
  denied "Replay: old grant yields zero bytes" { allowed with observation = replay };
  denied "New revision: old grant yields zero bytes"
    { allowed with observation = { reviewed with revision = Revision 2 } };
  let encode run chosen = Ok { prompt = "plan"; chosen; rejected = run.prediction } in
  let pairs observation =
    project_dpo ~encode [approve Dpo observation] |> Result.get_ok |> dpo_jsonl
  in
  let line = {|{"prompt":"plan","chosen":"lift","rejected":"keep"}|} in
  check ("Fresh Dpo grant: " ^ line) (Ok (line ^ "\n")) (pairs replay);
  check "Identical targets: zero bytes" (Ok "")
    (pairs { replay with revision = Revision 2; answer = Some "keep" })
OCAML

echo '+ dune exec --root . ./replay.exe (scratch project, bp3.evals)'
dune exec --root . ./replay.exe
