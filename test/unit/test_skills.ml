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
  assert_equal ~msg:"every registered skill has exactly one classified source"
    (List.sort String.compare entries)
    (List.sort String.compare (Skills.core_skills @ Skills.dev_skills));
  assert_equal ["code-reader"] (List.filter ((=) "code-reader") Skills.core_skills);
  assert_bool "code-reader is neither dev nor retired"
    (not (List.mem "code-reader" (Skills.dev_skills @ Skills.retired_skills)));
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

(* ---------- In-process FS / CLI helpers (0 subprocess forks) ---------- *)

let rec mkdir_p path =
  if path = "" || path = "/" || path = "." || (try Sys.is_directory path with Sys_error _ -> false) then ()
  else begin
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let rec rm_rf path =
  if not (Sys.file_exists path) then ()
  else
    let is_d =
      try (Unix.lstat path).Unix.st_kind = Unix.S_DIR
      with Unix.Unix_error _ -> false in
    if is_d then begin
      (try Array.iter (fun n -> rm_rf (Filename.concat path n)) (Sys.readdir path)
       with Sys_error _ -> ());
      (try Unix.rmdir path with Unix.Unix_error _ -> ())
    end else
      (try Unix.unlink path with Unix.Unix_error _ -> ())

let read_file path =
  let ic = open_in_bin path in
  Fun.protect ~finally:(fun () -> close_in_noerr ic) (fun () ->
      really_input_string ic (in_channel_length ic))

let write_file path content =
  mkdir_p (Filename.dirname path);
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () -> output_string oc content)

let rec copy_tree src dst =
  if Sys.is_directory src then begin
    mkdir_p dst;
    Array.iter (fun name ->
        copy_tree (Filename.concat src name) (Filename.concat dst name))
      (Sys.readdir src)
  end else
    write_file dst (read_file src)

let with_temp_dir prefix f =
  let base = Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "%s-%d-%d" prefix (Unix.getpid ()) (Random.int 1_000_000)) in
  mkdir_p base;
  Fun.protect ~finally:(fun () -> rm_rf base) (fun () -> f base)

let mk_stub_repo ?(self = false) dir =
  mkdir_p (Filename.concat dir ".git/objects");
  write_file (Filename.concat dir ".git/HEAD") "ref: refs/heads/master\n";
  if self then begin
    mkdir_p (Filename.concat dir "src/quest");
    write_file (Filename.concat dir "src/quest/main.ml") "(* stub *)\n";
    write_file (Filename.concat dir "bin/bp3") "#!/bin/sh\n"
  end

let count_lines s =
  if s = "" then 0
  else
    let n = List.length (String.split_on_char '\n' s) in
    if s.[String.length s - 1] = '\n' then n - 1 else n

let lines_of s =
  let ls = String.split_on_char '\n' s in
  match List.rev ls with
  | "" :: rest -> List.rev rest
  | _ -> ls

let line_index_matching pred text =
  let rec loop idx = function
    | [] -> None
    | l :: rest -> if pred l then Some idx else loop (idx + 1) rest in
  loop 1 (lines_of text)

let assert_has ~label hay needle =
  assert_bool (Printf.sprintf "%s: expected %S" label needle) (Util.contains_sub hay needle)

let assert_lacks ~label hay needle =
  assert_bool (Printf.sprintf "%s: unexpected %S" label needle) (not (Util.contains_sub hay needle))

let assert_lacks_re ~label hay re =
  let rx = Str.regexp re in
  let found =
    try ignore (Str.search_forward rx hay 0); true
    with Not_found -> false in
  assert_bool (Printf.sprintf "%s: unexpected match for /%s/" label re) (not found)

(* Port of check_paste_safe_skill_blocks from test/skills.sh (Ticket #131) *)
let check_paste_safe_blocks ~label ~min_blocks text =
  let human_cmd_re =
    Str.regexp "\\(bp3[ \t]+q[ \t]+\\(approve\\|.*e[ \t]+resume\\)\\|bp3[ \t]+map[ \t]+unlock\\|bp3[ \t]+release\\)" in
  let trailing_bs_ws_re = Str.regexp "\\\\[ \t]+$" in
  let bang_prefix_re = Str.regexp "^[ \t]*!" in
  let is_comment l =
    let t = String.trim l in
    t = "" || t.[0] = '#' in
  let validate_block b =
    let is_human =
      try ignore (Str.search_forward human_cmd_re b 0); true
      with Not_found -> false in
    if not is_human then Ok false
    else
      let active = List.filter (fun l -> not (is_comment l)) (lines_of b) in
      let n = List.length active in
      if n = 0 then Error (label ^ ": empty human command block")
      else
        let rec check i = function
          | [] -> Ok true
          | l :: rest ->
              let has_trail =
                try ignore (Str.search_forward trailing_bs_ws_re l 0); true
                with Not_found -> false in
              let has_bang = Str.string_match bang_prefix_re l 0 in
              if has_trail then Error (label ^ ": trailing whitespace after backslash: " ^ l)
              else if i > 0 && has_bang then Error (label ^ ": Pi bang (!) allowed only on line 1: " ^ l)
              else if i < n - 1 && (String.length l = 0 || l.[String.length l - 1] <> '\\') then
                Error (label ^ ": non-final line missing trailing backslash: " ^ l)
              else check (i + 1) rest in
        check 0 active in
  let rec scan in_fence acc found = function
    | [] ->
        if found < min_blocks then
          Error (Printf.sprintf "%s: expected >= %d paste-safe blocks, found %d" label min_blocks found)
        else Ok found
    | line :: rest ->
        let trimmed = String.trim line in
        if not in_fence then
          if trimmed = "```bash" || trimmed = "```sh" then scan true [] found rest
          else scan false [] found rest
        else if trimmed = "```" then
          let block = String.concat "\n" (List.rev acc) in
          (match validate_block block with
           | Error _ as e -> e
           | Ok counted -> scan false [] (if counted then found + 1 else found) rest)
        else scan true (line :: acc) found rest in
  scan false [] 0 (lines_of text)

let gate_grep_lines text =
  let plain_check_re = Str.regexp "make check\\([^-]\\|$\\)" in
  let gate_word_re = Str.regexp_case_fold "grade\\|land\\|handoff\\|gate" in
  let two_tier_re = Str.regexp_case_fold "fast_gate\\|intermediate" in
  List.filter (fun line ->
      let has_plain =
        try ignore (Str.search_forward plain_check_re line 0); true
        with Not_found -> false in
      let has_gate =
        try ignore (Str.search_forward gate_word_re line 0); true
        with Not_found -> false in
      let has_two_tier =
        try ignore (Str.search_forward two_tier_re line 0); true
        with Not_found -> false in
      has_plain && has_gate && not has_two_tier) (lines_of text)

(* ---------- Migrated test/skills.sh suites (0 forks) ---------- *)

let case_fresh_checkout_and_doc_contracts _ =
  let repo = "../.." in
  let rpath rel = Filename.concat repo rel in
  assert_bool "backpack.json exists" (Sys.file_exists (rpath "backpack.json"));
  let pi_settings = Yojson.Safe.from_string (read_file (rpath ".pi/settings.json")) in
  let pi_skills = Yojson.Safe.Util.(pi_settings |> member "skills" |> to_list |> List.map to_string) in
  List.iter (fun id ->
      let pat = Printf.sprintf "!**/.agents/skills/%s/SKILL.md" id in
      assert_bool ("pi settings excludes " ^ pat) (List.mem pat pi_skills);
      List.iter (fun d ->
          assert_bool (d ^ "/" ^ id ^ " exists")
            (Sys.file_exists (rpath (Printf.sprintf "%s/%s/SKILL.md" d id))))
        [ ".agents/skills"; ".claude/skills"; ".pi/skills" ])
    [ "add-bp3-skill"; "add-yap-skill"; "using-bp3" ];
  List.iter (fun core ->
      let src = read_file (rpath (Printf.sprintf "skills/%s/SKILL.md" core)) in
      assert_has ~label:core src "backpack.json";
      List.iter (fun d ->
          assert_bool (d ^ "/" ^ core ^ " absent locally")
            (not (Sys.file_exists (rpath (Printf.sprintf "%s/%s" d core)))))
        [ ".agents/skills"; ".claude/skills"; ".pi/skills" ])
    [ "induct"; "induct-quest"; "induct-map"; "induct-human-in-loop"; "pitch"; "quest"; "map"; "icebox"; "naming"; "red-ink"; "warden" ];
  List.iter (fun p ->
      assert_bool (p ^ " absent locally") (not (Sys.file_exists (rpath p))))
    [ ".agents/hooks.json"; ".claude/hooks.json"; ".muse/hooks.json"; ".claude/settings.json" ];
  (* AGENTS.md == CLAUDE.md and required doc contracts *)
  let agents = read_file (rpath "AGENTS.md") in
  let claude = read_file (rpath "CLAUDE.md") in
  assert_equal ~printer:(fun _ -> "AGENTS.md <> CLAUDE.md") agents claude;
  List.iter (assert_has ~label:"AGENTS.md" agents) [
    "[context.json](context.json)";
    "bp3.sqlite";
    "Never parse or edit `bp3.sqlite` by hand";
    "./bin/bp3 q <quest> metrics scrape|r";
    "prepare|land|release --draft";
    "prepare --draft";
    "E_MISSING_ANCESTOR";
    "land: auto";
    "E_PROTECTED_FILE";
    "E_EXPLORE_BOUND";
    "e iterate --note";
    "e approve --reason";
    "--file docs/quests/<quest>/quest.json";
    "E_INVALID_SPEC";
    "bp3 q <quest> scratchpad add|resolve|read";
    "backpack.json";
    "init-repo --lifecycle alpha|beta|prod";
    "E_LIFECYCLE_MISSING";
    "bp3 q check <quest>";
    "--rule-ids";
    "feedback.json";
    "bp3 map start|unlock|merged|wave-pass|cancel";
    "desk list [--quest <q>] [--all]";
    "chapters: { terms, rules, grading, craft, claims }";
    "execution.graders";
    "brief [--role correctness|craft|red-chair]";
    "chapters: { nodes, shape, scope, contract, design, decisions, red_chair }";
    "revisions[]";
    "grades[]";
    "--prepare-desk";
    "--prepare-grades";
    "--release-desk";
    "prompt_stub";
    "bp3 db backup";
    "planning.passes";
    "bp3 pass list|render";
    "bp3 q <quest> approve <node> --reason";
    "--domain llm-tool";
    "bp3 tool list|teach|install|check";
    "--domain web-automation";
    "bp3 registry list|find|status|up|rollback|history";
    "--no-deploy";
    "--domain rich-web-ui";
    "./bin/bp3 log";
    "src/log/";
    "release_acks";
    "schema v7";
    "--dry-run | --auto";
    "--ticket <id>";
    "policy:auto_land";
    "auto-land";
    "./bin/bp3 q approve [<quest> [<node>]]";
    "--ack-session <id> --ack-step <n> --preview-digest <hex>";
    "Standardized CLI output (#123)";
    "Three-point release-version provenance (#129)";
    "bp3-yap-skills/skills/expert-cli/SKILL.md";
    "./bin/bp3 harness desk list [--quest <q>] [--all] [--format json|table|list]";
    "human-lgtm-from-llm-session";
  ];
  List.iter (assert_lacks ~label:"AGENTS.md" agents) [
    "backpack.toml"; "log.json"; "--partial"; "state.yaml"; "grade.roles"; "grade.gate";
  ];
  let releasing = read_file (rpath "RELEASING.md") in
  List.iter (assert_has ~label:"RELEASING.md" releasing) [
    "merge-tree"; "--ff-only"; "W_PRE_PROD_MAJOR_CLAMPED"; "backpack.json";
    "--auto"; "--ticket <id>"; "policy:auto_land";
  ];
  assert_lacks ~label:"RELEASING.md" releasing "backpack.toml";
  let map_doc = read_file (rpath "docs/designs/map-spec-v1.md") in
  List.iter (assert_has ~label:"map-spec-v1.md" map_doc) [
    "W_PRE_PROD_MAJOR_CLAMPED"; "blast_radius"; "docs/concepts.json";
  ];
  let icebox_readme = read_file (rpath "docs/icebox/README.md") in
  assert_has ~label:"icebox/README.md" icebox_readme "docs/icebox/YYYY-MM-DD-<slug>.json";
  let par_ice = Yojson.Safe.from_string (read_file (rpath "docs/icebox/2026-12-04-parallel-coder-subworkers.json")) in
  assert_equal 1 Yojson.Safe.Util.(par_ice |> member "version" |> to_int);
  assert_equal "frozen" Yojson.Safe.Util.(par_ice |> member "status" |> to_string);
  assert_equal `Null Yojson.Safe.Util.(par_ice |> member "promoted");
  assert_has ~label:"completions/_bp3" (read_file (rpath "completions/_bp3")) "bp3 db backup";
  assert_has ~label:"context.json" (read_file (rpath "context.json")) "bp3.sqlite"

let case_skill_source_invariants_and_paste_safe_lint _ =
  let repo = "../.." in
  let skill_text id = read_file (Filename.concat repo (Printf.sprintf "skills/%s/SKILL.md" id)) in
  let all_ids =
    Sys.readdir (Filename.concat repo "skills")
    |> Array.to_list
    |> List.filter (fun name ->
        Sys.file_exists (Filename.concat repo (Printf.sprintf "skills/%s/SKILL.md" name)))
    |> List.sort String.compare in
  let legacy_re =
    "QUEST\\.md\\|NODE\\.md\\|LOG\\.md\\|FEEDBACK\\.md\\|ICEBOX\\.md\\|GRADING\\.md\\|CONSTRAINTS\\.md\\|CONTEXT\\.md\\|docs/concepts\\.json\\|--scaffold\\|red-ink\\.md" in
  let pitch_ok_re =
    Str.regexp "\\.bp3/pitches/<id>/LOG\\.md\\|quest\\.md,LOG\\.md,\\.publish\\|note=\\$dir/LOG\\.md" in
  (* Global checks across every source skill *)
  List.iter (fun id ->
      let txt = skill_text id in
      assert_equal ~printer:(String.concat "\n") [] (gate_grep_lines txt);
      assert_lacks ~label:id txt "`cancel`";
      assert_lacks ~label:id txt "backpack.toml";
      assert_lacks ~label:id txt "state.yaml";
      assert_lacks_re ~label:id txt "induct-grade\\|node-loop\\|induct-node\\|induct-land\\|induct-inline";
      assert_lacks_re ~label:id txt "grade\\.roles\\|grade\\.gate";
      let cleaned = if id = "pitch" then Str.global_replace pitch_ok_re "" txt else txt in
      assert_lacks_re ~label:id cleaned legacy_re;
      let min_blocks = if List.mem id [ "induct-quest"; "induct-map"; "induct-human-in-loop"; "warden"; "using-bp3" ] then 1 else 0 in
      (match check_paste_safe_blocks ~label:id ~min_blocks txt with
       | Ok _ -> ()
       | Error e -> assert_failure e))
    all_ids;
  (* Positive + negative checks for gate_grep and paste-safe lint *)
  assert_equal [] (gate_grep_lines "// author cycles run make check\n");
  assert_equal [] (gate_grep_lines "// intermediate code nodes use fast_gate (make check) before tail make check-full\n");
  assert_bool "gate_grep catches grade make check" (gate_grep_lines "// grade with make check\n" <> []);
  assert_bool "bad trailing space rejected"
    (Result.is_error (check_paste_safe_blocks ~label:"bad-trail" ~min_blocks:1
        "```bash\n! BP3_DECIDER=human bp3 q approve \\ \n  --reason \"bad\"\n```\n"));
  assert_bool "bad line-2 bang rejected"
    (Result.is_error (check_paste_safe_blocks ~label:"bad-bang" ~min_blocks:1
        "```bash\n! BP3_DECIDER=human bp3 q approve \\\n! --reason \"bad\"\n```\n"));
  assert_bool "bad split line rejected"
    (Result.is_error (check_paste_safe_blocks ~label:"bad-split" ~min_blocks:1
        "```bash\n! BP3_DECIDER=human bp3 q approve\n  --reason \"split\"\n```\n"));
  (* Line budgets *)
  assert_bool "induct <= 40L" (count_lines (skill_text "induct") <= 40);
  assert_bool "quest <= 180L" (count_lines (skill_text "quest") <= 180);
  assert_bool "red-ink <= 200L" (count_lines (skill_text "red-ink") <= 200);
  (* Per-skill semantic invariants *)
  let q = skill_text "quest" in
  List.iter (assert_has ~label:"quest" q) [
    "Red-chair the source itself"; "appended as a **follow-up node**";
    "Human touchpoints are irreducible"; "one command the human starts";
    "delete the original entry from `docs/icebox/` right away";
    "scratchpad_entries"; "Risks is not a parking lot"; "`warden`";
    "bump: major | minor | patch | none"; "RELEASING.md";
    "bp3 harness desk prepare --draft"; "bp3 harness desk land --draft";
    "`human-gate`"; "place a `human-gate` after `research` or `explore`";
    "E_PROTECTED_FILE"; "E_EXPLORE_BOUND"; "quest.json"; "Default for new quests:";
    "--file docs/quests/<quest>/quest.json"; "E_INVALID_SPEC";
    "`human-actor`"; "E_HUMAN_REQUIRED"; "bp3 map r"; "bp3 config";
    "context.json#chapters.terms"; "blast_radius"; "quest > map > repo";
    "E_LIFECYCLE_MISSING"; "W_PRE_PROD_MAJOR_CLAMPED"; "\"prerequisites\":"; "\"remediation\":";
    "[\"bp3\",\"tool\",\"list\",\"--format\",\"json\"]"; "[\"margin\",\"health\"]";
    "bp3 q check <quest>"; "feedback.json"; "docs/icebox/<date>-<slug>.json";
    "context.json#chapters.craft"; "repo_config.execution.graders";
    "chapters.nodes[]"; "node.chapters"; "nested `node.chapters.nodes` is forbidden";
    "\"data_models\""; "\"failure_modes\""; "revisions[]"; "2–4 node wide DAGs";
    "bp3.sqlite"; "status-immutable"; "bp3 pass render quest --stage entry";
    "bp3 pass render quest --stage exit"; "planning.passes"; "architectural mental models";
    "domain=\"llm-tool\""; "bp3 tool teach"; "web-automation";
    "require a trailing `human-actor` node"; "host-side config keys";
    "closes_tickets"; "rich-web-ui"; "ASCII UI wireframe"; "mockup.html";
    "mobile-first"; "expert-ui"; "craft.explicit-over-implicit";
    "MOVE FAST"; "simplest breaking change"; "## Breaking changes";
    "destructive data/config"; "human-lgtm-from-llm-session";
    "execution.fast_gate"; "chapter.intermediate_pins_full_gate";
  ];
  assert_lacks ~label:"quest" q "log.json";
  let ri = skill_text "red-ink" in
  List.iter (assert_has ~label:"red-ink" ri) [
    "The 10k-ft TL;DR"; "numbered ASCII end-to-end flow diagram";
    "Why it is built this way"; "PRFAQ-style Demo"; "Shape (10k-ft)";
    "Plan (nodes)"; "100% confidence gate (per slice)"; "Zero questions is valid";
    "Slice-settled TL;DR (`before -> after`)"; "AskUserQuestion";
    "Explicit owner LGTM before advancing"; "explicit owner confirmation";
    "| Internals: layout |"; "[wait: owner LGTM]"; "| Acceptance gates |";
    "quest.red-ink.json"; "NEVER skip a chapter";
    "sanity-check and red-chair EVERY chapter no matter what";
    "context.json#chapters.rules"; "Design-first craft gate";
    "bp3 pass render red-ink --stage entry"; "bp3 pass render red-ink --stage exit";
    "downstream_dependents"; "existing_overlap"; "1-line Reality Check";
    "bp3 q check <quest> [--file <path>]"; "chapter.embedded_owner_signoff";
    "MOVE FAST"; "installed command";
  ];
  assert_lacks ~label:"red-ink" ri "| Acceptance test |";
  assert_lacks ~label:"red-ink" ri "parallel waves";
  (match line_index_matching (fun l -> Util.contains_sub l "| Internals: layout |") ri,
         line_index_matching (fun l -> Util.contains_sub l "| Internals: names |") ri with
   | Some l_ln, Some n_ln -> assert_bool "layout before names" (l_ln < n_ln)
   | _ -> assert_failure "missing layout/names rows in red-ink");
  let iq = skill_text "induct-quest" in
  List.iter (assert_has ~label:"induct-quest" iq) [
    "cycle cap"; "scope change autonomously"; "human attestation comes only from actual human words";
    "induct-human-in-loop"; "make check-full"; "evidence, never a gate: a `mismatched` grade";
    "additive or"; "preserve both intents"; "--skip-verify-map";
    "moves no edge;"; "fresh grader in the background"; "Prepare the quest desk";
    "`bp3 harness desk prepare --quest <quest>`"; "**Never attest as human**: `BP3_DECIDER=human` is never set";
    "**Park, never page**"; "## Check-in report"; "./scripts/receipt"; "Severity gate";
    "invoke_subagent"; "\"flash\""; "\"pro\""; "Model: \"flash\"";
    "pi -p --tools read,bash --session-id <fresh id> \"<cold brief>\"";
    "session per grade: a fresh `--session-id` each time, never";
    "whose first line names the node id";
    "returns its verdict as data, and makes no";
    "mechanical delta re-grades"; "auto-lands directly"; "E_MISSING_ANCESTOR";
    "E_PROTECTED_FILE"; "E_DOC_ONLY_NODE"; "E_EXPLORE_BOUND"; "BP3_DECIDER=human-approved-llm-yolo";
    "planned_gates"; "`human-actor`"; "ALWAYS park in `todo`"; "E_HUMAN_REQUIRED";
    "bp3 q <quest> scratchpad add"; "cold-grader briefs"; "never committed";
    "initialization or recovery"; "Parallel specialist fan-out"; "Single aggregated cast";
    "/tmp/bp3-desks/"; "--prepare-desk"; "--prepare-grades"; "--release-desk"; "prompt_stub";
    "Measure once at quest end."; "bp3 q <quest> approve <node> --reason";
    "Pre-flight & boundary compaction (Tickets #39, #60, #73)"; "Ticket #63";
    "e resume --commit <sha>"; "Signed scope delta"; "missing_verdict: true"; "partial_grades";
    "PI_SESSION_ID"; "bp3 q approve --show"; "--expect-seq"; "preview_digest";
    "worktree_blockers[]"; "--ack-session"; "temp-desk owner smoke tests";
    "human-lgtm-from-llm-session";
    "backpack.json#execution.fast_gate"; "serialize concurrent full-suite `correctness` gate runs";
  ];
  assert_lacks ~label:"induct-quest" iq "/swarm";
  assert_lacks ~label:"induct-quest" iq "flash_lite";
  assert_lacks ~label:"induct-quest" iq "log.json";
  assert_lacks ~label:"induct-quest" iq "one node in flight";
  assert_lacks ~label:"induct-quest" iq "host mode works in the repo";
  assert_lacks ~label:"induct-quest" iq "In self mode,";
  assert_lacks_re ~label:"induct-quest" iq "q \\(show\\|list\\)\\|q create \\|--engine\\|bp3-writer";
  assert_lacks_re ~label:"induct-quest" iq "ledger\\.jsonl\\|metrics\\.jsonl";
  let im = skill_text "induct-map" in
  List.iter (assert_has ~label:"induct-map" im) [
    "make check-full"; "all remaining waves"; "--one-wave"; "after every pass";
    "even if it has independent work"; "bp3 release --map <slug> --dry-run";
    "never merge twice"; "bp3 harness desk prepare --map <slug>";
    "bp3 map wave <slug>"; "Stage A per-quest `/warden <q>`";
    "Stage B — ONE unified E2E Wave Warden"; "BP3_DECIDER=human bp3 release --map <slug>";
    "bp3 map merged <slug>"; "bp3 map wave-pass <slug>"; "bp3 map unlock <slug>";
    "whole wave"; "map.shared_context"; "repo_config.execution.gate";
    "--prepare-desk --base map/<slug>"; "bp3 q approve --show"; "preview_digest";
    "human-lgtm-from-llm-session";
    "Unattended conflict resolution"; "merge_in_progress"; "git merge --abort";
    "not limited to line unions"; "Escalate instead of resolving";
    "Interrupted merge recovery";
    "--skip-verify --reason"; "never inherited on restart"; "full_suite_verify: skipped";
  ];
  assert_lacks ~label:"induct-map" im "--partial";
  assert_lacks_re ~label:"induct-map" im "never loop\\|--all-waves\\|one unattended wave\\|Re-invoke";
  (match line_index_matching (fun l -> Util.contains_sub l "Stage B — ONE") im,
         line_index_matching (fun l -> Util.contains_sub l "bp3 map wave-pass") im with
   | Some a_ln, Some p_ln -> assert_bool "Stage B before wave-pass" (p_ln > a_ln)
   | _ -> assert_failure "missing Stage B / wave-pass in induct-map");
  List.iter (fun id ->
      let t = skill_text id in
      match line_index_matching (fun l -> Util.contains_sub l "--probe --format json") t,
            line_index_matching (fun l -> Util.contains_sub l "bp3 q c " || Util.contains_sub l "bp3 harness desk prepare --quest") t with
      | Some c_ln, Some p_ln -> assert_bool (id ^ ": probe before init/desk") (c_ln < p_ln)
      | _ -> assert_failure (id ^ ": missing probe/init order"))
    [ "induct-quest"; "induct-map" ];
  let ir = skill_text "induct" in
  assert_has ~label:"induct" ir "unattended no-human rails are the default";
  assert_has ~label:"induct" ir "induct-map";
  assert_has ~label:"induct" ir "induct-quest";
  assert_has ~label:"induct" ir "induct-human-in-loop";
  assert_has ~label:"induct" ir "--skip-verify --reason";
  assert_lacks_re ~label:"induct" ir "^[0-9]+\\. ";
  let ih = skill_text "induct-human-in-loop" in
  assert_lacks_re ~label:"induct-human-in-loop" ih "^[0-9]+\\. ";
  assert_has ~label:"induct-human-in-loop" ih "planned_gates";
  assert_has ~label:"induct-human-in-loop" ih "`human-actor`";
  assert_has ~label:"induct-human-in-loop" ih "bp3 q approve --show";
  assert_has ~label:"induct-human-in-loop" ih "Integration merge conflicts";
  let wd = skill_text "warden" in
  List.iter (assert_has ~label:"warden" wd) [
    "feedback.json"; "<= 3"; "Deterministic first"; "Pruning check"; "docs/icebox/";
    "bp3 release <quest> --dry-run"; "BP3_DECIDER=human bp3 release <quest>";
    "bp3 ticket add --to bp3"; "auto-release clean quest"; "planned_gates";
    "bp3 warden human-log"; "bp3 warden query"; "scratchpad_gotchas";
    "quest.red-ink.json"; "bp3 db backup"; "[simplification-cut]"; "/auto-red-ink";
    "Eagerly apply concrete follow-ups"; "Ticket #63"; "release_acks";
    "Three-point release-version provenance check (#129)"; "Alpha MOVE FAST";
  ];
  assert_lacks ~label:"warden" wd "log.json";
  let ub = skill_text "using-bp3" in
  List.iter (assert_has ~label:"using-bp3" ub) [
    "make check-full"; "Measure with `./bin/bp3 q <quest> metrics r`";
    "backpack.json#execution.fast_gate"; "chapter.intermediate_pins_full_gate";
    "`block` from any of the three"; "bp3 release"; "W_LOCAL_SKILLS_LEGACY";
    "bp3 ticket"; "bp3 repo"; "bp3 db info"; "desk prune [--dry-run]";
    "E_MISSING_ANCESTOR"; "land: auto"; "E_PROTECTED_FILE"; "planned_gates";
    "bp3 map list|ls"; "bp3 q <quest> scratchpad add|resolve|read"; "backpack.json";
    "context.json#chapters.craft"; "chapters.nodes[]"; "prompt_stub";
    "bp3 pass render"; "bp3 tool list"; "bp3 registry list"; "bp3 log";
    "bp3 q approve --show"; "Standardized CLI output convention & script migration (#123)";
    "human-lgtm-from-llm-session";
  ];
  assert_lacks ~label:"using-bp3" ub "--verify-verdict";
  assert_lacks ~label:"using-bp3" ub "--partial";
  assert_lacks ~label:"using-bp3" ub "log.json";
  let nm = skill_text "naming" in
  List.iter (assert_has ~label:"naming" nm) [
    "## Architectural mental models"; "looper"; "tick()"; "controller";
    "control plane"; "Pending -> Firing -> Resolved"; "bp3 pass";
  ];
  assert_lacks ~label:"naming" nm "ordinary code identifiers with no bp3 meaning";
  let pitch = skill_text "pitch" in
  assert_has ~label:"pitch" pitch "Use /pitch";
  assert_has ~label:"pitch" pitch "By default run `margin canvas";
  assert_has ~label:"pitch" pitch "Store.lookup_receipt";
  let ib = skill_text "icebox" in
  List.iter (assert_has ~label:"icebox" ib) [
    "target_dirty"; "bp3 harness desk prepare --draft"; "bp3 harness desk land --draft";
    "docs/icebox/YYYY-MM-DD-<slug>.json"; "icebox.json"; "bp3 harness desk list --format json";
  ];
  assert_lacks ~label:"icebox" ib "branches, ledger lines";
  let mp = skill_text "map" in
  List.iter (assert_has ~label:"map" mp) [
    "overlap_files"; "proposed \\| active \\| landed \\| canceled"; "ROADMAP.md";
    "bp3 map check"; "bp3 map diagram"; "bp3 harness desk prepare --draft map-<slug>";
    "\"lifecycle\": \"alpha\""; "context.json"; "blast_radius"; "W_PRE_PROD_MAJOR_CLAMPED";
    "shared_context"; "diagrams[].lines"; "metadata"; "E_INVALID_SPEC";
    "docs/icebox/*.json"; "bp3 pass render map --stage entry";
    "bp3 pass render map --stage exit"; "planning.passes";
  ];
  assert_lacks ~label:"map" mp "--partial"

let case_bp3_cli_skills_lifecycle_in_process _ =
  with_temp_dir "bp3-skills-unit" (fun work ->
      let repo = Unix.realpath "../.." in
      let db = Filename.concat work "bp3.sqlite" in
      let home = Filename.concat work "home" in
      let comp = Filename.concat work "completions" in
      let root = Filename.concat work "project with spaces" in
      mk_stub_repo ~self:true root;
      copy_tree (Filename.concat repo "skills") (Filename.concat root "skills");
      let base_env ?(extra = []) () =
        extra @
        [ ("BP3_DB", db); ("BP3_GLOBAL_HOME", home); ("BP3_COMPLETIONS_DIR", comp);
          ("BP3_TARGET", root); ("BP3_SELF_ROOT", root); ("BP3_ROOT", root) ] in
      let run ?(extra = []) argv =
        Bp3_cli.run_captured ~cwd:root ~env:(base_env ~extra ()) argv in
      (* Bad frontmatter rejects install BEFORE creating .pi/.agents/.claude *)
      let src_skill = Filename.concat root "skills/add-yap-skill/SKILL.md" in
      let good_md = read_file src_skill in
      write_file src_skill "---\nname: add-yap-skill\ndescription: broken: unquoted colon\n---\nbody\n";
      let r_bad_fm = run [ "skills"; "install"; "--harness=all" ] in
      assert_bool "bad frontmatter fails install" (r_bad_fm.exit_code <> 0);
      assert_bool "no .pi created on bad frontmatter" (not (Sys.file_exists (Filename.concat root ".pi")));
      assert_bool "error mentions YAML/mapping"
        (Util.contains_sub r_bad_fm.stderr "mapping" || Util.contains_sub r_bad_fm.stderr "YAML"
         || Util.contains_sub r_bad_fm.stderr "colon");
      write_file src_skill good_md;
      (* Bad --harness flags rejected *)
      assert_bool "unknown harness rejected" ((run [ "skills"; "install"; "--harness=unknown" ]).exit_code <> 0);
      assert_bool "bare --harness rejected" ((run [ "skills"; "install"; "--harness" ]).exit_code <> 0);
      (* Plant custom yap skill + custom user hooks + custom .pi/settings.json *)
      write_file (Filename.concat root ".pi/settings.json")
        {|{"defaultModel":"keep","skills":["/extra","!**/ignored/**","!**/.agents/skills/induct-inline/SKILL.md","!**/.agents/skills/quest/SKILL.md"]}|};
      write_file (Filename.concat home ".gemini/config/skills/yap-commit/SKILL.md")
        "---\nname: yap-commit\ndescription: yap user skill\n---\nyap body\n";
      write_file (Filename.concat home ".gemini/config/skills/yap-skills.lock.json") "{\"version\":\"0.1.0\"}\n";
      write_file (Filename.concat home ".claude/settings.json")
        {|{"keepMe":true,"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"echo custom-claude-hook"}]}],"PreToolUse":[{"matcher":"Edit","hooks":[{"type":"command","command":"echo custom-edit"}]}]}}|} ;
      write_file (Filename.concat home ".gemini/config/hooks.json")
        {|{"my-custom-hook":{"Stop":[{"type":"command","command":"echo custom-agy-stop"}]}}|};
      (* Plant stale retired global skill + hand-made global skill + legacy Muse workflows *)
      write_file (Filename.concat home ".claude/skills/retired-skill/SKILL.md")
        "---\nname: retired-skill\n---\n<!-- GENERATED from skills/retired-skill/SKILL.md by: bp3 skills install --harness=claude. Edit the source, then re-run. -->\nold\n";
      write_file (Filename.concat home ".claude/skills/hand-made/SKILL.md")
        "---\nname: hand-made\n---\nmine\n";
      List.iter (fun wf ->
          write_file (Filename.concat root (Printf.sprintf ".agents/workflows/%s.js" wf)) "// legacy\n")
        [ "node-loop"; "induct-grade"; "induct-land"; "induct-node"; "bp3g-node" ];
      (* Install --harness=all *)
      let r_inst = run [ "skills"; "install"; "--harness=all" ] in
      assert_equal ~printer:string_of_int 0 r_inst.exit_code;
      assert_has ~label:"prune retired" r_inst.stdout "pruned retired-skill";
      assert_bool "retired skill pruned" (not (Sys.file_exists (Filename.concat home ".claude/skills/retired-skill")));
      assert_bool "hand-made skill kept" (Sys.file_exists (Filename.concat home ".claude/skills/hand-made/SKILL.md"));
      rm_rf (Filename.concat home ".claude/skills/hand-made");
      assert_bool "yap skill kept" (Sys.file_exists (Filename.concat home ".gemini/config/skills/yap-commit/SKILL.md"));
      assert_bool "yap lockfile kept" (Sys.file_exists (Filename.concat home ".gemini/config/skills/yap-skills.lock.json"));
      assert_bool "legacy workflows dir pruned" (not (Sys.file_exists (Filename.concat root ".agents/workflows")));
      (* Assert on planted .pi/settings.json, .claude/settings.json, .gemini/config/hooks.json, .muse/hooks.json *)
      let pi_set = Yojson.Safe.from_string (read_file (Filename.concat root ".pi/settings.json")) in
      assert_equal "keep" Yojson.Safe.Util.(pi_set |> member "defaultModel" |> to_string);
      assert_equal
        [ "/extra"; "!**/ignored/**";
          "!**/.agents/skills/add-bp3-skill/SKILL.md";
          "!**/.agents/skills/add-yap-skill/SKILL.md";
          "!**/.agents/skills/using-bp3/SKILL.md" ]
        Yojson.Safe.Util.(pi_set |> member "skills" |> to_list |> List.map to_string);
      let cl_set = Yojson.Safe.from_string (read_file (Filename.concat home ".claude/settings.json")) in
      assert_equal true Yojson.Safe.Util.(cl_set |> member "keepMe" |> to_bool);
      assert_equal 2 Yojson.Safe.Util.(cl_set |> member "hooks" |> member "SessionStart" |> to_list |> List.length);
      assert_equal 2 Yojson.Safe.Util.(cl_set |> member "hooks" |> member "PreToolUse" |> to_list |> List.length);
      assert_equal `Null Yojson.Safe.Util.(cl_set |> member "hooks" |> member "PostLLMCall");
      (* Idempotent re-install does not duplicate Claude hooks *)
      assert_equal ~printer:string_of_int 0 (run [ "skills"; "install"; "--harness=claude" ]).exit_code;
      let cl_set2 = Yojson.Safe.from_string (read_file (Filename.concat home ".claude/settings.json")) in
      assert_equal 2 Yojson.Safe.Util.(cl_set2 |> member "hooks" |> member "SessionStart" |> to_list |> List.length);
      let agy_hk = Yojson.Safe.from_string (read_file (Filename.concat home ".gemini/config/hooks.json")) in
      assert_bool "custom agy hook kept" (Yojson.Safe.Util.member "my-custom-hook" agy_hk <> `Null);
      assert_bool "bp3 agy hook written" (Yojson.Safe.Util.member "bp3" agy_hk <> `Null);
      let muse_hk = Yojson.Safe.from_string (read_file (Filename.concat home ".muse/hooks.json")) in
      assert_bool "muse has PostLLMCall" (Yojson.Safe.Util.(muse_hk |> member "hooks" |> member "PostLLMCall") <> `Null);
      (* Retired induct-inline* & induct*-yolo global renders pruned automatically *)
      List.iter (fun s ->
          write_file (Filename.concat home (Printf.sprintf ".claude/skills/%s/SKILL.md" s))
            (Printf.sprintf "---\nname: %s\n---\n<!-- GENERATED from skills/%s/SKILL.md by: bp3 skills install --harness=claude. Edit the source, then re-run. -->\nold\n" s s))
        [ "induct-inline"; "induct-inline-yolo"; "induct-yolo"; "induct-quest-yolo"; "induct-map-yolo" ];
      let r_pr_ret = run [ "skills"; "install"; "--harness=claude" ] in
      assert_equal ~printer:string_of_int 0 r_pr_ret.exit_code;
      List.iter (fun s ->
          assert_bool (s ^ " pruned") (not (Sys.file_exists (Filename.concat home (".claude/skills/" ^ s))));
          assert_has ~label:("pruned " ^ s) r_pr_ret.stdout ("pruned " ^ s))
        [ "induct-inline"; "induct-inline-yolo"; "induct-yolo"; "induct-quest-yolo"; "induct-map-yolo" ];
      (* Auto-registered "project with spaces" -> "project-with-spaces" *)
      let r_repos = run [ "repo"; "list"; "--format"; "json" ] in
      assert_equal ~printer:string_of_int 0 r_repos.exit_code;
      assert_has ~label:"repo list" r_repos.stdout "project-with-spaces";
      (* Frontmatter check across all rendered trees (0 forks!) *)
      let r_fm = run [ "skills"; "check"; "--frontmatter";
                       Filename.concat root "skills";
                       Filename.concat root ".pi/skills";
                       Filename.concat root ".agents/skills";
                       Filename.concat root ".claude/skills";
                       Filename.concat home ".gemini/config/skills";
                       Filename.concat home ".claude/skills";
                       Filename.concat home ".pi/agent/skills";
                       Filename.concat home ".codex/skills";
                       Filename.concat home ".muse/skills" ] in
      assert_equal ~printer:string_of_int 0 r_fm.exit_code;
      assert_has ~label:"frontmatter ok" r_fm.stdout "skills check: ok";
      (* Freshness check + drift detection + tagged BP3_SHARE_DIR upgrade *)
      let r_chk = run [ "skills"; "check" ] in
      assert_equal ~printer:string_of_int 0 r_chk.exit_code;
      let chk_j = Yojson.Safe.from_string r_chk.stdout in
      assert_equal true Yojson.Safe.Util.(chk_j |> member "ok" |> to_bool);
      let checked_n = Yojson.Safe.Util.(chk_j |> member "skills_checked" |> to_int) in
      assert_bool "skills_checked > 0" (checked_n > 0);
      let pitch_p = Filename.concat home ".pi/agent/skills/pitch/SKILL.md" in
      write_file pitch_p (read_file pitch_p ^ "\ndrift\n");
      let r_stale = run [ "skills"; "check" ] in
      assert_bool "drifted pitch fails check" (r_stale.exit_code <> 0);
      assert_has ~label:"stale pitch" r_stale.stdout "E_RENDER_STALE";
      assert_has ~label:"stale pitch path" r_stale.stdout "pitch/SKILL.md";
      assert_equal ~printer:string_of_int 0 (run [ "skills"; "install"; "--harness=all" ]).exit_code;
      (* Deleting a global CORE_SKILL fails E_RENDER_STALE *)
      rm_rf (Filename.concat home ".claude/skills/warden");
      let r_del_stale = run [ "skills"; "check" ] in
      assert_bool "deleted global warden fails check" (r_del_stale.exit_code <> 0);
      assert_has ~label:"deleted warden stale" r_del_stale.stdout "E_RENDER_STALE";
      assert_has ~label:"deleted warden path" r_del_stale.stdout "warden/SKILL.md";
      assert_equal ~printer:string_of_int 0 (run [ "skills"; "install"; "--harness=all" ]).exit_code;
      (* Tagged BP3_SHARE_DIR/RELEASE global upgrade accepts untagged local DEV_SKILLS,
         and detects drifted local DEV_SKILLS *)
      let share_rel = Filename.concat work "share-rel" in
      write_file (Filename.concat share_rel "RELEASE") "{\"tag\":\"v0.3.1\",\"version\":\"0.3.1\"}\n";
      let r_rel_stale = run ~extra:[ ("BP3_SHARE_DIR", share_rel) ] [ "skills"; "check" ] in
      assert_bool "untagged global fails under RELEASE" (r_rel_stale.exit_code <> 0);
      assert_equal ~printer:string_of_int 0
        (run ~extra:[ ("BP3_SHARE_DIR", share_rel) ] [ "skills"; "install"; "--global"; "--harness=all" ]).exit_code;
      let r_rel_ok = run ~extra:[ ("BP3_SHARE_DIR", share_rel) ] [ "skills"; "check" ] in
      assert_equal ~printer:string_of_int 0 r_rel_ok.exit_code;
      assert_equal checked_n Yojson.Safe.Util.(Yojson.Safe.from_string r_rel_ok.stdout |> member "skills_checked" |> to_int);
      let dev_ub = Filename.concat root ".pi/skills/using-bp3/SKILL.md" in
      write_file dev_ub (read_file dev_ub ^ "\nchanged body\n");
      let r_dev_stale = run ~extra:[ ("BP3_SHARE_DIR", share_rel) ] [ "skills"; "check" ] in
      assert_bool "drifted local DEV_SKILL fails check" (r_dev_stale.exit_code <> 0);
      assert_has ~label:"dev stale code" r_dev_stale.stdout "E_RENDER_STALE";
      assert_has ~label:"dev stale path" r_dev_stale.stdout ".pi/skills/using-bp3/SKILL.md";
      assert_equal ~printer:string_of_int 0 (run [ "skills"; "install"; "--harness=all" ]).exit_code;
      (* Corrupt .pi/settings.json fails fast before touching installed files; codex ignores it *)
      let dev_skill = Filename.concat root ".pi/skills/using-bp3/SKILL.md" in
      write_file dev_skill "sentinel\n";
      List.iter (fun bad ->
          write_file (Filename.concat root ".pi/settings.json") bad;
          assert_bool ("corrupt pi settings rejected: " ^ bad)
            ((run [ "skills"; "install"; "--harness=all" ]).exit_code <> 0);
          assert_equal ~printer:Fun.id "sentinel\n" (read_file dev_skill))
        [ "{broken"; {|{"skills":null}|}; {|{"skills":[1]}|} ];
      write_file (Filename.concat root ".pi/settings.json") "{broken";
      assert_equal ~printer:string_of_int 0 (run [ "skills"; "install"; "--harness=codex" ]).exit_code;
      assert_equal ~printer:Fun.id "{broken" (read_file (Filename.concat root ".pi/settings.json"));
      (* Host mode: zero local files, prune-local cleans generated copies & preserves custom *)
      let host = Filename.concat work "legacy-host" in
      mk_stub_repo ~self:false host;
      write_file (Filename.concat host ".agents/skills/quest/SKILL.md")
        "---\nname: quest\ndescription: old\n---\n<!-- GENERATED from skills/quest/SKILL.md by: bp3 skills install --harness=agy. Edit the source, then re-run. -->\nold\n";
      write_file (Filename.concat host ".agents/skills/new-strategy/SKILL.md")
        "---\nname: new-strategy\ndescription: repo owned\n---\nkeep me\n";
      write_file (Filename.concat host ".claude/skills/warden/SKILL.md")
        "---\nname: warden\ndescription: old\n---\n<!-- GENERATED from skills/warden/SKILL.md by: bp3 skills install --harness=claude. Edit the source, then re-run. -->\nold\n";
      write_file (Filename.concat host ".claude/hooks.json")
        {|{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"bp3 q hooks || true"}]}]}}|} ;
      write_file (Filename.concat host ".claude/settings.json")
        {|{"keep":1,"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"echo keep-me"}]},{"hooks":[{"type":"command","command":"bp3 q hooks || true"}]}]}}|} ;
      write_file (Filename.concat host ".agents/hooks.json")
        {|{"bp3":{"Stop":[{"type":"command","command":"bp3 q hooks || true"}]},"custom":{"Stop":[{"type":"command","command":"echo keep-agy"}]}}|};
      write_file (Filename.concat host ".muse/hooks.json")
        {|{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"bp3 q hooks || true"}]}]}}|} ;
      write_file (Filename.concat host ".pi/settings.json")
        {|{"skills":["/keep","!**/.agents/skills/quest/SKILL.md"]}|};
      let r_prune = run ~extra:[ ("BP3_TARGET", host); ("BP3_ROOT", host) ] [ "skills"; "prune-local" ] in
      assert_equal ~printer:string_of_int 0 r_prune.exit_code;
      let pj = Yojson.Safe.from_string r_prune.stdout in
      assert_equal true Yojson.Safe.Util.(pj |> member "ok" |> to_bool);
      assert_equal "host" Yojson.Safe.Util.(pj |> member "mode" |> to_string);
      assert_equal 2 Yojson.Safe.Util.(pj |> member "pruned_skills" |> to_list |> List.length);
      assert_bool "generated quest pruned" (not (Sys.file_exists (Filename.concat host ".agents/skills/quest")));
      assert_bool "repo-owned skill kept" (Sys.file_exists (Filename.concat host ".agents/skills/new-strategy/SKILL.md"));
      assert_bool "claude/hooks.json pruned" (not (Sys.file_exists (Filename.concat host ".claude/hooks.json")));
      assert_bool "muse/hooks.json pruned" (not (Sys.file_exists (Filename.concat host ".muse/hooks.json")));
      let h_cl = Yojson.Safe.from_string (read_file (Filename.concat host ".claude/settings.json")) in
      assert_equal 1 Yojson.Safe.Util.(h_cl |> member "keep" |> to_int);
      assert_equal 1 Yojson.Safe.Util.(h_cl |> member "hooks" |> member "SessionStart" |> to_list |> List.length);
      let h_agy = Yojson.Safe.from_string (read_file (Filename.concat host ".agents/hooks.json")) in
      assert_equal `Null Yojson.Safe.Util.(member "bp3" h_agy);
      assert_bool "custom agy host hook kept" (Yojson.Safe.Util.member "custom" h_agy <> `Null);
      let h_pi = Yojson.Safe.from_string (read_file (Filename.concat host ".pi/settings.json")) in
      assert_equal [ "/keep" ] Yojson.Safe.Util.(h_pi |> member "skills" |> to_list |> List.map to_string);
      (* Host-mode skills install --harness=agy creates ZERO local files and installs global CORE_SKILLS *)
      let agy_host = Filename.concat work "agy-host-clean" in
      let agy_home = Filename.concat work "agy-home-clean" in
      mk_stub_repo ~self:false agy_host;
      let r_agy_h = run ~extra:[ ("BP3_GLOBAL_HOME", agy_home); ("BP3_TARGET", agy_host); ("BP3_ROOT", agy_host) ]
          [ "skills"; "install"; "--harness=agy" ] in
      assert_equal ~printer:string_of_int 0 r_agy_h.exit_code;
      assert_bool "host agy creates no .agents" (not (Sys.file_exists (Filename.concat agy_host ".agents")));
      assert_bool "host agy installs global pitch" (Sys.file_exists (Filename.concat agy_home ".gemini/config/skills/pitch/SKILL.md"));
      (* --harness=pi delivers extensions/bp3/; --harness=claude does not *)
      let pi_home = Filename.concat work "pi-only-home" in
      let cl_home = Filename.concat work "cl-only-home" in
      let r_pi = Bp3_cli.run_captured ~cwd:repo
          ~env:[ ("BP3_DB", db); ("BP3_GLOBAL_HOME", pi_home); ("BP3_SELF_ROOT", repo); ("BP3_COMPLETIONS_DIR", comp) ]
          [ "skills"; "install"; "--global"; "--harness=pi" ] in
      assert_equal ~printer:string_of_int 0 r_pi.exit_code;
      List.iter (fun f ->
          assert_bool ("pi ext " ^ f) (Sys.file_exists (Filename.concat pi_home (".pi/agent/extensions/bp3/" ^ f))))
        [ "package.json"; "index.ts"; "fsm.ts"; "statusline.ts"; "ask.ts"; "hooks.ts"; "subagent.ts"; "tiers.ts"; "goal.ts"; "review.ts"; "codemode.ts" ];
      let r_cl = Bp3_cli.run_captured ~cwd:repo
          ~env:[ ("BP3_DB", db); ("BP3_GLOBAL_HOME", cl_home); ("BP3_SELF_ROOT", repo); ("BP3_COMPLETIONS_DIR", comp) ]
          [ "skills"; "install"; "--global"; "--harness=claude" ] in
      assert_equal ~printer:string_of_int 0 r_cl.exit_code;
      assert_bool "claude install skips pi ext" (not (Sys.file_exists (Filename.concat cl_home ".pi/agent/extensions/bp3"))))

let suite =
  "skills" >::: [
    "case_render_skill_notice_and_freshness" >:: case_render_skill_notice_and_freshness;
    "case_plan_claude_and_muse_hooks_merge_preserves_custom_and_idempotent" >:: case_plan_claude_and_muse_hooks_merge_preserves_custom_and_idempotent;
    "case_plan_agy_hooks_and_pi_settings_merge" >:: case_plan_agy_hooks_and_pi_settings_merge;
    "case_plan_prune_json_surgery_preserves_user_entries_and_empties_cleanly" >:: case_plan_prune_json_surgery_preserves_user_entries_and_empties_cleanly;
    "case_cli_arg_parsing_and_skill_set_completeness" >:: case_cli_arg_parsing_and_skill_set_completeness;
    "case_validate_skill_md_and_frontmatter_args" >:: case_validate_skill_md_and_frontmatter_args;
    "case_fresh_checkout_and_doc_contracts" >:: case_fresh_checkout_and_doc_contracts;
    "case_skill_source_invariants_and_paste_safe_lint" >:: case_skill_source_invariants_and_paste_safe_lint;
    "case_bp3_cli_skills_lifecycle_in_process" >:: case_bp3_cli_skills_lifecycle_in_process;
    QCheck_ounit.to_ounit2_test law_render_and_strip_notice_round_trips;
    QCheck_ounit.to_ounit2_test law_hook_merges_are_idempotent_and_preserve_custom_keys;
  ]

let () = run_test_tt_main suite
