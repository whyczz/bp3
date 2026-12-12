(* Unit tests for src/registry/ (bp3_registry: pure Registry core + SQLite Registry_store). *)
open OUnit2

let with_temp_dir f =
  let d = Filename.temp_dir "bp3-test-registry." "" in
  let rec rm_rf p =
    match Unix.lstat p with
    | { Unix.st_kind = Unix.S_DIR; _ } ->
        Array.iter
          (fun e -> rm_rf (Filename.concat p e))
          (try Sys.readdir p with Sys_error _ -> [||]);
        (try Unix.rmdir p with Unix.Unix_error _ -> ())
    | _ -> (try Unix.unlink p with Unix.Unix_error _ -> ())
    | exception Unix.Unix_error _ -> () in
  Fun.protect ~finally:(fun () -> rm_rf d) (fun () -> f d)

let mk_target ?promote_from ?(human = false) ?(kind = Backpack.Local_service)
    ?(trigger = Backpack.On_release) name : Backpack.deploy_target =
  {
    dt_name = name;
    dt_kind = kind;
    dt_trigger = trigger;
    dt_promote_from = promote_from;
    dt_deploy_cmd = [ "make"; "deploy-" ^ name ];
    dt_verify_cmd = Some [ "make"; "verify-" ^ name ];
    dt_rollback_cmd = Some [ "make"; "rollback-" ^ name ];
    dt_env = [];
    dt_ref_env = Some "TO";
    dt_requires_human_in_beta_prod = human;
  }

let mk_row ?(id = 1) ?(repo_id = 1) ?(repo = "predictor") ?(target = "demo")
    ?(kind = "local_service") ?ref_tag ?commit_sha ?(status = "ok")
    ?(exit_code = 0) () : Registry.deployment_row =
  {
    dr_id = id;
    dr_repo_id = repo_id;
    dr_repo_name = repo;
    dr_target = target;
    dr_kind = kind;
    dr_ref_tag = ref_tag;
    dr_commit_sha = commit_sha;
    dr_status = status;
    dr_exit_code = exit_code;
    dr_triggered_by = "registry_up";
    dr_detail = "ok";
    dr_created_at = "2026-12-12T00:00:00Z";
  }

let case_names_reserved_and_error_codes _ =
  assert_equal "registry" Names.door_registry;
  assert_bool "registry in all_doors" (List.mem "registry" Names.all_doors);
  assert_bool "registry in reserved_slugs" (List.mem "registry" Store.reserved_slugs);
  assert_equal "E_BUILD_FAILED" Names.e_build_failed;
  assert_equal "E_DEPLOY_FAILED" Names.e_deploy_failed;
  assert_equal "E_PROMOTE_UNMET" Names.e_promote_unmet

let case_entry_projection_and_type_filter _ =
  let plain = Backpack.default_config ~repo:"bp3" ~target:"master" ~lifecycle:Backpack.Alpha () in
  assert_equal None (Registry.entry_of_backpack ~repo_id:1 ~name:"bp3" ~root:"/r/bp3" ~summary:"" plain);
  let tool_cfg =
    Backpack.default_config ~repo:"margin" ~target:"master" ~lifecycle:Backpack.Alpha
      ~domains:[ Backpack.Llm_tool ] ~provides:[ "hci:canvas:excalidraw" ] () in
  let tool_e =
    match Registry.entry_of_backpack ~repo_id:2 ~name:"margin" ~root:"/r/margin" ~summary:"Canvas HCI" tool_cfg with
    | Some e -> e
    | None -> assert_failure "expected tool entry" in
  assert_equal [ Registry.Type_tool ] tool_e.re_types;
  assert_equal [ "local_tool" ] (List.map (fun t -> t.Registry.ts_name) tool_e.re_targets);
  let svc_cfg =
    Backpack.default_config ~repo:"predictor" ~target:"master" ~lifecycle:Backpack.Beta
      ~deployment:{ dm_targets = [ mk_target "demo"; mk_target ~promote_from:"demo" ~human:true ~kind:Backpack.Remote_service ~trigger:Backpack.Manual "prod" ] }
      () in
  let svc_e =
    match Registry.entry_of_backpack ~repo_id:3 ~name:"predictor" ~root:"/r/predictor" ~summary:"Trading svc" svc_cfg with
    | Some e -> e
    | None -> assert_failure "expected service entry" in
  assert_equal [ Registry.Type_service ] svc_e.re_types;
  assert_equal [ "demo"; "prod" ] (List.map (fun t -> t.Registry.ts_name) svc_e.re_targets);
  let dual_cfg =
    Backpack.default_config ~repo:"dual" ~target:"master" ~lifecycle:Backpack.Alpha
      ~domains:[ Backpack.Llm_tool ]
      ~deployment:{ dm_targets = [ mk_target "demo" ] } () in
  let dual_e =
    match Registry.entry_of_backpack ~repo_id:4 ~name:"dual" ~root:"/r/dual" ~summary:"Both" dual_cfg with
    | Some e -> e
    | None -> assert_failure "expected dual entry" in
  assert_equal [ Registry.Type_tool; Registry.Type_service ] dual_e.re_types;
  assert_equal [ "local_tool"; "demo" ] (List.map (fun t -> t.Registry.ts_name) dual_e.re_targets);
  let all = [ tool_e; svc_e; dual_e ] in
  assert_equal [ "margin"; "dual" ]
    (List.map (fun e -> e.Registry.re_name) (Registry.filter_by_type (Some Registry.Type_tool) all));
  assert_equal [ "predictor"; "dual" ]
    (List.map (fun e -> e.Registry.re_name) (Registry.filter_by_type (Some Registry.Type_service) all))

let case_capability_matching_and_find_ranking _ =
  assert_equal (Some Registry.Match_exact)
    (Registry.match_capability ~pattern:"hci:canvas:excalidraw" "hci:canvas:excalidraw");
  assert_equal None
    (Registry.match_capability ~pattern:"hci:canvas" "hci:canvas:excalidraw");
  assert_equal (Some Registry.Match_prefix)
    (Registry.match_capability ~pattern:"hci:*" "hci:canvas:excalidraw");
  assert_equal (Some Registry.Match_prefix)
    (Registry.match_capability ~pattern:"hci:canvas:*" "hci:canvas:excalidraw");
  assert_equal None
    (Registry.match_capability ~pattern:"*" "hci:canvas:excalidraw");
  assert_equal (Some Registry.Match_exact)
    (Registry.match_provides ~pattern:"hci:canvas:excalidraw" [ "hci:doc:md"; "hci:canvas:excalidraw" ]);
  let mk_m name wired kind =
    {
      Registry.fm_name = name;
      fm_types = [ Registry.Type_tool ];
      fm_state = (if wired then "ok" else "missing");
      fm_wired = wired;
      fm_bin = Some name;
      fm_bin_resolved = Some ("/bin/" ^ name);
      fm_provides = [ "hci:canvas:excalidraw" ];
      fm_summary = name;
      fm_teach_cmd = Some ("bp3 tool teach " ^ name);
      fm_remediation_cmd = (if wired then None else Some ("bp3 registry up " ^ name));
      fm_match_kind = kind;
    } in
  let ranked =
    Registry.rank_find_matches [
      mk_m "z-kw" true Registry.Match_keyword;
      mk_m "a-exact-unwired" false Registry.Match_exact;
      mk_m "b-prefix-wired" true Registry.Match_prefix;
      mk_m "m-exact-wired" true Registry.Match_exact;
      mk_m "a-exact-wired" true Registry.Match_exact;
    ] in
  assert_equal [ "a-exact-wired"; "m-exact-wired"; "a-exact-unwired"; "b-prefix-wired"; "z-kw" ]
    (List.map (fun m -> m.Registry.fm_name) ranked);
  let j_ambig = Registry.find_to_json ~provides_mode:true [ mk_m "a" true Registry.Match_exact; mk_m "b" true Registry.Match_exact ] in
  assert_equal (`Bool true) (Yojson.Safe.Util.member "ambiguous" j_ambig);
  assert_equal (`Int 2) (Yojson.Safe.Util.member "count" j_ambig);
  let j_single = Registry.find_to_json ~provides_mode:true [ mk_m "a" true Registry.Match_exact ] in
  assert_equal (`Bool false) (Yojson.Safe.Util.member "ambiguous" j_single);
  let j_kw = Registry.find_to_json ~provides_mode:false [ mk_m "a" true Registry.Match_keyword; mk_m "b" true Registry.Match_keyword ] in
  assert_equal (`Bool false) (Yojson.Safe.Util.member "ambiguous" j_kw)

let case_inspect_and_plan_all_transitions _ =
  let root = "/Users/dev/m/margin" in
  let exp = "/Users/dev/m/margin/bin/margin" in
  (* Missing -> create *)
  assert_equal (Registry.Link_missing, Registry.Link_create)
    (Registry.inspect_and_plan ~force:false ~repo_root:root ~expected:exp Registry.Dest_missing);
  (* Real dir -> ALWAYS refused even with force=true *)
  (match Registry.inspect_and_plan ~force:true ~repo_root:root ~expected:exp Registry.Dest_dir with
   | Registry.Link_conflict, Registry.Link_refuse _ -> ()
   | _ -> assert_failure "real dir must always be refused even with --force");
  (* Foreign regular file -> refused without force, replaced with force *)
  (match Registry.inspect_and_plan ~force:false ~repo_root:root ~expected:exp Registry.Dest_file with
   | Registry.Link_conflict, Registry.Link_refuse _ -> ()
   | _ -> assert_failure "foreign file must be refused without --force");
  assert_equal (Registry.Link_conflict, Registry.Link_replace)
    (Registry.inspect_and_plan ~force:true ~repo_root:root ~expected:exp Registry.Dest_file);
  (* Broken symlink -> auto-replaced even without force *)
  assert_equal (Registry.Link_broken, Registry.Link_replace)
    (Registry.inspect_and_plan ~force:false ~repo_root:root ~expected:exp
       (Registry.Dest_symlink { target = "/dead/uv/be"; target_exists = false }));
  (* Exact live symlink -> ok / skip *)
  assert_equal (Registry.Link_ok, Registry.Link_skip)
    (Registry.inspect_and_plan ~force:false ~repo_root:root ~expected:exp
       (Registry.Dest_symlink { target = exp; target_exists = true }));
  (* Drifted symlink inside same repo root -> drifted / auto-replace *)
  assert_equal (Registry.Link_drifted, Registry.Link_replace)
    (Registry.inspect_and_plan ~force:false ~repo_root:root ~expected:exp
       (Registry.Dest_symlink { target = "/Users/dev/m/margin/old/margin"; target_exists = true }));
  (* Foreign live symlink -> conflict; refused without force, replaced with force *)
  (match Registry.inspect_and_plan ~force:false ~repo_root:root ~expected:exp
           (Registry.Dest_symlink { target = "/Users/dev/.local/share/uv/be"; target_exists = true }) with
   | Registry.Link_conflict, Registry.Link_refuse _ -> ()
   | _ -> assert_failure "foreign live symlink must be refused without --force");
  assert_equal (Registry.Link_conflict, Registry.Link_replace)
    (Registry.inspect_and_plan ~force:true ~repo_root:root ~expected:exp
       (Registry.Dest_symlink { target = "/Users/dev/.local/share/uv/be"; target_exists = true }))

let case_classify_skill_per_repo_ownership _ =
  assert_equal Registry.Skill_missing (Registry.classify_skill ~repo:"book-eater" None);
  let owned = Tool.render_teach_skill ~name:"book-eater" ~description:"desc" ~body:"# hi\n" in
  assert_equal Registry.Skill_ok (Registry.classify_skill ~repo:"book-eater" (Some owned));
  let other_owned = Tool.render_teach_skill ~name:"margin" ~description:"desc" ~body:"# hi\n" in
  assert_equal Registry.Skill_conflict (Registry.classify_skill ~repo:"book-eater" (Some other_owned));
  assert_equal Registry.Skill_conflict (Registry.classify_skill ~repo:"book-eater" (Some "# hand-written skill\n"))

let case_service_lifecycle_gate_and_promote_verification _ =
  let prod = mk_target ~promote_from:"demo" ~human:true ~kind:Backpack.Remote_service ~trigger:Backpack.Manual "prod" in
  let demo = mk_target ~human:false "demo" in
  (* Alpha allows auto even when requires_human_in_beta_prod=true *)
  assert_equal (Ok ()) (Registry.check_gate ~lifecycle:Backpack.Alpha ~decider:"agent" prod);
  (* Beta & Prod refuse non-human when requires_human_in_beta_prod=true *)
  (match Registry.check_gate ~lifecycle:Backpack.Beta ~decider:"agent" prod with
   | Error (code, _) -> assert_equal Names.e_human_required code
   | Ok () -> assert_failure "expected E_HUMAN_REQUIRED in beta");
  (match Registry.check_gate ~lifecycle:Backpack.Prod ~decider:"human-approved-llm-yolo" prod with
   | Error (code, _) -> assert_equal Names.e_human_required code
   | Ok () -> assert_failure "expected E_HUMAN_REQUIRED in prod for yolo");
  assert_equal (Ok ()) (Registry.check_gate ~lifecycle:Backpack.Prod ~decider:"human" prod);
  assert_equal (Ok ()) (Registry.check_gate ~lifecycle:Backpack.Prod ~decider:"agent" demo);
  (* promote_from checks *)
  assert_equal (Ok ()) (Registry.check_promote ~force:false ~target:demo ~ref_tag:(Some "v1.0.0") ~commit_sha:(Some "aaa") None);
  (match Registry.check_promote ~force:false ~target:prod ~ref_tag:(Some "v1.0.0") ~commit_sha:(Some "aaa") None with
   | Error (code, _) -> assert_equal Names.e_promote_unmet code
   | Ok () -> assert_failure "expected E_PROMOTE_UNMET when demo never deployed");
  let failed_demo = mk_row ~status:"failed" ~ref_tag:"v1.0.0" ~commit_sha:"aaa" () in
  (match Registry.check_promote ~force:false ~target:prod ~ref_tag:(Some "v1.0.0") ~commit_sha:(Some "aaa") (Some failed_demo) with
   | Error (code, _) -> assert_equal Names.e_promote_unmet code
   | Ok () -> assert_failure "expected E_PROMOTE_UNMET when demo failed");
  let old_demo = mk_row ~status:"ok" ~ref_tag:"v0.9.0" ~commit_sha:"bbb" () in
  (match Registry.check_promote ~force:false ~target:prod ~ref_tag:(Some "v1.0.0") ~commit_sha:(Some "aaa") (Some old_demo) with
   | Error (code, _) -> assert_equal Names.e_promote_unmet code
   | Ok () -> assert_failure "expected E_PROMOTE_UNMET on sha/ref mismatch");
  let good_demo = mk_row ~status:"ok" ~ref_tag:"v1.0.0" ~commit_sha:"aaa" () in
  assert_equal (Ok ()) (Registry.check_promote ~force:false ~target:prod ~ref_tag:(Some "v1.0.0") ~commit_sha:(Some "aaa") (Some good_demo));
  assert_equal (Ok ()) (Registry.check_promote ~force:true ~target:prod ~ref_tag:(Some "v1.0.0") ~commit_sha:(Some "aaa") None);
  (* Service state classification *)
  assert_equal "never_deployed" (Registry.classify_service_state ~latest_row:None ~latest_tag:(Some "v1.0.0"));
  assert_equal "failed" (Registry.classify_service_state ~latest_row:(Some failed_demo) ~latest_tag:(Some "v1.0.0"));
  assert_equal "behind" (Registry.classify_service_state ~latest_row:(Some old_demo) ~latest_tag:(Some "v1.0.0"));
  assert_equal "ok" (Registry.classify_service_state ~latest_row:(Some good_demo) ~latest_tag:(Some "v1.0.0"));
  let rb = mk_row ~status:"rolled_back" ~ref_tag:"v0.9.0" () in
  assert_equal "rolled_back" (Registry.classify_service_state ~latest_row:(Some rb) ~latest_tag:(Some "v1.0.0"))

let case_store_crud_and_absent_db_readonly _ =
  with_temp_dir (fun d ->
      let absent = Filename.concat d "never-created.sqlite" in
      assert_equal None (Registry_store.latest_by_target ~db_path:absent ~repo_id:1 ~target:"demo" ());
      assert_equal [] (Registry_store.list_history ~db_path:absent ());
      assert_bool "read-only queries must never create absent DB" (not (Sys.file_exists absent));
      let p = Filename.concat d "reg.sqlite" in
      let r1 =
        Db.with_db ~path:p (fun db ->
            Db.with_tx_immediate db (fun db ->
                Repo_store.upsert_in db ~root_path:"/r/predictor" ~mode:"host"
                  ~name:"predictor" ~ts:"2026-12-12T00:00:00Z" ())) in
      let r2 =
        Db.with_db ~path:p (fun db ->
            Db.with_tx_immediate db (fun db ->
                Repo_store.upsert_in db ~root_path:"/r/margin" ~mode:"host"
                  ~name:"margin" ~ts:"2026-12-12T00:00:00Z" ())) in
      let id1 =
        Registry_store.record ~db_path:p ~repo_id:r1.repo_id ~target:"demo"
          ~kind:"local_service" ~ref_tag:(Some "v0.1.0") ~commit_sha:(Some "sha1")
          ~status:"ok" ~exit_code:0 ~triggered_by:"registry_up" ~detail:"ok" () in
      let id2 =
        Registry_store.record ~db_path:p ~repo_id:r1.repo_id ~target:"demo"
          ~kind:"local_service" ~ref_tag:(Some "v0.2.0") ~commit_sha:(Some "sha2")
          ~status:"failed" ~exit_code:1 ~triggered_by:"registry_up" ~detail:"boom" () in
      let id3 =
        Registry_store.record ~db_path:p ~repo_id:r2.repo_id ~target:"local_tool"
          ~kind:"local_tool" ~ref_tag:None ~commit_sha:(Some "sha3")
          ~status:"ok" ~exit_code:0 ~triggered_by:"registry_up" ~detail:"linked" () in
      assert_bool "monotonic ids" (id1 < id2 && id2 < id3);
      (match Registry_store.latest_by_target ~db_path:p ~repo_id:r1.repo_id ~target:"demo" () with
       | Some latest ->
           assert_equal id2 latest.dr_id;
           assert_equal "failed" latest.dr_status;
           assert_equal (Some "v0.2.0") latest.dr_ref_tag
       | None -> assert_failure "expected latest demo deployment");
      let all = Registry_store.list_history ~db_path:p () in
      assert_equal [ id3; id2; id1 ] (List.map (fun r -> r.Registry.dr_id) all);
      let pred_only = Registry_store.list_history ~db_path:p ~repo_name:"predictor" ~target:"demo" ~last:1 () in
      assert_equal [ id2 ] (List.map (fun r -> r.Registry.dr_id) pred_only);
      let hj = Registry.history_to_json pred_only in
      assert_equal (`Bool true) (Yojson.Safe.Util.member "ok" hj);
      assert_bool "history table renders header"
        (String.starts_with ~prefix:"ID" (Registry.format_history_table pred_only)))

let case_formatters_smoke _ =
  let cfg =
    Backpack.default_config ~repo:"margin" ~target:"master" ~lifecycle:Backpack.Alpha
      ~domains:[ Backpack.Llm_tool ] ~provides:[ "hci:canvas:excalidraw" ] () in
  let e = Option.get (Registry.entry_of_backpack ~repo_id:1 ~name:"margin" ~root:"/r/margin" ~summary:"Canvas" cfg) in
  assert_equal (`Bool true) (Yojson.Safe.Util.member "ok" (Registry.list_to_json [ e ]));
  assert_bool "list table header" (String.starts_with ~prefix:"NAME" (Registry.format_list_table [ e ]));
  let st =
    {
      Registry.es_name = "margin";
      es_root = "/r/margin";
      es_lifecycle = Backpack.Alpha;
      es_types = [ Registry.Type_tool ];
      es_ok = true;
      es_tool_links = Some [ { ls_kind = "bin"; ls_dest = "/b/margin"; ls_expected = "/r/margin/bin/margin"; ls_actual = Some "/r/margin/bin/margin"; ls_state = Registry.Link_ok } ];
      es_tool_skills = Some [];
      es_tool_health = None;
      es_service_targets = None;
      es_requires = None;
    } in
  let sj = Registry.status_to_json ~probed:false ~bin_dir:"/b" ~pi_ext_dir:"/e" [ st ] in
  assert_equal (`Bool true) (Yojson.Safe.Util.member "ok" sj);
  assert_equal (`Bool false) (Yojson.Safe.Util.member "probed" sj);
  assert_bool "status table header" (String.starts_with ~prefix:"NAME" (Registry.format_status_table [ st ]))

let () =
  run_test_tt_main
    ("registry" >::: [
       "case_names_reserved_and_error_codes" >:: case_names_reserved_and_error_codes;
       "case_entry_projection_and_type_filter" >:: case_entry_projection_and_type_filter;
       "case_capability_matching_and_find_ranking" >:: case_capability_matching_and_find_ranking;
       "case_inspect_and_plan_all_transitions" >:: case_inspect_and_plan_all_transitions;
       "case_classify_skill_per_repo_ownership" >:: case_classify_skill_per_repo_ownership;
       "case_service_lifecycle_gate_and_promote_verification" >:: case_service_lifecycle_gate_and_promote_verification;
       "case_store_crud_and_absent_db_readonly" >:: case_store_crud_and_absent_db_readonly;
       "case_formatters_smoke" >:: case_formatters_smoke;
     ])
