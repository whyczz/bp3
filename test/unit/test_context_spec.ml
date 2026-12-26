(* Unit + QCheck2 tests for src/quest/context_spec.ml (gov.1, rename.1):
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
    },
    "craft": {
      "rules": [
        {
          "id": "craft.applicative-json",
          "scope": "data",
          "when": "Decoding JSON specs",
          "prefer": "Applicative Json_decode",
          "avoid": "Mutable errs refs",
          "severity": "major",
          "enforcement": "grader",
          "example": "strict_object ~scope ~allowed ..."
        }
      ]
    }
  }
}|}

let case_parse_valid_and_stale_claims_and_brief_render _ =
  let doc = expect_ok (Context_spec.parse_string ~expected_repo:"demo" sample_context) in
  assert_equal 1 doc.version;
  assert_equal "demo" doc.repo;
  assert_equal 2 (List.length doc.terms.tc_terms);
  assert_equal 1 (List.length doc.rules.rc_signoffs);
  assert_equal 1 (List.length doc.rules.rc_rules);
  (* 90-day boundary math: 2026-12-01 - 2026-09-02 = 90 days (NOT stale); 2026-09-01 = 91 days (stale) *)
  let stale = Context_spec.stale_context_claims ~today:"2026-12-01" doc in
  assert_equal [ "c-stale" ] stale;
  let stale_30 = Context_spec.stale_context_claims ~today:"2026-12-01" ~max_age_days:30 doc in
  assert_equal [ "c-edge"; "c-stale" ] stale_30;
  (* Deterministic Brief grading renderer *)
  let gc = Option.get doc.grading in
  let rendered = Context_spec.render_grading_for_brief gc in
  assert_bool "includes title" (has rendered "# Grading demo");
  assert_bool "includes gate cmd" (has rendered "`./scripts/receipt`");
  assert_bool "includes rule id" (has rendered "`[no-rm-rf-var]`");
  (* Ticket #95: effective_gate_command + render_grading_for_brief script-presence gating *)
  let bp3_style_gc = {
    gc with
    gc_gate_command = "./scripts/receipt";
    gc_gate_notes = "Run from desk alone (runs make check-full and scripts/red-first).";
    gc_deterministic_first = "scripts/red-first proves changed tests fail on parent code.";
  } in
  assert_equal (Some "./scripts/receipt")
    (Context_spec.effective_gate_command ~has_receipt:true ~has_red_first:true bp3_style_gc);
  assert_equal (Some "make check-full")
    (Context_spec.effective_gate_command ~gate_override:"  make check-full  "
       ~has_receipt:false ~has_red_first:false bp3_style_gc);
  assert_equal None
    (Context_spec.effective_gate_command ~gate_override:"   "
       ~has_receipt:false ~has_red_first:false bp3_style_gc);
  assert_equal None
    (Context_spec.effective_gate_command ~has_receipt:false ~has_red_first:false bp3_style_gc);
  assert_equal (Some "./scripts/receipt")
    (Context_spec.effective_gate_command ~gate_override:"./scripts/receipt"
       ~has_receipt:false ~has_red_first:false bp3_style_gc);
  let rendered_host =
    Context_spec.render_grading_for_brief ~gate_override:"make check-full"
      ~has_receipt:false ~has_red_first:false bp3_style_gc in
  assert_bool "host substitutes gate_override" (has rendered_host "- Command: `make check-full`");
  assert_bool "host omits scripts/receipt" (not (has rendered_host "scripts/receipt"));
  assert_bool "host omits scripts/red-first" (not (has rendered_host "scripts/red-first"));
  assert_bool "host omits absent-script gate_notes" (not (has rendered_host "Run from desk alone"));
  assert_bool "host omits absent-script deterministic_first" (not (has rendered_host "Deterministic first:"));
  let rendered_blank =
    Context_spec.render_grading_for_brief ~gate_override:"  \t "
      ~has_receipt:false ~has_red_first:false bp3_style_gc in
  assert_bool "blank gate_override uses generic test gate fallback"
    (has rendered_blank "- Run the repo's documented test gate.");
  assert_bool "blank gate_override omits scripts/receipt" (not (has rendered_blank "scripts/receipt"));
  let rendered_partial_rf =
    Context_spec.render_grading_for_brief ~gate_override:"make check-full"
      ~has_receipt:false ~has_red_first:true bp3_style_gc in
  assert_bool "partial red-first only substitutes command" (has rendered_partial_rf "- Command: `make check-full`");
  assert_bool "partial red-first retains red-first deterministic_first"
    (has rendered_partial_rf "Deterministic first: scripts/red-first proves");
  let rendered_partial_rec =
    Context_spec.render_grading_for_brief ~gate_override:"make check-full"
      ~has_receipt:true ~has_red_first:false bp3_style_gc in
  assert_bool "partial receipt only retains ./scripts/receipt" (has rendered_partial_rec "- Command: `./scripts/receipt`");
  assert_bool "partial receipt only drops red-first lines" (not (has rendered_partial_rec "scripts/red-first"));
  (* Deterministic Brief craft renderer *)
  let craft_ch = Option.get doc.craft in
  assert_equal 1 (List.length craft_ch.crc_rules);
  let craft_rendered = Context_spec.render_craft_for_brief craft_ch in
  assert_bool "includes craft rule id" (has craft_rendered "`[craft.applicative-json]`");
  assert_bool "includes prefer" (has craft_rendered "Prefer: Applicative Json_decode");
  assert_bool "includes example" (has craft_rendered "Example: strict_object");
  (* Round-trip encode -> parse *)
  let raw2 = Yojson.Safe.to_string (Context_spec.to_json doc) in
  let doc2 = expect_ok (Context_spec.parse_string ~expected_repo:"demo" raw2) in
  assert_equal doc doc2

let case_validation_refusals _ =
  expect_err "malformed JSON" (Context_spec.parse_string "{bad");
  expect_err "does not match backpack.json repo" (Context_spec.parse_string ~expected_repo:"other" sample_context);
  let empty_signoffs = Str.global_replace
      (Str.regexp_string {|{"date": "2026-12-02", "who": "owner", "owner_words": "approved", "signed": "initial stack"}|})
      "" sample_context in
  expect_err "signoffs must be a non-empty array" (Context_spec.parse_string empty_signoffs);
  let dup_claim = Str.global_replace (Str.regexp_string {|"c-edge"|}) {|"c-fresh"|} sample_context in
  expect_err "duplicate claim id: c-fresh" (Context_spec.parse_string dup_claim);
  let bad_date = Str.global_replace (Str.regexp_string {|"2026-09-01"|}) {|"2026/09/01"|} sample_context in
  expect_err "checked invalid date" (Context_spec.parse_string bad_date);
  let with_lc = Str.global_replace (Str.regexp_string {|"version": 1,|}) {|"version": 1, "lifecycle": "alpha",|} sample_context in
  expect_err "lifecycle must live in backpack.json" (Context_spec.parse_string with_lc);
  (* Craft chapter validation: tests scope accepted, bad scope rejected, unknown key, namespace collision with grading *)
  let tests_scope = Str.global_replace (Str.regexp_string {|"scope": "data"|}) {|"scope": "tests"|} sample_context in
  let doc_tests = expect_ok (Context_spec.parse_string ~expected_repo:"demo" tests_scope) in
  assert_equal "tests" (List.hd (Option.get doc_tests.craft).crc_rules).cr_scope;
  let bad_scope = Str.global_replace (Str.regexp_string {|"scope": "data"|}) {|"scope": "bogus"|} sample_context in
  expect_err "scope invalid: bogus" (Context_spec.parse_string bad_scope);
  let bad_key = Str.global_replace (Str.regexp_string {|"avoid": "Mutable errs refs"|}) {|"avoid": "Mutable errs refs", "extra": 1|} sample_context in
  expect_err "unknown key chapters.craft.rules[0].extra" (Context_spec.parse_string bad_key);
  let colliding = Str.global_replace (Str.regexp_string {|"craft.applicative-json"|}) {|"no-rm-rf-var"|} sample_context in
  expect_err "collides with rules/grading rule id: no-rm-rf-var" (Context_spec.parse_string colliding)

let case_context_diff_violations_protects_only_rules_and_grading _ =
  (* Editing chapters.terms is allowed *)
  let edit_terms = Str.global_replace (Str.regexp_string "DAG of nodes") "Directed acyclic graph" sample_context in
  assert_equal (Ok ()) (Context_spec.context_diff_violations ~before_json:(Some sample_context) ~after_json:(Some edit_terms));
  (* Editing chapters.claims is allowed *)
  let edit_claims = Str.global_replace (Str.regexp_string "2026-09-01") "2026-12-02" sample_context in
  assert_equal (Ok ()) (Context_spec.context_diff_violations ~before_json:(Some sample_context) ~after_json:(Some edit_claims));
  (* Editing chapters.rules is refused *)
  let edit_rules = Str.global_replace (Str.regexp_string "web app") "gui app" sample_context in
  assert_equal (Error [ "context.json#chapters.rules" ])
    (Context_spec.context_diff_violations ~before_json:(Some sample_context) ~after_json:(Some edit_rules));
  (* Editing chapters.grading is refused *)
  let edit_grading = Str.global_replace (Str.regexp_string "Never rm -rf a var.") "Allow rm -rf." sample_context in
  assert_equal (Error [ "context.json#chapters.grading" ])
    (Context_spec.context_diff_violations ~before_json:(Some sample_context) ~after_json:(Some edit_grading));
  (* Editing chapters.craft is refused *)
  let edit_craft = Str.global_replace (Str.regexp_string "Mutable errs refs") "Allow refs" sample_context in
  assert_equal (Error [ "context.json#chapters.craft" ])
    (Context_spec.context_diff_violations ~before_json:(Some sample_context) ~after_json:(Some edit_craft));
  (* Deletion or malformed JSON is refused *)
  assert_equal (Error [ "context.json" ])
    (Context_spec.context_diff_violations ~before_json:(Some sample_context) ~after_json:None);
  assert_equal (Error [ "context.json" ])
    (Context_spec.context_diff_violations ~before_json:(Some sample_context) ~after_json:(Some "{broken"))

let case_bp3_real_context_json_matches_backpack _ =
  let bcfg = match Backpack.load_opt "../.." with
    | Ok (Some c) -> c
    | Ok None -> assert_failure "bp3 backpack.json missing"
    | Error e -> assert_failure ("bp3 backpack.json invalid: " ^ e) in
  let doc = match Context_spec.load_opt ~expected_repo:bcfg.repo "../.." with
    | Ok (Some d) -> d
    | Ok None -> assert_failure "bp3 context.json missing"
    | Error es -> assert_failure ("bp3 context.json invalid: " ^ String.concat "; " es) in
  assert_equal "bp3" doc.repo;
  assert_bool "preserves all 12 signoffs" (List.length doc.rules.rc_signoffs >= 12);
  assert_bool "signs bp3 red-ink CLI surface"
    (List.mem "bp3 red-ink" doc.rules.rc_surfaces_cli);
  assert_bool "signs bp3 tool CLI surface"
    (List.mem "bp3 tool" doc.rules.rc_surfaces_cli);
  assert_bool "has bp3_red_ink namespace"
    (List.exists (fun (ns : Concepts.namespace) -> ns.ns_name = "bp3_red_ink") doc.terms.tc_namespaces);
  assert_bool "has bp3_tool namespace"
    (List.exists (fun (ns : Concepts.namespace) -> ns.ns_name = "bp3_tool") doc.terms.tc_namespaces);
  assert_bool "has domain and llm-tool terms"
    (List.exists (fun (t : Concepts.term) -> t.t_name = "domain") doc.terms.tc_terms
     && List.exists (fun (t : Concepts.term) -> t.t_name = "llm-tool") doc.terms.tc_terms);
  assert_bool "has terms" (List.length doc.terms.tc_terms >= 9);
  assert_bool "has grading chapter" (doc.grading <> None);
  (match doc.craft with
   | None -> assert_failure "bp3 context.json missing craft chapter"
   | Some cr ->
       assert_bool
         (Printf.sprintf "has at least 9 craft rules (got %d)" (List.length cr.crc_rules))
         (List.length cr.crc_rules >= 9);
       assert_bool "has applicative json rule"
         (List.exists (fun (r : Context_spec.craft_rule) -> r.cr_id = "craft.applicative-json-decode") cr.crc_rules);
       assert_bool "has challenge-stale-constraints design craft rule"
         (List.exists (fun (r : Context_spec.craft_rule) ->
            r.cr_id = "craft.challenge-stale-constraints" && r.cr_scope = "design") cr.crc_rules);
       assert_bool "has simple-made-easy-density design craft rule"
         (List.exists (fun (r : Context_spec.craft_rule) ->
            r.cr_id = "craft.simple-made-easy-density" && r.cr_scope = "design") cr.crc_rules);
       assert_bool "has familiar-mental-models design craft rule"
         (List.exists (fun (r : Context_spec.craft_rule) ->
            r.cr_id = "craft.familiar-mental-models"
            && r.cr_scope = "design"
            && r.cr_severity = "minor"
            && r.cr_enforcement = "design") cr.crc_rules);
       assert_bool "has explicit-over-implicit design craft rule"
         (List.exists (fun (r : Context_spec.craft_rule) ->
            r.cr_id = "craft.explicit-over-implicit"
            && r.cr_scope = "design"
            && r.cr_severity = "major"
            && r.cr_enforcement = "design") cr.crc_rules);
       assert_bool "has in-process-unit-tests grader craft rule"
         (List.exists (fun (r : Context_spec.craft_rule) ->
            r.cr_id = "craft.in-process-unit-tests"
            && r.cr_scope = "tests"
            && r.cr_severity = "major"
            && r.cr_enforcement = "grader") cr.crc_rules);
       let ctx_raw =
         let ic = open_in "../../context.json" in
         Fun.protect ~finally:(fun () -> close_in ic)
           (fun () -> really_input_string ic (in_channel_length ic)) in
       let craft_brief =
         Brief.render ~role:Backpack.Craft
           { Brief.quest = "q1"; node = "n1"; cycle = 1;
             commit = "abc1234def5678abc1234def5678abc1234def56";
             quest_json = None; context_json = Some ctx_raw;
             gate = None; has_receipt = true; has_red_first = true;
             lifecycle = None; lifecycle_note = None; blast_radius = None;
             docs = [ "context.json" ]; prev = None; resume_baseline = None; others = []; skip_verify = None } in
       assert_bool "Brief.render ~role:Craft includes craft.in-process-unit-tests"
         (has craft_brief "craft.in-process-unit-tests"));
  (match doc.claims with
   | None -> assert_failure "bp3 context.json missing claims chapter"
   | Some cl ->
       assert_bool
         (Printf.sprintf "preserves all 69 claims including Hickey (got %d)" (List.length cl.cc_claims))
         (List.length cl.cc_claims >= 69);
       assert_bool "includes Rich Hickey Simple Made Easy claim"
         (List.exists (fun c -> c.Context_spec.cl_id = "engineering-canon.hickey-simple-made-easy") cl.cc_claims);
       assert_bool "preserves all 6 historical lessons" (List.length cl.cc_lessons >= 6);
       assert_bool "lesson[2] preserves verbatim quote"
         (List.exists (fun l -> has l.Context_spec.ln_lesson {|after "why can't we use ocaml for this?"|}) cl.cc_lessons);
       assert_bool "preserves geohot tiny corp claim verbatim"
         (List.exists (fun c -> has c.Context_spec.cl_claim "isn't learning, it's costuming") cl.cc_claims);
       assert_bool "preserves three-round commit binding claim verbatim"
         (List.exists (fun c -> has c.Context_spec.cl_claim "after three rounds") cl.cc_claims))

let case_applicative_multi_error_accumulation _ =
  let bad_multi = {|{
    "version": 99,
    "repo": "bad repo!",
    "summary": "",
    "chapters": {
      "terms": { "terms": [ { "name": "", "definition": "" } ] },
      "rules": {
        "rules": [ { "id": "r1", "severity": "bogus", "scope": "nope", "enforcement": "magic", "text": "" } ],
        "signoffs": []
      },
      "grading": {
        "title": "",
        "gate": "not-an-object",
        "severity_policy": "not-an-object",
        "rules": [ { "id": "g1", "severity": "bad", "scope": "nope", "enforcement": "nope", "text": "" } ]
      },
      "craft": {
        "rules": [
          { "id": "craft.bad", "scope": "ocaml", "when": "", "prefer": "x", "avoid": "", "severity": "bogus", "enforcement": "nope" }
        ]
      }
    }
  }|} in
  (match Context_spec.parse_string bad_multi with
   | Ok _ -> assert_failure "expected multi-error Error, got Ok"
   | Error errs ->
       let check sub =
         assert_bool
           (Printf.sprintf "expected %S in [%s]" sub (String.concat "; " errs))
           (List.exists (fun e -> has e sub) errs) in
       check "unsupported version 99";
       check "summary must be a non-empty string";
       check "chapters.terms: terms[0].name must be a non-empty string";
       check "chapters.rules.rules[0].severity invalid: bogus";
       check "chapters.grading.gate must be an object";
       check "chapters.craft.rules[0].when must be a non-empty string";
       check "chapters.craft.rules[0].severity invalid: bogus");
  let dup_craft =
    Str.global_replace
      (Str.regexp_string {|"craft": {
      "rules": [|})
      {|"craft": {
      "rules": [
        { "id": "craft.dup", "scope": "data", "when": "w", "prefer": "p", "avoid": "a", "severity": "major", "enforcement": "grader" },
        { "id": "craft.dup", "scope": "data", "when": "w2", "prefer": "p2", "avoid": "a2", "severity": "minor", "enforcement": "grader" },|}
      sample_context in
  expect_err "duplicate craft rule id: craft.dup" (Context_spec.parse_string dup_craft)

let case_default_for_domains_scaffold _ =
  assert_equal None (Context_spec.default_for_domains ~repo:"demo" ~today:"2026-12-12" []);
  let check_roundtrip ~repo domains ~want_invs =
    match Context_spec.default_for_domains ~repo ~today:"2026-12-12" domains with
    | None -> assert_failure "expected Some Context_spec.t"
    | Some doc ->
        assert_equal 1 doc.version;
        assert_equal repo doc.repo;
        assert_equal None doc.claims;
        assert_bool "has grading chapter" (doc.grading <> None);
        assert_bool "has craft chapter" (doc.craft <> None);
        assert_bool "includes .txt in data.ext" (List.mem ".txt" doc.rules.rc_data_ext);
        assert_equal want_invs (List.length doc.terms.tc_invariants);
        let raw = Yojson.Safe.pretty_to_string (Context_spec.to_json doc) in
        assert_bool "no lifecycle key in default_for_domains JSON" (not (has raw "\"lifecycle\""));
        let parsed = expect_ok (Context_spec.parse_string ~expected_repo:repo raw) in
        assert_equal doc parsed in
  check_roundtrip ~repo:"demo-tool" [ Backpack.Llm_tool ] ~want_invs:5;
  check_roundtrip ~repo:"demo-wa" [ Backpack.Web_automation ] ~want_invs:5;
  check_roundtrip ~repo:"demo-ui" [ Backpack.Rich_web_ui ] ~want_invs:6;
  check_roundtrip ~repo:"hands" [ Backpack.Web_automation; Backpack.Llm_tool ] ~want_invs:10;
  check_roundtrip ~repo:"ui-tool" [ Backpack.Rich_web_ui; Backpack.Llm_tool ] ~want_invs:11;
  check_roundtrip ~repo:"ui-wa" [ Backpack.Rich_web_ui; Backpack.Web_automation ] ~want_invs:11;
  check_roundtrip ~repo:"tri" [ Backpack.Rich_web_ui; Backpack.Web_automation; Backpack.Llm_tool ] ~want_invs:16;
  (* Rich_web_ui seeds ocaml + node (Svelte 5/TS) languages, .css/.html data_ext, mobile-first invariant/grading, and 3 disjoint craft rules *)
  let ui_doc = Option.get (Context_spec.default_for_domains ~repo:"term" ~today:"2026-12-12" [ Backpack.Rich_web_ui ]) in
  let lang_names = List.map (fun (l : Context_spec.lang_spec) -> l.ls_name) ui_doc.rules.rc_languages in
  assert_equal [ "bash"; "ocaml"; "node" ] lang_names;
  assert_bool "includes .css in data_ext" (List.mem ".css" ui_doc.rules.rc_data_ext);
  assert_bool "includes .html in data_ext" (List.mem ".html" ui_doc.rules.rc_data_ext);
  let node_spec = List.find (fun (l : Context_spec.lang_spec) -> l.ls_name = "node") ui_doc.rules.rc_languages in
  assert_bool "node includes .svelte" (List.mem ".svelte" node_spec.ls_ext);
  assert_bool "node includes dockview-core" (List.mem "dockview-core" node_spec.ls_libs);
  assert_bool "node includes lightweight-charts" (List.mem "lightweight-charts" node_spec.ls_libs);
  assert_bool "includes mobile-first-responsive invariant"
    (List.exists (fun (inv : Concepts.invariant) -> inv.inv_id = "mobile-first-responsive") ui_doc.terms.tc_invariants);
  let grade_ids = List.map (fun (r : Context_spec.rule) -> r.r_id) (Option.get ui_doc.grading).gc_rules in
  assert_equal [ "csrf-csp-unsafe-dom"; "offline-asset-boundary"; "mobile-first-responsive-gate" ] grade_ids;
  let craft_ids = List.map (fun (c : Context_spec.craft_rule) -> c.cr_id) (Option.get ui_doc.craft).crc_rules in
  assert_equal [ "craft.server-authoritative-rev"; "craft.explicit-pane-teardown"; "craft.svelte5-runes" ] craft_ids;
  (* Llm_tool harmonizes TTY tables / --format table|list|json / NO_COLOR (#123) and three-point release version verification (#129) *)
  let tool_doc = Option.get (Context_spec.default_for_domains ~repo:"demo-tool" ~today:"2026-12-18" [ Backpack.Llm_tool ]) in
  let find_inv id = List.find (fun (i : Concepts.invariant) -> i.inv_id = id) tool_doc.terms.tc_invariants in
  let stdout_inv = find_inv "stdout-http-json" in
  assert_bool "stdout-http-json allows TTY tables via isatty(stdout)" (has stdout_inv.inv_rule "isatty(stdout)");
  assert_bool "stdout-http-json rejects stdin inference" (has stdout_inv.inv_rule "never stdin");
  assert_bool "stdout-http-json names --format table|list|json" (has stdout_inv.inv_rule "--format table|list|json");
  assert_bool "stdout-http-json names NO_COLOR" (has stdout_inv.inv_rule "NO_COLOR");
  let self_inv = find_inv "self-describing-cli" in
  assert_bool "self-describing-cli checks three-point version provenance"
    (has self_inv.inv_rule "intended git tag"
     && has self_inv.inv_rule "built release artifact"
     && has self_inv.inv_rule "installed $PATH");
  assert_bool "self-describing-cli warns bp3 release does not rewrite downstream literals"
    (has self_inv.inv_rule "never assume bp3 release rewrites downstream");
  assert_bool "forbidden list drops blanket unstructured stdout text"
    (not (List.mem "unstructured stdout text" tool_doc.rules.rc_surfaces_forbidden));
  let tool_grading = (Option.get tool_doc.grading).gc_rules in
  let env_rule = List.find (fun (r : Context_spec.rule) -> r.r_id = "http-envelope-parity") tool_grading in
  assert_bool "http-envelope-parity permits TTY tables + NO_COLOR"
    (has env_rule.r_text "isatty(stdout)" && has env_rule.r_text "--format table|list|json" && has env_rule.r_text "NO_COLOR");
  let hs_rule = List.find (fun (r : Context_spec.rule) -> r.r_id = "health-schema-verbs") tool_grading in
  assert_bool "health-schema-verbs enforces three-point release version verification"
    (has hs_rule.r_text "intended git tag"
     && has hs_rule.r_text "built release artifact"
     && has hs_rule.r_text "installed $PATH"
     && has hs_rule.r_text "never assume bp3 release rewrites downstream");
  let tool_craft = (Option.get tool_doc.craft).crc_rules in
  let json_craft = List.find (fun (c : Context_spec.craft_rule) -> c.cr_id = "craft.stdout-json-only") tool_craft in
  assert_bool "craft.stdout-json-only covers TTY tables + NO_COLOR and rejects stdin inference"
    (has json_craft.cr_prefer "TTY stdout"
     && has json_craft.cr_prefer "NO_COLOR"
     && has json_craft.cr_avoid "stdin-based TTY inference")

let law_governance_json_roundtrip =
  let open QCheck2.Gen in
  let sev_gen = oneof_list [ "critical"; "major"; "minor" ] in
  let scope_gen = oneof_list [ "stack"; "design"; "code"; "grade"; "release" ] in
  let enf_gen = oneof_list [ "deterministic"; "grader"; "owner_signoff" ] in
  let gen = triple sev_gen scope_gen (pair enf_gen bool) in
  QCheck2.Test.make ~count:100 ~name:"law_governance_json_roundtrip" gen
    (fun (sev, sc, (enf, oc)) ->
       let base = expect_ok (Context_spec.parse_string ~expected_repo:"demo" sample_context) in
       let r = { Context_spec.r_id = "law-rule"; r_severity = sev; r_scope = sc;
                 r_enforcement = enf; r_text = "Must hold."; r_owner_class = oc } in
       let doc = { base with rules = { base.rules with rc_rules = [ r ] } } in
       let raw = Yojson.Safe.to_string (Context_spec.to_json doc) in
       match Context_spec.parse_string ~expected_repo:"demo" raw with
       | Ok doc2 -> doc = doc2
       | Error _ -> false)

let () =
  run_test_tt_main
    ("governance" >::: [
       "case_parse_valid_and_stale_claims_and_brief_render" >:: case_parse_valid_and_stale_claims_and_brief_render;
       "case_validation_refusals" >:: case_validation_refusals;
       "case_applicative_multi_error_accumulation" >:: case_applicative_multi_error_accumulation;
       "case_context_diff_violations_protects_only_rules_and_grading" >:: case_context_diff_violations_protects_only_rules_and_grading;
       "case_bp3_real_context_json_matches_backpack" >:: case_bp3_real_context_json_matches_backpack;
       "case_default_for_domains_scaffold" >:: case_default_for_domains_scaffold;
       QCheck_ounit.to_ounit2_test law_governance_json_roundtrip;
     ])
