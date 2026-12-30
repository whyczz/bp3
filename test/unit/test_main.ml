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

let case_code_argv _ =
  let open Cli in
  let open Engineering_catalog in
  assert_equal (Ok { scope = All; action = List None }) (parse_code [ "list" ]);
  List.iter (fun (k, kind) ->
    let expected = Ok { scope = Node ("queue", "n"); action = List (Some kind) } in
    assert_equal expected (parse_code [ "list"; "--quest"; "queue"; "--node"; "n"; "--kind"; k ]);
    assert_equal expected (parse_code [ "list"; "--kind"; k; "--node"; "n"; "--quest"; "queue" ]))
    [ "coding", Coding; "testing", Testing; "profiling", Profiling; "reference", Reference ];
  assert_equal (Ok { scope = Quest "code"; action = Show "cli-exits" })
    (parse_code [ "show"; "cli-exits"; "--quest"; "code" ])

let case_code_refusals _ =
  List.iter (fun args ->
    match Cli.parse_code args with
    | Error e -> assert_equal ("E_USAGE", 2) (e.ce_code, e.ce_exit)
    | Ok _ -> assert_failure (String.concat " " args))
    [ []; ["read"]; ["list"; "extra"]; ["show"]; ["show"; "../a"]; ["show"; "a"; "--kind"; "coding"];
      ["list"; "--node"; "n"]; ["list"; "--quest"; ".."]; ["list"; "--kind"; "code"];
      ["list"; "--quest"]; ["list"; "--kind"]; ["show"; "a"; "--node"];
      ["list"; "--quest"; "q1"; "--quest"; "q2"]; ["list"; "--kind"; "testing"; "--kind"; "testing"];
      ["show"; "a"; "--quest"; "x"; "--node"; "n"; "--node"; "n"]; ["list"; "--commit"; "x"] ]

let legacy_book = {|{"version":1,"quest":"code","title":"Legacy","tldr":"Example","bump":"none",
  "chapters":{"nodes":[{"id":"code","title":"Build","kind":"code","intent":"Run","output":"Result",
    "acceptance":{"objective":"Check","prove_by":["legacy-test"],"done_when":"green"}}]}}|}

let case_code_kind _ =
  assert_equal "code" Names.door_code;
  assert_bool "legacy slugs" (Result.is_ok (Quest_spec.parse_string legacy_book));
  assert_equal (Some "code") (Cli.parse_flags ["--kind"; "code"]).kind;
  assert_equal "E_USAGE" (code (fun () -> Cli.parse_flags ["--quest"; "code"]))

let parsed = function Ok x -> x | Error es -> assert_failure (String.concat "; " es)
let lookup_ok = function Ok x -> x | Error e -> assert_failure (Yojson.Safe.to_string e.Gitx.ce_facts)
let refused expected = function
  | Error e -> assert_equal expected e.Gitx.ce_code
  | Ok _ -> assert_failure ("expected " ^ expected)

let lookup_commit = String.make 40 'c'
let lookup_context =
  Option.get (Context_spec.default_for_domains ~repo:"host" ~today:"2026-12-19" [Backpack.Llm_tool])
let lookup_manifest = match Backpack.parse
  {|{"version":1,"repo":"host","lifecycle":"alpha","execution":{"gate":"host-test"}}|} with
  | Ok m -> m | Error e -> failwith e

let lookup_snapshot ?(version=1) ?(limit=100) () =
  let scan = Printf.sprintf {|{"id":"scan","direction":"at_most","limit":%d,"max_spread":0,"repeats":2,
    "workload":{"operation":"read","phase":"mixed","fixture":"%s","environment":"%s",
      "load":{"volume":5,"concurrency":2,"mix":[{"operation":"read","weight":80},{"operation":"write","weight":20}]}},
    "metric":{"name":"logical_scans","comparison":"absolute"},
    "contributors":[{"quest":"queue","node":"first"}]}|} limit (String.make 64 'a') (String.make 64 'b') in
  Printf.sprintf {|{"version":%d,"components":[
    {"id":"front","facets":["cli","missing"],"checks":[%s]},
    {"id":"back","facets":["ocaml","cli"],"checks":[%s]}]}|} version scan scan

let lookup_book ?(version=1) ?(check="scan") bytes =
  Printf.sprintf {|{"version":1,"quest":"queue","title":"Demo","tldr":"Queue","bump":"none",
    "chapters":{"design":{"correctness_radius":"low","perf_radius":"high","blueprint":{
      "pin":{"path":"blueprints/blueprint.v%d.json","sha256":"%s"},
      "checks":[{"component":"front","check":"%s"}]}},
    "nodes":[{"id":"first","title":"Query","intent":"Read","output":"Row",
      "acceptance":{"objective":"Bound","prove_by":["probe"],"done_when":"ok"}},
      {"id":"second","title":"Write","intent":"Write","output":"Row",
      "chapters":{"design":{"blueprint":{"checks":[{"component":"back","check":"scan"}]}}},
      "acceptance":{"objective":"Bound","prove_by":["measure"],"done_when":"ok"}}]}}|}
    version (Blueprint.sha256 bytes) check

let lookup_blob ?(version=1) bytes =
  {Blueprint.revision=lookup_commit; mode="100644"; bytes;
   repo_path=Printf.sprintf "docs/quests/queue/blueprints/blueprint.v%d.json" version}

let lookup_host ?(check="scan") () =
  let bytes = lookup_snapshot () in
  let spec = parsed (Quest_spec.parse_string (lookup_book ~check bytes)) in
  Result.map (fun book -> {Code_lookup.manifest=lookup_manifest; context=lookup_context;
    commit=lookup_commit; book=Some book})
    (Code_lookup.resolve_book ~quest:"queue" ~commit:lookup_commit ~blob:(Some (lookup_blob bytes)) spec)

let case_scoped_checks _ =
  let open Yojson.Safe.Util in
  let host = lookup_ok (lookup_host ()) in
  let required scope = (lookup_ok (Code_lookup.project host scope)).required in
  let all = required (Cli.Quest "queue") in
  assert_equal (`String "host-test") (member "execution.gate" all);
  assert_equal (`String (Option.get lookup_context.grading).gc_gate_command) (member "grading.gate" all);
  let checks j = member "checks" j |> to_list in
  assert_equal ["back","scan";"front","scan"] (List.map (fun c ->
    member "component" c |> to_string, member "check" c |> to_string) (checks all));
  let first = List.nth (checks all) 1 in
  assert_equal (Code_lookup.strings ["first";"second"]) (member "referrers" first);
  assert_equal ["first"] (member "contributors" first |> to_list |> List.map (fun j -> member "node" j |> to_string));
  assert_equal (`String lookup_commit) (first |> member "definition" |> member "commit");
  let one = required (Cli.Node ("queue","first")) in
  assert_equal 1 (List.length (checks one));
  assert_equal (Code_lookup.strings ["first"]) (List.hd (checks one) |> member "referrers");
  assert_equal 1 (List.length (member "acceptance" one |> to_list))

let case_missing_scope _ =
  let open Yojson.Safe.Util in
  let host = lookup_ok (lookup_host ()) in
  refused "E_NOT_FOUND" (Code_lookup.project host (Cli.Node ("queue","code")));
  refused "E_INVALID_SPEC" (lookup_host ~check:"absent" ());
  let book = lookup_ok (Code_lookup.resolve_book ~quest:"code" ~commit:lookup_commit ~blob:None
    (parsed (Quest_spec.parse_string legacy_book))) in
  let legacy = {host with book=Some book; manifest={host.manifest with execution_gate=None};
    context={host.context with grading=None}} in
  let p = lookup_ok (Code_lookup.project legacy (Cli.Quest "code")) in
  assert_equal [] (List.hd p.components).facets;
  assert_equal (Code_lookup.strings ["legacy-test"])
    (p.required |> member "acceptance" |> to_list |> List.hd |> member "prove_by");
  List.iter (fun k -> assert_equal (`String "undeclared") (member k p.required))
    ["execution.gate";"grading.gate"]

let lookup_catalog = match Engineering_catalog.(build builtins) with
  | Ok c -> c | Error msg -> failwith msg

let lookup_answer host scope action =
  Code_lookup.answer ~catalog:lookup_catalog host {Cli.scope; action} |> lookup_ok

let case_lookup_relevance _ =
  let open Yojson.Safe.Util in
  let host = lookup_ok (lookup_host ()) in
  let list scope kind = lookup_answer host scope (Cli.List kind) in
  let rows j = member "entries" j |> to_list in
  let ids j = List.map (fun r -> member "id" r |> to_string) (rows j) in
  let all = list Cli.All None and q = Cli.Quest "queue" in
  let expected = ["cli-exits";"cli-layout";"cli-limit";"cli-scan";
                  "ocaml-alloc";"ocaml-decode";"ocaml-layout";"ocaml-names"] in
  assert_equal expected (ids all);
  assert_equal (`String "unrestricted") (member "scope" all);
  assert_equal (`List []) (member "gaps" all);
  let combined = list q None and filtered = list q (Some Engineering_catalog.Testing) in
  assert_equal expected (ids combined);
  assert_equal ["cli-exits";"ocaml-decode"] (ids filtered);
  let reason component nodes facet = `Assoc ["component",`String component;
    "nodes",Code_lookup.strings nodes; "facet",`String facet] in
  let front = reason "front" ["first";"second"] in
  assert_equal (`List [reason "back" ["second"] "cli";front "cli"])
    (List.hd (rows filtered) |> member "relevance");
  assert_equal (`List [front "missing"]) (member "gaps" combined);
  assert_equal (member "required" combined) (member "required" filtered);
  assert_equal (member "gaps" combined) (member "gaps" filtered);
  assert_equal ["cli-exits"] (ids (list (Cli.Node ("queue","first")) (Some Testing)));
  let book = lookup_ok (Code_lookup.resolve_book ~quest:"code" ~commit:lookup_commit ~blob:None
    (parsed (Quest_spec.parse_string legacy_book))) in
  let empty = lookup_answer {host with book=Some book} (Cli.Quest "code") (Cli.List None) in
  assert_equal [] (ids empty);
  assert_equal (`List [`Assoc ["component",`Null; "nodes",Code_lookup.strings ["code"]; "facet",`Null]])
    (member "gaps" empty)

let case_show_outside _ =
  let open Yojson.Safe.Util in
  let host = lookup_ok (lookup_host ()) and scope = Cli.Node ("queue","first") in
  let listed = lookup_answer host scope (Cli.List None) in
  let detail = lookup_answer host scope (Cli.Show "ocaml-layout") in
  let entry = member "entry" detail in
  assert_equal (`String "outside_scope") (member "relevance" entry);
  assert_equal (member "required" listed) (member "required" detail);
  assert_equal (member "gaps" listed) (member "gaps" detail);
  assert_bool "detail" (member "probe" entry |> to_string <> "");
  refused "E_NOT_FOUND" (Code_lookup.answer ~catalog:lookup_catalog host {scope;action=Show "absent"})

let case_advice_not_policy _ =
  let open Yojson.Safe.Util in
  let host = lookup_ok (lookup_host ()) in
  let host = {host with manifest={host.manifest with uses_tools=["example"]}} in
  let listed = lookup_answer host Cli.All (Cli.List None) in
  let detail = lookup_answer host Cli.All (Cli.Show "cli-exits") in
  let entry = member "entry" detail in
  assert_equal (`Assoc ["source",`String "backpack.json";"uses_tools",Code_lookup.strings ["example"]])
    (member "host_tools" entry);
  assert_equal (member "required" listed) (member "required" detail);
  let rec count = function
    | `Assoc pairs -> List.fold_left (fun n (k,v) -> n + Bool.to_int (k="authority") + count v) 0 pairs
    | `List xs -> List.fold_left (fun n v -> n + count v) 0 xs
    | _ -> 0 in
  List.iter (fun j ->
    assert_equal 1 (count j);
    assert_equal (`String "advisory") (member "authority" j);
    assert_equal `Null (member "approved" j)) [listed;detail;];
  assert_equal `Null (member "approved" entry);
  assert_equal `Null (member "entries" listed |> to_list |> List.hd |> member "probe")

let raw_manifest = {|{"version":1,"repo":"host","lifecycle":"alpha","execution":{"gate":"host-test"}}|}
let raw_context = Context_spec.to_json lookup_context |> Yojson.Safe.to_string
let replace_lookup from into s = Str.global_replace (Str.regexp_string from) into s

let observed ?(manifest=raw_manifest) ?(context=raw_context) ?(commit=lookup_commit)
    ?(quest="queue") ~blob bytes =
  let open Syntax.Result_syntax in
  let* host = Code_lookup.parse_host ~commit ~manifest ~context in
  let* spec = Code_lookup.parse_book host ~quest bytes in
  Code_lookup.attach host ~quest ~blob spec

let without_lookup_field key text =
  let rec drop = function
    | `Assoc xs -> `Assoc (xs |> List.filter_map (fun (k,v) ->
        if k = key then None else Some (k, drop v)))
    | `List xs -> `List (List.map drop xs)
    | v -> v in
  Yojson.Safe.from_string text |> drop |> Yojson.Safe.to_string

let case_binding_drift _ =
  let bytes = lookup_snapshot () in
  let book = lookup_book bytes and blob = Some (lookup_blob bytes) in
  let approved = lookup_ok (observed ~blob book) in
  let digest = String.make 64 'a' in
  let expected = {Code_lookup.approved; artifact_sha256=digest; version=Gitx.bp3_version;
                  packs=Engineering_catalog.inventory lookup_catalog} in
  let query = {Cli.scope=Node ("queue","first");action=List None} in
  let bound ?(expected=expected) ?(artifact_sha256=digest) host =
    Code_lookup.bound_answer ~expected ~catalog:lookup_catalog ~artifact_sha256 host query in
  assert_equal (Code_lookup.answer ~catalog:lookup_catalog approved query) (bound approved);
  let drift = refused "E_COMMIT_MISMATCH" in
  let literal = lookup_ok (observed ~manifest:(replace_lookup "host-test" "undeclared" raw_manifest)
    ~blob book) in
  let absent = lookup_ok (observed ~manifest:(without_lookup_field "execution" raw_manifest) ~blob book) in
  drift (bound ~expected:{expected with approved=literal} absent);
  drift (bound ~artifact_sha256:(String.make 64 'b') approved);
  drift (bound ~expected:{expected with packs=["cli",1]} approved);
  drift (bound ~expected:{expected with version="other"} approved);
  drift (bound ~expected:{expected with approved={approved with commit=String.make 40 'd'}} approved);
  let other = replace_lookup {|"host"|} {|"other"|} in
  drift (bound (lookup_ok (observed ~manifest:(other raw_manifest) ~context:(other raw_context) ~blob book)));
  drift (bound (lookup_ok (observed ~manifest:(replace_lookup "host-test" "skip" raw_manifest) ~blob book)));
  List.iter (fun (a,b) -> drift (bound (lookup_ok (observed ~blob (replace_lookup a b book)))))
    ["measure","skip"; "high","low"; "back","front"];
  let next = lookup_snapshot ~version:2 ~limit:101 () in
  drift (bound (lookup_ok (observed ~blob:(Some (lookup_blob ~version:2 next)) (lookup_book ~version:2 next))));
  let dropped = without_lookup_field "blueprint" book in
  drift (bound (lookup_ok (observed ~blob:None dropped)));
  let rules = lookup_context.rules in
  let changed = {lookup_context with rules={rules with rc_surfaces_cli=["other"]}} in
  drift (bound (lookup_ok (observed ~context:(Context_spec.to_json changed |> Yojson.Safe.to_string) ~blob book)))

let case_exact_snapshot _ =
  let bytes = lookup_snapshot () in
  let book = lookup_book bytes and blob = Some (lookup_blob bytes) in
  let invalid = refused "E_INVALID_SPEC" in
  invalid (observed ~blob:None book);
  invalid (observed ~blob:None (without_lookup_field "pin" book));
  List.iter (fun changed -> invalid (observed ~blob:(Some (lookup_blob changed)) book))
    [bytes ^ "\n";lookup_snapshot ~limit:101 ()];
  let wrong = lookup_snapshot ~version:2 () in
  invalid (observed ~blob:(Some (lookup_blob wrong)) (lookup_book wrong));
  List.iter (fun (a,b) -> invalid (observed ~blob (replace_lookup a b book)))
    ["blueprints/","../"; {|"perf_radius":"high",|},""; {|"pin":|},{|"unknown":|}];
  let legacy = lookup_ok (observed ~quest:"code" ~blob:None legacy_book) in
  assert_equal Blueprint.Unpinned (Option.get legacy.book).binding

let case_wrong_book _ =
  let bytes = lookup_snapshot () in
  let book = lookup_book bytes and blob = Some (lookup_blob bytes) in
  let invalid = refused "E_INVALID_SPEC" in
  invalid (observed ~quest:"elsewhere" ~blob book);
  invalid (observed ~blob (replace_lookup {|"quest":|} {|"home_repo":"elsewhere","quest":|} book));
  invalid (observed ~context:(replace_lookup {|"host"|} {|"other"|} raw_context) ~blob book);
  invalid (observed ~manifest:"{}" ~blob book)

let git_ok bytes = `Ok (0, bytes, "ignored diagnostic")
let tree_record mode oid path bytes =
  Printf.sprintf "%s blob %s %7d\t%s\000" mode oid (String.length bytes) path

let case_read_git_plan _ =
  let cwd = "/caller/sub" and root = "/caller " in
  let snapshot = lookup_snapshot () ^ "\n" in
  let files = ["backpack.json", raw_manifest; "context.json", raw_context;
               "docs/quests/queue/quest.json", lookup_book snapshot;
               (lookup_blob snapshot).repo_path, snapshot] in
  let plan = [(cwd, ["rev-parse";"--show-toplevel"], root ^ "\n");
              (root, ["rev-parse";"--verify";"HEAD^{commit}"], lookup_commit ^ "\n")]
    @ (files |> List.mapi (fun i (path,bytes) ->
        let oid = String.make 40 (Char.chr (49+i)) in
        [root, ["ls-tree";"-z";"-l";lookup_commit;"--";path], tree_record "100644" oid path bytes;
         root, ["cat-file";"blob";oid], bytes]) |> List.concat) in
  let ambient = ["GIT_DIR";"GIT_WORK_TREE";"GIT_COMMON_DIR";"GIT_INDEX_FILE";
                 "GIT_OBJECT_DIRECTORY";"GIT_ALTERNATE_OBJECT_DIRECTORIES";
                 "GIT_TRACE";"GIT_TRACE_PACKET";"GIT_TRACE2";"GIT_TRACE2_EVENT"] in
  let env = List.map (fun k -> k ^ "=/host/trace") ambient |> Array.of_list in
  let pending = ref plan in
  let run ~overrides ~unset_keys ~stderr_mode ~cap_mode ~timeout_s argv =
    assert_equal `Separate stderr_mode;
    assert_bool "bounded" (timeout_s > 0. && match cap_mode with `Abort n -> n > 0);
    List.iter (fun pair -> assert_bool (fst pair) (List.mem pair overrides))
      ["GIT_NO_REPLACE_OBJECTS","1";"GIT_NO_LAZY_FETCH","1";"GIT_OPTIONAL_LOCKS","0";
       "GIT_TRACE2","0";"GIT_TRACE2_EVENT","0";"GIT_TRACE2_PERF","0"];
    List.iter (fun k -> assert_bool k (List.mem k unset_keys)) ambient;
    match !pending with
    | [] -> assert_failure "extra Git invocation"
    | (dir,args,bytes)::rest ->
        pending := rest;
        assert_equal ("git"::"--no-lazy-fetch"::"-C"::dir::args) argv;
        git_ok bytes in
  let host = lookup_ok (Code_lookup_io.load ~env ~run ~cwd (Cli.Quest "queue")) in
  assert_equal [] !pending;
  assert_equal lookup_commit host.commit;
  assert_equal (observed ~blob:(Some (lookup_blob snapshot)) (lookup_book snapshot)) (Ok host)

let read_fixture entry outcome =
  let run ~overrides:_ ~unset_keys:_ ~stderr_mode:_ ~cap_mode:_ ~timeout_s:_ = function
    | _::_::_::_::"ls-tree"::_ -> entry
    | _::_::_::_::"cat-file"::_ -> outcome
    | _ -> assert_failure "unexpected Git invocation" in
  Code_lookup_io.read_blob ~env:[||] ~run ~root:"/host" ~commit:lookup_commit "context.json"

let fixture_entry mode bytes = tree_record mode (String.make 40 'a') "context.json" bytes

let case_raw_blob_bytes _ =
  let bytes = "  value\000\r\n\n" in
  let b = lookup_ok (read_fixture (git_ok (fixture_entry "100755" bytes)) (git_ok bytes)) in
  assert_equal bytes b.bytes;
  assert_equal "100755" b.mode

let case_incomplete_git_reads _ =
  let bytes = raw_context in
  let entry = fixture_entry "100644" bytes in
  let reject = refused "E_INVALID_SPEC" in
  List.iter (fun outcome ->
    reject (read_fixture outcome (git_ok bytes));
    reject (read_fixture (git_ok entry) outcome))
    [`Timeout;`Overflow 10;`Ok (128,bytes,"missing");`Io_err "failed"];
  List.iter (fun raw -> reject (read_fixture (git_ok raw) (git_ok bytes)))
    ["";fixture_entry "120000" bytes;String.sub entry 0 (String.length entry - 1);entry ^ entry];
  reject (read_fixture (git_ok (fixture_entry "100644" (bytes ^ "\n"))) (git_ok bytes))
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

(* ---------- Migrated test/g.sh CLI/SQLite/FSM matrices via Bp3_cli (0 forks) ---------- *)

let rec g_mkdir_p p =
  if p = "" || p = "/" || p = "." || (try Sys.is_directory p with Sys_error _ -> false) then ()
  else begin
    g_mkdir_p (Filename.dirname p);
    try Unix.mkdir p 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let rec g_rm_rf p =
  if not (Sys.file_exists p) then ()
  else
    let is_d = try (Unix.lstat p).Unix.st_kind = Unix.S_DIR with Unix.Unix_error _ -> false in
    if is_d then begin
      (try Array.iter (fun n -> g_rm_rf (Filename.concat p n)) (Sys.readdir p) with Sys_error _ -> ());
      (try Unix.rmdir p with Unix.Unix_error _ -> ())
    end else
      (try Unix.unlink p with Unix.Unix_error _ -> ())

let g_write p s =
  g_mkdir_p (Filename.dirname p);
  let oc = open_out_bin p in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () -> output_string oc s)

let g_with_tmp prefix f =
  let d = Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "%s-%d-%d" prefix (Unix.getpid ()) (Random.int 1_000_000)) in
  g_mkdir_p d;
  Fun.protect ~finally:(fun () -> g_rm_rf d) (fun () -> f d)

let g_mk_stub_repo ?(self = false) dir =
  g_mkdir_p (Filename.concat dir ".git/objects");
  g_write (Filename.concat dir ".git/HEAD") "ref: refs/heads/master\n";
  g_write (Filename.concat dir "plans/default.yaml")
    "goal_type: default\nmax_cycles: 1\ngrade:\n  required: true\nland: auto\n";
  g_write (Filename.concat dir "plans/direct.yaml")
    "goal_type: direct\nmax_cycles: 1\ngrade:\n  required: false\nland: auto\n";
  if self then begin
    g_mkdir_p (Filename.concat dir "src/quest");
    g_write (Filename.concat dir "src/quest/main.ml") "(* stub *)\n";
    g_write (Filename.concat dir "bin/bp3") "#!/bin/sh\n"
  end

let g_err_code s =
  Yojson.Safe.Util.(Yojson.Safe.from_string s |> member "error" |> member "code" |> to_string)

let g_exec_sql db_path sql =
  let db = Sqlite3.db_open db_path in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db)) (fun () ->
      match Sqlite3.exec db sql with
      | Sqlite3.Rc.OK -> ()
      | rc -> assert_failure ("sqlite exec failed: " ^ Sqlite3.Rc.to_string rc ^ " for " ^ sql))

let case_bp3_cli_g_crud_identity_compat_kinds_and_explore _ =
  g_with_tmp "bp3-g-unit1" (fun work ->
      let repo = Filename.concat work "repo" in
      let db = Filename.concat work "bp3.sqlite" in
      g_mk_stub_repo repo;
      let run ?(extra = []) argv =
        Bp3_cli.run_captured ~cwd:repo
          ~env:(extra @ [ ("BP3_ROOT", repo); ("BP3_DB", db); ("BP3_HARNESS", "muse-code"); ("BP3_MODEL", "test-model") ])
          argv in
      (* CRUD & aliases + W_NO_REPO_CONFIG before backpack.json *)
      let r1 = run [ "q"; "c"; "demo" ] in
      assert_equal 0 r1.exit_code;
      assert_equal "proposed" Yojson.Safe.Util.(Yojson.Safe.from_string r1.stdout |> member "state" |> to_string);
      assert_equal 0 (run [ "q"; "create"; "demo2" ]).exit_code;
      let r_all = run [ "q"; "r" ] in
      assert_equal 0 r_all.exit_code;
      assert_bool "W_NO_REPO_CONFIG when backpack.json absent" (Util.contains_sub r_all.stdout "W_NO_REPO_CONFIG");
      g_write (Filename.concat repo "backpack.json") {|{"version":1,"repo":"g-fx","lifecycle":"alpha","execution":{"gate":"true"}}|};
      assert_bool "W_NO_REPO_CONFIG clears with backpack.json" (not (Util.contains_sub (run [ "q"; "r" ]).stdout "W_NO_REPO_CONFIG"));
      assert_equal 0 (run [ "q"; "demo"; "c"; "parser-fix" ]).exit_code;
      assert_equal 0 (run [ "q"; "demo"; "create"; "parser-fix2" ]).exit_code;
      assert_equal 0 (run [ "q"; "demo"; "r"; "parser-fix" ]).exit_code;
      assert_equal 0 (run [ "q"; "demo"; "read"; "parser-fix" ]).exit_code;
      assert_equal 0 (run [ "q"; "demo"; "n"; "parser-fix"; "r" ]).exit_code;
      assert_equal 0 (run [ "q"; "demo"; "n"; "parser-fix" ]).exit_code;
      (* Retired doors refuse E_USAGE / non-zero *)
      assert_bool "retired g door" ((run [ "g"; "demo"; "r"; "parser-fix" ]).exit_code <> 0);
      assert_bool "retired quest door" ((run [ "quest"; "demo"; "r"; "parser-fix" ]).exit_code <> 0);
      List.iter (fun args ->
          let r = run args in
          assert_equal 2 r.exit_code;
          assert_equal ~printer:Fun.id "E_USAGE" (g_err_code r.stdout))
        [ [ "n"; "r" ]; [ "e"; "handoff"; "--commit"; "HEAD"; "--reason"; "x" ];
          [ "harness"; "supervisor"; "demo" ] ];
      (* Strict argv + illegal edge *)
      List.iter (fun args ->
          let r = run args in
          assert_equal 2 r.exit_code;
          assert_equal ~printer:Fun.id "E_USAGE" (g_err_code r.stdout))
        [ [ "q"; "demo"; "u"; "parser-fix"; "handoff"; "--commit"; "abc"; "--reason"; "x"; "--reason"; "y" ];
          [ "q"; "demo"; "u"; "parser-fix"; "handoff"; "--commit"; "abc"; "--reason"; "x"; "--bogus"; "y" ];
          [ "q"; "demo"; "u"; "parser-fix"; "handoff"; "extra"; "--commit"; "abc"; "--reason"; "x" ];
          [ "q"; "demo"; "u"; "parser-fix"; "verify"; "--verdict"; "pass"; "--reason"; "retired" ];
          [ "q"; "demo"; "c"; "brief" ];
          [ "q"; "c"; "approve" ];
          [ "q"; "demo"; "c"; "approve" ] ];
      let r_ill = run [ "q"; "demo"; "u"; "parser-fix"; "land"; "--reason"; "early" ] in
      assert_equal 1 r_ill.exit_code;
      assert_equal ~printer:Fun.id "E_ILLEGAL_EDGE" (g_err_code r_ill.stdout);
      let r_br_todo = run [ "q"; "demo"; "n"; "parser-fix"; "brief" ] in
      assert_equal 1 r_br_todo.exit_code;
      assert_equal ~printer:Fun.id "E_NOT_HANDED_OFF" (g_err_code r_br_todo.stdout);
      (* Identity + BP3_RUN_ID *)
      let r_id = run ~extra:[ ("BP3_HARNESS", ""); ("BP3_MODEL", "") ] [ "q"; "demo"; "c"; "id-node" ] in
      assert_equal 0 r_id.exit_code;
      assert_bool "W_IDENTITY_UNKNOWN" (Util.contains_sub r_id.stdout "W_IDENTITY_UNKNOWN");
      let r_bad_h = run ~extra:[ ("BP3_HARNESS", "bogus") ] [ "q"; "demo"; "r"; "parser-fix" ] in
      assert_equal 2 r_bad_h.exit_code;
      assert_equal ~printer:Fun.id "E_IDENTITY" (g_err_code r_bad_h.stdout);
      List.iter (fun h ->
          assert_equal 0 (run ~extra:[ ("BP3_HARNESS", h) ] [ "q"; "demo"; "r"; "parser-fix" ]).exit_code)
        [ "agy"; "claude"; "pi" ];
      let r_rid = run ~extra:[ ("BP3_RUN_ID", "run-42") ] [ "q"; "c"; "runq" ] in
      assert_equal 0 r_rid.exit_code;
      assert_equal "run-42" Yojson.Safe.Util.(Yojson.Safe.from_string r_rid.stdout |> member "run_id" |> to_string);
      let r_norid = run ~extra:[ ("BP3_RUN_ID", "") ] [ "q"; "runq"; "c"; "rid-unset" ] in
      assert_equal `Null Yojson.Safe.Util.(Yojson.Safe.from_string r_norid.stdout |> member "run_id");
      (* Delete spellings + quest cancel in SQLite *)
      assert_equal 0 (run [ "q"; "demo"; "c"; "scratch-n" ]).exit_code;
      assert_equal "deleted" Yojson.Safe.Util.(Yojson.Safe.from_string (run [ "q"; "demo"; "d"; "scratch-n"; "--reason"; "drop" ]).stdout |> member "state" |> to_string);
      assert_equal 0 (run [ "q"; "d"; "demo2"; "--reason"; "superseded" ]).exit_code;
      assert_equal ~printer:Fun.id "E_ILLEGAL_EDGE" (g_err_code (run [ "q"; "d"; "demo2"; "--reason"; "again" ]).stdout);
      (* Compat frozen pre-rename ledger rows fold cleanly; old verbs refuse E_USAGE *)
      assert_equal 0 (run [ "q"; "demo"; "c"; "compat-node" ]).exit_code;
      g_exec_sql db
        "INSERT INTO ledger_events(repo_id,quest,node,seq,ts,edge,from_st,to_st,cycle,commit_sha,verdict,reason,harness,model,decider,bp3_version,run_id,checkpoint,extra_json)
         SELECT repo_id,'demo','compat-node',2,'2026-01-01T00:00:00Z','submit','todo','submitted',1,'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',NULL,'frozen','t','t','agent','0.2.0','',NULL,'{}' FROM nodes WHERE quest='demo' AND node='compat-node';
         INSERT INTO ledger_events(repo_id,quest,node,seq,ts,edge,from_st,to_st,cycle,commit_sha,verdict,reason,harness,model,decider,bp3_version,run_id,checkpoint,extra_json)
         SELECT repo_id,'demo','compat-node',3,'2026-01-01T00:01:00Z','review','submitted','submitted',1,'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa','ship','frozen','t','t','agent','0.2.0','',NULL,'{}' FROM nodes WHERE quest='demo' AND node='compat-node';
         INSERT INTO ledger_events(repo_id,quest,node,seq,ts,edge,from_st,to_st,cycle,commit_sha,verdict,reason,harness,model,decider,bp3_version,run_id,checkpoint,extra_json)
         SELECT repo_id,'demo','compat-node',4,'2026-01-01T00:02:00Z','check','submitted','approved',1,'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa','pass','frozen','t','t','agent','0.2.0','',NULL,'{}' FROM nodes WHERE quest='demo' AND node='compat-node';
         UPDATE nodes SET seq=4 WHERE quest='demo' AND node='compat-node';";
      assert_equal "approved" Yojson.Safe.Util.(Yojson.Safe.from_string (run [ "q"; "demo"; "r"; "compat-node" ]).stdout |> member "state" |> to_string);
      List.iter (fun old ->
          let r = run [ "q"; "demo"; "u"; "compat-node"; old; "--reason"; "old" ] in
          assert_equal 2 r.exit_code;
          assert_equal ~printer:Fun.id "E_USAGE" (g_err_code r.stdout))
        [ "submit"; "review"; "check" ];
      (* Node kinds + human-gate / human-actor / explore / decider scoping *)
      assert_equal 0 (run [ "q"; "c"; "kinds-demo" ]).exit_code;
      assert_equal 2 (run [ "q"; "kinds-demo"; "c"; "kbad"; "--kind"; "bogus" ]).exit_code;
      assert_equal 0 (run [ "q"; "kinds-demo"; "c"; "kg1"; "--kind"; "human-gate" ]).exit_code;
      assert_equal 0 (run [ "q"; "kinds-demo"; "c"; "kg2"; "--kind"; "human-gate" ]).exit_code;
      assert_equal 0 (run [ "q"; "kinds-demo"; "c"; "ka1"; "--kind"; "human-actor" ]).exit_code;
      assert_equal ~printer:Fun.id "E_HUMAN_REQUIRED" (g_err_code (run [ "q"; "kinds-demo"; "n"; "kg1"; "e"; "approve"; "--reason"; "no" ]).stdout);
      assert_equal 0 (run ~extra:[ ("BP3_DECIDER", "human") ] [ "q"; "kinds-demo"; "n"; "kg1"; "e"; "approve"; "--reason"; "pick B" ]).exit_code;
      assert_equal 0 (run ~extra:[ ("BP3_DECIDER", "human-approved-llm-yolo") ] [ "q"; "kinds-demo"; "n"; "kg2"; "e"; "approve"; "--reason"; "reversible" ]).exit_code;
      assert_bool "yolo_approvals" (Util.contains_sub (run [ "q"; "r"; "kinds-demo" ]).stdout "human-approved-llm-yolo");
      assert_equal ~printer:Fun.id "E_HUMAN_REQUIRED" (g_err_code (run ~extra:[ ("BP3_DECIDER", "human-approved-llm-yolo") ] [ "q"; "kinds-demo"; "n"; "ka1"; "e"; "approve"; "--reason"; "yolo" ]).stdout);
      assert_equal 0 (run ~extra:[ ("BP3_DECIDER", "human-lgtm-from-llm-session") ] [ "q"; "kinds-demo"; "n"; "ka1"; "e"; "approve"; "--reason"; "owner ok" ]).exit_code;
      assert_bool "distinct lgtm decider" (Util.contains_sub (run [ "q"; "kinds-demo"; "n"; "ka1"; "r" ]).stdout "human-lgtm-from-llm-session");
      (* Blocked resume & delete reject yolo and human-lgtm-from-llm-session *)
      assert_equal 0 (run [ "q"; "kinds-demo"; "c"; "kblk" ]).exit_code;
      assert_equal 0 (run [ "q"; "kinds-demo"; "n"; "kblk"; "e"; "block"; "--reason"; "stuck" ]).exit_code;
      List.iter (fun dec ->
          assert_equal ~printer:Fun.id "E_HUMAN_REQUIRED"
            (g_err_code (run ~extra:[ ("BP3_DECIDER", dec) ] [ "q"; "kinds-demo"; "n"; "kblk"; "e"; "resume"; "--reason"; "try" ]).stdout))
        [ "human-approved-llm-yolo"; "human-lgtm-from-llm-session" ];
      assert_equal ~printer:Fun.id "E_HUMAN_REQUIRED"
        (g_err_code (run ~extra:[ ("BP3_DECIDER", "human-lgtm-from-llm-session") ] [ "q"; "kinds-demo"; "d"; "kblk"; "--reason"; "try" ]).stdout);
      (* Explore iterate & E_EXPLORE_BOUND *)
      assert_equal 2 (run [ "q"; "kinds-demo"; "c"; "ex-bad"; "--kind"; "explore" ]).exit_code;
      assert_equal 2 (run [ "q"; "kinds-demo"; "c"; "ex-bad2"; "--kind"; "explore"; "--target"; "x"; "--max-iterations"; "0" ]).exit_code;
      assert_equal 0 (run [ "q"; "kinds-demo"; "c"; "ex1"; "--kind"; "explore"; "--target"; "fast"; "--max-iterations"; "2" ]).exit_code;
      assert_equal ~printer:Fun.id "E_ILLEGAL_EDGE" (g_err_code (run [ "q"; "demo"; "n"; "parser-fix"; "e"; "iterate"; "--note"; "bad" ]).stdout);
      assert_equal 0 (run [ "q"; "kinds-demo"; "n"; "ex1"; "e"; "iterate"; "--note"; "r1" ]).exit_code;
      assert_equal 0 (run [ "q"; "kinds-demo"; "n"; "ex1"; "e"; "iterate"; "--note"; "r2" ]).exit_code;
      assert_equal ~printer:Fun.id "E_EXPLORE_BOUND" (g_err_code (run [ "q"; "kinds-demo"; "n"; "ex1"; "e"; "iterate"; "--note"; "r3" ]).stdout))

let case_bp3_cli_g_check_approve_icebox_version_fast_and_formats _ =
  g_with_tmp "bp3-g-unit2" (fun work ->
      let repo = Filename.concat work "repo" in
      let db = Filename.concat work "bp3.sqlite" in
      ignore (Grade_fixture.init_git_repo ~repo_name:"g-fx" ~gate:"true" repo);
      g_mkdir_p (Filename.concat repo "src/quest");
      g_mkdir_p (Filename.concat repo "bin");
      g_write (Filename.concat repo "src/quest/main.ml") "";
      g_write (Filename.concat repo "bin/bp3") "";
      ignore (Grade_fixture.git_commit_all repo "self markers");
      let run ?(extra = []) ?(cwd = repo) argv =
        Bp3_cli.run_captured ~cwd
          ~env:(extra @ [ ("BP3_ROOT", repo); ("BP3_DB", db); ("BP3_HARNESS", "muse-code"); ("BP3_MODEL", "test-model") ])
          argv in
      (* Atomic q c --file: cycle, mismatched slug, top-level nodes[], --scaffold, duplicate E_EXISTS *)
      let bad_cycle = Filename.concat work "bad-cycle.json" in
      g_write bad_cycle {|{"version":1,"quest":"bad-q","title":"Bad","tldr":"c","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"n1","title":"1","depends_on":["n2"],"intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}},{"id":"n2","title":"2","depends_on":["n1"],"intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
      assert_equal ~printer:Fun.id "E_INVALID_SPEC" (g_err_code (run [ "q"; "c"; "bad-q"; "--file"; bad_cycle ]).stdout);
      assert_equal ~printer:Fun.id "E_NOT_FOUND" (g_err_code (run [ "q"; "r"; "bad-q" ]).stdout);
      let top_nodes = Filename.concat work "top-nodes.json" in
      g_write top_nodes {|{"version":1,"quest":"leg","title":"L","tldr":"t","bump":"patch","lifecycle":"alpha","nodes":[{"id":"n1","title":"N1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}|} ;
      assert_equal ~printer:Fun.id "E_INVALID_SPEC" (g_err_code (run [ "q"; "c"; "--file"; top_nodes ]).stdout);
      let good_spec = Filename.concat repo "docs/quests/qc-demo/quest.json" in
      g_write good_spec {|{"version":1,"quest":"qc-demo","status":"proposed","date":"2026-12-18","title":"QC","tldr":"Valid quest book.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"preflight_research":{"mode":"waived","reason":"micro test"}},"nodes":[{"id":"node-qc-1-check","node":"qc.1","title":"qc-check","tldr":"Validate canonical quest check.","kind":"human-actor","lane":"micro","intent":"Run check.","output":"src/a.ml","acceptance":{"objective":"ok","prove_by":{"cmds":["make check"]},"done_when":"green"}}]}}|} ;
      ignore (Grade_fixture.git_commit_all repo "add qc-demo quest.json");
      assert_equal 2 (run [ "q"; "c"; "--file"; good_spec; "--scaffold" ]).exit_code;
      assert_equal ~printer:Fun.id "E_INVALID_SPEC" (g_err_code (run [ "q"; "c"; "wrong-slug"; "--file"; good_spec ]).stdout);
      assert_equal 0 (run [ "q"; "c"; "--file"; good_spec ]).exit_code;
      assert_equal ~printer:Fun.id "E_EXISTS" (g_err_code (run [ "q"; "c"; "--file"; good_spec ]).stdout);
      (* q check --file, digest, embedded_owner_signoff, rich-web-ui wireframe, cross-repo deps *)
      let broken_copy = Filename.concat repo "docs/quests/qc-demo/quest.red-ink.json" in
      g_write broken_copy {|{"version":1,"quest":"qc-demo","status":"proposed","date":"2026-12-18","title":"QC","tldr":"Broken.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"preflight_research":{"mode":"waived","reason":"micro test"}},"nodes":[{"id":"node-qc-1-check","node":"qc.1","title":"qc-check","tldr":"","kind":"code","lane":"micro","intent":"Run check.","output":"src/a.ml","acceptance":{"objective":"ok","prove_by":{"cmds":["make check"]},"done_when":"green"}}]}}|} ;
      assert_equal 2 (run [ "q"; "check"; "qc-demo"; "--file"; "/nonexistent/quest.json" ]).exit_code;
      assert_equal 2 (run [ "q"; "check"; "qc-demo"; "--file"; work ]).exit_code;
      assert_equal 2 (run [ "q"; "check"; "qc-demo"; "--commit"; "abc" ]).exit_code;
      assert_equal 2 (run [ "q"; "check"; "qc-demo"; "--file"; good_spec; "--file"; broken_copy ]).exit_code;
      let r_canon = run [ "q"; "check"; "qc-demo"; "--format"; "json" ] in
      assert_equal 0 r_canon.exit_code;
      let r_copy = run [ "q"; "check"; "qc-demo"; "--file"; broken_copy; "--format"; "json" ] in
      assert_equal 1 r_copy.exit_code;
      assert_bool "missing_node_tldr" (Util.contains_sub r_copy.stdout "chapter.missing_node_tldr");
      assert_bool "distinct digest"
        (Yojson.Safe.Util.(Yojson.Safe.from_string r_canon.stdout |> member "digest")
         <> Yojson.Safe.Util.(Yojson.Safe.from_string r_copy.stdout |> member "digest"));
      let signoff_copy = Filename.concat work "signoff.json" in
      g_write signoff_copy {|{"version":1,"quest":"qc-demo","status":"proposed","date":"2026-12-18","title":"SO","tldr":"Signoff.","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"preflight_research":{"mode":"waived","reason":"micro"}},"nodes":[{"id":"node-s-1","node":"s.1","title":"s-cap","tldr":"Capture after signoff.","kind":"code","lane":"micro","intent":"Before s.1, require owner agreement on retention.","output":"src/s.ml","acceptance":{"objective":"ok","prove_by":{"cmds":["make check"]},"done_when":"green"}}]}}|} ;
      let r_so = run [ "q"; "check"; "qc-demo"; "--file"; signoff_copy; "--format"; "json" ] in
      assert_equal 0 r_so.exit_code;
      assert_bool "embedded_owner_signoff" (Util.contains_sub r_so.stdout "chapter.embedded_owner_signoff");
      (* Compact bp3 q approve: 1 pending -> --show, --expect-seq drift E_STALE_WORLD, 2 pending E_CONFLICT, human-lgtm-from-llm-session *)
      let r_show = run [ "q"; "approve"; "--show" ] in
      assert_equal 0 r_show.exit_code;
      assert_equal "node-qc-1-check" Yojson.Safe.Util.(Yojson.Safe.from_string r_show.stdout |> member "node" |> to_string);
      assert_bool "approve --show table" (Util.contains_sub (run [ "q"; "approve"; "--show"; "--format"; "table" ]).stdout "node-qc-1-check");
      assert_equal 2 (run [ "q"; "r"; "--show" ]).exit_code;
      assert_equal 2 (run [ "q"; "qc-demo"; "n"; "node-qc-1-check"; "e"; "block"; "--expect-seq"; "1"; "--reason"; "bad" ]).exit_code;
      assert_equal ~printer:Fun.id "E_STALE_WORLD"
        (g_err_code (run ~extra:[ ("BP3_DECIDER", "human") ] [ "q"; "approve"; "--expect-seq"; "99"; "--reason"; "stale" ]).stdout);
      assert_equal 0 (run [ "q"; "c"; "g-adhoc" ]).exit_code;
      assert_equal 0 (run [ "q"; "g-adhoc"; "c"; "g-two"; "--kind"; "human-gate" ]).exit_code;
      let r_conf = run [ "q"; "approve"; "--show" ] in
      assert_equal 1 r_conf.exit_code;
      assert_equal ~printer:Fun.id "E_CONFLICT" (g_err_code r_conf.stdout);
      assert_equal 0 (run ~extra:[ ("BP3_DECIDER", "human-lgtm-from-llm-session") ]
        [ "q"; "approve"; "qc-demo"; "node-qc-1-check"; "--expect-seq"; "1"; "--reason"; "chat lgtm" ]).exit_code;
      assert_equal 0 (run ~extra:[ ("BP3_DECIDER", "human-lgtm-from-llm-session") ]
        [ "q"; "approve"; "--expect-seq"; "1"; "--reason"; "auto sole pending" ]).exit_code;
      assert_equal 2 (run [ "q"; "approve"; "--show" ]).exit_code;
      (* Icebox read/search/slug/table/list/refusal *)
      g_write (Filename.concat repo "docs/icebox/2026-01-01-alpha.json")
        {|{"version":1,"slug":"2026-01-01-alpha","date":"2026-01-01","status":"frozen","promoted":null,"title":"Alpha","context":"Mentions tables."}|};
      g_write (Filename.concat repo "docs/icebox/2026-01-02-broken.json") "{broken tables\n";
      assert_equal 2 Yojson.Safe.Util.(Yojson.Safe.from_string (run [ "q"; "icebox"; "r" ]).stdout |> member "entries" |> to_list |> List.length);
      assert_equal 1 Yojson.Safe.Util.(Yojson.Safe.from_string (run [ "q"; "icebox"; "r"; "alpha"; "TABLE" ]).stdout |> member "entries" |> to_list |> List.length);
      assert_bool "icebox table" (Util.contains_sub (run [ "q"; "icebox"; "r"; "--format"; "table" ]).stdout "2026-01-01-alpha");
      assert_bool "icebox list" (Util.contains_sub (run [ "q"; "icebox"; "r"; "--format=list" ]).stdout "2026-01-01-alpha");
      assert_equal 2 (run [ "q"; "icebox"; "r"; "2026-01-01-alpha"; "--format"; "list" ]).exit_code;
      assert_equal 2 (run [ "q"; "icebox"; "c"; "nope" ]).exit_code;
      (* --format=list / table / tree / dup refusal across doors *)
      assert_bool "q r --format=list" (Util.contains_sub (run [ "q"; "r"; "--format=list" ]).stdout "qc-demo");
      assert_bool "q r table" (Util.contains_sub (run [ "q"; "r"; "qc-demo"; "--format"; "table" ]).stdout "node-qc-1-check");
      assert_bool "q r tree" (Util.contains_sub (run [ "q"; "r"; "qc-demo"; "--format"; "tree" ]).stdout "node-qc-1-check");
      assert_bool "pass list" (Util.contains_sub (run [ "pass"; "list"; "--format=list" ]).stdout "entry:codebase-spirit");
      List.iter (fun args ->
          let r = run args in
          assert_equal 2 r.exit_code;
          assert_equal ~printer:Fun.id "E_USAGE" (g_err_code r.stdout))
        [ [ "q"; "r"; "qc-demo"; "--format"; "list" ];
          [ "q"; "r"; "--format=json"; "--format"; "table" ];
          [ "harness"; "desk"; "list"; "--format=json"; "--format"; "table" ];
          [ "pass"; "list"; "--format=json"; "--format"; "list" ] ];
      (* Version guard (99.0.0 -> E_VERSION_AHEAD on all write forms; reads warn; --fast skips warning) *)
      g_exec_sql db
        "INSERT INTO ledger_events(repo_id,quest,node,seq,ts,edge,from_st,to_st,cycle,commit_sha,verdict,reason,harness,model,decider,bp3_version,run_id,checkpoint,extra_json)
         SELECT repo_id,'g-adhoc','g-two',9,'2026-01-01T00:00:00Z','note','todo','todo',1,NULL,NULL,'v99','t','t','agent','99.0.0','',NULL,'{}' FROM nodes WHERE quest='g-adhoc' AND node='g-two';";
      List.iter (fun args ->
          let r = run args in
          assert_equal 1 r.exit_code;
          assert_equal ~printer:Fun.id "E_VERSION_AHEAD" (g_err_code r.stdout))
        [ [ "q"; "c"; "vf-new" ]; [ "q"; "g-adhoc"; "c"; "vf-n" ];
          [ "q"; "g-adhoc"; "n"; "g-two"; "e"; "block"; "--reason"; "x" ];
          [ "q"; "g-adhoc"; "dep"; "g-two"; "--depends-on"; ""; "--reason"; "x" ];
          [ "q"; "g-adhoc"; "d"; "g-two"; "--reason"; "x" ] ];
      assert_bool "read warns W_VERSION_AHEAD" (Util.contains_sub (run [ "q"; "r"; "g-adhoc" ]).stdout "W_VERSION_AHEAD");
      assert_bool "--fast skips W_VERSION_AHEAD" (not (Util.contains_sub (run [ "q"; "r"; "g-adhoc"; "--fast" ]).stdout "W_VERSION_AHEAD"));
      assert_bool "icebox --fast skips W_VERSION_AHEAD" (not (Util.contains_sub (run [ "q"; "icebox"; "r"; "--fast" ]).stdout "W_VERSION_AHEAD"));
      List.iter (fun args ->
          let r = run args in
          assert_equal 2 r.exit_code;
          assert_equal ~printer:Fun.id "E_USAGE" (g_err_code r.stdout))
        [ [ "q"; "c"; "fast-bad"; "--fast" ]; [ "q"; "d"; "qc-demo"; "--reason"; "x"; "--fast" ];
          [ "q"; "qc-demo"; "c"; "fn"; "--fast" ]; [ "q"; "qc-demo"; "approve"; "g-two"; "--reason"; "x"; "--fast" ] ];
      (* Help at every door including outside a git repo *)
      let nogit = Filename.concat work "nogit" in
      g_mkdir_p nogit;
      List.iter (fun args -> assert_equal 0 (run ~cwd:nogit ~extra:[ ("BP3_ROOT", "") ] args).exit_code)
        [ [ "q"; "-h" ]; [ "q"; "--help" ]; [ "q"; "c"; "-h" ]; [ "q"; "no-such"; "-h" ];
          [ "q"; "demo"; "u"; "-h" ]; [ "q"; "icebox"; "-h" ]; [ "q"; "approve"; "-h" ];
          [ "q"; "check"; "--help" ] ];
      (* rich-web-ui missing wireframe check *)
      let ui_repo = Filename.concat work "ui-repo" in
      g_mk_stub_repo ui_repo;
      g_write (Filename.concat ui_repo "backpack.json") {|{"version":1,"repo":"ui-repo","lifecycle":"alpha","domain":"rich-web-ui","execution":{"gate":"true"}}|};
      g_write (Filename.concat ui_repo "docs/quests/ui-miss/quest.json")
        {|{"version":1,"quest":"ui-miss","status":"proposed","title":"UI","tldr":"Missing.","bump":"minor","chapters":{"shape":{"problem":"p","goal":"g","demo":["d"],"success_picture":["s"],"preflight_research":{"mode":"waived","reason":"t"}},"scope":{"in":["a"],"out":["b"]},"contract":{"inputs":["i"],"outputs":["o"],"error_codes":["400"]},"design":{"summary":"s","layout":["web/"],"names":["pane"],"concepts":["vp"],"alternatives_considered":[{"option":"a","why_rejected":"b"}],"failure_modes":[{"scenario":"o","mitigation":"m"}],"diagrams":[]},"nodes":[{"id":"node-ui-1","title":"Ui","tldr":"Build pane.","kind":"code","lane":"standard","intent":"i","output":"web/App.svelte","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
      let r_ui = Bp3_cli.run_captured ~cwd:ui_repo ~env:[ ("BP3_ROOT", ui_repo); ("BP3_DB", db) ] [ "q"; "check"; "ui-miss"; "--chapter"; "design"; "--format"; "json" ] in
      assert_equal 1 r_ui.exit_code;
      assert_bool "missing_ui_wireframe" (Util.contains_sub r_ui.stdout "domain.missing_ui_wireframe"))

let case_q_create_binds_head_after_red_ink _ =
  g_with_tmp "bp3-t171" (fun work ->
      let repo = Filename.concat work "repo" in
      let db = Filename.concat work "bp3.sqlite" in
      let desks = Filename.concat work "desks" in
      ignore (Grade_fixture.init_git_repo ~repo_name:"t171-fx" ~gate:"true" repo);
      let run ?(extra = []) ?(cwd = repo) argv =
        Bp3_cli.run_captured ~cwd
          ~env:(extra @ [ ("BP3_ROOT", repo); ("BP3_DB", db); ("BP3_DESKS_DIR", desks);
                          ("BP3_HARNESS", "muse-code"); ("BP3_MODEL", "test-model") ])
          argv in
      let mk_spec quest tldr kind =
        Printf.sprintf
          {|{"version":1,"quest":%S,"status":"proposed","date":"2026-12-27","title":"T171","tldr":%S,"bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","demo":["$ bp3 q r"],"success_picture":["ok"],"preflight_research":{"mode":"full","summary":"Read old_file.ml.","files_read":["old_file.ml"],"sota_refs":[{"source":"https://example.com","takeaway":"t"}]}},"scope":{"in":["a"],"out":["b"]},"design":{"summary":"s","layout":["work.txt"],"names":["w.1"],"concepts":["c"],"alternatives_considered":[{"option":"a","why_rejected":"b"}]},"nodes":[{"id":"node-work-1-fix","node":"w.1","title":"fix","tldr":"Deliver work file cleanly.","kind":%S,"lane":"standard","depends_on":[],"intent":"i","output":"work.txt","acceptance":{"objective":"o","prove_by":{"cmds":["true"]},"done_when":"d"}}]}}|}
          quest tldr kind in
      (* Commit A: initial framing commit (quest_intro_commit) *)
      g_write (Filename.concat repo "old_file.ml") "let x = 1\n";
      let spec_path = Filename.concat repo "docs/quests/red-inked/quest.json" in
      g_write spec_path (mk_spec "red-inked" "Pre-red-ink framing." "code");
      let adhoc_path = Filename.concat repo "docs/quests/red-inked-adhoc/quest.json" in
      g_write adhoc_path (mk_spec "red-inked-adhoc" "Pre-red-ink direct." "direct");
      let commit_a = Grade_fixture.git_commit_all repo "frame quests" in
      (* Commit B (HEAD): /red-ink edits both Books and relocates old_file.ml *)
      g_write spec_path (mk_spec "red-inked" "Post-red-ink approved scope." "code");
      g_write adhoc_path (mk_spec "red-inked-adhoc" "Post-red-ink upgraded to code." "code");
      ignore (Grade_fixture.run_git repo [ "mv"; "old_file.ml"; "moved_file.ml" ]);
      let commit_b = Grade_fixture.git_commit_all repo "red-ink quests and move old_file.ml" in
      assert_bool "distinct commits" (commit_a <> commit_b);
      (* 1. q c --file without --base must bind HEAD (commit_b), not quest_intro_commit (commit_a) *)
      let r_create = run [ "q"; "c"; "--file"; spec_path ] in
      assert_equal ~printer:string_of_int 0 r_create.exit_code;
      (* Ticket #97 historical preflight_research.files_read still finds old_file.ml via quest_intro_commit *)
      let r_chk = run [ "q"; "check"; "red-inked"; "--format"; "json" ] in
      assert_equal ~printer:string_of_int 0 r_chk.exit_code;
      assert_equal 0 Yojson.Safe.Util.(Yojson.Safe.from_string r_chk.stdout |> member "counts" |> member "major" |> to_int);
      (* Candidate work commit on top of commit_b hands off + prepares grades cleanly *)
      g_write (Filename.concat repo "work.txt") "done\n";
      let commit_c = Grade_fixture.git_commit_all repo "feat: work.txt" in
      let r_ho = run [ "q"; "red-inked"; "n"; "node-work-1-fix"; "e"; "handoff";
                       "--commit"; commit_c; "--prepare-grades"; "--reason"; "c1" ] in
      assert_equal ~msg:("handoff failed: " ^ r_ho.stdout ^ r_ho.stderr) ~printer:string_of_int 0 r_ho.exit_code;
      let ho_json = Yojson.Safe.from_string r_ho.stdout in
      let basis = Yojson.Safe.Util.(ho_json |> member "grade_prep" |> member "binding" |> member "basis") in
      assert_equal ~printer:Fun.id commit_b Yojson.Safe.Util.(basis |> member "revision" |> to_string);
      assert_equal [] Yojson.Safe.Util.(basis |> member "differences" |> to_list);
      (* 2. Ad-hoc q c (no --file) after red-ink also binds HEAD (commit_c/current approved Book) *)
      assert_equal 0 (run [ "q"; "c"; "red-inked-adhoc" ]).exit_code;
      assert_equal 0 (run [ "q"; "red-inked-adhoc"; "c"; "node-work-1-fix"; "--kind"; "human-gate" ]).exit_code;
      let r_shadow = run ~extra:[ ("BP3_DECIDER", "human-approved-llm-yolo") ]
        [ "q"; "red-inked-adhoc"; "approve"; "node-work-1-fix"; "--reason"; "bypass" ] in
      assert_equal 1 r_shadow.exit_code;
      assert_equal ~printer:Fun.id "E_HUMAN_REQUIRED" (g_err_code r_shadow.stdout);
      (* 3. Explicit --base <commit_a> still pins commit_a (and fails unreviewed scope against commit_b disk file) *)
      let explicit_spec = Filename.concat repo "docs/quests/explicit-base/quest.json" in
      g_write explicit_spec (mk_spec "explicit-base" "Pre-red-ink." "code");
      let exp_a = Grade_fixture.git_commit_all repo "frame explicit-base" in
      g_write explicit_spec (mk_spec "explicit-base" "Post-red-ink." "code");
      ignore (Grade_fixture.git_commit_all repo "red-ink explicit-base");
      assert_equal 0 (run [ "q"; "c"; "--file"; explicit_spec; "--base"; exp_a ]).exit_code;
      g_write (Filename.concat repo "work2.txt") "done\n";
      let exp_c = Grade_fixture.git_commit_all repo "feat: work2.txt" in
      let r_exp = run [ "q"; "explicit-base"; "n"; "node-work-1-fix"; "e"; "handoff";
                        "--commit"; exp_c; "--prepare-grades"; "--reason"; "c1" ] in
      assert_equal 1 r_exp.exit_code;
      assert_equal ~printer:Fun.id "E_HUMAN_REQUIRED" (g_err_code r_exp.stdout))

let () =
  run_test_tt_main
    ("main" >::: [
       "case_q_create_binds_head_after_red_ink" >:: case_q_create_binds_head_after_red_ink;
       "case_read_git_plan" >:: case_read_git_plan;
       "case_raw_blob_bytes" >:: case_raw_blob_bytes;
       "case_incomplete_git_reads" >:: case_incomplete_git_reads;
       "case_lookup_relevance" >:: case_lookup_relevance;
       "case_show_outside" >:: case_show_outside;
       "case_advice_not_policy" >:: case_advice_not_policy;
       "case_binding_drift" >:: case_binding_drift;
       "case_exact_snapshot" >:: case_exact_snapshot;
       "case_wrong_book" >:: case_wrong_book;
       "case_scoped_checks" >:: case_scoped_checks;
       "case_missing_scope" >:: case_missing_scope;
       "case_code_argv" >:: case_code_argv;
       "case_code_refusals" >:: case_code_refusals;
       "case_code_kind" >:: case_code_kind;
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
       "case_bp3_cli_g_crud_identity_compat_kinds_and_explore" >:: case_bp3_cli_g_crud_identity_compat_kinds_and_explore;
       "case_bp3_cli_g_check_approve_icebox_version_fast_and_formats" >:: case_bp3_cli_g_check_approve_icebox_version_fast_and_formats;
     ])
