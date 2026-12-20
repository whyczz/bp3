open OUnit2
open Bp3.Evals
open Bp3.Export

let approved format id answer =
  let run = { case_id = Case_id id; run_id = Run_id "r1"; prediction = "plan" } in
  let observation = { run; revision = Revision 1; answer = Some answer } in
  { observation; grant = Some { stamp = stamp_of observation; format } }

let zero = {
  pending_review = 0; not_granted = 0; stale_grant = 0; no_context = 0;
  ambiguous = 0; unrepresentable = 0; identical = 0;
}

let check_batch input examples skipped result =
  let batch = Result.get_ok result in
  assert_equal examples batch.examples;
  assert_equal skipped batch.skipped;
  let s = batch.skipped in
  assert_equal (List.length input)
    (List.length batch.examples + s.pending_review + s.not_granted +
     s.stale_grant + s.no_context + s.ambiguous + s.unrepresentable + s.identical)

let case_sft _ =
  let a = approved Sft "a" "lift" in
  let b = approved Sft "b" "denied" in
  let input = [{ b with grant = None }; a] in
  let calls = ref 0 in
  let encode run completion =
    incr calls;
    assert_equal a.observation.run run;
    Ok { prompt = "plan"; completion }
  in
  check_batch input [{ prompt = "plan"; completion = "lift" }]
    { zero with not_granted = 1 } (project_sft ~encode input);
  assert_equal 1 !calls

let case_no_calls _ =
  let stale = approved Sft "old" "lift" in
  let change id f =
    let c = approved Sft id "lift" in
    { c with observation = f c.observation }
  in
  let input = [
    change "replay" (fun o -> { o with run = { o.run with run_id = Run_id "r2" } });
    change "regrade" (fun o -> { o with revision = Revision 2 });
    change "withdraw" (fun o -> { o with revision = Revision 2; answer = None });
    { (approved Sft "other" "lift") with grant = stale.grant };
    { (approved Dpo "format" "lift") with observation = stale.observation };
    approved Dpo "denied-format" "lift";
    { (change "revoked" (fun o -> { o with revision = Revision 2 })) with grant = None };
    { (change "pending" (fun o -> { o with answer = None })) with grant = None };
  ] in
  let calls = ref 0 in
  let encode _ _ = incr calls; Error No_context in
  check_batch input []
    { zero with pending_review = 2; not_granted = 3; stale_grant = 3 }
    (project_sft ~encode input);
  check_batch [stale] [] { zero with not_granted = 1 } (project_dpo ~encode [stale]);
  assert_equal 0 !calls

let case_duplicate_before_any_call _ =
  let denied id = { (approved Sft id "lift") with grant = None } in
  let input = [approved Sft "a" "lift"; denied "z"; denied "b"; denied "z"; denied "b"] in
  let calls = ref 0 in
  let encode _ _ = incr calls; Error No_context in
  assert_equal (Error (Duplicate_case (Case_id "b"))) (project_sft ~encode input);
  assert_equal 0 !calls

let case_encoder_errors _ =
  let input = [approved Sft "a" "lift"] in
  let check error skipped =
    check_batch input [] skipped (project_sft ~encode:(fun _ _ -> Error error) input)
  in
  check No_context { zero with no_context = 1 };
  check Ambiguous { zero with ambiguous = 1 };
  check Unrepresentable { zero with unrepresentable = 1 }

let case_dpo _ =
  let calls = ref [] in
  let encode run answer =
    calls := run.case_id :: !calls;
    Result.map (fun chosen -> { prompt = "same"; chosen; rejected = run.prediction }) answer
  in
  let row chosen = { prompt = "same"; chosen; rejected = "plan" } in
  let input = [
    approved Dpo "a" (Ok "second");
    approved Dpo "b" (Error No_context);
    approved Dpo "Z" (Ok "first");
    approved Dpo "c" (Error Ambiguous);
    approved Dpo "d" (Error Unrepresentable);
    approved Dpo "e" (Ok "plan");
  ] in
  check_batch input [row "first"; row "second"]
    { zero with no_context = 1; ambiguous = 1; unrepresentable = 1; identical = 1 }
    (project_dpo ~encode input);
  assert_equal (List.map (fun id -> Case_id id) ["Z"; "a"; "b"; "c"; "d"; "e"])
    (List.rev !calls)

let () =
  run_test_tt_main ("export" >::: [
    "case_sft" >:: case_sft;
    "case_no_calls" >:: case_no_calls;
    "case_duplicate_before_any_call" >:: case_duplicate_before_any_call;
    "case_encoder_errors" >:: case_encoder_errors;
    "case_dpo" >:: case_dpo;
  ])
