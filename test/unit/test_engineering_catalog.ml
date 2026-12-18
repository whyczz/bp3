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

let () =
  run_test_tt_main
    ("engineering_catalog" >::: [
       "case_catalog_identity" >:: case_catalog_identity;
       "case_invalid_packs" >:: case_invalid_packs;
       "case_find_missing" >:: case_find_missing;
     ])
