type 'difference verdict = Pending | Pass | Fail of 'difference * 'difference list

type case_id = Case_id of string
type run_id = Run_id of string
type revision = Revision of int

type stamp = { case_id : case_id; run_id : run_id; revision : revision }
type 'p run = { case_id : case_id; run_id : run_id; prediction : 'p }
type ('p, 'a) observation = { run : 'p run; revision : revision; answer : 'a option }

let stamp_of { run; revision; _ } =
  { case_id = run.case_id; run_id = run.run_id; revision }

type format = Sft | Dpo
type grant = { stamp : stamp; format : format }
type change = Unreviewed | Improved | Regressed | Still_passing | Still_failing
type comparison_error = Different_case | Different_revision | Same_run

module type Domain = sig
  type prediction
  type answer
  type difference

  val differences : prediction -> answer -> difference list
end

let verdict_of_differences = function
  | [] -> Pass
  | first :: rest -> Fail (first, rest)

module Make (D : Domain) = struct
  let score prediction = function
    | None -> Pending
    | Some answer -> verdict_of_differences (D.differences prediction answer)

  let compare ~before:(before, old_revision) ~after:(after, new_revision) ~answer =
    if before.case_id <> after.case_id then Error Different_case
    else if old_revision <> new_revision then Error Different_revision
    else if before.run_id = after.run_id then Error Same_run
    else
      let first = score before.prediction answer in
      let second = score after.prediction answer in
      match first, second with
      | Pending, _ | _, Pending -> Ok Unreviewed
      | Pass, Pass -> Ok Still_passing
      | Fail _, Pass -> Ok Improved
      | Pass, Fail _ -> Ok Regressed
      | Fail _, Fail _ -> Ok Still_failing
end
