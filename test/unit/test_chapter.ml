(* Unit + QCheck2 tests for src/quest/chapter.ml (chapters.1):
   lifecycle x lane chapter checks (alpha+micro, standard, prod/high-blast-radius),
   unresolved red_chair findings, open_questions, cited vs uncited >90d claims,
   avoided aliases, step 6.6 skill+src isolation, check_pre_grade, and renderers. *)
open OUnit2

let has s sub =
  try ignore (Str.search_forward (Str.regexp_string sub) s 0); true
  with Not_found -> false

let expect_ok = function
  | Ok v -> v
  | Error es -> assert_failure ("expected Ok, got: " ^ String.concat "; " es)

let sample_gctx =
  expect_ok
    (Context_spec.parse_string ~expected_repo:"demo"
       {|{
         "version": 1,
         "repo": "demo",
         "summary": "Demo repo book",
         "chapters": {
           "terms": {
             "terms": [
               {"name": "chapter", "definition": "Named text section", "aliases": ["plug"]}
             ]
           },
           "rules": {
             "languages": [{"name": "ocaml", "ext": [".ml"], "files": [], "shebang": [], "runs_in": [], "libs": []}],
             "data": {"ext": [".json"], "files": []},
             "surfaces": {"bp3_cli": ["bp3 q"], "skills": "md", "driven_harnesses": ["agy"], "forbidden_without_signoff": []},
             "rules": [{"id": "r1", "severity": "critical", "scope": "stack", "enforcement": "owner_signoff", "text": "Sign off"}],
             "signoffs": [{"date": "2026-12-02", "who": "owner", "owner_words": "ok", "signed": "stack"}]
           },
           "claims": {
             "refresh_days": 90,
             "dossier": "docs/dossiers/d.md",
             "claims": [
               {"id": "c-fresh", "topic": "storage", "claim": "Fresh claim", "sources": [{"label": "A", "url": "https://a"}], "checked": "2026-11-20"},
               {"id": "c-stale", "topic": "storage", "claim": "Stale claim", "sources": [{"label": "B", "url": "https://b"}], "checked": "2026-01-01"}
             ],
             "lessons": []
           }
         }
       }|})

let default_preflight_waived =
  Quest_spec.Preflight_waived { pf_reason = "tiny micro fixture"; pf_from_map = None }

let default_preflight_full =
  Quest_spec.Preflight_full {
    pf_summary = "Audited repo and SOTA.";
    pf_files_read = [ "src/a.ml" ];
    pf_sota_refs = [ { sr_source = "https://example.com/sota"; sr_takeaway = "Use CLI gates." } ];
    pf_constraints_challenged = [];
  }

let mk_node ?(id = "node-core-1-engine") ?(node = "core.1") ?(tldr = Some "Implement core engine logic cleanly.")
    ?(kind = Store.Code) ?(lane = "micro") ?(depends_on = []) ?(output = "src/a.ml")
    ?(intent = "do work") ?(prove_by = [ "make check" ]) ?(checks = []) ?(pb_legacy = false)
    ?(done_when = "green") ?(chapters = None) () =
  {
    Quest_spec.id;
    node;
    title = "Node " ^ id;
    tldr;
    kind;
    lane;
    lane_explicit = true;
    depends_on;
    intent;
    output;
    acceptance = {
      objective = "obj";
      prove_by = { pb_cmds = prove_by; pb_checks = checks; pb_legacy };
      done_when;
      trace = [];
    };
    target = None;
    max_iterations = None;
    notes = [];
    chapters;
  }

let mk_quest ?(status = Some "proposed") ?(title = "Demo") ?(tldr = "Summary") ?(chapters = None)
    ?(blast_radius = None) nodes =
  let default_shape =
    Some {
      Quest_spec.sh_problem = Some "p";
      sh_goal = Some "g";
      sh_demo = [];
      sh_success_picture = [];
      sh_preflight_research = Some default_preflight_waived;
    } in
  let ch =
    match chapters with
    | Some c -> { c with Quest_spec.ch_nodes = nodes }
    | None ->
        {
          Quest_spec.ch_nodes = nodes;
          ch_shape = default_shape;
          ch_scope = None;
          ch_contract = None;
          ch_design = None;
          ch_decisions = [];
          ch_red_chair = None;
        } in
  {
    Quest_spec.version = 1;
    quest = "demo";
    status;
    date = Some "2026-12-02";
    title;
    tldr;
    goal_type = "default";
    bump = "minor";
    home_repo = "demo";
    lifecycle = Some Backpack.Alpha;
    blast_radius;
    depends_on = [];
    closes_tickets = [];
    auto_land = false;
    prerequisites = [];
    chapters = ch;
  }

let mk_ctx ?(today = "2026-12-02") ?(lifecycle = Some (Backpack.Alpha, Quest_spec.Repo_src))
    ?(domains = []) ?(bp3_in_bp3 = false)
    ?(context = Some sample_gctx) ?(file_exists = None) ?(map_has_preflight = None)
    ?(resolve_dep = None) ?(execution_gates = None) quest =
  {
    Chapter.rc_today = today;
    rc_lifecycle = lifecycle;
    rc_domains = domains;
    rc_context = context;
    rc_quest = quest;
    rc_bp3_in_bp3 = bp3_in_bp3;
    rc_map_owns = [];
    rc_landed_nodes = [];
    rc_file_exists = file_exists;
    rc_map_has_preflight = map_has_preflight;
    rc_resolve_dep = resolve_dep;
    rc_execution_gates = execution_gates;
  }

let rule_ids fs = List.map (fun (f : Chapter.finding) -> f.f_rule_id) fs

let case_alpha_micro_is_minimal_and_uncited_stale_claims_stay_quiet _ =
  let q = mk_quest [ mk_node ~lane:"micro" () ] in
  let ctx = mk_ctx ~lifecycle:(Some (Backpack.Alpha, Quest_spec.Repo_src)) q in
  let fs = Chapter.check_quest ctx in
  assert_equal [] fs;
  assert_bool "not blocking" (not (Chapter.has_blocking fs))

let case_standard_and_prod_lifecycle_chapter_requirements _ =
  (* Standard quest without chapters flags missing scope.out and design.alternatives_considered *)
  let q_std = mk_quest [ mk_node ~lane:"standard" () ] in
  let ctx_std = mk_ctx ~lifecycle:(Some (Backpack.Alpha, Quest_spec.Repo_src)) q_std in
  let ids_std = rule_ids (Chapter.check_quest ctx_std) in
  assert_bool "standard needs scope.out" (List.mem "chapter.missing_scope_out" ids_std);
  assert_bool "standard needs alternatives" (List.mem "chapter.missing_alternatives" ids_std);
  assert_bool "alpha standard skips contract" (not (List.mem "chapter.missing_contract" ids_std));
  assert_bool "alpha standard skips failure_modes" (not (List.mem "chapter.missing_failure_modes" ids_std));
  (* Prod quest also requires contract, failure_modes, and rollback *)
  let ctx_prod = mk_ctx ~lifecycle:(Some (Backpack.Prod, Quest_spec.Repo_src)) q_std in
  let ids_prod = rule_ids (Chapter.check_quest ctx_prod) in
  assert_bool "prod needs contract" (List.mem "chapter.missing_contract" ids_prod);
  assert_bool "prod needs failure_modes" (List.mem "chapter.missing_failure_modes" ids_prod);
  assert_bool "prod needs rollback" (List.mem "chapter.missing_rollback" ids_prod);
  (* Filling all required chapters clears every blocking finding *)
  let full_ch = Some {
    Quest_spec.ch_nodes = [];
    ch_shape = Some {
      sh_problem = Some "p"; sh_goal = Some "g";
      sh_demo = [ "$ bp3 q check demo"; "-> ok" ];
      sh_success_picture = [ "ok" ];
      sh_preflight_research = Some default_preflight_full;
    };
    ch_scope = Some { sc_in = [ "in1" ]; sc_out = [ "out1" ] };
    ch_contract = Some { ct_inputs = [ "in" ]; ct_outputs = [ "out" ]; ct_error_codes = [ "E_USAGE" ] };
    ch_design = Some {
      ds_summary = Some "clean";
      ds_data_models = [ "t" ]; ds_state_machine = []; ds_functions = [ "f" ];
      ds_layout = [ "src/a.ml" ]; ds_names = [ "core.1" ]; ds_concepts = [ "pure core" ];
      ds_pseudocode = [];
      ds_diagrams = [];
      ds_alternatives = [ { alt_option = "alt"; alt_why_rejected = "no" } ];
      ds_failure_modes = [ { fm_scenario = "fail"; fm_mitigation = "retry" } ];
      ds_blueprint = None; ds_correctness_radius = None; ds_perf_radius = None;
    };
    ch_decisions = [];
    ch_red_chair = Some { rc_findings = []; rc_open_questions = []; rc_context_citations = [ "c-fresh" ] };
  } in
  let br = Some { Quest_spec.br_surfaces = [ "cli" ]; br_backwards_compat = "compat"; br_rollback = Some "git revert" } in
  let q_ok = mk_quest ~chapters:full_ch ~blast_radius:br [ mk_node ~lane:"standard" () ] in
  let fs_ok = Chapter.check_quest (mk_ctx ~lifecycle:(Some (Backpack.Prod, Quest_spec.Repo_src)) q_ok) in
  assert_equal [] fs_ok

let case_red_chair_findings_open_questions_stale_citations_and_aliases _ =
  let ch = Some {
    Quest_spec.ch_nodes = [];
    ch_shape = None;
    ch_scope = None;
    ch_contract = None;
    ch_design = None;
    ch_decisions = [];
    ch_red_chair = Some {
      rc_findings = [
        { rc_id = "RC-1"; rc_rule_id = "r1"; rc_layer = "llm"; rc_severity = "critical";
          rc_claim = "Broken invariant"; rc_evidence = "src/a.ml"; rc_disposition = "open"; rc_resolution = None };
        { rc_id = "RC-2"; rc_rule_id = "r2"; rc_layer = "llm"; rc_severity = "major";
          rc_claim = "Already fixed"; rc_evidence = "src/b.ml"; rc_disposition = "settled"; rc_resolution = Some "done" };
      ];
      rc_open_questions = [ { oq_question = "Which format?"; oq_owner = "owner" } ];
      rc_context_citations = [ "c-stale"; "c-fresh" ];
    };
  } in
  let q = mk_quest ~title:"Build a plug engine" ~chapters:ch
      [ mk_node ~lane:"micro" ~output:"src/a.ml, skills/quest/SKILL.md" () ] in
  let ctx = mk_ctx q in
  let fs = Chapter.check_quest ctx in
  let ids = rule_ids fs in
  assert_bool "unresolved critical red_chair blocks" (List.mem "chapter.unresolved_red_chair" ids);
  assert_equal 1 (List.length (List.filter (fun (f : Chapter.finding) -> f.f_rule_id = "chapter.unresolved_red_chair") fs));
  assert_bool "open_questions blocks" (List.mem "chapter.open_questions" ids);
  assert_bool "cited stale claim flagged" (List.mem "chapter.stale_context_claim" ids);
  assert_bool "avoided alias plug flagged as minor"
    (List.exists (fun (f : Chapter.finding) ->
       f.f_rule_id = "chapter.avoided_term_alias" && f.f_severity = Chapter.Minor) fs);
  assert_bool "skill+src output mix flagged" (List.mem "chapter.skill_node_mixed" ids);
  (* check_chapter filters cleanly *)
  let rc_only = Chapter.check_quest ~chapter:Chapter.Red_chair ctx in
  assert_bool "only red_chair findings returned"
    (List.for_all (fun (f : Chapter.finding) -> f.f_chapter = Chapter.Red_chair) rc_only);
  (* JSON & table renderers *)
  let j = Chapter.render_json ~quest:"demo" ~chapter_opt:(Some Chapter.Red_chair) ~lifecycle:ctx.rc_lifecycle rc_only in
  assert_equal (`Bool false) (Yojson.Safe.Util.member "ok" j);
  let tbl = Chapter.render_table ~quest:"demo" ~chapter_opt:(Some Chapter.Red_chair) ~lifecycle:ctx.rc_lifecycle rc_only in
  assert_bool "table shows FAIL" (has tbl "FAIL");
  assert_bool "table shows rule id" (has tbl "chapter.unresolved_red_chair")

let law_check_quest_equals_concat_of_check_chapter =
  let open QCheck2.Gen in
  let lc_gen = option (pair (oneof_list [ Backpack.Alpha; Backpack.Beta; Backpack.Prod ]) (return Quest_spec.Repo_src)) in
  let lane_gen = oneof_list [ "micro"; "standard"; "high-blast-radius" ] in
  let dom_gen =
    oneof_list
      [ []; [ Backpack.Llm_tool ]; [ Backpack.Web_automation ]; [ Backpack.Rich_web_ui ];
        [ Backpack.Llm_tool; Backpack.Web_automation ];
        [ Backpack.Llm_tool; Backpack.Rich_web_ui ];
        [ Backpack.Llm_tool; Backpack.Web_automation; Backpack.Rich_web_ui ] ] in
  QCheck2.Test.make ~count:150 ~name:"law_check_quest_equals_concat_of_check_chapter"
    (triple lc_gen lane_gen dom_gen)
    (fun (lc, lane, domains) ->
      let q = mk_quest [ mk_node ~lane () ] in
      let ctx = mk_ctx ~lifecycle:lc ~domains q in
      let all = Chapter.check_quest ctx in
      let parts = List.concat_map (fun cid -> Chapter.check_chapter ~chapter_id:cid ctx) Chapter.all_chapter_ids in
      all = parts)

let law_pre_grade_blocks_iff_skill_code_mix_or_open_critical =
  let open QCheck2.Gen in
  let gen = triple bool bool (oneof_list [ ("critical", "open"); ("major", "open"); ("critical", "settled"); ("minor", "open") ]) in
  QCheck2.Test.make ~count:150 ~name:"law_pre_grade_blocks_iff_skill_code_mix_or_open_critical" gen
    (fun (has_skill, has_src, (sev, disp)) ->
      let files =
        (if has_skill then [ "skills/quest/SKILL.md" ] else [])
        @ (if has_src then [ "src/quest/main.ml" ] else [ "docs/notes.md" ]) in
      let ch = Some {
        Quest_spec.ch_nodes = []; ch_shape = None; ch_scope = None; ch_contract = None; ch_design = None;
        ch_decisions = [];
        ch_red_chair = Some {
          rc_findings = [
            { rc_id = "RC-1"; rc_rule_id = "r1"; rc_layer = "llm"; rc_severity = sev;
              rc_claim = "c"; rc_evidence = "e"; rc_disposition = disp; rc_resolution = None }
          ];
          rc_open_questions = []; rc_context_citations = [];
        };
      } in
      let n = mk_node () in
      let ctx = mk_ctx (mk_quest ~chapters:ch [ n ]) in
      let fs = Chapter.check_pre_grade ~changed_files:files ~node_spec:n ~ctx in
      let want_block = (has_skill && has_src) || (sev = "critical" && disp = "open") in
      Chapter.has_blocking fs = want_block)

let case_node_fanout_large_emits_minor_hint _ =
  let big_out =
    "src/quest/*.ml, src/map/*.ml, src/warden/*.ml, scripts/a, scripts/b, scripts/c, completions/_bp3, test/unit/*.ml, test/*.sh" in
  let q_big = mk_quest [ mk_node ~id:"node-big" ~output:big_out () ] in
  let fs_big = Chapter.check_quest (mk_ctx q_big) in
  assert_bool "large fanout emits chapter.node_fanout_large minor hint"
    (List.exists (fun (f : Chapter.finding) ->
       f.f_rule_id = "chapter.node_fanout_large"
       && f.f_severity = Chapter.Minor
       && f.f_evidence = Some "node-big") fs_big);
  assert_bool "fanout hint is non-blocking" (not (Chapter.has_blocking fs_big));
  let two_sub_out =
    "src/quest/a.ml, src/quest/b.ml, src/quest/c.ml, src/quest/d.ml, src/quest/e.ml, test/a.sh, test/b.sh, test/c.sh, test/d.sh" in
  let q_two = mk_quest [ mk_node ~id:"node-two-sub" ~output:two_sub_out () ] in
  let fs_two = Chapter.check_quest (mk_ctx q_two) in
  assert_bool "2-subsystem >8 paths emits chapter.node_fanout_large"
    (List.exists (fun (f : Chapter.finding) ->
       f.f_rule_id = "chapter.node_fanout_large"
       && f.f_severity = Chapter.Minor
       && f.f_evidence = Some "node-two-sub") fs_two);
  let q_small = mk_quest [ mk_node ~id:"node-small" ~output:"src/quest/a.ml, test/unit/test_a.ml" () ] in
  let fs_small = Chapter.check_quest (mk_ctx q_small) in
  assert_bool "small node stays quiet on fanout"
    (not (List.mem "chapter.node_fanout_large" (rule_ids fs_small)))

let case_craft_rule_id_check_in_red_chair _ =
  let gctx_with_craft =
    expect_ok
      (Context_spec.parse_string ~expected_repo:"demo"
         {|{
           "version": 1,
           "repo": "demo",
           "summary": "Demo repo book",
           "chapters": {
             "terms": {"terms": [{"name": "quest", "definition": "DAG"}]},
             "rules": {
               "languages": [{"name": "ocaml", "ext": [".ml"], "files": [], "shebang": [], "runs_in": [], "libs": []}],
               "data": {"ext": [".json"], "files": []},
               "surfaces": {"bp3_cli": ["bp3 q"], "skills": "md", "driven_harnesses": ["agy"], "forbidden_without_signoff": []},
               "rules": [{"id": "r1", "severity": "critical", "scope": "stack", "enforcement": "owner_signoff", "text": "Sign off"}],
               "signoffs": [{"date": "2026-12-02", "who": "owner", "owner_words": "ok", "signed": "stack"}]
             },
             "craft": {
               "rules": [{"id": "craft.railway", "scope": "errors", "when": "IO", "prefer": "let*", "avoid": "raise", "severity": "major", "enforcement": "grader"}]
             }
           }
         }|}) in
  let mk_rc rid =
    Some {
      Quest_spec.ch_nodes = []; ch_shape = None; ch_scope = None; ch_contract = None; ch_design = None;
      ch_decisions = [];
      ch_red_chair = Some {
        rc_findings = [
          { rc_id = "RC-1"; rc_rule_id = rid; rc_layer = "llm"; rc_severity = "major";
            rc_claim = "c"; rc_evidence = "e"; rc_disposition = "settled"; rc_resolution = Some "done" }
        ];
        rc_open_questions = []; rc_context_citations = [];
      };
    } in
  let q_ok = mk_quest ~chapters:(mk_rc "craft.railway") [ mk_node () ] in
  assert_equal [] (Chapter.check_chapter ~chapter_id:Chapter.Red_chair (mk_ctx ~context:(Some gctx_with_craft) q_ok));
  let q_bad = mk_quest ~chapters:(mk_rc "craft.nonexistent") [ mk_node () ] in
  let fs = Chapter.check_chapter ~chapter_id:Chapter.Red_chair (mk_ctx ~context:(Some gctx_with_craft) q_bad) in
  assert_equal [ "chapter.unknown_craft_rule_id" ] (rule_ids fs)

let case_node_chapters_avoided_aliases_checked _ =
  let nc : Quest_spec.node_chapters = {
    nc_contract = Some { ct_inputs = [ "plug input" ]; ct_outputs = []; ct_error_codes = [] };
    nc_design = Some {
      ds_summary = Some "clean summary"; ds_data_models = []; ds_state_machine = [];
      ds_functions = []; ds_layout = []; ds_names = []; ds_concepts = [];
      ds_pseudocode = []; ds_diagrams = [];
      ds_alternatives = []; ds_failure_modes = [];
      ds_blueprint = None; ds_correctness_radius = None; ds_perf_radius = None;
    };
    nc_decisions = [];
  } in
  let q = mk_quest [ mk_node ~id:"node-nc-1-contract" ~node:"nc.1" ~chapters:(Some nc) () ] in
  let fs = Chapter.check_chapter ~chapter_id:Chapter.Nodes (mk_ctx q) in
  assert_bool "detects avoided alias inside node.chapters.contract"
    (List.mem "chapter.avoided_term_alias" (rule_ids fs))

let case_preflight_red_ink_dims_node_tldr_and_vague_names _ =
  (* 1. Missing preflight_research fails on non-landed quest *)
  let no_shape_ch = Some {
    Quest_spec.ch_nodes = []; ch_shape = None; ch_scope = None; ch_contract = None;
    ch_design = None; ch_decisions = []; ch_red_chair = None;
  } in
  let q_no_pf = mk_quest ~chapters:no_shape_ch [ mk_node ~lane:"micro" () ] in
  assert_bool "missing preflight flagged"
    (List.mem "chapter.missing_preflight_research" (rule_ids (Chapter.check_chapter ~chapter_id:Chapter.Shape (mk_ctx q_no_pf))));
  (* 2. Waived preflight on standard quest without from_map is rejected; valid from_map passes *)
  let waived_std = mk_quest [ mk_node ~lane:"standard" () ] in
  assert_bool "waived on standard without from_map fails"
    (List.mem "chapter.invalid_preflight_waiver" (rule_ids (Chapter.check_chapter ~chapter_id:Chapter.Shape (mk_ctx waived_std))));
  let map_waived_ch = Some {
    Quest_spec.ch_nodes = [];
    ch_shape = Some {
      sh_problem = Some "p"; sh_goal = Some "g"; sh_demo = [ "$ bp3 q r" ];
      sh_success_picture = [];
      sh_preflight_research = Some (Quest_spec.Preflight_waived { pf_reason = "inherited"; pf_from_map = Some "m1" });
    };
    ch_scope = None; ch_contract = None; ch_design = None; ch_decisions = []; ch_red_chair = None;
  } in
  let q_map_waived = mk_quest ~chapters:map_waived_ch [ mk_node ~lane:"standard" () ] in
  assert_equal []
    (Chapter.check_chapter ~chapter_id:Chapter.Shape
       (mk_ctx ~map_has_preflight:(Some (fun m -> m = "m1")) q_map_waived));
  assert_bool "from_map without map preflight fails"
    (List.mem "chapter.invalid_preflight_waiver"
       (rule_ids (Chapter.check_chapter ~chapter_id:Chapter.Shape
                    (mk_ctx ~map_has_preflight:(Some (fun _ -> false)) q_map_waived))));
  (* 3. Full preflight checks real repo paths and SOTA URL/claim-id *)
  let bad_full_ch = Some {
    Quest_spec.ch_nodes = [];
    ch_shape = Some {
      sh_problem = Some "p"; sh_goal = Some "g"; sh_demo = [ "$ bp3 q r" ];
      sh_success_picture = [];
      sh_preflight_research = Some (Quest_spec.Preflight_full {
        pf_summary = "checked";
        pf_files_read = [ "src/missing.ml"; "../escape.ml" ];
        pf_sota_refs = [ { sr_source = "not-a-url-or-claim"; sr_takeaway = "nope" };
                         { sr_source = "c-fresh"; sr_takeaway = "valid claim id" } ];
        pf_constraints_challenged = [];
      });
    };
    ch_scope = None; ch_contract = None; ch_design = None; ch_decisions = []; ch_red_chair = None;
  } in
  let q_bad_full = mk_quest ~chapters:bad_full_ch [ mk_node ~lane:"micro" () ] in
  let pf_fs = Chapter.check_chapter ~chapter_id:Chapter.Shape (mk_ctx ~file_exists:(Some (fun p -> p = "src/a.ml")) q_bad_full) in
  assert_equal 3 (List.length (List.filter (fun (f : Chapter.finding) -> f.f_rule_id = "chapter.invalid_preflight_research") pf_fs));
  (* 4. Standard quest missing demo/layout/names/concepts flags chapter.missing_red_ink_dimensions *)
  let std_ids = rule_ids (Chapter.check_quest (mk_ctx waived_std)) in
  assert_bool "missing red-ink dimensions flagged" (List.mem "chapter.missing_red_ink_dimensions" std_ids);
  (* 5. Node tldr validation (missing, multiline, too short, duplicates title) *)
  let bad_tldrs = [
    mk_node ~id:"node-auth-1" ~node:"auth.1" ~tldr:None ();
    mk_node ~id:"node-auth-2" ~node:"auth.2" ~tldr:(Some "Line one\nLine two is long enough.") ();
    mk_node ~id:"node-auth-3" ~node:"auth.3" ~tldr:(Some "Too short") ();
    mk_node ~id:"node-auth-4" ~node:"auth.4" ~tldr:(Some "Node node-auth-4") ();
  ] in
  let tldr_fs = Chapter.check_node_tldr (mk_ctx (mk_quest bad_tldrs)) in
  assert_equal 4 (List.length tldr_fs);
  assert_bool "all flagged as missing_node_tldr"
    (List.for_all (fun (f : Chapter.finding) -> f.f_rule_id = "chapter.missing_node_tldr") tldr_fs);
  (* 6. Vague placeholder node names rejected, descriptive names pass *)
  let vague_nodes = [
    mk_node ~id:"node-sub-1" ~node:"sub.1" ();
    mk_node ~id:"node-1" ~node:"node.1" ();
    mk_node ~id:"n1" ~node:"n1" ();
    mk_node ~id:"step-2" ~node:"step.2" ();
  ] in
  let vague_fs = Chapter.check_node_name (mk_ctx (mk_quest vague_nodes)) in
  assert_equal 4 (List.length vague_fs);
  assert_bool "all flagged as vague_node_name"
    (List.for_all (fun (f : Chapter.finding) -> f.f_rule_id = "chapter.vague_node_name") vague_fs);
  let good_nodes = [ mk_node ~id:"node-book-1-schema" ~node:"book.1" () ] in
  assert_equal [] (Chapter.check_node_name (mk_ctx (mk_quest good_nodes)));
  (* 7. Historical landed quest stays backwards-compatible (exempt from forward-only rules) *)
  let hist_landed = mk_quest ~status:(Some "landed") ~chapters:no_shape_ch
      [ mk_node ~id:"n1" ~node:"n1" ~tldr:None ~lane:"micro" () ] in
  assert_equal [] (Chapter.check_quest (mk_ctx hist_landed))

let case_avoided_alias_ignores_inline_code_and_slash_commands _ =
  let ok_shape = Some {
    Quest_spec.ch_nodes = [];
    ch_shape = Some {
      sh_problem = Some "Add `/plug` and /plug wrapper without mentioning retired prose alias.";
      sh_goal = Some "Ship `plug.ts` cleanly.";
      sh_demo = [ "$ /plug /induct-yolo q1" ];
      sh_success_picture = [ "`/plug` settles cleanly." ];
      sh_preflight_research = Some (Quest_spec.Preflight_waived { pf_reason = "micro"; pf_from_map = None });
    };
    ch_scope = None; ch_contract = None; ch_design = None; ch_decisions = []; ch_red_chair = None;
  } in
  let q_ok = mk_quest ~chapters:ok_shape [ mk_node ~lane:"micro" () ] in
  assert_bool "slash command /goal and backticked code do not trigger avoided_term_alias"
    (not (List.mem "chapter.avoided_term_alias" (rule_ids (Chapter.check_chapter ~chapter_id:Chapter.Shape (mk_ctx q_ok)))));
  let bad_shape = Some {
    Quest_spec.ch_nodes = [];
    ch_shape = Some {
      sh_problem = Some "This plug needs cleanup.";
      sh_goal = Some "Clean.";
      sh_demo = [ "$ bp3 q r" ];
      sh_success_picture = [];
      sh_preflight_research = Some (Quest_spec.Preflight_waived { pf_reason = "micro"; pf_from_map = None });
    };
    ch_scope = None; ch_contract = None; ch_design = None; ch_decisions = []; ch_red_chair = None;
  } in
  let q_bad = mk_quest ~chapters:bad_shape [ mk_node ~lane:"micro" () ] in
  assert_bool "plain prose avoided alias still triggers avoided_term_alias"
    (List.mem "chapter.avoided_term_alias" (rule_ids (Chapter.check_chapter ~chapter_id:Chapter.Shape (mk_ctx q_bad))))

let case_ticket_50_node_blast_wide_advisory _ =
  (* Exactly 10 distinct paths in one subsystem -> no node_blast_wide, no fanout_large *)
  let ten_out =
    "src/a1.ml, src/a2.ml, src/a3.ml, src/a4.ml, src/a5.ml, src/a6.ml, src/a7.ml, src/a8.ml, src/a9.ml, src/a10.ml, src/a1.ml" in
  let q10 = mk_quest [ mk_node ~id:"node-ten" ~output:ten_out () ] in
  let fs10 = Chapter.check_quest (mk_ctx q10) in
  assert_bool "10 distinct paths (with duplicate) stays quiet on node_blast_wide"
    (not (List.mem "chapter.node_blast_wide" (rule_ids fs10)));
  (* 11 distinct paths in one subsystem -> Minor non-blocking chapter.node_blast_wide *)
  let eleven_single_sub = ten_out ^ ", src/a11.ml" in
  let q11 = mk_quest [ mk_node ~id:"node-eleven-single" ~output:eleven_single_sub () ] in
  let fs11 = Chapter.check_quest (mk_ctx q11) in
  assert_bool "11 distinct paths in 1 subsystem emits chapter.node_blast_wide Minor"
    (List.exists (fun (f : Chapter.finding) ->
       f.f_rule_id = "chapter.node_blast_wide"
       && f.f_severity = Chapter.Minor
       && f.f_evidence = Some "node-eleven-single") fs11);
  assert_bool "node_blast_wide is non-blocking" (not (Chapter.has_blocking fs11));
  (* 11 distinct paths across >=2 subsystems -> emits ONLY chapter.node_blast_wide (no duplicate fanout_large) *)
  let eleven_multi =
    "src/a1.ml, src/a2.ml, src/a3.ml, src/a4.ml, src/a5.ml, src/a6.ml, test/t1.sh, test/t2.sh, test/t3.sh, test/t4.sh, test/t5.sh" in
  let q11m = mk_quest [ mk_node ~id:"node-eleven-multi" ~output:eleven_multi () ] in
  let fs11m = Chapter.check_quest (mk_ctx q11m) in
  assert_bool "11 multi-sub paths emits chapter.node_blast_wide"
    (List.mem "chapter.node_blast_wide" (rule_ids fs11m));
  assert_bool "11 multi-sub paths does NOT duplicate chapter.node_fanout_large"
    (not (List.mem "chapter.node_fanout_large" (rule_ids fs11m)));
  assert_bool "11 multi-sub paths stays non-blocking" (not (Chapter.has_blocking fs11m))

let case_domain_alpha_contract_and_failure_mode_gates _ =
  let q_std = mk_quest [ mk_node ~lane:"standard" () ] in
  (* 1. Forward-only non-micro llm-tool alpha quest missing contract flags BOTH Major findings *)
  let fs_miss =
    Chapter.check_chapter ~chapter_id:Chapter.Contract
      (mk_ctx ~lifecycle:(Some (Backpack.Alpha, Quest_spec.Repo_src))
         ~domains:[ Backpack.Llm_tool ] q_std) in
  let ids_miss = rule_ids fs_miss in
  assert_bool "flags chapter.missing_contract" (List.mem "chapter.missing_contract" ids_miss);
  assert_bool "flags domain.missing_error_codes"
    (List.mem "domain.missing_error_codes" ids_miss);
  assert_bool "both findings are blocking Major"
    (List.for_all (fun (f : Chapter.finding) -> f.f_severity = Chapter.Major) fs_miss);
  (* 2. Dual-domain [llm-tool; web-automation] missing error_codes emits ONE unified domain.missing_error_codes *)
  let ch_no_err = Some {
    Quest_spec.ch_nodes = []; ch_shape = None; ch_scope = None;
    ch_contract = Some { ct_inputs = [ "cli arg" ]; ct_outputs = [ "json" ]; ct_error_codes = [] };
    ch_design = None; ch_decisions = []; ch_red_chair = None;
  } in
  let ids_no_err =
    rule_ids
      (Chapter.check_chapter ~chapter_id:Chapter.Contract
         (mk_ctx ~domains:[ Backpack.Llm_tool; Backpack.Web_automation ]
            (mk_quest ~chapters:ch_no_err [ mk_node ~lane:"standard" () ]))) in
  assert_equal [ "domain.missing_error_codes" ] ids_no_err;
  (* 3. Web-automation & rich-web-ui alpha quests missing design.failure_modes emit chapter.missing_failure_modes *)
  let fs_wa_design =
    Chapter.check_chapter ~chapter_id:Chapter.Design
      (mk_ctx ~lifecycle:(Some (Backpack.Alpha, Quest_spec.Repo_src))
         ~domains:[ Backpack.Web_automation ] q_std) in
  assert_bool "web-automation alpha flags chapter.missing_failure_modes"
    (List.mem "chapter.missing_failure_modes" (rule_ids fs_wa_design));
  let fs_ui_design =
    Chapter.check_chapter ~chapter_id:Chapter.Design
      (mk_ctx ~lifecycle:(Some (Backpack.Alpha, Quest_spec.Repo_src))
         ~domains:[ Backpack.Rich_web_ui ] q_std) in
  assert_bool "rich-web-ui alpha flags chapter.missing_failure_modes"
    (List.mem "chapter.missing_failure_modes" (rule_ids fs_ui_design));
  assert_bool "rich-web-ui alpha flags domain.missing_ui_wireframe when diagrams=[]"
    (List.mem "domain.missing_ui_wireframe" (rule_ids fs_ui_design));
  assert_bool "web-automation alpha does not flag domain.missing_ui_wireframe"
    (not (List.mem "domain.missing_ui_wireframe" (rule_ids fs_wa_design)));
  let fs_ui_contract =
    Chapter.check_chapter ~chapter_id:Chapter.Contract
      (mk_ctx ~lifecycle:(Some (Backpack.Alpha, Quest_spec.Repo_src))
         ~domains:[ Backpack.Rich_web_ui ] q_std) in
  assert_bool "rich-web-ui alpha flags domain.missing_error_codes"
    (List.mem "domain.missing_error_codes" (rule_ids fs_ui_contract));
  (* 4. Prod + web-automation + rich-web-ui missing failure_modes emits chapter.missing_failure_modes EXACTLY ONCE *)
  let fs_prod_wa =
    Chapter.check_chapter ~chapter_id:Chapter.Design
      (mk_ctx ~lifecycle:(Some (Backpack.Prod, Quest_spec.Repo_src))
         ~domains:[ Backpack.Web_automation; Backpack.Rich_web_ui ] q_std) in
  let fm_count =
    List.length (List.filter (fun id -> id = "chapter.missing_failure_modes") (rule_ids fs_prod_wa)) in
  assert_equal 1 fm_count;
  (* 5. Non-web-automation llm-tool alpha quest does NOT require design.failure_modes or ui wireframe *)
  let fs_lt_design =
    Chapter.check_chapter ~chapter_id:Chapter.Design
      (mk_ctx ~lifecycle:(Some (Backpack.Alpha, Quest_spec.Repo_src))
         ~domains:[ Backpack.Llm_tool ] q_std) in
  assert_bool "llm-tool-only alpha does not require failure_modes"
    (not (List.mem "chapter.missing_failure_modes" (rule_ids fs_lt_design)));
  assert_bool "llm-tool-only alpha does not require ui wireframe"
    (not (List.mem "domain.missing_ui_wireframe" (rule_ids fs_lt_design)));
  (* 6. Satisfied failure_modes + node.chapters[].contract clears contract/failure_modes;
        Rich_web_ui also requires a non-blank ascii diagram (whitespace-only & mermaid-only fail) *)
  let nc : Quest_spec.node_chapters = {
    nc_contract = Some { ct_inputs = [ "hands discord ensure-webhook" ]; ct_outputs = [ "200 json" ]; ct_error_codes = [ "403"; "428" ] };
    nc_design = None;
    nc_decisions = [];
  } in
  let mk_ch_with_diagrams ds_diagrams = Some {
    Quest_spec.ch_nodes = []; ch_shape = None; ch_scope = None; ch_contract = None;
    ch_design = Some {
      ds_summary = Some "s"; ds_data_models = []; ds_state_machine = []; ds_functions = [];
      ds_layout = [ "cmd/" ]; ds_names = [ "hands" ]; ds_concepts = [ "profile" ];
      ds_pseudocode = []; ds_diagrams;
      ds_alternatives = [ { alt_option = "a"; alt_why_rejected = "b" } ];
      ds_failure_modes = [ { fm_scenario = "out of scope"; fm_mitigation = "return 403 before av" } ];
      ds_blueprint = None; ds_correctness_radius = None; ds_perf_radius = None;
    };
    ch_decisions = []; ch_red_chair = None;
  } in
  let q_ok = mk_quest ~chapters:(mk_ch_with_diagrams []) [ mk_node ~lane:"standard" ~chapters:(Some nc) () ] in
  assert_equal []
    (Chapter.check_chapter ~chapter_id:Chapter.Contract
       (mk_ctx ~domains:[ Backpack.Llm_tool; Backpack.Web_automation ] q_ok));
  assert_equal []
    (Chapter.check_chapter ~chapter_id:Chapter.Design
       (mk_ctx ~domains:[ Backpack.Llm_tool; Backpack.Web_automation ] q_ok));
  let q_ui_blank_ascii =
    mk_quest ~chapters:(mk_ch_with_diagrams [ { dg_title = "Empty"; dg_format = "ascii"; dg_lines = [ "   "; "\t" ] } ])
      [ mk_node ~lane:"standard" ~chapters:(Some nc) () ] in
  assert_equal [ "domain.missing_ui_wireframe" ]
    (rule_ids (Chapter.check_chapter ~chapter_id:Chapter.Design (mk_ctx ~domains:[ Backpack.Rich_web_ui ] q_ui_blank_ascii)));
  let q_ui_mermaid_only =
    mk_quest ~chapters:(mk_ch_with_diagrams [ { dg_title = "Flow"; dg_format = "mermaid"; dg_lines = [ "graph TD; A-->B" ] } ])
      [ mk_node ~lane:"standard" ~chapters:(Some nc) () ] in
  assert_equal [ "domain.missing_ui_wireframe" ]
    (rule_ids (Chapter.check_chapter ~chapter_id:Chapter.Design (mk_ctx ~domains:[ Backpack.Rich_web_ui ] q_ui_mermaid_only)));
  let q_ui_valid_ascii =
    mk_quest ~chapters:(mk_ch_with_diagrams [ { dg_title = "Mobile + Desktop Wireframe"; dg_format = "ascii"; dg_lines = [ "+----+"; "| UI |"; "+----+" ] } ])
      [ mk_node ~lane:"standard" ~chapters:(Some nc) () ] in
  assert_equal []
    (Chapter.check_chapter ~chapter_id:Chapter.Design (mk_ctx ~domains:[ Backpack.Rich_web_ui ] q_ui_valid_ascii));
  (* 7. Micro, landed, and empty-domains alpha quests stay unaffected *)
  let q_micro = mk_quest [ mk_node ~lane:"micro" () ] in
  assert_equal []
    (Chapter.check_chapter ~chapter_id:Chapter.Contract
       (mk_ctx ~domains:[ Backpack.Llm_tool; Backpack.Web_automation ] q_micro));
  assert_equal []
    (Chapter.check_chapter ~chapter_id:Chapter.Design
       (mk_ctx ~domains:[ Backpack.Web_automation; Backpack.Rich_web_ui ] q_micro));
  let q_landed = mk_quest ~status:(Some "landed") [ mk_node ~lane:"standard" () ] in
  assert_equal []
    (Chapter.check_chapter ~chapter_id:Chapter.Contract
       (mk_ctx ~domains:[ Backpack.Web_automation ] q_landed));
  let landed_ui_design =
    rule_ids
      (Chapter.check_chapter ~chapter_id:Chapter.Design
         (mk_ctx ~domains:[ Backpack.Rich_web_ui ] q_landed)) in
  assert_bool "landed rich-web-ui quest is exempt from domain.missing_ui_wireframe"
    (not (List.mem "domain.missing_ui_wireframe" landed_ui_design));
  assert_bool "landed rich-web-ui quest is exempt from chapter.missing_failure_modes"
    (not (List.mem "chapter.missing_failure_modes" landed_ui_design));
  assert_equal []
    (Chapter.check_chapter ~chapter_id:Chapter.Contract
       (mk_ctx ~domains:[] q_std))

let case_depends_on_cross_repo_chapter_checks _ =
  let base_q = mk_quest [ mk_node ~id:"node-dep-1" ~lane:"micro" () ] in
  let q = {
    base_q with
    Quest_spec.depends_on = [
      "margin:q-landed"; "margin:q-wip"; "margin:q-dead";
      "ghost:q1"; "moved:q1"; "margin:nope"; "margin:both";
    ];
  } in
  let resolver = function
    | "margin:q-landed" -> Dep_ref.Resolved Dep_ref.Target_landed
    | "margin:q-wip" -> Dep_ref.Resolved (Dep_ref.Target_unlanded "proposed")
    | "margin:q-dead" -> Dep_ref.Resolved Dep_ref.Target_canceled
    | "ghost:q1" -> Dep_ref.Missing_repo "ghost"
    | "moved:q1" -> Dep_ref.Missing_repo_path { repo = "moved"; root_path = "/no/dir" }
    | "margin:both" -> Dep_ref.Ambiguous_target
    | _ -> Dep_ref.Unknown_target in
  let fs = Chapter.check_quest ~chapter:Chapter.Scope (mk_ctx ~resolve_dep:(Some resolver) q) in
  let find_rule id = List.find_opt (fun (f : Chapter.finding) -> f.f_rule_id = id) fs in
  assert_bool "landed dep emits nothing"
    (not (List.exists (fun (f : Chapter.finding) -> f.f_evidence = Some "margin:q-landed") fs));
  assert_equal (Some Chapter.Minor) (Option.map (fun f -> f.Chapter.f_severity) (find_rule "chapter.dep_unlanded"));
  assert_equal (Some Chapter.Minor) (Option.map (fun f -> f.Chapter.f_severity) (find_rule "chapter.dep_canceled"));
  assert_equal (Some Chapter.Major) (Option.map (fun f -> f.Chapter.f_severity) (find_rule "chapter.dep_missing_repo"));
  assert_equal (Some Chapter.Major) (Option.map (fun f -> f.Chapter.f_severity) (find_rule "chapter.dep_missing_repo_path"));
  assert_equal (Some Chapter.Major) (Option.map (fun f -> f.Chapter.f_severity) (find_rule "chapter.dep_unknown_target"));
  assert_equal (Some Chapter.Major) (Option.map (fun f -> f.Chapter.f_severity) (find_rule "chapter.dep_ambiguous_target"));
  assert_bool "blocking on missing/unknown/ambiguous" (Chapter.has_blocking fs);
  let q_soft = { base_q with Quest_spec.depends_on = [ "margin:q-wip"; "margin:q-dead" ] } in
  let fs_soft = Chapter.check_quest ~chapter:Chapter.Scope (mk_ctx ~resolve_dep:(Some resolver) q_soft) in
  assert_bool "unlanded/canceled deps are non-blocking" (not (Chapter.has_blocking fs_soft))

let case_split_skill_wiring_lint _ =
  (* 1. Positive: Node A outputs SKILL.md + done_when tests skills install; downstream Node B outputs src/skills/skills.ml *)
  let a_split =
    mk_node ~id:"node-tutor-1-skill" ~node:"tutor.1" ~output:"skills/tutor/SKILL.md"
      ~done_when:"bp3 skills install registers tutor cleanly" () in
  let b_wire =
    mk_node ~id:"node-tutor-2-wire" ~node:"tutor.2" ~depends_on:[ "node-tutor-1-skill" ]
      ~output:"src/skills/skills.ml, test/unit/test_skills.ml" () in
  let fs_split = Chapter.check_chapter ~chapter_id:Chapter.Nodes (mk_ctx (mk_quest [ a_split; b_wire ])) in
  let split_f =
    List.find_opt (fun (f : Chapter.finding) -> f.f_rule_id = "chapter.split_skill_wiring") fs_split in
  (match split_f with
   | None -> assert_failure "expected chapter.split_skill_wiring finding on node-tutor-1-skill"
   | Some f ->
       assert_equal Chapter.Nodes f.f_chapter;
       assert_equal Chapter.Minor f.f_severity;
       assert_equal (Some "node-tutor-1-skill") f.f_evidence;
       assert_bool "message names downstream wiring node" (has f.f_message "node-tutor-2-wire"));
  assert_bool "chapter.split_skill_wiring is non-blocking" (not (Chapter.has_blocking fs_split));
  (* Also fires via prove_by (case-insensitive) and downstream dune wiring *)
  let a_prove =
    mk_node ~id:"node-tutor-1-skill" ~node:"tutor.1" ~output:"skills/tutor/SKILL.md"
      ~prove_by:[ "make check"; "./bin/bp3 SKILLS INSTALL" ] ~done_when:"green" () in
  let b_dune =
    mk_node ~id:"node-tutor-2-dune" ~node:"tutor.2" ~depends_on:[ "node-tutor-1-skill" ]
      ~output:"src/skills/dune" () in
  let fs_dune = Chapter.check_chapter ~chapter_id:Chapter.Nodes (mk_ctx (mk_quest [ a_prove; b_dune ])) in
  assert_bool "prove_by + downstream dune emits chapter.split_skill_wiring"
    (List.exists (fun (f : Chapter.finding) ->
       f.f_rule_id = "chapter.split_skill_wiring"
       && f.f_severity = Chapter.Minor
       && f.f_evidence = Some "node-tutor-1-skill"
       && has f.f_message "node-tutor-2-dune") fs_dune);
  (* 2. Negative: wiring in the SAME node -> stays quiet on chapter.split_skill_wiring *)
  let a_same =
    mk_node ~id:"node-tutor-1-same" ~node:"tutor.1"
      ~output:"skills/tutor/SKILL.md, src/skills/skills.ml"
      ~done_when:"bp3 skills install works" () in
  let fs_same = Chapter.check_chapter ~chapter_id:Chapter.Nodes (mk_ctx (mk_quest [ a_same ])) in
  assert_bool "same-node wiring stays quiet"
    (not (List.mem "chapter.split_skill_wiring" (rule_ids fs_same)));
  (* 3. Negative: wiring in an UPSTREAM node (direct & transitive) -> stays quiet *)
  let u_wire =
    mk_node ~id:"node-tutor-1-wire" ~node:"tutor.1" ~output:"src/skills/skills.ml" () in
  let u_mid =
    mk_node ~id:"node-tutor-2-docs" ~node:"tutor.2" ~depends_on:[ "node-tutor-1-wire" ]
      ~output:"docs/notes.md" () in
  let u_skill =
    mk_node ~id:"node-tutor-3-skill" ~node:"tutor.3" ~depends_on:[ "node-tutor-2-docs" ]
      ~output:"skills/tutor/SKILL.md" ~done_when:"bp3 skills install works" () in
  let fs_up = Chapter.check_chapter ~chapter_id:Chapter.Nodes (mk_ctx (mk_quest [ u_wire; u_mid; u_skill ])) in
  assert_bool "upstream wiring stays quiet"
    (not (List.mem "chapter.split_skill_wiring" (rule_ids fs_up)));
  (* 4. Negative: SKILL.md node without mentioning 'skills install' -> stays quiet *)
  let a_no_install =
    mk_node ~id:"node-tutor-1-skill" ~node:"tutor.1" ~output:"skills/tutor/SKILL.md"
      ~prove_by:[ "make check" ] ~done_when:"SKILL.md prose reviewed" () in
  let fs_no_install =
    Chapter.check_chapter ~chapter_id:Chapter.Nodes (mk_ctx (mk_quest [ a_no_install; b_wire ])) in
  assert_bool "node without skills install mention stays quiet"
    (not (List.mem "chapter.split_skill_wiring" (rule_ids fs_no_install)));
  (* 5. Negative: landed quest skips forward-only lint *)
  let fs_landed =
    Chapter.check_chapter ~chapter_id:Chapter.Nodes
      (mk_ctx (mk_quest ~status:(Some "landed") [ a_split; b_wire ])) in
  assert_bool "landed quest stays quiet"
    (not (List.mem "chapter.split_skill_wiring" (rule_ids fs_landed)))

let case_bp3_in_bp3_exempts_skills_ml_only _ =
  let n_skills_ml =
    mk_node ~id:"node-skill-reg" ~node:"skills.1"
      ~output:"skills/foo/SKILL.md, src/skills/skills.ml, test/unit/test_skills.ml" () in
  let n_dot_slash =
    mk_node ~id:"node-skill-dot" ~node:"skills.2"
      ~output:"./skills/foo/SKILL.md, ./src/skills/skills.ml" () in
  let n_extra_src =
    mk_node ~id:"node-skill-extra" ~node:"skills.3"
      ~output:"skills/foo/SKILL.md, src/skills/skills.ml, src/quest/main.ml" () in
  (* Non-bp3 repo (rc_bp3_in_bp3 = false): src/skills/skills.ml + SKILL.md blocks Major in both check_nodes and check_pre_grade *)
  let fs_host_nodes =
    Chapter.check_chapter ~chapter_id:Chapter.Nodes (mk_ctx ~bp3_in_bp3:false (mk_quest [ n_skills_ml ])) in
  assert_bool "non-bp3 repo blocks skills.ml + SKILL.md in check_nodes"
    (List.mem "chapter.skill_node_mixed" (rule_ids fs_host_nodes));
  let fs_host_pre =
    Chapter.check_pre_grade
      ~changed_files:[ "skills/foo/SKILL.md"; "src/skills/skills.ml" ]
      ~node_spec:n_skills_ml
      ~ctx:(mk_ctx ~bp3_in_bp3:false (mk_quest [ n_skills_ml ])) in
  assert_bool "non-bp3 repo blocks skills.ml + SKILL.md in check_pre_grade"
    (List.mem "chapter.skill_node_mixed" (rule_ids fs_host_pre));
  (* bp3-in-bp3 (rc_bp3_in_bp3 = true): src/skills/skills.ml + SKILL.md passes both check_nodes and check_pre_grade *)
  let fs_bp3_nodes =
    Chapter.check_chapter ~chapter_id:Chapter.Nodes
      (mk_ctx ~bp3_in_bp3:true (mk_quest [ n_skills_ml; n_dot_slash ])) in
  assert_bool "bp3_in_bp3 allows skills.ml + SKILL.md in check_nodes"
    (not (List.mem "chapter.skill_node_mixed" (rule_ids fs_bp3_nodes)));
  let fs_bp3_pre =
    Chapter.check_pre_grade
      ~changed_files:[ "skills/foo/SKILL.md"; "./src/skills/skills.ml"; "test/unit/test_skills.ml" ]
      ~node_spec:n_skills_ml
      ~ctx:(mk_ctx ~bp3_in_bp3:true (mk_quest [ n_skills_ml ])) in
  assert_bool "bp3_in_bp3 allows skills.ml + SKILL.md in check_pre_grade"
    (not (List.mem "chapter.skill_node_mixed" (rule_ids fs_bp3_pre)));
  (* bp3-in-bp3 STILL blocks any other src/ or scripts/ file alongside SKILL.md *)
  let fs_extra_nodes =
    Chapter.check_chapter ~chapter_id:Chapter.Nodes
      (mk_ctx ~bp3_in_bp3:true (mk_quest [ n_extra_src ])) in
  assert_bool "bp3_in_bp3 still blocks extra src/ file in check_nodes"
    (List.mem "chapter.skill_node_mixed" (rule_ids fs_extra_nodes));
  let fs_extra_pre =
    Chapter.check_pre_grade
      ~changed_files:[ "skills/foo/SKILL.md"; "src/skills/skills.ml"; "src/quest/main.ml" ]
      ~node_spec:n_extra_src
      ~ctx:(mk_ctx ~bp3_in_bp3:true (mk_quest [ n_extra_src ])) in
  assert_bool "bp3_in_bp3 still blocks extra src/ file in check_pre_grade"
    (List.mem "chapter.skill_node_mixed" (rule_ids fs_extra_pre))

let case_preflight_path_normalization_and_safety _ =
  (* Repeated leading './' is normalized once before invoking rc_file_exists *)
  let seen = ref [] in
  let mk_pf_quest files =
    let ch = Some {
      Quest_spec.ch_nodes = [];
      ch_shape = Some {
        sh_problem = Some "p"; sh_goal = Some "g"; sh_demo = [ "$ bp3 q r" ];
        sh_success_picture = [];
        sh_preflight_research = Some (Quest_spec.Preflight_full {
          pf_summary = "checked";
          pf_files_read = files;
          pf_sota_refs = [ { sr_source = "https://example.com/sota"; sr_takeaway = "pin shas" } ];
          pf_constraints_challenged = [];
        });
      };
      ch_scope = None; ch_contract = None; ch_design = None; ch_decisions = []; ch_red_chair = None;
    } in
    mk_quest ~chapters:ch [ mk_node ~lane:"micro" () ] in
  let q_norm = mk_pf_quest [ "src/a.ml"; "./src/a.ml"; "././src/b.ml" ] in
  let exists_fn rel =
    seen := rel :: !seen;
    rel = "src/a.ml" || rel = "src/b.ml" in
  let fs_ok =
    Chapter.check_chapter ~chapter_id:Chapter.Shape
      (mk_ctx ~file_exists:(Some exists_fn) q_norm) in
  assert_equal [] fs_ok;
  assert_equal [ "src/a.ml"; "src/a.ml"; "src/b.ml" ] (List.rev !seen);
  (* Unsafe paths ('.', './', '././', './.', '//', './/a.ml', interior '/./', trailing '/', '..')
     are rejected BEFORE calling rc_file_exists, while missing safe paths still fail *)
  let bad_paths = [
    "."; "./"; "././"; "./."; "src//a.ml"; ".//a.ml"; "src/./a.ml";
    "src/a.ml/"; "../escape.ml"; "./../escape.ml"; "/abs/a.ml";
  ] in
  let called_on_unsafe = ref [] in
  let fs_bad =
    Chapter.check_chapter ~chapter_id:Chapter.Shape
      (mk_ctx
         ~file_exists:(Some (fun rel -> called_on_unsafe := rel :: !called_on_unsafe; rel = "src/a.ml"))
         (mk_pf_quest (bad_paths @ [ "././src/missing.ml" ]))) in
  assert_equal [ "src/missing.ml" ] !called_on_unsafe;
  assert_equal (List.length bad_paths + 1) (List.length fs_bad);
  assert_bool "all findings are Major chapter.invalid_preflight_research"
    (List.for_all (fun (f : Chapter.finding) ->
       f.f_rule_id = "chapter.invalid_preflight_research"
       && f.f_severity = Chapter.Major) fs_bad)

let case_embedded_owner_signoff_lint _ =
  (* 1. Positive: forward-only code node embedding pre-code owner-signoff prose without gate ancestor -> Minor *)
  let ungated =
    mk_node ~id:"node-snap-1-capture" ~node:"snap.1"
      ~intent:"Before snap.1, require owner agreement on the snapshot retention contract." () in
  let fs_pos = Chapter.check_chapter ~chapter_id:Chapter.Nodes (mk_ctx (mk_quest [ ungated ])) in
  (match List.find_opt (fun (f : Chapter.finding) -> f.f_rule_id = "chapter.embedded_owner_signoff") fs_pos with
   | None -> assert_failure "expected chapter.embedded_owner_signoff on un-gated code node"
   | Some f ->
       assert_equal Chapter.Nodes f.f_chapter;
       assert_equal Chapter.Minor f.f_severity;
       assert_equal (Some "node-snap-1-capture") f.f_evidence);
  assert_bool "chapter.embedded_owner_signoff is non-blocking" (not (Chapter.has_blocking fs_pos));
  (* Must NOT fire inside check_pre_grade *)
  let pre_fs =
    Chapter.check_pre_grade ~changed_files:[ "src/a.ml" ] ~node_spec:ungated
      ~ctx:(mk_ctx (mk_quest [ ungated ])) in
  assert_bool "check_pre_grade stays quiet on embedded_owner_signoff"
    (not (List.mem "chapter.embedded_owner_signoff" (rule_ids pre_fs)));
  (* 2. Negative: direct human-gate ancestor suppresses finding *)
  let hgate = mk_node ~id:"node-gate-1-signoff" ~node:"gate.1" ~kind:Store.Human_gate () in
  let gated_direct =
    mk_node ~id:"node-snap-1-capture" ~node:"snap.1" ~depends_on:[ "node-gate-1-signoff" ]
      ~intent:"Before snap.1, require owner agreement on the snapshot retention contract." () in
  let fs_gate =
    Chapter.check_chapter ~chapter_id:Chapter.Nodes (mk_ctx (mk_quest [ hgate; gated_direct ])) in
  assert_bool "human-gate ancestor clears embedded_owner_signoff"
    (not (List.mem "chapter.embedded_owner_signoff" (rule_ids fs_gate)));
  (* 3. Negative: transitive human-actor ancestor suppresses finding *)
  let hactor = mk_node ~id:"node-actor-1-auth" ~node:"actor.1" ~kind:Store.Human_actor () in
  let mid = mk_node ~id:"node-prep-1-setup" ~node:"prep.1" ~depends_on:[ "node-actor-1-auth" ] () in
  let gated_trans =
    mk_node ~id:"node-snap-2-write" ~node:"snap.2" ~depends_on:[ "node-prep-1-setup" ]
      ~tldr:(Some "Get owner approval before writing snapshot artifacts.") () in
  let fs_actor =
    Chapter.check_chapter ~chapter_id:Chapter.Nodes (mk_ctx (mk_quest [ hactor; mid; gated_trans ])) in
  assert_bool "transitive human-actor ancestor clears embedded_owner_signoff"
    (not (List.mem "chapter.embedded_owner_signoff" (rule_ids fs_actor)));
  (* 4. Negative: backticked code tokens and descriptive non-imperative prose stay quiet *)
  let code_tok =
    mk_node ~id:"node-lint-1-signoff" ~node:"lint.1"
      ~intent:"Validate `owner_signoff` and `require owner agreement` helpers in advisory pre-code owner-signoff lint."
      ~tldr:(Some "Add advisory `owner_signoff` lint for un-gated pre-code signoff prose.") () in
  let fs_code = Chapter.check_chapter ~chapter_id:Chapter.Nodes (mk_ctx (mk_quest [ code_tok ])) in
  assert_bool "backticked owner_signoff and descriptive lint prose stay quiet"
    (not (List.mem "chapter.embedded_owner_signoff" (rule_ids fs_code)));
  (* 5. Negative: non-code nodes and historical landed quests stay quiet *)
  let research_n =
    mk_node ~id:"node-res-1-spike" ~node:"res.1" ~kind:Store.Research
      ~intent:"Before coding, require owner agreement on tradeoffs." () in
  let fs_res = Chapter.check_chapter ~chapter_id:Chapter.Nodes (mk_ctx (mk_quest [ research_n ])) in
  assert_bool "research node stays quiet"
    (not (List.mem "chapter.embedded_owner_signoff" (rule_ids fs_res)));
  let fs_landed =
    Chapter.check_chapter ~chapter_id:Chapter.Nodes (mk_ctx (mk_quest ~status:(Some "landed") [ ungated ])) in
  assert_bool "landed quest stays quiet"
    (not (List.mem "chapter.embedded_owner_signoff" (rule_ids fs_landed)));
  (* 6. Lifted ancestors_of + render_json file/digest fields *)
  let up = Chapter.ancestors_of [ hactor; mid; gated_trans ] "node-snap-2-write" in
  assert_bool "ancestors_of includes direct dep" (Hashtbl.mem up "node-prep-1-setup");
  assert_bool "ancestors_of includes transitive dep" (Hashtbl.mem up "node-actor-1-auth");
  assert_bool "ancestors_of excludes self" (not (Hashtbl.mem up "node-snap-2-write"));
  let j =
    Chapter.render_json ~file:"/tmp/demo/quest.red-ink.json" ~digest:"deadbeef"
      ~quest:"demo" ~chapter_opt:None ~lifecycle:None [] in
  assert_equal (`String "/tmp/demo/quest.red-ink.json") (Yojson.Safe.Util.member "file" j);
  assert_equal (`String "deadbeef") (Yojson.Safe.Util.member "digest" j)

let case_blueprint_radii _ =
  let design raw = Result.get_ok (Json_decode.run_string Quest_spec.decode_design_chapter raw) in
  let d = design (Printf.sprintf
    {|{"blueprint":{"pin":{"path":"blueprints/blueprint.v1.json","sha256":"%s"}},"correctness_radius":"low"}|}
    (String.make 64 'a')) in
  let local = design {|{"perf_radius":"high"}|} in
  let rated = mk_node ~chapters:(Some {nc_contract=None; nc_design=Some local; nc_decisions=[]}) () in
  let check nodes =
    let q = mk_quest nodes in
    let ctx = mk_ctx ~file_exists:(Some (fun _ -> assert_failure "no blob lookup"))
      {q with chapters={q.chapters with ch_design=Some d}} in
    Chapter.check_design ctx in
  assert_equal [] (check [rated]);
  let fs = check [rated;mk_node ~id:"node-help-1-text" ()] in
  assert_equal ["chapter.missing_perf_radius"] (rule_ids fs);
  assert_bool "sibling does not fill gap" (Chapter.has_blocking fs)

let case_prove_by_lint _ =
  (* 1. Legacy array on proposed quest -> Major chapter.legacy_prove_by *)
  let legacy_n = mk_node ~id:"node-leg-1-check" ~node:"leg.1" ~prove_by:[ "make check" ] ~pb_legacy:true () in
  let fs_leg = Chapter.check_chapter ~chapter_id:Chapter.Nodes (mk_ctx (mk_quest [ legacy_n ])) in
  assert_bool "proposed legacy array flags chapter.legacy_prove_by"
    (List.exists (fun (f : Chapter.finding) ->
       f.f_rule_id = "chapter.legacy_prove_by" && f.f_severity = Chapter.Major
       && f.f_evidence = Some "node-leg-1-check") fs_leg);
  assert_bool "chapter.legacy_prove_by is blocking" (Chapter.has_blocking fs_leg);
  (* 2. Landed and canceled quests are exempt *)
  let fs_landed =
    Chapter.check_chapter ~chapter_id:Chapter.Nodes
      (mk_ctx (mk_quest ~status:(Some "landed") [ legacy_n ])) in
  assert_equal [] (List.filter (fun (f : Chapter.finding) ->
    f.f_rule_id = "chapter.legacy_prove_by" || f.f_rule_id = "chapter.invalid_prove_by_cmd") fs_landed);
  let fs_canceled =
    Chapter.check_chapter ~chapter_id:Chapter.Nodes
      (mk_ctx (mk_quest ~status:(Some "canceled") [ legacy_n ])) in
  assert_equal [] (List.filter (fun (f : Chapter.finding) ->
    f.f_rule_id = "chapter.legacy_prove_by" || f.f_rule_id = "chapter.invalid_prove_by_cmd") fs_canceled);
  (* 3. Code node malformed cmds: blank, LF, CR, outer whitespace, duplicates -> Major chapter.invalid_prove_by_cmd *)
  let bad_cmds =
    mk_node ~id:"node-cmd-1-bad" ~node:"cmd.1"
      ~prove_by:[ "   "; "echo a\necho b"; "echo a\recho b"; " make check"; "make check "; "dune test"; "dune test" ]
      ~pb_legacy:false () in
  let fs_bad = Chapter.check_chapter ~chapter_id:Chapter.Nodes (mk_ctx (mk_quest [ bad_cmds ])) in
  let inv = List.filter (fun (f : Chapter.finding) -> f.f_rule_id = "chapter.invalid_prove_by_cmd") fs_bad in
  assert_equal 6 (List.length inv);
  assert_bool "all invalid_prove_by_cmd findings are Major"
    (List.for_all (fun (f : Chapter.finding) -> f.f_severity = Chapter.Major) inv);
  assert_bool "duplicate finding mentions dune test"
    (List.exists (fun (f : Chapter.finding) ->
       f.f_evidence = Some "node-cmd-1-bad:dune test" && Util.contains_sub f.f_message "duplicates") inv);
  (* 4. Valid shell syntax with parens/quotes/periods and gate-only cmds: [] stay quiet *)
  let valid_shell =
    mk_node ~id:"node-cmd-2-shell" ~node:"cmd.2"
      ~prove_by:[ "sh -c '(cd a && make)'"; {|echo "Done."|}; "dune exec test/unit/test_chapter.exe" ]
      ~checks:[ "Verify edge cases manually." ] ~pb_legacy:false () in
  let gate_only =
    mk_node ~id:"node-cmd-3-gate" ~node:"cmd.3" ~prove_by:[]
      ~checks:[ "Verify behavior under cold grade." ] ~pb_legacy:false () in
  let fs_ok =
    Chapter.check_chapter ~chapter_id:Chapter.Nodes (mk_ctx (mk_quest [ valid_shell; gate_only ])) in
  assert_equal [] (List.filter (fun (f : Chapter.finding) ->
    f.f_rule_id = "chapter.legacy_prove_by" || f.f_rule_id = "chapter.invalid_prove_by_cmd") fs_ok);
  (* 5. Non-code nodes are exempt from chapter.invalid_prove_by_cmd *)
  let non_code =
    mk_node ~id:"node-res-1-probe" ~node:"res.1" ~kind:Store.Research
      ~prove_by:[ " line 1\nline 2 "; "dup"; "dup" ] ~pb_legacy:false () in
  let fs_nc = Chapter.check_chapter ~chapter_id:Chapter.Nodes (mk_ctx (mk_quest [ non_code ])) in
  assert_bool "non-code node exempt from invalid_prove_by_cmd"
    (not (List.mem "chapter.invalid_prove_by_cmd" (rule_ids fs_nc)));
  (* 6. mentions_skills_install also triggers via pb_checks alone *)
  let skill_via_checks =
    mk_node ~id:"node-skill-checks" ~node:"sk.1" ~output:"skills/foo/SKILL.md"
      ~prove_by:[] ~checks:[ "Verify bp3 skills install updates ~/.gemini" ] ~done_when:"green" () in
  let wire_later =
    mk_node ~id:"node-wire-checks" ~node:"sk.2" ~output:"src/skills/skills.ml" () in
  let fs_sk =
    Chapter.check_chapter ~chapter_id:Chapter.Nodes (mk_ctx (mk_quest [ skill_via_checks; wire_later ])) in
  assert_bool "pb_checks skills install triggers chapter.split_skill_wiring"
    (List.mem "chapter.split_skill_wiring" (rule_ids fs_sk))

let case_intermediate_gate_pin_lint _ =
  let two_tier = Some ("make check-full", Some "make check") in
  let single_tier = Some ("make check-full", None) in
  let mid_full =
    mk_node ~id:"node-core-1-mid" ~node:"core.1"
      ~prove_by:[ "make check-full"; "opam exec -- make check-full"; "./scripts/receipt"; "dune test" ]
      ~checks:[ "unit ok" ] () in
  let tail_full =
    mk_node ~id:"node-core-2-tail" ~node:"core.2" ~depends_on:[ "node-core-1-mid" ]
      ~prove_by:[ "make check-full"; "./scripts/receipt" ] ~checks:[ "tail ok" ] () in
  let trailing_actor =
    mk_node ~id:"node-ack-1-owner" ~node:"ack.1" ~kind:Store.Human_actor
      ~depends_on:[ "node-core-2-tail" ] ~prove_by:[ "make check-full" ] () in
  let q = mk_quest [ mid_full; tail_full; trailing_actor ] in
  (* 1. Two-tier repo flags intermediate pins (full gate, opam exec alias, ./scripts/receipt) as Major;
        tail code node (even before human-actor) and non-code node stay clean *)
  let fs =
    Chapter.check_chapter ~chapter_id:Chapter.Nodes (mk_ctx ~execution_gates:two_tier q) in
  let pins =
    List.filter (fun (f : Chapter.finding) -> f.f_rule_id = "chapter.intermediate_pins_full_gate") fs in
  assert_equal 3 (List.length pins);
  assert_bool "all intermediate gate pin findings are Major"
    (List.for_all (fun (f : Chapter.finding) -> f.f_severity = Chapter.Major) pins);
  assert_bool "flags literal make check-full on intermediate"
    (List.exists (fun (f : Chapter.finding) -> f.f_evidence = Some "node-core-1-mid:make check-full") pins);
  assert_bool "flags opam exec alias on intermediate"
    (List.exists (fun (f : Chapter.finding) -> f.f_evidence = Some "node-core-1-mid:opam exec -- make check-full") pins);
  assert_bool "flags ./scripts/receipt on intermediate"
    (List.exists (fun (f : Chapter.finding) -> f.f_evidence = Some "node-core-1-mid:./scripts/receipt") pins);
  assert_bool "does not flag tail code node or non-code node"
    (not (List.exists (fun (f : Chapter.finding) ->
            match f.f_evidence with
            | Some ev -> has ev "node-core-2-tail" || has ev "node-ack-1-owner"
            | None -> false) pins));
  (* 2. Intermediate node with gate-only cmds:[] or focused unit cmd stays clean *)
  let mid_clean =
    mk_node ~id:"node-core-1-mid" ~node:"core.1"
      ~prove_by:[ "make check" ] ~checks:[ "unit ok" ] () in
  let fs_clean =
    Chapter.check_chapter ~chapter_id:Chapter.Nodes
      (mk_ctx ~execution_gates:two_tier (mk_quest [ mid_clean; tail_full ])) in
  assert_bool "clean intermediate + full tail emits no intermediate_pins_full_gate"
    (not (List.mem "chapter.intermediate_pins_full_gate" (rule_ids fs_clean)));
  (* 3. Single-tier repo (fast_gate=None) and unset rc_execution_gates are exempt *)
  let fs_single =
    Chapter.check_chapter ~chapter_id:Chapter.Nodes (mk_ctx ~execution_gates:single_tier q) in
  assert_bool "single-tier exempt"
    (not (List.mem "chapter.intermediate_pins_full_gate" (rule_ids fs_single)));
  let fs_none =
    Chapter.check_chapter ~chapter_id:Chapter.Nodes (mk_ctx ~execution_gates:None q) in
  assert_bool "unset execution_gates exempt"
    (not (List.mem "chapter.intermediate_pins_full_gate" (rule_ids fs_none)));
  (* 4. Landed and canceled quests are exempt *)
  let fs_landed =
    Chapter.check_chapter ~chapter_id:Chapter.Nodes
      (mk_ctx ~execution_gates:two_tier (mk_quest ~status:(Some "landed") [ mid_full; tail_full ])) in
  assert_bool "landed quest exempt"
    (not (List.mem "chapter.intermediate_pins_full_gate" (rule_ids fs_landed)));
  let fs_canceled =
    Chapter.check_chapter ~chapter_id:Chapter.Nodes
      (mk_ctx ~execution_gates:two_tier (mk_quest ~status:(Some "canceled") [ mid_full; tail_full ])) in
  assert_bool "canceled quest exempt"
    (not (List.mem "chapter.intermediate_pins_full_gate" (rule_ids fs_canceled)))

let () =
  run_test_tt_main
    ("chapter" >::: [
       "case_intermediate_gate_pin_lint" >:: case_intermediate_gate_pin_lint;
       "case_prove_by_lint" >:: case_prove_by_lint;
       "case_blueprint_radii" >:: case_blueprint_radii;
       "case_embedded_owner_signoff_lint" >:: case_embedded_owner_signoff_lint;
       "case_preflight_path_normalization_and_safety" >:: case_preflight_path_normalization_and_safety;
       "case_bp3_in_bp3_exempts_skills_ml_only" >:: case_bp3_in_bp3_exempts_skills_ml_only;
       "case_split_skill_wiring_lint" >:: case_split_skill_wiring_lint;
       "case_domain_alpha_contract_and_failure_mode_gates" >:: case_domain_alpha_contract_and_failure_mode_gates;
       "case_depends_on_cross_repo_chapter_checks" >:: case_depends_on_cross_repo_chapter_checks;
       "case_ticket_50_node_blast_wide_advisory" >:: case_ticket_50_node_blast_wide_advisory;
       "case_avoided_alias_ignores_inline_code_and_slash_commands" >:: case_avoided_alias_ignores_inline_code_and_slash_commands;
       "case_alpha_micro_is_minimal_and_uncited_stale_claims_stay_quiet" >:: case_alpha_micro_is_minimal_and_uncited_stale_claims_stay_quiet;
       "case_standard_and_prod_lifecycle_chapter_requirements" >:: case_standard_and_prod_lifecycle_chapter_requirements;
       "case_red_chair_findings_open_questions_stale_citations_and_aliases" >:: case_red_chair_findings_open_questions_stale_citations_and_aliases;
       "case_node_fanout_large_emits_minor_hint" >:: case_node_fanout_large_emits_minor_hint;
       "case_craft_rule_id_check_in_red_chair" >:: case_craft_rule_id_check_in_red_chair;
       "case_node_chapters_avoided_aliases_checked" >:: case_node_chapters_avoided_aliases_checked;
       "case_preflight_red_ink_dims_node_tldr_and_vague_names" >:: case_preflight_red_ink_dims_node_tldr_and_vague_names;
       QCheck_ounit.to_ounit2_test law_check_quest_equals_concat_of_check_chapter;
       QCheck_ounit.to_ounit2_test law_pre_grade_blocks_iff_skill_code_mix_or_open_critical;
     ])
