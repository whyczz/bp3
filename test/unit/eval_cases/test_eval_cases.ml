open OUnit2
open Bp3.Evals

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

let () =
  run_test_tt_main
    ("eval_cases" >::: [
       "case_ordered_reasons" >:: case_ordered_reasons;
       "case_score_calls" >:: case_score_calls;
     ])
