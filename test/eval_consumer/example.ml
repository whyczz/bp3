(* A one-case arithmetic tutor. No terminal, database or model required. *)
open Bp3.Taste
open Evals
open Review

module Arithmetic = struct
  type prediction = Guess of int
  type answer = Exact of int
  type difference = Wrong_number
  let differences (Guess n) (Exact m) = if n = m then [] else [Wrong_number]
end

open Arithmetic
module Grade = Make (Arithmetic)

let run = { case_id = Case_id "addition"; run_id = Run_id "first"; prediction = Guess 4 }
let pending = { run; revision = Revision 0; answer = None }
let preview = { prompt = "2+2"; preferred = "4"; rejected = None }

let editor = {
  accept = (fun (Guess n) -> Ok (Exact n));
  start = (fun _ -> ());
  edit_key = (fun () _ -> Cancel);
  preview = (fun _ answer format ->
    if answer = Exact 4 && format = Sft then Ok preview else Error "Unsupported");
}

let review () =
  let writes = ref 0 and saved = ref None in
  let host = {
    load = (function
      | First -> Ok (Some { observation = pending; grant = None })
      | Advance id when id = run.case_id -> Ok None
      | _ -> Error Missing);
    save_expected = (fun stamp decision ->
      incr writes;
      if stamp <> stamp_of pending || !saved <> None then Error Stale
      else match decision with
      | Save (answer, Some (Sft, evidence)) when answer = Exact 4 && evidence = preview ->
          let observation = { run; revision = Revision 1; answer = Some answer } in
          let grant = Some { stamp = stamp_of observation; format = Sft } in
          saved := Some Export.{ observation; grant };
          Ok ()
      | _ -> Error Invalid_answer);
    replay_expected = (fun _ -> Error Unavailable);
  } in
  let step = step ~editor in
  let reply state = match state.phase with
    | Waiting (request, _) -> step state (Reply (respond ~host request))
    | _ -> failwith "expected a host request"
  in
  let key c state = step state (Key (Char c)) in
  let staged = step initial Begin |> reply |> key 'a' |> key 's' in
  assert (!writes = 0);
  let finished = staged |> key 'y' |> reply |> reply in
  assert (finished.phase = Finished && finished.summary.grades = 1 && !writes = 1);
  Option.get !saved

let () =
  assert (Grade.score run.prediction pending.answer = Pending);
  let candidate = review () in
  let { Export.observation; grant } = candidate in
  assert (Grade.score run.prediction observation.answer = Pass);
  let calls = ref 0 in
  let row = Export.{ prompt = preview.prompt; completion = preview.preferred } in
  let encode source answer =
    incr calls;
    if source = run && answer = Exact 4 then Ok row else Error Export.No_context
  in
  let project c = Result.get_ok (Export.project_sft ~encode [c]) in
  let fresh = project candidate in
  assert (fresh.examples = [row] && !calls = 1);
  let replay = { run with run_id = Run_id "second" } in
  (* Deliberately present the old grant, changing only run identity. *)
  let stale = project { observation = { observation with run = replay }; grant } in
  assert (stale.examples = [] && stale.skipped.stale_grant = 1 && !calls = 1);
  print_endline "arithmetic: pending -> grade + Sft (1 write) -> 1 row -> stale (0 encodes)"
