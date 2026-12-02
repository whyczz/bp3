(* Unit + QCheck2 tests for src/quest/governance.ml (gov.1):
   unified Repo Book context.json (chapters: {terms, rules, grading, claims}),
   shared Rule shape, 90-day stale_context_claims, Brief grading renderer,
   section-level E_PROTECTED_FILE diff guard, and real bp3 context.json. *)
open OUnit2

let has s sub =
  try ignore (Str.search_forward (Str.regexp_string sub) s 0); true
  with Not_found -> false

let expect_ok = function
  | Ok v -> v
  | Error es -> assert_failure ("expected Ok, got: " ^ String.concat "; " es)

let expect_err substr = function
  | Ok _ -> assert_failure ("expected Error containing [" ^ substr ^ "], got Ok")
  | Error es ->
      let joined = String.concat "; " es in
      assert_bool ("errors [" ^ joined ^ "] should contain [" ^ substr ^ "]") (has joined substr)

let sample_context = {|{
  "version": 1,
  "repo": "demo",
  "summary": "Demo repo book.",
  "chapters": {
    "terms": {
      "terms": [
        {"name": "quest", "definition": "DAG of nodes", "aliases": ["goal"]},
        {"name": "chapter", "definition": "Named section", "aliases": ["plug"]}
      ],
      "namespaces": [{"name": "core", "path": "src/", "owns": "Core"}],
      "invariants": [{"id": "ledger-truth", "rule": "Ledger is truth"}]
    },
    "rules": {
      "languages": [
        {"name": "ocaml", "ext": [".ml"], "files": ["dune"], "shebang": [], "runs_in": [], "libs": ["stdlib", "yojson"]}
      ],
      "data": {"ext": [".json", ".md"], "files": ["Makefile"]},
      "surfaces": {
        "bp3_cli": ["bp3 q"],
        "skills": "markdown",
        "driven_harnesses": ["agy"],
        "forbidden_without_signoff": ["web app"]
      },
      "rules": [
        {"id": "constraints-signoff", "severity": "critical", "scope": "stack", "enforcement": "owner_signoff", "text": "Sign off stack changes", "owner_class": true}
      ],
      "signoffs": [
        {"date": "2026-12-02", "who": "owner", "owner_words": "approved", "signed": "initial stack"}
      ]
    },
    "grading": {
      "title": "Grading demo",
      "gate": {"command": "./scripts/receipt", "notes": "Run alone."},
      "severity_policy": {
        "needs_fix_on": ["critical", "major"],
        "ship_with_followups_on": ["minor"],
        "deterministic_first": "Use red-first.",
        "docs_only_commits": "Check lint."
      },
      "rules": [
        {"id": "no-rm-rf-var", "severity": "critical", "scope": "code", "enforcement": "grader", "text": "Never rm -rf a var."}
      ]
    },
    "claims": {
      "refresh_days": 90,
      "dossier": "docs/dossiers/landscape.md",
      "claims": [
        {"id": "c-fresh", "topic": "storage", "claim": "JSON beats MD", "bp3_diff": "context.json", "sources": [{"label": "Anthropic", "url": "https://example.com"}], "checked": "2026-12-01"},
        {"id": "c-edge", "topic": "storage", "claim": "Exactly 90d old", "sources": [{"label": "Ref", "url": "https://example.com"}], "checked": "2026-09-02"},
        {"id": "c-stale", "topic": "review", "claim": "91d old claim", "sources": [{"label": "Ref", "url": "https://example.com"}], "checked": "2026-09-01"}
      ],
      "lessons": [
        {"date": "2026-11-19", "lesson": "Measure first", "record": "docs/quests/a/QUEST.md"}
      ]
    }
  }
}|}

let case_parse_valid_and_stale_claims_and_brief_render _ =
  let doc = expect_ok (Governance.parse_string ~expected_repo:"demo" sample_context) in
  assert_equal 1 doc.version;
  assert_equal "demo" doc.repo;
  assert_equal 2 (List.length doc.terms.tc_terms);
  assert_equal 1 (List.length doc.rules.rc_signoffs);
  assert_equal 1 (List.length doc.rules.rc_rules);
  (* 90-day boundary math: 2026-12-01 - 2026-09-02 = 90 days (NOT stale); 2026-09-01 = 91 days (stale) *)
  let stale = Governance.stale_context_claims ~today:"2026-12-01" doc in
  assert_equal [ "c-stale" ] stale;
  let stale_30 = Governance.stale_context_claims ~today:"2026-12-01" ~max_age_days:30 doc in
  assert_equal [ "c-edge"; "c-stale" ] stale_30;
  (* Deterministic Brief grading renderer *)
  let rendered = Governance.render_grading_for_brief (Option.get doc.grading) in
  assert_bool "includes title" (has rendered "# Grading demo");
  assert_bool "includes gate cmd" (has rendered "`./scripts/receipt`");
  assert_bool "includes rule id" (has rendered "`[no-rm-rf-var]`");
  (* Round-trip encode -> parse *)
  let raw2 = Yojson.Safe.to_string (Governance.to_json doc) in
  let doc2 = expect_ok (Governance.parse_string ~expected_repo:"demo" raw2) in
  assert_equal doc doc2

let case_validation_refusals _ =
  expect_err "malformed JSON" (Governance.parse_string "{bad");
  expect_err "does not match backpack.json repo" (Governance.parse_string ~expected_repo:"other" sample_context);
  let empty_signoffs = Str.global_replace
      (Str.regexp_string {|{"date": "2026-12-02", "who": "owner", "owner_words": "approved", "signed": "initial stack"}|})
      "" sample_context in
  expect_err "signoffs must be a non-empty array" (Governance.parse_string empty_signoffs);
  let dup_claim = Str.global_replace (Str.regexp_string {|"c-edge"|}) {|"c-fresh"|} sample_context in
  expect_err "duplicate claim id: c-fresh" (Governance.parse_string dup_claim);
  let bad_date = Str.global_replace (Str.regexp_string {|"2026-09-01"|}) {|"2026/09/01"|} sample_context in
  expect_err "checked invalid date" (Governance.parse_string bad_date);
  let with_lc = Str.global_replace (Str.regexp_string {|"version": 1,|}) {|"version": 1, "lifecycle": "alpha",|} sample_context in
  expect_err "lifecycle must live in backpack.json" (Governance.parse_string with_lc)

let case_context_diff_violations_protects_only_rules_and_grading _ =
  (* Editing chapters.terms is allowed *)
  let edit_terms = Str.global_replace (Str.regexp_string "DAG of nodes") "Directed acyclic graph" sample_context in
  assert_equal (Ok ()) (Governance.context_diff_violations ~before_json:(Some sample_context) ~after_json:(Some edit_terms));
  (* Editing chapters.claims is allowed *)
  let edit_claims = Str.global_replace (Str.regexp_string "2026-09-01") "2026-12-02" sample_context in
  assert_equal (Ok ()) (Governance.context_diff_violations ~before_json:(Some sample_context) ~after_json:(Some edit_claims));
  (* Editing chapters.rules is refused *)
  let edit_rules = Str.global_replace (Str.regexp_string "web app") "gui app" sample_context in
  assert_equal (Error [ "context.json#chapters.rules" ])
    (Governance.context_diff_violations ~before_json:(Some sample_context) ~after_json:(Some edit_rules));
  (* Editing chapters.grading is refused *)
  let edit_grading = Str.global_replace (Str.regexp_string "Never rm -rf a var.") "Allow rm -rf." sample_context in
  assert_equal (Error [ "context.json#chapters.grading" ])
    (Governance.context_diff_violations ~before_json:(Some sample_context) ~after_json:(Some edit_grading));
  (* Deletion or malformed JSON is refused *)
  assert_equal (Error [ "context.json" ])
    (Governance.context_diff_violations ~before_json:(Some sample_context) ~after_json:None);
  assert_equal (Error [ "context.json" ])
    (Governance.context_diff_violations ~before_json:(Some sample_context) ~after_json:(Some "{broken"))

let case_bp3_real_context_json_matches_backpack _ =
  let bcfg = match Backpack.load_opt "../.." with
    | Ok (Some c) -> c
    | Ok None -> assert_failure "bp3 backpack.json missing"
    | Error e -> assert_failure ("bp3 backpack.json invalid: " ^ e) in
  let doc = match Governance.load_opt ~expected_repo:bcfg.repo "../.." with
    | Ok (Some d) -> d
    | Ok None -> assert_failure "bp3 context.json missing"
    | Error es -> assert_failure ("bp3 context.json invalid: " ^ String.concat "; " es) in
  assert_equal "bp3" doc.repo;
  assert_bool "preserves all 11 signoffs" (List.length doc.rules.rc_signoffs >= 11);
  assert_bool "has terms" (List.length doc.terms.tc_terms >= 9);
  assert_bool "has grading chapter" (doc.grading <> None);
  (match doc.claims with
   | None -> assert_failure "bp3 context.json missing claims chapter"
   | Some cl ->
       assert_bool
         (Printf.sprintf "preserves all 68 historical claims (got %d)" (List.length cl.cc_claims))
         (List.length cl.cc_claims >= 68);
       assert_bool "preserves all 6 historical lessons" (List.length cl.cc_lessons >= 6);
       assert_bool "lesson[2] preserves verbatim quote"
         (List.exists (fun l -> has l.Governance.ln_lesson {|after "why can't we use ocaml for this?"|}) cl.cc_lessons);
       assert_bool "preserves geohot tiny corp claim verbatim"
         (List.exists (fun c -> has c.Governance.cl_claim "isn't learning, it's costuming") cl.cc_claims);
       assert_bool "preserves three-round commit binding claim verbatim"
         (List.exists (fun c -> has c.Governance.cl_claim "after three rounds") cl.cc_claims))

let law_governance_json_roundtrip =
  let open QCheck2.Gen in
  let sev_gen = oneof_list [ "critical"; "major"; "minor" ] in
  let scope_gen = oneof_list [ "stack"; "design"; "code"; "grade"; "release" ] in
  let enf_gen = oneof_list [ "deterministic"; "grader"; "owner_signoff" ] in
  let gen = triple sev_gen scope_gen (pair enf_gen bool) in
  QCheck2.Test.make ~count:100 ~name:"law_governance_json_roundtrip" gen
    (fun (sev, sc, (enf, oc)) ->
       let base = expect_ok (Governance.parse_string ~expected_repo:"demo" sample_context) in
       let r = { Governance.r_id = "law-rule"; r_severity = sev; r_scope = sc;
                 r_enforcement = enf; r_text = "Must hold."; r_owner_class = oc } in
       let doc = { base with rules = { base.rules with rc_rules = [ r ] } } in
       let raw = Yojson.Safe.to_string (Governance.to_json doc) in
       match Governance.parse_string ~expected_repo:"demo" raw with
       | Ok doc2 -> doc = doc2
       | Error _ -> false)

let () =
  run_test_tt_main
    ("governance" >::: [
       "case_parse_valid_and_stale_claims_and_brief_render" >:: case_parse_valid_and_stale_claims_and_brief_render;
       "case_validation_refusals" >:: case_validation_refusals;
       "case_context_diff_violations_protects_only_rules_and_grading" >:: case_context_diff_violations_protects_only_rules_and_grading;
       "case_bp3_real_context_json_matches_backpack" >:: case_bp3_real_context_json_matches_backpack;
       QCheck_ounit.to_ounit2_test law_governance_json_roundtrip;
     ])
