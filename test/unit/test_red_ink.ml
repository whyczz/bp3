(* Unit + QCheck2 tests for src/red_ink/red_ink.ml (fsm.1, Ticket #35):
   pure event fold, 5/8-turn + 2-pivot + 2-back breaker, Slice-1 no auto-pivot,
   post-Slice-1 auto-pivot, empty owner-quote refusal, recursive map slice
   expansion, flat normalized baseline_rewrite_ratio, and hooks phase tagging. *)
open OUnit2

let expect_ok = function
  | Ok v -> v
  | Error (_, msg) -> assert_failure ("expected Ok, got: " ^ msg)

let start_quest_sess ?(shape_hash = "h1") () =
  let ev =
    Red_ink.make_start_event ~seq:1 ~scope:"quest"
      ~slices:(Red_ink.slices_for_quest ())
      ~copied_files:[ "docs/quests/demo/quest.red-ink.json" ]
      ~baseline_items:[ "problem a"; "goal b"; "in c"; "out d" ]
      ~shape_hash ~artifact_sha256:"sha0" ~ts:"2026-12-06T00:00:00Z" () in
  match Red_ink.fold ~target_kind:Red_ink.Quest ~target_slug:"demo" [ ev ] with
  | Ok s -> (ev, s)
  | Error m -> assert_failure m

let step ~sha ~ts sess cmd =
  let ev = expect_ok (Red_ink.transition ~artifact_sha256:sha ~ts sess cmd) in
  (ev, Red_ink.apply_event sess ev)

let case_slice1_edits_never_auto_trip_pivot_and_turns_5_8_breaker _ =
  let (_ev0, s0) = start_quest_sess ~shape_hash:"h1" () in
  assert_equal "shape" s0.s_current_slice;
  assert_equal Red_ink.Clear s0.s_breaker_state;
  (* Editing shape/scope repeatedly during Slice 1 must NOT increment pivots *)
  let (_, s1) = step ~sha:"s1" ~ts:"t1" s0 (Red_ink.Cmd_tick { pivot_note = None; shape_hash = "h2" }) in
  let (_, s2) = step ~sha:"s2" ~ts:"t2" s1 (Red_ink.Cmd_tick { pivot_note = None; shape_hash = "h3" }) in
  let (_, s3) = step ~sha:"s3" ~ts:"t3" s2 (Red_ink.Cmd_tick { pivot_note = None; shape_hash = "h4" }) in
  assert_equal ~printer:string_of_int 0 s3.s_pivots_in_slice;
  assert_equal ~printer:string_of_int 3 s3.s_turns_in_slice;
  assert_equal Red_ink.Clear s3.s_breaker_state;
  (* Turn 4 -> clear, Turn 5 -> WARN_SLOW_SLICE *)
  let (_, s4) = step ~sha:"s4" ~ts:"t4" s3 (Red_ink.Cmd_tick { pivot_note = None; shape_hash = "h4" }) in
  assert_equal Red_ink.Clear s4.s_breaker_state;
  let (_, s5) = step ~sha:"s5" ~ts:"t5" s4 (Red_ink.Cmd_tick { pivot_note = None; shape_hash = "h4" }) in
  assert_equal Red_ink.Warn s5.s_breaker_state;
  assert_equal "WARN_SLOW_SLICE" (Red_ink.action_of_breaker s5.s_breaker_state);
  (* Turns 6, 7 -> warn; Turn 8 -> PAUSE_AND_REFLECT *)
  let (_, s6) = step ~sha:"s6" ~ts:"t6" s5 (Red_ink.Cmd_tick { pivot_note = None; shape_hash = "h4" }) in
  let (_, s7) = step ~sha:"s7" ~ts:"t7" s6 (Red_ink.Cmd_tick { pivot_note = None; shape_hash = "h4" }) in
  assert_equal Red_ink.Warn s7.s_breaker_state;
  let (_, s8) = step ~sha:"s8" ~ts:"t8" s7 (Red_ink.Cmd_tick { pivot_note = None; shape_hash = "h4" }) in
  assert_equal Red_ink.Pause_and_reflect s8.s_breaker_state;
  assert_equal "PAUSE_AND_REFLECT" (Red_ink.action_of_breaker s8.s_breaker_state);
  (* Advance while PAUSE_AND_REFLECT refuses E_ILLEGAL_EDGE *)
  (match Red_ink.transition ~artifact_sha256:"s8" ~ts:"t9" s8
           (Red_ink.Cmd_advance { owner_quote = "lgtm"; shape_hash = "h4"; baseline_items = None; baseline_metrics = None }) with
   | Error (code, _) -> assert_equal Names.e_illegal_edge code
   | Ok _ -> assert_failure "expected E_ILLEGAL_EDGE while PAUSE_AND_REFLECT");
  (* Resume clears breaker and resets counters *)
  let (_, sr) =
    step ~sha:"s8" ~ts:"t10" s8
      (Red_ink.Cmd_resume { diagnosis = "reframed shape"; owner_quote = "keep going"; shape_hash = "h4" }) in
  assert_equal Red_ink.Clear sr.s_breaker_state;
  assert_equal ~printer:string_of_int 0 sr.s_turns_in_slice

let case_post_shape_auto_pivot_and_owner_quote_and_back_oscillation _ =
  let (_, s0) = start_quest_sess ~shape_hash:"h1" () in
  (* Blank --owner-quote refused *)
  (match Red_ink.transition ~artifact_sha256:"sha" ~ts:"t1" s0
           (Red_ink.Cmd_advance { owner_quote = " "; shape_hash = "h1"; baseline_items = None; baseline_metrics = None }) with
   | Error (code, _) -> assert_equal Names.e_illegal_edge code
   | Ok _ -> assert_failure "expected E_ILLEGAL_EDGE on blank owner quote");
  (* Advance to Slice 2 (output) *)
  let (_, s1) = step ~sha:"sha1" ~ts:"t1" s0 (Red_ink.Cmd_advance { owner_quote = "lgtm"; shape_hash = "h1"; baseline_items = None; baseline_metrics = None }) in
  assert_equal "output" s1.s_current_slice;
  assert_equal 1 (List.length s1.s_lgtm_history);
  (* Mutating shape/scope AFTER leaving Slice 1 auto-increments pivots; 2 pivots -> PAUSE_AND_REFLECT *)
  let (_, p1) = step ~sha:"sha2" ~ts:"t2" s1 (Red_ink.Cmd_tick { pivot_note = None; shape_hash = "h2" }) in
  assert_equal ~printer:string_of_int 1 p1.s_pivots_in_slice;
  assert_equal Red_ink.Clear p1.s_breaker_state;
  let (_, p2) = step ~sha:"sha3" ~ts:"t3" p1 (Red_ink.Cmd_tick { pivot_note = None; shape_hash = "h3" }) in
  assert_equal ~printer:string_of_int 2 p2.s_pivots_in_slice;
  assert_equal Red_ink.Pause_and_reflect p2.s_breaker_state;
  (* Back oscillation: 2 backs trigger PAUSE_AND_REFLECT *)
  let (_, s_out) = step ~sha:"sha" ~ts:"t1" s0 (Red_ink.Cmd_advance { owner_quote = "lgtm"; shape_hash = "h1"; baseline_items = None; baseline_metrics = None }) in
  let (_, s_in) = step ~sha:"sha" ~ts:"t2" s_out (Red_ink.Cmd_advance { owner_quote = "lgtm"; shape_hash = "h1"; baseline_items = None; baseline_metrics = None }) in
  let (_, b1) = step ~sha:"sha" ~ts:"t3" s_in (Red_ink.Cmd_back { target_slice = "output"; reason = "fix output"; shape_hash = "h1" }) in
  assert_equal "output" b1.s_current_slice;
  assert_equal ~printer:string_of_int 1 b1.s_back_count;
  assert_equal Red_ink.Clear b1.s_breaker_state;
  let (_, b2) = step ~sha:"sha" ~ts:"t4" b1 (Red_ink.Cmd_back { target_slice = "shape"; reason = "rethink"; shape_hash = "h1" }) in
  assert_equal "shape" b2.s_current_slice;
  assert_equal ~printer:string_of_int 2 b2.s_back_count;
  assert_equal Red_ink.Pause_and_reflect b2.s_breaker_state;
  (* Forward jump via back is rejected *)
  (match Red_ink.transition ~artifact_sha256:"sha" ~ts:"t5" b1
           (Red_ink.Cmd_back { target_slice = "inputs"; reason = "forward"; shape_hash = "h1" }) with
   | Error (code, _) -> assert_equal Names.e_illegal_edge code
   | Ok _ -> assert_failure "expected E_ILLEGAL_EDGE on forward back jump")

let case_map_slice_expansion_and_baseline_rewrite_ratio _ =
  let full_slices = Red_ink.slices_for_map ~map_only:false [ "q-wave1-a"; "q-wave2-b" ] in
  assert_equal
    [ "shape"; "output"; "inputs"; "data"; "state"; "functions"; "layout"; "names"; "concepts";
      "plan"; "plan:q-wave1-a"; "plan:q-wave2-b"; "settled" ]
    full_slices;
  let map_only_slices = Red_ink.slices_for_map ~map_only:true [ "q-wave1-a"; "q-wave2-b" ] in
  assert_equal (Red_ink.slices_for_quest ()) map_only_slices;
  (* Flat baseline_rewrite_ratio is 100% immune to JSON pretty-printing/re-formatting *)
  let compact = {|{"chapters":{"shape":{"problem":"Fix  tabs","goal":"Ship FSM","success_picture":["Green"]},"scope":{"in":["fsm"],"out":["gui"]}}}|} in
  let pretty = "{\n  \"chapters\": {\n    \"shape\": {\n      \"problem\": \"fix tabs\",\n      \"goal\": \"ship fsm\",\n      \"success_picture\": [\"green\"]\n    },\n    \"scope\": {\n      \"in\": [\"fsm\"],\n      \"out\": [\"gui\"]\n    }\n  }\n}\n" in
  let b_items = Red_ink.flatten_shape_scope compact in
  let p_items = Red_ink.flatten_shape_scope pretty in
  assert_equal 0.0 (Red_ink.baseline_rewrite_ratio ~baseline:b_items ~current:p_items);
  let rewritten = {|{"chapters":{"shape":{"problem":"Totally new","goal":"New goal","success_picture":["Other"]},"scope":{"in":["other"],"out":["gui"]}}}|} in
  let r_items = Red_ink.flatten_shape_scope rewritten in
  assert_bool "rewriting 4/5 items exceeds 0.50"
    (Red_ink.baseline_rewrite_ratio ~baseline:b_items ~current:r_items > 0.50)

let case_hooks_recognizes_bp3_red_ink_phase _ =
  assert_equal (Some ("my-quest", "red-ink", false, false))
    (Hooks.extract_quest_phase_detail ~command:"./bin/bp3 red-ink start --quest my-quest" ~file_path:"");
  assert_equal (Some ("my-quest", "red-ink", false, false))
    (Hooks.extract_quest_phase_detail ~command:"bp3 red-ink advance my-quest --owner-quote 'lgtm'" ~file_path:"");
  assert_equal (Some ("my-quest", "red-ink", false, true))
    (Hooks.extract_quest_phase_detail ~command:"bp3 red-ink status my-quest --format table" ~file_path:"")

let law_breaker_monotonic_thresholds =
  let open QCheck2.Gen in
  QCheck2.Test.make ~count:300 ~name:"law_breaker_monotonic_thresholds"
    (triple (int_range 0 12) (int_range 0 4) (int_range 0 4))
    (fun (turns, pivots, oscillations) ->
      let b = Red_ink.eval_breaker ~turns ~pivots ~oscillations in
      if turns >= 8 || pivots >= 2 || oscillations >= 2 then b = Red_ink.Pause_and_reflect
      else if turns >= 5 then b = Red_ink.Warn
      else b = Red_ink.Clear)

let law_fold_matches_incremental_apply =
  let open QCheck2.Gen in
  let ops_gen = list_size (int_range 1 12) (oneof_list [ `Tick; `Pivot; `Advance ]) in
  QCheck2.Test.make ~count:150 ~name:"law_fold_matches_incremental_apply" ops_gen
    (fun ops ->
      let (ev0, s0) = start_quest_sess () in
      let (evs, final_s) =
        List.fold_left (fun (evs, sess) op ->
          let cmd =
            match op with
            | `Tick -> Red_ink.Cmd_tick { pivot_note = None; shape_hash = "h1" }
            | `Pivot -> Red_ink.Cmd_tick { pivot_note = Some "pivot"; shape_hash = "h1" }
            | `Advance -> Red_ink.Cmd_advance { owner_quote = "lgtm"; shape_hash = "h1"; baseline_items = None; baseline_metrics = None } in
          match Red_ink.transition ~artifact_sha256:"sha" ~ts:"2026-12-06T00:00:01Z" sess cmd with
          | Ok ev -> (evs @ [ ev ], Red_ink.apply_event sess ev)
          | Error _ -> (evs, sess))
          ([ ev0 ], s0) ops in
      match Red_ink.fold ~target_kind:Red_ink.Quest ~target_slug:"demo" evs with
      | Ok folded -> folded = final_s
      | Error _ -> false)

let case_spec_metrics_and_simplification_cut _ =
  let base_compact =
    {|{"chapters":{"shape":{"problem":"Build 6-dim DuckDB factory","goal":"Analyze trades via DuckDB + Parquet","success_picture":["DuckDB queries","Parquet export"]},"scope":{"in":["duckdb ingest","parquet export","emit desk flag"],"out":["gui"]},"contract":{"inputs":["--emit-desk","--out","--db"],"outputs":["parquet table","rollup json"],"error_codes":["E_DUCKDB","E_PARQUET","E_EMIT","E_BAD_SQL"]}}}|} in
  let base_pretty =
    "{\n  \"chapters\": {\n    \"shape\": {\n      \"problem\": \"BUILD   6-dim DuckDB factory\",\n      \"goal\": \"Analyze trades via DuckDB + Parquet\",\n      \"success_picture\": [\"DuckDB queries\", \"Parquet export\"]\n    },\n    \"scope\": {\n      \"in\": [\"duckdb ingest\", \"parquet export\", \"emit desk flag\"],\n      \"out\": [\"gui\"]\n    },\n    \"contract\": {\n      \"inputs\": [\"--emit-desk\", \"--out\", \"--db\"],\n      \"outputs\": [\"parquet table\", \"rollup json\"],\n      \"error_codes\": [\"E_DUCKDB\", \"E_PARQUET\", \"E_EMIT\", \"E_BAD_SQL\"]\n    }\n  }\n}\n" in
  let m_compact = Option.get (Red_ink.spec_metrics_of_json base_compact) in
  let m_pretty = Option.get (Red_ink.spec_metrics_of_json base_pretty) in
  assert_equal m_compact m_pretty;
  assert_equal ~printer:string_of_int 7 m_compact.sm_active_items;
  assert_equal ~printer:string_of_int 9 m_compact.sm_surface_count;
  (* Adding scope.out, design, decisions, red_chair, preflight_research, nodes must NOT alter spec_metrics *)
  let with_extra_chapters =
    {|{"chapters":{"shape":{"problem":"Build 6-dim DuckDB factory","goal":"Analyze trades via DuckDB + Parquet","success_picture":["DuckDB queries","Parquet export"],"preflight_research":{"mode":"full","summary":"huge summary text here"}},"scope":{"in":["duckdb ingest","parquet export","emit desk flag"],"out":["gui","duckdb","parquet","extra non-goal 1","extra non-goal 2"]},"contract":{"inputs":["--emit-desk","--out","--db"],"outputs":["parquet table","rollup json"],"error_codes":["E_DUCKDB","E_PARQUET","E_EMIT","E_BAD_SQL"]},"design":{"summary":"massive design prose"},"decisions":[{"topic":"cut","before":"a","after":"b","owner_words":"yes","date":"2026-12-11"}],"red_chair":{"findings":[{"id":"f1"}]},"nodes":[{"id":"n1"},{"id":"n2"},{"id":"n3"}]}}|} in
  assert_equal m_compact (Option.get (Red_ink.spec_metrics_of_json with_extra_chapters));
  (* Real shrinking Simplifier cut (even with large added decisions/red_chair/scope.out) -> true *)
  let simplified =
    {|{"chapters":{"shape":{"problem":"Read-only SQLite viewer","goal":"Inspect trades directly from SQLite","success_picture":["Rollup view"]},"scope":{"in":["sqlite rollup"],"out":["duckdb","parquet","--emit-desk","--out"]},"contract":{"inputs":["--db"],"outputs":["rollup json"],"error_codes":["E_BAD_SQL"]},"decisions":[{"topic":"simplifier","before":"duckdb","after":"sqlite","owner_words":"cut duckdb","date":"2026-12-11"}],"red_chair":{"findings":[{"id":"cut-1","claim":"dropped duckdb and 3 error codes"}]}}}|} in
  let m_simp = Option.get (Red_ink.spec_metrics_of_json simplified) in
  assert_bool "real shrinking simplification cut returns true"
    (Red_ink.is_simplification_cut ~baseline:m_compact ~current:m_simp);
  (* Goodharting: merging 3 scope.in strings into 1 run-on sentence keeps compact_bytes equal -> false *)
  let merged_goodhart =
    {|{"chapters":{"shape":{"problem":"Build 6-dim DuckDB factory","goal":"Analyze trades via DuckDB + Parquet","success_picture":["DuckDB queries","Parquet export"]},"scope":{"in":["duckdb ingest parquet export emit desk flag"],"out":["gui"]},"contract":{"inputs":["--emit-desk","--out","--db"],"outputs":["parquet table","rollup json"],"error_codes":["E_DUCKDB","E_PARQUET","E_EMIT","E_BAD_SQL"]}}}|} in
  let m_merged = Option.get (Red_ink.spec_metrics_of_json merged_goodhart) in
  assert_equal ~printer:string_of_int m_compact.sm_compact_bytes m_merged.sm_compact_bytes;
  assert_bool "run-on sentence Goodharting is rejected"
    (not (Red_ink.is_simplification_cut ~baseline:m_compact ~current:m_merged));
  (* Scope expansion: adding a contract surface while shortening prose -> false *)
  let expanded_surface =
    {|{"chapters":{"shape":{"problem":"Short","goal":"Short","success_picture":["S"]},"scope":{"in":["x"],"out":[]},"contract":{"inputs":["a","b","c","d"],"outputs":["e","f","g"],"error_codes":["E1","E2","E3"]}}}|} in
  let m_exp = Option.get (Red_ink.spec_metrics_of_json expanded_surface) in
  assert_bool "growing contract surface_count is rejected"
    (not (Red_ink.is_simplification_cut ~baseline:m_compact ~current:m_exp));
  (* Start event baseline_metrics roundtrip + legacy None default + render_status_json downstream_dependents *)
  let ev_with_m =
    Red_ink.make_start_event ~seq:1 ~scope:"quest" ~slices:(Red_ink.slices_for_quest ())
      ~copied_files:[ "docs/quests/demo/quest.red-ink.json" ]
      ~baseline_items:[ "a" ] ~baseline_metrics:m_compact ~shape_hash:"h1"
      ~artifact_sha256:"sha0" ~ts:"2026-12-11T00:00:00Z" () in
  let sess_m = Result.get_ok (Red_ink.fold ~target_kind:Red_ink.Quest ~target_slug:"demo" [ ev_with_m ]) in
  assert_equal (Some m_compact) sess_m.s_baseline_metrics;
  let (_ev_legacy, sess_legacy) = start_quest_sess () in
  assert_equal None sess_legacy.s_baseline_metrics;
  let j_no_deps = Red_ink.render_status_json sess_m in
  assert_equal None (Json_decode.assoc_opt "downstream_dependents" j_no_deps);
  let j_with_deps = Red_ink.render_status_json ~downstream_dependents:[ "m-demo:q-prop" ] sess_m in
  assert_equal (Some (`List [ `String "m-demo:q-prop" ]))
    (Json_decode.assoc_opt "downstream_dependents" j_with_deps)

let law_simplification_cut_strict_shrinkage =
  let open QCheck2.Gen in
  let m_gen =
    let+ sm_active_items = int_range 0 12
    and+ sm_surface_count = int_range 0 12
    and+ sm_compact_bytes = int_range 0 500 in
    { Red_ink.sm_active_items; sm_surface_count; sm_compact_bytes } in
  QCheck2.Test.make ~count:300 ~name:"law_simplification_cut_strict_shrinkage"
    (pair m_gen m_gen)
    (fun (b, c) ->
      let irreflexive = not (Red_ink.is_simplification_cut ~baseline:b ~current:b) in
      let fwd = Red_ink.is_simplification_cut ~baseline:b ~current:c in
      let rev = Red_ink.is_simplification_cut ~baseline:c ~current:b in
      let asymmetric = not (fwd && rev) in
      let exact_cond =
        fwd = (b.sm_compact_bytes > 0 && c.sm_compact_bytes > 0
               && c.sm_compact_bytes < b.sm_compact_bytes
               && c.sm_active_items <= b.sm_active_items
               && c.sm_surface_count <= b.sm_surface_count
               && (c.sm_surface_count < b.sm_surface_count
                   || c.sm_active_items < b.sm_active_items)) in
      irreflexive && asymmetric && exact_cond)

let case_unrecorded_rounds_warning_threshold_skew_and_suppression _ =
  let sec iso = Option.get (Tx.seconds iso) in
  let mk_turn ~step ~ts ?(said = "owner answer") () =
    { Tx.ht_step = step; ht_ts = sec ts; ht_iso = ts; ht_source = "user_input";
      ht_agent_asked = "q?"; ht_human_said = said; ht_nearby_edges = [] } in
  let (_, s0) = start_quest_sess () in
  assert_equal (Some (sec "2026-12-06T00:00:00Z")) s0.s_last_round_ts;
  let (_, s_tick) =
    step ~sha:"s1" ~ts:"2026-12-06T00:01:00Z" s0
      (Red_ink.Cmd_tick { pivot_note = None; shape_hash = "h1" }) in
  assert_equal (Some (sec "2026-12-06T00:01:00Z")) s_tick.s_last_round_ts;
  (* 1. Valid 1-2 turn round -> None; 3 turns where 1 is inside +2s skew -> None *)
  let t_skew = mk_turn ~step:10 ~ts:"2026-12-06T00:01:02Z" () in
  let t1 = mk_turn ~step:11 ~ts:"2026-12-06T00:01:03Z" () in
  let t2 = mk_turn ~step:12 ~ts:"2026-12-06T00:01:10Z" () in
  let t3 = mk_turn ~step:15 ~ts:"2026-12-06T00:01:20Z" () in
  assert_equal None (Red_ink.unrecorded_rounds_warning s_tick [ t1; t2 ]);
  assert_equal None (Red_ink.unrecorded_rounds_warning s_tick [ t_skew; t1; t2 ]);
  (* 2. >= 3 owner turns after last_round_ts + 2.0 -> structured W_UNRECORDED_ROUNDS with slice + step_refs *)
  let w = Option.get (Red_ink.unrecorded_rounds_warning s_tick [ t_skew; t1; t2; t3 ]) in
  assert_equal "W_UNRECORDED_ROUNDS" w.uw_code;
  assert_equal "shape" w.uw_slice;
  assert_equal 3 w.uw_count;
  assert_equal [ 11; 12; 15 ] w.uw_step_refs;
  (* 3. JSON omits warnings when empty and includes structured object when non-empty; table prints warning *)
  assert_equal None (Json_decode.assoc_opt "warnings" (Red_ink.render_status_json s_tick));
  let j_warn = Red_ink.render_status_json ~warnings:[ w ] s_tick in
  (match Json_decode.assoc_opt "warnings" j_warn with
   | Some (`List [ (`Assoc _ as wj) ]) ->
       assert_equal (Some (`String "W_UNRECORDED_ROUNDS")) (Json_decode.assoc_opt "code" wj);
       assert_equal (Some (`String "shape")) (Json_decode.assoc_opt "slice" wj);
       assert_equal (Some (`Int 3)) (Json_decode.assoc_opt "count" wj);
       assert_equal (Some (`List [ `Int 11; `Int 12; `Int 15 ])) (Json_decode.assoc_opt "step_refs" wj)
   | _ -> assert_failure "expected single structured warning in render_status_json");
  let tbl_warn = Red_ink.render_status_table ~warnings:[ w ] s_tick in
  assert_bool "table prints warning line" (Tx.contains tbl_warn "warning: W_UNRECORDED_ROUNDS:");
  (* 4. Cold grader transcript -> None *)
  let cold_turns = [
    mk_turn ~step:1 ~ts:"2026-12-06T00:01:05Z"
      ~said:"Grade node-1 [correctness] at abc1234 (full SHA abc1234567890) in quest q, cycle 1." ();
    t1; t2; t3;
  ] in
  assert_equal None (Red_ink.unrecorded_rounds_warning s_tick cold_turns);
  (* 5. Closed (finished or canceled) and settled sessions suppress warnings *)
  let (_, s_fin) = step ~sha:"s2" ~ts:"2026-12-06T00:01:00Z" s_tick (Red_ink.Cmd_finish { cancel = false }) in
  let (_, s_can) = step ~sha:"s2" ~ts:"2026-12-06T00:01:00Z" s_tick (Red_ink.Cmd_finish { cancel = true }) in
  let s_settled = { s_tick with s_current_slice = "settled" } in
  assert_equal None (Red_ink.unrecorded_rounds_warning s_fin [ t1; t2; t3 ]);
  assert_equal None (Red_ink.unrecorded_rounds_warning s_can [ t1; t2; t3 ]);
  assert_equal None (Red_ink.unrecorded_rounds_warning s_settled [ t1; t2; t3 ])

let case_diff_items_and_first_shape_advance_immutability _ =
  (* 1. Red_ink.diff_items returns normalized dropped/added items and backs baseline_rewrite_ratio *)
  let d =
    Red_ink.diff_items
      ~baseline:[ "  Problem A "; "Goal B"; "In C"; "Out D" ]
      ~current:[ "problem a"; "goal new"; "in new"; "out new" ] in
  assert_equal [ "goal b"; "in c"; "out d" ] d.di_dropped;
  assert_equal [ "goal new"; "in new"; "out new" ] d.di_added;
  assert_bool "ratio 0.75 matches baseline_rewrite_ratio"
    (Float.abs (d.di_ratio -. 0.75) < 0.001
     && d.di_ratio = Red_ink.baseline_rewrite_ratio
          ~baseline:[ "  Problem A "; "Goal B"; "In C"; "Out D" ]
          ~current:[ "problem a"; "goal new"; "in new"; "out new" ]);
  (* 2. First Advance out of 'shape' captures s_shape_lgtm_items/metrics; later Back -> shape -> Advance does NOT overwrite *)
  let m1 = { Red_ink.sm_active_items = 6; sm_surface_count = 4; sm_compact_bytes = 120 } in
  let m2 = { Red_ink.sm_active_items = 2; sm_surface_count = 1; sm_compact_bytes = 40 } in
  let shape_items_1 = [ "shaped problem"; "shaped goal"; "in s"; "out d" ] in
  let shape_items_2 = [ "reworked problem"; "reworked goal"; "in r"; "out r" ] in
  let (ev0, s0) = start_quest_sess () in
  assert_equal None s0.s_shape_lgtm_items;
  assert_equal None s0.s_shape_lgtm_metrics;
  let (adv1, s1) =
    step ~sha:"sha1" ~ts:"2026-12-06T00:01:00Z" s0
      (Red_ink.Cmd_advance {
         owner_quote = "shape lgtm";
         shape_hash = "h2";
         baseline_items = Some shape_items_1;
         baseline_metrics = Some m1;
       }) in
  assert_equal (Some shape_items_1) s1.s_shape_lgtm_items;
  assert_equal (Some m1) s1.s_shape_lgtm_metrics;
  (* Advance from 'output' does not record baseline_items in payload or mutate s_shape_lgtm_items *)
  let (adv_out, s2) =
    step ~sha:"sha2" ~ts:"2026-12-06T00:02:00Z" s1
      (Red_ink.Cmd_advance {
         owner_quote = "output lgtm";
         shape_hash = "h2";
         baseline_items = Some shape_items_2;
         baseline_metrics = Some m2;
       }) in
  assert_equal None (Json_decode.assoc_opt "baseline_items" (Yojson.Safe.from_string adv_out.ev_payload_json));
  assert_equal (Some shape_items_1) s2.s_shape_lgtm_items;
  (* Back -> shape -> second Advance out of shape keeps FIRST Shape-LGTM snapshot immutable *)
  let (bk, s_back) =
    step ~sha:"sha3" ~ts:"2026-12-06T00:03:00Z" s2
      (Red_ink.Cmd_back { target_slice = "shape"; reason = "rework"; shape_hash = "h3" }) in
  let (adv2, s3) =
    step ~sha:"sha4" ~ts:"2026-12-06T00:04:00Z" s_back
      (Red_ink.Cmd_advance {
         owner_quote = "shape lgtm again";
         shape_hash = "h3";
         baseline_items = Some shape_items_2;
         baseline_metrics = Some m2;
       }) in
  assert_equal (Some shape_items_1) s3.s_shape_lgtm_items;
  assert_equal (Some m1) s3.s_shape_lgtm_metrics;
  (* Full fold matches incremental apply *)
  let folded = Result.get_ok (Red_ink.fold ~target_kind:Red_ink.Quest ~target_slug:"demo" [ ev0; adv1; adv_out; bk; adv2 ]) in
  assert_equal s3 folded

let case_compact_handoff_bounded_digests_and_closed_summary _ =
  let slices = Red_ink.slices_for_map ~map_only:false [ "q1"; "q2" ] in
  assert_equal 13 (List.length slices);
  let ev0 =
    Red_ink.make_start_event ~seq:1 ~scope:"map" ~slices
      ~copied_files:[ "docs/maps/m-big/map.red-ink.json"; "docs/quests/q1/quest.red-ink.json" ]
      ~baseline_items:[ "a" ] ~shape_hash:"h0" ~artifact_sha256:"sha0000000000000"
      ~ts:"2026-12-13T10:00:00Z" () in
  let s0 = Result.get_ok (Red_ink.fold ~target_kind:Red_ink.Map ~target_slug:"m-big" [ ev0 ]) in
  assert_equal "sha0000000000000" s0.s_artifact_sha256;
  let long_quote =
    "this is a very long owner approval quote that definitely exceeds forty eight characters in length" in
  let quotes = [ "q-shape"; "q-output"; "q-inputs"; "q-data"; "q-state"; "q-funcs"; long_quote ] in
  let (_, s7) =
    List.fold_left (fun (i, s) quote ->
        let (_, s') =
          step ~sha:(Printf.sprintf "sha%012d" i) ~ts:"2026-12-13T10:01:00Z" s
            (Red_ink.Cmd_advance {
               owner_quote = quote;
               shape_hash = "h1";
               baseline_items = None;
               baseline_metrics = None;
             }) in
        (i + 1, s')) (1, s0) quotes in
  assert_equal "sha000000000007" s7.s_artifact_sha256;
  assert_equal "names" s7.s_current_slice;
  let live_sha = "abcdef0123456789abcdef0123456789" in
  let live_dg = "11223344556677889900aabbccddeeff" in
  let j = Red_ink.render_status_json ~artifact_sha256:live_sha ~graph_digest:live_dg s7 in
  assert_equal (Some (`String live_sha)) (Json_decode.assoc_opt "artifact_sha256" j);
  assert_equal (Some (`String live_dg)) (Json_decode.assoc_opt "graph_digest" j);
  assert_equal None (Json_decode.assoc_opt "handoff" j);
  let ho = Red_ink.compact_handoff ~artifact_sha256:live_sha ~graph_digest:live_dg s7 in
  assert_bool "handoff header" (Tx.contains ho "red-ink handoff: map:m-big (scope=map, slice 8/13)");
  assert_bool "handoff current/next" (Tx.contains ho "current: names | next: concepts | breaker: clear");
  assert_bool "handoff live sha" (Tx.contains ho ("artifact_sha256: " ^ live_sha));
  assert_bool "handoff graph_digest" (Tx.contains ho ("graph_digest: " ^ live_dg));
  assert_bool "handoff bounds settled to last 5 with (+2 earlier)" (Tx.contains ho "settled (7): (+2 earlier); ");
  assert_bool "handoff drops earliest quote beyond window" (not (Tx.contains ho "q-shape"));
  assert_bool "handoff clips long quote <= 48 chars"
    (Tx.contains ho "this is a very long owner approval quote that..." && not (Tx.contains ho "characters in length"));
  assert_bool "handoff remaining" (Tx.contains ho "remaining (5): concepts, plan, plan:q1, plan:q2, settled");
  assert_bool "handoff copied_files" (Tx.contains ho "copied_files: docs/maps/m-big/map.red-ink.json, docs/quests/q1/quest.red-ink.json");
  assert_bool "handoff resume cmd" (Tx.contains ho "resume: bp3 red-ink status m-big");
  let (_, s_fin) = step ~sha:live_sha ~ts:"2026-12-13T10:10:00Z" s7 (Red_ink.Cmd_finish { cancel = false }) in
  let (_, s_can) = step ~sha:live_sha ~ts:"2026-12-13T10:10:00Z" s7 (Red_ink.Cmd_finish { cancel = true }) in
  assert_equal ~printer:Fun.id "red-ink map:m-big [finished] sha=abcdef012345 lgtms=7\n"
    (Red_ink.compact_handoff s_fin);
  assert_equal ~printer:Fun.id "red-ink map:m-big [canceled] sha=abcdef012345 lgtms=7\n"
    (Red_ink.compact_handoff s_can)

let case_ticket_115_session_ids_collected_across_transitions _ =
  let ev0 =
    Red_ink.make_start_event ~seq:1 ~scope:"quest" ~slices:(Red_ink.slices_for_quest ())
      ~copied_files:[ "docs/quests/demo/quest.red-ink.json" ]
      ~baseline_items:[ "a" ] ~shape_hash:"h1" ~session_id:"s1"
      ~artifact_sha256:"sha0" ~ts:"2026-12-18T10:00:00Z" () in
  let s0 = Result.get_ok (Red_ink.fold ~target_kind:Red_ink.Quest ~target_slug:"demo" [ ev0 ]) in
  assert_equal ~printer:(String.concat ",") [ "s1" ] s0.s_session_ids;
  let step_sid ?session_id ~ts s cmd =
    let ev = expect_ok (Red_ink.transition ?session_id ~artifact_sha256:"sha1" ~ts s cmd) in
    (ev, Red_ink.apply_event s ev) in
  (* Duplicate session_id is deduped; new compacted session_id appends in order *)
  let (ev1, s1) = step_sid ~session_id:"s1" ~ts:"2026-12-18T10:01:00Z" s0
      (Red_ink.Cmd_tick { pivot_note = None; shape_hash = "h1" }) in
  let (ev2, s2) = step_sid ~session_id:"s2" ~ts:"2026-12-18T10:02:00Z" s1
      (Red_ink.Cmd_advance { owner_quote = "lgtm shape"; shape_hash = "h1"; baseline_items = None; baseline_metrics = None }) in
  (* Omitting ?session_id preserves existing lineage *)
  let (ev3, s3) = step_sid ~ts:"2026-12-18T10:03:00Z" s2
      (Red_ink.Cmd_back { target_slice = "shape"; reason = "revisit"; shape_hash = "h1" }) in
  let (ev4, s4) = step_sid ~session_id:"s3" ~ts:"2026-12-18T10:04:00Z" s3
      (Red_ink.Cmd_advance { owner_quote = "lgtm shape 2"; shape_hash = "h1"; baseline_items = None; baseline_metrics = None }) in
  let (ev5, s5) = step_sid ~session_id:"s4" ~ts:"2026-12-18T10:05:00Z" s4
      (Red_ink.Cmd_finish { cancel = false }) in
  assert_equal ~printer:(String.concat ",") [ "s1"; "s2"; "s3"; "s4" ] s5.s_session_ids;
  let folded = Result.get_ok (Red_ink.fold ~target_kind:Red_ink.Quest ~target_slug:"demo" [ ev0; ev1; ev2; ev3; ev4; ev5 ]) in
  assert_equal ~printer:(String.concat ",") [ "s1"; "s2"; "s3"; "s4" ] folded.s_session_ids;
  (* Legacy run with no session_id on any event folds cleanly to [] *)
  let (_, s_legacy) = start_quest_sess () in
  assert_equal ~printer:(String.concat ",") [] s_legacy.s_session_ids

let () =
  run_test_tt_main
    ("red_ink" >::: [
       "case_ticket_115_session_ids_collected_across_transitions" >:: case_ticket_115_session_ids_collected_across_transitions;
       "case_compact_handoff_bounded_digests_and_closed_summary" >:: case_compact_handoff_bounded_digests_and_closed_summary;
       "case_diff_items_and_first_shape_advance_immutability" >:: case_diff_items_and_first_shape_advance_immutability;
       "case_unrecorded_rounds_warning_threshold_skew_and_suppression" >:: case_unrecorded_rounds_warning_threshold_skew_and_suppression;
       "case_slice1_edits_never_auto_trip_pivot_and_turns_5_8_breaker" >:: case_slice1_edits_never_auto_trip_pivot_and_turns_5_8_breaker;
       "case_post_shape_auto_pivot_and_owner_quote_and_back_oscillation" >:: case_post_shape_auto_pivot_and_owner_quote_and_back_oscillation;
       "case_map_slice_expansion_and_baseline_rewrite_ratio" >:: case_map_slice_expansion_and_baseline_rewrite_ratio;
       "case_hooks_recognizes_bp3_red_ink_phase" >:: case_hooks_recognizes_bp3_red_ink_phase;
       "case_spec_metrics_and_simplification_cut" >:: case_spec_metrics_and_simplification_cut;
       QCheck_ounit.to_ounit2_test law_breaker_monotonic_thresholds;
       QCheck_ounit.to_ounit2_test law_fold_matches_incremental_apply;
       QCheck_ounit.to_ounit2_test law_simplification_cut_strict_shrinkage;
     ])
