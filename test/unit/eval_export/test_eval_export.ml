open OUnit2
open Bp3.Taste.Evals
open Bp3.Taste.Export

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

let serialize format project jsonl rows =
  let candidates = List.map (fun (id, row) -> approved format id row) rows in
  project ~encode:(fun _ row -> Ok row) candidates |> Result.get_ok |> jsonl

let sft_bytes rows = serialize Sft project_sft sft_jsonl rows
let dpo_bytes rows = serialize Dpo project_dpo dpo_jsonl rows

let check_lines serialize rows golden fields =
  let bytes = Result.get_ok (serialize rows) in
  assert_equal ~printer:Fun.id golden bytes;
  assert_equal (Ok bytes) (serialize (List.rev rows));
  let lines = String.split_on_char '\n' bytes |> List.filter ((<>) "") in
  assert_equal fields (List.map Yojson.Basic.from_string lines)

let case_jsonl _ =
  assert_equal (Ok "") (sft_bytes []);
  assert_equal (Ok "") (dpo_bytes []);
  let first = { prompt = "plan"; completion = "lift" } in
  let second = { prompt = "猫"; completion = "café" } in
  check_lines sft_bytes ["b", second; "a", first]
    ({|{"prompt":"plan","completion":"lift"}|} ^ "\n" ^
     {|{"prompt":"猫","completion":"café"}|} ^ "\n")
    [`Assoc ["prompt", `String "plan"; "completion", `String "lift"];
     `Assoc ["prompt", `String "猫"; "completion", `String "café"]];
  let pair chosen = { prompt = "plan"; chosen; rejected = "keep" } in
  check_lines dpo_bytes ["a", pair "lift"; "Z", pair "move"]
    ({|{"prompt":"plan","chosen":"move","rejected":"keep"}|} ^ "\n" ^
     {|{"prompt":"plan","chosen":"lift","rejected":"keep"}|} ^ "\n")
    [`Assoc ["prompt", `String "plan"; "chosen", `String "move"; "rejected", `String "keep"];
     `Assoc ["prompt", `String "plan"; "chosen", `String "lift"; "rejected", `String "keep"]]

let case_escapes _ =
  let prompt = String.init 32 Char.chr in
  let completion = "\"\\/🌱" in
  check_lines sft_bytes ["a", { prompt; completion }]
    ({|{"prompt":"\u0000\u0001\u0002\u0003\u0004\u0005\u0006\u0007|} ^
     {|\u0008\u0009\u000a\u000b\u000c\u000d\u000e\u000f|} ^
     {|\u0010\u0011\u0012\u0013\u0014\u0015\u0016\u0017|} ^
     {|\u0018\u0019\u001a\u001b\u001c\u001d\u001e\u001f","completion":"\"\\/🌱"}|} ^ "\n")
    [`Assoc ["prompt", `String prompt; "completion", `String completion]]

let case_invalid_text _ =
  let sft = { prompt = "plan"; completion = "lift" } in
  let dpo = { prompt = "plan"; chosen = "lift"; rejected = "keep" } in
  let check serialize good bad =
    assert_equal (Error Invalid_text) (serialize ["a", good; "b", bad])
  in
  check sft_bytes sft { sft with prompt = "\xff" };
  check sft_bytes sft { sft with completion = "x\xc0\x80" };
  check dpo_bytes dpo { dpo with prompt = "\x80" };
  check dpo_bytes dpo { dpo with chosen = "\xed\xa0\x80" };
  check dpo_bytes dpo { dpo with rejected = "\xf0\x9f" }

let case_byte_limit _ =
  let limit = 67_108_864 in
  let payload = limit - String.length "{\"prompt\":\"\",\"completion\":\"\"}\n" in
  let prompt = String.make (payload / 6) '\000' in
  let padding = String.make (payload mod 6) 'x' in
  let row completion = { prompt; completion } in
  let one completion = sft_bytes ["a", row completion] in
  let check_exact bytes =
    assert_equal limit (String.length bytes);
    assert_equal '\n' bytes.[limit - 1]
  in
  check_exact (Result.get_ok (one padding));
  assert_equal (Error Too_large) (one (padding ^ "x"));
  assert_equal (Error Too_large) (one (padding ^ "\000"));
  assert_equal (Error Too_large)
    (sft_bytes ["a", row ""; "b", { prompt = ""; completion = "" }]);
  (* Two bytes remain for the closing quote and brace, plus one for LF.
     At zero remaining, an invalid scalar still wins over its own width. *)
  assert_equal (Error Invalid_text) (one (padding ^ "abc\xff"));
  assert_equal (Error Too_large) (one (padding ^ "\000\xff"));
  assert_equal (Error Invalid_text)
    (sft_bytes ["a", { prompt = "\xff"; completion = "" }; "b", row "extra"]);
  assert_equal (Error Too_large)
    (dpo_bytes ["a", { prompt; chosen = "extra"; rejected = "\xff" }])

let () =
  run_test_tt_main ("export" >::: [
    "case_sft" >:: case_sft;
    "case_no_calls" >:: case_no_calls;
    "case_duplicate_before_any_call" >:: case_duplicate_before_any_call;
    "case_encoder_errors" >:: case_encoder_errors;
    "case_dpo" >:: case_dpo;
    "case_jsonl" >:: case_jsonl;
    "case_escapes" >:: case_escapes;
    "case_invalid_text" >:: case_invalid_text;
    "case_byte_limit" >:: case_byte_limit;
  ])
