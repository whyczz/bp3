open OUnit2
open Bp3.Taste.Evals

module Labels = struct
  type prediction = string list
  type answer = string list
  type difference = Missing of string

  let differences labels required =
    List.filter_map
      (fun label -> if List.mem label labels then None else Some (Missing label))
      required
end

module Label_eval = Make (Labels)

let case_ordered_reasons _ =
  let open Labels in
  assert_equal (Fail (Missing "z", [Missing "a"; Missing "b"]))
    (Label_eval.score ["x"] (Some ["z"; "x"; "a"; "b"]))

module Threshold = struct
  type prediction = int
  type answer = At_least of int
  type difference = int

  let differences value (At_least minimum) =
    if value >= minimum then [] else [minimum - value]
end

let case_score_calls _ =
  let calls = ref 0 in
  let module Eval = Make (struct
    include Threshold
    let differences value answer =
      incr calls;
      Threshold.differences value answer
  end) in
  assert_equal Pending (Eval.score 2 None);
  assert_equal 0 !calls;
  assert_equal Pass (Eval.score 3 (Some (At_least 3)));
  assert_equal 1 !calls;
  assert_equal (Fail (1, [])) (Eval.score 2 (Some (At_least 3)));
  assert_equal 2 !calls

let r1 = { case_id = Case_id "c1"; run_id = Run_id "r1"; prediction = 2 }
let r2 = { r1 with run_id = Run_id "r2"; prediction = 4 }
let revision = Revision 3

let check_compare before after answer expected calls =
  let count = ref 0 in
  let module Eval = Make (struct
    include Threshold
    let differences value key =
      incr count;
      Threshold.differences value key
  end) in
  assert_equal expected (Eval.compare ~before ~after ~answer);
  assert_equal calls !count

let case_comparison_guards _ =
  let before = r1, revision in
  let reviewed = Some (Threshold.At_least 3) in
  let other = { r1 with case_id = Case_id "c2" } in
  List.iter (fun (after, error) ->
    List.iter (fun answer -> check_compare before after answer (Error error) 0)
      [None; reviewed])
    [ (other, Revision 4), Different_case;
      ({ r2 with case_id = Case_id "c2" }, revision), Different_case;
      (r1, Revision 4), Different_revision;
      (r2, Revision 4), Different_revision;
      before, Same_run;
      ({ r2 with run_id = r1.run_id }, revision), Same_run ];
  check_compare before (r2, revision) None (Ok Unreviewed) 0;
  let repeated = { r1 with run_id = Run_id "r3" } in
  check_compare before (repeated, revision) reviewed (Ok Still_failing) 2

let case_replay_both_directions _ =
  List.iter (fun (minimum, forward, backward) ->
    let answer = Some (Threshold.At_least minimum) in
    check_compare (r1, revision) (r2, revision) answer (Ok forward) 2;
    check_compare (r2, revision) (r1, revision) answer (Ok backward) 2)
    [ 3, Improved, Regressed;
      2, Still_passing, Still_passing;
      5, Still_failing, Still_failing ]

let case_replay_and_withdrawal _ =
  let reviewed = { run = r1; revision; answer = Some (Threshold.At_least 3) } in
  let replay = { reviewed with run = r2 } in
  let grant = { stamp = stamp_of replay; format = Sft } in
  let withdrawn = { replay with revision = Revision 4 } in
  let original = { case_id = Case_id "c1"; run_id = Run_id "r1"; revision } in
  assert_equal original (stamp_of reviewed);
  assert_equal { original with run_id = Run_id "r2" } grant.stamp;
  assert_equal { grant.stamp with revision = Revision 4 } (stamp_of withdrawn);
  assert_equal r2 withdrawn.run

let () =
  run_test_tt_main
    ("eval_cases" >::: [
       "case_ordered_reasons" >:: case_ordered_reasons;
       "case_score_calls" >:: case_score_calls;
       "case_comparison_guards" >:: case_comparison_guards;
       "case_replay_both_directions" >:: case_replay_both_directions;
       "case_replay_and_withdrawal" >:: case_replay_and_withdrawal;
     ])
