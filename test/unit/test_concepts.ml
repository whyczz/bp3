(* Unit tests for src/quest/concepts.ml (concepts.1):
   schema v1 parsing, duplicate detection, forbidden lifecycle key,
   repo cross-check against backpack.json, and real bp3 docs/concepts.json. *)
open OUnit2

let has s sub =
  try ignore (Str.search_forward (Str.regexp_string sub) s 0); true
  with Not_found -> false

let expect_ok = function
  | Ok v -> v
  | Error es -> assert_failure ("expected Ok, got: " ^ String.concat "; " es)

let expect_err substr = function
  | Ok _ -> assert_failure ("expected Error containing " ^ substr ^ ", got Ok")
  | Error es ->
      let joined = String.concat "; " es in
      assert_bool ("errors [" ^ joined ^ "] should contain [" ^ substr ^ "]") (has joined substr)

let sample_valid = {|{
  "version": 1,
  "repo": "demo",
  "summary": "Demo repo vocabulary.",
  "terms": [
    {"name": "quest", "definition": "DAG of nodes", "code_ref": "src/store.ml", "aliases": ["goal"]},
    {"name": "node", "definition": "Unit of work"}
  ],
  "namespaces": [
    {"name": "core", "path": "src/core/", "owns": "Core engine"}
  ],
  "invariants": [
    {"id": "ledger-truth", "rule": "Ledger is append-only.", "enforced_by": "src/store.ml"}
  ]
}|}

let case_parse_valid_and_to_json_roundtrip _ =
  let doc = expect_ok (Concepts.parse_string ~expected_repo:"demo" sample_valid) in
  assert_equal 1 doc.version;
  assert_equal "demo" doc.repo;
  assert_equal 2 (List.length doc.terms);
  assert_equal 1 (List.length doc.namespaces);
  assert_equal 1 (List.length doc.invariants);
  let raw = Yojson.Safe.to_string (Concepts.to_json doc) in
  let doc2 = expect_ok (Concepts.parse_string ~expected_repo:"demo" raw) in
  assert_equal doc doc2

let case_bp3_real_concepts_and_backpack_agree _ =
  let bcfg =
    match Backpack.load_opt "../.." with
    | Ok (Some c) -> c
    | Ok None -> assert_failure "bp3 backpack.json missing"
    | Error e -> assert_failure ("bp3 backpack.json invalid: " ^ e) in
  let (repo, terms, namespaces, invariants) =
    match Governance.load_opt ~expected_repo:bcfg.repo "../.." with
    | Ok (Some g) -> (g.repo, g.terms.tc_terms, g.terms.tc_namespaces, g.terms.tc_invariants)
    | Ok None ->
        (match Concepts.load_opt ~expected_repo:bcfg.repo "../.." with
         | Ok (Some d) -> (d.repo, d.terms, d.namespaces, d.invariants)
         | Ok None -> assert_failure "bp3 context.json and docs/concepts.json both missing"
         | Error es -> assert_failure ("bp3 docs/concepts.json invalid: " ^ String.concat "; " es))
    | Error es -> assert_failure ("bp3 context.json invalid: " ^ String.concat "; " es) in
  assert_equal "bp3" repo;
  assert_bool "has canonical terms" (List.length terms >= 5);
  assert_bool "has namespaces" (List.length namespaces >= 4);
  assert_bool "has invariants" (List.length invariants >= 3)

let case_validation_refusals _ =
  expect_err "malformed JSON" (Concepts.parse_string "{broken");
  expect_err "root must be a JSON object" (Concepts.parse_string "[]");
  expect_err "unsupported version 2" (Concepts.parse_string {|{"version":2,"repo":"r","summary":"s","terms":[{"name":"a","definition":"b"}]}|});
  expect_err "lifecycle must live in backpack.json" (Concepts.parse_string {|{"version":1,"repo":"r","lifecycle":"alpha","summary":"s","terms":[{"name":"a","definition":"b"}]}|});
  expect_err "lifecycle_note must live in backpack.json" (Concepts.parse_string {|{"version":1,"repo":"r","lifecycle_note":"x","summary":"s","terms":[{"name":"a","definition":"b"}]}|});
  expect_err "unknown key extra" (Concepts.parse_string {|{"version":1,"repo":"r","extra":1,"summary":"s","terms":[{"name":"a","definition":"b"}]}|});
  expect_err "does not match backpack.json repo" (Concepts.parse_string ~expected_repo:"bp3" {|{"version":1,"repo":"other","summary":"s","terms":[{"name":"a","definition":"b"}]}|});
  expect_err "terms must be a non-empty array" (Concepts.parse_string {|{"version":1,"repo":"r","summary":"s","terms":[]}|});
  expect_err "duplicate term name: q" (Concepts.parse_string {|{"version":1,"repo":"r","summary":"s","terms":[{"name":"q","definition":"a"},{"name":"q","definition":"b"}]}|});
  expect_err "duplicate namespace name: ns" (Concepts.parse_string {|{"version":1,"repo":"r","summary":"s","terms":[{"name":"q","definition":"a"}],"namespaces":[{"name":"ns","path":"a","owns":"x"},{"name":"ns","path":"b","owns":"y"}]}|});
  expect_err "duplicate invariant id: inv-1" (Concepts.parse_string {|{"version":1,"repo":"r","summary":"s","terms":[{"name":"q","definition":"a"}],"invariants":[{"id":"inv-1","rule":"r1"},{"id":"inv-1","rule":"r2"}]}|});
  expect_err "not a valid slug" (Concepts.parse_string {|{"version":1,"repo":"r","summary":"s","terms":[{"name":"q","definition":"a"}],"invariants":[{"id":"Bad_ID","rule":"r1"}]}|})

let () =
  run_test_tt_main
    ("concepts" >::: [
       "case_parse_valid_and_to_json_roundtrip" >:: case_parse_valid_and_to_json_roundtrip;
       "case_bp3_real_concepts_and_backpack_agree" >:: case_bp3_real_concepts_and_backpack_agree;
       "case_validation_refusals" >:: case_validation_refusals;
     ])
