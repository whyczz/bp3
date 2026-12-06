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

let mk_node ?(id = "n1") ?(lane = "micro") ?(output = "src/a.ml") ?(intent = "do work") ?(chapters = None) () =
  {
    Quest_spec.id;
    node = id;
    title = "Node " ^ id;
    kind = Store.Code;
    lane;
    depends_on = [];
    intent;
    output;
    acceptance = { objective = "obj"; prove_by = [ "make check" ]; done_when = "green"; trace = [] };
    target = None;
    max_iterations = None;
    notes = [];
    chapters;
  }

let mk_quest ?(title = "Demo") ?(tldr = "Summary") ?(chapters = None) ?(blast_radius = None) nodes =
  let ch =
    match chapters with
    | Some c -> { c with Quest_spec.ch_nodes = nodes }
    | None ->
        {
          Quest_spec.ch_nodes = nodes;
          ch_shape = None;
          ch_scope = None;
          ch_contract = None;
          ch_design = None;
          ch_decisions = [];
          ch_red_chair = None;
        } in
  {
    Quest_spec.version = 1;
    quest = "demo";
    status = Some "proposed";
    date = Some "2026-12-02";
    title;
    tldr;
    goal_type = "default";
    bump = "minor";
    home_repo = "demo";
    lifecycle = Some Backpack.Alpha;
    blast_radius;
    depends_on = [];
    chapters = ch;
  }

let mk_ctx ?(today = "2026-12-02") ?(lifecycle = Some (Backpack.Alpha, Quest_spec.Repo_src))
    ?(context = Some sample_gctx) quest =
  {
    Chapter.rc_today = today;
    rc_lifecycle = lifecycle;
    rc_context = context;
    rc_quest = quest;
    rc_map_owns = [];
    rc_landed_nodes = [];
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
    ch_shape = Some { sh_problem = Some "p"; sh_goal = Some "g"; sh_success_picture = [ "ok" ] };
    ch_scope = Some { sc_in = [ "in1" ]; sc_out = [ "out1" ] };
    ch_contract = Some { ct_inputs = [ "in" ]; ct_outputs = [ "out" ]; ct_error_codes = [ "E_USAGE" ] };
    ch_design = Some {
      ds_summary = Some "clean";
      ds_data_models = [ "t" ]; ds_state_machine = []; ds_functions = [ "f" ];
      ds_pseudocode = [];
      ds_diagrams = [];
      ds_alternatives = [ { alt_option = "alt"; alt_why_rejected = "no" } ];
      ds_failure_modes = [ { fm_scenario = "fail"; fm_mitigation = "retry" } ];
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
  QCheck2.Test.make ~count:150 ~name:"law_check_quest_equals_concat_of_check_chapter"
    (pair lc_gen lane_gen)
    (fun (lc, lane) ->
      let q = mk_quest [ mk_node ~lane () ] in
      let ctx = mk_ctx ~lifecycle:lc q in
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
      ds_functions = []; ds_pseudocode = []; ds_diagrams = [];
      ds_alternatives = []; ds_failure_modes = [];
    };
    nc_decisions = [];
  } in
  let q = mk_quest [ mk_node ~id:"node-nc" ~chapters:(Some nc) () ] in
  let fs = Chapter.check_chapter ~chapter_id:Chapter.Nodes (mk_ctx q) in
  assert_bool "detects avoided alias inside node.chapters.contract"
    (List.mem "chapter.avoided_term_alias" (rule_ids fs))

let () =
  run_test_tt_main
    ("chapter" >::: [
       "case_alpha_micro_is_minimal_and_uncited_stale_claims_stay_quiet" >:: case_alpha_micro_is_minimal_and_uncited_stale_claims_stay_quiet;
       "case_standard_and_prod_lifecycle_chapter_requirements" >:: case_standard_and_prod_lifecycle_chapter_requirements;
       "case_red_chair_findings_open_questions_stale_citations_and_aliases" >:: case_red_chair_findings_open_questions_stale_citations_and_aliases;
       "case_node_fanout_large_emits_minor_hint" >:: case_node_fanout_large_emits_minor_hint;
       "case_craft_rule_id_check_in_red_chair" >:: case_craft_rule_id_check_in_red_chair;
       "case_node_chapters_avoided_aliases_checked" >:: case_node_chapters_avoided_aliases_checked;
       QCheck_ounit.to_ounit2_test law_check_quest_equals_concat_of_check_chapter;
       QCheck_ounit.to_ounit2_test law_pre_grade_blocks_iff_skill_code_mix_or_open_critical;
     ])
