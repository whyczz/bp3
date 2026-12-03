(* Unit + QCheck2 tests for src/quest/syntax.ml and src/quest/json_decode.ml (craft.1):
   Applicative error accumulation, strict_object unknown/duplicate key rejection,
   monadic Result/Option binding operators, and QCheck2 error-accumulation laws. *)
open OUnit2

let has s sub =
  try ignore (Str.search_forward (Str.regexp_string sub) s 0); true
  with Not_found -> false

let case_syntax_result_and_option_pipelines _ =
  let open Syntax.Result_syntax in
  let ok_pipe =
    let* a = Ok 2 in
    let* b = Ok (a + 3) in
    let+ c = Ok (b * 4) in
    c in
  assert_equal (Ok 20) ok_pipe;
  let err_pipe =
    let* a = Ok 2 in
    let* _ = Error "boom" in
    Ok (a + 1) in
  assert_equal (Error "boom") err_pipe;
  let acc =
    let+ _a = Error [ "e1" ]
    and+ _b = Error [ "e2"; "e3" ] in
    () in
  assert_equal (Error [ "e1"; "e2"; "e3" ]) acc;
  let open Syntax.Option_syntax in
  let opt =
    let* x = Some 3 in
    let+ y = Some 4 and+ z = Some 5 in
    x + y + z in
  assert_equal (Some 12) opt

let case_json_decode_accumulates_all_field_errors _ =
  let open Json_decode in
  let dec =
    strict_object ~scope:"item" ~allowed:[ "name"; "count"; "tag" ]
      (let+ name = field ~scope:"item" "name" (non_empty_string ~field:"item.name")
       and+ count = field ~scope:"item" "count" (int ~field:"item.count")
       and+ tag = opt_field "tag" (one_of_strings ~field:"item.tag" ~valid:[ "a"; "b" ]) in
       (name, count, tag)) in
  assert_equal (Ok ("x", 3, Some "a"))
    (run_string dec {|{"name":" x ","count":3,"tag":"a"}|});
  assert_equal (Ok ("x", 3, None))
    (run_string dec {|{"name":"x","count":3}|});
  match run_string dec {|{"name":"  ","count":"bad","tag":"z","extra":1}|} with
  | Ok _ -> assert_failure "expected Error"
  | Error es ->
      let joined = String.concat "; " es in
      assert_bool "unknown key" (has joined "unknown key item.extra");
      assert_bool "empty name" (has joined "item.name must be a non-empty string");
      assert_bool "bad int" (has joined "item.count must be an integer");
      assert_bool "bad enum" (has joined "item.tag invalid: z");
      assert_equal ~printer:string_of_int 4 (List.length es)

let case_json_decode_dup_keys_and_unique_items _ =
  let open Json_decode in
  let dec =
    strict_object ~scope:"box" ~allowed:[ "ids" ]
      (let* xs = field ~scope:"box" "ids" (non_empty_list ~field:"box.ids" (fun _ -> non_empty_string ~field:"id")) in
       fun _ -> check_unique ~kind:"id" Fun.id xs) in
  assert_equal (Ok [ "a"; "b" ]) (run_string dec {|{"ids":["a","b"]}|});
  (match run_string dec {|{"ids":["a","a"]}|} with
   | Error [ msg ] -> assert_bool "dup id" (has msg "duplicate id: a")
   | _ -> assert_failure "expected duplicate id error");
  (match run_string dec {|{"ids":["a"],"ids":["b"]}|} with
   | Error es -> assert_bool "dup key" (has (String.concat "; " es) "duplicate key box.ids")
   | Ok _ -> assert_failure "expected duplicate key error")

let case_shared_field_combinators _ =
  let open Json_decode in
  let dec =
    let+ title = req_non_empty_string ~scope:"doc" "title"
    and+ tags = string_list_field ~allow_empty:true "tags"
    and+ req_items =
      string_list_field ~missing:"items must be a non-empty array of strings"
        ~allow_empty:false "items" in
    (title, tags, req_items) in
  assert_equal (Ok ("hello", [], [ "a"; "b" ]))
    (run_string dec {|{"title":" hello ","items":["a"," b "]}|});
  match run_string dec {|{"title":"  ","tags":"bad"}|} with
  | Ok _ -> assert_failure "expected Error"
  | Error es ->
      let joined = String.concat "; " es in
      assert_bool "req_non_empty_string" (has joined "doc.title must be a non-empty string");
      assert_bool "tags type" (has joined "tags must be an array of strings");
      assert_bool "items custom missing" (has joined "items must be a non-empty array of strings");
      assert_equal ~printer:string_of_int 3 (List.length es)

let law_applicative_accumulates_exact_error_count =
  let gen = QCheck2.Gen.(quad bool bool bool bool) in
  let open Json_decode in
  QCheck2.Test.make ~count:150 ~name:"law_applicative_accumulates_exact_error_count"
    gen
    (fun (ok1, ok2, ok3, ok4) ->
       let j =
         `Assoc [
           ("a", if ok1 then `String "ok" else `Int 1);
           ("b", if ok2 then `Int 2 else `String "bad");
           ("c", if ok3 then `Bool true else `String "no");
           ("d", if ok4 then `String "x" else `String "   ");
         ] in
       let dec =
         let+ a = field "a" (string ~field:"a")
         and+ b = field "b" (int ~field:"b")
         and+ c = field "c" (bool ~field:"c")
         and+ d = field "d" (non_empty_string ~field:"d") in
         (a, b, c, d) in
       let bad_count = List.length (List.filter not [ ok1; ok2; ok3; ok4 ]) in
       match run dec j with
       | Ok _ -> bad_count = 0
       | Error es -> List.length es = bad_count)

let () =
  run_test_tt_main
    ("json_decode" >::: [
       "case_syntax_result_and_option_pipelines" >:: case_syntax_result_and_option_pipelines;
       "case_json_decode_accumulates_all_field_errors" >:: case_json_decode_accumulates_all_field_errors;
       "case_json_decode_dup_keys_and_unique_items" >:: case_json_decode_dup_keys_and_unique_items;
       "case_shared_field_combinators" >:: case_shared_field_combinators;
       QCheck_ounit.to_ounit2_test law_applicative_accumulates_exact_error_count;
     ])
