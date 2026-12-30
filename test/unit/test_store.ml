(* Store and scheduler units (test-pyramid unit.3): the ledger fold,
   ledger lines, legal edges, slugs, versions, waves, dates, icebox,
   plan knobs, the longest-copy rule, and the frozen samples. No git,
   no process, no clock (the clock is pinned where a function reads
   it). case_ = named example, law_ = QCheck property, char_ = today's
   behavior pinned without blessing it.
   Not here, by decision (each needs git or the filesystem, so it
   stays at the fixture tier):
   - fold_node, fold_quest: read the ledger through ledger_read (git
     show at a ref tip); their pure parts are fold_ledger and
     pick_longest, both tested here; g.sh / ready.sh exercise them.
   - dep_satisfied: folds every node of another quest from git;
     ready.sh's quest-level deps case pins it: handoff refused with
     E_DEPENDENCY while any dependency node is todo or approved,
     accepted once each is landed or deleted.
   - effective_knobs, quest_knobs: read plans/ files from the repo
     root; their pure part is plan_knobs_from_text, tested here. *)
open OUnit2
open Gen

let fold t = let (s, _, _) = Store.fold_ledger t in s

let verdict_code f =
  match f () with
  | _ -> "no verdict"
  | exception Gitx.Verdict (_, j) ->
      Yojson.Safe.Util.(j |> member "error" |> member "code" |> to_string)

(* ---------- fold ---------- *)

let case_fold_walks_create_handoff_grade_land_one_prefix_at_a_time _ =
  let lines = [ edge "create" "" "todo";
                edge ~commit:"c1" "handoff" "todo" "handed_off";
                edge ~verdict:"ship" ~verify:"pass" "grade" "handed_off" "approved";
                edge "land" "approved" "landed" ] in
  let want = [ ("todo", false, false, None); ("handed_off", false, false, Some "c1");
               ("approved", true, true, Some "c1"); ("landed", true, true, Some "c1") ] in
  List.iteri (fun i (st, g, v, b) ->
      let s = fold (text (List.filteri (fun k _ -> k <= i) lines)) in
      let at = Printf.sprintf "prefix %d" (i + 1) in
      assert_equal ~printer:Fun.id ~msg:(at ^ " state") st s.Store.st;
      assert_equal ~msg:(at ^ " grade_ok") g s.Store.grade_ok;
      assert_equal ~msg:(at ^ " verify_ok") v s.Store.verify_ok;
      assert_equal ~msg:(at ^ " bound") b s.Store.bound) want

let case_fold_reads_a_legacy_submitted_line_as_handed_off _ =
  let s = fold (text [ edge "create" "" "todo"; edge ~commit:"c1" "submit" "todo" "submitted" ]) in
  assert_equal ~printer:Fun.id "handed_off" s.Store.st

let case_fold_maps_legacy_review_and_check_edges_to_grade_and_verify _ =
  let s = fold (text [ edge ~commit:"c1" "submit" "todo" "submitted";
                       edge ~verdict:"ship" "review" "submitted" "submitted";
                       edge ~verdict:"pass" "check" "submitted" "approved" ]) in
  assert_bool "review ship counts as grade" s.Store.grade_ok;
  assert_bool "check pass counts as verify" s.Store.verify_ok

let case_fold_resets_both_verdicts_on_a_new_handoff _ =
  let s = fold (text [ edge ~commit:"c1" "handoff" "todo" "handed_off";
                       edge ~verdict:"ship" ~verify:"pass" "grade" "handed_off" "approved";
                       edge ~cycle:2 ~commit:"c2" "handoff" "approved" "handed_off" ]) in
  assert_bool "grade reset" (not s.Store.grade_ok);
  assert_bool "verify reset" (not s.Store.verify_ok);
  assert_equal (Some "c2") s.Store.bound

let case_fold_clears_the_bound_commit_and_both_verdicts_on_resume _ =
  (* approved first, so both verdicts are set when the block lands *)
  let lines = [ edge ~commit:"c1" "handoff" "todo" "handed_off";
                edge ~verdict:"ship" ~verify:"pass" "grade" "handed_off" "approved";
                edge ~reason:"owner pause" "block" "approved" "blocked" ] in
  let before = fold (text lines) in
  assert_bool "verdicts still set while blocked" (before.Store.grade_ok && before.Store.verify_ok);
  let s = fold (text (lines @ [ edge ~cycle:2 "resume" "blocked" "todo" ])) in
  assert_bool "grade cleared on resume" (not s.Store.grade_ok);
  assert_bool "verify cleared on resume" (not s.Store.verify_ok);
  assert_equal None s.Store.bound;
  assert_bool "has_bound cleared" (not s.Store.has_bound);
  assert_equal 2 s.Store.cycle;
  assert_equal (Some "c1") s.Store.last_commit

let case_fold_clears_both_verdicts_on_needs_fix_even_with_a_passing_verify _ =
  let s = fold (text [ edge ~commit:"c1" "handoff" "todo" "handed_off";
                       edge ~cycle:2 ~verdict:"needs_fix" ~verify:"pass" "grade" "handed_off" "todo" ]) in
  assert_bool "grade not ok" (not s.Store.grade_ok);
  assert_bool "verify not ok" (not s.Store.verify_ok)

let case_fold_lets_a_failed_verify_edge_void_an_earlier_ship _ =
  let s = fold (text [ edge ~commit:"c1" "handoff" "todo" "handed_off";
                       edge ~verdict:"ship" "grade" "handed_off" "handed_off";
                       edge ~verdict:"fail" "verify" "handed_off" "handed_off" ]) in
  assert_bool "ship voided" (not s.Store.grade_ok);
  assert_bool "verify not ok" (not s.Store.verify_ok)

let case_fold_captures_reason_checkpoint_and_since_on_blocked _ =
  let s = fold (text [ edge ~reason:"owed: pick a budget" ~checkpoint:"cp1" ~ts:"2026-11-19T01:02:03Z"
                         "block" "todo" "blocked" ]) in
  assert_equal ~printer:Fun.id "owed: pick a budget" s.Store.blocked_reason;
  assert_equal (Some "cp1") s.Store.blocked_checkpoint;
  assert_equal ~printer:Fun.id "2026-11-19T01:02:03Z" s.Store.blocked_since

let case_fold_resets_both_verdicts_on_a_legacy_submit_like_a_handoff _ =
  let s = fold (text [ edge ~commit:"c1" "handoff" "todo" "handed_off";
                       edge ~verdict:"ship" ~verify:"pass" "grade" "handed_off" "approved";
                       edge ~cycle:2 ~commit:"c2" "submit" "approved" "submitted" ]) in
  assert_bool "a legacy submit resets grade" (not s.Store.grade_ok);
  assert_bool "a legacy submit resets verify" (not s.Store.verify_ok);
  assert_equal ~printer:Fun.id "handed_off" s.Store.st

let case_fold_clears_both_verdicts_on_a_ship_cast_whose_verify_failed _ =
  let s = fold (text [ edge ~commit:"c1" "handoff" "todo" "handed_off";
                       edge ~verdict:"ship" ~verify:"fail" "grade" "handed_off" "handed_off" ]) in
  assert_bool "grade not ok" (not s.Store.grade_ok);
  assert_bool "verify not ok" (not s.Store.verify_ok)

let case_fold_reads_plan_types_from_pre_rename_create_keys _ =
  let (s, qt, _) = Store.fold_ledger (text [ line [ jstr "edge" "create"; jstr "to" "todo";
                                                     jstr "exp_type" "spike"; jstr "graph_type" "direct" ] ]) in
  assert_equal ~printer:Fun.id "spike" s.Store.node_type;
  assert_equal ~printer:Fun.id "direct" qt;
  let (s, qt, _) = Store.fold_ledger (text [ line [ jstr "edge" "create"; jstr "to" "todo";
                                                     jstr "node_type" "n"; jstr "exp_type" "old";
                                                     jstr "goal_type" "g"; jstr "graph_type" "old" ] ]) in
  assert_equal ~printer:Fun.id "n" s.Store.node_type;
  assert_equal ~printer:Fun.id "g" qt;
  let (s, _, _) = Store.fold_ledger (text [ line [ jstr "edge" "create"; jstr "to" "todo"; jstr "goal_type" "g2" ] ]) in
  assert_equal ~msg:"no node key: node_type falls back to the quest type" ~printer:Fun.id "g2" s.Store.node_type

let case_fold_reads_depends_on_with_legacy_exp_ids_as_node_ids _ =
  let (_, _, deps) = Store.fold_ledger (text [ edge ~deps:[ "exp-1-a"; "node-2-b" ] "create" "" "todo" ]) in
  assert_equal ~printer:(String.concat ",") [ "node-1-a"; "node-2-b" ] deps;
  let (_, _, deps) = Store.fold_ledger (text [ edge ~deps:[ "node-1-a" ] "create" "" "todo";
                                              edge ~deps:[ "node-3-c" ] "dep" "todo" "todo" ]) in
  assert_equal ~printer:(String.concat ",") [ "node-3-c" ] deps

let char_fold_moves_state_on_an_unknown_edge_that_carries_a_to_field _ =
  let s = fold (text [ edge "create" "" "todo"; edge "teleport" "todo" "landed" ]) in
  assert_equal ~printer:Fun.id "landed" s.Store.st

let char_fold_keeps_the_previous_cycle_when_cycle_is_not_an_int _ =
  let s = fold (text [ edge ~cycle:3 "create" "" "todo";
                       line [ jstr "edge" "handoff"; jstr "to" "handed_off"; jstr "cycle" "seven" ] ]) in
  assert_equal 3 s.Store.cycle

let char_fold_takes_the_cycle_from_an_event_line_that_carries_one _ =
  let s = fold (text [ edge ~cycle:2 "create" "" "todo";
                       line [ jstr "event" "usage_recorded"; jint "cycle" 5 ] ]) in
  assert_equal ~printer:string_of_int 5 s.Store.cycle;
  assert_equal ~printer:Fun.id "todo" s.Store.st

let char_fold_refuses_a_malformed_json_line_with_E_INVALID_PLAN _ =
  assert_equal ~printer:Fun.id "E_INVALID_PLAN"
    (verdict_code (fun () -> fold (text [ edge "create" "" "todo"; "{\"edge\": \"handoff\"" ])))

(* Every field but the cycle: event lines may carry a cycle (see the char_ above). *)
let observable (s : Store.node_state) =
  (s.st, s.bound, s.has_bound, s.grade_ok, s.verify_ok, s.blocked_reason,
   s.blocked_checkpoint, s.blocked_since, s.last_commit, s.node_type)

(* Raw-text laws (the NODE's generator split): bad lines, not just
   well-formed ones. A non-JSON line spliced in anywhere must refuse
   the ledger: a truncated real line (a proper prefix of a JSON object
   is never valid JSON) or plain garbage such as a merge marker. *)
let garbage = [ "x"; "}"; "<<<<<<< HEAD"; "======="; "{\"edge\": "; "{,}"; "nul"; "'{}'" ]

let law_fold_refuses_a_ledger_with_any_non_json_line_with_E_INVALID_PLAN =
  QCheck2.Test.make ~count:200 ~name:"law_fold_refuses_a_ledger_with_any_non_json_line_with_E_INVALID_PLAN"
    ~print:(fun (b, i, p) -> text b ^ Printf.sprintf "--- bad line %d at %d" i p)
    QCheck2.Gen.(triple fsm_walk nat nat)
    (fun (base, i, p) ->
      let src = List.nth base (i mod List.length base) in
      let bad = if p mod 3 = 0 then List.nth garbage (p mod List.length garbage)
        else String.sub src 0 (1 + p mod (String.length src - 1)) in
      let at = i mod (List.length base + 1) in
      let lines = List.filteri (fun k _ -> k < at) base @ [ bad ] @ List.filteri (fun k _ -> k >= at) base in
      verdict_code (fun () -> fold (text lines)) = "E_INVALID_PLAN")

(* A field of the wrong type reads exactly as if it were absent. *)
let wrong_typed = [ ("edge", `Int 7); ("to", `List []); ("cycle", `String "seven");
                    ("commit", `Int 1); ("verdict", `Assoc []); ("verify_verdict", `Int 0);
                    ("reason", `Null); ("depends_on", `String "a") ]

let law_fold_reads_a_wrong_typed_field_as_if_it_were_absent =
  QCheck2.Test.make ~count:200 ~name:"law_fold_reads_a_wrong_typed_field_as_if_it_were_absent"
    ~print:(fun (b, picks) -> text b ^ "--- corrupt " ^ String.concat "," (List.map string_of_int picks))
    QCheck2.Gen.(pair fsm_walk (list_size (int_range 1 6) nat))
    (fun (base, picks) ->
      let rewrite f l = match Yojson.Safe.from_string l with
        | `Assoc fs -> Yojson.Safe.to_string (`Assoc (f fs)) | j -> Yojson.Safe.to_string j in
      let corrupt = ref base and absent = ref base in
      List.iter (fun p ->
          let i = p mod List.length base and (k, v) = List.nth wrong_typed (p mod List.length wrong_typed) in
          let on f = List.mapi (fun n l -> if n = i then rewrite f l else l) in
          corrupt := on (fun fs -> (k, v) :: List.remove_assoc k fs) !corrupt;
          absent := on (fun fs -> List.remove_assoc k fs) !absent) picks;
      let (a, qa, da) = Store.fold_ledger (text !corrupt) and (b, qb, db) = Store.fold_ledger (text !absent) in
      observable a = observable b && a.Store.cycle = b.Store.cycle && qa = qb && da = db)

let law_fold_ignores_event_lines_spliced_anywhere_in_a_ledger =
  QCheck2.Test.make ~count:200 ~name:"law_fold_ignores_event_lines_spliced_anywhere_in_a_ledger"
    ~print:(fun (b, e, _) -> text b ^ "--- events ---\n" ^ text e)
    QCheck2.Gen.(triple fsm_walk (list_size (int_range 1 4) event_line) (list_size (return 4) nat))
    (fun (base, events, pos) ->
      let pos = List.filteri (fun i _ -> i < List.length events) pos in
      let spliced = splice base events pos in
      let (a, qa, da) = Store.fold_ledger (text base) and (b, qb, db) = Store.fold_ledger (text spliced) in
      observable a = observable b && qa = qb && da = db)

(* ---------- ledger lines ---------- *)

let fixed_id run_id = { Store.harness = "muse-code"; model = "m-1"; decider = Store.Agent; decider_human = false; incomplete = false; run_id }

let decode l = Yojson.Safe.from_string l
let field j k = Yojson.Safe.Util.member k j

let case_ledger_line_writes_null_commit_and_verdict_when_absent _ =
  let l = Clock.with_fixed 1_795_000_000. (fun () ->
      Store.ledger_line ~edge:"create" ~from:"" ~to_:"todo" ~cycle:1 ~commit:None ~verdict:None
        ~reason:"c" ~id:(fixed_id None) ()) in
  let j = decode l in
  assert_equal `Null (field j "commit");
  assert_equal `Null (field j "verdict");
  assert_equal (`String "2026-11-18T11:06:40Z") (field j "ts");
  assert_equal `Null (field j "run_id")

(* Extra fields use keys the base line never writes. *)
let gen_extra =
  QCheck2.Gen.(list_size (int_range 0 3)
                 (pair (map (fun s -> "x_" ^ s) (string_size ~gen:(char_range 'a' 'z') (int_range 1 6)))
                       (string_size ~gen:printable (int_range 0 8))))

let gen_ledger_fields =
  let open QCheck2.Gen in
  let any_string = string_size ~gen:(char_range '\000' '\255') (int_range 0 30) in
  let pick xs = oneof [ oneof_list xs; any_string ] in
  pair (tup9 (pick [ "create"; "handoff"; "grade"; "verify"; "land"; "block"; "resume"; "" ])
    (pick [ "todo"; "handed_off"; "approved"; "blocked"; "landed" ])
    (pick [ "todo"; "handed_off"; "approved"; "blocked"; "landed" ])
    (int_range (-3) 1000)
    (option (oneof [ hex; return ""; any_string ]))
    (option (pick [ "ship"; "needs_fix"; "pass"; "fail" ]))
    any_string (pair any_string any_string) (option any_string)) (pair (option any_string) gen_extra)

let law_ledger_line_decodes_back_to_the_same_fields_it_encoded =
  QCheck2.Test.make ~count:300 ~name:"law_ledger_line_decodes_back_to_the_same_fields_it_encoded"
    gen_ledger_fields
    (fun ((e, from, to_, cycle, commit, verdict, reason, (harness, model), run_id), (checkpoint, extra)) ->
      let extra = List.sort_uniq (fun (a, _) (b, _) -> compare a b) extra in
      let id = { Store.harness; model; decider = Store.Agent; decider_human = false; incomplete = false; run_id } in
      let l = Clock.with_fixed 1_795_000_000. (fun () ->
          Store.ledger_line ~edge:e ~from ~to_ ~cycle ~commit ~verdict ~reason ~id ?checkpoint
            ~extra:(List.map (fun (k, v) -> (k, `String v)) extra) ()) in
      let j = decode l in
      let s k = match field j k with `String v -> Some v | _ -> None in
      not (String.contains l '\n')
      && s "edge" = Some e && s "from" = Some from && s "to" = Some to_
      && field j "cycle" = `Int cycle && s "commit" = commit && s "verdict" = verdict
      && s "reason" = Some reason && s "harness" = Some harness && s "model" = Some model
      && s "run_id" = run_id && s "checkpoint" = checkpoint && s "ts" = Some "2026-11-18T11:06:40Z"
      && List.for_all (fun (k, v) -> s k = Some v) extra
      && s "bp3_version" = Some Gitx.bp3_version)

(* ---------- legal edges, slugs, ids ---------- *)

let case_legal_edges_name_the_moves_each_state_allows _ =
  List.iter (fun (st, want) ->
      assert_equal ~msg:st ~printer:(String.concat ",") want (Store.legal_edges st))
    [ ("todo", [ "handoff"; "block"; "delete" ]);
      ("handed_off", [ "grade"; "block"; "delete" ]);
      ("approved", [ "land"; "block"; "delete" ]);
      ("blocked", [ "resume"; "delete" ]);
      ("landed", []); ("deleted", []); ("submitted", []) ]

let case_valid_slug_accepts_lowercase_kebab_and_refuses_everything_else _ =
  List.iter (fun (s, ok) -> assert_equal ~msg:(Printf.sprintf "%S" s) ok (Store.valid_slug s))
    [ ("a", true); ("0-day", true); ("2026-11-18-test-pyramid", true); ("a--b-", true);
      ("", false); ("-a", false); ("A", false); ("a_b", false); ("a.b", false); ("a b", false); ("é", false) ]

let case_check_slug_refuses_an_invalid_slug_with_E_USAGE _ =
  assert_equal ~printer:Fun.id "E_USAGE" (verdict_code (fun () -> Store.check_slug "Bad/Slug"));
  assert_equal ~printer:Fun.id "no verdict" (verdict_code (fun () -> Store.check_slug "good-slug"))

let case_check_creatable_refuses_a_reserved_door_slug_with_E_USAGE _ =
  assert_equal ~printer:Fun.id "E_USAGE" (verdict_code (fun () -> Store.check_creatable "warden"));
  assert_equal ~printer:Fun.id "no verdict" (verdict_code (fun () -> Store.check_creatable "wardens"))

let case_canon_node_id_maps_exp_ids_and_leaves_other_ids_alone _ =
  assert_equal ~printer:Fun.id "node-3-fsm" (Store.canon_node_id "exp-3-fsm");
  assert_equal ~printer:Fun.id "node-3-fsm" (Store.canon_node_id "node-3-fsm");
  assert_equal ~printer:Fun.id "e1" (Store.canon_node_id "e1");
  assert_equal ~printer:Fun.id "exp-repo:some-quest" (Store.canon_node_id "exp-repo:some-quest")

let law_canon_node_id_undoes_legacy_node_id_for_every_node_id =
  QCheck2.Test.make ~count:200 ~name:"law_canon_node_id_undoes_legacy_node_id_for_every_node_id" ~print:Fun.id
    QCheck2.Gen.(map (fun s -> "node-" ^ s) (string_size ~gen:slug_char (int_range 0 20)))
    (fun id -> Store.legacy_node_id id <> id && Store.canon_node_id (Store.legacy_node_id id) = id)

(* ---------- versions ---------- *)

let case_parse_version_reads_dotted_numbers_and_falls_back_to_zero _ =
  assert_equal [ 0; 2; 0 ] (Store.parse_version "0.2.0");
  assert_equal [ 1; 10 ] (Store.parse_version "1.10");
  assert_equal [ 0 ] (Store.parse_version "v1");
  assert_equal ~printer:string_of_int 1 (Store.version_major "1.4.2")

let case_version_cmp_orders_numerically_and_pads_missing_parts_with_zero _ =
  let c a b = Store.version_cmp (Store.parse_version a) (Store.parse_version b) in
  assert_bool "1.10 > 1.9" (c "1.10" "1.9" > 0);
  assert_equal 0 (c "1" "1.0.0");
  assert_bool "0.2.0 < 0.2.1" (c "0.2.0" "0.2.1" < 0)

let gen_version = QCheck2.Gen.(list_size (int_range 0 4) (int_range 0 3))
let pad n v = v @ List.init (max 0 (n - List.length v)) (fun _ -> 0)
let sign x = compare x 0

let law_version_cmp_agrees_with_numeric_order_after_zero_padding =
  QCheck2.Test.make ~count:500 ~name:"law_version_cmp_agrees_with_numeric_order_after_zero_padding"
    ~print:(fun (a, b) -> String.concat "." (List.map string_of_int a) ^ " vs " ^ String.concat "." (List.map string_of_int b))
    QCheck2.Gen.(pair gen_version gen_version)
    (fun (a, b) ->
      let n = max (List.length a) (List.length b) in
      sign (Store.version_cmp a b) = sign (compare (pad n a) (pad n b)))

let law_version_cmp_is_a_total_order =
  QCheck2.Test.make ~count:500 ~name:"law_version_cmp_is_a_total_order"
    QCheck2.Gen.(triple gen_version gen_version gen_version)
    (fun (a, b, c) ->
      let ( <=. ) x y = Store.version_cmp x y <= 0 in
      Store.version_cmp a a = 0
      && sign (Store.version_cmp a b) = - (sign (Store.version_cmp b a))
      && (not (a <=. b && b <=. c) || a <=. c))

(* ---------- schedule ---------- *)

let node id st deps = { Store.n_id = id; n_state = st; n_deps = deps }

(* A random DAG over every node state: node i depends only on
   lower-numbered nodes, so deps can be done (landed, deleted), still
   waiting (todo), or in flight (handed_off, approved, blocked). *)
let gen_dag =
  let open QCheck2.Gen in
  int_range 1 8 >>= fun n ->
  let id i = Printf.sprintf "n%d" i in
  let one i =
    map2 (fun st mask -> node (id i) st (List.filteri (fun j _ -> j < i && mask land (1 lsl j) <> 0) (List.init n id)))
      (oneof_list_weighted [ (6, "todo"); (2, "landed"); (1, "deleted"); (1, "handed_off");
                             (1, "approved"); (1, "blocked") ]) (int_bound 255) in
  flatten_list (List.init n one)

let print_dag ns =
  String.concat " " (List.map (fun n -> n.Store.n_id ^ ":" ^ n.Store.n_state ^ "<-[" ^ String.concat "," n.Store.n_deps ^ "]") ns)

(* A todo node can be scheduled iff each dep is done (landed or
   deleted) or is itself a todo node that can be scheduled; a dep in
   flight holds back it and everything behind it. *)
let law_sched_waves_place_every_dep_in_an_earlier_wave =
  QCheck2.Test.make ~count:500 ~name:"law_sched_waves_place_every_dep_in_an_earlier_wave"
    ~print:print_dag gen_dag
    (fun nodes ->
      let waves = Store.sched_waves nodes in
      let wave_of id = let rec go k = function [] -> None | w :: r -> if List.mem id w then Some k else go (k + 1) r in go 0 waves in
      let find id = List.find_opt (fun n -> n.Store.n_id = id) nodes in
      let is_done id = match find id with Some n -> n.Store.n_state = "landed" || n.Store.n_state = "deleted" | None -> false in
      let rec placeable id = match find id with
        | Some n when n.Store.n_state = "todo" ->
            List.for_all (fun d -> is_done d || placeable d) n.Store.n_deps
        | _ -> false in
      let todo = List.filter (fun n -> n.Store.n_state = "todo") nodes in
      List.for_all (fun w -> w <> []) waves
      && List.for_all (fun id -> match find id with Some n -> n.Store.n_state = "todo" | None -> false) (List.concat waves)
      && List.for_all (fun n ->
             match wave_of n.Store.n_id with
             | None -> not (placeable n.Store.n_id)
             | Some k ->
                 placeable n.Store.n_id
                 && List.for_all (fun d -> is_done d || (match wave_of d with Some k' -> k' < k | None -> false)) n.Store.n_deps)
           todo)

let case_sched_waves_count_landed_deps_as_done _ =
  let ns = [ node "a" "landed" []; node "b" "todo" [ "a" ]; node "c" "todo" [ "b" ]; node "d" "todo" [] ] in
  assert_equal [ [ "b"; "d" ]; [ "c" ] ] (Store.sched_waves ns)

let case_sched_waves_count_a_deleted_dep_as_done_and_hold_back_an_in_flight_one _ =
  let ns = [ node "x" "deleted" []; node "y" "handed_off" []; node "a" "todo" [ "x" ];
             node "b" "todo" [ "y" ]; node "c" "todo" [ "a"; "b" ] ] in
  assert_equal [ [ "a" ] ] (Store.sched_waves ns)

let case_sched_waves_sort_each_wave_and_never_place_a_node_with_a_dangling_dep _ =
  let ns = [ node "zeta" "todo" []; node "alpha" "todo" []; node "orphan" "todo" [ "ghost" ] ] in
  assert_equal [ [ "alpha"; "zeta" ] ] (Store.sched_waves ns)

let case_sched_starved_names_the_todo_dependents_of_a_blocked_node _ =
  let ns = [ node "a" "blocked" []; node "b" "todo" [ "a" ]; node "c" "todo" [ "b" ];
             node "d" "landed" [ "a" ]; node "e" "todo" []; node "f" "handed_off" [ "a" ] ] in
  assert_equal [ ("a", [ "b"; "c" ]) ] (Store.sched_starved ns)

let case_dep_cycle_through_names_the_cycle_it_closes _ =
  let q = [ ("a", [ "b" ]); ("b", [ "a" ]); ("c", [ "a" ]) ] in
  assert_equal (Some [ "a"; "b"; "a" ]) (Store.dep_cycle_through q "a");
  assert_equal None (Store.dep_cycle_through q "c")

let case_missing_ancestors_flags_only_diverged_landed_deps_with_commits _ =
  let deps_map = [
    ("landed-ok", ("landed", Some "sha-a"));
    ("landed-stale", ("landed", Some "sha-b"));
    ("landed-nocommit", ("landed", None));
    ("deleted-dep", ("deleted", Some "sha-del"));
    ("todo-dep", ("todo", Some "sha-todo"));
  ] in
  let fold_dep d = List.assoc_opt d deps_map in
  let is_ancestor anc desc = (anc = "sha-a" && desc = "sha-head") in
  let got = Store.missing_ancestors ~is_ancestor ~fold_dep
    [ "landed-ok"; "landed-stale"; "landed-nocommit"; "deleted-dep"; "todo-dep"; "unknown" ] "sha-head" in
  assert_equal [ ("landed-stale", "sha-b") ] got;
  let got_all_ok = Store.missing_ancestors ~is_ancestor:(fun _ _ -> true) ~fold_dep
    [ "landed-ok"; "landed-stale" ] "sha-head" in
  assert_equal [] got_all_ok

let law_missing_ancestors_never_flags_deleted_or_commitless_deps =
  QCheck2.Test.make ~count:200 ~name:"law_missing_ancestors_never_flags_deleted_or_commitless_deps"
    QCheck2.Gen.(list_size (int_range 0 6)
      (triple (oneof_list [ "a"; "b"; "c"; "d" ])
              (oneof_list [ "landed"; "deleted"; "todo"; "blocked" ])
              (option (oneof_list [ "c1"; "c2" ]))))
    (fun entries ->
      let entries = List.sort_uniq (fun (a, _, _) (b, _, _) -> String.compare a b) entries in
      let fold_dep d = List.find_map (fun (k, st, c) -> if k = d then Some (st, c) else None) entries in
      let deps = List.map (fun (k, _, _) -> k) entries in
      let got = Store.missing_ancestors ~is_ancestor:(fun _ _ -> false) ~fold_dep deps "head" in
      let want = List.filter_map (fun (k, st, c) ->
        match (st, c) with ("landed", Some sha) -> Some (k, sha) | _ -> None) entries in
      got = want)

let law_dep_cycle_through_finds_no_cycle_in_a_dag =
  QCheck2.Test.make ~count:200 ~name:"law_dep_cycle_through_finds_no_cycle_in_a_dag" gen_dag
    (fun nodes ->
      let q = List.map (fun n -> (n.Store.n_id, n.Store.n_deps)) nodes in
      List.for_all (fun (id, _) -> Store.dep_cycle_through q id = None) q)

(* ---------- dates and timing ---------- *)

let case_days_from_civil_matches_known_dates _ =
  (* expected values from Python's datetime, not from this code *)
  List.iter (fun ((y, m, d), want) ->
      assert_equal ~msg:(Printf.sprintf "%04d-%02d-%02d" y m d) ~printer:string_of_int want (Store.days_from_civil y m d))
    [ ((1970, 1, 1), 0); ((1969, 12, 31), -1); ((2000, 3, 1), 11017); ((2026, 11, 18), 20775);
      ((1600, 2, 29), -135081); ((2400, 12, 31), 157419) ]

let case_ts_epoch_parses_utc_timestamps_and_refuses_other_shapes _ =
  assert_equal (Some 1_795_000_000) (Store.ts_epoch "2026-11-18T11:06:40Z");
  assert_equal (Some 1_795_046_399) (Store.ts_epoch "2026-11-18T23:59:59Z");
  List.iter (fun s -> assert_equal ~msg:s None (Store.ts_epoch s))
    [ ""; "2026-11-18 11:06:40Z"; "2026-11-18T11:06:40"; "2026-11-18T11:06:40.5Z"; "yyyy-mm-ddThh:mm:ssZ";
      "2026/11/18T11:06:40Z"; "2026-11-18T11-06-40Z"; "2026-11-18T11:06:40+";
      (* one separator wrong at a time, and a trailing tail *)
      "2026x11-18T11:06:40Z"; "2026-11x18T11:06:40Z"; "2026-11-18T11x06:40Z"; "2026-11-18T11:06x40Z";
      "2026-11-18T11:06:40Zjunk" ]

let law_ts_epoch_reads_back_the_second_now_ts_wrote =
  QCheck2.Test.make ~count:300 ~name:"law_ts_epoch_reads_back_the_second_now_ts_wrote"
    ~print:string_of_float QCheck2.Gen.(float_range 0. 7.0e9)
    (fun t -> Store.ts_epoch (Clock.with_fixed t Gitx.now_ts) = Some (truncate t))

let case_timing_of_text_counts_the_first_handoff_and_reads_a_legacy_submit_as_one _ =
  let t = Store.timing_of_text (text [
      edge ~ts:"2026-11-18T00:00:00Z" "create" "" "todo";
      edge ~ts:"2026-11-18T00:02:00Z" ~commit:"c" "submit" "todo" "submitted";
      edge ~ts:"2026-11-18T00:03:00Z" ~cycle:2 ~verdict:"needs_fix" "grade" "submitted" "todo";
      edge ~ts:"2026-11-18T00:05:00Z" ~cycle:2 ~commit:"d" "handoff" "todo" "handed_off" ]) in
  assert_equal ~msg:"wait counts to the first (legacy) handoff" (Some 120) t.Store.t_wait;
  assert_equal None t.Store.t_wall

let case_timing_of_text_derives_wall_wait_and_dwell_from_timestamps _ =
  let t = Store.timing_of_text (text [
      edge ~ts:"2026-11-18T00:00:00Z" "create" "" "todo";
      edge ~ts:"2026-11-18T00:01:00Z" ~commit:"c" "handoff" "todo" "handed_off";
      edge ~ts:"2026-11-18T00:03:00Z" ~verdict:"ship" ~verify:"pass" "grade" "handed_off" "approved";
      edge ~ts:"2026-11-18T00:04:00Z" "land" "approved" "landed" ]) in
  assert_equal (Some 180) t.Store.t_wall;
  assert_equal (Some 60) t.Store.t_wait;
  assert_equal [ ("approved", 60); ("handed_off", 120); ("todo", 60) ] t.Store.t_dwell

(* ---------- icebox and plans ---------- *)

let case_parse_icebox_entry_reads_frontmatter_title_and_treats_null_promoted_as_none _ =
  let e = Store.parse_icebox_entry "2026-11-18-x"
      {|{"version":1,"slug":"2026-11-18-x","date":"2026-11-18","status":"frozen","promoted":null,"title":"A frozen idea"}|} in
  assert_equal ~printer:Fun.id "2026-11-18" e.Store.date;
  assert_equal ~printer:Fun.id "frozen" e.Store.status;
  assert_equal None e.Store.promoted;
  assert_equal ~printer:Fun.id "A frozen idea" e.Store.title;
  let bare = Store.parse_icebox_entry "s" "not json" in
  assert_equal ~printer:Fun.id "-" bare.Store.date

let case_icebox_matches_needs_every_term_case_insensitively _ =
  let e = Store.parse_icebox_entry "2026-11-18-sqlite-store"
      {|{"version":1,"slug":"2026-11-18-sqlite-store","title":"SQLite store","context":"runtime state off JSON"}|} in
  assert_bool "both terms" (Store.icebox_matches e [ "sqlite"; "JSON" ]);
  assert_bool "one missing" (not (Store.icebox_matches e [ "sqlite"; "postgres" ]))

let case_parse_icebox_json_and_select_dedup_prefers_json _ =
  let raw = {|{"version":1,"slug":"2026-12-02-idea","date":"2026-12-02","status":"frozen","promoted":null,"title":"JSON Idea","context":"why","sketch":"small","blockers":["none"],"promotion_trigger":"now"}|} in
  let e = Store.parse_icebox_entry "2026-12-02-idea" raw in
  assert_equal ~printer:Fun.id "2026-12-02" e.Store.date;
  assert_equal ~printer:Fun.id "frozen" e.Store.status;
  assert_equal None e.Store.promoted;
  assert_equal ~printer:Fun.id "JSON Idea" e.Store.title;
  assert_bool "matches json body" (Store.icebox_matches e [ "idea"; "small" ]);
  let prom = Store.parse_icebox_entry "p" {|{"date":"2026-12-02","status":"frozen","promoted":"docs/quests/q1/quest.json","title":"P"}|} in
  assert_equal (Some "docs/quests/q1/quest.json") prom.Store.promoted;
  let broken = Store.parse_icebox_entry "b" "{not valid json" in
  assert_equal ~printer:Fun.id "-" broken.Store.date;
  assert_equal ~printer:Fun.id "-" broken.Store.status;
  assert_equal ~printer:Fun.id "-" broken.Store.title;
  assert_equal None broken.Store.promoted;
  let picked = Store.select_icebox_files
      [ "README.md"; "2026-12-02-dup.md"; "2026-12-02-dup.json";
        "2026-11-01-old.md"; "2026-12-03-new.json"; "notes.txt" ] in
  assert_equal
    [ ("2026-12-02-dup", "2026-12-02-dup.json");
      ("2026-12-03-new", "2026-12-03-new.json") ]
    picked

let default_plan = "goal_type: default\nmax_cycles: 1\ngrade:\n  required: true\nverify: required\n"

let case_plan_knobs_read_the_default_plan_as_one_round_grade_and_verify_required _ =
  let k = Store.plan_knobs_from_text default_plan in
  assert_equal ~printer:string_of_int 1 k.Store.max_cycles;
  assert_bool "grade" k.Store.grade_required;
  assert_bool "verify" k.Store.verify_required;
  let k = Store.plan_knobs_from_text "max_cycles: 3\ngrade:\n  required: false\nverify: optional\n" in
  assert_equal 3 k.Store.max_cycles;
  assert_bool "grade optional" (not k.Store.grade_required);
  assert_bool "verify optional" (not k.Store.verify_required)

let case_plan_knobs_refuse_stages_and_edges_keys_with_E_INVALID_PLAN _ =
  assert_equal ~printer:Fun.id "E_INVALID_PLAN" (verdict_code (fun () -> Store.plan_knobs_from_text "stages:\n  - a\n"));
  assert_equal ~printer:Fun.id "E_INVALID_PLAN" (verdict_code (fun () -> Store.plan_knobs_from_text "  edges: []\n"))

let case_plan_knobs_default_to_one_round_and_read_verify_none_as_optional _ =
  let k = Store.plan_knobs_from_text "grade:\n  required: true\nverify: none\n" in
  assert_equal ~printer:string_of_int 1 k.Store.max_cycles;
  assert_bool "verify none is optional" (not k.Store.verify_required);
  assert_bool "auto_land defaults true" k.Store.auto_land

let case_plan_knobs_parse_land_auto_and_manual _ =
  let k_default = Store.plan_knobs_from_text "goal_type: default\nmax_cycles: 10\ngrade:\n  required: true\n" in
  assert_bool "omitted land defaults to auto" k_default.Store.auto_land;
  let k_auto = Store.plan_knobs_from_text "goal_type: default\nland: auto\n" in
  assert_bool "explicit land: auto" k_auto.Store.auto_land;
  let k_manual = Store.plan_knobs_from_text "goal_type: default\nland: manual\n" in
  assert_bool "explicit land: manual" (not k_manual.Store.auto_land);
  let k_manual_nospace = Store.plan_knobs_from_text "goal_type: default\n  land:manual  \n" in
  assert_bool "land:manual without space" (not k_manual_nospace.Store.auto_land)

let case_fold_reads_two_edge_auto_land_and_timing _ =
  let lines = [
    edge ~ts:"2026-11-26T00:00:00Z" "create" "" "todo";
    edge ~ts:"2026-11-26T00:01:00Z" ~commit:"c1" "handoff" "todo" "handed_off";
    edge ~ts:"2026-11-26T00:03:00Z" ~verdict:"ship" "grade" "handed_off" "landed";
  ] in
  let s = fold (text lines) in
  assert_equal ~printer:Fun.id "landed" s.Store.st;
  assert_bool "grade_ok set on ship" s.Store.grade_ok;
  assert_equal (Some "c1") s.Store.bound;
  let t = Store.timing_of_text (text lines) in
  assert_equal (Some 60) t.Store.t_wait;
  assert_equal (Some 120) t.Store.t_wall;
  assert_equal [ ("handed_off", 120); ("todo", 60) ] t.Store.t_dwell

let case_plan_knobs_scope_required_false_to_its_own_section _ =
  let k = Store.plan_knobs_from_text "grade:\n  required: true\nverify:\n  required: false\n" in
  assert_bool "grade stays required when only verify.required is false" k.Store.grade_required;
  assert_bool "verify becomes optional" (not k.Store.verify_required);
  let k2 = Store.plan_knobs_from_text "grade:\n  required: false # comment\nland:   manual # trailing\n" in
  assert_bool "grade.required false honored with comment" (not k2.Store.grade_required);
  assert_bool "land: manual honored with extra spaces and comment" (not k2.Store.auto_land)

let case_node_kind_roundtrip_and_legal_edges _ =
  List.iter (fun (s, k) ->
      assert_equal ~msg:s (Some k) (Store.node_kind_of_string s);
      assert_equal ~printer:Fun.id s (Store.node_kind_to_string k))
    [ ("code", Store.Code); ("direct", Store.Direct); ("research", Store.Research);
      ("explore", Store.Explore); ("human-gate", Store.Human_gate); ("human-actor", Store.Human_actor) ];
  assert_equal None (Store.node_kind_of_string "spike");
  assert_equal [ "approve"; "block"; "delete" ] (Store.legal_edges_for Store.Human_gate "todo");
  assert_equal [ "approve"; "block"; "delete" ] (Store.legal_edges_for Store.Human_actor "todo");
  assert_equal [ "iterate"; "handoff"; "block"; "delete" ] (Store.legal_edges_for Store.Explore "todo");
  assert_equal [ "handoff"; "block"; "delete" ] (Store.legal_edges_for Store.Research "todo");
  assert_equal [ "handoff"; "block"; "delete" ] (Store.legal_edges_for Store.Direct "todo");
  assert_equal [] (Store.legal_edges_for Store.Human_gate "landed");
  assert_equal [] (Store.legal_edges_for Store.Human_actor "landed")

let case_decider_of_string_maps_human_and_yolo_and_defaults_agent _ =
  assert_equal Store.Human (Store.decider_of_string (Some "human"));
  assert_equal Store.Human_approved_llm_yolo (Store.decider_of_string (Some "human-approved-llm-yolo"));
  assert_equal Store.Human_lgtm_from_llm_session (Store.decider_of_string (Some "human-lgtm-from-llm-session"));
  assert_equal ~printer:Fun.id "human-lgtm-from-llm-session" (Store.decider_to_string Store.Human_lgtm_from_llm_session);
  assert_equal Store.Agent (Store.decider_of_string (Some "yolo"));
  assert_equal Store.Agent (Store.decider_of_string None)

let case_protected_violations_blocks_locked_paths_unless_allowed _ =
  let bad = Store.protected_violations ~quest:"q1" ~node:"n1" ~allow_protected:false
    [ "src/quest/main.ml"; "docs/quests/q1/quest.json"; "scripts/receipt"; "scripts/red-first" ] in
  assert_equal [ "docs/quests/q1/quest.json"; "scripts/receipt"; "scripts/red-first" ] bad;
  let ok = Store.protected_violations ~quest:"q1" ~node:"n1" ~allow_protected:true
    [ "docs/quests/q1/quest.json"; "scripts/receipt" ] in
  assert_equal [] ok;
  let clean = Store.protected_violations ~quest:"q1" ~node:"n1" ~allow_protected:false
    [ "src/quest/main.ml"; "docs/quests/q2/quest.json" ] in
  assert_equal [] clean

let case_fold_reads_node_kind_and_human_gate_yolo_approval _ =
  let (s_leg, _, _) = Store.fold_ledger (text [ line [ jstr "edge" "create"; jstr "to" "todo"; jstr "goal_type" "direct" ] ]) in
  assert_equal Store.Direct s_leg.Store.node_kind;
  let (s_gate, _, _) = Store.fold_ledger (text [
    line [ jstr "edge" "create"; jstr "to" "todo"; jstr "node_kind" "human-gate" ];
    line [ jstr "edge" "approve"; jstr "from" "todo"; jstr "to" "landed";
           jstr "decider" "human-approved-llm-yolo"; jstr "reason" "picked B" ] ]) in
  assert_equal Store.Human_gate s_gate.Store.node_kind;
  assert_equal "landed" s_gate.Store.st;
  assert_equal (Some "human-approved-llm-yolo") s_gate.Store.approved_decider;
  assert_equal "picked B" s_gate.Store.approved_reason;
  let (s_lgtm, _, _) = Store.fold_ledger (text [
    line [ jstr "edge" "create"; jstr "to" "todo"; jstr "node_kind" "human-actor" ];
    line [ jstr "edge" "approve"; jstr "from" "todo"; jstr "to" "landed";
           jstr "decider" "human-lgtm-from-llm-session"; jstr "reason" "owner confirmed live" ] ]) in
  assert_equal Store.Human_actor s_lgtm.Store.node_kind;
  assert_equal "landed" s_lgtm.Store.st;
  assert_equal (Some "human-lgtm-from-llm-session") s_lgtm.Store.approved_decider;
  assert_equal "owner confirmed live" s_lgtm.Store.approved_reason

let case_doc_only_violations_enforces_docs_prefix_and_todo_node_md _ =
  let states = function
    | "d1" -> Some "landed"
    | "c2" -> Some "todo"
    | "r1" -> Some "todo"
    | _ -> None in
  assert_equal (Error (Names.e_doc_only_node, ["src/quest/main.ml"]))
    (Store.doc_only_violations ~quest:"demo" ~self_node:"r1" ~node_state_of:states
       ~allow_protected:true ["docs/quests/demo/research/r1/REPORT.md"; "src/quest/main.ml"]);
  assert_equal (Error (Names.e_doc_only_node, ["context.json"]))
    (Store.doc_only_violations ~quest:"demo" ~self_node:"r1" ~node_state_of:states
       ~allow_protected:false ["context.json"]);
  assert_equal (Ok ())
    (Store.doc_only_violations ~quest:"demo" ~self_node:"r1" ~node_state_of:states
       ~allow_protected:false
       ["docs/quests/demo/research/r1/REPORT.md"; "docs/quests/demo/quest.json"])

let case_fold_reads_explore_target_max_iterations_iterate_count_and_outcome _ =
  let (s, _, _) = Store.fold_ledger (text [
    line [ jstr "edge" "create"; jstr "to" "todo"; jstr "node_kind" "explore";
           jstr "target" "make check < 10s"; ("max_iterations", `Int 2) ];
    line [ jstr "edge" "iterate"; jstr "from" "todo"; jstr "to" "todo"; jstr "reason" "run 1: 14.2s" ];
    line [ jstr "edge" "iterate"; jstr "from" "todo"; jstr "to" "todo"; jstr "reason" "run 2: 8.7s" ];
    line [ jstr "edge" "handoff"; jstr "from" "todo"; jstr "to" "landed";
           jstr "commit" "abc1234"; jstr "outcome" "hit"; jstr "reason" "8.7s verified" ] ]) in
  assert_equal Store.Explore s.Store.node_kind;
  assert_equal (Some "make check < 10s") s.Store.explore_target;
  assert_equal (Some 2) s.Store.explore_max_iterations;
  assert_equal 2 s.Store.explore_iterations;
  assert_equal (Some "hit") s.Store.explore_outcome;
  assert_equal "landed" s.Store.st

(* ---------- samples: real ledgers, one per era ---------- *)

(* dune exec runs at repo root; dune test runs beside samples/. *)
let read_sample name =
  if Sys.file_exists "test/unit/samples" then
    In_channel.with_open_bin (Filename.concat "test/unit/samples" name) In_channel.input_all
  else Gen.read_sample name

let case_fold_reads_the_exp_era_sample_with_submitted_edges_as_landed_in_cycle_1 _ =
  let s = fold (read_sample "exp-era.ledger.jsonl") in
  assert_equal ~printer:Fun.id "landed" s.Store.st;
  assert_equal 1 s.Store.cycle;
  assert_bool "review+check folded as grade+verify" (s.Store.grade_ok && s.Store.verify_ok)

let case_fold_reads_the_graph_era_sample_as_landed_after_four_cycles _ =
  let s = fold (read_sample "graph-era.ledger.jsonl") in
  assert_equal ~printer:Fun.id "landed" s.Store.st;
  assert_equal ~printer:string_of_int 4 s.Store.cycle;
  assert_bool "final combined cast" (s.Store.grade_ok && s.Store.verify_ok)

let case_fold_reads_the_quest_era_sample_as_landed_in_cycle_1 _ =
  let s = fold (read_sample "quest-era.ledger.jsonl") in
  assert_equal ~printer:Fun.id "landed" s.Store.st;
  assert_equal 1 s.Store.cycle;
  assert_equal (Some "e9c2ce3cb4ef0134be55a97156b2024712f9a13b") s.Store.bound

let case_history_of_text_folds_revisions_grades_cycles_and_legacy_edges _ =
  let text = String.concat "\n" [
    {|{"ts":"2026-12-03T01:00:00Z","edge":"create","from":"","to":"todo","cycle":1,"commit":null,"verdict":null,"reason":""}|};
    {|{"ts":"2026-12-03T01:05:00Z","edge":"handoff","from":"todo","to":"handed_off","cycle":1,"commit":"aaaa111","verdict":null,"reason":"c1 handoff"}|};
    {|{"ts":"2026-12-03T01:06:00Z","edge":"grade","from":"handed_off","to":"todo","cycle":2,"commit":"aaaa111","verdict":"needs_fix","reason":"fix typo","fix_class":"mechanical","rule_ids":["craft.railway","no-rm-rf"],"run_id":"run-1"}|};
    {|{"ts":"2026-12-03T01:10:00Z","edge":"handoff","from":"todo","to":"handed_off","cycle":2,"commit":"bbbb222","verdict":null,"reason":"c2 handoff"}|};
    {|{"ts":"2026-12-03T01:11:00Z","edge":"grade","from":"handed_off","to":"blocked","cycle":2,"commit":"bbbb222","verdict":"needs_fix","reason":"cap hit"}|};
    {|{"ts":"2026-12-03T01:12:00Z","edge":"resume","from":"blocked","to":"todo","cycle":3,"commit":null,"verdict":null,"reason":"owner resume"}|};
    {|{"ts":"2026-12-03T01:15:00Z","edge":"submit","from":"todo","to":"submitted","cycle":3,"commit":"cccc333","verdict":null,"reason":"legacy submit","outcome":"hit"}|};
    {|{"ts":"2026-12-03T01:16:00Z","edge":"review","from":"submitted","to":"landed","cycle":3,"commit":"cccc333","verdict":"ship","reason":"legacy ship"}|};
    {|{"ts":"2026-12-03T01:17:00Z","edge":"event","kind":"hook","cycle":99}|};
    "not-json-line";
  ] in
  let h = Store.history_of_text text in
  assert_equal ~printer:string_of_int 3 (List.length h.revisions);
  assert_equal ~printer:string_of_int 3 (List.length h.grades);
  let r1 = List.nth h.revisions 0 and r2 = List.nth h.revisions 1 and r3 = List.nth h.revisions 2 in
  assert_equal 1 r1.rev_cycle; assert_equal "aaaa111" r1.rev_commit; assert_equal None r1.rev_outcome;
  assert_equal 2 r2.rev_cycle; assert_equal "bbbb222" r2.rev_commit;
  assert_equal 3 r3.rev_cycle; assert_equal "cccc333" r3.rev_commit; assert_equal (Some "hit") r3.rev_outcome;
  let g1 = List.nth h.grades 0 and g2 = List.nth h.grades 1 and g3 = List.nth h.grades 2 in
  assert_equal ~msg:"c1 needs_fix reports graded cycle 1, not post-bump 2" 1 g1.gr_cycle;
  assert_equal "needs_fix" g1.gr_verdict;
  assert_equal true g1.gr_mechanical;
  assert_equal [ "craft.railway"; "no-rm-rf" ] g1.gr_rule_ids;
  assert_equal (Some "run-1") g1.gr_run_id;
  assert_equal 2 g2.gr_cycle;
  assert_equal false g2.gr_mechanical;
  assert_equal [] g2.gr_rule_ids;
  assert_equal 3 g3.gr_cycle;
  assert_equal "ship" g3.gr_verdict;
  assert_equal (Some "cccc333") g3.gr_commit

let law_history_of_text_preserves_order_and_graded_cycles =
  QCheck2.Test.make ~count:150 ~name:"law_history_of_text_preserves_order_and_graded_cycles"
    QCheck2.Gen.(list_size (int_range 1 8) bool)
    (fun mech_flags ->
      let n = List.length mech_flags in
      let lines =
        List.mapi (fun i mech ->
          let c = i + 1 in
          let is_last = (i = n - 1) in
          let sha = Printf.sprintf "sha%04d" c in
          let h_ln = Printf.sprintf
            {|{"ts":"2026-12-03T01:%02d:00Z","edge":"handoff","from":"todo","to":"handed_off","cycle":%d,"commit":"%s","verdict":null,"reason":"r%d"}|}
            c c sha c in
          let g_ln =
            if is_last then
              Printf.sprintf
                {|{"ts":"2026-12-03T01:%02d:30Z","edge":"grade","from":"handed_off","to":"landed","cycle":%d,"commit":"%s","verdict":"ship","reason":"ok"}|}
                c c sha
            else
              let fc = if mech then {|,"fix_class":"mechanical"|} else "" in
              Printf.sprintf
                {|{"ts":"2026-12-03T01:%02d:30Z","edge":"grade","from":"handed_off","to":"todo","cycle":%d,"commit":"%s","verdict":"needs_fix","reason":"fix"%s}|}
                c (c + 1) sha fc in
          [ h_ln; g_ln ]) mech_flags
        |> List.flatten in
      let h = Store.history_of_text (String.concat "\n" lines) in
      let expected_cycles = List.init n (fun i -> i + 1) in
      List.map (fun (r : Store.revision_entry) -> r.rev_cycle) h.revisions = expected_cycles
      && List.map (fun (g : Store.grade_entry) -> g.gr_cycle) h.grades = expected_cycles
      && List.mapi (fun i (g : Store.grade_entry) ->
           if i = n - 1 then g.gr_verdict = "ship" && not g.gr_mechanical
           else g.gr_verdict = "needs_fix" && g.gr_mechanical = List.nth mech_flags i) h.grades
         |> List.for_all Fun.id)

(* ---------- Store_db SQLite persistence (store-db.1) ---------- *)

let with_mem_repo_db f =
  Db.with_db ~path:":memory:" (fun db ->
      Db.exec_params db
        "INSERT INTO repos (name, root_path, mode, added_at, last_seen_at) \
         VALUES ('bp3', '/Users/example/bp3', 'self', '2026-12-05T00:00:00Z', '2026-12-05T00:00:00Z');"
        [];
      let repo_id = Int64.to_int (Sqlite3.last_insert_rowid db) in
      f db repo_id)

let mk_ev ?(ts = "2026-12-05T00:00:00Z") ?(from_st = "") ?(to_st = "todo") ?(cycle = 1)
    ?commit_sha ?verdict ?(reason = "r") ?(decider = "agent") ?(run_id = "") ?checkpoint
    ?(extra = []) edge =
  {
    Store_db.ne_ts = ts;
    ne_edge = edge;
    ne_from_st = from_st;
    ne_to_st = to_st;
    ne_cycle = cycle;
    ne_commit_sha = commit_sha;
    ne_verdict = verdict;
    ne_reason = reason;
    ne_harness = "agy";
    ne_model = "m1";
    ne_decider = decider;
    ne_bp3_version = Gitx.bp3_version;
    ne_run_id = run_id;
    ne_checkpoint = checkpoint;
    ne_extra = extra;
  }

let case_store_db_quest_node_crud_and_atomic_rollback _ =
  with_mem_repo_db (fun db repo_id ->
      let qev = mk_ev ~to_st:"proposed" ~extra:[ ("goal_type", `String "default") ] "create" in
      let dup_nodes =
        [
          {
            Store_db.ns_node = "node-1-a";
            ns_kind = "code";
            ns_lane = "standard";
            ns_depends_on = [];
            ns_event = mk_ev ~to_st:"todo" "create";
          };
          {
            Store_db.ns_node = "node-1-a";
            ns_kind = "code";
            ns_lane = "standard";
            ns_depends_on = [];
            ns_event = mk_ev ~to_st:"todo" "create";
          };
        ]
      in
      (* Duplicate node in create_quest_with_nodes_in must rollback entire tx *)
      (match
         Store_db.create_quest_with_nodes_in db ~repo_id ~slug:"rollback-q" ~goal_type:"default"
           ~depends_on:[] ~ts:"2026-12-05T00:00:00Z" ~quest_event:qev ~nodes:dup_nodes ()
       with
       | Ok _ -> assert_failure "expected E_EXISTS on duplicate node seed"
       | Error e -> assert_equal ~printer:Fun.id Names.e_exists e.Gitx.ce_code);
      assert_equal None (Store_db.get_quest_in db ~repo_id ~slug:"rollback-q");
      assert_equal [] (Store_db.list_nodes_in db ~repo_id ~quest:"rollback-q");
      assert_equal [] (Store_db.read_quest_events_in db ~repo_id ~quest:"rollback-q");
      (* Clean atomic creation *)
      let good_nodes =
        [
          {
            Store_db.ns_node = "node-1-a";
            ns_kind = "code";
            ns_lane = "standard";
            ns_depends_on = [];
            ns_event = mk_ev ~to_st:"todo" "create";
          };
          {
            Store_db.ns_node = "node-2-b";
            ns_kind = "code";
            ns_lane = "high-blast-radius";
            ns_depends_on = [ "node-1-a" ];
            ns_event = mk_ev ~to_st:"todo" ~extra:[ ("depends_on", `List [ `String "node-1-a" ]) ] "create";
          };
        ]
      in
      let q, ns =
        match
          Store_db.create_quest_with_nodes_in db ~repo_id ~slug:"demo-q" ~map_slug:"m1"
            ~goal_type:"default" ~depends_on:[ "prev-q" ] ~ts:"2026-12-05T00:00:00Z"
            ~quest_event:qev ~nodes:good_nodes ()
        with
        | Ok pair -> pair
        | Error e -> assert_failure ("unexpected error: " ^ e.Gitx.ce_code)
      in
      assert_equal ~printer:Fun.id "active" q.q_status;
      assert_equal (Some "m1") q.q_map_slug;
      assert_equal ~printer:string_of_int 2 (List.length ns);
      (* Quest status transition + versions read *)
      (match
         Store_db.update_quest_status_in db ~repo_id ~slug:"demo-q" ~status:"landed"
           ~landed_at:"2026-12-05T01:00:00Z" ~release_tag:"v0.28.0"
           ~event:(mk_ev ~from_st:"active" ~to_st:"landed" "promote") ()
       with
       | Ok q2 ->
           assert_equal ~printer:Fun.id "landed" q2.q_status;
           assert_equal (Some "v0.28.0") q2.q_release_tag
       | Error e -> assert_failure ("update_quest_status failed: " ^ e.Gitx.ce_code));
      assert_bool "bp3_version recorded"
        (List.mem Gitx.bp3_version (Store_db.read_all_bp3_versions_in db ~repo_id));
      (* Metrics dedupe with empty run_id (UNIQUE NULL-trap safe) *)
      let m1 =
        {
          Store_db.m_ts = "2026-12-05T00:10:00Z";
          m_metric = "grade.wall_s";
          m_value_json = "12.5";
          m_unit = "s";
          m_cycle = 1;
          m_run_id = "";
          m_harness = "agy";
          m_model = "flash";
        }
      in
      assert_equal (1, 0)
        (Store_db.insert_metrics_in db ~repo_id ~quest:"demo-q" ~node:"node-1-a" [ m1 ]);
      assert_equal (0, 1)
        (Store_db.insert_metrics_in db ~repo_id ~quest:"demo-q" ~node:"node-1-a" [ m1 ]);
      assert_equal ~printer:string_of_int 1
        (List.length (Store_db.read_metrics_in db ~repo_id ~quest:"demo-q" ~node:"node-1-a")))

let case_consume_grade _ =
  with_mem_repo_db (fun db repo_id ->
    let quest = "grade" and node = "n" and ts = "2026-12-05T00:00:00Z" in
    let ok = function Ok x -> x | Error e -> assert_failure e.Gitx.ce_code in
    ignore (ok (Store_db.create_quest_in db ~repo_id ~slug:quest ~goal_type:"default"
      ~depends_on:[] ~ts ~event:(mk_ev "create") ()));
    ignore (ok (Store_db.create_node_in db ~repo_id ~quest ~node ~kind:"code" ~lane:"standard"
      ~depends_on:[] ~ts ~event:(mk_ev "create")));
    let events () = Store_db.read_node_events_in db ~repo_id ~quest ~node in
    let handoff = ok (Store_db.append_node_event_in db ~repo_id ~quest ~node ~expect_seq:1
      ~next_state:"handed_off" ~next_cycle:1 ~next_last_commit:"abc"
      ~event:(mk_ev ~from_st:"todo" ~to_st:"handed_off" ~commit_sha:"abc" "handoff") ()) in
    let run = Store.grade_run_id ~node ~cycle:1 ~attempt:1 in
    let binding = `Assoc ["id",`String "b";"quest",`String quest;"node",`String node;
      "cycle",`Int 1;"attempt",`Int 1;"run_id",`String run;"commit",`String "abc";
      "desk",`String "/grade";"identity",`Assoc ["created",`Int 12]] in
    let step row step = ok (Store.append_attempt_in db ~row ~id:(fixed_id None) ~attempt:1 step) in
    let row = step (step handoff Reserve) (Prepare binding) in
    let cast row =
      let event = mk_ev ~from_st:"handed_off" ~to_st:"landed" ~commit_sha:"abc"
        ~verdict:"ship" ~extra:["consumed",`String "b";"evidence",`Assoc ["binding",binding]] "grade" in
      Store_db.consume_grade_in db ~row ~next_state:"landed" ~next_cycle:1 ~event in
    let before = events () in
    assert_bool "no registered desk" (Result.is_error (cast row));
    Db.exec_params db
      "INSERT INTO desks(repo_id,run_id,kind,quest,node,path,ref_name,detached,created_ts) VALUES (?,?,'grade','grade','n','/grade','abc',1,12)"
      [Sqlite3.Data.INT (Int64.of_int repo_id);Sqlite3.Data.TEXT run];
    Db.exec_sql db "UPDATE desks SET created_ts=13";
    assert_bool "replacement registration" (Result.is_error (cast row));
    assert_equal before (events ());
    Db.exec_sql db "UPDATE desks SET created_ts=12";
    Db.exec_sql db "CREATE TEMP TRIGGER abort_grade BEFORE UPDATE ON nodes BEGIN SELECT RAISE(ABORT,'rollback before update'); END";
    (try ignore (cast row); assert_failure "write did not abort" with Db.Error _ -> ());
    Db.exec_sql db "DROP TRIGGER abort_grade";
    assert_equal before (events ());
    assert_equal (Some row) (Store_db.get_node_in db ~repo_id ~quest ~node);
    assert_equal "landed" (ok (cast row)).n_state;
    (match cast row with
     | Error e -> assert_equal Names.e_stale_world e.Gitx.ce_code
     | Ok _ -> assert_failure "stale sequence consumed twice");
    assert_equal Store.Idle (Store.review_state (events ())).preparation;
    assert_equal 5 (List.length (events ()));
    let last = Store_db.event_to_json (List.hd (List.rev (events ()))) in
    assert_equal binding (Util.member "binding" (Util.member "evidence" last));
    assert_equal (`String "b") (Util.member "consumed" last))

let case_review_reservations _ =
  with_mem_repo_db (fun db repo_id ->
    let quest = "q" and node = "n" and ts = "2026-12-05T00:00:00Z" in
    let ok = function Ok x -> x | Error e -> assert_failure e.Gitx.ce_code in
    let stale = function Error e -> assert_equal Names.e_stale_world e.Gitx.ce_code
      | Ok _ -> assert_failure "expected stale reservation" in
    ignore (ok (Store_db.create_quest_in db ~repo_id ~slug:quest ~goal_type:"default"
      ~depends_on:[] ~ts ~event:(mk_ev "create") ()));
    ignore (ok (Store_db.create_node_in db ~repo_id ~quest ~node ~kind:"code" ~lane:"standard"
      ~depends_on:[] ~ts ~event:(mk_ev "create")));
    let events () = Store_db.read_node_events_in db ~repo_id ~quest ~node in
    let history () = Store.history_of_text (Store_db.events_to_ledger_text (events ())) in
    let handoff = ok (Store_db.append_node_event_in db ~repo_id ~quest ~node ~expect_seq:1
      ~next_state:"handed_off" ~next_cycle:1 ~next_last_commit:"abc"
      ~event:(mk_ev ~from_st:"todo" ~to_st:"handed_off" ~commit_sha:"abc" "handoff") ()) in
    let before = history () in
    let append row attempt = Store.append_attempt_in db ~id:(fixed_id None) ~row ~attempt in
    let binding attempt = `Assoc ["quest",`String quest; "node",`String node; "cycle",`Int 1;
      "attempt",`Int attempt; "commit",`String "abc";
      "run_id",`String (Store.grade_run_id ~node ~cycle:1 ~attempt)] in
    stale (append handoff 2 Reserve);
    let r1 = ok (append handoff 1 Reserve) in
    stale (append handoff 1 Reserve);
    stale (append handoff 2 Reserve);
    let p1 = ok (append r1 1 (Prepare (binding 1))) in
    let r2 = ok (append p1 2 Reserve) in
    assert_equal (Store.Reserved 2) (Store.review_state (events ())).preparation;
    stale (append r2 1 (Prepare (binding 1)));
    stale (append r2 2 (Prepare (binding 1)));
    let p2 = ok (append r2 2 (Prepare (binding 2))) in
    assert_equal 6 p2.n_seq;
    let state = Store.review_state (events ()) in
    assert_equal (Store.Prepared (2,binding 2)) state.preparation;
    assert_equal [binding 2;binding 1] state.bindings;
    assert_equal 3 state.next_attempt;
    assert_equal before (history ());
    let blocked = ok (Store_db.append_node_event_in db ~repo_id ~quest ~node ~expect_seq:6
      ~next_state:"blocked" ~next_cycle:1
      ~event:(mk_ev ~from_st:"handed_off" ~to_st:"blocked" "block") ()) in
    assert_equal Store.Idle (Store.review_state (events ())).preparation;
    stale (append blocked 3 Reserve))

let case_store_db_seq_cas_and_statusline_cache _ =
  with_mem_repo_db (fun db repo_id ->
      ignore
        (Store_db.create_quest_in db ~repo_id ~slug:"cas-q" ~goal_type:"default" ~depends_on:[]
           ~ts:"2026-12-05T00:00:00Z" ~event:(mk_ev ~to_st:"proposed" "create") ());
      ignore
        (Store_db.create_node_in db ~repo_id ~quest:"cas-q" ~node:"node-1" ~kind:"code"
           ~lane:"standard" ~depends_on:[] ~ts:"2026-12-05T00:00:00Z"
           ~event:(mk_ev ~to_st:"todo" "create"));
      (* seq=1 -> 2 succeeds *)
      let n2 =
        match
          Store_db.append_node_event_in db ~repo_id ~quest:"cas-q" ~node:"node-1" ~expect_seq:1
            ~next_state:"handed_off" ~next_cycle:1 ~next_last_commit:"abc1234"
            ~event:(mk_ev ~from_st:"todo" ~to_st:"handed_off" ~commit_sha:"abc1234" "handoff") ()
        with
        | Ok n -> n
        | Error e -> assert_failure ("append failed: " ^ e.Gitx.ce_code)
      in
      assert_equal ~printer:string_of_int 2 n2.n_seq;
      assert_equal (Some "abc1234") n2.n_last_commit;
      (* Stale expect_seq=1 must fail E_STALE_WORLD without mutating DB *)
      (match
         Store_db.append_node_event_in db ~repo_id ~quest:"cas-q" ~node:"node-1" ~expect_seq:1
           ~next_state:"blocked" ~next_cycle:1
           ~event:(mk_ev ~from_st:"todo" ~to_st:"blocked" "block") ()
       with
       | Ok _ -> assert_failure "expected E_STALE_WORLD on stale seq"
       | Error e -> assert_equal ~printer:Fun.id Names.e_stale_world e.Gitx.ce_code);
      assert_equal ~printer:string_of_int 2
        (List.length (Store_db.read_node_events_in db ~repo_id ~quest:"cas-q" ~node:"node-1"));
      (* Statusline stamp + active-hint flat files *)
      let tmp = Filename.temp_dir "bp3-test-cache." "" in
      let rec rm_rf p =
        match Unix.lstat p with
        | { Unix.st_kind = Unix.S_DIR; _ } ->
            Array.iter
              (fun e -> rm_rf (Filename.concat p e))
              (try Sys.readdir p with Sys_error _ -> [||]);
            (try Unix.rmdir p with Unix.Unix_error _ -> ())
        | _ -> (try Unix.unlink p with Unix.Unix_error _ -> ())
        | exception Unix.Unix_error _ -> ()
      in
      Fun.protect
        ~finally:(fun () -> rm_rf tmp)
        (fun () ->
          Store_db.write_active_hint ~git_common_dir:tmp ~quest:"cas-q";
          Store_db.bump_statusline_stamp ~git_common_dir:tmp ~quest:"cas-q" ~seq:2;
          assert_equal ~printer:Fun.id "cas-q"
            (String.trim (Gitx.read_file_or (Store_db.active_hint_path ~git_common_dir:tmp) ""));
          assert_bool "quest stamp starts with cas-q:2:"
            (String.starts_with ~prefix:"cas-q:2:"
               (Gitx.read_file_or (Store_db.quest_stamp_path ~git_common_dir:tmp ~quest:"cas-q") ""));
          Store_db.clear_active_hint_if_matches ~git_common_dir:tmp ~quest:"other-q";
          assert_bool "non-matching clear preserves hint"
            (Sys.file_exists (Store_db.active_hint_path ~git_common_dir:tmp));
          Store_db.clear_active_hint_if_matches ~git_common_dir:tmp ~quest:"cas-q";
          assert_bool "matching clear removes hint"
            (not (Sys.file_exists (Store_db.active_hint_path ~git_common_dir:tmp)))))

let law_store_db_seq_cas_enforces_exact_sequence =
  let open QCheck2.Gen in
  (* Each op is either `Match (uses current seq) or `Stale delta (non-zero offset). *)
  let op_gen = oneof [ return `Match; map (fun d -> `Stale d) (oneof_list [ -1; 1; 2; 5 ]) ] in
  QCheck2.Test.make ~count:100 ~name:"law_store_db_seq_cas_enforces_exact_sequence"
    (list_size (int_range 1 15) op_gen)
    (fun ops ->
      with_mem_repo_db (fun db repo_id ->
          ignore
            (Store_db.create_quest_in db ~repo_id ~slug:"q" ~goal_type:"default" ~depends_on:[]
               ~ts:"2026-12-05T00:00:00Z" ~event:(mk_ev ~to_st:"proposed" "create") ());
          ignore
            (Store_db.create_node_in db ~repo_id ~quest:"q" ~node:"n" ~kind:"code" ~lane:"standard"
               ~depends_on:[] ~ts:"2026-12-05T00:00:00Z" ~event:(mk_ev ~to_st:"todo" "create"));
          let cur_seq = ref 1 in
          let ok =
            List.for_all
              (fun op ->
                let expect = match op with `Match -> !cur_seq | `Stale d -> max 0 (!cur_seq + d) in
                let expect = if op = `Match then !cur_seq else if expect = !cur_seq then !cur_seq + 1 else expect in
                let res =
                  Store_db.append_node_event_in db ~repo_id ~quest:"q" ~node:"n" ~expect_seq:expect
                    ~next_state:"handed_off" ~next_cycle:1
                    ~event:(mk_ev ~from_st:"todo" ~to_st:"handed_off" "handoff") ()
                in
                match (op, res) with
                | `Match, Ok row ->
                    incr cur_seq;
                    row.n_seq = !cur_seq
                | `Stale _, Error e -> e.Gitx.ce_code = Names.e_stale_world
                | _ -> false)
              ops
          in
          let evs = Store_db.read_node_events_in db ~repo_id ~quest:"q" ~node:"n" in
          let seqs = List.map (fun (e : Store_db.ledger_event) -> e.ev_seq) evs in
          ok
          && List.length evs = !cur_seq
          && seqs = List.init !cur_seq (fun i -> i + 1)))

let law_store_db_ledger_fold_parity =
  QCheck2.Test.make ~count:100 ~name:"law_store_db_ledger_fold_parity" fsm_walk
    (fun raw_lines ->
      let raw_text = text raw_lines in
      let s_ref, qt_ref, deps_ref = Store.fold_ledger raw_text in
      let h_ref = Store.history_of_text raw_text in
      with_mem_repo_db (fun db repo_id ->
          ignore
            (Store_db.create_quest_in db ~repo_id ~slug:"q" ~goal_type:"default" ~depends_on:[]
               ~ts:"2026-12-05T00:00:00Z" ~event:(mk_ev ~to_st:"proposed" "create") ());
          let parsed =
            raw_lines
            |> List.map (fun ln ->
                   match Store_db.new_event_of_ledger_line ln with
                   | Ok ev -> ev
                   | Error m -> failwith m)
          in
          match parsed with
          | [] -> true
          | first :: rest ->
              ignore
                (Store_db.create_node_in db ~repo_id ~quest:"q" ~node:"n" ~kind:"code"
                   ~lane:"standard" ~depends_on:[] ~ts:first.ne_ts ~event:first);
              let _ =
                List.fold_left
                  (fun seq (ev : Store_db.new_event) ->
                    match
                      Store_db.append_node_event_in db ~repo_id ~quest:"q" ~node:"n"
                        ~expect_seq:seq ~next_state:ev.ne_to_st ~next_cycle:ev.ne_cycle
                        ?next_last_commit:ev.ne_commit_sha ~event:ev ()
                    with
                    | Ok row -> row.n_seq
                    | Error e -> failwith e.Gitx.ce_code)
                  1 rest
              in
              let db_text =
                Store_db.read_node_events_in db ~repo_id ~quest:"q" ~node:"n"
                |> Store_db.events_to_ledger_text
              in
              let s_db, qt_db, deps_db = Store.fold_ledger db_text in
              let h_db = Store.history_of_text db_text in
              observable s_ref = observable s_db
              && s_ref.cycle = s_db.cycle
              && qt_ref = qt_db
              && deps_ref = deps_db
              && h_ref = h_db))

let case_store_db_commit_changes_none_not_cached _ =
  with_mem_repo_db (fun db repo_id ->
      let sha = "deadbeef0000" in
      let calls = ref 0 in
      let r1 =
        Store_db.get_or_compute_commit_changes_in db ~repo_id ~commit_sha:sha
          ~compute:(fun () -> incr calls; None)
      in
      assert_equal None r1;
      assert_equal None (Store_db.get_commit_changes_in db ~repo_id ~commit_sha:sha);
      let r2 =
        Store_db.get_or_compute_commit_changes_in db ~repo_id ~commit_sha:sha
          ~compute:(fun () -> incr calls; Some [ "+\ta.ml" ])
      in
      assert_equal (Some [ "+\ta.ml" ]) r2;
      let r3 =
        Store_db.get_or_compute_commit_changes_in db ~repo_id ~commit_sha:sha
          ~compute:(fun () -> incr calls; Some [ "+\tother.ml" ])
      in
      assert_equal (Some [ "+\ta.ml" ]) r3;
      assert_equal ~printer:string_of_int 2 !calls)

let law_store_db_commit_changes_cache_immutable =
  let open QCheck2.Gen in
  let sha_gen = string_size ~gen:(char_range 'a' 'f') (return 12) in
  let path_gen =
    map (fun s -> "src/" ^ s ^ ".ml") (string_size ~gen:(char_range 'a' 'z') (int_range 1 8))
  in
  let entry_gen = pair sha_gen (list_size (int_range 0 6) path_gen) in
  QCheck2.Test.make ~count:100 ~name:"law_store_db_commit_changes_cache_immutable"
    (list_size (int_range 1 8) entry_gen)
    (fun entries ->
      with_mem_repo_db (fun db repo_id ->
          let uniq = List.sort_uniq (fun (a, _) (b, _) -> String.compare a b) entries in
          List.for_all
            (fun (sha, paths) ->
              let calls = ref 0 in
              let compute () =
                incr calls;
                Some paths
              in
              let r1 = Store_db.get_or_compute_commit_changes_in db ~repo_id ~commit_sha:sha ~compute in
              (* Attempting to overwrite same SHA must be ignored (immutable SHA->changes). *)
              Store_db.put_commit_changes_in db ~repo_id ~commit_sha:sha ~changes:[ "mutated.ml" ];
              let r2 = Store_db.get_or_compute_commit_changes_in db ~repo_id ~commit_sha:sha ~compute in
              !calls = 1 && r1 = Some paths && r2 = Some paths)
            uniq))

let shared_binding () =
  let open Blueprint in
  let bytes = {|{"version":1,"components":[{"id":"queue","facets":["query"],"checks":[
    {"id":"scan","direction":"at_most","limit":100,"max_spread":0,"repeats":2,
     "workload":{"operation":"read","phase":"cold",
       "fixture":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
       "environment":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
       "load":{"volume":5,"concurrency":2,"mix":[{"operation":"read","weight":100}]}},
     "metric":{"name":"logical_scans","comparison":"absolute"},
     "contributors":[{"quest":"q1","node":"first"}]}]}]}|} in
  let revision = String.make 40 'a' in
  let pin = {path="blueprints/blueprint.v1.json";sha256=sha256 bytes} in
  let blob = Some {revision;repo_path="docs/quests/q1/" ^ pin.path;mode="100644";bytes} in
  let get = function Ok v -> v | Error es -> assert_failure (String.concat ";" es) in
  let verified = get (verify ~quest:"q1" ~revision ~pin ~blob) in
  let scope node_id = {node_id;components_used=["queue"];
    checks_used=(if node_id="third" then [] else ["queue","scan"]);
    correctness_radius=Some Low;perf_radius=Some Medium} in
  Pinned (get (resolve verified (List.map scope ["first";"second";"third"])))

let review_context () =
  Context_spec.default_for_domains ~repo:"repo" ~today:"2026-12-19" [Backpack.Llm_tool]
  |> Option.get

let grade_basis _ =
  let shared = shared_binding () in
  let obligations node = Grade_evidence.Basis.required_for_node ~quest:"q1" ~node shared in
  assert_equal 1 (List.length (Result.get_ok (obligations "second")));
  assert_equal (Ok []) (obligations "third");
  List.iter (fun s -> assert_bool s (Result.is_error (Store.approved_knobs s)))
    ["grade:\n  required:false";"grade.required:false";"grade:\n\trequired: false"];
  assert_bool "hidden conflict" (Result.is_error (Store.approved_knobs
    "# review\rgrade.required: true\ngrade:\n  required: false\n"));
  assert_equal (Store.approved_knobs "grade:\n  required: false\n")
    (Store.approved_knobs "grade:\r\n  required: false\r\n");
  assert_bool "mapping" (not (Result.get_ok
    (Store.approved_knobs "grade:\n  required: false")).grade_required);
  let nested = "verify:\n  required: true\n  grade.required: false" in
  assert_bool "nested override ignored" (Store.plan_knobs_from_text nested).grade_required;
  assert_bool "reject nested override" (Result.is_error (Store.approved_knobs nested));
  assert_bool "not a boolean" (Result.is_error (Store.approved_knobs "grade:\n  required: false#typo"));
  assert_bool "comment separated" (not (Result.get_ok
    (Store.approved_knobs "grade:\n  required: false # comment")).grade_required);
  let verify text = (Result.get_ok (Store.approved_knobs text)).verify_required in
  assert_bool "dotted false" (not (verify "verify.required: false"));
  assert_bool "dotted true" (verify "verify.required: true");
  List.iter (fun text -> assert_bool text (Result.is_error (Store.approved_knobs text)))
    ["verify: optional\nverify.required: true";"verify.required: true\nverify:\n  required: false"];

  let open Grade_evidence.Basis in
  let r = {repo="repo";quest="q1";node="nd";commit=String.make 40 'b';
    revision=String.make 40 'a';cycle=1;quest_type="default";node_type="default";
    kind=Store.Code;lane="standard";declaration_digest=None;mechanical_from=None;
    executable_digest=Blueprint.sha256 "installed"} in
  let book = {|{"version":1,"quest":"q1","status":"active","title":"Q1","tldr":"summary",
    "bump":"minor","chapters":{"nodes":[{"id":"nd","node":"x.1","title":"Nd",
    "intent":"build","output":"src/x.ml","acceptance":{"objective":"check",
    "prove_by":["test -f x"],"done_when":"checked"}}]}}|} in
  let manifest = {|{"version":1,"repo":"repo","lifecycle":"alpha","execution":{"gate":"./gate"}}|} in
  let r = {r with declaration_digest=Some (Blueprint.sha256 book)} in
  let resolve_case ?(plan=default_plan) ?(spec=Some book) ?(config=Some manifest) request =
    let read revision repo_path =
      let candidate = revision = r.commit in
      let raw = match repo_path with
        | "plans/default.yaml" -> Some (if candidate then "grade.required: false" else plan)
        | "backpack.json" -> config
        | "context.json" when not candidate ->
            Some (Yojson.Safe.to_string (Context_spec.to_json (review_context ())))
        | "docs/quests/q1/quest.json" when candidate ->
            Some (Str.global_replace (Str.regexp_string {|"test -f x"|}) "" book)
        | "docs/quests/q1/quest.json" -> spec
        | _ -> None in
      Ok (Option.map (fun bytes -> Blueprint.{revision;repo_path;bytes;mode="100644"}) raw) in
    resolve ~read request in
  let review = function Ok (Review (_,p)) -> p | Error e -> assert_failure (String.concat ";" e)
    | Ok (Skip _) -> assert_failure "candidate bypassed grading" in
  let p = review (resolve_case r) in
  assert_equal ["test -f x"] p.acceptance;
  (* Structured prove_by.{cmds, checks}: Basis.scope passes only pb_cmds, including empty [] for gate-only nodes *)
  let struct_book = {|{"version":1,"quest":"q1","status":"active","title":"Q1","tldr":"summary",
    "bump":"minor","chapters":{"nodes":[
      {"id":"nd","node":"x.1","title":"Nd","intent":"build","output":"src/x.ml",
       "acceptance":{"objective":"check","prove_by":{"cmds":["dune test"],"checks":["verify edge"]},"done_when":"checked"}},
      {"id":"go","node":"x.2","title":"Go","intent":"build","output":"src/y.ml",
       "acceptance":{"objective":"gate only","prove_by":{"cmds":[],"checks":["verify behavior"]},"done_when":"checked"}}
    ]}}|} in
  let r_struct = {r with declaration_digest=Some (Blueprint.sha256 struct_book)} in
  assert_equal ["dune test"] (review (resolve_case ~spec:(Some struct_book) r_struct)).acceptance;
  assert_equal [] (review (resolve_case ~spec:(Some struct_book) {r_struct with node="go"})).acceptance;
  assert_equal ["plans/default.yaml";"context.json";"docs/quests/q1/quest.json"] p.differences;
  assert_bool "candidate cannot remove the approved owner rule"
    (List.mem "constraints-signoff" p.policy.owners);
  assert_equal [Backpack.Correctness;Backpack.Craft] (List.map fst p.roles);
  let denied x = assert_bool "untrusted" (Result.is_error x) in
  denied (resolve_case ~config:None r);
  denied (resolve_case ~plan:"grade.required: false\ngrade.required: true" r);
  denied (resolve_case {r with revision=""});
  denied (resolve_case {r with lane="micro"});
  denied (resolve_case {r with node="fix";declaration_digest=None});
  denied (resolve_case ~spec:None r);
  let adhoc = {r with declaration_digest=None;cycle=3} in
  let lane previous = (review (resolve_case ~spec:None {adhoc with mechanical_from=previous})).review_lane in
  assert_equal "standard" (lane None);
  assert_equal "standard" (lane (Some 1));
  assert_equal "mechanical_delta" (lane (Some 2));
  (* Two-tier node gate resolution: intermediate gets fast_gate, tail (even with trailing human-actor) & bookless keep full execution.gate *)
  let two_tier_manifest = {|{"version":1,"repo":"repo","lifecycle":"alpha","execution":{"gate":"make check-full","fast_gate":"make check"}}|} in
  let two_tier_book = {|{"version":1,"quest":"q1","status":"active","title":"Q1","tldr":"summary",
    "bump":"minor","chapters":{"nodes":[
      {"id":"mid","node":"m.1","title":"Mid","kind":"code","depends_on":[],"intent":"build","output":"src/a.ml",
       "acceptance":{"objective":"mid","prove_by":{"cmds":[],"checks":["mid ok"]},"done_when":"green"}},
      {"id":"tail","node":"t.1","title":"Tail","kind":"code","depends_on":["mid"],"intent":"finish","output":"src/b.ml",
       "acceptance":{"objective":"tail","prove_by":{"cmds":["make check-full"],"checks":["tail ok"]},"done_when":"green"}},
      {"id":"ack","node":"a.1","title":"Ack","kind":"human-actor","depends_on":["tail"],"intent":"sign","output":"ack",
       "acceptance":{"objective":"ack","prove_by":{"checks":["owner ack"]},"done_when":"approved"}}
    ]}}|} in
  let r_tt = {r with declaration_digest=Some (Blueprint.sha256 two_tier_book)} in
  let p_mid = review (resolve_case ~config:(Some two_tier_manifest) ~spec:(Some two_tier_book) {r_tt with node="mid"}) in
  assert_equal "make check" p_mid.gate;
  assert_equal "make check-full" p_mid.full_gate;
  assert_equal false p_mid.is_tail;
  let p_tail = review (resolve_case ~config:(Some two_tier_manifest) ~spec:(Some two_tier_book) {r_tt with node="tail"}) in
  assert_equal "make check-full" p_tail.gate;
  assert_equal "make check-full" p_tail.full_gate;
  assert_equal true p_tail.is_tail;
  (* mechanical_delta on tail preserves full gate and is_tail=true *)
  let p_tail_delta = review (resolve_case ~config:(Some two_tier_manifest) ~spec:(Some two_tier_book)
    {r_tt with node="tail"; cycle=2; mechanical_from=Some 1}) in
  assert_equal "mechanical_delta" p_tail_delta.review_lane;
  assert_equal "make check-full" p_tail_delta.gate;
  assert_equal true p_tail_delta.is_tail;
  (* Bookless quest fails closed to full execution.gate even when fast_gate is set *)
  let p_bookless = review (resolve_case ~config:(Some two_tier_manifest) ~spec:None adhoc) in
  assert_equal "make check-full" p_bookless.gate;
  assert_equal true p_bookless.is_tail;
  (* Single-tier repo keeps full gate on intermediate node while pinning is_tail=false *)
  let p_single_mid = review (resolve_case ~config:(Some manifest) ~spec:(Some two_tier_book) {r_tt with node="mid"}) in
  assert_equal "./gate" p_single_mid.gate;
  assert_equal "./gate" p_single_mid.full_gate;
  assert_equal false p_single_mid.is_tail;
  assert_bool "approved skip needs no manifest"
    (match resolve_case ~config:None ~plan:"grade.required: false" r with Ok (Skip _) -> true | _ -> false)

let grade_decision _ =
  let open Grade_evidence in
  let expected = Workload_evidence.{binding="attempt";revision=String.make 40 'b';
    baseline=Some (String.make 40 'a')} in
  let major = {severity="major";rule="bug";owner_class=false;mechanical=true;detail="bug"} in
  let minor = {major with severity="minor";mechanical=false;rule="nit"} in
  let answer verdict findings = {role=Backpack.Correctness;binding="desk";verdict;findings;
    assumption="a";probe="p";observation="o";uncertainty="u";
    proof=Source {path="a";first=1;last=1;excerpt="x"}} in
  let ship = answer "ship" [minor] and fix = answer "needs_fix" [major;minor] in
  let doc = review_context () in
  let policy = Basis.rule_policy (Some doc) in
  let decide ?(checks=["a",true]) ?(gate_passed=true) ?(required=[]) ?workload a =
    aggregate ~support_errors:[] ~policy ~roles:[Backpack.Correctness] ~acceptance:["a"] ~checks ~gate_passed
      ~required ~expected ~workload [a] in
  let d = Result.get_ok (decide ship) in
  assert_equal ("ship",false) (d.outcome,d.all_mechanical);
  let d = Result.get_ok (decide fix) in
  assert_equal ("needs_fix",true,["bug";"nit"]) (d.outcome,d.all_mechanical,d.rules);
  assert_bool "flags cannot override" (Result.is_error (assert_flags d ~verdict:(Some "ship")
    ~verify:None ~mechanical:false ~rules:None));
  assert_equal (Error (Owner_class [])) (decide (answer "needs_fix" [{major with owner_class=true}]));
  let signoff = {major with rule="constraints-signoff";severity="critical"} in
  let owner_fix = answer "needs_fix" [signoff] in
  assert_equal ~msg:"approved owner rule cannot become a mechanical fix"
    (Error (Owner_class [])) (decide owner_fix);
  assert_equal ~msg:"approved owner rule cannot become an advisory"
    (Error (Owner_class ["severity mismatch: constraints-signoff"]))
    (decide (answer "ship" [{signoff with severity="minor"}]));
  let rule = List.hd (Option.get doc.grading).gc_rules in
  let downgraded = {minor with rule=rule.r_id} in
  assert_equal (Error (Invalid_proof ["severity mismatch: " ^ rule.r_id]))
    (decide (answer "ship" [downgraded]));
  let empty = Result.get_ok (decide (answer "ship" [])) in
  assert_bool "no mechanical waiver without blockers" (Result.is_error
    (assert_flags empty ~verdict:None ~verify:None ~mechanical:true ~rules:None));
  let craft = {(answer "needs_fix" [{major with rule="craft.issue";mechanical=false}])
               with role=Backpack.Craft} in
  let mixed = Result.get_ok (aggregate ~support_errors:[] ~policy ~roles:[Backpack.Correctness;Backpack.Craft]
    ~acceptance:["a"] ~checks:["a",true] ~gate_passed:true ~required:[] ~expected
    ~workload:None [fix;craft]) in
  assert_equal ("needs_fix",false) (mixed.outcome,mixed.all_mechanical);
  assert_bool "inconsistent" (Result.is_error (decide (answer "ship" [major])));
  assert_equal (Error (Invalid_proof ["missing acceptance: a"])) (decide ~checks:[] fix);
  assert_equal
    (Error (Invalid_proof ["missing acceptance: a"; "unexpected acceptance: b"]))
    (decide ~checks:["b", true] ship);
  assert_equal
    (Error (Invalid_proof ["duplicate acceptance: a"]))
    (decide ~checks:["a", true; "a", true] ship);
  (* Gate-only code node: acceptance=[] ships when gate passes *)
  let gate_only_ok = Result.get_ok
    (aggregate ~support_errors:[] ~policy ~roles:[Backpack.Correctness]
       ~acceptance:[] ~checks:[] ~gate_passed:true ~required:[] ~expected ~workload:None [ship]) in
  assert_equal ("ship", "pass") (gate_only_ok.outcome, gate_only_ok.verification);
  let failed = Result.get_ok (decide ~gate_passed:false fix) in
  assert_equal ("fail",false) (failed.verification,failed.all_mechanical);
  let required = Result.get_ok (Basis.required_for_node ~quest:"q1" ~node:"second" (shared_binding ())) in
  let o = List.hd required in
  let series ~phase ~check ~digest first second =
    let side value = Printf.sprintf {|{"fixture":"%s","environment":"%s","phase":"%s",
      "operation":"read","concurrency":2,"offered":[{"operation":"read","count":5}],"value":%d}|}
      (String.make 64 'a') (String.make 64 'b') phase value in
    Printf.sprintf {|{"quest":"q1","component":"queue","check":"%s","definition_digest":"%s",
      "unit":"count","pairs":[{"index":1,"baseline":%s,"candidate":%s},
      {"index":2,"baseline":%s,"candidate":%s}]}|} check digest
      (side 50) (side first) (side 50) (side second) in
  let envelope ?(baseline=String.make 40 'a') samples =
    Printf.sprintf {|{"binding":"attempt","revision":"%s","baseline":"%s","series":[%s]}|}
      expected.revision baseline (String.concat "," samples) in
  let packet ?(digest=o.definition_digest) ?baseline ?(extra=[]) n =
    let cold = series ~phase:"cold" ~check:"scan" ~digest 101 n in
    envelope ?baseline (cold :: extra) in
  let warm = Workload.{key=("q1","queue","warm_scan");definition_digest=Blueprint.sha256 "warm";
    definition={o.definition with check_id="warm_scan";
      workload={o.definition.workload with phase=Blueprint.Warm}}} in
  let pass = series ~phase:"warm" ~check:"warm_scan" ~digest:warm.definition_digest 50 50 in
  let warm_only = Result.get_ok (decide ~required:[warm] ~workload:(envelope [pass]) ship) in
  assert_equal ~msg:"warm alone clears the budget" ("ship","pass")
    (warm_only.outcome,warm_only.verification);
  let recovery = {o.definition with workload={o.definition.workload with phase=Blueprint.Recovery}} in
  let sample = Workload_evidence.{fixture="fx";environment="env";phase=Blueprint.Recovery;
    operation="read";concurrency=2;offered=["read",5];value=Count 50} in
  assert_bool "missing recovery timing" (not (Observations.recovery recovery sample None));
  assert_bool "reversed timing" (not (Observations.recovery recovery sample (Some (5,3))));
  assert_bool "ordered recovery" (Observations.recovery recovery sample (Some (3,5)));
  let combined = packet ~extra:[pass] 101 in
  assert_equal (Error (Invalid_proof ["missing recovery timing";"q1/queue/scan: breach"]))
    (aggregate ~policy ~support_errors:["missing recovery timing"] ~roles:[Backpack.Correctness]
      ~acceptance:["a"] ~checks:["a",true] ~gate_passed:true ~required:(warm::required)
      ~expected ~workload:(Some combined) [ship]);
  let both = Result.get_ok (decide ~required:(warm::required) ~workload:combined ship) in
  let persisted = workload_json both.workload_report |> Yojson.Safe.to_string |> Yojson.Safe.from_string in
  let result name = Yojson.Safe.Util.to_list persisted |> List.find (fun row ->
    Util.get_str row "check" "" = name) in
  assert_equal (`List []) (Util.member "breaches" (result "warm_scan"));
  assert_equal (`List [`Int 1;`Int 2]) (Util.member "breaches" (result "scan"));
  let first = List.hd (Yojson.Safe.Util.to_list (Util.member "samples" (result "scan"))) in
  assert_equal (`Int 101) (Util.member "candidate" first);
  assert_equal ~msg:"warm pass cannot mask cold breach" ("needs_fix","fail")
    (both.outcome,both.verification);
  assert_equal (Error (Owner_class ["q1/queue/scan: noisy";"q1/queue/scan: breach"]))
    (decide ~required ~workload:(packet 99) owner_fix);
  let run workload = decide ~required ~workload ship in
  let breach = Result.get_ok (run (packet 101)) in
  assert_equal ("needs_fix","fail",false) (breach.outcome,breach.verification,breach.all_mechanical);
  assert_bool "definition" (Result.is_error (run (packet ~digest:"other" 101)));
  assert_bool "baseline" (Result.is_error (run (packet ~baseline:expected.revision 101)));
  match run (packet 99) with
  | Error (Invalid_proof errors) -> assert_bool "noise retains breach"
      (List.mem "q1/queue/scan: breach" errors && List.mem "q1/queue/scan: noisy" errors)
  | _ -> assert_failure "noisy proof accepted"

let grade_observations _ =
  let open Grade_evidence.Observations in
  let header = "receipt 1234567 fix: gate" in
  let delta = "tests: 1 file(s) changed (+2/-0 lines under test/)" in
  let expected = {header;delta;green=None;na=None} in
  let command = "./scripts/receipt" in
  let table = "ext\tfixture\trun\t5\t0\t-\textensions/bp3/test/*,test/suites.tsv\n" in
  List.iter (fun path -> assert_equal (Ok true) (suite_selected ~table [path]))
    ["test/suites.tsv";"extensions/bp3/test/fsm.test.ts"];
  assert_equal (Ok false) (suite_selected ~table ["test/unclaimed.txt"]);
  let gate = {command;exit=0;output="";checks=[];probe=false} in
  let ok = {gate with command="./check";checks=["./check"]} in
  let failed = {ok with checks=[];exit=1} in
  let verify_runs = mandatory ~gate:command ~command ~acceptance:["./check"] in
  assert_equal (Ok ["./check",true]) (verify_runs [gate;ok]);
  assert_equal (Error ["duplicate acceptance: ./check"; "missing acceptance: ./check"])
    (verify_runs [gate;failed;ok]);
  assert_equal (Error ["duplicate acceptance: ./check"])
    (verify_runs [gate;ok;ok]);
  assert_equal (Error ["unexpected acceptance: ./other"])
    (mandatory ~gate:command ~command ~acceptance:["./check"]
       [gate; {gate with command="./other"; checks=["./other"]}]);
  assert_equal (Ok [])
    (mandatory ~gate:"make check-full" ~command ~acceptance:[] [gate]);
  let run exit rc red = {gate with exit; output=String.concat "\n"
    [header;"check-full: rc="^rc^" result";"red-first: "^red;delta;""]} in
  let verify = receipt_result expected in
  let reject x = assert_bool "not a measurement" (Result.is_error (verify x)) in
  assert_equal (Ok true) (verify (run 0 "0" "red (ocaml)"));
  assert_equal (Ok false) (verify (run 1 "2" "red (ocaml)"));
  assert_equal (Ok false) (verify (run 1 "0" "FAIL (changed tests passed on parent abc1234)"));
  reject (run 0 "2" "red (ocaml)");
  reject (run 1 "0" "red (ocaml)");
  reject (run 0 "0" "n/a (no test files changed)");
  reject {gate with exit=2;output="receipt: another ./scripts/receipt is already running"};
  reject {gate with output="GATE: exit 0"};
  let files = ["gate",Blueprint.sha256 "pass"] in
  assert_bool "changed after retention" (Result.is_error (collect ~hashes:files ~read:(fun _ -> Ok "fail")));
  assert_equal (Ok true) (gate_result ~command:"./host" ~receipt:None {gate with command="./host"});
  assert_bool "gate label alone" (Result.is_error (gate_result ~command:"./host" ~receipt:None gate));
  (* Ticket #175: exact 'opam exec -- <gate>' alias coverage and symmetric inspect guard *)
  assert_bool "covers literal gate" (covers_gate ~gate:"make check-full" "make check-full");
  assert_bool "covers bare opam exec gate" (covers_gate ~gate:"make check-full" "opam exec -- make check-full");
  assert_bool "rejects switch-altering opam exec"
    (not (covers_gate ~gate:"make check-full" "opam exec --switch=other -- make check-full"));
  assert_bool "rejects no-switch opam exec"
    (not (covers_gate ~gate:"make check-full" "opam exec --no-switch -- make check-full"));
  assert_bool "rejects non-gate opam exec"
    (not (covers_gate ~gate:"make check-full" "opam exec -- make check"));
  let opam_gate = "opam exec -- make check-full" in
  let opam_receipt = {gate with checks=[opam_gate]} in
  assert_equal (Ok [opam_gate, true])
    (mandatory ~gate:"make check-full" ~command ~acceptance:[opam_gate] [opam_receipt]);
  assert_equal (Ok ["make check-full", true; opam_gate, true])
    (mandatory ~gate:"make check-full" ~command
       ~acceptance:["make check-full"; opam_gate]
       [{gate with checks=["make check-full"; opam_gate]}]);
  assert_bool "extra whitespace in opam exec not aliased"
    (not (covers_gate ~gate:"make check-full" "opam exec  -- make check-full"));
  assert_bool "switch-altering opam exec not covered by receipt"
    (Result.is_error (mandatory ~gate:"make check-full" ~command
       ~acceptance:["opam exec --switch=other -- make check-full"]
       [{gate with checks=["opam exec --switch=other -- make check-full"]}]));
  assert_bool "non-gate opam exec not covered by receipt"
    (Result.is_error (mandatory ~gate:"make check-full" ~command
       ~acceptance:["opam exec -- make check"]
       [{gate with checks=["opam exec -- make check"]}]));
  let receipt_pass = run 0 "0" "red (ocaml)" in
  let receipt_opam = {receipt_pass with checks=[opam_gate]} in
  let probe_run = {command="./probe"; exit=0; output="ok\n"; checks=[]; probe=true} in
  let ans : Grade_evidence.challenge = {
    role=Backpack.Correctness; binding="/desk"; verdict="ship"; findings=[];
    assumption="a"; probe="p"; observation="o"; uncertainty="u";
    proof=Grade_evidence.Source {path="f.ml"; first=1; last=1; excerpt="let x = 1"};
  } in
  let launches = [Grade_evidence.{specialist=Backpack.Correctness; model="flash"; digest="d1"; child="c1"}] in
  let packet = Grade_evidence.{binding_id="b1"; results=[{child_id="c1"; brief_digest="d1"; answer=ans}]} in
  let blob = function "f.ml" -> Some "let x = 1\n" | _ -> None in
  let req : Grade_evidence.Basis.request = {
    repo="/repo"; quest="q"; node="n"; commit=String.make 40 'a'; cycle=1;
    revision=String.make 40 'b'; quest_type="default"; node_type="";
    kind=Store.Code; lane="standard"; declaration_digest=None;
    mechanical_from=None; executable_digest=String.make 64 'c';
  } in
  let mk_review acceptance : Grade_evidence.Basis.review = {
    policy={owners=[]; severities=[]}; request=req; gate="make check-full";
    full_gate="make check-full"; is_tail=true;
    review_lane="standard"; roles=[Backpack.Correctness, Backpack.Flash];
    acceptance; approved=Blueprint.Unpinned; required=[];
    contract_digest=String.make 64 'd'; differences=[];
  } in
  (match inspect ~binding:"b1" ~desk:"/desk" ~blob ~previous:[] ~launches ~packet
           ~runs:[receipt_opam; probe_run] ~review:(mk_review [opam_gate])
           ~command ~receipt:(Some expected) with
   | Ok (_, true, checks) -> assert_equal [opam_gate, true] checks
   | _ -> assert_failure "expected inspect Ok when receipt covers opam exec -- make check-full");
  let dup_alias_in_others = {gate with command=opam_gate; checks=[]} in
  assert_equal (Error ["invalid acceptance or missing probe"])
    (inspect ~binding:"b1" ~desk:"/desk" ~blob ~previous:[] ~launches ~packet
       ~runs:[receipt_pass; dup_alias_in_others; probe_run] ~review:(mk_review [])
       ~command ~receipt:(Some expected));
  let dup_claimed_in_others = {gate with command=opam_gate; checks=[opam_gate]} in
  assert_bool "duplicate opam exec gate in others rejected even when in acceptance"
    (Result.is_error
       (inspect ~binding:"b1" ~desk:"/desk" ~blob ~previous:[] ~launches ~packet
          ~runs:[receipt_opam; dup_claimed_in_others; probe_run] ~review:(mk_review [opam_gate])
          ~command ~receipt:(Some expected)))

let grade_roles _ =
  let open Grade_evidence in
  let raw = {|{"role":"craft","binding":"/desk","verdict":"ship","findings":[],
    "assumption":"caller can skip validation","probe":"trace both branches",
    "observation":"both branches call check","uncertainty":"other callers",
    "proof":{"kind":"source","path":"lib.ml","first":2,"last":3,"excerpt":"  check x\n  check y"}}|} in
  let decode_one = Json_decode.run_string challenge in
  let craft = Result.get_ok (decode_one raw) in
  assert_bool "duplicate field" (Result.is_error (decode_one
    (String.sub raw 0 (String.length raw - 1) ^ {|,"role":"craft"}|})));
  let make specialist child digest = {specialist;child;digest;model="flash"} in
  let dispatch = [make Correctness "a" "one"; make Craft "b" "two"] in
  let c = {answer={craft with role=Correctness};child_id="a";brief_digest="one"} in
  let b = {answer=craft;child_id="b";brief_digest="two"} in
  let check ?(previous=[]) results =
    verify ~binding:"attempt" ~desk:"/desk" ~dispatch ~previous
      ~blob:(function "lib.ml" -> Some "let f =\n  check x\n  check y\n" | _ -> None)
      ~captured:(fun _ -> true) {binding_id="attempt";results} in
  assert_bool "real trace" (Result.is_ok (check [b;c]));
  let packet first second =
    let correctness = Str.global_replace (Str.regexp_string "\"craft\"") "\"correctness\"" raw in
    Printf.sprintf {|{"binding":"attempt","results":[
      {"child_id":"%s","brief_digest":"one","answer":%s},
      {"child_id":"%s","brief_digest":"two","answer":%s}]}|} first correctness second raw
    |> Json_decode.run_string decode |> Result.get_ok in
  assert_equal {binding_id="attempt";results=[c;b]} (packet "a" "b");
  assert_equal (Error "invalid_proof") (check (packet "b" "a").results);
  assert_equal (Error "missing") (check [c]);
  assert_equal (Error "duplicate") (check [c;b;b]);
  assert_equal (Error "replay") (check ~previous:["b"] [c;b]);
  assert_equal (Error "unexpected_role") (check [c;{b with answer={craft with role=Red_chair}}]);
  assert_equal (Error "duplicate") (check [c;{b with child_id="a"}]);
  assert_equal (Error "invalid_proof") (check [c;{b with brief_digest="one"}]);
  let reject proof = assert_equal (Error "invalid_proof")
    (check [c;{b with answer={craft with proof}}]) in
  reject (Run {command="test";exit=0;output="ok";receipt="ok"});
  reject (Source {path="lib.ml";first=2;last=3;excerpt="check x\n  check y"})
let case_geometric_cycle_cap_fold_and_overflow _ =
  (* 1. Pure doubling math: base 10, nondefault 3 & 1, direct 0, overflow saturation *)
  assert_equal ~printer:string_of_int 10 (Store.effective_cycle_cap ~base_cap:10 ~cap_resumes:0);
  assert_equal ~printer:string_of_int 20 (Store.effective_cycle_cap ~base_cap:10 ~cap_resumes:1);
  assert_equal ~printer:string_of_int 40 (Store.effective_cycle_cap ~base_cap:10 ~cap_resumes:2);
  assert_equal ~printer:string_of_int 80 (Store.effective_cycle_cap ~base_cap:10 ~cap_resumes:3);
  assert_equal ~printer:string_of_int 3 (Store.effective_cycle_cap ~base_cap:3 ~cap_resumes:0);
  assert_equal ~printer:string_of_int 6 (Store.effective_cycle_cap ~base_cap:3 ~cap_resumes:1);
  assert_equal ~printer:string_of_int 12 (Store.effective_cycle_cap ~base_cap:3 ~cap_resumes:2);
  assert_equal ~printer:string_of_int 24 (Store.effective_cycle_cap ~base_cap:3 ~cap_resumes:3);
  assert_equal ~printer:string_of_int 0 (Store.effective_cycle_cap ~base_cap:0 ~cap_resumes:0);
  assert_equal ~printer:string_of_int 0 (Store.effective_cycle_cap ~base_cap:0 ~cap_resumes:5);
  assert_equal ~printer:string_of_int max_int (Store.effective_cycle_cap ~base_cap:10 ~cap_resumes:100);
  assert_equal ~printer:string_of_int max_int (Store.effective_cycle_cap ~base_cap:((max_int / 2) + 1) ~cap_resumes:1);
  (* 2. Ledger fold: only human resume from cycle_cap block doubles; manual block, non-human resume, duplicate resume, dep edits do not *)
  let ev_line fs = line fs in
  let ledger = text [
    ev_line [ jstr "edge" "create"; jstr "to" "todo"; jint "cycle" 1; jstr "decider" "agent" ];
    (* Manual block + human resume must NOT double *)
    ev_line [ jstr "edge" "block"; jstr "from" "todo"; jstr "to" "blocked"; jint "cycle" 1; jstr "block_kind" "manual"; jstr "reason" "manual pause"; jstr "decider" "agent" ];
    ev_line [ jstr "edge" "resume"; jstr "from" "blocked"; jstr "to" "todo"; jint "cycle" 1; jstr "decider" "human" ];
    (* Cap block via grade + dep edit while blocked + non-human resume attempt (ignored) + human resume -> doubles to 1 *)
    ev_line [ jstr "edge" "handoff"; jstr "from" "todo"; jstr "to" "handed_off"; jint "cycle" 10; jstr "commit" "c10"; jstr "decider" "agent" ];
    ev_line [ jstr "edge" "grade"; jstr "from" "handed_off"; jstr "to" "blocked"; jint "cycle" 10; jstr "verdict" "needs_fix"; jstr "block_kind" "cycle_cap"; jstr "reason" "cap 10"; jstr "decider" "agent" ];
    ev_line [ jstr "edge" "dep"; jstr "from" "blocked"; jstr "to" "blocked"; jint "cycle" 10; jstr "reason" "dep tweak"; jstr "decider" "agent" ];
  ] in
  let s_blocked = fold ledger in
  assert_bool "dep edit preserves cycle_cap block kind" s_blocked.Store.blocked_by_cycle_cap;
  assert_equal ~printer:Fun.id "cap 10" s_blocked.Store.blocked_reason;
  assert_equal ~printer:string_of_int 0 s_blocked.Store.cycle_cap_resumes;
  let (_, eff_b, next_b) = Store.cap_info_of_base ~base_cap:10 s_blocked in
  assert_equal ~printer:string_of_int 10 eff_b;
  assert_equal (Some 20) next_b;
  (* Non-human resume in raw ledger never doubles *)
  let s_agent_res = fold (ledger ^ "\n" ^ ev_line [ jstr "edge" "resume"; jstr "from" "blocked"; jstr "to" "todo"; jint "cycle" 11; jstr "decider" "agent" ]) in
  assert_equal ~printer:string_of_int 0 s_agent_res.Store.cycle_cap_resumes;
  (* Human resume from cycle_cap block doubles 10 -> 20; duplicate resume in todo does not double again *)
  let ledger2 = ledger ^ "\n" ^ text [
    ev_line [ jstr "edge" "resume"; jstr "from" "blocked"; jstr "to" "todo"; jint "cycle" 11; jstr "decider" "human" ];
    ev_line [ jstr "edge" "resume"; jstr "from" "todo"; jstr "to" "todo"; jint "cycle" 11; jstr "decider" "human" ];
  ] in
  let s_res1 = fold ledger2 in
  let s_res1_replay = fold ledger2 in
  assert_equal ~printer:string_of_int 1 s_res1.Store.cycle_cap_resumes;
  assert_equal ~printer:string_of_int 1 s_res1_replay.Store.cycle_cap_resumes;
  assert_bool "cleared after resume" (not s_res1.Store.blocked_by_cycle_cap);
  let (_, eff_r1, next_r1) = Store.cap_info_of_base ~base_cap:10 s_res1 in
  assert_equal ~printer:string_of_int 20 eff_r1;
  assert_equal (Some 20) next_r1;
  (* Legacy grade->blocked line without block_kind still counts as cycle_cap *)
  let ledger3 = ledger2 ^ "\n" ^ text [
    ev_line [ jstr "edge" "handoff"; jstr "from" "todo"; jstr "to" "handed_off"; jint "cycle" 20; jstr "commit" "c20"; jstr "decider" "agent" ];
    ev_line [ jstr "edge" "grade"; jstr "from" "handed_off"; jstr "to" "blocked"; jint "cycle" 20; jstr "verdict" "needs_fix"; jstr "decider" "agent" ];
    ev_line [ jstr "edge" "resume"; jstr "from" "blocked"; jstr "to" "todo"; jint "cycle" 21; jstr "decider" "human" ];
  ] in
  let s_res2 = fold ledger3 in
  assert_equal ~printer:string_of_int 2 s_res2.Store.cycle_cap_resumes;
  let (_, eff_r2, next_r2) = Store.cap_info_of_base ~base_cap:10 s_res2 in
  assert_equal ~printer:string_of_int 40 eff_r2;
  assert_equal (Some 40) next_r2;
  (* Landed node has next_escalation_cycle = None *)
  let s_landed = fold (ledger3 ^ "\n" ^ ev_line [ jstr "edge" "grade"; jstr "from" "handed_off"; jstr "to" "landed"; jint "cycle" 21; jstr "verdict" "ship"; jstr "decider" "agent" ]) in
  let (_, eff_l, next_l) = Store.cap_info_of_base ~base_cap:10 s_landed in
  assert_equal ~printer:string_of_int 40 eff_l;
  assert_equal None next_l

let () =
  run_test_tt_main
    ("store" >::: [
       "grade_basis" >:: grade_basis;
       "grade_decision" >:: grade_decision;
       "grade_observations" >:: grade_observations;
       "grade_roles" >:: grade_roles;
       "case_fold_walks_create_handoff_grade_land_one_prefix_at_a_time" >:: case_fold_walks_create_handoff_grade_land_one_prefix_at_a_time;
       "case_fold_reads_a_legacy_submitted_line_as_handed_off" >:: case_fold_reads_a_legacy_submitted_line_as_handed_off;
       "case_fold_maps_legacy_review_and_check_edges_to_grade_and_verify" >:: case_fold_maps_legacy_review_and_check_edges_to_grade_and_verify;
       "case_fold_resets_both_verdicts_on_a_new_handoff" >:: case_fold_resets_both_verdicts_on_a_new_handoff;
       "case_fold_clears_the_bound_commit_and_both_verdicts_on_resume" >:: case_fold_clears_the_bound_commit_and_both_verdicts_on_resume;
       "case_fold_captures_reason_checkpoint_and_since_on_blocked" >:: case_fold_captures_reason_checkpoint_and_since_on_blocked;
       "case_fold_resets_both_verdicts_on_a_legacy_submit_like_a_handoff" >:: case_fold_resets_both_verdicts_on_a_legacy_submit_like_a_handoff;
       "case_fold_clears_both_verdicts_on_needs_fix_even_with_a_passing_verify" >:: case_fold_clears_both_verdicts_on_needs_fix_even_with_a_passing_verify;
       "case_fold_lets_a_failed_verify_edge_void_an_earlier_ship" >:: case_fold_lets_a_failed_verify_edge_void_an_earlier_ship;
       QCheck_ounit.to_ounit2_test law_fold_refuses_a_ledger_with_any_non_json_line_with_E_INVALID_PLAN;
       QCheck_ounit.to_ounit2_test law_fold_reads_a_wrong_typed_field_as_if_it_were_absent;
       "case_fold_clears_both_verdicts_on_a_ship_cast_whose_verify_failed" >:: case_fold_clears_both_verdicts_on_a_ship_cast_whose_verify_failed;
       "case_fold_reads_plan_types_from_pre_rename_create_keys" >:: case_fold_reads_plan_types_from_pre_rename_create_keys;
       "case_fold_reads_depends_on_with_legacy_exp_ids_as_node_ids" >:: case_fold_reads_depends_on_with_legacy_exp_ids_as_node_ids;
       "char_fold_moves_state_on_an_unknown_edge_that_carries_a_to_field" >:: char_fold_moves_state_on_an_unknown_edge_that_carries_a_to_field;
       "char_fold_keeps_the_previous_cycle_when_cycle_is_not_an_int" >:: char_fold_keeps_the_previous_cycle_when_cycle_is_not_an_int;
       "char_fold_takes_the_cycle_from_an_event_line_that_carries_one" >:: char_fold_takes_the_cycle_from_an_event_line_that_carries_one;
       "char_fold_refuses_a_malformed_json_line_with_E_INVALID_PLAN" >:: char_fold_refuses_a_malformed_json_line_with_E_INVALID_PLAN;
       QCheck_ounit.to_ounit2_test law_fold_ignores_event_lines_spliced_anywhere_in_a_ledger;
       "case_ledger_line_writes_null_commit_and_verdict_when_absent" >:: case_ledger_line_writes_null_commit_and_verdict_when_absent;
       QCheck_ounit.to_ounit2_test law_ledger_line_decodes_back_to_the_same_fields_it_encoded;
       "case_legal_edges_name_the_moves_each_state_allows" >:: case_legal_edges_name_the_moves_each_state_allows;
       "case_valid_slug_accepts_lowercase_kebab_and_refuses_everything_else" >:: case_valid_slug_accepts_lowercase_kebab_and_refuses_everything_else;
       "case_check_slug_refuses_an_invalid_slug_with_E_USAGE" >:: case_check_slug_refuses_an_invalid_slug_with_E_USAGE;
       "case_check_creatable_refuses_a_reserved_door_slug_with_E_USAGE" >:: case_check_creatable_refuses_a_reserved_door_slug_with_E_USAGE;
       "case_canon_node_id_maps_exp_ids_and_leaves_other_ids_alone" >:: case_canon_node_id_maps_exp_ids_and_leaves_other_ids_alone;
       QCheck_ounit.to_ounit2_test law_canon_node_id_undoes_legacy_node_id_for_every_node_id;
       "case_parse_version_reads_dotted_numbers_and_falls_back_to_zero" >:: case_parse_version_reads_dotted_numbers_and_falls_back_to_zero;
       "case_version_cmp_orders_numerically_and_pads_missing_parts_with_zero" >:: case_version_cmp_orders_numerically_and_pads_missing_parts_with_zero;
       QCheck_ounit.to_ounit2_test law_version_cmp_agrees_with_numeric_order_after_zero_padding;
       QCheck_ounit.to_ounit2_test law_version_cmp_is_a_total_order;
       QCheck_ounit.to_ounit2_test law_sched_waves_place_every_dep_in_an_earlier_wave;
       "case_sched_waves_count_landed_deps_as_done" >:: case_sched_waves_count_landed_deps_as_done;
       "case_sched_waves_count_a_deleted_dep_as_done_and_hold_back_an_in_flight_one" >:: case_sched_waves_count_a_deleted_dep_as_done_and_hold_back_an_in_flight_one;
       "case_sched_waves_sort_each_wave_and_never_place_a_node_with_a_dangling_dep" >:: case_sched_waves_sort_each_wave_and_never_place_a_node_with_a_dangling_dep;
       "case_sched_starved_names_the_todo_dependents_of_a_blocked_node" >:: case_sched_starved_names_the_todo_dependents_of_a_blocked_node;
       "case_dep_cycle_through_names_the_cycle_it_closes" >:: case_dep_cycle_through_names_the_cycle_it_closes;
       "case_missing_ancestors_flags_only_diverged_landed_deps_with_commits" >:: case_missing_ancestors_flags_only_diverged_landed_deps_with_commits;
       QCheck_ounit.to_ounit2_test law_missing_ancestors_never_flags_deleted_or_commitless_deps;
       QCheck_ounit.to_ounit2_test law_dep_cycle_through_finds_no_cycle_in_a_dag;
       "case_days_from_civil_matches_known_dates" >:: case_days_from_civil_matches_known_dates;
       "case_ts_epoch_parses_utc_timestamps_and_refuses_other_shapes" >:: case_ts_epoch_parses_utc_timestamps_and_refuses_other_shapes;
       QCheck_ounit.to_ounit2_test law_ts_epoch_reads_back_the_second_now_ts_wrote;
       "case_timing_of_text_derives_wall_wait_and_dwell_from_timestamps" >:: case_timing_of_text_derives_wall_wait_and_dwell_from_timestamps;
       "case_timing_of_text_counts_the_first_handoff_and_reads_a_legacy_submit_as_one" >:: case_timing_of_text_counts_the_first_handoff_and_reads_a_legacy_submit_as_one;
       "case_parse_icebox_entry_reads_frontmatter_title_and_treats_null_promoted_as_none" >:: case_parse_icebox_entry_reads_frontmatter_title_and_treats_null_promoted_as_none;
       "case_icebox_matches_needs_every_term_case_insensitively" >:: case_icebox_matches_needs_every_term_case_insensitively;
       "case_parse_icebox_json_and_select_dedup_prefers_json" >:: case_parse_icebox_json_and_select_dedup_prefers_json;
       "case_plan_knobs_read_the_default_plan_as_one_round_grade_and_verify_required" >:: case_plan_knobs_read_the_default_plan_as_one_round_grade_and_verify_required;
       "case_plan_knobs_refuse_stages_and_edges_keys_with_E_INVALID_PLAN" >:: case_plan_knobs_refuse_stages_and_edges_keys_with_E_INVALID_PLAN;
       "case_plan_knobs_default_to_one_round_and_read_verify_none_as_optional" >:: case_plan_knobs_default_to_one_round_and_read_verify_none_as_optional;
       "case_plan_knobs_parse_land_auto_and_manual" >:: case_plan_knobs_parse_land_auto_and_manual;
       "case_fold_reads_two_edge_auto_land_and_timing" >:: case_fold_reads_two_edge_auto_land_and_timing;
       "case_plan_knobs_scope_required_false_to_its_own_section" >:: case_plan_knobs_scope_required_false_to_its_own_section;
       "case_node_kind_roundtrip_and_legal_edges" >:: case_node_kind_roundtrip_and_legal_edges;
       "case_decider_of_string_maps_human_and_yolo_and_defaults_agent" >:: case_decider_of_string_maps_human_and_yolo_and_defaults_agent;
       "case_protected_violations_blocks_locked_paths_unless_allowed" >:: case_protected_violations_blocks_locked_paths_unless_allowed;
       "case_fold_reads_node_kind_and_human_gate_yolo_approval" >:: case_fold_reads_node_kind_and_human_gate_yolo_approval;
       "case_doc_only_violations_enforces_docs_prefix_and_todo_node_md" >:: case_doc_only_violations_enforces_docs_prefix_and_todo_node_md;
       "case_fold_reads_explore_target_max_iterations_iterate_count_and_outcome" >:: case_fold_reads_explore_target_max_iterations_iterate_count_and_outcome;
       "case_fold_reads_the_exp_era_sample_with_submitted_edges_as_landed_in_cycle_1" >:: case_fold_reads_the_exp_era_sample_with_submitted_edges_as_landed_in_cycle_1;
       "case_fold_reads_the_graph_era_sample_as_landed_after_four_cycles" >:: case_fold_reads_the_graph_era_sample_as_landed_after_four_cycles;
       "case_fold_reads_the_quest_era_sample_as_landed_in_cycle_1" >:: case_fold_reads_the_quest_era_sample_as_landed_in_cycle_1;
       "case_history_of_text_folds_revisions_grades_cycles_and_legacy_edges" >:: case_history_of_text_folds_revisions_grades_cycles_and_legacy_edges;
       QCheck_ounit.to_ounit2_test law_history_of_text_preserves_order_and_graded_cycles;
       "case_store_db_quest_node_crud_and_atomic_rollback" >:: case_store_db_quest_node_crud_and_atomic_rollback;
       "case_consume_grade" >:: case_consume_grade;
       "case_review_reservations" >:: case_review_reservations;
       "case_store_db_seq_cas_and_statusline_cache" >:: case_store_db_seq_cas_and_statusline_cache;
       "case_store_db_commit_changes_none_not_cached" >:: case_store_db_commit_changes_none_not_cached;
       "case_geometric_cycle_cap_fold_and_overflow" >:: case_geometric_cycle_cap_fold_and_overflow;
       QCheck_ounit.to_ounit2_test law_store_db_seq_cas_enforces_exact_sequence;
       QCheck_ounit.to_ounit2_test law_store_db_ledger_fold_parity;
       QCheck_ounit.to_ounit2_test law_store_db_commit_changes_cache_immutable;
     ])
