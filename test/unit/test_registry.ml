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
        (String.starts_with ~prefix:"ID" (Registry.format_history_table pred_only));
      (* Also verify :memory: DB with record_in / latest_by_target_in / list_history_in *)
      Db.with_db ~path:":memory:" (fun db ->
          let mr =
            Db.with_tx_immediate db (fun db ->
                Repo_store.upsert_in db ~root_path:"/r/mem" ~mode:"host"
                  ~name:"mem-repo" ~ts:"2026-12-12T00:00:00Z" ()) in
          let mid =
            Registry_store.record_in db ~repo_id:mr.repo_id ~target:"demo"
              ~kind:"local_service" ~ref_tag:(Some "v1.0.0") ~commit_sha:(Some "msha")
              ~status:"ok" ~exit_code:0 ~triggered_by:"test" ~detail:"mem"
              ~created_at:"2026-12-12T00:00:00Z" in
          let latest = Registry_store.latest_by_target_in db ~repo_id:mr.repo_id ~target:"demo" in
          assert_equal (Some mid) (Option.map (fun (r : Registry.deployment_row) -> r.dr_id) latest);
          let hist = Registry_store.list_history_in db ~repo_name:"mem-repo" () in
          assert_equal 1 (List.length hist)))

let write_file_perm path perm content =
  Util.mkdir_p (Filename.dirname path);
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () -> output_string oc content);
  Unix.chmod path perm

let stub_llm_tool_script_ver ~version ~name =
  Printf.sprintf {|#!/bin/sh
case "$1" in
  health)
    printf '{"ok":true,"status":200,"data":{"status":"ok","version":"%s","binary":"%s"}}\n'
    exit 0
    ;;
  schema)
    printf '{"ok":true,"status":200,"data":{"version":"%s","verbs":["health","schema"],"error_codes":["E_USAGE"],"exit_codes":{"ok":0,"caller":2}}}\n'
    exit 0
    ;;
  *)
    printf '{"ok":false,"status":400,"error":{"code":"E_USAGE","facts":{},"guidance":"bad"}}\n'
    exit 2
    ;;
esac
|} version name version

let stub_llm_tool_script ~name = stub_llm_tool_script_ver ~version:"0.1.0" ~name

let valid_context_json ~repo ~summary =
  Printf.sprintf {|{
  "version": 1,
  "repo": %S,
  "summary": %S,
  "chapters": {
    "terms": { "terms": [{ "name": "item", "definition": "An item" }] },
    "rules": {
      "languages": [{ "name": "bash", "ext": [".sh"], "files": [], "shebang": ["sh"], "runs_in": [], "libs": [] }],
      "data": { "ext": [".json"], "files": [] },
      "surfaces": { "bp3_cli": [], "skills": "md", "driven_harnesses": [], "forbidden_without_signoff": [] },
      "rules": [{ "id": "r1", "severity": "major", "scope": "stack", "enforcement": "owner_signoff", "text": "ok" }],
      "signoffs": [{ "date": "2026-12-12", "who": "owner", "owner_words": "ok", "signed": "ok" }]
    }
  }
}|} repo summary

let default_up_opts names =
  {
    Registry_io.uo_names = names;
    uo_all = false;
    uo_entry_type = None;
    uo_target = None;
    uo_ref = None;
    uo_build = false;
    uo_force = false;
    uo_harnesses = [ "pi" ];
    uo_no_check = false;
    uo_dry_run = false;
    uo_triggered_by = "registry_up";
    uo_decider = "agent";
  }

let case_io_2a_tool_up_conflict_force_dir_refusal_and_skills_dir _ =
  with_temp_dir (fun d ->
      let db_path = Filename.concat d "reg.sqlite" in
      let bdir = Filename.concat d "bin" in
      let pdir = Filename.concat d "pi-ext" in
      let ghome = Filename.concat d "home" in
      let repo_root = Filename.concat d "margin" in
      let consumer_root = Filename.concat d "book-eater" in
      let collider_root = Filename.concat d "collider" in
      Util.mkdir_p bdir;
      Util.mkdir_p pdir;
      Util.mkdir_p ghome;
      (* Fixture 2A llm-tool repo with aliases, skills_dir, pi_extension, provides *)
      write_file_perm (Filename.concat repo_root "bin/margin") 0o755 (stub_llm_tool_script ~name:"margin");
      write_file_perm (Filename.concat repo_root "skills/canvas/SKILL.md") 0o644 "---\nname: canvas\ndescription: \"canvas\"\n---\n# Canvas\n";
      write_file_perm (Filename.concat repo_root "skills/doc/SKILL.md") 0o644 "# Doc body\n";
      write_file_perm (Filename.concat repo_root "ext/index.ts") 0o644 "export default {};\n";
      write_file_perm (Filename.concat repo_root "context.json") 0o644 (valid_context_json ~repo:"margin" ~summary:"HCI canvas tool");
      write_file_perm (Filename.concat repo_root "backpack.json") 0o644
        {|{"version":1,"repo":"margin","lifecycle":"alpha","domain":"llm-tool","tool":{"bin":"margin","aliases":["mg"],"skills_dir":"skills","pi_extension":"ext"},"provides":["hci:canvas:excalidraw"]}|};
      (* Consumer repo declaring requires *)
      write_file_perm (Filename.concat consumer_root "backpack.json") 0o644
        {|{"version":1,"repo":"book-eater","lifecycle":"alpha","requires":["hci:canvas:excalidraw"]}|};
      (* Colliding repo with overlapping skill name 'canvas' *)
      write_file_perm (Filename.concat collider_root "bin/collider") 0o755 (stub_llm_tool_script ~name:"collider");
      write_file_perm (Filename.concat collider_root "skills/canvas/SKILL.md") 0o644 "# Other canvas\n";
      write_file_perm (Filename.concat collider_root "context.json") 0o644 (valid_context_json ~repo:"collider" ~summary:"Collider");
      write_file_perm (Filename.concat collider_root "backpack.json") 0o644
        {|{"version":1,"repo":"collider","lifecycle":"alpha","domain":"llm-tool","tool":{"bin":"collider","skills_dir":"skills"}}|};
      (* Register repos directly in scratch SQLite DB *)
      Db.with_db ~path:db_path (fun db ->
          Db.with_tx_immediate db (fun db ->
              ignore (Repo_store.upsert_in db ~root_path:repo_root ~mode:"host" ~name:"margin" ~ts:"2026-12-12T00:00:00Z" ());
              ignore (Repo_store.upsert_in db ~root_path:consumer_root ~mode:"host" ~name:"book-eater" ~ts:"2026-12-12T00:00:00Z" ());
              ignore (Repo_store.upsert_in db ~root_path:collider_root ~mode:"host" ~name:"collider" ~ts:"2026-12-12T00:00:00Z" ())));
      (* 1. Foreign regular file at alias -> E_PROTECTED_FILE with zero mutations *)
      write_file_perm (Filename.concat bdir "mg") 0o755 "#!/bin/sh\necho old\n";
      (match Registry_io.run_up ~db_path ~bin_dir:bdir ~pi_ext_dir:pdir ~global_home:ghome
               ~opts:(default_up_opts [ "margin" ]) () with
       | Error e ->
           assert_equal Names.e_protected_file e.ce_code;
           assert_bool "primary link untouched on fail-fast" (not (Sys.file_exists (Filename.concat bdir "margin")))
       | Ok _ -> assert_failure "expected E_PROTECTED_FILE on foreign file without --force");
      (* 2. Real directory at primary bin -> refused EVEN with --force *)
      Util.mkdir_p (Filename.concat bdir "margin");
      (match Registry_io.run_up ~db_path ~bin_dir:bdir ~pi_ext_dir:pdir ~global_home:ghome
               ~opts:{ (default_up_opts [ "margin" ]) with uo_force = true } () with
       | Error e -> assert_equal Names.e_protected_file e.ce_code
       | Ok _ -> assert_failure "expected E_PROTECTED_FILE on real directory even with --force");
      Unix.rmdir (Filename.concat bdir "margin");
      (* 3. --force replaces foreign file, links primary+alias+pi_ext, installs both skills_dir skills, passes 4/4 check *)
      (match Registry_io.run_up ~db_path ~bin_dir:bdir ~pi_ext_dir:pdir ~global_home:ghome
               ~opts:{ (default_up_opts [ "margin" ]) with uo_force = true } () with
       | Error e -> assert_failure ("unexpected error: " ^ e.ce_code ^ " " ^ e.ce_guidance)
       | Ok [ ur ] ->
           assert_bool "up ok" ur.ur_ok;
           assert_equal "ok" ur.ur_status;
           assert_bool "deployment id recorded" (ur.ur_deployment_id <> None);
           assert_equal (Filename.concat repo_root "bin/margin") (Unix.readlink (Filename.concat bdir "margin"));
           assert_equal (Filename.concat repo_root "bin/margin") (Unix.readlink (Filename.concat bdir "mg"));
           assert_equal (Filename.concat repo_root "ext") (Unix.readlink (Filename.concat pdir "margin"));
           assert_bool "canvas skill installed" (Sys.file_exists (Filename.concat ghome ".pi/agent/skills/canvas/SKILL.md"));
           assert_bool "doc skill installed" (Sys.file_exists (Filename.concat ghome ".pi/agent/skills/doc/SKILL.md"))
       | Ok _ -> assert_failure "expected 1 up_result");
      (* 4. Cross-repo skill collision refused with E_PROTECTED_FILE *)
      (match Registry_io.run_up ~db_path ~bin_dir:bdir ~pi_ext_dir:pdir ~global_home:ghome
               ~opts:(default_up_opts [ "collider" ]) () with
       | Error e -> assert_equal Names.e_protected_file e.ce_code
       | Ok _ -> assert_failure "expected E_PROTECTED_FILE on cross-repo skill collision");
      (* 5. Data-Plane find discovers wired margin *)
      (match Registry_io.run_find ~db_path ~bin_dir:bdir ~pi_ext_dir:pdir ~provides:"hci:canvas:excalidraw" () with
       | Error e -> assert_failure ("find failed: " ^ e.ce_guidance)
       | Ok [ fm ] ->
           assert_equal "margin" fm.fm_name;
           assert_bool "wired" fm.fm_wired;
           assert_equal (Some (Filename.concat bdir "margin")) fm.fm_bin_resolved;
           assert_equal None fm.fm_remediation_cmd;
           assert_equal (Some "bp3 tool teach margin") fm.fm_teach_cmd
       | Ok _ -> assert_failure "expected 1 find match");
      (* 6. Status --probe checks live HTTP health + requires[] satisfaction on book-eater *)
      ignore (Registry_io.run_up ~db_path ~bin_dir:bdir ~pi_ext_dir:pdir ~global_home:ghome
                ~opts:{ (default_up_opts [ "margin" ]) with uo_force = true; uo_harnesses = Skills.all_harnesses } ());
      (match Registry_io.run_status ~db_path ~bin_dir:bdir ~pi_ext_dir:pdir ~global_home:ghome
               ~names:[ "margin"; "book-eater" ] ~probe:true () with
       | Error e -> assert_failure ("status failed: " ^ e.ce_guidance)
       | Ok (_, _, [ st_m; st_b ]) ->
           assert_bool "margin status ok" st_m.es_ok;
           (match st_m.es_tool_health with
            | Some h -> assert_equal "ok" h.ph_state
            | None -> assert_failure "expected tool_health on --probe");
           assert_bool "book-eater requires satisfied" st_b.es_ok;
           (match st_b.es_requires with
            | Some [ r ] ->
                assert_equal "hci:canvas:excalidraw" r.rs_capability;
                assert_bool "req ok" r.rs_ok;
                assert_equal [ "margin" ] r.rs_providers
            | _ -> assert_failure "expected 1 require status")
       | Ok _ -> assert_failure "expected 2 status entries"))

let case_io_2b_service_deploy_promote_gate_and_rollback _ =
  with_temp_dir (fun d ->
      let db_path = Filename.concat d "svc.sqlite" in
      let svc_root = Filename.concat d "predictor" in
      let env_log = Filename.concat d "env.log" in
      Util.mkdir_p svc_root;
      (* Initialize minimal git repo with a tag v0.1.0 so git helpers resolve cleanly *)
      let git_ok args =
        match Registry_io.run_argv_timeout ~timeout_s:5.0 ~cwd:svc_root ~argv:("git" :: args) () with
        | Ok (0, _) -> ()
        | _ -> assert_failure ("git failed: " ^ String.concat " " args) in
      git_ok [ "init"; "-q"; "-b"; "master" ];
      git_ok [ "config"; "user.email"; "t@t.t" ];
      git_ok [ "config"; "user.name"; "t" ];
      write_file_perm (Filename.concat svc_root "deploy.sh") 0o755
        (Printf.sprintf "#!/bin/sh\nprintf 'ACT=%%s REPO=%%s TGT=%%s REF=%%s TO=%%s SHA=%%s\\n' \"$1\" \"$BP3_DEPLOY_REPO\" \"$BP3_DEPLOY_TARGET\" \"${BP3_DEPLOY_REF:-<unset>}\" \"${TO:-<unset>}\" \"${BP3_DEPLOY_COMMIT:-<unset>}\" >> %s\nexit 0\n" env_log);
      write_file_perm (Filename.concat svc_root "verify.sh") 0o755 "#!/bin/sh\necho healthy\nexit 0\n";
      write_file_perm (Filename.concat svc_root "backpack.json") 0o644
        {|{
  "version": 1,
  "repo": "predictor",
  "lifecycle": "beta",
  "deployment": {
    "targets": [
      {
        "name": "demo",
        "kind": "local_service",
        "trigger": "on_release",
        "deploy_cmd": ["./deploy.sh", "demo"],
        "verify_cmd": ["./verify.sh"],
        "ref_env": "TO",
        "requires_human_in_beta_prod": false
      },
      {
        "name": "prod",
        "kind": "remote_service",
        "trigger": "manual",
        "promote_from": "demo",
        "deploy_cmd": ["./deploy.sh", "prod"],
        "verify_cmd": ["./verify.sh"],
        "rollback_cmd": ["./deploy.sh", "rollback"],
        "ref_env": "TO",
        "requires_human_in_beta_prod": true
      }
    ]
  }
}|};
      git_ok [ "add"; "." ];
      git_ok [ "commit"; "-qm"; "init" ];
      git_ok [ "tag"; "v0.1.0" ];
      Db.with_db ~path:db_path (fun db ->
          Db.with_tx_immediate db (fun db ->
              ignore (Repo_store.upsert_in db ~root_path:svc_root ~mode:"host" ~name:"predictor" ~ts:"2026-12-12T00:00:00Z" ())));
      (* 1. prod without human -> E_HUMAN_REQUIRED *)
      (match Registry_io.run_up ~db_path
               ~opts:{ (default_up_opts [ "predictor" ]) with uo_target = Some "prod"; uo_decider = "agent" } () with
       | Error e -> assert_equal Names.e_human_required e.ce_code
       | Ok _ -> assert_failure "expected E_HUMAN_REQUIRED");
      (* 2. prod with human before demo -> E_PROMOTE_UNMET *)
      (match Registry_io.run_up ~db_path
               ~opts:{ (default_up_opts [ "predictor" ]) with uo_target = Some "prod"; uo_decider = "human" } () with
       | Error e -> assert_equal Names.e_promote_unmet e.ce_code
       | Ok _ -> assert_failure "expected E_PROMOTE_UNMET");
      (* 3. dry-run demo executes ZERO subprocesses and writes ZERO DB rows *)
      (match Registry_io.run_up ~db_path
               ~opts:{ (default_up_opts [ "predictor" ]) with uo_target = Some "demo"; uo_dry_run = true } () with
       | Error e -> assert_failure ("dry-run failed: " ^ e.ce_guidance)
       | Ok [ ur ] ->
           assert_equal "dry_run" ur.ur_status;
           assert_equal None ur.ur_deployment_id;
           assert_bool "dry-run must not run deploy.sh" (not (Sys.file_exists env_log));
           assert_equal [] (Registry_store.list_history ~db_path ())
       | Ok _ -> assert_failure "expected 1 dry-run result");
      (* 4. deploy demo -> ok *)
      (match Registry_io.run_up ~db_path
               ~opts:{ (default_up_opts [ "predictor" ]) with uo_target = Some "demo" } () with
       | Error e -> assert_failure ("demo up failed: " ^ e.ce_guidance)
       | Ok [ ur ] ->
           assert_bool "demo ok" ur.ur_ok;
           assert_equal "ok" ur.ur_status
       | Ok _ -> assert_failure "expected 1 demo result");
      (* 5. promote prod with human -> ok (verified against demo row) *)
      (match Registry_io.run_up ~db_path
               ~opts:{ (default_up_opts [ "predictor" ]) with uo_target = Some "prod"; uo_decider = "human" } () with
       | Error e -> assert_failure ("prod promote failed: " ^ e.ce_guidance)
       | Ok [ ur ] ->
           assert_bool "prod ok" ur.ur_ok;
           assert_equal "ok" ur.ur_status
       | Ok _ -> assert_failure "expected 1 prod result");
      (* 6. status --probe runs verify_cmd on both targets *)
      (match Registry_io.run_status ~db_path ~names:[ "predictor" ] ~probe:true () with
       | Error e -> assert_failure ("status failed: " ^ e.ce_guidance)
       | Ok (_, _, [ st ]) ->
           assert_bool "service status ok" st.es_ok;
           (match st.es_service_targets with
            | Some [ d_st; p_st ] ->
                assert_equal "ok" d_st.sts_state;
                assert_equal "ok" p_st.sts_state;
                assert_equal (Some "ok") (Option.map (fun h -> h.Registry.ph_state) d_st.sts_health);
                assert_equal (Some "ok") (Option.map (fun h -> h.Registry.ph_state) p_st.sts_health)
            | _ -> assert_failure "expected 2 service target statuses")
       | Ok _ -> assert_failure "expected 1 status entry");
      (* 7. rollback --to v0.1.0 exports BP3_DEPLOY_REF & ref_env TO; omitted --to leaves both unset *)
      (match Registry_io.run_rollback ~db_path ~name:"predictor" ~target:"prod"
               ~to_ref:(Some "v0.1.0") ~dry_run:false ~decider:"human" () with
       | Error e -> assert_failure ("rollback --to failed: " ^ e.ce_guidance)
       | Ok rr ->
           assert_bool "rb1 ok" rr.rr_ok;
           assert_equal "rolled_back" rr.rr_status;
           assert_equal (Some "v0.1.0") rr.rr_ref);
      (match Registry_io.run_rollback ~db_path ~name:"predictor" ~target:"prod"
               ~to_ref:None ~dry_run:false ~decider:"human" () with
       | Error e -> assert_failure ("rollback omitted --to failed: " ^ e.ce_guidance)
       | Ok rr ->
           assert_bool "rb2 ok" rr.rr_ok;
           assert_equal None rr.rr_ref);
      let log_text = Skills_io.read_file env_log in
      let has sub =
        try ignore (Str.search_forward (Str.regexp_string sub) log_text 0); true
        with Not_found -> false in
      assert_bool "rollback --to exported REF and TO"
        (has "ACT=rollback REPO=predictor TGT=prod REF=v0.1.0 TO=v0.1.0");
      assert_bool "rollback omitted --to unset REF and TO"
        (has "ACT=rollback REPO=predictor TGT=prod REF=<unset> TO=<unset>");
      assert_equal 4 (List.length (Registry_store.list_history ~db_path ())))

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

let case_io_2a_tool_version_mismatch_blocks_links_and_skills _ =
  with_temp_dir (fun d ->
      let db_path = Filename.concat d "ver.sqlite" in
      let bdir = Filename.concat d "bin" in
      let pdir = Filename.concat d "pi-ext" in
      let ghome = Filename.concat d "home" in
      let repo_root = Filename.concat d "capfx" in
      Util.mkdir_p bdir;
      Util.mkdir_p pdir;
      Util.mkdir_p ghome;
      write_file_perm (Filename.concat repo_root "bin/capfx") 0o755
        (stub_llm_tool_script_ver ~version:"0.1.0" ~name:"capfx");
      write_file_perm (Filename.concat repo_root "context.json") 0o644
        (valid_context_json ~repo:"capfx" ~summary:"Cap fixture");
      write_file_perm (Filename.concat repo_root "backpack.json") 0o644
        {|{"version":1,"repo":"capfx","lifecycle":"alpha","domain":"llm-tool","tool":{"bin":"capfx"}}|};
      let git_ok args =
        match Registry_io.run_argv_timeout ~timeout_s:5.0 ~cwd:repo_root ~argv:("git" :: args) () with
        | Ok (0, _) -> ()
        | _ -> assert_failure ("git failed: " ^ String.concat " " args) in
      git_ok [ "init"; "-q"; "-b"; "master" ];
      git_ok [ "config"; "user.email"; "t@t.t" ];
      git_ok [ "config"; "user.name"; "t" ];
      git_ok [ "add"; "." ];
      git_ok [ "commit"; "-qm"; "init" ];
      (* Non-semver tag 'latest' on HEAD must NOT false-fail a valid 0.1.0 tool *)
      git_ok [ "tag"; "latest" ];
      Db.with_db ~path:db_path (fun db ->
          Db.with_tx_immediate db (fun db ->
              ignore (Repo_store.upsert_in db ~root_path:repo_root ~mode:"host"
                        ~name:"capfx" ~ts:"2026-12-22T00:00:00Z" ())));
      (* 1. Intended ref v0.2.0 vs stale 0.1.0 binary -> fails BEFORE creating symlink or SKILL.md *)
      (match Registry_io.run_up ~db_path ~bin_dir:bdir ~pi_ext_dir:pdir ~global_home:ghome
               ~opts:{ (default_up_opts [ "capfx" ]) with uo_ref = Some "v0.2.0" } () with
       | Error e -> assert_failure ("expected failed up_result, got cli_err: " ^ e.ce_guidance)
       | Ok [ ur ] ->
           assert_bool "stale up fails" (not ur.ur_ok);
           assert_equal "failed" ur.ur_status;
           assert_equal (Some 1) ur.ur_exit_code;
           assert_bool "no symlink written on mismatch" (not (Sys.file_exists (Filename.concat bdir "capfx")));
           assert_bool "no SKILL.md written on mismatch"
             (not (Sys.file_exists (Filename.concat ghome ".pi/agent/skills/capfx/SKILL.md")));
           let hist = Registry_store.list_history ~db_path ~repo_name:"capfx" ~last:1 () in
           assert_equal (Some "v0.2.0") (List.hd hist).dr_ref_tag
       | Ok _ -> assert_failure "expected 1 up_result");
      (* 2. Non-semver tag 'latest' on HEAD with no uo_ref and no VERSION -> passes 0.1.0 == 0.1.0 *)
      (match Registry_io.run_up ~db_path ~bin_dir:bdir ~pi_ext_dir:pdir ~global_home:ghome
               ~opts:(default_up_opts [ "capfx" ]) () with
       | Error e -> assert_failure ("unexpected error: " ^ e.ce_guidance)
       | Ok [ ur ] ->
           assert_bool "non-semver tag ignored, passes" ur.ur_ok;
           assert_bool "symlink created after passing" (Sys.file_exists (Filename.concat bdir "capfx"));
           assert_bool "SKILL.md created after passing"
             (Sys.file_exists (Filename.concat ghome ".pi/agent/skills/capfx/SKILL.md"))
       | Ok _ -> assert_failure "expected 1 up_result"))

let () =
  run_test_tt_main
    ("registry" >::: [
       "case_names_reserved_and_error_codes" >:: case_names_reserved_and_error_codes;
       "case_io_2a_tool_version_mismatch_blocks_links_and_skills"
       >:: case_io_2a_tool_version_mismatch_blocks_links_and_skills;
       "case_entry_projection_and_type_filter" >:: case_entry_projection_and_type_filter;
       "case_capability_matching_and_find_ranking" >:: case_capability_matching_and_find_ranking;
       "case_inspect_and_plan_all_transitions" >:: case_inspect_and_plan_all_transitions;
       "case_classify_skill_per_repo_ownership" >:: case_classify_skill_per_repo_ownership;
       "case_service_lifecycle_gate_and_promote_verification" >:: case_service_lifecycle_gate_and_promote_verification;
       "case_store_crud_and_absent_db_readonly" >:: case_store_crud_and_absent_db_readonly;
       "case_io_2a_tool_up_conflict_force_dir_refusal_and_skills_dir"
       >:: case_io_2a_tool_up_conflict_force_dir_refusal_and_skills_dir;
       "case_io_2b_service_deploy_promote_gate_and_rollback"
       >:: case_io_2b_service_deploy_promote_gate_and_rollback;
       "case_formatters_smoke" >:: case_formatters_smoke;
     ])
