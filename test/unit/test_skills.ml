open OUnit2

let j s = Yojson.Safe.from_string s

let case_render_skill_notice_and_freshness _ =
  let src = "---\nname: warden\ndescription: Land a bp3 quest.\n---\n\n# Warden\nBody.\n" in
  let r_untagged = Skills.render_skill ~skill:"warden" ~harness:"agy" ~release_tag:None src in
  let want_untagged =
    "---\nname: warden\ndescription: Land a bp3 quest.\n---\n\
     <!-- GENERATED from skills/warden/SKILL.md by: bp3 skills install --harness=agy. Edit the source, then re-run. -->\n\n\
     # Warden\nBody.\n" in
  assert_equal ~printer:Fun.id want_untagged r_untagged;
  assert_equal ~printer:Fun.id src (Skills.strip_generated_notice r_untagged);
  assert_bool "has notice" (Skills.has_generated_notice r_untagged);
  assert_bool "fresh untagged" (Skills.is_render_fresh ~skill:"warden" ~release_tag:None ~src ~rendered:r_untagged);
  assert_bool "stale when tag required"
    (not (Skills.is_render_fresh ~skill:"warden" ~release_tag:(Some "v0.14.0") ~src ~rendered:r_untagged));
  let r_tagged = Skills.render_skill ~skill:"warden" ~harness:"claude" ~release_tag:(Some "v0.14.0") src in
  let want_notice =
    "<!-- GENERATED from skills/warden/SKILL.md (v0.14.0) by: bp3 skills install --harness=claude. Edit the source, then re-run. -->" in
  assert_equal ~printer:Fun.id want_notice (Skills.generated_notice_line r_tagged);
  assert_bool "fresh tagged" (Skills.is_render_fresh ~skill:"warden" ~release_tag:(Some "v0.14.0") ~src ~rendered:r_tagged);
  assert_bool "stale body drift"
    (not (Skills.is_render_fresh ~skill:"warden" ~release_tag:(Some "v0.14.0") ~src ~rendered:(r_tagged ^ "\ndrift\n")));
  assert_bool "stale wrong tag"
    (not (Skills.is_render_fresh ~skill:"warden" ~release_tag:(Some "v0.15.0") ~src ~rendered:r_tagged))

let case_plan_claude_and_muse_hooks_merge_preserves_custom_and_idempotent _ =
  let existing = j {|{
    "keepMe": true,
    "hooks": {
      "SessionStart": [{"hooks": [{"type": "command", "command": "echo custom-claude-hook"}]}],
      "PreToolUse": [{"matcher": "Edit", "hooks": [{"type": "command", "command": "echo custom-edit"}]}]
    }
  }|} in
  let hook_cmd = "bp3 q hooks || true" in
  let merged = match Skills.plan_claude_hooks_merge ~hook_cmd ~include_post_llm:false existing with
    | Ok v -> v
    | Error e -> assert_failure ("claude merge failed: " ^ e) in
  let open Yojson.Safe.Util in
  assert_equal true (to_bool (member "keepMe" merged));
  let hooks = member "hooks" merged in
  assert_equal ~printer:string_of_int 2 (List.length (to_list (member "SessionStart" hooks)));
  assert_equal ~printer:string_of_int 2 (List.length (to_list (member "PreToolUse" hooks)));
  assert_equal `Null (member "PostLLMCall" hooks);
  let merged2 = match Skills.plan_claude_hooks_merge ~hook_cmd ~include_post_llm:false merged with
    | Ok v -> v
    | Error e -> assert_failure ("claude re-merge failed: " ^ e) in
  assert_equal ~printer:Yojson.Safe.to_string merged merged2;
  let muse = match Skills.plan_claude_hooks_merge ~hook_cmd ~include_post_llm:true (j "{}") with
    | Ok v -> v
    | Error e -> assert_failure ("muse merge failed: " ^ e) in
  assert_equal ~printer:string_of_int 1 (List.length (to_list (member "PostLLMCall" (member "hooks" muse))));
  (match Skills.plan_claude_hooks_merge ~hook_cmd ~include_post_llm:false (j {|{"hooks": 42}|}) with
   | Error _ -> ()
   | Ok _ -> assert_failure "expected error on non-object hooks")

let case_plan_agy_hooks_and_pi_settings_merge _ =
  let existing = j {|{"my-custom-hook": {"Stop": [{"type": "command", "command": "echo custom-agy-stop"}]}}|} in
  let merged = match Skills.plan_agy_hooks_merge ~hook_cmd:"bp3 q hooks || true" existing with
    | Ok v -> v
    | Error e -> assert_failure ("agy merge failed: " ^ e) in
  let open Yojson.Safe.Util in
  assert_bool "custom key kept" (member "my-custom-hook" merged <> `Null);
  assert_bool "bp3 key added" (member "bp3" merged <> `Null);
  assert_bool "bp3 PreToolUse present" (member "PreToolUse" (member "bp3" merged) <> `Null);
  let pre_matcher =
    merged |> member "bp3" |> member "PreToolUse" |> to_list |> List.hd |> member "matcher" |> to_string in
  let post_matcher =
    merged |> member "bp3" |> member "PostToolUse" |> to_list |> List.hd |> member "matcher" |> to_string in
  assert_equal ~printer:Fun.id "run_command|write_file|edit_file" pre_matcher;
  assert_equal ~printer:Fun.id "run_command|write_file|edit_file" post_matcher;
  let pi_in = j {|{"defaultModel": "keep", "skills": ["/extra", "!**/.agents/skills/quest/SKILL.md", "!**/.agents/skills/bp3g/SKILL.md"]}|} in
  let pi_out = match Skills.plan_pi_settings_merge ~dev_skills:Skills.dev_skills
      ~drop_skills:(Skills.core_skills @ Skills.retired_skills) pi_in with
    | Ok v -> v
    | Error e -> assert_failure ("pi merge failed: " ^ e) in
  let skills = List.map to_string (to_list (member "skills" pi_out)) in
  assert_equal ~printer:(String.concat ",")
    [ "/extra";
      "!**/.agents/skills/add-bp3-skill/SKILL.md";
      "!**/.agents/skills/add-yap-skill/SKILL.md";
      "!**/.agents/skills/using-bp3/SKILL.md" ]
    skills;
  (match Skills.plan_pi_settings_merge ~dev_skills:Skills.dev_skills ~drop_skills:[] (j {|{"skills": null}|}) with
   | Error _ -> ()
   | Ok _ -> assert_failure "skills:null must fail");
  (match Skills.plan_pi_settings_merge ~dev_skills:Skills.dev_skills ~drop_skills:[] (j {|{"skills": [1]}|}) with
   | Error _ -> ()
   | Ok _ -> assert_failure "skills:[1] must fail")

let case_plan_prune_json_surgery_preserves_user_entries_and_empties_cleanly _ =
  let claude_only_bp3 = j {|{"hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "bp3 q hooks || true"}]}]}}|} in
  assert_equal (Ok None) (Skills.plan_prune_claude_settings claude_only_bp3);
  let claude_mixed = j {|{"keep": 1, "hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "echo keep"}]}, {"hooks": [{"type": "command", "command": "bp3 q hooks || true"}]}]}}|} in
  (match Skills.plan_prune_claude_settings claude_mixed with
   | Ok (Some v) ->
       let open Yojson.Safe.Util in
       assert_equal 1 (to_int (member "keep" v));
       assert_equal 1 (List.length (to_list (member "SessionStart" (member "hooks" v))))
   | _ -> assert_failure "expected partial claude settings");
  let agy_only = j {|{"bp3": {"Stop": []}}|} in
  assert_equal (Ok None) (Skills.plan_prune_agy_hooks agy_only);
  let agy_mixed = j {|{"bp3": {"Stop": []}, "custom": {"Stop": []}}|} in
  (match Skills.plan_prune_agy_hooks agy_mixed with
   | Ok (Some v) ->
       assert_equal `Null (Yojson.Safe.Util.member "bp3" v);
       assert_bool "custom kept" (Yojson.Safe.Util.member "custom" v <> `Null)
   | _ -> assert_failure "expected partial agy hooks");
  let pi_only = j {|{"skills": ["!**/.agents/skills/quest/SKILL.md"]}|} in
  assert_equal (Ok None) (Skills.plan_prune_pi_settings ~drop_skills:Skills.core_skills pi_only);
  let pi_mixed = j {|{"skills": ["/keep", "!**/.agents/skills/quest/SKILL.md"]}|} in
  (match Skills.plan_prune_pi_settings ~drop_skills:Skills.core_skills pi_mixed with
   | Ok (Some v) ->
       let xs = List.map Yojson.Safe.Util.to_string (Yojson.Safe.Util.to_list (Yojson.Safe.Util.member "skills" v)) in
       assert_equal [ "/keep" ] xs
   | _ -> assert_failure "expected partial pi settings");
  let pi_no_skills = j {|{"defaultModel": "keep"}|} in
  assert_equal (Ok (Some pi_no_skills)) (Skills.plan_prune_pi_settings ~drop_skills:Skills.core_skills pi_no_skills)

let case_cli_arg_parsing_and_skill_set_completeness _ =
  (match Skills.parse_install_args [ "--mode"; "host" ] with
   | Error msg -> assert_bool "mentions derived" (Util.contains_sub msg "derived from the repo")
   | Ok _ -> assert_failure "--mode must be rejected");
  (match Skills.parse_no_args [ "--mode=self" ] with
   | Error msg -> assert_bool "mentions derived" (Util.contains_sub msg "derived from the repo")
   | Ok _ -> assert_failure "--mode=self must be rejected");
  (match Skills.parse_install_args [ "--global"; "--harness=agy" ] with
   | Ok { global_only = true; harnesses = [ "agy" ] } -> ()
   | _ -> assert_failure "expected global agy");
  (match Skills.parse_install_args [ "--harness"; "unknown" ] with
   | Error _ -> ()
   | Ok _ -> assert_failure "unknown harness must fail");
  (* Every source skill under skills/*/SKILL.md is in core_skills XOR dev_skills *)
  let skills_dir = "../../skills" in
  let entries = Sys.readdir skills_dir |> Array.to_list |> List.filter (fun name ->
      Sys.file_exists (Filename.concat (Filename.concat skills_dir name) "SKILL.md")) in
  assert_bool "found repo skills" (List.length entries >= 13);
  List.iter (fun s ->
      assert_bool (s ^ " is a core skill") (List.mem s Skills.core_skills))
    [ "pitch"; "map"; "induct"; "induct-quest"; "induct-map"; "induct-human-in-loop" ];
  assert_bool "pitch must reach hosts, not just self"
    (not (List.mem "pitch" Skills.dev_skills));
  List.iter (fun s ->
      assert_bool (s ^ " is a retired skill") (List.mem s Skills.retired_skills);
      assert_bool (s ^ " is not a core skill") (not (List.mem s Skills.core_skills)))
    [ "induct-yolo"; "induct-quest-yolo"; "induct-map-yolo" ];
  List.iter (fun id ->
      let in_core = List.mem id Skills.core_skills in
      let in_dev = List.mem id Skills.dev_skills in
      assert_bool ("skill " ^ id ^ " must be in core XOR dev") (in_core <> in_dev)) entries;
  let fresh = Skills.check_verdict_json ~mode:"self" ~skills_checked:10 ~stale:[] in
  assert_equal true (Yojson.Safe.Util.(to_bool (member "ok" fresh)));
  let stale_v = Skills.check_verdict_json ~mode:"host" ~skills_checked:5 ~stale:[ ("quest", "/a", "skills/quest/SKILL.md") ] in
  assert_equal false (Yojson.Safe.Util.(to_bool (member "ok" stale_v)));
  let pj = Skills.prune_verdict_json ~mode:"host" ~pruned_skills:[ ".agents/skills/quest" ] ~pruned_hooks:[ ".claude/hooks.json" ] in
  assert_equal "host" (Yojson.Safe.Util.(to_string (member "mode" pj)))

let law_render_and_strip_notice_round_trips =
  let open QCheck2.Gen in
  let safe_line = string_size ~gen:(char_range 'a' 'z') (int_range 1 30) in
  QCheck2.Test.make ~count:200 ~name:"law_render_and_strip_notice_round_trips"
    (quad safe_line (oneof_list [ None; Some "v0.14.0" ]) (list_size (int_range 0 5) safe_line) (oneof_list Skills.all_harnesses))
    (fun (skill, release_tag, body_lines, harness) ->
      let src = String.concat "\n" ([ "---"; "name: " ^ skill; "description: test"; "---" ] @ body_lines @ [ "" ]) in
      let rendered = Skills.render_skill ~skill ~harness ~release_tag src in
      Skills.strip_generated_notice rendered = src
      && Skills.has_generated_notice rendered
      && Skills.is_render_fresh ~skill ~release_tag ~src ~rendered)

let law_hook_merges_are_idempotent_and_preserve_custom_keys =
  let open QCheck2.Gen in
  let key_gen = map (fun s -> "custom_" ^ s) (string_size ~gen:(char_range 'a' 'z') (int_range 1 10)) in
  let cmd_gen = map (fun s -> "echo " ^ s) (string_size ~gen:(char_range 'a' 'z') (int_range 1 12)) in
  QCheck2.Test.make ~count:200 ~name:"law_hook_merges_are_idempotent_and_preserve_custom_keys"
    (triple key_gen cmd_gen bool)
    (fun (custom_key, custom_cmd, include_post_llm) ->
      let hook_cmd = "bp3 q hooks || true" in
      let claude_in = `Assoc [
        (custom_key, `Bool true);
        ("hooks", `Assoc [
          ("SessionStart", `List [
            `Assoc [ ("hooks", `List [ `Assoc [ ("type", `String "command"); ("command", `String custom_cmd) ] ]) ]
          ])
        ])
      ] in
      let claude_ok = match Skills.plan_claude_hooks_merge ~hook_cmd ~include_post_llm claude_in with
        | Ok m1 ->
            (match Skills.plan_claude_hooks_merge ~hook_cmd ~include_post_llm m1 with
             | Ok m2 ->
                 m1 = m2
                 && Yojson.Safe.Util.member custom_key m1 = `Bool true
                 && List.length (Yojson.Safe.Util.(to_list (member "SessionStart" (member "hooks" m1)))) = 2
             | Error _ -> false)
        | Error _ -> false in
      let agy_in = `Assoc [ (custom_key, `String custom_cmd) ] in
      let agy_ok = match Skills.plan_agy_hooks_merge ~hook_cmd agy_in with
        | Ok a1 ->
            (match Skills.plan_agy_hooks_merge ~hook_cmd a1 with
             | Ok a2 -> a1 = a2 && Yojson.Safe.Util.member custom_key a1 = `String custom_cmd
             | Error _ -> false)
        | Error _ -> false in
      claude_ok && agy_ok)

let case_validate_skill_md_and_frontmatter_args _ =
  (* Valid single-line, double-quoted, single-quoted, and block-scalar frontmatter *)
  let ok_cases = [
    ("warden", "---\nname: warden\ndescription: Land a bp3 quest.\n---\n# Body\n");
    ("add-yap-skill", "---\nname: add-yap-skill\ndescription: \"Add a skill: clarify, prior art, and tests.\"\n---\n");
    ("quoted-single", "---\nname: 'quoted-single'\ndescription: 'It''s a single-quoted description: ok.'\n---\n");
    ("folded-desc", "---\nname: folded-desc\ndescription: >-\n  Multi-line folded\n  description text.\n---\n");
    ("literal-desc", "---\nname: literal-desc\ndescription: |\n  Line one.\n  Line two.\n---\n");
    ("crlf-ok", "---\r\nname: crlf-ok\r\ndescription: Works on CRLF.\r\n---\r\n");
  ] in
  List.iter (fun (id, src) ->
    match Skills.validate_skill_md ~id src with
    | Ok () -> ()
    | Error e -> assert_failure (Printf.sprintf "expected Ok for %s, got Error: %s" id e))
    ok_cases;
  (* Negative cases: missing fences, bad id, name mismatch, blank/non-string desc, broken YAML *)
  let bad_cases = [
    ("BadId", "---\nname: BadId\ndescription: ok\n---\n");
    ("missing-open", "name: missing-open\ndescription: ok\n---\n");
    ("missing-close", "---\nname: missing-close\ndescription: ok\n");
    ("wrong-name", "---\nname: other\ndescription: ok\n---\n");
    ("no-desc", "---\nname: no-desc\n---\n");
    ("blank-desc", "---\nname: blank-desc\ndescription: \"   \"\n---\n");
    ("bool-desc", "---\nname: bool-desc\ndescription: true\n---\n");
    ("num-desc", "---\nname: num-desc\ndescription: 42\n---\n");
    ("arr-desc", "---\nname: arr-desc\ndescription: [a, b]\n---\n");
    ("obj-desc", "---\nname: obj-desc\ndescription: {a: 1}\n---\n");
    ("null-desc", "---\nname: null-desc\ndescription: null\n---\n");
    ("unclosed-dq", "---\nname: unclosed-dq\ndescription: \"unterminated\n---\n");
    ("unclosed-sq", "---\nname: unclosed-sq\ndescription: 'unterminated\n---\n");
    ("bad-line", "---\nname: bad-line\nnot a mapping line\ndescription: ok\n---\n");
    ("unquoted-colon", "---\nname: unquoted-colon\ndescription: foo: bar\n---\n");
  ] in
  List.iter (fun (id, src) ->
    match Skills.validate_skill_md ~id src with
    | Error _ -> ()
    | Ok () -> assert_failure ("expected Error for negative case: " ^ id))
    bad_cases;
  (* Check real repo skills directory via Skills_io.validate_skills_dirs (0 forks) *)
  (match Skills_io.validate_skills_dirs [ "../../skills" ] with
   | Ok n -> assert_bool "validated >= 13 repo skills" (n >= 13)
   | Error e -> assert_failure ("repo skills frontmatter failed: " ^ e));
  (match Skills_io.validate_skills_dirs [ "/nonexistent-bp3-skills-dir" ] with
   | Error _ -> ()
   | Ok _ -> assert_failure "nonexistent dir must fail");
  (* CLI check arg parsing *)
  assert_equal (Ok Skills.Freshness) (Skills.parse_check_args []);
  assert_equal (Ok (Skills.Frontmatter [ "skills"; ".pi/skills" ]))
    (Skills.parse_check_args [ "--frontmatter"; "skills"; ".pi/skills" ]);
  (match Skills.parse_check_args [ "--frontmatter" ] with
   | Error _ -> ()
   | Ok _ -> assert_failure "--frontmatter without dirs must fail");
  (match Skills.parse_check_args [ "--mode=self" ] with
   | Error msg -> assert_bool "mentions derived" (Util.contains_sub msg "derived from the repo")
   | Ok _ -> assert_failure "--mode must fail")

let suite =
  "skills" >::: [
    "case_render_skill_notice_and_freshness" >:: case_render_skill_notice_and_freshness;
    "case_plan_claude_and_muse_hooks_merge_preserves_custom_and_idempotent" >:: case_plan_claude_and_muse_hooks_merge_preserves_custom_and_idempotent;
    "case_plan_agy_hooks_and_pi_settings_merge" >:: case_plan_agy_hooks_and_pi_settings_merge;
    "case_plan_prune_json_surgery_preserves_user_entries_and_empties_cleanly" >:: case_plan_prune_json_surgery_preserves_user_entries_and_empties_cleanly;
    "case_cli_arg_parsing_and_skill_set_completeness" >:: case_cli_arg_parsing_and_skill_set_completeness;
    "case_validate_skill_md_and_frontmatter_args" >:: case_validate_skill_md_and_frontmatter_args;
    QCheck_ounit.to_ounit2_test law_render_and_strip_notice_round_trips;
    QCheck_ounit.to_ounit2_test law_hook_merges_are_idempotent_and_preserve_custom_keys;
  ]

let () = run_test_tt_main suite
