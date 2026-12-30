(* Unit & QCheck2 tests for src/quest/backpack.ml:
   strict backpack.json parsing, planning.passes.{entry,exit},
   execution.{gate,graders}, legacy 'grade' migration hint, prompt_file
   path safety, <= 15-line budget, and serialize->parse round-trip law. *)
open OUnit2

let expect_ok = function
  | Ok v -> v
  | Error e -> assert_failure ("expected Ok, got Error: " ^ e)

let expect_err substr = function
  | Ok _ -> assert_failure ("expected Error containing " ^ substr ^ ", got Ok")
  | Error e ->
      let has =
        try ignore (Str.search_forward (Str.regexp_string substr) e 0); true
        with Not_found -> false in
      assert_bool ("error " ^ e ^ " should contain " ^ substr) has

let case_minimal_manifest _ =
  let cfg = expect_ok (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha"}|}) in
  assert_equal 1 cfg.version;
  assert_equal "bp3" cfg.repo;
  assert_equal Backpack.Alpha cfg.lifecycle;
  assert_equal None cfg.lifecycle_note;
  assert_equal [] cfg.domains;
  assert_equal None cfg.tool;
  assert_equal [] cfg.uses_tools;
  assert_equal [] cfg.provides;
  assert_equal [] cfg.requires;
  assert_equal None cfg.deployment;
  assert_equal Backpack.default_planning_passes cfg.planning_passes;
  assert_equal None cfg.execution_gate;
  assert_equal None cfg.execution_fast_gate;
  assert_equal Backpack.default_execution_graders cfg.execution_graders;
  assert_equal None cfg.warden_grade_wall_s;
  assert_equal None cfg.release_target

let case_execution_graders_overrides_and_refusals _ =
  let txt = {|{
  "version": 1,
  "repo": "bp3",
  "lifecycle": "alpha",
  "execution": {
    "gate": "make check-full",
    "graders": {
      "standard": { "correctness": "flash", "craft": "pro" },
      "high-blast-radius": { "correctness": "flash", "craft": "pro", "red-chair": "pro" }
    }
  }
}|} in
  let cfg = expect_ok (Backpack.parse txt) in
  assert_equal [ (Backpack.Correctness, Backpack.Flash) ] cfg.execution_graders.eg_micro;
  assert_equal [ (Backpack.Correctness, Backpack.Flash); (Backpack.Craft, Backpack.Pro) ] cfg.execution_graders.eg_standard;
  assert_equal [ (Backpack.Correctness, Backpack.Flash) ] cfg.execution_graders.eg_mechanical_delta;
  let fl = expect_ok (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","execution":{"graders":{"mechanical_delta":{"correctness":"flash_lite"}}}}|}) in
  assert_equal [ (Backpack.Correctness, Backpack.Flash_lite) ] fl.execution_graders.eg_mechanical_delta;
  assert_equal [ (Backpack.Correctness, Backpack.Flash) ] (Backpack.graders_for_lane ~graders:Backpack.default_execution_graders "mechanical_delta");
  assert_equal [ (Backpack.Correctness, Backpack.Flash); (Backpack.Craft, Backpack.Flash) ] (Backpack.graders_for_lane ~graders:Backpack.default_execution_graders "standard");
  assert_equal [ (Backpack.Correctness, Backpack.Flash); (Backpack.Craft, Backpack.Pro); (Backpack.Red_chair, Backpack.Pro) ] (Backpack.graders_for_lane ~graders:Backpack.default_execution_graders "high-blast-radius");
  let j = Backpack.to_json cfg in
  assert_equal (`String "pro")
    (Yojson.Safe.Util.(j |> member "execution" |> member "graders" |> member "standard" |> member "craft"));
  expect_err "unknown key execution.graders.bogus"
    (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","execution":{"graders":{"bogus":{"correctness":"flash"}}}}|});
  expect_err "unknown key execution.graders.standard.style"
    (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","execution":{"graders":{"standard":{"style":"flash"}}}}|});
  expect_err "invalid model tier"
    (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","execution":{"graders":{"standard":{"craft":"ultra"}}}}|});
  expect_err "must be a non-empty object"
    (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","execution":{"graders":{"micro":{}}}}|});
  (* Applicative accumulation: invalid role AND invalid tier in one pass report BOTH errors *)
  let multi =
    Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","execution":{"graders":{"micro":{"style":"ultra"},"standard":{"craft":"mega"}}}}|} in
  expect_err "unknown key execution.graders.micro.style" multi;
  expect_err "invalid model tier \"ultra\"" multi;
  expect_err "invalid model tier \"mega\"" multi;
  (* Order-insensitive default comparison: reordered default keys do not emit redundant "graders" *)
  let reordered =
    expect_ok (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","execution":{"graders":{"standard":{"craft":"flash","correctness":"flash"}}}}|}) in
  assert_bool "reordered default graders should not serialize graders"
    (not (try ignore (Str.search_forward (Str.regexp_string "\"graders\"") (Backpack.render reordered) 0); true with Not_found -> false))

let case_planning_passes_and_prompt_file_validation _ =
  let txt = {|{
  "version": 1,
  "repo": "predictor",
  "lifecycle": "beta",
  "planning": {
    "passes": {
      "entry": [
        { "id": "codebase-spirit", "model": "flash" },
        { "id": "simplifier" },
        { "id": "quant-risk", "model": "pro", "prompt_file": "docs/passes/quant-risk.md" }
      ],
      "exit": [
        { "id": "red-chair", "model": "pro" },
        { "id": "simplifier", "model": "flash" }
      ]
    }
  }
}|} in
  let cfg = expect_ok (Backpack.parse txt) in
  assert_equal 3 (List.length cfg.planning_passes.pp_entry);
  let p_simp = List.nth cfg.planning_passes.pp_entry 1 in
  assert_equal "simplifier" p_simp.ps_id;
  assert_equal None p_simp.ps_model;
  assert_equal None p_simp.ps_prompt_file;
  let p_custom = List.nth cfg.planning_passes.pp_entry 2 in
  assert_equal "quant-risk" p_custom.ps_id;
  assert_equal (Some Backpack.Pro) p_custom.ps_model;
  assert_equal (Some "docs/passes/quant-risk.md") p_custom.ps_prompt_file;
  (* Custom pass without prompt_file refused *)
  expect_err "requires prompt_file"
    (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","planning":{"passes":{"entry":[{"id":"quant-risk","model":"flash"}]}}}|});
  (* Path traversal / absolute prompt_file refused *)
  expect_err "safe repo-relative path"
    (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","planning":{"passes":{"entry":[{"id":"sec","prompt_file":"/etc/passwd"}]}}}|});
  expect_err "safe repo-relative path"
    (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","planning":{"passes":{"entry":[{"id":"sec","prompt_file":"../secret.md"}]}}}|});
  expect_err "safe repo-relative path"
    (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","planning":{"passes":{"entry":[{"id":"sec","prompt_file":"docs/../../secret.md"}]}}}|});
  expect_err "safe repo-relative path"
    (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","planning":{"passes":{"entry":[{"id":"sec","prompt_file":"   "}]}}}|});
  (* Empty pass list & duplicate pass IDs refused *)
  expect_err "must be a non-empty array"
    (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","planning":{"passes":{"entry":[]}}}|});
  expect_err "duplicate pass id"
    (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","planning":{"passes":{"exit":[{"id":"simplifier"},{"id":"simplifier"}]}}}|});
  (* Invalid model tier & unknown key in pass spec *)
  expect_err "invalid model tier"
    (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","planning":{"passes":{"exit":[{"id":"simplifier","model":"ultra"}]}}}|});
  expect_err "unknown key planning.passes.exit[0].when"
    (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","planning":{"passes":{"exit":[{"id":"simplifier","when":"always"}]}}}|})

let case_legacy_grade_key_migration_hint _ =
  let res = Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","grade":{"gate":"make check-full"}}|} in
  expect_err "unknown key 'grade'; renamed to 'execution' ({gate, graders})" res

let case_predictor_full_manifest _ =
  let txt = {|{
  "version": 1,
  "repo": "predictor",
  "lifecycle": "beta",
  "lifecycle_note": "Dogfooding on paper desks; trailing version optional.",
  "execution": { "gate": "dune build --root . @fmt && dune test --root . --force 4>&-" },
  "warden": { "grade_wall_s": 600 },
  "release": { "target": "master" }
}|} in
  let cfg = expect_ok (Backpack.parse txt) in
  assert_equal 1 cfg.version;
  assert_equal "predictor" cfg.repo;
  assert_equal Backpack.Beta cfg.lifecycle;
  assert_equal (Some "Dogfooding on paper desks; trailing version optional.") cfg.lifecycle_note;
  assert_equal (Some "dune build --root . @fmt && dune test --root . --force 4>&-") cfg.execution_gate;
  assert_equal (Some 600) cfg.warden_grade_wall_s;
  assert_equal (Some "master") cfg.release_target

let case_all_lifecycles_and_escapes_preserved _ =
  List.iter (fun (raw, want) ->
    let txt = Printf.sprintf {|{"version":1,"repo":"demo-repo","lifecycle":%S,"execution":{"gate":"sh -c \"echo ok # keep\" && echo \\done"}}|} raw in
    let cfg = expect_ok (Backpack.parse txt) in
    assert_equal want cfg.lifecycle;
    assert_equal raw (Backpack.lifecycle_to_string cfg.lifecycle);
    assert_equal (Some "sh -c \"echo ok # keep\" && echo \\done") cfg.execution_gate)
    [ ("alpha", Backpack.Alpha); ("beta", Backpack.Beta); ("prod", Backpack.Prod) ]

let case_render_default_under_15_lines_and_parses _ =
  let txt =
    Backpack.render_default ~repo:"bp3" ~target:"master"
      ~lifecycle:Backpack.Alpha ~lifecycle_note:"Wright Brothers shop" () in
  let nlines = List.length (String.split_on_char '\n' (String.trim txt)) in
  assert_bool ("expected <= 15 lines, got " ^ string_of_int nlines) (nlines <= 15);
  assert_bool "default render omits planning"
    (not (try ignore (Str.search_forward (Str.regexp_string "\"planning\"") txt 0); true with Not_found -> false));
  assert_bool "default render omits graders"
    (not (try ignore (Str.search_forward (Str.regexp_string "\"graders\"") txt 0); true with Not_found -> false));
  let cfg = expect_ok (Backpack.parse txt) in
  assert_equal "bp3" cfg.repo;
  assert_equal Backpack.Alpha cfg.lifecycle;
  assert_equal (Some "Wright Brothers shop") cfg.lifecycle_note;
  assert_equal Backpack.default_planning_passes cfg.planning_passes;
  assert_equal (Some "make check-full") cfg.execution_gate;
  assert_equal Backpack.default_execution_graders cfg.execution_graders;
  assert_equal None cfg.warden_grade_wall_s;
  assert_equal (Some "master") cfg.release_target

let case_validation_refusals _ =
  expect_err "missing required key: version" (Backpack.parse {|{"repo":"bp3","lifecycle":"alpha"}|});
  expect_err "missing required key: repo" (Backpack.parse {|{"version":1,"lifecycle":"alpha"}|});
  expect_err "missing required key: lifecycle" (Backpack.parse {|{"version":1,"repo":"bp3"}|});
  expect_err "invalid lifecycle" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"staging"}|});
  expect_err "lifecycle must be a string" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":1}|});
  expect_err "lifecycle_note must be non-empty" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","lifecycle_note":"   "}|});
  expect_err "lifecycle_note must be a string" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","lifecycle_note":42}|});
  expect_err "unsupported version 2" (Backpack.parse {|{"version":2,"repo":"bp3","lifecycle":"alpha"}|});
  expect_err "unknown key extra" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","extra":1}|});
  expect_err "unknown key warden.grade_wall" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","warden":{"grade_wall":600}}|});
  expect_err "duplicate key repo" (Backpack.parse {|{"version":1,"repo":"a","repo":"b","lifecycle":"alpha"}|});
  expect_err "duplicate key execution.gate" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","execution":{"gate":"a","gate":"b"}}|});
  expect_err "grade_wall_s must be > 0" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","warden":{"grade_wall_s":0}}|});
  expect_err "grade_wall_s must be > 0" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","warden":{"grade_wall_s":-5}}|});
  expect_err "must be an integer" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","warden":{"grade_wall_s":"600"}}|});
  expect_err "malformed JSON" (Backpack.parse {|{"version":1,"repo":"bp3|});
  expect_err "root must be a JSON object" (Backpack.parse "[1,2]");
  expect_err "non-empty slug" (Backpack.parse {|{"version":1,"repo":"has space","lifecycle":"alpha"}|});
  expect_err "non-empty branch" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","release":{"target":"bad branch"}}|});
  expect_err "must be non-empty" (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","execution":{"gate":"   "}}|})

let case_applicative_multi_error_accumulation _ =
  let res =
    Backpack.parse {|{
      "version": 9,
      "repo": "has space",
      "lifecycle": "staging",
      "warden": { "grade_wall_s": 0 },
      "release": { "target": "bad branch" }
    }|} in
  expect_err "unsupported version 9" res;
  expect_err "non-empty slug" res;
  expect_err "invalid lifecycle" res;
  expect_err "grade_wall_s must be > 0" res;
  expect_err "non-empty branch" res

let case_warning_and_json_shape _ =
  let w = Backpack.warning_no_repo_config () in
  assert_equal (`String Names.w_no_repo_config) (Yojson.Safe.Util.member "code" w);
  let cfg = Backpack.default_config ~repo:"bp3" ~target:"master" ~lifecycle:Backpack.Prod ~lifecycle_note:"live" () in
  let j = Backpack.to_json cfg in
  assert_equal (`Int 1) (Yojson.Safe.Util.member "version" j);
  assert_equal (`String "bp3") (Yojson.Safe.Util.member "repo" j);
  assert_equal (`String "prod") (Yojson.Safe.Util.member "lifecycle" j);
  assert_equal (`String "live") (Yojson.Safe.Util.member "lifecycle_note" j);
  assert_equal `Null (Yojson.Safe.Util.(j |> member "warden" |> member "grade_wall_s"));
  let entry_len = Yojson.Safe.Util.(j |> member "planning" |> member "passes" |> member "entry" |> to_list |> List.length) in
  assert_equal 3 entry_len;
  assert_equal (`String "make check-full") (Yojson.Safe.Util.(j |> member "execution" |> member "gate"))

let case_domain_tool_and_uses_tools _ =
  let txt = {|{
  "version": 1,
  "repo": "dewey",
  "lifecycle": "alpha",
  "domain": "llm-tool",
  "tool": { "bin": "dw", "skill": "skills/dw/SKILL.md" },
  "uses_tools": ["margin", "book-eater"]
}|} in
  let cfg = expect_ok (Backpack.parse txt) in
  assert_equal [ Backpack.Llm_tool ] cfg.domains;
  assert_bool "has llm-tool" (Backpack.has_domain Backpack.Llm_tool cfg);
  assert_bool "does not have web-automation" (not (Backpack.has_domain Backpack.Web_automation cfg));
  assert_equal
    (Some {
       Backpack.tm_bin = Some "dw";
       tm_aliases = [];
       tm_build = None;
       tm_skill = Some "skills/dw/SKILL.md";
       tm_skills_dir = None;
       tm_pi_extension = None;
     })
    cfg.tool;
  assert_equal [ "margin"; "book-eater" ] cfg.uses_tools;
  let j = Backpack.to_json cfg in
  assert_equal (`List [ `String "llm-tool" ]) (Yojson.Safe.Util.member "domains" j);
  assert_equal `Null (Yojson.Safe.Util.member "domain" j);
  assert_equal (`String "dw") (Yojson.Safe.Util.(j |> member "tool" |> member "bin"));
  assert_equal (`String "skills/dw/SKILL.md") (Yojson.Safe.Util.(j |> member "tool" |> member "skill"));
  assert_equal (`List [ `String "margin"; `String "book-eater" ]) (Yojson.Safe.Util.member "uses_tools" j);
  (* Composable multi-domain manifest: canonicalized order + tool allowed when llm-tool present *)
  let multi_txt = {|{
  "version": 1,
  "repo": "hands",
  "lifecycle": "alpha",
  "domains": ["web-automation", "llm-tool"],
  "tool": { "bin": "hands" }
}|} in
  let mcfg = expect_ok (Backpack.parse multi_txt) in
  assert_equal [ Backpack.Llm_tool; Backpack.Web_automation ] mcfg.domains;
  assert_bool "multi has llm-tool" (Backpack.has_domain Backpack.Llm_tool mcfg);
  assert_bool "multi has web-automation" (Backpack.has_domain Backpack.Web_automation mcfg);
  let mj = Backpack.to_json mcfg in
  assert_equal (`List [ `String "llm-tool"; `String "web-automation" ]) (Yojson.Safe.Util.member "domains" mj);
  (* Standalone web-automation and rich-web-ui manifests *)
  let wa_cfg = expect_ok (Backpack.parse {|{"version":1,"repo":"bot","lifecycle":"alpha","domain":"web-automation"}|}) in
  assert_equal [ Backpack.Web_automation ] wa_cfg.domains;
  let ui_cfg = expect_ok (Backpack.parse {|{"version":1,"repo":"term","lifecycle":"alpha","domain":"rich-web-ui"}|}) in
  assert_equal [ Backpack.Rich_web_ui ] ui_cfg.domains;
  assert_bool "ui has rich-web-ui" (Backpack.has_domain Backpack.Rich_web_ui ui_cfg);
  (* 3-domain canonicalization and <= 15 lines render *)
  let tri_txt =
    Backpack.render_default ~repo:"tri" ~target:"master"
      ~lifecycle:Backpack.Alpha
      ~domains:[ Backpack.Rich_web_ui; Backpack.Web_automation; Backpack.Llm_tool ] () in
  let tri_lines = List.length (String.split_on_char '\n' (String.trim tri_txt)) in
  assert_bool ("tri-domain render <= 15 lines, got " ^ string_of_int tri_lines) (tri_lines <= 15);
  assert_equal [ Backpack.Llm_tool; Backpack.Web_automation; Backpack.Rich_web_ui ]
    (expect_ok (Backpack.parse tri_txt)).domains;
  (* Default render omits unset domain/domains, tool, uses_tools *)
  let def_txt = Backpack.render_default ~repo:"bp3" ~target:"master" ~lifecycle:Backpack.Alpha () in
  assert_bool "default render omits domain"
    (not (try ignore (Str.search_forward (Str.regexp_string "\"domain") def_txt 0); true with Not_found -> false));
  assert_bool "default render omits tool"
    (not (try ignore (Str.search_forward (Str.regexp_string "\"tool\"") def_txt 0); true with Not_found -> false));
  assert_bool "default render omits uses_tools"
    (not (try ignore (Str.search_forward (Str.regexp_string "\"uses_tools\"") def_txt 0); true with Not_found -> false));
  (* Single domain renders "domain", multi-domain renders "domains", both <= 15 lines *)
  let dom_txt =
    Backpack.render_default ~repo:"dewey" ~target:"master"
      ~lifecycle:Backpack.Alpha ~domains:[ Backpack.Llm_tool ] () in
  assert_bool "single domain renders \"domain\""
    (try ignore (Str.search_forward (Str.regexp_string "\"domain\": \"llm-tool\"") dom_txt 0); true with Not_found -> false);
  let nlines = List.length (String.split_on_char '\n' (String.trim dom_txt)) in
  assert_bool ("expected <= 15 lines, got " ^ string_of_int nlines) (nlines <= 15);
  assert_equal [ Backpack.Llm_tool ] (expect_ok (Backpack.parse dom_txt)).domains;
  let mdom_txt =
    Backpack.render_default ~repo:"hands" ~target:"master"
      ~lifecycle:Backpack.Alpha ~domains:[ Backpack.Web_automation; Backpack.Llm_tool ] () in
  assert_bool "multi domain renders \"domains\""
    (try ignore (Str.search_forward (Str.regexp_string "\"domains\": [\"llm-tool\",\"web-automation\"]") mdom_txt 0); true with Not_found -> false);
  let mnlines = List.length (String.split_on_char '\n' (String.trim mdom_txt)) in
  assert_bool ("expected <= 15 lines, got " ^ string_of_int mnlines) (mnlines <= 15);
  assert_equal [ Backpack.Llm_tool; Backpack.Web_automation ] (expect_ok (Backpack.parse mdom_txt)).domains;
  (* Refusals *)
  expect_err "invalid domain"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","domain":"web-app"}|});
  expect_err "domain must be a string"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","domain":42}|});
  expect_err "cannot specify both 'domain' and 'domains'"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","domain":"llm-tool","domains":["web-automation"]}|});
  expect_err "must be a non-empty array"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","domains":[]}|});
  expect_err "duplicate domain"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","domains":["llm-tool","llm-tool"]}|});
  expect_err "invalid domains[0]"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","domains":["bogus"]}|});
  expect_err "tool block requires domain"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","tool":{"bin":"x"}}|});
  expect_err "tool block requires domain"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","domain":"web-automation","tool":{"bin":"x"}}|});
  expect_err "tool.bin must be a safe command name"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","domain":"llm-tool","tool":{"bin":""}}|});
  expect_err "tool.bin must be a safe command name"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","domain":"llm-tool","tool":{"bin":"dw --bad"}}|});
  expect_err "tool.bin must be a safe command name"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","domain":"llm-tool","tool":{"bin":"/usr/bin/dw"}}|});
  expect_err "tool.bin must be a safe command name"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","domain":"llm-tool","tool":{"bin":"../dw"}}|});
  expect_err "tool.skill must be a safe repo-relative path"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","domain":"llm-tool","tool":{"skill":"/abs/SKILL.md"}}|});
  expect_err "tool.skill must be a safe repo-relative path"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","domain":"llm-tool","tool":{"skill":"../SKILL.md"}}|});
  expect_err "unknown key tool.bogus"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","domain":"llm-tool","tool":{"bogus":["dw"]}}|});
  expect_err "not a valid slug"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","uses_tools":["Bad Name"]}|});
  expect_err "duplicate uses_tools slug"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","uses_tools":["dewey","dewey"]}|})

let case_registry_tool_capabilities_and_deployment _ =
  (* Composable tool + provides/requires + deployment.targets *)
  let txt = {|{
  "version": 1,
  "repo": "margin",
  "lifecycle": "alpha",
  "domain": "llm-tool",
  "tool": {
    "bin": "bin/margin",
    "aliases": ["mg", "mgn"],
    "build": ["dune", "build", "src/main.exe"],
    "skills_dir": "skills",
    "pi_extension": "extensions/margin"
  },
  "provides": ["hci:canvas:excalidraw", "hci:doc:markdown"],
  "requires": ["knowledge:vault"],
  "deployment": {
    "targets": [
      {
        "name": "demo",
        "kind": "local_service",
        "trigger": "on_release",
        "deploy_cmd": ["make", "deploy-demo"],
        "verify_cmd": ["make", "verify-demo"],
        "env": { "MODE": "paper" },
        "ref_env": "TO",
        "requires_human_in_beta_prod": false
      },
      {
        "name": "prod",
        "kind": "remote_service",
        "trigger": "manual",
        "promote_from": "demo",
        "deploy_cmd": ["make", "promote-prod"],
        "rollback_cmd": ["make", "rollback-prod"],
        "ref_env": "TO",
        "requires_human_in_beta_prod": true
      }
    ]
  }
}|} in
  let cfg = expect_ok (Backpack.parse txt) in
  assert_equal [ "hci:canvas:excalidraw"; "hci:doc:markdown" ] cfg.provides;
  assert_equal [ "knowledge:vault" ] cfg.requires;
  (match cfg.tool with
   | None -> assert_failure "expected tool"
   | Some tm ->
       assert_equal (Some "bin/margin") tm.tm_bin;
       assert_equal [ "mg"; "mgn" ] tm.tm_aliases;
       assert_equal (Some [ "dune"; "build"; "src/main.exe" ]) tm.tm_build;
       assert_equal None tm.tm_skill;
       assert_equal (Some "skills") tm.tm_skills_dir;
       assert_equal (Some "extensions/margin") tm.tm_pi_extension);
  (match cfg.deployment with
   | None -> assert_failure "expected deployment"
   | Some dm ->
       assert_equal 2 (List.length dm.dm_targets);
       let t0 = List.nth dm.dm_targets 0 in
       assert_equal "demo" t0.dt_name;
       assert_equal Backpack.Local_service t0.dt_kind;
       assert_equal Backpack.On_release t0.dt_trigger;
       assert_equal None t0.dt_promote_from;
       assert_equal [ ("MODE", "paper") ] t0.dt_env;
       assert_equal (Some "TO") t0.dt_ref_env;
       assert_equal false t0.dt_requires_human_in_beta_prod;
       let t1 = List.nth dm.dm_targets 1 in
       assert_equal "prod" t1.dt_name;
       assert_equal Backpack.Remote_service t1.dt_kind;
       assert_equal Backpack.Manual t1.dt_trigger;
       assert_equal (Some "demo") t1.dt_promote_from;
       assert_equal (Some [ "make"; "rollback-prod" ]) t1.dt_rollback_cmd;
       assert_equal true t1.dt_requires_human_in_beta_prod);
  (* Round-trip render -> parse *)
  let rendered = Backpack.render cfg in
  assert_equal cfg (expect_ok (Backpack.parse rendered));
  (* Byte-compatible to_json when new fields are unset *)
  let minimal = expect_ok (Backpack.parse {|{"version":1,"repo":"dewey","lifecycle":"alpha","domain":"llm-tool","tool":{"bin":"dw","skill":"SKILL.md"}}|}) in
  let mj = Backpack.to_json minimal in
  assert_equal (`Assoc [ ("bin", `String "dw"); ("skill", `String "SKILL.md") ])
    (Yojson.Safe.Util.member "tool" mj);
  assert_equal `Null (Yojson.Safe.Util.member "provides" mj);
  assert_equal `Null (Yojson.Safe.Util.member "requires" mj);
  assert_equal `Null (Yojson.Safe.Util.member "deployment" mj);
  (* Capability grammar checks *)
  assert_bool "2-seg cap" (Backpack.is_valid_capability "a:b");
  assert_bool "3-seg cap" (Backpack.is_valid_capability "hci:canvas:excalidraw");
  assert_bool "4-seg cap" (Backpack.is_valid_capability "a:1:2-x:3");
  assert_bool "1-seg invalid" (not (Backpack.is_valid_capability "single"));
  assert_bool "5-seg invalid" (not (Backpack.is_valid_capability "a:b:c:d:e"));
  assert_bool "digit lead invalid" (not (Backpack.is_valid_capability "1a:b"));
  assert_bool "uppercase invalid" (not (Backpack.is_valid_capability "hci:Canvas"));
  assert_bool "dot invalid" (not (Backpack.is_valid_capability "discord.send"));
  assert_bool "empty seg invalid" (not (Backpack.is_valid_capability "hci::canvas"));
  (* Refusals: skill XOR skills_dir, alias collision/unsafe, empty/unsafe build *)
  expect_err "mutually exclusive"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","domain":"llm-tool","tool":{"skill":"SKILL.md","skills_dir":"skills"}}|});
  expect_err "must be a safe bare command name"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","domain":"llm-tool","tool":{"aliases":["bin/bad"]}}|});
  expect_err "duplicate tool.aliases entry"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","domain":"llm-tool","tool":{"aliases":["mg","mg"]}}|});
  expect_err "must be disjoint from effective bin"
    (Backpack.parse {|{"version":1,"repo":"margin","lifecycle":"alpha","domain":"llm-tool","tool":{"bin":"bin/margin","aliases":["margin"]}}|});
  expect_err "must be disjoint from effective bin"
    (Backpack.parse {|{"version":1,"repo":"margin","lifecycle":"alpha","domain":"llm-tool","tool":{"aliases":["margin"]}}|});
  expect_err "must be a non-empty array"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","domain":"llm-tool","tool":{"build":[]}}|});
  expect_err "non-empty executable without whitespace"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","domain":"llm-tool","tool":{"build":["make build"]}}|});
  expect_err "safe repo-relative path"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","domain":"llm-tool","tool":{"pi_extension":"../ext"}}|});
  (* Refusals: capability grammar & duplicates *)
  expect_err "capability grammar"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","provides":["bad.cap"]}|});
  expect_err "duplicate provides capability"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","provides":["hci:a","hci:a"]}|});
  expect_err "capability grammar"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","requires":["single"]}|});
  (* Refusals: deployment targets *)
  expect_err "is required"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","deployment":{"targets":[{"name":"demo","kind":"local_service","deploy_cmd":["make"],"requires_human_in_beta_prod":false}]}}|});
  expect_err "is required"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","deployment":{"targets":[{"name":"demo","kind":"local_service","trigger":"manual","deploy_cmd":["make"]}]}}|});
  expect_err "reserved target name"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","deployment":{"targets":[{"name":"local_tool","kind":"local_service","trigger":"manual","deploy_cmd":["make"],"requires_human_in_beta_prod":false}]}}|});
  expect_err "duplicate deployment target name"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","deployment":{"targets":[{"name":"demo","kind":"local_service","trigger":"manual","deploy_cmd":["make"],"requires_human_in_beta_prod":false},{"name":"demo","kind":"remote_service","trigger":"manual","deploy_cmd":["make"],"requires_human_in_beta_prod":true}]}}|});
  expect_err "unknown promote_from"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","deployment":{"targets":[{"name":"prod","kind":"remote_service","trigger":"manual","promote_from":"ghost","deploy_cmd":["make"],"requires_human_in_beta_prod":true}]}}|});
  expect_err "cannot promote_from itself"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","deployment":{"targets":[{"name":"prod","kind":"remote_service","trigger":"manual","promote_from":"prod","deploy_cmd":["make"],"requires_human_in_beta_prod":true}]}}|});
  expect_err "promote_from cycle"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","deployment":{"targets":[{"name":"a","kind":"local_service","trigger":"manual","promote_from":"b","deploy_cmd":["make"],"requires_human_in_beta_prod":false},{"name":"b","kind":"local_service","trigger":"manual","promote_from":"a","deploy_cmd":["make"],"requires_human_in_beta_prod":false}]}}|});
  expect_err "not a safe env key"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","deployment":{"targets":[{"name":"demo","kind":"local_service","trigger":"manual","deploy_cmd":["make"],"env":{"PATH":"/evil"},"requires_human_in_beta_prod":false}]}}|});
  expect_err "not a safe env key"
    (Backpack.parse {|{"version":1,"repo":"x","lifecycle":"alpha","deployment":{"targets":[{"name":"demo","kind":"local_service","trigger":"manual","deploy_cmd":["make"],"ref_env":"BAD-KEY","requires_human_in_beta_prod":false}]}}|})

let gen_slug =
  let open QCheck2.Gen in
  let ch = oneof [ char_range 'a' 'z'; char_range '0' '9'; return '-' ] in
  map (fun s -> "r" ^ s) (string_size ~gen:ch (int_range 0 12))

let gen_gate =
  let open QCheck2.Gen in
  let ch = oneof [ char_range 'a' 'z'; char_range '0' '9';
                   oneof_list [ ' '; '-'; '_'; '.'; '/'; '&'; '|'; '#'; '"'; '\\'; '='; '>' ] ] in
  map (fun s -> "cmd " ^ s) (string_size ~gen:ch (int_range 0 30))

let gen_lifecycle =
  QCheck2.Gen.oneof_list [ Backpack.Alpha; Backpack.Beta; Backpack.Prod ]

let gen_tier =
  QCheck2.Gen.oneof_list [ Backpack.Flash_lite; Backpack.Flash; Backpack.Pro ]

let gen_role_map =
  let open QCheck2.Gen in
  let* t1 = gen_tier in
  let* has_craft = bool in
  let* t2 = gen_tier in
  let* has_rc = bool in
  let* t3 = gen_tier in
  return
    ([ (Backpack.Correctness, t1) ]
     @ (if has_craft then [ (Backpack.Craft, t2) ] else [])
     @ (if has_rc then [ (Backpack.Red_chair, t3) ] else []))

let gen_execution_graders =
  let open QCheck2.Gen in
  let* use_default = bool in
  if use_default then return Backpack.default_execution_graders
  else
    let* eg_micro = gen_role_map in
    let* eg_standard = gen_role_map in
    let* eg_high_blast_radius = gen_role_map in
    let* eg_mechanical_delta = gen_role_map in
    return { Backpack.eg_micro; eg_standard; eg_high_blast_radius; eg_mechanical_delta }

let gen_planning_passes =
  let open QCheck2.Gen in
  let* use_default = bool in
  if use_default then return Backpack.default_planning_passes
  else
    let* m1 = option gen_tier in
    let* m2 = option gen_tier in
    let* with_custom = bool in
    let* custom_slug = gen_slug in
    let entry =
      [ { Backpack.ps_id = "codebase-spirit"; ps_model = m1; ps_prompt_file = None };
        { Backpack.ps_id = "simplifier"; ps_model = m2; ps_prompt_file = None } ]
      @ (if with_custom then
           [ { Backpack.ps_id = "custom-" ^ custom_slug; ps_model = m1;
               ps_prompt_file = Some ("docs/passes/" ^ custom_slug ^ ".md") } ]
         else []) in
    let exit = [ { Backpack.ps_id = "red-chair"; ps_model = m2; ps_prompt_file = None } ] in
    return { Backpack.pp_entry = entry; pp_exit = exit }

let gen_cfg =
  let open QCheck2.Gen in
  let* repo = gen_slug in
  let* lifecycle = gen_lifecycle in
  let* lifecycle_note = option gen_gate in
  let* domains =
    oneof_list
      [ []; [ Backpack.Llm_tool ]; [ Backpack.Web_automation ]; [ Backpack.Rich_web_ui ];
        [ Backpack.Llm_tool; Backpack.Web_automation ];
        [ Backpack.Llm_tool; Backpack.Rich_web_ui ];
        [ Backpack.Llm_tool; Backpack.Web_automation; Backpack.Rich_web_ui ] ] in
  let* tool =
    if List.mem Backpack.Llm_tool domains then
      option
        (let* tm_bin = option gen_slug in
         let* has_alias = bool in
         let tm_aliases = if has_alias then [ "a-" ^ repo ] else [] in
         let* tm_build = option (return [ "make"; "build" ]) in
         let* skill_choice = int_range 0 2 in
         let* sk = gen_slug in
         let tm_skill = if skill_choice = 1 then Some ("skills/" ^ sk ^ "/SKILL.md") else None in
         let tm_skills_dir = if skill_choice = 2 then Some ("skills/" ^ sk) else None in
         let* tm_pi_extension = option (map (fun s -> "extensions/" ^ s) gen_slug) in
         return { Backpack.tm_bin; tm_aliases; tm_build; tm_skill; tm_skills_dir; tm_pi_extension })
    else return None in
  let* uses_tools =
    let* n = int_range 0 3 in
    let* raw = list_size (return n) gen_slug in
    return (List.sort_uniq String.compare raw) in
  let* provides =
    oneof_list [ []; [ "hci:canvas:excalidraw" ]; [ "hci:canvas:excalidraw"; "knowledge:vault" ] ] in
  let* requires = oneof_list [ []; [ "knowledge:vault" ] ] in
  let* deployment =
    option
      (let* kind = oneof_list [ Backpack.Local_service; Backpack.Remote_service ] in
       let* trigger = oneof_list [ Backpack.On_release; Backpack.Manual ] in
       let* human = bool in
       return
         { Backpack.dm_targets =
             [ { Backpack.dt_name = "demo"; dt_kind = kind; dt_trigger = trigger;
                 dt_promote_from = None; dt_deploy_cmd = [ "make"; "deploy" ];
                 dt_verify_cmd = Some [ "make"; "verify" ];
                 dt_rollback_cmd = Some [ "make"; "rollback" ];
                 dt_env = [ ("MODE", "demo") ]; dt_ref_env = Some "TO";
                 dt_requires_human_in_beta_prod = human } ] }) in
  let* planning_passes = gen_planning_passes in
  let* execution_gate = option gen_gate in
  let* execution_fast_gate =
    match execution_gate with
    | Some _ -> option gen_gate
    | None -> return None in
  let* execution_graders = gen_execution_graders in
  let* warden_grade_wall_s = option (int_range 1 3600) in
  let* release_target = option gen_slug in
  let* release_auto_land = option bool in
  return { Backpack.version = 1; repo; lifecycle; lifecycle_note;
           domains; tool; uses_tools; provides; requires; deployment;
           planning_passes; execution_gate; execution_fast_gate; execution_graders;
           warden_grade_wall_s; release_target; release_auto_land }

let law_render_parse_roundtrip_and_line_cap =
  QCheck2.Test.make ~count:300 ~name:"law_render_parse_roundtrip_and_line_cap"
    gen_cfg
    (fun cfg ->
       let rendered = Backpack.render cfg in
       let nlines = List.length (String.split_on_char '\n' (String.trim rendered)) in
       let max_lines =
         if cfg.provides = [] && cfg.requires = [] && cfg.deployment = None then 15 else 16 in
       match Backpack.parse rendered with
       | Ok parsed ->
           nlines <= max_lines
           && { parsed with execution_graders = Backpack.default_execution_graders }
              = { cfg with execution_graders = Backpack.default_execution_graders }
           && Backpack.execution_graders_equal parsed.execution_graders cfg.execution_graders
       | Error _ -> false)

let case_alpha_move_fast_posture_and_unchanged_beta_prod _ =
  let has s sub =
    try ignore (Str.search_forward (Str.regexp_string sub) s 0); true
    with Not_found -> false in
  let alpha = Backpack.lifecycle_posture Backpack.Alpha in
  assert_bool "alpha names MOVE FAST" (has alpha "MOVE FAST");
  assert_bool "alpha prefers simplest breaking change" (has alpha "simplest breaking change");
  assert_bool "alpha rejects compat shims/migrations/rollback"
    (has alpha "no backwards-compat shims, migration helpers, or rollback tooling for hypothetical users");
  assert_bool "alpha skips blast_radius" (has alpha "blast_radius skipped");
  assert_bool "alpha ships before dogfooding via installed command"
    (has alpha "ship before dogfooding via the installed command");
  assert_bool "alpha preserves destructive data/config owner approval"
    (has alpha "explicit owner approval for destructive data/config changes");
  assert_equal ~printer:Fun.id
    "dogfooding: rewrites allowed, no strict backwards compat (trailing version may matter), blast_radius required"
    (Backpack.lifecycle_posture Backpack.Beta);
  assert_equal ~printer:Fun.id
    "live users/capital: strict backwards compat, migrations, and rollback required; blast_radius emphasized"
    (Backpack.lifecycle_posture Backpack.Prod)

let case_release_auto_land_parse_render_and_refusals _ =
  let cfg_off =
    expect_ok
      (Backpack.parse
         {|{"version":1,"repo":"bp3","lifecycle":"alpha","release":{"target":"master","auto_land":false}}|}) in
  assert_equal (Some "master") cfg_off.release_target;
  assert_equal (Some false) cfg_off.release_auto_land;
  assert_equal (`Bool false) Yojson.Safe.Util.(Backpack.to_json cfg_off |> member "release" |> member "auto_land");
  let rt = expect_ok (Backpack.parse (Backpack.render cfg_off)) in
  assert_equal (Some false) rt.release_auto_land;
  let cfg_only_flag =
    expect_ok
      (Backpack.parse
         {|{"version":1,"repo":"bp3","lifecycle":"beta","release":{"auto_land":true}}|}) in
  assert_equal None cfg_only_flag.release_target;
  assert_equal (Some true) cfg_only_flag.release_auto_land;
  assert_equal (Some true) (expect_ok (Backpack.parse (Backpack.render cfg_only_flag))).release_auto_land;
  let cfg_default =
    expect_ok (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha"}|}) in
  assert_equal None cfg_default.release_auto_land;
  assert_equal `Null Yojson.Safe.Util.(Backpack.to_json cfg_default |> member "release" |> member "auto_land");
  (match Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","release":{"auto_land":"yes"}}|} with
   | Error msg -> assert_bool ("expected boolean error: " ^ msg) (Util.contains_sub msg "release.auto_land must be a boolean")
   | Ok _ -> assert_failure "non-boolean release.auto_land should fail")

let case_execution_fast_gate_parse_render_and_refusals _ =
  let txt = {|{
  "version": 1,
  "repo": "bp3",
  "lifecycle": "alpha",
  "execution": {
    "gate": "make check-full",
    "fast_gate": "make check"
  }
}|} in
  let cfg = expect_ok (Backpack.parse txt) in
  assert_equal (Some "make check-full") cfg.execution_gate;
  assert_equal (Some "make check") cfg.execution_fast_gate;
  let j = Backpack.to_json cfg in
  assert_equal (`String "make check") Yojson.Safe.Util.(j |> member "execution" |> member "fast_gate");
  let rendered = Backpack.render cfg in
  let nlines = List.length (String.split_on_char '\n' (String.trim rendered)) in
  assert_bool ("fast_gate render <= 15 lines, got " ^ string_of_int nlines) (nlines <= 15);
  assert_bool "fast_gate rendered on execution line" (Util.contains_sub rendered {|"fast_gate": "make check"|});
  assert_equal cfg (expect_ok (Backpack.parse rendered));
  (* Single-tier manifest keeps fast_gate=None and omits it from render *)
  let single = expect_ok (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","execution":{"gate":"make check-full"}}|}) in
  assert_equal None single.execution_fast_gate;
  assert_equal `Null Yojson.Safe.Util.(Backpack.to_json single |> member "execution" |> member "fast_gate");
  assert_bool "single-tier omits fast_gate" (not (Util.contains_sub (Backpack.render single) "fast_gate"));
  (* Refusals: fast_gate without gate, blank, non-string, duplicate *)
  expect_err "execution.fast_gate requires execution.gate"
    (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","execution":{"fast_gate":"make check"}}|});
  expect_err "execution.fast_gate must be non-empty"
    (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","execution":{"gate":"make check-full","fast_gate":"   "}}|});
  expect_err "execution.fast_gate must be a string"
    (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","execution":{"gate":"make check-full","fast_gate":42}}|});
  expect_err "duplicate key execution.fast_gate"
    (Backpack.parse {|{"version":1,"repo":"bp3","lifecycle":"alpha","execution":{"gate":"make check-full","fast_gate":"a","fast_gate":"b"}}|})

let () =
  run_test_tt_main
    ("backpack" >::: [
       "case_execution_fast_gate_parse_render_and_refusals" >:: case_execution_fast_gate_parse_render_and_refusals;
       "case_release_auto_land_parse_render_and_refusals" >:: case_release_auto_land_parse_render_and_refusals;
       "case_minimal_manifest" >:: case_minimal_manifest;
       "case_alpha_move_fast_posture_and_unchanged_beta_prod" >:: case_alpha_move_fast_posture_and_unchanged_beta_prod;
       "case_execution_graders_overrides_and_refusals" >:: case_execution_graders_overrides_and_refusals;
       "case_planning_passes_and_prompt_file_validation" >:: case_planning_passes_and_prompt_file_validation;
       "case_legacy_grade_key_migration_hint" >:: case_legacy_grade_key_migration_hint;
       "case_predictor_full_manifest" >:: case_predictor_full_manifest;
       "case_all_lifecycles_and_escapes_preserved" >:: case_all_lifecycles_and_escapes_preserved;
       "case_render_default_under_15_lines_and_parses" >:: case_render_default_under_15_lines_and_parses;
       "case_validation_refusals" >:: case_validation_refusals;
       "case_applicative_multi_error_accumulation" >:: case_applicative_multi_error_accumulation;
       "case_warning_and_json_shape" >:: case_warning_and_json_shape;
       "case_domain_tool_and_uses_tools" >:: case_domain_tool_and_uses_tools;
       "case_registry_tool_capabilities_and_deployment" >:: case_registry_tool_capabilities_and_deployment;
       QCheck_ounit.to_ounit2_test law_render_parse_roundtrip_and_line_cap;
     ])
