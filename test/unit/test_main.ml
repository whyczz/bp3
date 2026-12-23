(* CLI and config edges (test-pyramid unit.4): flag parsing and its
   typed refusals (code and message), verb spellings, dep lists,
   index keys, thresholds. Cli holds main.ml's argv helpers (moved
   there so tests can link them). Not here: Config.canon_path and
   desk_matches resolve real paths (Unix.realpath, git common dir),
   and load_thresholds' file read; its JSON logic is
   thresholds_of_json, tested here. (fixture tier: config.sh,
   worktree.sh) *)
open OUnit2

let code f =
  match f () with
  | _ -> "no verdict"
  | exception Gitx.Verdict (_, j) -> Yojson.Safe.Util.(j |> member "error" |> member "code" |> to_string)

let detail f =
  match f () with
  | _ -> "no verdict"
  | exception Gitx.Verdict (_, j) -> Yojson.Safe.Util.(j |> member "error" |> member "facts" |> member "detail" |> to_string)

let case_split_flags_separates_positionals_from_flags _ =
  let (pos, fl) = Cli.split_flags [ "n1"; "handoff"; "--commit"; "abc"; "--reason"; "r" ] in
  assert_equal [ "n1"; "handoff" ] pos;
  assert_equal (Some "abc") fl.Cli.commit;
  assert_equal (Some "r") fl.Cli.reason;
  assert_equal None fl.Cli.fmt;
  let (_, fl) = Cli.split_flags [ "--mechanical"; "--format"; "table" ] in
  assert_bool "mechanical" fl.Cli.mechanical;
  assert_equal (Some "table") fl.Cli.fmt;
  let (_, fl_eq) = Cli.split_flags [ "--format=list" ] in
  assert_equal (Some "list") fl_eq.Cli.fmt;
  let (_, fl_trim) = Cli.split_flags [ "--format"; " table " ] in
  assert_equal (Some "table") fl_trim.Cli.fmt

let case_split_flags_returns_every_positional_in_order_when_no_flag_follows _ =
  let (pos, fl) = Cli.split_flags [ "quest-1"; "r"; "node-1" ] in
  assert_equal [ "quest-1"; "r"; "node-1" ] pos;
  assert_equal None fl.Cli.reason;
  assert_equal None fl.Cli.fmt

let case_parse_flags_stores_each_flag_in_its_own_field _ =
  let fl = Cli.parse_flags [ "--reason"; "r"; "--commit"; "c"; "--verdict"; "ship"; "--target"; "t"; "--type"; "spike";
                             "--kind"; "human-gate"; "--allow-protected"; "--file"; "quest.json"; "--fast";
                             "--max-iterations"; "3"; "--outcome"; "inconclusive"; "--note"; "run 1";
                             "--depends-on"; "a,b"; "--format"; "tree"; "--verify-verdict"; "pass"; "--mechanical";
                             "--show"; "--expect-seq"; "4" ] in
  assert_equal (Some "r") fl.Cli.reason; assert_equal (Some "c") fl.Cli.commit;
  assert_equal (Some "ship") fl.Cli.verdict; assert_equal (Some "t") fl.Cli.target;
  assert_equal (Some "spike") fl.Cli.typ; assert_equal (Some "human-gate") fl.Cli.kind;
  assert_equal (Some "quest.json") fl.Cli.file;
  assert_bool "fast" fl.Cli.fast;
  assert_equal (Some 3) fl.Cli.max_iterations;
  assert_equal (Some "inconclusive") fl.Cli.outcome;
  assert_equal (Some "run 1") fl.Cli.note;
  assert_equal (Some "a,b") fl.Cli.depends_on;
  assert_equal (Some "tree") fl.Cli.fmt; assert_equal (Some "pass") fl.Cli.verify_verdict;
  assert_bool "mechanical" fl.Cli.mechanical;
  assert_bool "allow_protected" fl.Cli.allow_protected;
  assert_bool "show" fl.Cli.show;
  assert_equal (Some 4) fl.Cli.expect_seq

let case_parse_flags_refuses_a_second_copy_of_every_valued_flag _ =
  List.iter (fun f ->
      assert_equal ~msg:f ~printer:Fun.id ("duplicate flag " ^ f) (detail (fun () -> Cli.parse_flags [ f; "x"; f; "y" ])))
    [ "--reason"; "--commit"; "--verdict"; "--target"; "--type"; "--kind"; "--note"; "--file"; "--depends-on"; "--verify-verdict" ]

let case_parse_flags_names_what_is_wrong_in_each_refusal _ =
  List.iter (fun (args, want) ->
      assert_equal ~msg:(String.concat " " args) ~printer:Fun.id want (detail (fun () -> Cli.parse_flags args)))
    [ ([ "--reason" ], "flag needs a value"); ([ "--bogus"; "x" ], "unknown flag: --bogus");
      ([ "--reason=a" ], "unknown flag form: --reason=a"); ([ "stray" ], "stray positional: stray");
      ([ "--mode"; "self" ], Gitx.mode_flag_usage);
      ([ "--format"; "yaml" ], "unsupported --format: yaml (expected json|table|tree|list)");
      ([ "--format" ], "--format requires a value");
      ([ "--format"; "json"; "--format"; "json" ], "duplicate flag --format");
      ([ "--format=json"; "--format"; "table" ], "duplicate flag --format");
      ([ "--format"; "json"; "--format=table" ], "duplicate flag --format");
      ([ "--mechanical"; "--mechanical" ], "duplicate flag --mechanical");
      ([ "--allow-protected"; "--allow-protected" ], "duplicate flag --allow-protected");
      ([ "--scaffold" ], "unknown flag: --scaffold");
      ([ "--fast"; "--fast" ], "duplicate flag --fast");
      ([ "--max-iterations"; "0" ], "--max-iterations must be a positive integer");
      ([ "--max-iterations"; "abc" ], "--max-iterations must be a positive integer");
      ([ "--max-iterations"; "2"; "--max-iterations"; "3" ], "duplicate flag --max-iterations");
      ([ "--outcome"; "bogus" ], "--outcome must be hit, missed, or inconclusive");
      ([ "--outcome"; "hit"; "--outcome"; "missed" ], "duplicate flag --outcome");
      ([ "--show"; "--show" ], "duplicate flag --show");
      ([ "--expect-seq" ], "flag needs a value");
      ([ "--expect-seq"; "-1" ], "--expect-seq must be a non-negative integer");
      ([ "--expect-seq"; "abc" ], "--expect-seq must be a non-negative integer");
      ([ "--expect-seq"; "1"; "--expect-seq"; "2" ], "duplicate flag --expect-seq") ]

let case_thresholds_of_kv_reads_valid_keys_and_keeps_defaults_otherwise _ =
  let show (x : Config.thresholds) = Printf.sprintf "%d/%d" x.Config.setup_slow_s x.Config.depth_cap in
  List.iter (fun (pairs, want) -> assert_equal ~printer:Fun.id want (show (Config.thresholds_of_kv pairs)))
    [ ([ ("setup_slow_s", "60"); ("depth_cap", "5") ], "60/5");
      ([ ("setup_slow_s", "30") ], "30/3");
      ([ ("depth_cap", "deep") ], "180/3");
      ([ ("depth_cap", "0") ], "180/3");
      ([], "180/3") ]

let case_parse_flags_refuses_each_bad_form_with_E_USAGE _ =
  List.iter (fun args ->
      assert_equal ~msg:(String.concat " " args) ~printer:Fun.id "E_USAGE" (code (fun () -> Cli.parse_flags args)))
    [ [ "--reason" ]; [ "--reason"; "a"; "--reason"; "b" ]; [ "--bogus"; "x" ]; [ "--reason=a" ];
      [ "stray" ]; [ "--mode"; "self" ]; [ "--mode=self" ]; [ "--format"; "yaml" ];
      [ "--format"; "json"; "--format"; "json" ]; [ "--mechanical"; "--mechanical" ];
      [ "--fast"; "--fast" ] ]

let case_parse_dep_list_trims_names_and_drops_blanks _ =
  assert_equal [ "a"; "node-1" ] (Cli.parse_dep_list (Some " a ,, node-1 ,"));
  assert_equal [] (Cli.parse_dep_list (Some ""));
  assert_equal [] (Cli.parse_dep_list None)

let char_parse_dep_list_keeps_each_duplicate_at_its_last_position _ =
  assert_equal [ "a"; "c"; "b" ] (Cli.parse_dep_list (Some " a, b,,a ,c,b"))

let law_parse_dep_list_has_no_blanks_or_duplicates =
  QCheck2.Test.make ~count:300 ~name:"law_parse_dep_list_has_no_blanks_or_duplicates"
    QCheck2.Gen.(list_size (int_range 0 8) (oneof_list [ "a"; "b"; " c"; ""; "  "; "node-1" ]))
    (fun parts ->
      let ds = Cli.parse_dep_list (Some (String.concat "," parts)) in
      List.for_all (fun d -> d <> "" && String.trim d = d) ds
      && List.length (List.sort_uniq compare ds) = List.length ds)

let case_verbs_normalize_long_and_short_spellings_and_help_flags _ =
  List.iter (fun (v, n) -> assert_equal ~printer:Fun.id n (Cli.normalize_verb v); assert_bool v (Cli.is_verb v))
    [ ("c", "c"); ("create", "c"); ("r", "r"); ("read", "r"); ("u", "u"); ("update", "u"); ("d", "d"); ("delete", "d") ];
  assert_equal ~printer:Fun.id "diagram" (Cli.normalize_verb "diagram");
  assert_bool "dep is not a verb" (not (Cli.is_verb "dep"));
  assert_bool "-h" (Cli.is_help "-h"); assert_bool "--help" (Cli.is_help "--help"); assert_bool "help" (not (Cli.is_help "help"))

let case_finalize_land_draft_preserves_landed_state_on_cleanup_failure _ =
  let deleted = ref false in
  let ok_res =
    Worktree.finalize_land_draft ~slug:"demo" ~branch:"draft/demo" ~target:"master"
      ~landed_tip:"abc1234" ~rebased:true ~attempts:2 ~conductor_path:"/repo"
      ~delete_branch:(fun () -> deleted := true; true)
      (Ok (`Assoc [ ("released", `Bool true) ])) in
  assert_bool "delete_branch called on Ok" !deleted;
  (match ok_res with
   | Ok j ->
       let open Yojson.Safe.Util in
       assert_equal true (j |> member "landed" |> to_bool);
       assert_equal true (j |> member "released" |> to_bool);
       assert_equal true (j |> member "branch_deleted" |> to_bool)
   | Error _ -> assert_failure "expected Ok on clean release");
  let deleted_on_err = ref false in
  let err_res =
    Worktree.finalize_land_draft ~slug:"demo" ~branch:"draft/demo" ~target:"master"
      ~landed_tip:"abc1234" ~rebased:false ~attempts:1 ~conductor_path:"/repo"
      ~delete_branch:(fun () -> deleted_on_err := true; true)
      (Gitx.cli_error Names.e_dirty_tree (`Assoc [ ("path", `String "/desk") ])
         "Worktree is dirty; commit the work or remove with --force." 1) in
  assert_bool "delete_branch NOT called on cleanup Error" (not !deleted_on_err);
  match err_res with
  | Ok _ -> assert_failure "expected Error on post-CAS cleanup failure"
  | Error e ->
      let open Yojson.Safe.Util in
      assert_equal ~printer:Fun.id Names.e_dirty_tree e.Gitx.ce_code;
      assert_equal 1 e.Gitx.ce_exit;
      assert_equal true (e.Gitx.ce_facts |> member "landed" |> to_bool);
      assert_equal false (e.Gitx.ce_facts |> member "released" |> to_bool);
      assert_equal false (e.Gitx.ce_facts |> member "branch_deleted" |> to_bool);
      assert_equal "abc1234" (e.Gitx.ce_facts |> member "commit" |> to_string);
      assert_bool "guidance mentions force release recovery"
        (try ignore (Str.search_forward (Str.regexp_string "release --draft demo --force") e.Gitx.ce_guidance 0); true
         with Not_found -> false)

let case_classify_prune_result_surfaces_warnings_on_error_or_stale_desks _ =
  (* Clean prune: exit 0 and 0 stale desks -> None *)
  assert_equal None
    (Worktree.classify_prune_result ~code:0 ~output:"" ~stale_desks:[]);
  (* Non-zero exit (e.g. sandbox EPERM) with surviving stale desk *)
  (match Worktree.classify_prune_result ~code:128
           ~output:"fatal: failed to remove .git/worktrees/d1: Operation not permitted\n"
           ~stale_desks:[ "/tmp/bp3-desks/repo/quests/d1" ] with
   | None -> assert_failure "expected prune warning on exit 128"
   | Some w ->
       assert_equal ~printer:Fun.id Names.w_worktree_prune_failed w.pw_code;
       assert_equal ~printer:string_of_int 128 w.pw_exit_code;
       assert_equal [ "/tmp/bp3-desks/repo/quests/d1" ] w.pw_stale_desks;
       assert_equal ~printer:Fun.id
         "fatal: failed to remove .git/worktrees/d1: Operation not permitted" w.pw_detail;
       let j = Worktree.prune_warning_to_json w in
       let open Yojson.Safe.Util in
       assert_equal Names.w_worktree_prune_failed (j |> member "code" |> to_string);
       assert_equal 128 (j |> member "exit_code" |> to_int);
       assert_equal [ `String "/tmp/bp3-desks/repo/quests/d1" ] (j |> member "stale_desks" |> to_list));
  (* Exit 0 but stale desks still remain -> warning still fires *)
  (match Worktree.classify_prune_result ~code:0
           ~output:"warning: permission denied"
           ~stale_desks:[ "/tmp/s1"; "/tmp/s2" ] with
   | None -> assert_failure "expected prune warning when stale_desks non-empty"
   | Some w ->
       assert_equal 2 (List.length w.pw_stale_desks);
       assert_equal ~printer:Fun.id Names.w_worktree_prune_failed w.pw_code);
  (* Non-zero exit with empty stale list -> warning still fires *)
  (match Worktree.classify_prune_result ~code:1 ~output:"eperm" ~stale_desks:[] with
   | None -> assert_failure "expected prune warning on non-zero exit"
   | Some w -> assert_equal 1 w.pw_exit_code)

let case_reject_approve_flags_refuses_show_and_expect_seq _ =
  let clean = Cli.parse_flags [ "--reason"; "ok" ] in
  Cli.reject_approve_flags clean;
  let fl_show = Cli.parse_flags [ "--show" ] in
  assert_equal ~printer:Fun.id "E_USAGE" (code (fun () -> Cli.reject_approve_flags fl_show));
  let fl_seq = Cli.parse_flags [ "--expect-seq"; "1" ] in
  assert_equal ~printer:Fun.id "E_USAGE" (code (fun () -> Cli.reject_approve_flags fl_seq))

let case_select_pending_approval_handles_zero_one_and_many _ =
  (match Cli.select_pending_approval [] with
   | Error e ->
       assert_equal ~printer:Fun.id Names.e_not_found e.Gitx.ce_code;
       assert_equal 2 e.Gitx.ce_exit
   | Ok _ -> assert_failure "expected E_NOT_FOUND on 0 pending");
  let c1 = { Cli.pa_quest = "q1"; pa_node = "gate-1"; pa_kind = "human-actor"; pa_seq = 1 } in
  let c2 = { Cli.pa_quest = "q2"; pa_node = "gate-2"; pa_kind = "human-gate"; pa_seq = 2 } in
  (match Cli.select_pending_approval [ c1 ] with
   | Ok got ->
       assert_equal ~printer:Fun.id "q1" got.pa_quest;
       assert_equal ~printer:Fun.id "gate-1" got.pa_node
   | Error _ -> assert_failure "expected Ok on sole pending");
  match Cli.select_pending_approval [ c1; c2 ] with
  | Error e ->
      assert_equal ~printer:Fun.id Names.e_conflict e.Gitx.ce_code;
      assert_equal 1 e.Gitx.ce_exit;
      let open Yojson.Safe.Util in
      let cands = e.Gitx.ce_facts |> member "candidates" |> to_list in
      assert_equal 2 (List.length cands)
  | Ok _ -> assert_failure "expected E_CONFLICT on 2 pending"

let case_bp3_cli_run_captured_in_process _ =
  let orig_cwd = Sys.getcwd () in
  (* --version and -h run in-process with exact exit codes and stdout *)
  let r_ver = Bp3_cli.run_captured [ "--version" ] in
  assert_equal ~printer:string_of_int 0 r_ver.exit_code;
  assert_equal ~printer:Fun.id Gitx.bp3_version (String.trim r_ver.stdout);
  assert_equal ~printer:Fun.id "" r_ver.stderr;
  let r_help = Bp3_cli.run_captured [ "-h" ] in
  assert_equal ~printer:string_of_int 0 r_help.exit_code;
  assert_bool "help mentions bp3 q" (Util.contains_sub r_help.stdout "bp3 q");
  (* Verdict refusal returns exit 2 and valid JSON without raising *)
  let r_bad = Bp3_cli.run_captured [ "config"; "--bogus" ] in
  assert_equal ~printer:string_of_int 2 r_bad.exit_code;
  let err_j = Yojson.Safe.from_string r_bad.stdout in
  assert_equal ~printer:Fun.id Names.e_usage
    Yojson.Safe.Util.(err_j |> member "error" |> member "code" |> to_string);
  (* Stdin-reading door (q hooks) reads captured stdin and fails open on garbage *)
  let r_hook = Bp3_cli.run_captured ~stdin:"{not-json" [ "q"; "hooks" ] in
  assert_equal ~printer:string_of_int 0 r_hook.exit_code;
  let hj = Yojson.Safe.from_string r_hook.stdout in
  assert_equal true Yojson.Safe.Util.(hj |> member "ok" |> to_bool);
  assert_equal `Null Yojson.Safe.Util.(hj |> member "event_line");
  (* Second stdin-reading call confirms Stdlib.stdin buffer resets cleanly *)
  let r_hook2 = Bp3_cli.run_captured ~stdin:{|{"hook_event_name":"Stop","session_id":"S-none"}|} [ "q"; "hooks" ] in
  assert_equal ~printer:string_of_int 0 r_hook2.exit_code;
  assert_equal true Yojson.Safe.Util.(Yojson.Safe.from_string r_hook2.stdout |> member "ok" |> to_bool);
  (* Consecutive In_channel.input_all & partial input_line calls never retain stale stdin bytes *)
  let r_in1 = Bp3_cli.run_captured_fn ~stdin:{|{"kind":"fact","body":"first"}|} (fun () ->
    print_string (In_channel.input_all Stdlib.stdin); 0) in
  let r_in2 = Bp3_cli.run_captured_fn ~stdin:{|{"kind":"gotcha","body":"second"}|} (fun () ->
    print_string (In_channel.input_all Stdlib.stdin); 0) in
  assert_equal ~printer:Fun.id {|{"kind":"fact","body":"first"}|} r_in1.stdout;
  assert_equal ~printer:Fun.id {|{"kind":"gotcha","body":"second"}|} r_in2.stdout;
  let r_part1 = Bp3_cli.run_captured_fn ~stdin:"line1\nunread-tail-bytes\n" (fun () ->
    print_string (input_line Stdlib.stdin); 0) in
  let r_part2 = Bp3_cli.run_captured_fn ~stdin:"fresh-second-payload" (fun () ->
    print_string (In_channel.input_all Stdlib.stdin); 0) in
  assert_equal ~printer:Fun.id "line1" r_part1.stdout;
  assert_equal ~printer:Fun.id "fresh-second-payload" r_part2.stdout;
  (* Non-empty stderr capture (unknown command prints usage to stderr and returns exit 2) *)
  let r_unk = Bp3_cli.run_captured [ "no-such-door" ] in
  assert_equal ~printer:string_of_int 2 r_unk.exit_code;
  assert_bool "stderr captured usage" (Util.contains_sub r_unk.stderr "bp3");
  (* Empty-string env override clears an outer Db.with_env binding *)
  Db.with_env [ ("BP3_DECIDER", Some "outer-val") ] (fun () ->
    let r_clr = Bp3_cli.run_captured_fn ~env:[ ("BP3_DECIDER", "") ] (fun () ->
      print_string (match Db.getenv_opt "BP3_DECIDER" with None -> "NONE" | Some v -> v); 0) in
    assert_equal ~printer:Fun.id "NONE" r_clr.stdout;
    assert_equal (Some "outer-val") (Db.getenv_opt "BP3_DECIDER"));
  (* Large >100KB stdout capture never deadlocks (temp file, not 64KB pipe) *)
  let big = String.make 131072 'x' in
  let r_big = Bp3_cli.run_captured_fn (fun () -> print_string big; 0) in
  assert_equal ~printer:string_of_int 0 r_big.exit_code;
  assert_equal ~printer:string_of_int 131072 (String.length r_big.stdout);
  (* Exception inside captured fn still restores cwd, root, and env cleanly *)
  let orig_root = Gitx.current_root () in
  let tmp = Filename.get_temp_dir_name () in
  let raised =
    try
      ignore (Bp3_cli.run_captured_fn ~cwd:tmp ~env:[ ("BP3_DECIDER", "test-boom"); ("BP3_ROOT", tmp) ]
                (fun () -> failwith "boom"));
      false
    with Failure msg -> msg = "boom"
  in
  assert_bool "exception propagated" raised;
  assert_equal ~printer:Fun.id orig_cwd (Sys.getcwd ());
  assert_equal ~printer:Fun.id orig_root (Gitx.current_root ());
  assert_bool "env restored" (Db.getenv_opt "BP3_DECIDER" <> Some "test-boom")

let () =
  run_test_tt_main
    ("main" >::: [
       "case_split_flags_separates_positionals_from_flags" >:: case_split_flags_separates_positionals_from_flags;
       "case_split_flags_returns_every_positional_in_order_when_no_flag_follows" >:: case_split_flags_returns_every_positional_in_order_when_no_flag_follows;
       "case_parse_flags_stores_each_flag_in_its_own_field" >:: case_parse_flags_stores_each_flag_in_its_own_field;
       "case_parse_flags_refuses_a_second_copy_of_every_valued_flag" >:: case_parse_flags_refuses_a_second_copy_of_every_valued_flag;
       "case_parse_flags_names_what_is_wrong_in_each_refusal" >:: case_parse_flags_names_what_is_wrong_in_each_refusal;
       "case_thresholds_of_kv_reads_valid_keys_and_keeps_defaults_otherwise" >:: case_thresholds_of_kv_reads_valid_keys_and_keeps_defaults_otherwise;
       "case_parse_flags_refuses_each_bad_form_with_E_USAGE" >:: case_parse_flags_refuses_each_bad_form_with_E_USAGE;
       "case_parse_dep_list_trims_names_and_drops_blanks" >:: case_parse_dep_list_trims_names_and_drops_blanks;
       "char_parse_dep_list_keeps_each_duplicate_at_its_last_position" >:: char_parse_dep_list_keeps_each_duplicate_at_its_last_position;
       QCheck_ounit.to_ounit2_test law_parse_dep_list_has_no_blanks_or_duplicates;
       "case_verbs_normalize_long_and_short_spellings_and_help_flags" >:: case_verbs_normalize_long_and_short_spellings_and_help_flags;
       "case_finalize_land_draft_preserves_landed_state_on_cleanup_failure" >:: case_finalize_land_draft_preserves_landed_state_on_cleanup_failure;
       "case_classify_prune_result_surfaces_warnings_on_error_or_stale_desks" >:: case_classify_prune_result_surfaces_warnings_on_error_or_stale_desks;
       "case_reject_approve_flags_refuses_show_and_expect_seq" >:: case_reject_approve_flags_refuses_show_and_expect_seq;
       "case_select_pending_approval_handles_zero_one_and_many" >:: case_select_pending_approval_handles_zero_one_and_many;
       "case_bp3_cli_run_captured_in_process" >:: case_bp3_cli_run_captured_in_process;
     ])
