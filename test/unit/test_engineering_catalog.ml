open OUnit2
open Engineering_catalog

let exits = {
  id = "exits"; kind = Testing; summary = "Check both exits";
  example = "assert status = 2"; counterexample = "ignore status";
  rationale = "Pipes rely on the exit status"; reference = "CLI contract";
  probe = "What happens on a bad flag?";
}

let limit = { exits with id = "1-limit"; kind = Coding }
let decode = { exits with id = "decode"; summary = "Check field errors" }
let cli = { id = "cli"; version = 2; entries = [ exits; limit ] }
let ocaml = { id = "ocaml"; version = 3; entries = [ decode ] }

let catalog packs =
  match build packs with Ok c -> c | Error msg -> assert_failure msg

let case_catalog_identity _ =
  let original = catalog [ cli; ocaml ] in
  let reordered = catalog [ ocaml; { cli with entries = [ limit; exits ] } ] in
  let edited = { exits with summary = "\u{3000}確認\u{3000}" } in
  let revised = catalog [ { cli with version = 4; entries = [ edited ] }; ocaml ] in
  List.iter (fun c ->
      assert_equal (Some { pack_id = "cli"; version = 2; entry = exits }) (find c "exits");
      assert_equal (Some { pack_id = "cli"; version = 2; entry = limit }) (find c "1-limit"))
    [ original; reordered ];
  assert_equal (Some { pack_id = "cli"; version = 4; entry = edited }) (find revised "exits");
  assert_equal (Some { pack_id = "ocaml"; version = 3; entry = decode }) (find revised "decode")

let case_invalid_packs _ =
  let refuses expected packs =
    match build packs with
    | Ok _ -> assert_failure ("accepted: " ^ expected)
    | Error msg -> assert_equal ~printer:Fun.id expected msg in
  let one entry = { cli with entries = [ entry ] } in
  List.iter (fun id ->
      refuses ("invalid pack id: " ^ id) [ { cli with id } ];
      refuses ("invalid entry id: " ^ id) [ one { exits with id } ])
    [ ""; "-a"; "a-"; "a--b"; "A"; "a_b"; "a b"; "a/b"; "a\n" ];
  refuses "duplicate pack id: cli" [ cli; { ocaml with id = "cli" } ];
  refuses "duplicate entry id: exits" [ { cli with entries = [ exits; exits ] } ];
  refuses "duplicate entry id: exits" [ cli; { ocaml with entries = [ { decode with id = "exits" } ] } ];
  refuses "cli: empty entries" [ { cli with entries = [] } ];
  List.iter (fun version ->
      refuses "cli: nonpositive version" [ { cli with version } ]) [ 0; -1 ];
  List.iter (fun (field, entry) ->
      refuses ("exits: blank " ^ field) [ one entry ])
    [ "summary", { exits with summary = "" };
      "example", { exits with example = " " };
      "counterexample", { exits with counterexample = "\t" };
      "rationale", { exits with rationale = " \n" };
      "reference", { exits with reference = "\r" };
      "probe", { exits with probe = " \t\011\012 " };
      "probe", { exits with probe = "\u{00a0}" };
      "summary", { exits with summary = "\u{2001}\t\u{202f}\u{3000}" } ]

let case_find_missing _ =
  let c = catalog [ cli; ocaml ] in
  List.iter (fun id -> assert_equal None (find c id))
    [ "absent"; "cli"; "Exits"; "exits "; "exit"; "" ]

let limit_row = { pack_id = "cli"; version = 2; entry = limit }
let exits_row = { pack_id = "cli"; version = 2; entry = exits }
let decode_row = { pack_id = "ocaml"; version = 3; entry = decode }
let all_rows = [ limit_row; decode_row; exits_row ]

let case_facet_intersection _ =
  let c = catalog [ ocaml; cli ] in
  let check scope kind rows gaps =
    assert_equal (rows, gaps) (select c ~scope ~kind) in
  check All None all_rows [];
  check All (Some Testing) [ decode_row; exits_row ] [];
  check All (Some Profiling) [] [];
  check (Facets []) None [] [];
  check (Facets [ "cli" ]) None [ limit_row; exits_row ] [];
  check (Facets [ "ocaml" ]) None [ decode_row ] [];
  check (Facets [ "cli"; "ocaml" ]) (Some Testing) [ decode_row; exits_row ] [];
  check (Facets [ "rust"; "CLI" ]) None [] [ "CLI"; "rust" ];
  check (Facets [ "rust"; "cli" ]) (Some Testing) [ exits_row ] [ "rust" ];
  check (Facets [ "rust"; "ocaml"; "cli" ]) (Some Coding) [ limit_row ] [ "ocaml"; "rust" ]

(* A caller explains hits from provenance and the explicit filters alone. *)
let explained c scope kind =
  let rows, gaps = select c ~scope ~kind in
  let reason row =
    let facet = match scope with All -> None | Facets _ -> Some row.pack_id in
    let subject = Option.map (fun _ -> row.entry.kind) kind in
    row.entry.id, row.pack_id, row.version, facet, subject in
  List.map reason rows, gaps

let law_selection_order _ =
  let facets = [ "rust"; "cli"; "ocaml"; "go" ] in
  let queries = [ facets; List.rev facets; facets @ facets ] in
  List.iter (fun c ->
      let unrestricted = [ "1-limit", "cli", 2, None, None;
                           "decode", "ocaml", 3, None, None;
                           "exits", "cli", 2, None, None ] in
      let testing = [ "decode", "ocaml", 3, None, Some Testing;
                      "exits", "cli", 2, None, Some Testing ] in
      assert_equal (unrestricted, []) (explained c All None);
      assert_equal (testing, []) (explained c All (Some Testing));
      List.iter (fun request ->
          let scope = Facets request in
          let gaps = [ "go"; "rust" ] in
          assert_equal (all_rows, gaps) (select c ~scope ~kind:None);
          assert_equal ([ "1-limit", "cli", 2, Some "cli", None;
                          "decode", "ocaml", 3, Some "ocaml", None;
                          "exits", "cli", 2, Some "cli", None ], gaps)
            (explained c scope None);
          assert_equal ([ "decode", "ocaml", 3, Some "ocaml", Some Testing;
                          "exits", "cli", 2, Some "cli", Some Testing ], gaps)
            (explained c scope (Some Testing))) queries)
    [ catalog [ cli; ocaml ]; catalog [ ocaml; { cli with entries = List.rev cli.entries } ] ]

let case_detail_outside_scope _ =
  let c = catalog [ ocaml; cli ] in
  let rows, _ = select c ~scope:All ~kind:None in
  assert_equal ([], [ "ocaml" ]) (select c ~scope:(Facets [ "ocaml" ]) ~kind:(Some Coding));
  assert_equal [ "cli", 2; "ocaml", 3 ] (inventory c);
  List.iter (fun row -> assert_equal (Some row) (find c row.entry.id)) rows;
  assert_equal (all_rows, []) (select c ~scope:All ~kind:None)

let builtin_entry c id =
  match find c id with Some row -> row.entry | None -> assert_failure ("missing " ^ id)

let case_builtin_inventory _ =
  let c = catalog builtins in
  assert_equal [ "cli", 1; "ocaml", 1 ] (inventory c);
  let rows, gaps = select c ~scope:All ~kind:None in
  assert_equal [] gaps;
  assert_equal
    [ "cli", 1, "cli-exits", Testing; "cli", 1, "cli-layout", Reference;
      "cli", 1, "cli-limit", Coding; "cli", 1, "cli-scan", Profiling;
      "ocaml", 1, "ocaml-alloc", Profiling; "ocaml", 1, "ocaml-decode", Testing;
      "ocaml", 1, "ocaml-layout", Reference; "ocaml", 1, "ocaml-names", Coding ]
    (List.map (fun r -> r.pack_id, r.version, r.entry.id, r.entry.kind) rows)

let contains text part =
  match Str.search_forward (Str.regexp_string part) text 0 with
  | _ -> ()
  | exception Not_found -> assert_failure (Printf.sprintf "%S lacks %S" text part)

let case_opposing_examples _ =
  let c = catalog builtins in
  let check (id, example, counterexample, rationale, probe) =
    let e = builtin_entry c id in
    assert_bool id (e.example <> e.counterexample);
    contains e.example example;
    contains e.counterexample counterexample;
    contains e.rationale rationale;
    contains e.probe probe in
  List.iter check
    [ "cli-layout", "parser library", "argv", "help", "alias";
      "cli-limit", "1..100", "clamp", "typo", "101";
      "cli-exits", "exit 2", "exit 0", "pipeline", "stdout";
      "cli-scan", "rows scanned", "ten results", "full scan", "writer";
      "ocaml-layout", "shared decoder", "separate decoders", "missing", "default";
      "ocaml-names", "list_pending ~limit", "process_data config", "dependency", "caller";
      "ocaml-decode", "and+", "let*", "both errors", "field";
      "ocaml-alloc", "peak live", "latency alone", "retained", "batch" ]

let case_advisory_detail _ =
  let c = catalog builtins in
  let { pack_id; version; entry } = Option.get (find c "ocaml-layout") in
  let { id; kind; summary; example; counterexample; rationale; reference; probe } = entry in
  assert_equal ("ocaml", 1, "ocaml-layout", Reference) (pack_id, version, id, kind);
  contains summary "semantics";
  contains example "Json_decode";
  contains counterexample "inherit";
  contains rationale "policy";
  contains reference "json_decode.ml";
  contains probe "default"

let case_builtin_selection _ =
  let c = catalog builtins in
  let hits facets kind =
    let rows, gaps = select c ~scope:(Facets facets) ~kind in
    List.map (fun r -> r.entry.id) rows, gaps in
  assert_equal ([ "cli-exits"; "ocaml-decode" ], []) (hits [ "cli"; "ocaml" ] (Some Testing));
  assert_equal ([ "cli-exits" ], [ "rust" ]) (hits [ "cli"; "rust" ] (Some Testing));
  let expected = [ "cli-exits"; "cli-layout"; "cli-limit"; "cli-scan" ], [] in
  assert_equal expected (hits [ "cli" ] None);
  assert_equal Reference (builtin_entry c "ocaml-layout").kind;
  assert_equal None (find c "absent");
  assert_equal expected (hits [ "cli" ] None)

let () =
  run_test_tt_main
    ("engineering_catalog" >::: [
       "case_catalog_identity" >:: case_catalog_identity;
       "case_invalid_packs" >:: case_invalid_packs;
       "case_find_missing" >:: case_find_missing;
       "case_facet_intersection" >:: case_facet_intersection;
       "law_selection_order" >:: law_selection_order;
       "case_detail_outside_scope" >:: case_detail_outside_scope;
       "case_builtin_inventory" >:: case_builtin_inventory;
       "case_opposing_examples" >:: case_opposing_examples;
       "case_advisory_detail" >:: case_advisory_detail;
       "case_builtin_selection" >:: case_builtin_selection;
     ])
