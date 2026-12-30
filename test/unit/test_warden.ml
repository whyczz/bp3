(* Warden deterministic plugs (warden-v0 plugs.1): positive + negative
   known cases for all 12 plugs across Layer 1 (git/repo) and Layer 2
   (session traces), JSON + table formatters, and QCheck2 invariants. *)
open OUnit2

let sample ?(quest = "q1") ?(node = "n1") ?(cycle = 1) ?(run = "agy:c1")
    ?(model = "gemini-3-pro") ?(at = "2026-11-23T12:00:00Z") metric value =
  let source = if String.starts_with ~prefix:"author." metric then "author-window" else "grade-transcripts" in
  { Metrics.metric; quest; node; cycle; run; model; value; at; source }

let entry ?(ts = "2026-11-23T12:00:00Z") ?(to_ = "") ?(cycle = 1) ?commit
    ?(verdict = "") ?(reason = "") ?(decider = "") ?(refused = false) ?(err = "") ?(rule_ids = [])
    ?(mechanical = false) edge =
  { Warden.le_ts = ts; le_edge = edge; le_to = to_; le_cycle = cycle;
    le_commit = commit; le_verdict = verdict; le_reason = reason;
    le_decider = decider;
    le_refused = refused; le_error_code = err; le_rule_ids = rule_ids;
    le_mechanical = mechanical }

let clean_entries ?(ts = "2026-11-23T12:00:00Z") () = [
  entry ~ts ~to_:"todo" "create";
  entry ~ts ~to_:"handed_off" ~commit:"aaaaaaa" "handoff";
  entry ~ts ~to_:"approved" ~verdict:"ship" ~reason:"clean" "grade";
  entry ~ts ~to_:"landed" "land";
]

let clean_samples ?(node = "n1") () = [
  sample ~node "grade.wall_s" 90.;
  sample ~node "grade.tokens_out" 400.;
  sample ~node "author.wall_s" 200.;
  sample ~node "author.tokens_out" 1200.;
]

let clean_node ?(node = "n1") ?(kind = "code") ?(state = "landed") ?(entries = clean_entries ())
    ?(samples = clean_samples ~node ()) ?(diff_churn = None)
    ?(lane = None) ?(code_files = None) () =
  { Warden.ne_node = node; ne_kind = kind; ne_state = state;
    ne_entries = entries; ne_samples = samples; ne_diff_churn = diff_churn;
    ne_lane = lane; ne_code_files = code_files }

let mk_quest ?(quest = "q1") ?(target_kind = Red_ink.Quest) ?(nodes = [ clean_node () ]) ?(desks = [])
    ?(post_land = []) ?(traces = []) ?(scratchpad_gotchas = []) ?(quest_spec = None)
    ?(red_ink_events = []) ?(red_ink_current_items = [])
    ?(red_ink_current_metrics = None) ?(red_ink_human_turns = []) () =
  { Warden.qe_quest = quest; qe_target_kind = target_kind; qe_nodes = nodes; qe_open_desks = desks;
    qe_post_land_commits = post_land; qe_traces = traces;
    qe_scratchpad_gotchas = scratchpad_gotchas;
    qe_quest_spec = quest_spec;
    qe_red_ink_events = red_ink_events;
    qe_red_ink_current_items = red_ink_current_items;
    qe_red_ink_current_metrics = red_ink_current_metrics;
    qe_red_ink_human_turns = red_ink_human_turns }

let mk_ev ?(scope = "quest") ?(active = [ "q1" ]) ?(parallel_waves = []) ?(stacked_edges = [])
    ?(has_repo_config = true)
    ?grade_wall_s ?(execution_graders = Backpack.default_execution_graders)
    ?(human_turns_count = 0) ?(feedback_records = []) ?(warnings = []) quests =
  { Warden.ev_scope = scope; ev_active_quests = active;
    ev_parallel_waves = parallel_waves; ev_stacked_edges = stacked_edges; ev_quests = quests;
    ev_has_repo_config = has_repo_config; ev_grade_wall_s = grade_wall_s;
    ev_execution_graders = execution_graders;
    ev_human_turns_count = human_turns_count;
    ev_feedback_records = feedback_records;
    ev_warnings = warnings }

let ev_tool ?(name = "run_command") ?(cmd = "make check") ?(err = false) ?(err_sig = "") ?(step = 1) ?(turn = 0) () =
  { Tx.te_name = name; te_cmd_head = cmd; te_error = err; te_err_sig = err_sig;
    te_start = 100.; te_end = 105.; te_step = step; te_turn = turn }

let mk_trace ?(node = "n1") ?(cycle = 1) ?(role = "author") ?(path = "/tmp/tx.jsonl")
    ?(run = "agy:s1") ?(model = "unknown") ?(ctx = 100_000) ?(turns = 10) ?(errs = 0) ?(events = []) ?(user_steps = []) () =
  { Tx.jt_node = node; jt_cycle = cycle; jt_role = role; jt_path = path; jt_run = run;
    jt_model = model; jt_context_end = ctx; jt_turns = turns; jt_tool_errors = errs;
    jt_events = events; jt_user_steps = user_steps }

let rules fs = List.map (fun (f : Warden.finding) -> f.rule) fs
let has_rule r fs = List.exists (fun (f : Warden.finding) -> f.rule = r) fs
let find_rule r fs = List.find (fun (f : Warden.finding) -> f.rule = r) fs

(* ---------- clean & layout ---------- *)

let case_clean_quest_produces_no_findings_and_layout_has_feedback _ =
  assert_equal ~printer:Fun.id "feedback.json" Layout.feedback_json_file;
  let tr = mk_trace ~events:[ ev_tool ~cmd:"make check" ~step:2 (); ev_tool ~cmd:"make check-full" ~step:4 () ] () in
  let ev = mk_ev [ mk_quest ~traces:[ tr ] () ] in
  assert_equal ~printer:(String.concat ",") [] (rules (Warden.run ev));
  (* empty traces degrades gracefully *)
  let ev_no_tr = mk_ev [ mk_quest ~traces:[] () ] in
  assert_equal ~printer:(String.concat ",") [] (rules (Warden.run ev_no_tr));
  assert_equal ~printer:string_of_int 0 (Warden.sessions_scanned ev_no_tr)

(* ---------- Layer 1 plugs ---------- *)

let case_plug_1_multi_active_quest _ =
  assert_equal [] (Warden.run (mk_ev ~active:[ "q1" ] [ mk_quest () ]));
  let fs = Warden.run (mk_ev ~active:[ "q1"; "q2" ] [ mk_quest () ]) in
  assert_bool "fires on 2 active" (has_rule "multi_active_quest" fs);
  let f = find_rule "multi_active_quest" fs in
  assert_equal ~printer:Fun.id "2 active quests" f.observed;
  assert_equal ~printer:Fun.id "repo:docs/quests" f.evidence_ref;
  assert_equal Warden.Major f.severity;
  (* Parallel active-map wave group collapses 2+ quests into 1 unit -> 0 findings *)
  assert_equal []
    (Warden.run (mk_ev ~active:[ "q1"; "q2" ] ~parallel_waves:[ [ "q1"; "q2" ] ] [ mk_quest () ]));
  (* Wave group + unrelated rogue active quest = 2 independent units -> Major *)
  let fs_rogue =
    Warden.run (mk_ev ~active:[ "q1"; "q2"; "q-rogue" ] ~parallel_waves:[ [ "q1"; "q2" ] ] [ mk_quest () ]) in
  assert_bool "fires on wave + rogue" (has_rule "multi_active_quest" fs_rogue);
  let fr = find_rule "multi_active_quest" fs_rogue in
  assert_equal ~printer:Fun.id "3 active quests (2 independent units)" fr.observed;
  assert_equal ~printer:Fun.id "repo:docs/quests" fr.evidence_ref;
  (* Two concurrent active maps = 2 independent units -> Major *)
  let fs_two_maps =
    Warden.run
      (mk_ev ~active:[ "q1"; "q2"; "q3"; "q4" ]
         ~parallel_waves:[ [ "q1"; "q2" ]; [ "q3"; "q4" ] ] [ mk_quest () ]) in
  assert_bool "fires on 2 concurrent maps" (has_rule "multi_active_quest" fs_two_maps);
  assert_equal ~printer:Fun.id "4 active quests (2 independent units)"
    (find_rule "multi_active_quest" fs_two_maps).observed;
  (* Group covering < 2 active quests grants no exemption *)
  let fs_single_hit =
    Warden.run (mk_ev ~active:[ "q1"; "q2" ] ~parallel_waves:[ [ "q1"; "q-inactive" ] ] [ mk_quest () ]) in
  assert_bool "group hitting only 1 active quest does not exempt" (has_rule "multi_active_quest" fs_single_hit);
  assert_equal ~printer:Fun.id "2 active quests" (find_rule "multi_active_quest" fs_single_hit).observed

let case_plug_2_cycle_outlier _ =
  (* 2 cycles & <=300s is clean *)
  let two_c = clean_node ~entries:[
      entry ~to_:"todo" "create";
      entry ~cycle:1 ~to_:"handed_off" ~commit:"1111111" "handoff";
      entry ~cycle:2 ~to_:"todo" ~verdict:"needs_fix" ~reason:"[major] bug" "grade";
      entry ~cycle:2 ~to_:"handed_off" ~commit:"2222222" "handoff";
      entry ~cycle:2 ~to_:"approved" ~verdict:"ship" "grade";
      entry ~cycle:2 ~to_:"landed" "land";
    ] () in
  assert_bool "2 cycles ok" (not (has_rule "cycle_outlier" (Warden.run (mk_ev [ mk_quest ~nodes:[ two_c ] () ]))));
  (* 3 cycles fires *)
  let three_c = clean_node ~entries:[
      entry ~to_:"todo" "create";
      entry ~cycle:1 ~to_:"handed_off" ~commit:"1111111" "handoff";
      entry ~cycle:2 ~to_:"todo" ~verdict:"needs_fix" ~reason:"[major] a" "grade";
      entry ~cycle:2 ~to_:"handed_off" ~commit:"2222222" "handoff";
      entry ~cycle:3 ~to_:"todo" ~verdict:"needs_fix" ~reason:"[major] b" "grade";
      entry ~cycle:3 ~to_:"handed_off" ~commit:"3333333" "handoff";
      entry ~cycle:3 ~to_:"approved" ~verdict:"ship" "grade";
      entry ~cycle:3 ~to_:"landed" "land";
    ] () in
  let fs = Warden.run (mk_ev [ mk_quest ~nodes:[ three_c ] () ]) in
  assert_bool "3 cycles fires" (has_rule "cycle_outlier" fs);
  assert_equal ~printer:Fun.id "3 cycles" (find_rule "cycle_outlier" fs).observed;
  (* single cycle with grade wall > 300s fires *)
  let slow = clean_node ~samples:[ sample "grade.wall_s" 340.; sample "author.wall_s" 500. ] () in
  let fs2 = Warden.run (mk_ev [ mk_quest ~nodes:[ slow ] () ]) in
  assert_bool "slow grade fires" (has_rule "cycle_outlier" fs2);
  assert_equal ~printer:Fun.id "340s grade wall" (find_rule "cycle_outlier" fs2).observed;
  (* manifest.2: custom [warden].grade_wall_s = 600 suppresses 450s and flags 650s *)
  let med = clean_node ~samples:[ sample "grade.wall_s" 450.; sample "author.wall_s" 500. ] () in
  assert_bool "450s ok under 600s cap"
    (not (has_rule "cycle_outlier" (Warden.run (mk_ev ~grade_wall_s:600. [ mk_quest ~nodes:[ med ] () ]))));
  let v_slow = clean_node ~samples:[ sample "grade.wall_s" 650.; sample "author.wall_s" 700. ] () in
  let fs3 = Warden.run (mk_ev ~grade_wall_s:600. [ mk_quest ~nodes:[ v_slow ] () ]) in
  assert_bool "650s fires under 600s cap" (has_rule "cycle_outlier" fs3);
  assert_equal ~printer:Fun.id "> 600s grade wall" (find_rule "cycle_outlier" fs3).threshold;
  (* Ticket #133: needs_fix -> block -> owner resume -> ship has 2 handed-off attempts
     + 1 blocked-only cycle -> emits human_steer, 0 false cycle_outlier *)
  let blocked_c = clean_node ~entries:[
      entry ~ts:"2026-12-18T10:00:00Z" ~to_:"todo" ~cycle:1 "create";
      entry ~ts:"2026-12-18T10:05:00Z" ~cycle:1 ~to_:"handed_off" ~commit:"1111111" "handoff";
      entry ~ts:"2026-12-18T10:06:00Z" ~cycle:2 ~to_:"todo" ~verdict:"needs_fix" ~reason:"[major] fix" "grade";
      entry ~ts:"2026-12-18T10:08:00Z" ~cycle:2 ~to_:"blocked" ~reason:"waiting on owner" "block";
      entry ~ts:"2026-12-18T13:26:04Z" ~cycle:3 ~to_:"todo" ~reason:"owner resumed" "resume";
      entry ~ts:"2026-12-18T13:30:04Z" ~cycle:3 ~to_:"handed_off" ~commit:"3333333" "handoff";
      entry ~ts:"2026-12-18T13:32:04Z" ~cycle:3 ~to_:"landed" ~verdict:"ship" "grade";
    ] () in
  let att = Warden.classify_node_attempts blocked_c.ne_entries in
  assert_equal ~printer:string_of_int 3 att.as_max_cycle;
  assert_equal [ 1; 3 ] att.as_handoff_cycles;
  assert_equal [ 2 ] att.as_blocked_only_cycles;
  let fs_blk = Warden.run (mk_ev [ mk_quest ~nodes:[ blocked_c ] () ]) in
  assert_bool "blocked-only cycle emits human_steer" (has_rule "human_steer" fs_blk);
  assert_bool "blocked-only cycle emits 0 cycle_outlier" (not (has_rule "cycle_outlier" fs_blk));
  (* 3 real handed-off attempts PLUS 1 blocked-only cycle still fires cycle_outlier and surfaces both *)
  let three_plus_blk = clean_node ~entries:[
      entry ~to_:"todo" ~cycle:1 "create";
      entry ~cycle:1 ~to_:"handed_off" ~commit:"1111111" "handoff";
      entry ~cycle:2 ~to_:"todo" ~verdict:"needs_fix" ~reason:"[major] a" "grade";
      entry ~cycle:2 ~to_:"blocked" ~reason:"owner pause" "block";
      entry ~cycle:3 ~to_:"todo" ~reason:"resumed" "resume";
      entry ~cycle:3 ~to_:"handed_off" ~commit:"3333333" "handoff";
      entry ~cycle:4 ~to_:"todo" ~verdict:"needs_fix" ~reason:"[major] b" "grade";
      entry ~cycle:4 ~to_:"handed_off" ~commit:"4444444" "handoff";
      entry ~cycle:4 ~to_:"landed" ~verdict:"ship" "grade";
    ] () in
  let fs_3b = Warden.run (mk_ev [ mk_quest ~nodes:[ three_plus_blk ] () ]) in
  assert_bool "3 attempts + 1 blocked-only fires cycle_outlier" (has_rule "cycle_outlier" fs_3b);
  assert_equal ~printer:Fun.id "3 attempt cycles (1 blocked-only)" (find_rule "cycle_outlier" fs_3b).observed

let case_plug_missing_repo_config _ =
  let ev_miss = mk_ev ~has_repo_config:false [ mk_quest () ] in
  let fs = Warden.run ev_miss in
  assert_bool "fires when backpack.json missing" (has_rule "missing_repo_config" fs);
  let f = find_rule "missing_repo_config" fs in
  assert_equal Warden.Minor f.severity;
  assert_equal ~printer:Fun.id "repo:backpack.json" f.evidence_ref;
  let j = Warden.to_json ev_miss fs in
  assert_equal (`String Names.w_no_repo_config)
    Yojson.Safe.Util.(j |> member "warnings" |> index 0 |> member "code");
  let ev_ok = mk_ev ~has_repo_config:true [ mk_quest () ] in
  assert_bool "clears when backpack.json present" (not (has_rule "missing_repo_config" (Warden.run ev_ok)));
  assert_equal `Null (Yojson.Safe.Util.member "warnings" (Warden.to_json ev_ok []))

let case_plug_3_minor_only_bounce _ =
  let bounced reason = clean_node ~entries:[
      entry ~to_:"todo" "create";
      entry ~cycle:1 ~to_:"handed_off" ~commit:"1111111" "handoff";
      entry ~cycle:2 ~to_:"todo" ~verdict:"needs_fix" ~reason "grade";
      entry ~cycle:2 ~to_:"handed_off" ~commit:"2222222" "handoff";
      entry ~cycle:2 ~to_:"approved" ~verdict:"ship" ~reason:"[minor] nit" "grade";
      entry ~cycle:2 ~to_:"landed" "land";
    ] () in
  let fs_hit = Warden.run (mk_ev [ mk_quest ~nodes:[ bounced "[minor] rename variable" ] () ]) in
  assert_bool "minor-only fires" (has_rule "minor_only_bounce" fs_hit);
  assert_equal ~printer:string_of_int 1 (find_rule "minor_only_bounce" fs_hit).cycle;
  (* [major] + [minor] does NOT fire *)
  let fs_major = Warden.run (mk_ev [ mk_quest ~nodes:[ bounced "[major] broken test; [minor] typo" ] () ]) in
  assert_bool "major+minor does not fire" (not (has_rule "minor_only_bounce" fs_major));
  (* [critical] + [minor] does NOT fire *)
  let fs_crit = Warden.run (mk_ev [ mk_quest ~nodes:[ bounced "[critical] crash; [minor] nit" ] () ]) in
  assert_bool "critical+minor does not fire" (not (has_rule "minor_only_bounce" fs_crit))

let case_plug_4_vacuous_test_bounce _ =
  let mk r = clean_node ~entries:[
      entry ~to_:"todo" "create";
      entry ~cycle:1 ~to_:"handed_off" ~commit:"1111111" "handoff";
      entry ~cycle:2 ~to_:"todo" ~verdict:"needs_fix" ~reason:r "grade";
      entry ~cycle:2 ~to_:"handed_off" ~commit:"2222222" "handoff";
      entry ~cycle:2 ~to_:"approved" ~verdict:"ship" "grade";
      entry ~cycle:2 ~to_:"landed" "land";
    ] () in
  List.iter (fun reason ->
      let fs = Warden.run (mk_ev [ mk_quest ~nodes:[ mk reason ] () ]) in
      assert_bool reason (has_rule "vacuous_test_bounce" fs);
      assert_equal ~printer:string_of_int 1 (find_rule "vacuous_test_bounce" fs).cycle)
    [ "[major] test can't fail even when logic deleted";
      "[major] test stays green under mutation";
      "[major] killed 0/1 mutant check" ];
  let fs_ok = Warden.run (mk_ev [ mk_quest ~nodes:[ mk "[major] missing flag validation" ] () ]) in
  assert_bool "non-vacuous does not fire" (not (has_rule "vacuous_test_bounce" fs_ok));
  (* Ticket #94: passing mutant receipt in CHECKED/NOT CHECKED/FOLLOW-UPS/GATE must NOT fire *)
  let predictor_fp_multiline =
    "VERDICT: needs_fix\n\
     MECHANICAL: no\n\
     GATE: exit 0\n\
     FINDINGS:\n\
     1. [major] stale desk fingerprints in live sports reports snapshot.\n\
     2. [major] inventory cardinality assertion expected 4 rows, got 5.\n\
     CHECKED: All five Parquet mutant families passed.\n\
     NOT CHECKED: live network mutant replay.\n\
     FOLLOW-UPS: [minor] document vacuous fixture helper." in
  let fs_fp_multi = Warden.run (mk_ev [ mk_quest ~nodes:[ mk predictor_fp_multiline ] () ]) in
  assert_bool "predictor multiline CHECKED mutant receipt does not fire"
    (not (has_rule "vacuous_test_bounce" fs_fp_multi));
  let predictor_fp_single =
    "FINDINGS: 1. [major] stale desk fingerprints; 2. [major] inventory cardinality assertion; CHECKED: All five Parquet mutant families passed." in
  let fs_fp_single = Warden.run (mk_ev [ mk_quest ~nodes:[ mk predictor_fp_single ] () ]) in
  assert_bool "predictor single-line CHECKED mutant receipt does not fire"
    (not (has_rule "vacuous_test_bounce" fs_fp_single));
  let mixed_case_inline =
    "FINDINGS: 1. [major] stale desk fingerprints; Checked: All five Parquet mutant families passed." in
  let fs_mixed = Warden.run (mk_ev [ mk_quest ~nodes:[ mk mixed_case_inline ] () ]) in
  assert_bool "mixed-case inline '; Checked:' mutant receipt does not fire"
    (not (has_rule "vacuous_test_bounce" fs_mixed));
  (* Preamble before CHECKED (no FINDINGS header) drops CHECKED receipt *)
  let preamble_fp =
    "[major] stale desk fingerprints and inventory cardinality mismatch; CHECKED: All five Parquet mutant families passed." in
  let fs_pre_fp = Warden.run (mk_ev [ mk_quest ~nodes:[ mk preamble_fp ] () ]) in
  assert_bool "preamble before CHECKED drops passing mutant receipt"
    (not (has_rule "vacuous_test_bounce" fs_pre_fp));
  let preamble_tp =
    "[major] terminal-queries test stays green when filter is removed; CHECKED: lint ok" in
  let fs_pre_tp = Warden.run (mk_ev [ mk_quest ~nodes:[ mk preamble_tp ] () ]) in
  assert_bool "preamble before CHECKED still fires on vacuous preamble"
    (has_rule "vacuous_test_bounce" fs_pre_tp);
  (* Ticket #94 true positives: predictor terminal-queries and terminal-cli FINDINGS *)
  let predictor_tp_queries =
    "VERDICT: needs_fix\n\
     GATE: exit 0\n\
     FINDINGS:\n\
     1. [major] node-matchup-10-terminal-queries: vacuous assertion can't fail when query rows are empty.\n\
     CHECKED: make check-full passed." in
  let fs_tp_q = Warden.run (mk_ev [ mk_quest ~nodes:[ mk predictor_tp_queries ] () ]) in
  assert_bool "predictor terminal-queries FINDINGS fires vacuous_test_bounce"
    (has_rule "vacuous_test_bounce" fs_tp_q);
  let predictor_tp_cli =
    "VERDICT: needs_fix\n\
     FINDINGS:\n\
     1. [major] node-matchup-11-terminal-cli: CLI test stays green under mutant deletion of exit-code check.\n\
     CHECKED: formatting ok." in
  let fs_tp_cli = Warden.run (mk_ev [ mk_quest ~nodes:[ mk predictor_tp_cli ] () ]) in
  assert_bool "predictor terminal-cli FINDINGS fires vacuous_test_bounce"
    (has_rule "vacuous_test_bounce" fs_tp_cli);
  (* Multi-role concatenated reason: CHECKED mutant in role 1 ignored; FINDINGS vacuous in role 2 caught *)
  let multi_role_fp =
    "[correctness] FINDINGS: 1. [major] stale desk fingerprints; CHECKED: All five Parquet mutant families passed. | \
     [craft] FINDINGS: 1. [minor] rename helper; CHECKED: static rules ok" in
  let fs_mr_fp = Warden.run (mk_ev [ mk_quest ~nodes:[ mk multi_role_fp ] () ]) in
  assert_bool "multi-role CHECKED mutant does not fire"
    (not (has_rule "vacuous_test_bounce" fs_mr_fp));
  let multi_role_tp =
    "[correctness] FINDINGS: 1. [major] stale desk fingerprints; CHECKED: All five Parquet mutant families passed. | \
     [craft] FINDINGS: 1. [major] test cannot fail when branch deleted; CHECKED: static rules ok" in
  let fs_mr_tp = Warden.run (mk_ev [ mk_quest ~nodes:[ mk multi_role_tp ] () ]) in
  assert_bool "multi-role FINDINGS vacuous still fires"
    (has_rule "vacuous_test_bounce" fs_mr_tp);
  (* Mid-prose lowercase 'not checked:' / 'gate:' and word-boundary 'UNCHECKED:' / 'INVESTIGATE:' stay inside FINDINGS *)
  let mid_prose =
    "FINDINGS:\n\
     1. [major] branch not checked: test stays green when error branch is deleted.\n\
     CHECKED: docs ok." in
  let fs_mid = Warden.run (mk_ev [ mk_quest ~nodes:[ mk mid_prose ] () ]) in
  assert_bool "mid-prose lowercase not checked: stays inside FINDINGS"
    (has_rule "vacuous_test_bounce" fs_mid);
  let sev_gate =
    "FINDINGS:\n\
     1. [major] gate: test stays green when validation is removed.\n\
     CHECKED: docs ok." in
  let fs_sev_gate = Warden.run (mk_ev [ mk_quest ~nodes:[ mk sev_gate ] () ]) in
  assert_bool "lowercase gate: after [major] stays inside FINDINGS"
    (has_rule "vacuous_test_bounce" fs_sev_gate);
  let word_boundary =
    "FINDINGS:\n\
     1. [major] UNCHECKED: path still passes; INVESTIGATE: mutant test stays green.\n\
     CHECKED: build ok." in
  let fs_wb = Warden.run (mk_ev [ mk_quest ~nodes:[ mk word_boundary ] () ]) in
  assert_bool "word-boundary UNCHECKED:/INVESTIGATE: does not end FINDINGS"
    (has_rule "vacuous_test_bounce" fs_wb);
  let extracted_fp = Warden.extract_findings_text predictor_fp_multiline in
  assert_bool "extract_findings_text excludes CHECKED text"
    (not (Tx.contains (String.lowercase_ascii extracted_fp) "mutant"));
  assert_bool "extract_findings_text retains FINDINGS text"
    (Tx.contains (String.lowercase_ascii extracted_fp) "inventory cardinality");
  (* Ticket #98: fixture/runner-blocked mutant suites and unrelated process-kill bugs must NOT fire *)
  List.iter (fun reason ->
      let fs = Warden.run (mk_ev [ mk_quest ~nodes:[ mk reason ] () ]) in
      assert_bool ("should not fire: " ^ reason) (not (has_rule "vacuous_test_bounce" fs)))
    [ "VERDICT: needs_fix\nFINDINGS:\n1. [major] old fixtures preventing the existing frontier mutant tests from running.";
      "FINDINGS:\n1. [major] mutant suite could not start due to missing test fixture.";
      "FINDINGS:\n1. [major] cleanup test does not kill stale worker pid on exit." ];
  (* Ticket #98 paired true positives: explicit mutant-survival/unkilled/vacuous findings MUST fire *)
  List.iter (fun reason ->
      let fs = Warden.run (mk_ev [ mk_quest ~nodes:[ mk reason ] () ]) in
      assert_bool ("should fire: " ^ reason) (has_rule "vacuous_test_bounce" fs))
    [ "FINDINGS:\n1. [major] vacuous mutant survived after deleting guard.";
      "FINDINGS:\n1. [major] frontier mutant survived because output assertion only checked length.";
      "FINDINGS:\n1. [major] mutant not killed when error branch was inverted.";
      "FINDINGS:\n1. [major] test fails to kill mutant on boundary condition." ];
  (* Ticket #156 & #161 negative fixtures: production vacuous predicates, FIX mutant advice, cross-finding pairing *)
  List.iter (fun reason ->
      let fs = Warden.run (mk_ev [ mk_quest ~nodes:[ mk reason ] () ]) in
      assert_bool ("ticket #156/#161 should not fire: " ^ reason)
        (not (has_rule "vacuous_test_bounce" fs)))
    [ "FINDINGS:\n1. [major] decoder every check succeeds vacuously on an empty array (missing parent citations).";
      "FINDINGS:\n1. [major] validator guard is tautological when input list is empty.";
      "FINDINGS:\n1. [major] A rehashed manifest escapes the typed boundary (production Not_found). FIX: add a mutant test covering rehashed manifests.";
      "FINDINGS:\n1. [major] Rehashed manifest escapes typed boundary. Suggested fix: add a mutant probe.";
      "FINDINGS:\n1. [major] Rehashed manifest escapes boundary.\n   FIX:\n   - add a mutant test that does not let mutants escape";
      "FINDINGS:\n1. [major] Stale cache keeps a surviving projection after reset.\n2. [minor] Consider checking mutants on the report loader.";
      "FINDINGS: 1. [major] Stale cache keeps a surviving projection; 2. [minor] Advise checking mutants on parser." ];
  (* Ticket #156 & #161 paired positive fixtures: real weak tests & mutant escapes MUST still fire *)
  List.iter (fun reason ->
      let fs = Warden.run (mk_ev [ mk_quest ~nodes:[ mk reason ] () ]) in
      assert_bool ("ticket #156/#161 should fire: " ^ reason)
        (has_rule "vacuous_test_bounce" fs))
    [ "FINDINGS:\n1. [major] test assertion succeeds vacuously on an empty array.";
      "FINDINGS:\n1. [major] unit suite check is tautological when fixtures are empty.";
      "FINDINGS:\n1. [major] mutant escaped: explicitly changing both forbidden databases still passed. FIX: assert both DBs reject writes.";
      "FINDINGS:\n1. [major] real production bug in parser.\n2. [major] test_report.ml mutant survived when guard was deleted.";
      "FINDINGS:\n1. [major] check is vacuous in the unit test.";
      "FINDINGS:\n1. [major] check is tautological in this suite.";
      "FINDINGS:\n1. [major] assertion fails to kill mutant.";
      "FINDINGS:\n1. [major] unkilled mutant.";
      "FINDINGS:\n1. [major] unit-test check is vacuous.";
      "FINDINGS:\n1. [major] hot-fix: test stays green when branch deleted." ]

let case_plug_5_grade_inversion _ =
  (* below 180s floor: 170s vs 50s (3.4x) does NOT fire *)
  let fast = clean_node ~samples:[
      sample "grade.wall_s" 170.; sample "author.wall_s" 50.;
      sample "grade.tokens_out" 100.; sample "author.tokens_out" 500.;
    ] () in
  assert_bool "below 180s floor" (not (has_rule "grade_inversion" (Warden.run (mk_ev [ mk_quest ~nodes:[ fast ] () ]))));
  (* > 180s & > 1.5x fires *)
  let slow_inv = clean_node ~samples:[
      sample "grade.wall_s" 240.; sample "author.wall_s" 100.;
      sample "grade.tokens_out" 100.; sample "author.tokens_out" 500.;
    ] () in
  assert_bool "wall inversion fires" (has_rule "grade_inversion" (Warden.run (mk_ev [ mk_quest ~nodes:[ slow_inv ] () ])));
  (* tokens_out inversion requires > 25k floor; small thinking-model grades do not false-fire *)
  let tok_small = clean_node ~samples:[
      sample "grade.wall_s" 100.; sample "author.wall_s" 120.;
      sample "grade.tokens_out" 12_000.; sample "author.tokens_out" 6_000.;
    ] () in
  assert_bool "below 25k tok floor does not invert"
    (not (has_rule "grade_inversion" (Warden.run (mk_ev [ mk_quest ~nodes:[ tok_small ] () ]))));
  let tok_inv = clean_node ~samples:[
      sample "grade.wall_s" 100.; sample "author.wall_s" 120.;
      sample "grade.tokens_out" 30_000.; sample "author.tokens_out" 15_000.;
    ] () in
  assert_bool "token inversion > 25k fires" (has_rule "grade_inversion" (Warden.run (mk_ev [ mk_quest ~nodes:[ tok_inv ] () ])));
  (* missing author metrics (0.) must NOT false-fire *)
  let no_author = clean_node ~samples:[ sample "grade.wall_s" 250.; sample "grade.tokens_out" 900. ] () in
  assert_bool "missing author does not invert"
    (not (has_rule "grade_inversion" (Warden.run (mk_ev [ mk_quest ~nodes:[ no_author ] () ]))));
  (* 3-role high-blast-radius scales token threshold with 1.5x headroom (> 75k & > 4.5x author) *)
  let hbr_spec =
    Result.get_ok
      (Quest_spec.parse_string
         {|{"version":1,"quest":"q1","title":"Q1","tldr":"t","bump":"minor","chapters":{"nodes":[{"id":"n1","title":"N1","lane":"high-blast-radius","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ) in
  let hbr_within = clean_node ~samples:[
      sample "grade.wall_s" 100.; sample "author.wall_s" 120.;
      sample "grade.tokens_out" 80_000.; sample "author.tokens_out" 20_000.;
    ] () in
  assert_bool "3-role within 4.5x does not invert"
    (not (has_rule "grade_inversion" (Warden.run (mk_ev [ mk_quest ~quest_spec:(Some hbr_spec) ~nodes:[ hbr_within ] () ]))));
  let hbr_over = clean_node ~samples:[
      sample "grade.wall_s" 100.; sample "author.wall_s" 120.;
      sample "grade.tokens_out" 95_000.; sample "author.tokens_out" 20_000.;
    ] () in
  let fs_hbr = Warden.run (mk_ev [ mk_quest ~quest_spec:(Some hbr_spec) ~nodes:[ hbr_over ] () ]) in
  assert_bool "3-role > 75k & > 4.5x still inverts" (has_rule "grade_inversion" fs_hbr);
  assert_equal ~printer:Fun.id "> 75k & grade.tokens_out > 4.5x author (3 roles)"
    (find_rule "grade_inversion" fs_hbr).threshold;
  (* Ticket #117: 1/3 partial author coverage pairs strictly on matched cycle c1
     for BOTH time and tokens_out — never sums all 3 grade cycles against 1 author cycle *)
  let partial_time_no_inv = clean_node ~samples:[
      sample ~cycle:1 "grade.active_s" 100.; sample ~cycle:1 "author.active_s" 150.;
      sample ~cycle:2 "grade.active_s" 120.;
      sample ~cycle:3 "grade.active_s" 140.;
    ] () in
  assert_bool "1/3 partial author time does not fabricate grade_inversion"
    (not (has_rule "grade_inversion" (Warden.run (mk_ev [ mk_quest ~nodes:[ partial_time_no_inv ] () ]))));
  let partial_tok_no_inv = clean_node ~samples:[
      sample ~cycle:1 "grade.tokens_out" 12_000.; sample ~cycle:1 "author.tokens_out" 15_000.;
      sample ~cycle:2 "grade.tokens_out" 15_000.;
      sample ~cycle:3 "grade.tokens_out" 18_000.;
    ] () in
  assert_bool "1/3 partial author tokens_out does not fabricate grade_inversion"
    (not (has_rule "grade_inversion" (Warden.run (mk_ev [ mk_quest ~nodes:[ partial_tok_no_inv ] () ]))));
  (* 0/3 paired cycles (grade on c1, author only on c2) declines cleanly *)
  let zero_paired = clean_node ~samples:[
      sample ~cycle:1 "grade.active_s" 250.; sample ~cycle:1 "grade.tokens_out" 40_000.;
      sample ~cycle:2 "author.active_s" 80.; sample ~cycle:2 "author.tokens_out" 5_000.;
    ] () in
  assert_bool "0 paired cycles declines grade_inversion"
    (not (has_rule "grade_inversion" (Warden.run (mk_ev [ mk_quest ~nodes:[ zero_paired ] () ]))));
  (* 1/3 paired where c1 itself genuinely inverts DOES fire and reports 1/3 cycles;
     also verifies unpaired c2 grade.roles=3 does not dilute c1's paired role count *)
  let partial_tok_real_inv = clean_node ~samples:[
      sample ~cycle:1 "grade.tokens_out" 30_000.; sample ~cycle:1 "author.tokens_out" 10_000.;
      sample ~cycle:1 "grade.roles" 1.;
      sample ~cycle:2 "grade.tokens_out" 20_000.; sample ~cycle:2 "grade.roles" 3.;
      sample ~cycle:3 "grade.tokens_out" 20_000.;
    ] () in
  let fs_pt = Warden.run (mk_ev [ mk_quest ~nodes:[ partial_tok_real_inv ] () ]) in
  assert_bool "1/3 genuine paired token inversion fires" (has_rule "grade_inversion" fs_pt);
  let f_pt = find_rule "grade_inversion" fs_pt in
  assert_bool "reports 1/3 paired coverage" (Tx.contains f_pt.observed "1/3 cycles");
  assert_bool "uses paired c1 n_roles=1 not unpaired c2 n_roles=3" (not (Tx.contains f_pt.threshold "3 roles"));
  (* 3/3 paired time & token inversions report 3/3 cycles *)
  let three_of_three_time = clean_node ~samples:[
      sample ~cycle:1 "grade.active_s" 90.; sample ~cycle:1 "author.active_s" 40.;
      sample ~cycle:2 "grade.active_s" 90.; sample ~cycle:2 "author.active_s" 40.;
      sample ~cycle:3 "grade.active_s" 90.; sample ~cycle:3 "author.active_s" 40.;
    ] () in
  let fs_3t = Warden.run (mk_ev [ mk_quest ~nodes:[ three_of_three_time ] () ]) in
  assert_bool "3/3 paired time inversion fires" (has_rule "grade_inversion" fs_3t);
  assert_bool "3/3 time reports 3/3 paired cycles" (Tx.contains (find_rule "grade_inversion" fs_3t).summary "3/3 paired cycles");
  let three_of_three_tok = clean_node ~samples:[
      sample ~cycle:1 "grade.tokens_out" 12_000.; sample ~cycle:1 "author.tokens_out" 5_000.;
      sample ~cycle:2 "grade.tokens_out" 12_000.; sample ~cycle:2 "author.tokens_out" 5_000.;
      sample ~cycle:3 "grade.tokens_out" 12_000.; sample ~cycle:3 "author.tokens_out" 5_000.;
    ] () in
  let fs_3k = Warden.run (mk_ev [ mk_quest ~nodes:[ three_of_three_tok ] () ]) in
  assert_bool "3/3 paired token inversion fires" (has_rule "grade_inversion" fs_3k);
  assert_bool "3/3 tok reports 3/3 paired cycles" (Tx.contains (find_rule "grade_inversion" fs_3k).summary "3/3 paired cycles")

let case_plug_6_coverage_gap _ =
  (* modern quest with 0 samples fires *)
  let unmeasured = clean_node ~entries:(clean_entries ~ts:"2026-11-23T12:00:00Z" ()) ~samples:[] () in
  assert_bool "modern missing samples fires"
    (has_rule "coverage_gap" (Warden.run (mk_ev [ mk_quest ~nodes:[ unmeasured ] () ])));
  (* legacy pre-2026-11-21 quest with 0 samples is skipped *)
  let legacy = clean_node ~entries:(clean_entries ~ts:"2026-11-18T12:00:00Z" ()) ~samples:[] () in
  assert_bool "legacy pre-metrics skipped"
    (not (has_rule "coverage_gap" (Warden.run (mk_ev [ mk_quest ~nodes:[ legacy ] () ]))))

let case_plug_7_desk_leak _ =
  let open_grade = { Warden.di_run_id = "grade-n1-c1-a1"; di_quest = "q1"; di_node = "n1";
                     di_path = ".bp3/worktrees/grade-n1-c1-a1"; di_missing = false } in
  let missing_grade = { open_grade with di_missing = true } in
  let quest_desk = { open_grade with di_run_id = "quest-q1"; di_node = "(quest)" } in
  assert_bool "open grade desk on landed fires"
    (has_rule "desk_leak" (Warden.run (mk_ev [ mk_quest ~desks:[ open_grade ] () ])));
  assert_bool "missing desk ignored"
    (not (has_rule "desk_leak" (Warden.run (mk_ev [ mk_quest ~desks:[ missing_grade ] () ]))));
  assert_bool "quest desk ignored"
    (not (has_rule "desk_leak" (Warden.run (mk_ev [ mk_quest ~desks:[ quest_desk ] () ]))));
  (* >= 3 identical E_* refusals fires; 2 does not *)
  let mk_ref n =
    let refs = List.init n (fun _ -> entry ~refused:true ~err:"E_DIRTY_TREE" "refused") in
    clean_node ~entries:(clean_entries () @ refs) () in
  assert_bool "2 refusals ok" (not (has_rule "desk_leak" (Warden.run (mk_ev [ mk_quest ~nodes:[ mk_ref 2 ] () ]))));
  assert_bool "3 refusals fires" (has_rule "desk_leak" (Warden.run (mk_ev [ mk_quest ~nodes:[ mk_ref 3 ] () ])))

let case_plug_8_post_land_bugfix _ =
  let plc = [ { Warden.plc_sha = "deadbeef123456"; plc_subject = "fix: missed edge case"; plc_ts = None; plc_files = None; plc_patch = None } ] in
  let fs = Warden.run (mk_ev [ mk_quest ~post_land:plc () ]) in
  assert_bool "post_land fires" (has_rule "post_land_bugfix" fs);
  let f = find_rule "post_land_bugfix" fs in
  assert_equal ~printer:Fun.id "1 commits" f.observed;
  assert_equal ~printer:Fun.id "git:deadbee" f.evidence_ref

(* ---------- Layer 2 plugs ---------- *)

let case_plug_9_tool_retry_loop _ =
  let errs n = List.init n (fun i ->
      ev_tool ~cmd:"make check" ~err:true ~err_sig:"Error: Unbound value foo" ~step:(i + 1) ()) in
  assert_bool "2 consecutive ok"
    (not (has_rule "tool_retry_loop" (Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~events:(errs 2) () ] () ]))));
  let fs3 = Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~events:(errs 3) () ] () ]) in
  assert_bool "3 consecutive same-signature fires" (has_rule "tool_retry_loop" fs3);
  assert_equal ~printer:Fun.id "tx:/tmp/tx.jsonl#step:1" (find_rule "tool_retry_loop" fs3).evidence_ref;
  (* non-consecutive 3x same failing command + signature also fires *)
  let non_consec = [
    ev_tool ~cmd:"dune build" ~err:true ~err_sig:"Error: Unbound module X" ~step:2 ();
    ev_tool ~cmd:"ls" ~err:false ~step:3 ();
    ev_tool ~cmd:"dune build" ~err:true ~err_sig:"Error: Unbound module X" ~step:4 ();
    ev_tool ~cmd:"ls" ~err:false ~step:5 ();
    ev_tool ~cmd:"dune build" ~err:true ~err_sig:"Error: Unbound module X" ~step:6 ();
  ] in
  let fs_same = Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~events:non_consec () ] () ]) in
  assert_bool "3x identical cmd+sig fires" (has_rule "tool_retry_loop" fs_same);
  assert_equal ~printer:Fun.id "tx:/tmp/tx.jsonl#step:2" (find_rule "tool_retry_loop" fs_same).evidence_ref;
  (* Ticket #157: 3 successive distinct independent red probes under shared sandbox prefix do NOT fire *)
  let shared_prefix = "bash -c 'set -euo pipefail; export SANDBOX_ROOT=/tmp/bp3-desks/bp3-12345678/runs/long-node-slug; " in
  let probe_ev step turn test_name err_out =
    let cmd = shared_prefix ^ "pytest -k " ^ test_name ^ "'" in
    ev_tool ~name:"bash" ~cmd:(Tx.cmd_head cmd) ~err:true
      ~err_sig:(Tx.error_signature ~cmd ~result_text:err_out) ~step ~turn () in
  let distinct_probes_consec = [
    probe_ev 50 1 "test_missing_parent" "FAILED test_decoder.py::test_missing_parent - AssertionError: expected [] rejected";
    probe_ev 51 2 "test_stale_cursor" "FAILED test_cursor.py::test_stale_cursor - AssertionError: expected rev 4 got 3";
    probe_ev 52 3 "test_empty_memo" "FAILED test_memo.py::test_empty_memo - AssertionError: expected non-empty summary";
  ] in
  assert_bool "3 consecutive distinct red probes under shared prefix do not fire"
    (not (has_rule "tool_retry_loop"
            (Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~role:"grade" ~events:distinct_probes_consec () ] () ]))));
  (* Ticket #157: generic exit-code errors under >80-char shared prefix discriminate by normalized full command *)
  let generic_distinct = [
    probe_ev 60 1 "test_alpha" "Command exited with code 1";
    probe_ev 61 2 "test_beta" "Command exited with code 1";
    probe_ev 62 3 "test_gamma" "Command exited with code 1";
  ] in
  assert_bool "3 distinct generic-exit probes under >80-char shared prefix do not fire"
    (not (has_rule "tool_retry_loop"
            (Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~role:"grade" ~events:generic_distinct () ] () ]))));
  let generic_stuck = [
    probe_ev 70 1 "test_alpha" "Command exited with code 1";
    probe_ev 71 2 "test_alpha" "Command exited with code 1";
    probe_ev 72 3 "test_alpha" "Command exited with code 1";
  ] in
  assert_bool "3 identical generic-exit failures still fire"
    (has_rule "tool_retry_loop"
       (Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~role:"grade" ~events:generic_stuck () ] () ])));
  (* Ticket #157: volatile temp paths, timestamps, durations, and PIDs normalize to same signature *)
  let stuck_noisy = [
    probe_ev 80 1 "test_alpha" "2026-12-23T10:01:02Z pid=1001 FAIL /tmp/bp3-aaa111/t.ml: expected 1 got 2 (0.12s)";
    ev_tool ~cmd:"ls" ~err:false ~step:81 ~turn:2 ();
    probe_ev 82 3 "test_alpha" "2026-12-23T10:02:09Z pid=2002 FAIL /tmp/bp3-bbb222/t.ml: expected 1 got 2 (0.45s)";
    ev_tool ~cmd:"ls" ~err:false ~step:83 ~turn:4 ();
    probe_ev 84 5 "test_alpha" "2026-12-23T10:03:15Z pid=3003 FAIL /tmp/bp3-ccc333/t.ml: expected 1 got 2 (1.03s)";
  ] in
  assert_bool "3 unchanged failures with volatile paths/timestamps/PIDs fire"
    (has_rule "tool_retry_loop"
       (Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~events:stuck_noisy () ] () ])));
  (* Running-intersection streak: {A,B} -> {B,C} -> {C} has empty 3-turn intersection and must NOT fire *)
  let transitive_disjoint = [
    ev_tool ~cmd:"run" ~err:true ~err_sig:"errA" ~step:10 ~turn:1 ();
    ev_tool ~cmd:"run" ~err:true ~err_sig:"errB" ~step:10 ~turn:1 ();
    ev_tool ~cmd:"run" ~err:true ~err_sig:"errB" ~step:20 ~turn:2 ();
    ev_tool ~cmd:"run" ~err:true ~err_sig:"errC" ~step:20 ~turn:2 ();
    ev_tool ~cmd:"run" ~err:true ~err_sig:"errC" ~step:30 ~turn:3 ();
  ] in
  assert_bool "pairwise {A,B}->{B,C}->{C} resets running intersection and does not fire"
    (not (has_rule "tool_retry_loop"
            (Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~events:transitive_disjoint () ] () ]))))

let case_plug_9_groups_same_turn_parallel_errors _ =
  (* 4 parallel failing edit_file calls in ONE planner turn (Ticket #11 evidence) -> 0 findings *)
  let batch4 = List.init 4 (fun _ ->
      ev_tool ~name:"edit_file" ~cmd:"" ~err:true ~step:2920 ~turn:1 ()) in
  assert_bool "4 parallel errors in 1 turn do not fire"
    (not (has_rule "tool_retry_loop" (Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~events:batch4 () ] () ]))));
  (* 3 parallel identical failing commands in ONE turn -> 1 distinct failing turn -> 0 findings *)
  let same_turn_cmd = List.init 3 (fun _ ->
      ev_tool ~name:"run_command" ~cmd:"pytest" ~err:true ~step:10 ~turn:5 ()) in
  assert_bool "3 parallel identical failing cmds in 1 turn do not fire"
    (not (has_rule "tool_retry_loop" (Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~events:same_turn_cmd () ] () ]))));
  (* Mixed parallel turn (ok + errors) breaks consecutive failing-turn streak *)
  let mixed_mid = [
    ev_tool ~cmd:"a" ~err:true ~step:10 ~turn:1 ();
    ev_tool ~cmd:"b" ~err:false ~step:20 ~turn:2 ();
    ev_tool ~cmd:"c" ~err:true ~step:20 ~turn:2 ();
    ev_tool ~cmd:"d" ~err:true ~step:20 ~turn:2 ();
    ev_tool ~cmd:"e" ~err:true ~step:30 ~turn:3 ();
  ] in
  assert_bool "mixed parallel turn resets streak"
    (not (has_rule "tool_retry_loop" (Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~events:mixed_mid () ] () ]))));
  (* 3 distinct wholly-failing turns sharing a signature (even with batched errors inside) still fire *)
  let three_turns = [
    ev_tool ~cmd:"make check" ~err:true ~err_sig:"Error: type mismatch" ~step:10 ~turn:1 ();
    ev_tool ~cmd:"make check" ~err:true ~err_sig:"Error: type mismatch" ~step:20 ~turn:2 ();
    ev_tool ~cmd:"other" ~err:true ~err_sig:"Error: other" ~step:20 ~turn:2 ();
    ev_tool ~cmd:"make check" ~err:true ~err_sig:"Error: type mismatch" ~step:30 ~turn:3 ();
  ] in
  let fs3 = Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~events:three_turns () ] () ]) in
  assert_bool "3 distinct failing turns sharing signature fire" (has_rule "tool_retry_loop" fs3);
  assert_equal ~printer:Fun.id "tx:/tmp/tx.jsonl#step:10" (find_rule "tool_retry_loop" fs3).evidence_ref;
  (* End-to-end Claude_tx streamed message.id grouping: 4 tool_use across 2 JSONL lines sharing message.id *)
  let claude_streamed = String.concat "\n" [
    {|{"type":"user","timestamp":"2026-11-30T10:00:00Z","sessionId":"s1","message":{"content":"go"}}|};
    {|{"type":"assistant","timestamp":"2026-11-30T10:00:01Z","sessionId":"s1","message":{"id":"msg_batch","model":"claude-sonnet-4-6","usage":{"input_tokens":10,"output_tokens":5,"cache_read_input_tokens":0,"cache_creation_input_tokens":0},"content":[{"type":"tool_use","id":"t1","name":"Edit","input":{}},{"type":"tool_use","id":"t2","name":"Edit","input":{}}]}}|};
    {|{"type":"assistant","timestamp":"2026-11-30T10:00:01Z","sessionId":"s1","message":{"id":"msg_batch","model":"claude-sonnet-4-6","usage":{"input_tokens":10,"output_tokens":8,"cache_read_input_tokens":0,"cache_creation_input_tokens":0},"content":[{"type":"tool_use","id":"t3","name":"Edit","input":{}},{"type":"tool_use","id":"t4","name":"Edit","input":{}}]}}|};
    {|{"type":"user","timestamp":"2026-11-30T10:00:02Z","sessionId":"s1","message":{"content":[{"type":"tool_result","tool_use_id":"t1","is_error":true},{"type":"tool_result","tool_use_id":"t2","is_error":true},{"type":"tool_result","tool_use_id":"t3","is_error":true},{"type":"tool_result","tool_use_id":"t4","is_error":true}]}}|};
  ] in
  let ctx = Claude_tx.parse claude_streamed in
  assert_equal ~printer:string_of_int 4 (List.length ctx.tool_events);
  assert_bool "claude streamed message.id shares 1 te_turn"
    (List.for_all (fun (e : Tx.tool_event) -> e.te_turn = 1) ctx.tool_events);
  assert_bool "claude streamed 4 parallel errs do not fire"
    (not (has_rule "tool_retry_loop" (Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~events:ctx.tool_events () ] () ]))));
  let csess = Claude_tx.parse_session claude_streamed in
  assert_equal ~printer:string_of_int 4 (List.length csess.s_events);
  assert_bool "claude parse_session shares 1 te_turn"
    (List.for_all (fun (e : Tx.tool_event) -> e.te_turn = 1) csess.s_events);
  (* Claude_tx.parse & parse_session populate distinct vs identical te_err_sig *)
  let claude_probes = String.concat "\n" [
    {|{"type":"user","timestamp":"2026-11-30T10:00:00Z","sessionId":"s2","message":{"content":"grade"}}|};
    {|{"type":"assistant","timestamp":"2026-11-30T10:00:01Z","sessionId":"s2","message":{"id":"m1","model":"claude-sonnet-4-6","usage":{"input_tokens":10,"output_tokens":5,"cache_read_input_tokens":0,"cache_creation_input_tokens":0},"content":[{"type":"tool_use","id":"c1","name":"Bash","input":{"command":"bash -c 'run probe'"}}]}}|};
    {|{"type":"user","timestamp":"2026-11-30T10:00:02Z","sessionId":"s2","message":{"content":[{"type":"tool_result","tool_use_id":"c1","is_error":true,"content":"FAIL: test_alpha expected 1 got 2"}]}}|};
    {|{"type":"assistant","timestamp":"2026-11-30T10:00:03Z","sessionId":"s2","message":{"id":"m2","model":"claude-sonnet-4-6","usage":{"input_tokens":10,"output_tokens":5,"cache_read_input_tokens":0,"cache_creation_input_tokens":0},"content":[{"type":"tool_use","id":"c2","name":"Bash","input":{"command":"bash -c 'run probe'"}}]}}|};
    {|{"type":"user","timestamp":"2026-11-30T10:00:04Z","sessionId":"s2","message":{"content":[{"type":"tool_result","tool_use_id":"c2","is_error":true,"content":"FAIL: test_beta expected true got false"}]}}|};
    {|{"type":"assistant","timestamp":"2026-11-30T10:00:05Z","sessionId":"s2","message":{"id":"m3","model":"claude-sonnet-4-6","usage":{"input_tokens":10,"output_tokens":5,"cache_read_input_tokens":0,"cache_creation_input_tokens":0},"content":[{"type":"tool_use","id":"c3","name":"Bash","input":{"command":"bash -c 'run probe'"}}]}}|};
    {|{"type":"user","timestamp":"2026-11-30T10:00:06Z","sessionId":"s2","message":{"content":[{"type":"tool_result","tool_use_id":"c3","is_error":true,"content":"FAIL: test_alpha expected 1 got 2"}]}}|};
  ] in
  let check_claude_sigs label (evs : Tx.tool_event list) =
    assert_equal ~msg:label ~printer:string_of_int 3 (List.length evs);
    let e0 = List.nth evs 0 and e1 = List.nth evs 1 and e2 = List.nth evs 2 in
    assert_bool (label ^ " non-empty & distinct") (e0.te_err_sig <> "" && e0.te_err_sig <> e1.te_err_sig);
    assert_equal ~msg:(label ^ " identical repeat") ~printer:Fun.id e0.te_err_sig e2.te_err_sig in
  check_claude_sigs "Claude_tx.parse" (Claude_tx.parse claude_probes).tool_events;
  check_claude_sigs "Claude_tx.parse_session" (Claude_tx.parse_session claude_probes).s_events

let law_parallel_duplication_within_turn_never_inflates_retry_loop =
  let open QCheck2.Gen in
  QCheck2.Test.make ~count:200 ~name:"law_parallel_duplication_within_turn_never_inflates_retry_loop"
    (pair (int_range 1 6) (int_range 1 2))
    (fun (fanout, n_turns) ->
      let events = List.concat (List.init n_turns (fun t ->
          List.init fanout (fun _ ->
              ev_tool ~name:"edit_file" ~cmd:"same_cmd" ~err:true ~step:((t + 1) * 10) ~turn:(t + 1) ()))) in
      not (has_rule "tool_retry_loop" (Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~events () ] () ]))))

let case_plug_10_full_gate_in_author _ =
  let two_full = [
    ev_tool ~cmd:"make check-full" ~step:5 ();
    ev_tool ~cmd:"make check-full" ~step:12 ();
  ] in
  let fs_a = Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~role:"author" ~events:two_full () ] () ]) in
  assert_bool "2x in author fires" (has_rule "full_gate_in_author" fs_a);
  assert_equal ~printer:Fun.id "tx:/tmp/tx.jsonl#step:12" (find_rule "full_gate_in_author" fs_a).evidence_ref;
  (* grader running make check-full is never flagged *)
  let fs_g = Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~role:"grade" ~events:two_full () ] () ]) in
  assert_bool "grade ignored" (not (has_rule "full_gate_in_author" fs_g))

let case_plug_11_context_bloat_harness_aware _ =
  (* 200k/497k/500k are fine on agy (500k limit) while >150k bloats on claude/pi *)
  assert_bool "agy 200k ok"
    (not (has_rule "context_bloat" (Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~run:"agy:a1" ~ctx:200_000 () ] () ]))));
  assert_bool "agy 497k ok"
    (not (has_rule "context_bloat" (Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~run:"agy:a1" ~ctx:497_000 () ] () ]))));
  assert_bool "agy 500k boundary ok"
    (not (has_rule "context_bloat" (Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~run:"agy:a1" ~ctx:500_000 () ] () ]))));
  let fs_agy_over = Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~run:"agy:a1" ~ctx:520_000 () ] () ]) in
  assert_bool "agy 520k fires" (has_rule "context_bloat" fs_agy_over);
  assert_equal ~printer:Fun.id "> 500k tok (agy)" (find_rule "context_bloat" fs_agy_over).threshold;
  assert_bool "claude 160k fires"
    (has_rule "context_bloat" (Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~run:"claude:s1" ~ctx:160_000 () ] () ])));
  assert_bool "pi 140k ok"
    (not (has_rule "context_bloat" (Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~run:"pi:p1" ~ctx:140_000 () ] () ]))));
  (* turns <= 45 with low tokens is ok; turns > 45 fires regardless of token count *)
  assert_bool "turns 35 with low tokens ok"
    (not (has_rule "context_bloat" (Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~run:"agy:a1" ~ctx:90_000 ~turns:35 () ] () ]))));
  assert_bool "turns > 45 fires"
    (has_rule "context_bloat" (Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~run:"agy:a1" ~ctx:50_000 ~turns:46 () ] () ])));
  (* deduplicated per (quest, jt_run): multi-cycle inline author session emits 1 peak finding *)
  let dup_traces = [
    mk_trace ~node:"n1" ~cycle:1 ~run:"agy:same" ~ctx:520_000 ~turns:10 ();
    mk_trace ~node:"n2" ~cycle:1 ~run:"agy:same" ~ctx:590_000 ~turns:8 ();
    mk_trace ~node:"n2" ~cycle:1 ~role:"grade" ~run:"agy:g1" ~ctx:50_000 ~turns:48 ();
  ] in
  let fs_dup = List.filter (fun (f : Warden.finding) -> f.rule = "context_bloat")
      (Warden.run (mk_ev [ mk_quest ~traces:dup_traces () ])) in
  assert_equal ~printer:string_of_int 2 (List.length fs_dup);
  assert_bool "peak 590k kept" (List.exists (fun (f : Warden.finding) -> Tx.contains f.observed "590k") fs_dup)

let case_plug_11_compact_advisory_80pct_threshold _ =
  let run_one ?(role = "author") ~run ~ctx ?(turns = 10) () =
    Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~role ~run ~ctx ~turns () ] () ]) in
  (* AGY: <400k clean, [400k, 500k] compact_advisory Minor, >500k context_bloat Minor only *)
  let fs_agy_399 = run_one ~run:"agy:a1" ~ctx:399_000 () in
  assert_bool "agy 399k no compact_advisory" (not (has_rule "compact_advisory" fs_agy_399));
  assert_bool "agy 399k no context_bloat" (not (has_rule "context_bloat" fs_agy_399));
  let fs_agy_400 = run_one ~run:"agy:a1" ~ctx:400_000 () in
  assert_bool "agy 400k boundary fires compact_advisory" (has_rule "compact_advisory" fs_agy_400);
  assert_bool "agy 400k no context_bloat" (not (has_rule "context_bloat" fs_agy_400));
  let fs_agy_420 = run_one ~run:"agy:a1" ~ctx:420_000 ~turns:12 () in
  assert_bool "agy 420k fires compact_advisory" (has_rule "compact_advisory" fs_agy_420);
  assert_bool "agy 420k no context_bloat" (not (has_rule "context_bloat" fs_agy_420));
  let f_agy = find_rule "compact_advisory" fs_agy_420 in
  assert_equal Warden.Minor f_agy.severity;
  assert_equal Warden.Session f_agy.layer;
  assert_equal ~printer:Fun.id "420k tok (12 turns)" f_agy.observed;
  assert_equal ~printer:Fun.id ">= 400k tok (80% of agy limit)" f_agy.threshold;
  assert_equal ~printer:Fun.id
    "author context reached 420k tokens (>= 80% of 500k agy limit); run /compact before next node"
    f_agy.summary;
  let fs_agy_510 = run_one ~run:"agy:a1" ~ctx:510_000 () in
  assert_bool "agy 510k fires context_bloat" (has_rule "context_bloat" fs_agy_510);
  assert_bool "agy 510k does not double-fire compact_advisory" (not (has_rule "compact_advisory" fs_agy_510));
  assert_equal Warden.Minor (find_rule "context_bloat" fs_agy_510).severity;
  (* Pi/Claude: <120k clean, [120k, 150k] compact_advisory Minor, >150k context_bloat Minor only *)
  let fs_pi_119 = run_one ~run:"pi:p1" ~ctx:119_000 () in
  assert_bool "pi 119k no compact_advisory" (not (has_rule "compact_advisory" fs_pi_119));
  assert_bool "pi 119k no context_bloat" (not (has_rule "context_bloat" fs_pi_119));
  let fs_claude_119 = run_one ~run:"claude:c1" ~ctx:119_000 () in
  assert_bool "claude 119k no compact_advisory" (not (has_rule "compact_advisory" fs_claude_119));
  assert_bool "claude 119k no context_bloat" (not (has_rule "context_bloat" fs_claude_119));
  let fs_pi_130 = run_one ~run:"pi:p1" ~ctx:130_000 ~turns:8 () in
  assert_bool "pi 130k fires compact_advisory" (has_rule "compact_advisory" fs_pi_130);
  assert_bool "pi 130k no context_bloat" (not (has_rule "context_bloat" fs_pi_130));
  let f_pi = find_rule "compact_advisory" fs_pi_130 in
  assert_equal Warden.Minor f_pi.severity;
  assert_equal Warden.Session f_pi.layer;
  assert_equal ~printer:Fun.id "130k tok (8 turns)" f_pi.observed;
  assert_equal ~printer:Fun.id ">= 120k tok (80% of claude/pi limit)" f_pi.threshold;
  assert_equal ~printer:Fun.id
    "author context reached 130k tokens (>= 80% of 150k claude/pi limit); run /compact before next node"
    f_pi.summary;
  let fs_claude_130 = run_one ~run:"claude:c1" ~ctx:130_000 () in
  assert_bool "claude 130k fires compact_advisory" (has_rule "compact_advisory" fs_claude_130);
  assert_bool "claude 130k no context_bloat" (not (has_rule "context_bloat" fs_claude_130));
  let fs_pi_160 = run_one ~run:"pi:p1" ~ctx:160_000 () in
  assert_bool "pi 160k fires context_bloat" (has_rule "context_bloat" fs_pi_160);
  assert_bool "pi 160k does not double-fire compact_advisory" (not (has_rule "compact_advisory" fs_pi_160));
  let fs_claude_160 = run_one ~run:"claude:c1" ~ctx:160_000 () in
  assert_bool "claude 160k fires context_bloat" (has_rule "context_bloat" fs_claude_160);
  assert_bool "claude 160k does not double-fire compact_advisory" (not (has_rule "compact_advisory" fs_claude_160));
  (* Grade role at >= 80% does not emit compact_advisory *)
  let fs_grade_420 = run_one ~role:"grade" ~run:"agy:g1" ~ctx:420_000 () in
  assert_bool "grade role does not emit compact_advisory" (not (has_rule "compact_advisory" fs_grade_420));
  (* Multi-cycle dedup: one run crossing 420k then 510k emits ONLY context_bloat *)
  let multi_band = [
    mk_trace ~node:"n1" ~cycle:1 ~run:"agy:same" ~ctx:420_000 ~turns:10 ();
    mk_trace ~node:"n2" ~cycle:1 ~run:"agy:same" ~ctx:510_000 ~turns:14 ();
  ] in
  let fs_multi = Warden.run (mk_ev [ mk_quest ~traces:multi_band () ]) in
  let ctx_findings = List.filter (fun (f : Warden.finding) ->
      f.rule = "context_bloat" || f.rule = "compact_advisory") fs_multi in
  assert_equal ~printer:string_of_int 1 (List.length ctx_findings);
  assert_equal ~printer:Fun.id "context_bloat" (List.hd ctx_findings).rule;
  (* Multi-cycle dedup: 420k advisory then turn-based bloat (>45 turns, lower tok) emits ONLY context_bloat *)
  let turn_over_adv = [
    mk_trace ~node:"n1" ~cycle:1 ~run:"agy:same2" ~ctx:420_000 ~turns:10 ();
    mk_trace ~node:"n2" ~cycle:1 ~run:"agy:same2" ~ctx:60_000 ~turns:46 ();
  ] in
  let fs_turn = Warden.run (mk_ev [ mk_quest ~traces:turn_over_adv () ]) in
  let turn_findings = List.filter (fun (f : Warden.finding) ->
      f.rule = "context_bloat" || f.rule = "compact_advisory") fs_turn in
  assert_equal ~printer:string_of_int 1 (List.length turn_findings);
  assert_equal ~printer:Fun.id "context_bloat" (List.hd turn_findings).rule;
  (* Multi-cycle dedup within advisory band keeps peak 460k *)
  let adv_peak = [
    mk_trace ~node:"n1" ~cycle:1 ~run:"agy:same3" ~ctx:420_000 ~turns:10 ();
    mk_trace ~node:"n2" ~cycle:1 ~run:"agy:same3" ~ctx:460_000 ~turns:12 ();
  ] in
  let fs_adv = Warden.run (mk_ev [ mk_quest ~traces:adv_peak () ]) in
  let adv_findings = List.filter (fun (f : Warden.finding) -> f.rule = "compact_advisory") fs_adv in
  assert_equal ~printer:string_of_int 1 (List.length adv_findings);
  assert_bool "peak 460k kept" (Tx.contains (List.hd adv_findings).observed "460k")

let case_plug_11_model_aware_context_limits _ =
  let run_one ?(role = "author") ~run ~model ~ctx () =
    Warden.run (mk_ev [ mk_quest ~traces:[ mk_trace ~role ~run ~model ~ctx ~turns:10 () ] () ]) in
  (* 1M-class models (gemini-4-neon, carbon, neon, claude-opus-4-6[1m], claude-sonnet-4-6-1m):
     400k effective ceiling / 320k advisory -> clear 140k-319k cleanly on any harness *)
  List.iter (fun (run, model) ->
      assert_equal ("", 400_000) ("", snd (Warden.context_limit_of_trace (mk_trace ~run ~model ())));
      let fs_140 = run_one ~run ~model ~ctx:140_000 () in
      assert_bool (model ^ " 140k no compact_advisory") (not (has_rule "compact_advisory" fs_140));
      assert_bool (model ^ " 140k no context_bloat") (not (has_rule "context_bloat" fs_140));
      let fs_319 = run_one ~run ~model ~ctx:319_000 () in
      assert_bool (model ^ " 319k clean")
        (not (has_rule "compact_advisory" fs_319) && not (has_rule "context_bloat" fs_319));
      let fs_330 = run_one ~run ~model ~ctx:330_000 () in
      assert_bool (model ^ " 330k fires compact_advisory") (has_rule "compact_advisory" fs_330);
      assert_bool (model ^ " 330k no context_bloat") (not (has_rule "context_bloat" fs_330));
      let f_adv = find_rule "compact_advisory" fs_330 in
      assert_equal ~printer:Fun.id (Printf.sprintf ">= 320k tok (80%% of %s limit)" model) f_adv.threshold;
      let fs_410 = run_one ~run ~model ~ctx:410_000 () in
      assert_bool (model ^ " 410k fires context_bloat") (has_rule "context_bloat" fs_410);
      assert_bool (model ^ " 410k does not double-fire compact_advisory") (not (has_rule "compact_advisory" fs_410));
      assert_equal ~printer:Fun.id (Printf.sprintf "> 400k tok (%s)" model) (find_rule "context_bloat" fs_410).threshold)
    [ ("pi:p1", "gemini-4-neon");
      ("pi:p2", "carbon");
      ("agy:a1", "neon");
      ("claude:c1", "claude-opus-4-6[1m]");
      ("pi:p3", "claude-sonnet-4-6-1m");
      ("agy:a2", "gemini-3-pro") ];
  (* 200k-class models (astra, claude-sonnet-4-6, gpt-5.4, grok-5): 200k ceiling / 160k advisory *)
  List.iter (fun (run, model) ->
      assert_equal ("", 200_000) ("", snd (Warden.context_limit_of_trace (mk_trace ~run ~model ())));
      let fs_159 = run_one ~run ~model ~ctx:159_000 () in
      assert_bool (model ^ " 159k clean")
        (not (has_rule "compact_advisory" fs_159) && not (has_rule "context_bloat" fs_159));
      let fs_165 = run_one ~run ~model ~ctx:165_000 () in
      assert_bool (model ^ " 165k fires compact_advisory") (has_rule "compact_advisory" fs_165);
      assert_bool (model ^ " 165k no context_bloat") (not (has_rule "context_bloat" fs_165));
      assert_equal ~printer:Fun.id (Printf.sprintf ">= 160k tok (80%% of %s limit)" model)
        (find_rule "compact_advisory" fs_165).threshold;
      let fs_210 = run_one ~run ~model ~ctx:210_000 () in
      assert_bool (model ^ " 210k fires context_bloat") (has_rule "context_bloat" fs_210);
      assert_equal ~printer:Fun.id (Printf.sprintf "> 200k tok (%s)" model)
        (find_rule "context_bloat" fs_210).threshold)
    [ ("pi:p1", "astra");
      ("claude:c1", "claude-sonnet-4-6");
      ("pi:p2", "gpt-5.4");
      ("pi:p3", "grok-5") ];
  (* Unknown/other models fall back strictly to harness limits (agy 500k, claude/pi 150k) *)
  assert_equal ("agy", 500_000) (Warden.context_limit_of_trace (mk_trace ~run:"agy:a1" ~model:"unknown" ()));
  assert_equal ("claude/pi", 150_000) (Warden.context_limit_of_trace (mk_trace ~run:"pi:p1" ~model:"other" ()))

let case_plug_12_human_steer _ =
  (* session mid-node USER_INPUT fires *)
  let tr = mk_trace ~role:"author" ~user_steps:[ (14, 1795400000.) ] () in
  let fs = Warden.run (mk_ev [ mk_quest ~traces:[ tr ] () ]) in
  assert_bool "session steer fires" (has_rule "human_steer" fs);
  let f = find_rule "human_steer" fs in
  assert_equal Warden.Session f.layer;
  assert_equal ~printer:Fun.id "tx:/tmp/tx.jsonl#step:14" f.evidence_ref;
  (* Layer-1 block edge fires even with empty traces *)
  let blocked_n = clean_node ~entries:[
      entry ~to_:"todo" "create";
      entry ~cycle:1 ~to_:"blocked" ~reason:"owner decision owed" "block";
      entry ~cycle:1 ~to_:"todo" "resume";
      entry ~cycle:1 ~to_:"handed_off" ~commit:"aaaaaaa" "handoff";
      entry ~cycle:1 ~to_:"approved" ~verdict:"ship" "grade";
      entry ~cycle:1 ~to_:"landed" "land";
    ] () in
  let fs_b = Warden.run (mk_ev [ mk_quest ~nodes:[ blocked_n ] ~traces:[] () ]) in
  assert_bool "block edge fires" (has_rule "human_steer" fs_b);
  assert_equal Warden.Git (find_rule "human_steer" fs_b).layer;
  (* cycle-cap escalation (grade -> blocked) fires Layer-1 human_steer *)
  let cap_n = clean_node ~entries:[
      entry ~to_:"todo" "create";
      entry ~cycle:1 ~to_:"handed_off" ~commit:"aaaaaaa" "handoff";
      entry ~cycle:2 ~to_:"blocked" ~verdict:"needs_fix" ~reason:"cycle cap" "grade";
    ] () in
  let fs_cap = Warden.run (mk_ev [ mk_quest ~nodes:[ cap_n ] ~traces:[] () ]) in
  assert_bool "cycle-cap escalation fires" (has_rule "human_steer" fs_cap);
  assert_equal Warden.Git (find_rule "human_steer" fs_cap).layer

let case_human_gate_clean_and_planned_gates _ =
  let gate_n = clean_node ~node:"av-gate" ~kind:"human-gate" ~samples:[] ~entries:[
      entry ~to_:"todo" "create";
      entry ~cycle:1 ~to_:"blocked" ~reason:"waiting" "block";
      entry ~cycle:1 ~to_:"landed" ~decider:"human" ~reason:"AV signed off" "approve";
    ] () in
  let gate_tr = mk_trace ~node:"av-gate" ~role:"author" ~user_steps:[ (5, 1795400000.) ] () in
  let ev = mk_ev [ mk_quest ~nodes:[ gate_n ] ~traces:[ gate_tr ] () ] in
  let fs = Warden.run ev in
  assert_bool "human-gate suppresses L1 and L2 human_steer" (not (has_rule "human_steer" fs));
  let pgs = Warden.planned_gates_of ev in
  assert_equal ~printer:string_of_int 1 (List.length pgs);
  let pg = List.hd pgs in
  assert_equal ~printer:Fun.id "av-gate" pg.pg_node;
  assert_equal ~printer:Fun.id "human-gate" pg.pg_kind;
  assert_equal ~printer:Fun.id "human" pg.pg_decider;
  assert_equal ~printer:Fun.id "AV signed off" pg.pg_reason;
  let j = Warden.to_json ev fs in
  let open Yojson.Safe.Util in
  let j_pgs = member "planned_gates" j |> to_list in
  assert_equal ~printer:string_of_int 1 (List.length j_pgs);
  assert_equal ~printer:Fun.id "human" (List.hd j_pgs |> member "decider" |> to_string);
  assert_equal ~printer:Fun.id "AV signed off" (List.hd j_pgs |> member "reason" |> to_string);
  let tbl1 = Warden.to_table ev fs in
  assert_bool "singular planned gate suffix" (Tx.contains tbl1 "(1 planned gate)");
  let gate_n2 = clean_node ~node:"smoke-gate" ~kind:"human-actor" ~samples:[] ~entries:[
      entry ~to_:"todo" "create";
      entry ~cycle:1 ~to_:"blocked" ~reason:"waiting for AV" "block";
      entry ~cycle:1 ~to_:"landed" ~decider:"human-lgtm-from-llm-session" ~reason:"AV command approved" "approve";
    ] () in
  let actor_tr = mk_trace ~node:"smoke-gate" ~role:"author" ~user_steps:[ (8, 1795400100.) ] () in
  let ev2 = mk_ev [ mk_quest ~nodes:[ gate_n; gate_n2 ] ~traces:[ gate_tr; actor_tr ] () ] in
  let fs2 = Warden.run ev2 in
  assert_bool "human-actor suppresses L1 and L2 human_steer" (not (has_rule "human_steer" fs2));
  let pgs2 = Warden.planned_gates_of ev2 in
  assert_equal ~printer:string_of_int 2 (List.length pgs2);
  assert_equal ~printer:Fun.id "human-actor" (List.nth pgs2 1).pg_kind;
  assert_equal ~printer:Fun.id "human-lgtm-from-llm-session" (List.nth pgs2 1).pg_decider;
  let j2 = Warden.to_json ev2 fs2 in
  let j2_pgs = member "planned_gates" j2 |> to_list in
  assert_equal ~printer:Fun.id "human" (List.nth j2_pgs 0 |> member "decider" |> to_string);
  assert_equal ~printer:Fun.id "human-lgtm-from-llm-session" (List.nth j2_pgs 1 |> member "decider" |> to_string);
  let tbl2 = Warden.to_table ev2 fs2 in
  assert_bool "plural planned gates suffix" (Tx.contains tbl2 "(2 planned gates)")

(* ---------- ledger entry parsing + JSON + table ---------- *)

let case_entries_of_text_and_json_table_formatting _ =
  let text = String.concat "\n" [
      {|{"ts":"2026-11-23T12:00:00Z","edge":"handoff","from":"todo","to":"handed_off","cycle":1,"commit":"abc1234","verdict":null,"reason":"ok","decider":"agent"}|};
      {|{"ts":"2026-11-23T12:05:00Z","edge":"grade","from":"handed_off","to":"todo","cycle":2,"commit":"abc1234","verdict":"needs_fix","reason":"[minor] nit","decider":"agent"}|};
      {|{"ts":"2026-11-23T12:06:00Z","edge":"refused","code":"E_DIRTY_TREE","reason":"dirty"}|};
      {|{"ts":"2026-11-23T12:07:00Z","edge":"approve","from":"todo","to":"landed","cycle":1,"decider":"human-lgtm-from-llm-session","reason":"owner lgtm"}|};
    ] in
  let es = Warden.entries_of_text text in
  assert_equal ~printer:string_of_int 4 (List.length es);
  assert_bool "3rd entry is refused" (List.nth es 2).le_refused;
  assert_equal ~printer:Fun.id "E_DIRTY_TREE" (List.nth es 2).le_error_code;
  assert_equal ~printer:Fun.id "human-lgtm-from-llm-session" (List.nth es 3).le_decider;
  let ev = mk_ev ~active:[ "q1"; "q2" ] [ mk_quest () ] in
  let fs = Warden.run ev in
  let j = Warden.to_json ev fs in
  let open Yojson.Safe.Util in
  assert_bool "ok true" (to_bool (member "ok" j));
  assert_equal ~printer:Fun.id "quest" (to_string (member "scope" j));
  assert_equal ~printer:string_of_int 1 (to_int (member "total" (member "counts" j)));
  let tbl = Warden.to_table ev fs in
  assert_bool "table has header" (Tx.contains tbl "RULE");
  assert_bool "table has rule" (Tx.contains tbl "multi_active_quest");
  let empty_tbl = Warden.to_table (mk_ev [ mk_quest () ]) [] in
  assert_bool "empty table says 0 findings" (Tx.contains empty_tbl "0 findings")

(* ---------- QCheck2 property laws ---------- *)

let gen_finding =
  let open QCheck2.Gen in
  let rule = oneof_list [ "multi_active_quest"; "cycle_outlier"; "minor_only_bounce";
                          "vacuous_test_bounce"; "grade_inversion"; "coverage_gap";
                          "desk_leak"; "human_gate_fix"; "post_land_test_coverage"; "post_land_bugfix"; "tool_retry_loop";
                          "full_gate_in_author"; "context_bloat"; "human_steer" ] in
  let layer = oneof_list [ Warden.Git; Warden.Session ] in
  let sev = oneof_list [ Warden.Major; Warden.Minor ] in
  let id = oneof_list [ ""; "q1"; "q2"; "n1"; "n2" ] in
  map (fun ((r, l, s), (q, n, c), ref_id) ->
      { Warden.rule = r; layer = l; severity = s; quest = q; node = n; cycle = c;
        observed = "obs"; threshold = "thr"; evidence_ref = "ref:" ^ string_of_int ref_id;
        summary = "sum" })
    (triple (triple rule layer sev) (triple id id (int_range 0 5)) (int_range 0 20))

let law_sort_findings_is_ordered_and_idempotent =
  QCheck2.Test.make ~count:200 ~name:"law_sort_findings_is_ordered_and_idempotent"
    (QCheck2.Gen.list_size (QCheck2.Gen.int_range 0 25) gen_finding)
    (fun fs ->
      let sorted = Warden.sort_findings fs in
      let rec ordered = function
        | a :: (b :: _ as rest) -> Warden.compare_finding a b <= 0 && ordered rest
        | _ -> true in
      ordered sorted && Warden.sort_findings sorted = sorted && List.length sorted = List.length fs)

let law_counts_total_matches_findings_and_layers =
  QCheck2.Test.make ~count:200 ~name:"law_counts_total_matches_findings_and_layers"
    (QCheck2.Gen.list_size (QCheck2.Gen.int_range 0 25) gen_finding)
    (fun fs ->
      let j = Warden.counts_json fs in
      let open Yojson.Safe.Util in
      let total = to_int (member "total" j) in
      let bl = member "by_layer" j in
      let g = to_int (member "git" bl) and s = to_int (member "session" bl) in
      let br_sum = match member "by_rule" j with
        | `Assoc xs -> List.fold_left (fun acc (_, v) -> acc + to_int v) 0 xs
        | _ -> -1 in
      total = List.length fs && g + s = total && br_sum = total)

let law_human_gate_never_steers_and_planned_gates_exact =
  let open QCheck2.Gen in
  let gen_spec =
    map (fun ((is_gate, has_block), (has_approve, has_steer)) ->
        (is_gate, has_block, has_approve, has_steer))
      (pair (pair bool bool) (pair bool bool)) in
  QCheck2.Test.make ~count:200 ~name:"law_human_gate_never_steers_and_planned_gates_exact"
    (list_size (int_range 1 10) gen_spec)
    (fun specs ->
      let nodes = List.mapi (fun i (is_gate, has_block, has_approve, _) ->
          let nm = "n" ^ string_of_int i in
          let kind = if is_gate then "human-gate" else "code" in
          let es =
            [ entry ~to_:"todo" "create" ]
            @ (if has_block then [ entry ~cycle:1 ~to_:"blocked" ~reason:"blk" "block" ] else [])
            @ (if is_gate && has_approve then [ entry ~cycle:1 ~to_:"landed" ~reason:"ok" "approve" ]
               else if not is_gate then [ entry ~cycle:1 ~to_:"handed_off" ~commit:"aaaaaaa" "handoff";
                                          entry ~cycle:1 ~to_:"approved" ~verdict:"ship" "grade";
                                          entry ~cycle:1 ~to_:"landed" "land" ]
               else []) in
          clean_node ~node:nm ~kind ~entries:es ~samples:(if is_gate then [] else clean_samples ~node:nm ()) ())
        specs in
      let traces = List.mapi (fun i (_, _, _, has_steer) ->
          let nm = "n" ^ string_of_int i in
          mk_trace ~node:nm ~role:"author"
            ~user_steps:(if has_steer then [ (3, 1795400000.) ] else []) ())
        specs in
      let ev = mk_ev [ mk_quest ~nodes ~traces () ] in
      let fs = Warden.run ev in
      let steer_fs = List.filter (fun (f : Warden.finding) -> f.rule = "human_steer") fs in
      let gate_names = List.filter_map (fun (ne : Warden.node_evidence) ->
          if ne.ne_kind = "human-gate" then Some ne.ne_node else None) nodes in
      let no_gate_steered = List.for_all (fun (f : Warden.finding) ->
          not (List.mem f.node gate_names)) steer_fs in
      let expected_gates = List.length (List.filter (fun (is_gate, _, has_approve, _) ->
          is_gate && has_approve) specs) in
      let expected_code_steers = List.fold_left (fun acc (is_gate, has_block, _, has_steer) ->
          if is_gate then acc
          else acc + (if has_block then 1 else 0) + (if has_steer then 1 else 0)) 0 specs in
      no_gate_steered
      && List.length (Warden.planned_gates_of ev) = expected_gates
      && List.length steer_fs = expected_code_steers)

let case_standalone_session_scope_and_human_log_query _ =
  (* Standalone session scope skips Layer-1 + human_steer/full_gate_in_author, keeps retry + bloat *)
  let tr = mk_trace ~node:"(session)" ~cycle:0 ~role:"session" ~ctx:520_000 ~run:"agy:s-solo"
      ~events:[
        ev_tool ~cmd:"make check" ~err:true ~step:1 ();
        ev_tool ~cmd:"make check" ~err:true ~step:2 ();
        ev_tool ~cmd:"make check" ~err:true ~step:3 ();
        ev_tool ~cmd:"make check-full" ~err:false ~step:4 ();
        ev_tool ~cmd:"make check-full" ~err:false ~step:5 ();
      ]
      ~user_steps:[ (6, 1795400000.) ] () in
  let ev = mk_ev ~scope:"session" ~active:[ "q1"; "q2" ] ~has_repo_config:false
      ~human_turns_count:7 [ mk_quest ~quest:"" ~nodes:[] ~traces:[ tr ] () ] in
  let fs = Warden.run ev in
  assert_bool "tool_retry_loop fires in session scope" (has_rule "tool_retry_loop" fs);
  assert_bool "context_bloat fires in session scope" (has_rule "context_bloat" fs);
  assert_bool "human_steer skipped in session scope" (not (has_rule "human_steer" fs));
  assert_bool "full_gate_in_author skipped in session scope" (not (has_rule "full_gate_in_author" fs));
  assert_bool "multi_active_quest skipped in session scope" (not (has_rule "multi_active_quest" fs));
  let j = Warden.to_json ev fs in
  let open Yojson.Safe.Util in
  assert_equal ~printer:Fun.id "session" (to_string (member "scope" j));
  assert_equal ~printer:string_of_int 0 (List.length (to_list (member "quests" j)));
  assert_equal ~printer:string_of_int 7 (to_int (member "human_turns_count" j));
  (* parse_quest_session_events + assign_phase + build_human_log + formatters *)
  let ev_text = String.concat "\n" [
      {|{"sid":"s1","harness":"agy","phase":"induct","ts":200}|};
      {|{"sid":"s1","harness":"agy","phase":"red-ink","ts":100}|};
      "bad json";
    ] in
  let evs = Warden.parse_quest_session_events ev_text in
  assert_equal ~printer:string_of_int 2 (List.length evs);
  assert_equal ~printer:Fun.id "red-ink" (Warden.assign_phase ~turn_ts:150. ~events:evs ~fallback:"init");
  assert_equal ~printer:Fun.id "induct" (Warden.assign_phase ~turn_ts:250. ~events:evs ~fallback:"init");
  assert_equal ~printer:Fun.id "init" (Warden.assign_phase ~turn_ts:150. ~events:[] ~fallback:"init");
  let mk_i phase step ts said = {
    Warden.i_phase = phase; i_session_id = "s1"; i_harness = "agy"; i_step = step;
    i_ts = ts; i_iso = "2026-11-27T00:00:00Z"; i_source = "user_input";
    i_agent_asked = "Q?"; i_human_said = said; i_nearby_edges = [];
  } in
  let raw = [ mk_i "induct" 20 250. "second"; mk_i "red-ink" 10 150. "first"; mk_i "red-ink" 10 150. "first" ] in
  let (kept, trunc) = Warden.build_human_log ~limit:1 raw in
  assert_equal ~printer:string_of_int 1 (List.length kept);
  assert_bool "limit=1 truncates" trunc;
  assert_equal ~printer:Fun.id "first" (List.hd kept).i_human_said;
  let (red_only, trunc2) = Warden.build_human_log ~phase:"red-ink" ~limit:10 raw in
  assert_equal ~printer:string_of_int 1 (List.length red_only);
  assert_bool "no truncation when under limit" (not trunc2);
  let hj = Warden.human_log_to_json ~scope:"quest" ~target:"q1" ~sessions:[ "s1" ] ~interactions:red_only ~truncated:false () in
  assert_equal ~printer:Fun.id "q1" (to_string (member "quest" hj));
  let htbl = Warden.human_log_to_table ~scope:"quest" ~target:"q1" ~interactions:kept ~truncated:true () in
  assert_bool "table has header and truncated note" (Tx.contains htbl "HUMAN SAID" && Tx.contains htbl "truncated");
  let qj = Warden.query_to_json ~session_id:"s1" ~harness:"agy" ~around:10 ~window:2
      ~steps:[ { Tx.qs_step = 10; qs_ts = "2026-11-27T00:00:00Z"; qs_role = "user"; qs_text = "hi" } ] () in
  assert_equal ~printer:Fun.id "s1" (to_string (member "session_id" qj));
  let qtbl = Warden.query_to_table ~session_id:"s1" ~harness:"agy" ~around:10 ~window:2
      ~steps:[ { Tx.qs_step = 10; qs_ts = "2026-11-27T00:00:00Z"; qs_role = "user"; qs_text = "hi" } ] () in
  assert_bool "query table shows step" (Tx.contains qtbl "#10 [user] hi")

let law_phase_assignment_and_human_log_dedupe_idempotent =
  let open QCheck2.Gen in
  let phase_of n = match n mod 4 with 0 -> "init" | 1 -> "red-ink" | 2 -> "induct" | _ -> "fin" in
  let gen_ev =
    map (fun (ts_i, ph_i) ->
        { Warden.qse_sid = "s1"; qse_harness = "agy"; qse_phase = phase_of ph_i;
          qse_ts = ts_i })
      (pair (int_range 100 450) (int_range 0 7)) in
  let gen_turn = pair (int_range 1 15) (int_range 50 500) in
  QCheck2.Test.make ~count:200 ~name:"law_phase_assignment_and_human_log_dedupe_idempotent"
    (pair (list_size (int_range 0 8) gen_ev) (list_size (int_range 0 20) gen_turn))
    (fun (evs, turns) ->
      let items = List.map (fun (step, ts_i) ->
          let ts = float_of_int ts_i in
          let ph = Warden.assign_phase ~turn_ts:ts ~events:evs ~fallback:"init" in
          { Warden.i_phase = ph; i_session_id = "s1"; i_harness = "agy"; i_step = step;
            i_ts = ts; i_iso = "2026-11-27T00:00:00Z"; i_source = "user_input";
            i_agent_asked = ""; i_human_said = "msg"; i_nearby_edges = [] }) turns in
      let phases_ok =
        let sorted_evs = List.stable_sort (fun a b -> Int.compare a.Warden.qse_ts b.Warden.qse_ts) evs in
        List.for_all (fun (it : Warden.interaction) ->
            match sorted_evs with
            | [] -> it.i_phase = "init"
            | first :: _ ->
                if it.i_ts < float_of_int first.qse_ts then it.i_phase = first.qse_phase
                else
                  List.exists (fun (e : Warden.quest_session_event) ->
                      float_of_int e.qse_ts <= it.i_ts && e.qse_phase = it.i_phase
                      && List.for_all (fun (o : Warden.quest_session_event) ->
                             float_of_int o.qse_ts > it.i_ts || o.qse_ts <= e.qse_ts) sorted_evs) sorted_evs) items in
      let (once, _) = Warden.build_human_log ~limit:100 (items @ items) in
      let (twice, _) = Warden.build_human_log ~limit:100 (List.rev once @ once) in
      let rec sorted_ts = function
        | a :: (b :: _ as rest) -> a.Warden.i_ts <= b.Warden.i_ts && sorted_ts rest
        | _ -> true in
      phases_ok && once = twice && sorted_ts once)

let case_session_turn_floor_and_filter_keep_earlier_mentions _ =
  let fopt = function None -> "None" | Some f -> Printf.sprintf "Some(%.1f)" f in
  assert_equal ~printer:fopt None
    (Warden.session_turn_floor ~event_min_ts:None ~mention_min_ts:None ());
  assert_equal ~printer:fopt (Some 880.)
    (Warden.session_turn_floor ~event_min_ts:(Some 1000.) ~mention_min_ts:None ());
  assert_equal ~printer:fopt (Some 480.)
    (Warden.session_turn_floor ~event_min_ts:(Some 1000.) ~mention_min_ts:(Some 600.) ());
  assert_equal ~printer:fopt (Some 880.)
    (Warden.session_turn_floor ~event_min_ts:(Some 1000.) ~mention_min_ts:(Some 1200.) ());
  let mk step ts = {
    Tx.ht_step = step; ht_ts = ts; ht_iso = ""; ht_source = "user_input";
    ht_agent_asked = ""; ht_human_said = "hi"; ht_nearby_edges = [];
  } in
  let turns = [ mk 1 200.; mk 2 480.; mk 3 700.; mk 4 0. ] in
  let min_ts = Warden.session_turn_floor ~event_min_ts:(Some 1000.) ~mention_min_ts:(Some 600.) () in
  let kept = Warden.filter_turns_from_floor ~min_ts turns in
  assert_equal ~printer:(fun xs -> String.concat "," (List.map string_of_int xs))
    [ 2; 3; 4 ] (List.map (fun (h : Tx.human_turn) -> h.ht_step) kept);
  assert_equal ~printer:string_of_int 4
    (List.length (Warden.filter_turns_from_floor ~min_ts:None turns))

let case_scratchpad_gotchas_surfaced_read_only _ =
  let mk_sp id kind ?key active body =
    { Scratchpad.id; ts = "2026-12-01T00:00:00Z"; node = "node-a-1"; author = "agy:s1";
      kind; key; body; refs = [ "src/quest/hooks.ml" ]; active;
      resolved_at = None; resolution = None; resolves_id = None } in
  let sp = [
    mk_sp "sp-1" Scratchpad.Gotcha ~key:"mac-sym" true "use canon_path_deep";
    mk_sp "sp-2" Scratchpad.Gotcha ~key:"old-g" false "already fixed";
    mk_sp "sp-3" Scratchpad.Fact true "just a fact";
  ] in
  let ev = mk_ev [ mk_quest ~quest:"q-sp" ~scratchpad_gotchas:sp () ] in
  let fs = Warden.run ev in
  assert_equal ~printer:string_of_int 0 (List.length fs);
  let j = Warden.to_json ev fs in
  let open Yojson.Safe.Util in
  assert_equal ~printer:string_of_int 0 (to_int (member "counts" j |> member "total"));
  let gs = to_list (member "scratchpad_gotchas" j) in
  assert_equal ~printer:string_of_int 1 (List.length gs);
  let g0 = List.hd gs in
  assert_equal ~printer:Fun.id "q-sp" (to_string (member "quest" g0));
  assert_equal ~printer:Fun.id "sp-1" (to_string (member "id" g0));
  assert_equal ~printer:Fun.id "mac-sym" (to_string (member "key" g0));
  assert_equal ~printer:Fun.id "use canon_path_deep" (to_string (member "body" g0));
  let tbl = Warden.to_table ev fs in
  assert_bool "table mentions 1 open gotcha" (Tx.contains tbl "(1 open gotcha)");
  let ev2 = mk_ev [ mk_quest ~quest:"q-sp2"
      ~scratchpad_gotchas:[
        mk_sp "sp-1" Scratchpad.Gotcha true "g1";
        mk_sp "sp-2" Scratchpad.Gotcha true "g2";
      ] () ] in
  let tbl2 = Warden.to_table ev2 [ {
      Warden.rule = "cycle_outlier"; layer = Warden.Git; severity = Warden.Major;
      quest = "q-sp2"; node = "n1"; cycle = 2; observed = "2"; threshold = "1";
      evidence_ref = "ledger"; summary = "d" } ] in
  assert_bool "non-empty findings table mentions plural open gotchas"
    (Tx.contains tbl2 "(2 open gotchas)");
  let empty_tbl = Warden.to_table (mk_ev [ mk_quest ~quest:"q-clean" () ]) [] in
  assert_bool "0 gotchas emits no gotcha suffix" (not (Tx.contains empty_tbl "gotcha"))

let case_quest_window_bounds_and_filter_turns_in_window _ =
  let pair_s (a, b) =
    let f = function None -> "None" | Some x -> Printf.sprintf "Some(%.1f)" x in
    f a ^ "," ^ f b in
  let lw_active = { Warden.lw_first_ts = 5000.; lw_last_ts = 5200.; lw_terminal = false } in
  let lw_done = { Warden.lw_first_ts = 5000.; lw_last_ts = 5200.; lw_terminal = true } in
  (* Proposed quest (no ledger) falls back to session_floor *)
  assert_equal ~printer:pair_s (Some 400., None)
    (Warden.quest_window_bounds ~ledger_window:None ~fin_max_ts:None ~session_floor:(Some 400.) ~phase:None ());
  (* Explicit pre-induct phases fall back to session_floor even when ledger exists *)
  assert_equal ~printer:pair_s (Some 400., None)
    (Warden.quest_window_bounds ~ledger_window:(Some lw_done) ~fin_max_ts:None ~session_floor:(Some 400.) ~phase:(Some "red-ink") ());
  assert_equal ~printer:pair_s (Some 400., None)
    (Warden.quest_window_bounds ~ledger_window:(Some lw_done) ~fin_max_ts:None ~session_floor:(Some 400.) ~phase:(Some "init") ());
  (* Active quest: ledger lower bound, open upper bound *)
  assert_equal ~printer:pair_s (Some 4880., None)
    (Warden.quest_window_bounds ~ledger_window:(Some lw_active) ~fin_max_ts:None ~session_floor:(Some 400.) ~phase:None ());
  (* Terminal quest: closed window extended through fin_max_ts when later *)
  assert_equal ~printer:pair_s (Some 4880., Some 5320.)
    (Warden.quest_window_bounds ~ledger_window:(Some lw_done) ~fin_max_ts:None ~session_floor:(Some 400.) ~phase:None ());
  assert_equal ~printer:pair_s (Some 4880., Some 5620.)
    (Warden.quest_window_bounds ~ledger_window:(Some lw_done) ~fin_max_ts:(Some 5500.) ~session_floor:(Some 400.) ~phase:None ());
  (* filter_turns_in_window drops both early quests and later quests, plus respects after_step *)
  let mk step ts = {
    Tx.ht_step = step; ht_ts = ts; ht_iso = ""; ht_source = "user_input";
    ht_agent_asked = ""; ht_human_said = "msg"; ht_nearby_edges = [];
  } in
  let early = List.init 205 (fun i -> mk (i + 1) (1000. +. float_of_int i)) in
  let target = [ mk 4100 5000.; mk 4120 5100.; mk 4150 5200. ] in
  let later = [ mk 5001 9000.; mk 5002 9100. ] in
  let all = early @ target @ later in
  let (min_ts, max_ts) =
    Warden.quest_window_bounds ~ledger_window:(Some lw_done) ~fin_max_ts:None ~session_floor:(Some 880.) ~phase:None () in
  let scoped = Warden.filter_turns_in_window ?min_ts ?max_ts all in
  assert_equal ~printer:(fun xs -> String.concat "," (List.map string_of_int xs))
    [ 4100; 4120; 4150 ] (List.map (fun (h : Tx.human_turn) -> h.ht_step) scoped);
  let paged = Warden.filter_turns_in_window ?min_ts ?max_ts ~after_step:4100 all in
  assert_equal ~printer:(fun xs -> String.concat "," (List.map string_of_int xs))
    [ 4120; 4150 ] (List.map (fun (h : Tx.human_turn) -> h.ht_step) paged);
  (* Truncated table hints --after-step <last_step> *)
  let sample_it = {
    Warden.i_phase = "induct"; i_session_id = "s1"; i_harness = "agy"; i_step = 4120;
    i_ts = 5100.; i_iso = ""; i_source = "user_input"; i_agent_asked = ""; i_human_said = "ok";
    i_nearby_edges = [];
  } in
  let tbl = Warden.human_log_to_table ~scope:"quest" ~target:"q4" ~interactions:[ sample_it ] ~truncated:true () in
  assert_bool "table hints --after-step 4120" (Tx.contains tbl "--after-step 4120")

let case_retro_line_targets_quest_excludes_read_and_tool_stdout _ =
  let q = "2026-11-30-warden-accuracy-fixes" in
  let agy_read =
    {|{"step_index":64,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"read_file","args":{"Path":"\"/repo/docs/quests/2026-11-30-warden-accuracy-fixes/QUEST.md\""}}]}|} in
  let agy_stdout =
    {|{"step_index":3128,"type":"GENERIC","source":"TOOL","content":"docs/quests/2026-11-30-warden-accuracy-fixes/QUEST.md\nbp3 q 2026-11-30-warden-accuracy-fixes r"}|} in
  let agy_user =
    {|{"step_index":1,"type":"USER_INPUT","content":"inspect docs/quests/2026-11-30-warden-accuracy-fixes/QUEST.md"}|} in
  let agy_edit =
    {|{"step_index":2,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"edit_file","args":{"Path":"\"/repo/docs/quests/2026-11-30-warden-accuracy-fixes/QUEST.md\""}}]}|} in
  let agy_cmd =
    {|{"step_index":3,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"./bin/bp3 q 2026-11-30-warden-accuracy-fixes r\""}}]}|} in
  let claude_tool_result =
    {|{"type":"user","message":{"content":[{"type":"tool_result","content":"docs/quests/2026-11-30-warden-accuracy-fixes/QUEST.md"}]}}|} in
  let claude_read =
    {|{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"docs/quests/2026-11-30-warden-accuracy-fixes/QUEST.md"}}]}}|} in
  let claude_write =
    {|{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Edit","input":{"file_path":"docs/quests/2026-11-30-warden-accuracy-fixes/QUEST.md"}}]}}|} in
  let pi_tool_result =
    {|{"type":"message","message":{"role":"toolResult","content":"docs/quests/2026-11-30-warden-accuracy-fixes/QUEST.md"}}|} in
  let pi_bash =
    {|{"type":"message","message":{"role":"assistant","content":[{"type":"toolCall","name":"bash","arguments":{"command":"bp3 warden 2026-11-30-warden-accuracy-fixes"}}]}}|} in
  assert_bool "agy read_file excluded" (not (Warden.retro_line_targets_quest q agy_read));
  assert_bool "agy GENERIC tool stdout excluded" (not (Warden.retro_line_targets_quest q agy_stdout));
  assert_bool "claude tool_result excluded" (not (Warden.retro_line_targets_quest q claude_tool_result));
  assert_bool "claude Read excluded" (not (Warden.retro_line_targets_quest q claude_read));
  assert_bool "pi toolResult excluded" (not (Warden.retro_line_targets_quest q pi_tool_result));
  assert_bool "agy USER_INPUT matched" (Warden.retro_line_targets_quest q agy_user);
  assert_bool "agy edit_file matched" (Warden.retro_line_targets_quest q agy_edit);
  assert_bool "agy run_command matched" (Warden.retro_line_targets_quest q agy_cmd);
  assert_bool "claude Edit matched" (Warden.retro_line_targets_quest q claude_write);
  assert_bool "pi bash warden matched" (Warden.retro_line_targets_quest q pi_bash)

let law_filter_turns_in_window_and_after_step_pagination =
  let open QCheck2.Gen in
  QCheck2.Test.make ~count:200 ~name:"law_filter_turns_in_window_and_after_step_pagination"
    (triple (list_size (int_range 1 30) (pair (int_range 1 500) (int_range 100 1000)))
       (pair (int_range 200 600) (int_range 0 400))
       (int_range 1 5))
    (fun (pairs, (lo_i, span_i), page_sz) ->
      let lo = float_of_int lo_i and hi = float_of_int (lo_i + span_i) in
      let turns = List.map (fun (step, ts_i) ->
          { Tx.ht_step = step; ht_ts = float_of_int ts_i; ht_iso = "";
            ht_source = "user_input"; ht_agent_asked = ""; ht_human_said = "x";
            ht_nearby_edges = [] }) pairs in
      let win = Warden.filter_turns_in_window ~min_ts:lo ~max_ts:hi turns in
      let bounds_ok = List.for_all (fun (h : Tx.human_turn) -> h.ht_ts >= lo && h.ht_ts <= hi) win in
      let sorted_steps = List.sort_uniq compare (List.map (fun (h : Tx.human_turn) -> h.ht_step) win) in
      let page_ok =
        match sorted_steps with
        | [] -> true
        | _ ->
            let cut_idx = min (page_sz - 1) (List.length sorted_steps - 1) in
            let cut_step = List.nth sorted_steps cut_idx in
            let rest = Warden.filter_turns_in_window ~min_ts:lo ~max_ts:hi ~after_step:cut_step turns in
            List.for_all (fun (h : Tx.human_turn) -> h.ht_step > cut_step && h.ht_ts >= lo && h.ht_ts <= hi) rest in
      bounds_ok && page_ok)

let case_warden_chapters_design_followup_open_questions_and_rollups _ =
  let spec_raw = {|{
    "version": 1,
    "quest": "q-ch",
    "status": "active",
    "title": "Warden Chapter Demo",
    "tldr": "t",
    "bump": "minor",
    "chapters": {
      "red_chair": {
        "findings": [
          {"id": "RC-1", "rule_id": "r1", "layer": "llm", "severity": "major", "claim": "Add follow-up", "evidence": "src/a.ml", "disposition": "followup_node", "resolution": "n-follow"}
        ],
        "open_questions": [{"question": "Still unresolved?", "owner": "owner"}]
      },
      "nodes": [
        {"id": "n1", "title": "N1", "intent": "i", "output": "o", "acceptance": {"objective": "o", "prove_by": ["p"], "done_when": "d"}},
        {"id": "n-follow", "title": "NF", "intent": "i", "output": "o", "acceptance": {"objective": "o", "prove_by": ["p"], "done_when": "d"}}
      ]
    }
  }|} in
  let spec = match Quest_spec.parse_string spec_raw with Ok s -> s | Error es -> assert_failure (String.concat "; " es) in
  (* n1 landed, n-follow deleted/missing -> BOTH design_followup_unlanded AND open_questions_survived fire *)
  let n1_with_rids = clean_node ~node:"n1" ~entries:[
    entry ~to_:"todo" "create";
    entry ~to_:"handed_off" ~commit:"aaaaaaa" "handoff";
    entry ~to_:"todo" ~cycle:2 ~verdict:"needs_fix" ~rule_ids:[ "no-rm-rf-var"; "constraints-signoff"; "craft.railway-result-pipelines"; "red-chair.edge-case" ] ~reason:"[major] rule hit" "grade";
    entry ~to_:"handed_off" ~cycle:2 ~commit:"bbbbbbb" "handoff";
    entry ~to_:"landed" ~cycle:2 ~verdict:"ship" ~rule_ids:[ "no-rm-rf-var"; "craft.railway-result-pipelines" ] ~reason:"ok" "grade";
  ] () in
  let fb1 = Option.get (Warden.parse_feedback_json ~quest:"q-a" {|{"rule_ids":["no-rm-rf-var","craft.railway-result-pipelines"],"findings":[{"rule_id":"cycle_outlier"},{"rule_id":"red-chair.edge-case"}]}|}) in
  let fb2 = Option.get (Warden.parse_feedback_json ~quest:"q-b" {|{"findings":[{"rule":"cycle_outlier"},{"rule":"craft.railway-result-pipelines"}]}|}) in
  let ev = mk_ev ~feedback_records:[ fb1; fb2 ] [ mk_quest ~quest:"q-ch" ~nodes:[ n1_with_rids ] ~quest_spec:(Some spec) () ] in
  let fs = Warden.run ev in
  assert_bool "fires design_followup_unlanded" (has_rule "design_followup_unlanded" fs);
  assert_bool "fires open_questions_survived" (has_rule "open_questions_survived" fs);
  let j = Warden.to_json ev fs in
  assert_equal (`Int 2) (Yojson.Safe.Util.(j |> member "grade_rule_ids" |> member "no-rm-rf-var"));
  assert_equal (`Int 1) (Yojson.Safe.Util.(j |> member "grade_rule_ids" |> member "constraints-signoff"));
  assert_equal (`Int 2) (Yojson.Safe.Util.(j |> member "grade_rule_ids" |> member "craft.railway-result-pipelines"));
  assert_equal (`Int 1) (Yojson.Safe.Util.(j |> member "grade_rule_ids" |> member "red-chair.edge-case"));
  let roll = Yojson.Safe.Util.(j |> member "feedback_rollup" |> to_list) in
  let rollup_count rid =
    match List.find_opt (fun r -> Yojson.Safe.Util.(r |> member "rule_id") = `String rid) roll with
    | Some r -> Yojson.Safe.Util.(r |> member "count" |> to_int)
    | None -> 0 in
  assert_equal 2 (rollup_count "cycle_outlier");
  assert_equal 2 (rollup_count "craft.railway-result-pipelines");
  assert_equal 1 (rollup_count "red-chair.edge-case");
  (* Once n-follow lands, design_followup_unlanded clears! *)
  let ev_ok = mk_ev [ mk_quest ~quest:"q-ch" ~nodes:[ n1_with_rids; clean_node ~node:"n-follow" () ] ~quest_spec:(Some spec) () ] in
  let fs_ok = Warden.run ev_ok in
  assert_bool "clears design_followup_unlanded when followup_node landed"
    (not (has_rule "design_followup_unlanded" fs_ok));
  (* Descriptive prose rc_resolution naming n-follow also resolves cleanly without false positive *)
  let spec_prose =
    Result.get_ok
      (Quest_spec.parse_string
         (Str.global_replace (Str.regexp_string {|"resolution": "n-follow"|})
            {|"resolution": "Appended concern node n-follow (blocking enforce.1) to cover fixtures."|}
            spec_raw)) in
  let ev_prose_ok = mk_ev [ mk_quest ~quest:"q-ch" ~nodes:[ n1_with_rids; clean_node ~node:"n-follow" () ] ~quest_spec:(Some spec_prose) () ] in
  assert_bool "clears design_followup_unlanded for prose resolution naming landed node"
    (not (has_rule "design_followup_unlanded" (Warden.run ev_prose_ok)))

(* ---------- grade.active_s preference (2026-11-29-grade-active-seconds warden.1) ---------- *)

let case_grade_active_s_suppresses_stalls_flags_slow_active_and_preserves_fallback _ =
  (* 1. Stalled grade (single-cli cli.1 c2 shape): wall_s=1312, active_s=95 -> 0 findings *)
  let stalled = clean_node ~samples:[
      sample "grade.wall_s" 1312.; sample "grade.active_s" 95.;
      sample "author.wall_s" 623.; sample "author.active_s" 540.;
    ] () in
  let fs_stall = Warden.run (mk_ev [ mk_quest ~nodes:[ stalled ] () ]) in
  assert_bool "stalled grade clears cycle_outlier" (not (has_rule "cycle_outlier" fs_stall));
  assert_bool "stalled grade clears grade_inversion" (not (has_rule "grade_inversion" fs_stall));
  (* 1b. Zero active_s (e.g. 2-event stalled transcript) must NOT fall back to inflated wall_s *)
  let zero_act = clean_node ~samples:[
      sample "grade.wall_s" 2000.; sample "grade.active_s" 0.;
      sample "author.wall_s" 100.; sample "author.active_s" 80.;
    ] () in
  let fs_zero = Warden.run (mk_ev [ mk_quest ~nodes:[ zero_act ] () ]) in
  assert_bool "zero grade.active_s clears cycle_outlier" (not (has_rule "cycle_outlier" fs_zero));
  assert_bool "zero grade.active_s clears grade_inversion" (not (has_rule "grade_inversion" fs_zero));
  (* 2. Genuinely slow active grade: active_s=340 > 300 fires cycle_outlier with active wording *)
  let slow_act = clean_node ~samples:[
      sample "grade.wall_s" 350.; sample "grade.active_s" 340.;
      sample "author.wall_s" 500.; sample "author.active_s" 480.;
    ] () in
  let fs_slow = Warden.run (mk_ev [ mk_quest ~nodes:[ slow_act ] () ]) in
  assert_bool "slow active grade fires cycle_outlier" (has_rule "cycle_outlier" fs_slow);
  let f_slow = find_rule "cycle_outlier" fs_slow in
  assert_equal ~printer:Fun.id "340s grade active" f_slow.observed;
  assert_equal ~printer:Fun.id "> 300s grade active" f_slow.threshold;
  assert_bool "slow active clears grade_inversion" (not (has_rule "grade_inversion" fs_slow));
  (* 2b. Custom grade_wall_s ceiling applies to grade.active_s *)
  assert_bool "450s active ok under 600s cap"
    (not (has_rule "cycle_outlier" (Warden.run (mk_ev ~grade_wall_s:600. [ mk_quest ~nodes:[
        clean_node ~samples:[ sample "grade.wall_s" 900.; sample "grade.active_s" 450.;
                              sample "author.wall_s" 600.; sample "author.active_s" 500. ] () ] () ]))));
  let fs_650 = Warden.run (mk_ev ~grade_wall_s:600. [ mk_quest ~nodes:[
      clean_node ~samples:[ sample "grade.wall_s" 700.; sample "grade.active_s" 650.;
                            sample "author.wall_s" 800.; sample "author.active_s" 750. ] () ] () ]) in
  assert_equal ~printer:Fun.id "> 600s grade active" (find_rule "cycle_outlier" fs_650).threshold;
  (* 3. Active grade inversion: grade.active_s=240 vs author.active_s=100 (even though author.wall_s=600) *)
  let act_inv = clean_node ~samples:[
      sample "grade.wall_s" 250.; sample "grade.active_s" 240.;
      sample "author.wall_s" 600.; sample "author.active_s" 100.;
    ] () in
  let fs_inv = Warden.run (mk_ev [ mk_quest ~nodes:[ act_inv ] () ]) in
  assert_bool "active inversion fires" (has_rule "grade_inversion" fs_inv);
  let f_inv = find_rule "grade_inversion" fs_inv in
  assert_equal ~printer:Fun.id "grade 240s vs author 100s (2.40x)" f_inv.observed;
  assert_bool "summary names active" (Tx.contains f_inv.summary "grading active" && Tx.contains f_inv.summary "author active");
  (* 3b. author.active_s = 0 falls back to author.wall_s rather than dropping author time *)
  let zero_auth_act = clean_node ~samples:[
      sample "grade.wall_s" 250.; sample "grade.active_s" 240.;
      sample "author.wall_s" 500.; sample "author.active_s" 0.;
    ] () in
  assert_bool "zero author.active_s falls back to author.wall_s"
    (not (has_rule "grade_inversion" (Warden.run (mk_ev [ mk_quest ~nodes:[ zero_auth_act ] () ]))));
  (* 4. Legacy wall_s-only samples preserve exact legacy wording and behavior *)
  let legacy = clean_node ~samples:[ sample "grade.wall_s" 340.; sample "author.wall_s" 100. ] () in
  let fs_leg = Warden.run (mk_ev [ mk_quest ~nodes:[ legacy ] () ]) in
  let f_leg_out = find_rule "cycle_outlier" fs_leg in
  assert_equal ~printer:Fun.id "340s grade wall" f_leg_out.observed;
  assert_equal ~printer:Fun.id "> 300s grade wall" f_leg_out.threshold;
  let f_leg_inv = find_rule "grade_inversion" fs_leg in
  assert_equal ~printer:Fun.id "grade 340s vs author 100s (3.40x)" f_leg_inv.observed;
  assert_bool "legacy summary names wall" (Tx.contains f_leg_inv.summary "grading wall");
  (* 5. Mixed per-cycle legacy + active samples: cycle 1 wall_s=340 fires, cycle 2 stalled wall_s=1312/active_s=95 does not *)
  let mixed_outlier = clean_node ~samples:[
      sample ~cycle:1 "grade.wall_s" 340.;
      sample ~cycle:2 "grade.wall_s" 1312.; sample ~cycle:2 "grade.active_s" 95.;
      sample ~cycle:1 "author.wall_s" 400.; sample ~cycle:2 "author.wall_s" 400.;
    ] () in
  let fs_mix_o = Warden.run (mk_ev [ mk_quest ~nodes:[ mixed_outlier ] () ]) in
  let f_mix_o = find_rule "cycle_outlier" fs_mix_o in
  assert_equal ~printer:string_of_int 1 f_mix_o.cycle;
  assert_equal ~printer:Fun.id "340s grade wall" f_mix_o.observed;
  (* 6. Mixed per-cycle sum in grade_inversion: c1 legacy (120 vs 50) + c2 new (active 100 vs 50) = 220 vs 100 -> 2.20x *)
  let mixed_inv = clean_node ~samples:[
      sample ~cycle:1 "grade.wall_s" 120.; sample ~cycle:1 "author.wall_s" 50.;
      sample ~cycle:2 "grade.wall_s" 2000.; sample ~cycle:2 "grade.active_s" 100.;
      sample ~cycle:2 "author.wall_s" 600.; sample ~cycle:2 "author.active_s" 50.;
    ] () in
  let fs_mix_i = Warden.run (mk_ev [ mk_quest ~nodes:[ mixed_inv ] () ]) in
  assert_bool "mixed cycles still catch inversion" (has_rule "grade_inversion" fs_mix_i);
  let f_mix_i = find_rule "grade_inversion" fs_mix_i in
  assert_equal ~printer:Fun.id "grade 220s vs author 100s (2.20x)" f_mix_i.observed;
  assert_bool "mixed cycles label summary as mixed"
    (Tx.contains f_mix_i.summary "grading mixed" && Tx.contains f_mix_i.summary "author mixed");
  assert_bool "mixed cycles suppress c2 stalled outlier" (not (has_rule "cycle_outlier" fs_mix_i))

let law_stall_wall_inflation_never_causes_cycle_outlier_or_inversion =
  let open QCheck2.Gen in
  let gen = quad (int_range 100 600) (int_range 0 600) (int_range 1 1000) (int_range 0 10000) in
  QCheck2.Test.make ~count:200 ~name:"law_stall_wall_inflation_never_causes_cycle_outlier_or_inversion" gen
    (fun (cap_i, g_act_raw, a_act_i, stall_i) ->
      let cap = float_of_int cap_i in
      let g_act = float_of_int (min g_act_raw cap_i) in
      let a_act = float_of_int a_act_i in
      let stall = float_of_int stall_i in
      let nd = clean_node ~samples:[
          sample "grade.wall_s" (g_act +. stall);
          sample "grade.active_s" g_act;
          sample "author.wall_s" (a_act +. stall);
          sample "author.active_s" a_act;
        ] () in
      let fs = Warden.run (mk_ev ~grade_wall_s:cap [ mk_quest ~nodes:[ nd ] () ]) in
      let no_outlier = not (has_rule "cycle_outlier" fs) in
      let inv_ok =
        let should_invert = g_act > 180. && g_act > 1.5 *. a_act in
        has_rule "grade_inversion" fs = should_invert in
      no_outlier && inv_ok)

(* ---------- red-ink telemetry & detectors (Ticket #36) ---------- *)

let case_red_ink_draft_desk_targeting_and_session_step_phases _ =
  let q = "2026-12-06-demo" in
  let draft_edit =
    {|{"step_index":2,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"edit_file","args":{"Path":"\"/tmp/bp3-desks/bp3-abc/drafts/red-ink-2026-12-06-demo/docs/quests/2026-12-06-demo/quest.red-ink.json\""}}]}|} in
  let draft_prep =
    {|{"step_index":1,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bp3 harness desk prepare --draft red-ink-2026-12-06-demo\""}}]}|} in
  let red_ink_cmd =
    {|{"step_index":3,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bp3 red-ink tick 2026-12-06-demo\""}}]}|} in
  let other_prefix =
    {|{"step_index":4,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bp3 harness desk prepare --draft red-ink-2026-12-06-demo2\""}}]}|} in
  assert_bool "draft edit targets quest" (Warden.retro_line_targets_quest q draft_edit);
  assert_bool "draft prepare targets quest" (Warden.retro_line_targets_quest q draft_prep);
  assert_bool "bp3 red-ink command targets quest" (Warden.retro_line_targets_quest q red_ink_cmd);
  assert_bool "longer prefix does not bleed" (not (Warden.retro_line_targets_quest q other_prefix));
  let multi_phase_tx = String.concat "\n" [
    {|{"step_index":1,"type":"USER_INPUT","content":"let's review this"}|};
    {|{"step_index":2,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bp3 red-ink start --quest 2026-12-06-demo\""}}]}|};
    {|{"step_index":5,"type":"USER_INPUT","content":"lgtm shape"}|};
    {|{"step_index":12,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bp3 q 2026-12-06-demo n n1 e handoff --commit abc1234 --reason ok\""}}]}|};
    {|{"step_index":15,"type":"USER_INPUT","content":"ship it"}|};
  ] in
  let markers = Warden.infer_session_step_phases multi_phase_tx in
  assert_equal ~printer:Fun.id "red-ink" (Warden.assign_phase_by_step ~step:1 ~markers ~fallback:"standalone");
  assert_equal ~printer:Fun.id "red-ink" (Warden.assign_phase_by_step ~step:5 ~markers ~fallback:"standalone");
  assert_equal ~printer:Fun.id "induct" (Warden.assign_phase_by_step ~step:15 ~markers ~fallback:"standalone");
  (* Standalone session without phase markers keeps fallback "standalone" *)
  let plain_markers = Warden.infer_session_step_phases {|{"step_index":1,"type":"USER_INPUT","content":"hello world"}|} in
  assert_equal ~printer:Fun.id "standalone" (Warden.assign_phase_by_step ~step:1 ~markers:plain_markers ~fallback:"standalone")

let case_red_ink_layer1_slice_thrash_and_baseline_rewrite _ =
  let base_json =
    {|{"version":1,"quest":"q-ri","status":"proposed","title":"RI","tldr":"t","bump":"minor","chapters":{"shape":{"problem":"old problem","goal":"old goal","success_picture":["sp1","sp2"]},"scope":{"in":["in1","in2"],"out":["out1"]},"nodes":[]}}|} in
  let pretty_json =
    "{\n  \"version\": 1,\n  \"quest\": \"q-ri\",\n  \"chapters\": {\n    \"shape\": {\n      \"problem\": \"OLD   PROBLEM\",\n      \"goal\": \"old goal\",\n      \"success_picture\": [\"sp1\", \"sp2\"]\n    },\n    \"scope\": {\n      \"in\": [\"in1\", \"in2\"],\n      \"out\": [\"out1\"]\n    }\n  }\n}\n" in
  let rewritten_json =
    {|{"chapters":{"shape":{"problem":"completely new problem","goal":"completely new goal","success_picture":["new1","new2"]},"scope":{"in":["new_in1","new_in2"],"out":["out1"]}}}|} in
  let base_items = Red_ink.flatten_shape_scope base_json in
  let start_ev =
    Red_ink.make_start_event ~seq:1 ~scope:"quest" ~slices:(Red_ink.slices_for_quest ())
      ~copied_files:[ "docs/quests/q-ri/quest.red-ink.json" ]
      ~baseline_items:base_items ~shape_hash:(Red_ink.shape_scope_hash base_json)
      ~artifact_sha256:"h0" ~ts:"2026-12-06T10:00:00Z" () in
  (* Pretty-printed JSON only + 2 ticks -> 0 red-ink findings *)
  let clean_evs =
    let s0 = Result.get_ok (Red_ink.fold ~target_kind:Red_ink.Quest ~target_slug:"q-ri" [ start_ev ]) in
    let t1 = Result.get_ok (Red_ink.transition ~artifact_sha256:"h1" ~ts:"2026-12-06T10:01:00Z" s0 (Red_ink.Cmd_tick { pivot_note = None; shape_hash = "" })) in
    [ start_ev; t1 ] in
  let ev_clean = mk_ev [ mk_quest ~quest:"q-ri" ~nodes:[]
      ~red_ink_events:clean_evs ~red_ink_current_items:(Red_ink.flatten_shape_scope pretty_json) () ] in
  let fs_clean = Warden.run ev_clean in
  assert_bool "pretty-printed JSON yields 0% rewrite" (not (has_rule "red_ink_baseline_rewrite" fs_clean));
  assert_bool "clean ticks yield 0 thrash" (not (has_rule "red_ink_slice_thrash" fs_clean));
  (* 8 ticks on shape trips Pause_and_reflect + rewritten_json >50% fires BOTH Layer 1 rules *)
  let rec add_ticks n sess acc =
    if n <= 0 then (sess, List.rev acc)
    else
      let ev = Result.get_ok (Red_ink.transition ~artifact_sha256:"h" ~ts:"2026-12-06T10:02:00Z" sess
          (Red_ink.Cmd_tick { pivot_note = None; shape_hash = "" })) in
      add_ticks (n - 1) (Red_ink.apply_event sess ev) (ev :: acc) in
  let s0 = Result.get_ok (Red_ink.fold ~target_kind:Red_ink.Quest ~target_slug:"q-ri" [ start_ev ]) in
  let (_, ticks8) = add_ticks 8 s0 [] in
  let ev_bad = mk_ev [ mk_quest ~quest:"q-ri" ~nodes:[]
      ~red_ink_events:(start_ev :: ticks8)
      ~red_ink_current_items:(Red_ink.flatten_shape_scope rewritten_json) () ] in
  let fs_bad = Warden.run ev_bad in
  assert_bool "8 ticks fires red_ink_slice_thrash" (has_rule "red_ink_slice_thrash" fs_bad);
  let f_th = find_rule "red_ink_slice_thrash" fs_bad in
  assert_equal Warden.Major f_th.severity;
  assert_equal Warden.Git f_th.layer;
  assert_equal ~printer:Fun.id "red-ink:q-ri#shape" f_th.evidence_ref;
  assert_bool ">50% rewrite before Shape LGTM fires Minor red_ink_baseline_rewrite [pre-shape-lgtm]"
    (has_rule "red_ink_baseline_rewrite" fs_bad);
  let f_rw = find_rule "red_ink_baseline_rewrite" fs_bad in
  assert_equal Warden.Minor f_rw.severity;
  assert_bool "tagged [pre-shape-lgtm]" (Tx.contains f_rw.observed "[pre-shape-lgtm]");
  assert_bool "summary names concrete dropped/added items"
    (Tx.contains f_rw.summary "dropped:" && Tx.contains f_rw.summary "added:");
  assert_equal ~printer:Fun.id "red-ink:q-ri#shape" f_rw.evidence_ref;
  (* Back jump also fires red_ink_slice_thrash *)
  let adv = Result.get_ok (Red_ink.transition ~artifact_sha256:"h1" ~ts:"2026-12-06T10:01:00Z" s0
      (Red_ink.Cmd_advance { owner_quote = "lgtm"; shape_hash = ""; baseline_items = None; baseline_metrics = None })) in
  let s1 = Red_ink.apply_event s0 adv in
  let back_ev = Result.get_ok (Red_ink.transition ~artifact_sha256:"h2" ~ts:"2026-12-06T10:02:00Z" s1
      (Red_ink.Cmd_back { target_slice = "shape"; reason = "reframe"; shape_hash = "" })) in
  let fs_back = Warden.run (mk_ev [ mk_quest ~quest:"q-ri" ~nodes:[] ~red_ink_events:[ start_ev; adv; back_ev ] () ]) in
  assert_bool "back jump fires red_ink_slice_thrash" (has_rule "red_ink_slice_thrash" fs_back)

let case_red_ink_layer2_lgtm_integrity_and_tick_drift _ =
  let sec ts = Option.get (Tx.seconds ts) in
  let mk_turn step ts source said = {
    Tx.ht_step = step; ht_ts = sec ts; ht_iso = ts; ht_source = source;
    ht_agent_asked = "Approve?"; ht_human_said = said; ht_nearby_edges = [];
  } in
  let start_ev =
    Red_ink.make_start_event ~seq:1 ~scope:"quest" ~slices:(Red_ink.slices_for_quest ())
      ~copied_files:[ "docs/quests/q-l2/quest.red-ink.json" ]
      ~baseline_items:[ "a"; "b" ] ~shape_hash:"" ~artifact_sha256:"h0"
      ~ts:"2026-12-06T10:00:00Z" () in
  let s0 = Result.get_ok (Red_ink.fold ~target_kind:Red_ink.Quest ~target_slug:"q-l2" [ start_ev ]) in
  let t1 = Result.get_ok (Red_ink.transition ~artifact_sha256:"h1" ~ts:"2026-12-06T10:00:30Z" s0
      (Red_ink.Cmd_tick { pivot_note = None; shape_hash = "" })) in
  let s1 = Red_ink.apply_event s0 t1 in
  (* Advance shape with quote coming from AGY ask_question TOOL_RESULT -> MUST pass cleanly! *)
  let adv1 = Result.get_ok (Red_ink.transition ~artifact_sha256:"h2" ~ts:"2026-12-06T10:01:00Z" s1
      (Red_ink.Cmd_advance { owner_quote = "yes ship shape"; shape_hash = ""; baseline_items = None; baseline_metrics = None })) in
  let s2 = Red_ink.apply_event s1 adv1 in
  (* Advance output with FORGED quote not in human_turns -> MUST fire red_ink_lgtm_unverified! *)
  let adv2 = Result.get_ok (Red_ink.transition ~artifact_sha256:"h3" ~ts:"2026-12-06T10:05:00Z" s2
      (Red_ink.Cmd_advance { owner_quote = "totally forged lgtm"; shape_hash = ""; baseline_items = None; baseline_metrics = None })) in
  (* In output window (10:01:00 .. 10:05:00): 4 human turns and 0 ticks -> MUST fire red_ink_tick_drift! *)
  let turns = [
    mk_turn 10 "2026-12-06T10:00:45Z" "ask_question" "A1: Yes ship shape!";
    mk_turn 20 "2026-12-06T10:02:00Z" "user_input" "wait explain output";
    mk_turn 21 "2026-12-06T10:02:30Z" "user_input" "update the error codes section";
    mk_turn 22 "2026-12-06T10:03:00Z" "ask_question" "A1: keep E_INVALID_SPEC";
    mk_turn 23 "2026-12-06T10:04:00Z" "user_input" "still thinking about output";
  ] in
  let ev = mk_ev [ mk_quest ~quest:"q-l2" ~nodes:[]
      ~red_ink_events:[ start_ev; t1; adv1; adv2 ]
      ~red_ink_human_turns:turns () ] in
  let fs = Warden.run ev in
  let unv = List.filter (fun (f : Warden.finding) -> f.rule = "red_ink_lgtm_unverified") fs in
  assert_equal ~printer:string_of_int 1 (List.length unv);
  let f_unv = List.hd unv in
  assert_equal Warden.Major f_unv.severity;
  assert_equal Warden.Session f_unv.layer;
  assert_equal ~printer:Fun.id "red-ink:q-l2#output" f_unv.evidence_ref;
  assert_bool "tick drift fires on 4 turns / 0 ticks in output" (has_rule "red_ink_tick_drift" fs);
  let f_td = find_rule "red_ink_tick_drift" fs in
  assert_equal Warden.Major f_td.severity;
  assert_equal ~printer:Fun.id "red-ink:q-l2#output" f_td.evidence_ref;
  (* Clean pass: ask_question LGTM + 1 tick + 1 turn -> 0 integrity findings *)
  let ev_ok = mk_ev [ mk_quest ~quest:"q-l2" ~nodes:[]
      ~red_ink_events:[ start_ev; t1; adv1 ]
      ~red_ink_human_turns:[ List.hd turns ] () ] in
  let fs_ok = Warden.run ev_ok in
  assert_bool "ask_question LGTM passes cleanly" (not (has_rule "red_ink_lgtm_unverified" fs_ok));
  assert_bool "1 turn / 1 tick has no drift" (not (has_rule "red_ink_tick_drift" fs_ok))

(* ---------- Ticket #37(1): shared-session quest ownership partitioning ---------- *)

let case_session_quest_partitioning_stops_cross_quest_bleed _ =
  let q1 = "2026-12-04-kalshi-subaccounts" in
  let q2 = "2026-12-05-duckdb-parquet-store" in
  let mk_turn step ts source said = {
    Tx.ht_step = step; ht_ts = ts; ht_iso = ""; ht_source = source;
    ht_agent_asked = ""; ht_human_said = said; ht_nearby_edges = [];
  } in
  let tx = String.concat "\n" [
    {|{"step_index":10,"type":"USER_INPUT","created_at":"2026-12-04T10:00:00Z","content":"/induct 2026-12-04-kalshi-subaccounts"}|};
    {|{"step_index":11,"type":"PLANNER_RESPONSE","created_at":"2026-12-04T10:01:00Z","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bp3 q 2026-12-04-kalshi-subaccounts n acct-1 e handoff --commit abc1234 --reason ok\""}}]}|};
    {|{"step_index":20,"type":"USER_INPUT","created_at":"2026-12-04T10:05:00Z","content":"looks good"}|};
    (* Untagged transition prompt -> immediate response targets q2 *)
    {|{"step_index":764,"type":"USER_INPUT","created_at":"2026-12-05T14:00:00Z","content":"let's red-ink the duckdb store"}|};
    {|{"step_index":765,"type":"PLANNER_RESPONSE","created_at":"2026-12-05T14:00:10Z","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bp3 red-ink start --quest 2026-12-05-duckdb-parquet-store\""}}]}|};
    {|{"step_index":766,"type":"USER_INPUT","created_at":"2026-12-05T14:02:00Z","content":"lgtm shape"}|};
    {|{"step_index":852,"type":"USER_INPUT","created_at":"2026-12-05T14:30:00Z","content":"ship duckdb plan"}|};
    (* Session returns to q1 for /warden fin *)
    {|{"step_index":860,"type":"USER_INPUT","created_at":"2026-12-06T09:00:00Z","content":"/warden 2026-12-04-kalshi-subaccounts"}|};
    {|{"step_index":861,"type":"PLANNER_RESPONSE","created_at":"2026-12-06T09:00:10Z","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bp3 warden human-log 2026-12-04-kalshi-subaccounts\""}}]}|};
  ] in
  let (markers, step_ts) = Warden.extract_transcript_quest_markers tx in
  let sec iso = Option.get (Tx.seconds iso) in
  let turns = [
    mk_turn 10 (sec "2026-12-04T10:00:00Z") "user_input" "/induct q1";
    mk_turn 20 (sec "2026-12-04T10:05:00Z") "user_input" "looks good";
    mk_turn 764 (sec "2026-12-05T14:00:00Z") "user_input" "let's red-ink the duckdb store";
    mk_turn 766 (sec "2026-12-05T14:02:00Z") "ask_question" "lgtm shape";
    mk_turn 852 (sec "2026-12-05T14:30:00Z") "user_input" "ship duckdb plan";
    mk_turn 860 (sec "2026-12-06T09:00:00Z") "user_input" "/warden q1";
  ] in
  let q1_kept =
    Warden.filter_turns_for_quest_in_session ~quest:q1
      ~min_ts:(sec "2026-12-04T09:58:00Z") ~max_ts:(sec "2026-12-06T09:02:00Z")
      ~markers turns in
  assert_equal ~printer:(fun xs -> String.concat "," (List.map string_of_int xs))
    [ 10; 20; 860 ] (List.map (fun (h : Tx.human_turn) -> h.ht_step) q1_kept);
  let q2_kept =
    Warden.filter_turns_for_quest_in_session ~quest:q2 ~markers turns in
  assert_equal ~printer:(fun xs -> String.concat "," (List.map string_of_int xs))
    [ 764; 766; 852 ] (List.map (fun (h : Tx.human_turn) -> h.ht_step) q2_kept);
  (* SQLite quest_sessions timestamp projection onto unified step timeline *)
  let sql_steps =
    Warden.project_ts_markers_to_steps ~step_ts [ (q2, sec "2026-12-05T14:00:00Z") ] in
  assert_equal ~printer:string_of_int 764 (List.hd sql_steps).sm_step;
  (* Claude 1-based step fallback + subverb & draft-quest targeting *)
  let claude_tx = String.concat "\n" [
    {|{"type":"user","timestamp":"2026-12-07T01:00:00Z","message":{"content":"frame quest"}}|};
    {|{"type":"assistant","timestamp":"2026-12-07T01:01:00Z","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"bp3 q c 2026-12-07-subverb --file docs/quests/2026-12-07-subverb/quest.json"}}]}}|}
  ] in
  let (c_markers, _) = Warden.extract_transcript_quest_markers claude_tx in
  assert_bool "Claude 1-based line 2 maps to step 2"
    (List.exists (fun (m : Warden.step_marker) -> m.sm_step = 2 && m.sm_quest = "2026-12-07-subverb") c_markers);
  assert_bool "drafts/quest- targeted on edit_file"
    (Warden.retro_line_targets_quest "2026-12-07-subverb"
       {|{"step_index":3,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"edit_file","args":{"Path":"\"/tmp/bp3-desks/x/drafts/quest-2026-12-07-subverb/foo.md\""}}]}|});
  (* AGY truncated_fields resolved via full_text *)
  let compact = {|{"step_index":50,"type":"PLANNER_RESPONSE","created_at":"2026-12-07T02:00:00Z","truncated_fields":["tool_calls"],"tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bp3 q ...\""}}]}|} in
  let full = {|{"step_index":50,"type":"PLANNER_RESPONSE","created_at":"2026-12-07T02:00:00Z","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bp3 warden human-log 2026-12-07-trunc\""}}]}|} in
  let (t_markers, _) = Warden.extract_transcript_quest_markers ~full_text:full compact in
  assert_bool "AGY truncated line resolved via full_text"
    (List.exists (fun (m : Warden.step_marker) -> m.sm_step = 50 && m.sm_quest = "2026-12-07-trunc") t_markers);
  (* P3: red-ink multi-word --owner-quote never misparsed as positional quest slug *)
  let ri_with_flag =
    {|{"step_index":60,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bp3 red-ink advance --owner-quote 'yes ship shape' --quest 2026-12-07-q\""}}]}|} in
  assert_equal ~printer:(String.concat ",") [ "2026-12-07-q" ]
    (Warden.extract_line_quest_targets ri_with_flag);
  let ri_without_flag =
    {|{"step_index":61,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bp3 red-ink tick --owner-quote 'yes ship shape'\""}}]}|} in
  assert_equal ~printer:(String.concat ",") []
    (Warden.extract_line_quest_targets ri_without_flag)

let law_session_quest_partitioning_disjoint =
  let open QCheck2.Gen in
  let gen =
    pair
      (list_size (int_range 2 15) (pair (int_range 1 200) bool))
      (list_size (int_range 1 12) (pair (int_range 1 200) bool)) in
  QCheck2.Test.make ~count:200 ~name:"law_session_quest_partitioning_disjoint" gen
    (fun (raw_turns, raw_markers) ->
      let uniq_steps xs =
        let seen = Hashtbl.create 16 in
        List.filter (fun (s, _) ->
            if Hashtbl.mem seen s then false else (Hashtbl.replace seen s (); true)) xs in
      let turns =
        uniq_steps raw_turns
        |> List.sort (fun (a, _) (b, _) -> Int.compare a b)
        |> List.map (fun (s, is_user) ->
               { Tx.ht_step = s; ht_ts = float_of_int (1000 + s); ht_iso = "";
                 ht_source = (if is_user then "user_input" else "ask_question");
                 ht_agent_asked = ""; ht_human_said = "x"; ht_nearby_edges = [] }) in
      let markers =
        uniq_steps raw_markers
        |> List.sort (fun (a, _) (b, _) -> Int.compare a b)
        |> List.map (fun (s, is_q1) ->
               { Warden.sm_step = s; sm_quest = if is_q1 then "q1" else "q2" }) in
      let has_both =
        List.exists (fun (m : Warden.step_marker) -> m.sm_quest = "q1") markers
        && List.exists (fun (m : Warden.step_marker) -> m.sm_quest = "q2") markers in
      if not has_both then true
      else
        let first_ms = (List.hd markers).sm_step in
        let s1 =
          Warden.filter_turns_for_quest_in_session ~quest:"q1" ~markers turns
          |> List.map (fun (h : Tx.human_turn) -> h.ht_step) in
        let s2 =
          Warden.filter_turns_for_quest_in_session ~quest:"q2" ~markers turns
          |> List.map (fun (h : Tx.human_turn) -> h.ht_step) in
        let after_first =
          List.filter_map (fun (h : Tx.human_turn) ->
              if h.ht_step >= first_ms then Some h.ht_step else None) turns in
        let is_mixed_user_turn = function
          | [] -> false
          | (h : Tx.human_turn) :: rest ->
              if h.ht_source = "user_input" then
                let ns = match rest with n :: _ -> Some n.ht_step | [] -> None in
                let in_resp =
                  List.filter (fun (m : Warden.step_marker) ->
                      m.sm_step > h.ht_step
                      && match ns with None -> true | Some x -> m.sm_step < x)
                    markers in
                let has1 = List.exists (fun (m : Warden.step_marker) -> m.sm_quest = "q1") in_resp in
                let has2 = List.exists (fun (m : Warden.step_marker) -> m.sm_quest = "q2") in_resp in
                (has1 && has2)
              else false in
        let mixed_steps =
          let rec collect acc = function
            | [] -> acc
            | (h :: _ as all) ->
                let acc' = if is_mixed_user_turn all then h.ht_step :: acc else acc in
                collect acc' (List.tl all) in
          collect [] turns in
        let disjoint =
          List.for_all (fun s -> List.mem s mixed_steps || not (List.mem s s2))
            (List.filter (fun s -> s >= first_ms) s1) in
        let covered =
          List.for_all (fun s -> List.mem s s1 || List.mem s s2) after_first in
        disjoint && covered)

(* ---------- Ticket #37(2): human_gate_fix (Minor) vs post_land_bugfix (Major) ---------- *)

let case_human_gate_fix_split_from_post_land_bugfix _ =
  let sec iso = Option.get (Tx.seconds iso) in
  let code_node = clean_node ~node:"acct-6" ~entries:[
    entry ~ts:"2026-12-04T09:50:00Z" ~to_:"todo" "create";
    entry ~ts:"2026-12-04T09:59:00Z" ~to_:"handed_off" ~commit:"aaaa1111" "handoff";
    entry ~ts:"2026-12-04T10:00:00Z" ~to_:"landed" ~verdict:"ship" ~reason:"ok" "grade";
  ] () in
  let gate_node ~kind ~approve_ts =
    { Warden.ne_node = "acct-7"; ne_kind = kind; ne_state = "landed";
      ne_entries = [
        entry ~ts:"2026-12-04T09:50:00Z" ~to_:"todo" "create";
        entry ~ts:approve_ts ~to_:"landed" ~reason:"live dogfood ok" "approve";
      ];
      ne_samples = []; ne_diff_churn = None; ne_lane = None; ne_code_files = None } in
  let c_dogfood = { Warden.plc_sha = "64a932c9999"; plc_subject = "fix: live dogfood tweak"; plc_ts = Some (sec "2026-12-04T10:05:00Z"); plc_files = None; plc_patch = None } in
  let c_at_bound = { Warden.plc_sha = "77b932c9999"; plc_subject = "fix: exact approve second"; plc_ts = Some (sec "2026-12-04T10:10:00Z"); plc_files = None; plc_patch = None } in
  let c_post = { Warden.plc_sha = "deadbeef000"; plc_subject = "fix: post-goal_fin hotfix"; plc_ts = Some (sec "2026-12-04T10:15:00Z"); plc_files = None; plc_patch = None } in
  let c_nots = { Warden.plc_sha = "beefdead000"; plc_subject = "fix: missing ts"; plc_ts = None; plc_files = None; plc_patch = None } in
  (* 1. Pre-goal_fin commits during open human-gate -> human_gate_fix (Minor), 0 post_land_bugfix *)
  let nodes_hg = [ code_node; gate_node ~kind:"human-gate" ~approve_ts:"2026-12-04T10:10:00Z" ] in
  let fs_gate = Warden.run (mk_ev [ mk_quest ~nodes:nodes_hg ~post_land:[ c_dogfood; c_at_bound ] () ]) in
  assert_bool "fires human_gate_fix" (has_rule "human_gate_fix" fs_gate);
  assert_bool "does NOT fire post_land_bugfix" (not (has_rule "post_land_bugfix" fs_gate));
  let f_hg = find_rule "human_gate_fix" fs_gate in
  assert_equal Warden.Minor f_hg.severity;
  assert_equal Warden.Git f_hg.layer;
  assert_equal ~printer:Fun.id "2 commits" f_hg.observed;
  assert_equal ~printer:Fun.id "git:64a932c" f_hg.evidence_ref;
  (* 2. Both pre-goal_fin and post-goal_fin commits -> BOTH rules fire with distinct severities *)
  let fs_both = Warden.run (mk_ev [ mk_quest ~nodes:nodes_hg ~post_land:[ c_dogfood; c_post; c_nots ] () ]) in
  assert_bool "fires human_gate_fix on mixed" (has_rule "human_gate_fix" fs_both);
  assert_bool "fires post_land_bugfix on mixed" (has_rule "post_land_bugfix" fs_both);
  assert_equal ~printer:Fun.id "1 commits" (find_rule "human_gate_fix" fs_both).observed;
  assert_equal ~printer:Fun.id "2 commits" (find_rule "post_land_bugfix" fs_both).observed;
  assert_equal Warden.Major (find_rule "post_land_bugfix" fs_both).severity;
  (* 3. Trailing human-actor also routes pre-goal_fin commits to human_gate_fix *)
  let nodes_ha = [ code_node; gate_node ~kind:"human-actor" ~approve_ts:"2026-12-04T10:10:00Z" ] in
  let fs_ha = Warden.run (mk_ev [ mk_quest ~nodes:nodes_ha ~post_land:[ c_dogfood ] () ]) in
  assert_bool "human-actor fires human_gate_fix" (has_rule "human_gate_fix" fs_ha);
  assert_bool "human-actor suppresses post_land_bugfix" (not (has_rule "post_land_bugfix" fs_ha));
  (* 4. Non-trailing gate (approved BEFORE code_node landed) -> all commits route to post_land_bugfix *)
  let nodes_early_gate = [ code_node; gate_node ~kind:"human-gate" ~approve_ts:"2026-12-04T09:55:00Z" ] in
  assert_equal None (Warden.trailing_gate_fin_ts nodes_early_gate);
  let fs_early = Warden.run (mk_ev [ mk_quest ~nodes:nodes_early_gate ~post_land:[ c_dogfood ] () ]) in
  assert_bool "non-trailing gate fires post_land_bugfix" (has_rule "post_land_bugfix" fs_early);
  assert_bool "non-trailing gate does NOT fire human_gate_fix" (not (has_rule "human_gate_fix" fs_early))

let case_feedback_applied_shas_exempt_post_land_bugfix _ =
  (* 1. Pure extraction edge cases *)
  assert_equal [ "c2a8922" ] (Warden.extract_applied_shas "applied c2a8922 (wave-auto)");
  assert_equal [ "c2a8922"; "dbd7ddf" ] (Warden.extract_applied_shas "applied c2a8922, dbd7ddf (wave-auto)");
  assert_equal [ "a1b2c3d4e5f6" ] (Warden.extract_applied_shas "  Applied: `A1B2C3D4E5F6`. ");
  assert_equal [ "0123456789abcdef0123456789abcdef01234567" ]
    (Warden.extract_applied_shas "applied 0123456789abcdef0123456789abcdef01234567");
  assert_equal [] (Warden.extract_applied_shas "applied   ");
  assert_equal [] (Warden.extract_applied_shas "applied fix");
  assert_equal [] (Warden.extract_applied_shas "applied dead");
  assert_equal [] (Warden.extract_applied_shas "skipped c2a8922");
  assert_equal None (Warden.parse_feedback_json ~quest:"q-bad" "{not json");
  (* 2. parse_feedback_json collects proposals[].disposition SHAs *)
  let fb_json =
    {|{"quest":"q-auto","rule_ids":[],"proposals":[
        {"id":"p1","disposition":"applied c2a8922 (wave-auto)"},
        {"id":"p2","disposition":"applied: `dbd7ddf`, dead, fix"},
        {"id":"p3","disposition":"skipped 9999999"}
      ]}|} in
  let fb = Option.get (Warden.parse_feedback_json ~quest:"q-auto" fb_json) in
  assert_equal [ "c2a8922"; "dbd7ddf" ] fb.fb_applied_shas;
  let other_fb =
    Option.get (Warden.parse_feedback_json ~quest:"q-other"
      {|{"quest":"q-other","proposals":[{"disposition":"applied 9999999"}]}|}) in
  let c1 = { Warden.plc_sha = "c2a8922111111111111111111111111111111111"; plc_subject = "fix(warden): minor 1"; plc_ts = None; plc_files = None; plc_patch = None } in
  let c2 = { Warden.plc_sha = "DBD7DDF222222222222222222222222222222222"; plc_subject = "fix(warden): minor 2"; plc_ts = None; plc_files = None; plc_patch = None } in
  let c_unrec = { Warden.plc_sha = "9999999333333333333333333333333333333333"; plc_subject = "fix: unrecorded hotfix"; plc_ts = None; plc_files = None; plc_patch = None } in
  (* All post-land commits recorded in q-auto feedback.json -> 0 post_land_bugfix *)
  let ev_clean = mk_ev ~feedback_records:[ fb; other_fb ]
      [ mk_quest ~quest:"q-auto" ~nodes:[ clean_node () ] ~post_land:[ c1; c2 ] () ] in
  assert_bool "recorded wave-auto SHAs exempt post_land_bugfix"
    (not (has_rule "post_land_bugfix" (Warden.run ev_clean)));
  (* Unrecorded commit (even if recorded on another quest!) still fires Major post_land_bugfix *)
  let ev_mixed = mk_ev ~feedback_records:[ fb; other_fb ]
      [ mk_quest ~quest:"q-auto" ~nodes:[ clean_node () ] ~post_land:[ c1; c_unrec ] () ] in
  let fs_mixed = Warden.run ev_mixed in
  assert_bool "unrecorded commit still fires post_land_bugfix" (has_rule "post_land_bugfix" fs_mixed);
  let f = find_rule "post_land_bugfix" fs_mixed in
  assert_equal Warden.Major f.severity;
  assert_equal ~printer:Fun.id "1 commits" f.observed;
  assert_equal ~printer:Fun.id "git:9999999" f.evidence_ref

let law_post_land_commit_split_conserves_commits =
  let open QCheck2.Gen in
  let gen =
    triple
      (pair (int_range 10 40) (int_range 10 40))
      (list_size (int_range 0 12) (option (int_range 0 50)))
      bool in
  QCheck2.Test.make ~count:200 ~name:"law_post_land_commit_split_conserves_commits" gen
    (fun ((code_m, gate_m), raw_ts, is_actor) ->
      let iso m = Printf.sprintf "2026-12-04T10:%02d:00Z" m in
      let sec m = Option.get (Tx.seconds (iso m)) in
      let code_node = clean_node ~node:"c1" ~entries:[
        entry ~ts:(iso code_m) ~to_:"handed_off" ~commit:"abc1234" "handoff";
        entry ~ts:(iso code_m) ~to_:"landed" ~verdict:"ship" ~reason:"ok" "grade";
      ] () in
      let gate_node = {
        Warden.ne_node = "g1";
        ne_kind = (if is_actor then "human-actor" else "human-gate");
        ne_state = "landed";
        ne_entries = [ entry ~ts:(iso gate_m) ~to_:"landed" ~reason:"ok" "approve" ];
        ne_samples = [];
        ne_diff_churn = None;
        ne_lane = None;
        ne_code_files = None;
      } in
      let commits =
        List.mapi (fun i m_opt ->
            { Warden.plc_sha = Printf.sprintf "sha%04d" i;
              plc_subject = "s";
              plc_ts = Option.map sec m_opt;
              plc_files = None; plc_patch = None }) raw_ts in
      let (gate_cs, post_cs) = Warden.classify_post_land_commits [ code_node; gate_node ] commits in
      let conserved = List.length gate_cs + List.length post_cs = List.length commits in
      let gate_ok =
        if gate_m < code_m then gate_cs = []
        else
          List.for_all (fun (c : Warden.post_land_commit) ->
              match c.plc_ts with Some ct -> ct <= sec gate_m | None -> false) gate_cs in
      conserved && gate_ok)

let case_transcript_unreadable_warnings_in_json_table_and_human_log _ =
  let w = { Metrics_io.tw_dir = "/tmp/blocked-agy"; tw_errno = "EACCES" } in
  (* 1. Merged with W_NO_REPO_CONFIG when repo config is missing *)
  let ev_both = mk_ev ~has_repo_config:false ~warnings:[ w; w ] [ mk_quest () ] in
  let j_both = Warden.to_json ev_both (Warden.run ev_both) in
  let ws_both = Yojson.Safe.Util.(j_both |> member "warnings" |> to_list) in
  assert_equal ~printer:string_of_int 2 (List.length ws_both);
  assert_equal (`String Names.w_no_repo_config) (Yojson.Safe.Util.member "code" (List.nth ws_both 0));
  assert_equal (`String Names.w_transcript_unreadable) (Yojson.Safe.Util.member "code" (List.nth ws_both 1));
  assert_equal (`String "/tmp/blocked-agy") (Yojson.Safe.Util.member "dir" (List.nth ws_both 1));
  assert_equal (`String "EACCES") (Yojson.Safe.Util.member "errno" (List.nth ws_both 1));
  (* 2. Emitted alone when repo config is present, and rendered in to_table *)
  let ev_only = mk_ev ~has_repo_config:true ~warnings:[ w ] [ mk_quest () ] in
  let j_only = Warden.to_json ev_only [] in
  let ws_only = Yojson.Safe.Util.(j_only |> member "warnings" |> to_list) in
  assert_equal ~printer:string_of_int 1 (List.length ws_only);
  assert_equal (`String Names.w_transcript_unreadable) (Yojson.Safe.Util.member "code" (List.hd ws_only));
  let tbl = Warden.to_table ev_only [] in
  assert_bool "table prints W_TRANSCRIPT_UNREADABLE line"
    (Tx.contains tbl "warning: W_TRANSCRIPT_UNREADABLE (EACCES): /tmp/blocked-agy");
  (* 3. Omitted when empty *)
  let ev_clean = mk_ev ~has_repo_config:true ~warnings:[] [ mk_quest () ] in
  assert_equal `Null (Yojson.Safe.Util.member "warnings" (Warden.to_json ev_clean []));
  assert_bool "clean table omits warning line"
    (not (Tx.contains (Warden.to_table ev_clean []) "W_TRANSCRIPT_UNREADABLE"));
  (* 4. human_log_to_json / human_log_to_table propagate optional warnings *)
  let hj = Warden.human_log_to_json ~warnings:[ w ] ~scope:"quest" ~target:"q1" ~sessions:[] ~interactions:[] ~truncated:false () in
  let hws = Yojson.Safe.Util.(hj |> member "warnings" |> to_list) in
  assert_equal ~printer:string_of_int 1 (List.length hws);
  assert_equal (`String Names.w_transcript_unreadable) (Yojson.Safe.Util.member "code" (List.hd hws));
  let hj_empty = Warden.human_log_to_json ~scope:"quest" ~target:"q1" ~sessions:[] ~interactions:[] ~truncated:false () in
  assert_equal `Null (Yojson.Safe.Util.member "warnings" hj_empty);
  let htbl = Warden.human_log_to_table ~warnings:[ w ] ~scope:"quest" ~target:"q1" ~interactions:[] ~truncated:false () in
  assert_bool "human-log table prints warning line"
    (Tx.contains htbl "warning: W_TRANSCRIPT_UNREADABLE (EACCES): /tmp/blocked-agy");
  (* 5. query_to_json / query_to_table propagate optional warnings *)
  let qj_w = Warden.query_to_json ~warnings:[ w ] ~session_id:"s1" ~harness:"agy" ~around:10 ~window:2 ~steps:[] () in
  assert_equal (`String Names.w_transcript_unreadable)
    Yojson.Safe.Util.(qj_w |> member "warnings" |> index 0 |> member "code");
  let qj_clean = Warden.query_to_json ~session_id:"s1" ~harness:"agy" ~around:10 ~window:2 ~steps:[] () in
  assert_equal `Null (Yojson.Safe.Util.member "warnings" qj_clean);
  let qtbl_w = Warden.query_to_table ~warnings:[ w ] ~session_id:"s1" ~harness:"agy" ~around:10 ~window:2 ~steps:[] () in
  assert_bool "query table prints warning line"
    (Tx.contains qtbl_w "warning: W_TRANSCRIPT_UNREADABLE (EACCES): /tmp/blocked-agy")

let case_ticket_40_role_scaled_thresholds_and_verbatim_override _ =
  let std_spec =
    Result.get_ok
      (Quest_spec.parse_string
         {|{"version":1,"quest":"q1","title":"Q1","tldr":"t","bump":"minor","chapters":{"nodes":[{"id":"n1","title":"N1","lane":"standard","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ) in
  let hbr_spec =
    Result.get_ok
      (Quest_spec.parse_string
         {|{"version":1,"quest":"q1","title":"Q1","tldr":"t","bump":"minor","chapters":{"nodes":[{"id":"n1","title":"N1","lane":"high-blast-radius","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ) in
  (* (a) olap.1: 248,535 vs 121,929 tok_out (2.04x), grade.roles=3 even on standard lane -> clears grade_inversion *)
  let olap1 = clean_node ~samples:[
      sample "grade.active_s" 180.; sample "author.active_s" 400.;
      sample "grade.tokens_out" 248_535.; sample "author.tokens_out" 121_929.;
      sample "grade.roles" 3.;
    ] () in
  assert_bool "olap.1 clears grade_inversion"
    (not (has_rule "grade_inversion" (Warden.run (mk_ev [ mk_quest ~quest_spec:(Some std_spec) ~nodes:[ olap1 ] () ]))));
  (* (b) olap.5: 123,085 vs 35,914 tok_out (3.43x) + 360s active, grade.roles=3, explicit=None -> clears both *)
  let olap5 = clean_node ~samples:[
      sample "grade.active_s" 360.; sample "author.active_s" 300.;
      sample "grade.tokens_out" 123_085.; sample "author.tokens_out" 35_914.;
      sample "grade.roles" 3.;
    ] () in
  let fs_olap5 = Warden.run (mk_ev [ mk_quest ~quest_spec:(Some std_spec) ~nodes:[ olap5 ] () ]) in
  assert_bool "olap.5 clears grade_inversion" (not (has_rule "grade_inversion" fs_olap5));
  assert_bool "olap.5 clears cycle_outlier (360s <= 450s)" (not (has_rule "cycle_outlier" fs_olap5));
  (* (c) 3-role stall (460s > 450s default) still fires cycle_outlier with > 450s threshold *)
  let stall3 = clean_node ~samples:[
      sample "grade.active_s" 460.; sample "author.active_s" 500.;
      sample "grade.roles" 3.;
    ] () in
  let fs_stall3 = Warden.run (mk_ev [ mk_quest ~nodes:[ stall3 ] () ]) in
  assert_bool "3-role 460s fires cycle_outlier" (has_rule "cycle_outlier" fs_stall3);
  assert_equal ~printer:Fun.id "> 450s grade active" (find_rule "cycle_outlier" fs_stall3).threshold;
  (* (d) explicit grade_wall_s = Some 600 on 3-role node stays 600s verbatim (never 1800s) *)
  let ok600 = clean_node ~samples:[
      sample "grade.active_s" 500.; sample "author.active_s" 600.;
      sample "grade.roles" 3.;
    ] () in
  assert_bool "3-role 500s ok under explicit 600s"
    (not (has_rule "cycle_outlier" (Warden.run (mk_ev ~grade_wall_s:600. [ mk_quest ~nodes:[ ok600 ] () ]))));
  let over600 = clean_node ~samples:[
      sample "grade.active_s" 650.; sample "author.active_s" 700.;
      sample "grade.roles" 3.;
    ] () in
  let fs_over600 = Warden.run (mk_ev ~grade_wall_s:600. [ mk_quest ~nodes:[ over600 ] () ]) in
  assert_bool "3-role 650s fires under explicit 600s" (has_rule "cycle_outlier" fs_over600);
  assert_equal ~printer:Fun.id "> 600s grade active" (find_rule "cycle_outlier" fs_over600).threshold;
  (* (e) legacy fallback without grade.roles uses quest.json lane (hbr = 3 roles -> 450s default) *)
  let legacy_hbr = clean_node ~samples:[
      sample "grade.active_s" 360.; sample "author.active_s" 400.;
      sample "grade.tokens_out" 123_085.; sample "author.tokens_out" 35_914.;
    ] () in
  let fs_leg = Warden.run (mk_ev [ mk_quest ~quest_spec:(Some hbr_spec) ~nodes:[ legacy_hbr ] () ]) in
  assert_bool "legacy hbr without grade.roles clears cycle_outlier" (not (has_rule "cycle_outlier" fs_leg));
  assert_bool "legacy hbr without grade.roles clears grade_inversion" (not (has_rule "grade_inversion" fs_leg));
  (* (f) multi-cycle mixed roles: c1 (3r, 400s <= 450s ok) + c2 (1r, 320s > 300s fires) *)
  let mixed_roles = clean_node ~samples:[
      sample ~cycle:1 "grade.active_s" 400.; sample ~cycle:1 "grade.roles" 3.;
      sample ~cycle:2 "grade.active_s" 320.; sample ~cycle:2 "grade.roles" 1.;
      sample ~cycle:1 "author.active_s" 500.; sample ~cycle:2 "author.active_s" 500.;
    ] () in
  let fs_mr = Warden.run (mk_ev [ mk_quest ~nodes:[ mixed_roles ] () ]) in
  assert_bool "multi-cycle mixed roles flags c2" (has_rule "cycle_outlier" fs_mr);
  let f_mr = find_rule "cycle_outlier" fs_mr in
  assert_equal ~printer:string_of_int 2 f_mr.cycle;
  assert_equal ~printer:Fun.id "> 300s grade active" f_mr.threshold

let law_effective_thresholds_monotonic_and_explicit_verbatim =
  let open QCheck2.Gen in
  let gen = quad (int_range 1 6) (int_range 1 6) (int_range 1 2000) (pair (int_range 1 500_000) (int_range 1 200_000)) in
  QCheck2.Test.make ~count:200 ~name:"law_effective_thresholds_monotonic_and_explicit_verbatim" gen
    (fun (r1, r2, cap_i, (go_i, ao_i)) ->
      let lo = min r1 r2 and hi = max r1 r2 in
      let cap = float_of_int cap_i in
      let wall_mono =
        Warden.effective_grade_wall_s ~explicit:None ~n_roles:lo
        <= Warden.effective_grade_wall_s ~explicit:None ~n_roles:hi in
      let explicit_verbatim =
        Warden.effective_grade_wall_s ~explicit:(Some cap) ~n_roles:lo = cap
        && Warden.effective_grade_wall_s ~explicit:(Some cap) ~n_roles:hi = cap in
      let go = float_of_int go_i and ao = float_of_int ao_i in
      (* Higher role count can never make tok_inverted flip from false -> true *)
      let inv_lo = Warden.tok_inverted ~diff_churn:None ~grade_out:go ~author_out:ao ~n_roles:lo in
      let inv_hi = Warden.tok_inverted ~diff_churn:None ~grade_out:go ~author_out:ao ~n_roles:hi in
      let tok_mono = (not inv_hi) || inv_lo in
      wall_mono && explicit_verbatim && tok_mono)

let case_short_approve_edge_tag_and_non_quest_token _ =
  let show = function None -> "None" | Some s -> "Some " ^ s in
  assert_equal ~printer:show (Some "approve")
    (Tx.extract_edge_tag "BP3_DECIDER=human bp3 q my-quest approve gate-1 --reason \"LGTM\"");
  assert_equal ~printer:show (Some "approve")
    (Tx.extract_edge_tag "./bin/bp3 q my-quest approve gate-1 --reason ok");
  assert_equal ~printer:show (Some "approve")
    (Tx.extract_edge_tag "bp3 q my-quest n gate-1 e approve --reason ok");
  assert_equal ~printer:show None
    (Tx.extract_edge_tag "bp3 q my-quest approve -h");
  assert_equal ~printer:show None
    (Tx.extract_edge_tag "bp3 q my-quest approve --help");
  assert_equal ~printer:show None
    (Tx.extract_edge_tag "bp3 q my-quest approve gate-1 -h");
  assert_equal ~printer:show None
    (Tx.extract_edge_tag "bp3 q my-quest approve gate-1 --help");
  assert_equal ~printer:show None
    (Tx.extract_edge_tag "bp3 q c approve --reason nope");
  assert_bool "approve excluded from Warden quest slugs"
    (not (Warden.is_valid_quest_slug "approve"))

let law_count_active_units_bounds =
  let open QCheck2.Gen in
  let slug = oneof_list [ "q1"; "q2"; "q3"; "q4"; "q5" ] in
  let gen = pair (list_size (int_range 0 6) slug) (list_size (int_range 0 3) (list_size (int_range 0 4) slug)) in
  QCheck2.Test.make ~count:200 ~name:"law_count_active_units_bounds" gen
    (fun (active, waves) ->
      let uniq = List.sort_uniq String.compare active in
      let n = List.length uniq in
      let u = Warden.count_active_units ~stacked_edges:[] ~active ~parallel_waves:waves in
      let u_none = Warden.count_active_units ~stacked_edges:[] ~active ~parallel_waves:[] in
      let u_all = Warden.count_active_units ~stacked_edges:[] ~active ~parallel_waves:[ uniq ] in
      u >= 0 && u <= n && u_none = n && (if n >= 2 then u_all = 1 else u_all = n))

let case_red_ink_simplification_cut_downgrade_and_guards _ =
  let base_json =
    {|{"chapters":{"shape":{"problem":"Build 6-dim DuckDB factory","goal":"Analyze trades via DuckDB and Parquet","success_picture":["DuckDB queries","Parquet export"]},"scope":{"in":["duckdb ingest","parquet export","emit desk flag"],"out":["gui"]},"contract":{"inputs":["--emit-desk","--out","--db"],"outputs":["parquet table","rollup json"],"error_codes":["E_DUCKDB","E_PARQUET","E_EMIT","E_BAD_SQL"]}}}|} in
  let simp_json =
    {|{"chapters":{"shape":{"problem":"Read-only SQLite viewer","goal":"Inspect trades directly from SQLite","success_picture":["Rollup view"]},"scope":{"in":["sqlite rollup"],"out":["gui","duckdb","parquet","--emit-desk","--out"]},"contract":{"inputs":["--db"],"outputs":["rollup json"],"error_codes":["E_BAD_SQL"]},"decisions":[{"topic":"cut","before":"duckdb","after":"sqlite","owner_words":"cut it","date":"2026-12-11"}],"red_chair":{"findings":[{"id":"c1","claim":"dropped duckdb and 3 error codes"}]}}}|} in
  let goodhart_json =
    {|{"chapters":{"shape":{"problem":"Build 6-dim DuckDB factory","goal":"Analyze trades via DuckDB and Parquet","success_picture":["DuckDB queries","Parquet export"]},"scope":{"in":["duckdb ingest parquet export emit desk flag"],"out":["gui"]},"contract":{"inputs":["--emit-desk","--out","--db"],"outputs":["parquet table","rollup json"],"error_codes":["E_DUCKDB","E_PARQUET","E_EMIT","E_BAD_SQL"]}}}|} in
  let base_items = Red_ink.flatten_shape_scope base_json in
  let base_metrics = Red_ink.spec_metrics_of_json base_json in
  let simp_items = Red_ink.flatten_shape_scope simp_json in
  let simp_metrics = Red_ink.spec_metrics_of_json simp_json in
  let start_ev =
    Red_ink.make_start_event ~seq:1 ~scope:"quest" ~slices:(Red_ink.slices_for_quest ())
      ~copied_files:[ "docs/quests/q-cut/quest.red-ink.json" ]
      ~baseline_items:base_items ?baseline_metrics:base_metrics
      ~shape_hash:(Red_ink.shape_scope_hash base_json)
      ~artifact_sha256:"h0" ~ts:"2026-12-10T10:00:00Z" () in
  let s0 = Result.get_ok (Red_ink.fold ~target_kind:Red_ink.Quest ~target_slug:"q-cut" [ start_ev ]) in
  let adv1 = Result.get_ok (Red_ink.transition ~artifact_sha256:"h1" ~ts:"2026-12-10T10:01:00Z" s0
      (Red_ink.Cmd_advance { owner_quote = "lgtm"; shape_hash = ""; baseline_items = None; baseline_metrics = None })) in
  let s1 = Red_ink.apply_event s0 adv1 in
  let back1 = Result.get_ok (Red_ink.transition ~artifact_sha256:"h2" ~ts:"2026-12-10T10:02:00Z" s1
      (Red_ink.Cmd_back { target_slice = "shape"; reason = "simplifier cut"; shape_hash = "" })) in
  (* 1. Verified shrinking cut + 1st Back jump -> both downgrade to Minor [simplification-cut] *)
  let fs_simp = Warden.run (mk_ev [ mk_quest ~quest:"q-cut" ~nodes:[]
      ~red_ink_events:[ start_ev; adv1; back1 ]
      ~red_ink_current_items:simp_items
      ~red_ink_current_metrics:simp_metrics () ]) in
  let f_rw = find_rule "red_ink_baseline_rewrite" fs_simp in
  assert_equal Warden.Minor f_rw.severity;
  assert_bool "baseline_rewrite tagged [simplification-cut]" (Tx.contains f_rw.observed "[simplification-cut]");
  assert_bool "baseline_rewrite summary tagged [simplification-cut]" (Tx.contains f_rw.summary "[simplification-cut]");
  let f_th = find_rule "red_ink_slice_thrash" fs_simp in
  assert_equal Warden.Minor f_th.severity;
  assert_bool "1st back tagged [simplification-cut]" (Tx.contains f_th.observed "[simplification-cut]");
  assert_bool "1st back summary tagged [simplification-cut]" (Tx.contains f_th.summary "[simplification-cut]");
  (* 2. 2nd Back jump after Resume resets oscillations=0 -> MUST stay Major (s_back_count=2) *)
  let s2 = Red_ink.apply_event s1 back1 in
  let rec add_ticks n sess acc =
    if n <= 0 then (sess, List.rev acc)
    else
      let ev = Result.get_ok (Red_ink.transition ~artifact_sha256:"h" ~ts:"2026-12-10T10:03:00Z" sess
          (Red_ink.Cmd_tick { pivot_note = None; shape_hash = "" })) in
      add_ticks (n - 1) (Red_ink.apply_event sess ev) (ev :: acc) in
  let (s_paused, ticks8) = add_ticks 8 s2 [] in
  let res_ev = Result.get_ok (Red_ink.transition ~artifact_sha256:"h3" ~ts:"2026-12-10T10:04:00Z" s_paused
      (Red_ink.Cmd_resume { diagnosis = "realign"; owner_quote = "continue"; shape_hash = "" })) in
  let s_res = Red_ink.apply_event s_paused res_ev in
  let adv2 = Result.get_ok (Red_ink.transition ~artifact_sha256:"h4" ~ts:"2026-12-10T10:05:00Z" s_res
      (Red_ink.Cmd_advance { owner_quote = "ok"; shape_hash = ""; baseline_items = None; baseline_metrics = None })) in
  let s_out2 = Red_ink.apply_event s_res adv2 in
  let back2 = Result.get_ok (Red_ink.transition ~artifact_sha256:"h5" ~ts:"2026-12-10T10:06:00Z" s_out2
      (Red_ink.Cmd_back { target_slice = "shape"; reason = "another cut"; shape_hash = "" })) in
  let fs_back2 = Warden.run (mk_ev [ mk_quest ~quest:"q-cut" ~nodes:[]
      ~red_ink_events:([ start_ev; adv1; back1 ] @ ticks8 @ [ res_ev; adv2; back2 ])
      ~red_ink_current_items:simp_items
      ~red_ink_current_metrics:simp_metrics () ]) in
  let f_th2 = find_rule "red_ink_slice_thrash" fs_back2 in
  assert_equal Warden.Major f_th2.severity;
  assert_bool "2nd back after resume is NOT tagged [simplification-cut]"
    (not (Tx.contains f_th2.observed "[simplification-cut]"));
  (* 3. Pause_and_reflect (8 turns) during shrinking cut -> stays Major *)
  let fs_pr = Warden.run (mk_ev [ mk_quest ~quest:"q-cut" ~nodes:[]
      ~red_ink_events:(start_ev :: ticks8)
      ~red_ink_current_items:simp_items
      ~red_ink_current_metrics:simp_metrics () ]) in
  assert_equal Warden.Major (find_rule "red_ink_slice_thrash" fs_pr).severity;
  (* 3b. Pause_and_reflect on shape followed by Resume -> Advance -> 1st Back to shape MUST NOT
         be overwritten by the later Minor [simplification-cut] Back jump on the same slice! *)
  let (s_pr0, ticks8_from_start) = add_ticks 8 s0 [] in
  let res_from_start = Result.get_ok (Red_ink.transition ~artifact_sha256:"h3" ~ts:"2026-12-10T10:04:00Z" s_pr0
      (Red_ink.Cmd_resume { diagnosis = "realign"; owner_quote = "continue"; shape_hash = "" })) in
  let s_res0 = Red_ink.apply_event s_pr0 res_from_start in
  let adv_after_pr = Result.get_ok (Red_ink.transition ~artifact_sha256:"h4" ~ts:"2026-12-10T10:05:00Z" s_res0
      (Red_ink.Cmd_advance { owner_quote = "ok"; shape_hash = ""; baseline_items = None; baseline_metrics = None })) in
  let s_out_after_pr = Red_ink.apply_event s_res0 adv_after_pr in
  let first_back_after_pr = Result.get_ok (Red_ink.transition ~artifact_sha256:"h5" ~ts:"2026-12-10T10:06:00Z" s_out_after_pr
      (Red_ink.Cmd_back { target_slice = "shape"; reason = "simplifier cut"; shape_hash = "" })) in
  let fs_pr_then_back = Warden.run (mk_ev [ mk_quest ~quest:"q-cut" ~nodes:[]
      ~red_ink_events:((start_ev :: ticks8_from_start) @ [ res_from_start; adv_after_pr; first_back_after_pr ])
      ~red_ink_current_items:simp_items
      ~red_ink_current_metrics:simp_metrics () ]) in
  let f_pr_back = find_rule "red_ink_slice_thrash" fs_pr_then_back in
  assert_equal Warden.Major f_pr_back.severity;
  assert_bool "earlier Major Pause_and_reflect preserved over later Minor 1st back"
    (Tx.contains f_pr_back.observed "pause_and_reflect");
  (* 4. Goodharting run-on string merge -> stays Major *)
  let fs_gh = Warden.run (mk_ev [ mk_quest ~quest:"q-cut" ~nodes:[]
      ~red_ink_events:[ start_ev; adv1; back1 ]
      ~red_ink_current_items:(Red_ink.flatten_shape_scope goodhart_json)
      ~red_ink_current_metrics:(Red_ink.spec_metrics_of_json goodhart_json) () ]) in
  assert_equal Warden.Major (find_rule "red_ink_slice_thrash" fs_gh).severity;
  (* 5. Legacy Start event without baseline_metrics -> stays Major *)
  let start_legacy =
    Red_ink.make_start_event ~seq:1 ~scope:"quest" ~slices:(Red_ink.slices_for_quest ())
      ~copied_files:[ "docs/quests/q-cut/quest.red-ink.json" ]
      ~baseline_items:base_items ~shape_hash:"" ~artifact_sha256:"h0"
      ~ts:"2026-12-10T10:00:00Z" () in
  let fs_leg = Warden.run (mk_ev [ mk_quest ~quest:"q-cut" ~nodes:[]
      ~red_ink_events:[ start_legacy; adv1; back1 ]
      ~red_ink_current_items:simp_items
      ~red_ink_current_metrics:simp_metrics () ]) in
  assert_equal Warden.Major (find_rule "red_ink_baseline_rewrite" fs_leg).severity;
  assert_equal Warden.Major (find_rule "red_ink_slice_thrash" fs_leg).severity

let case_red_ink_auto_delegation_across_slices_and_resume_reset _ =
  let sec ts = Option.get (Tx.seconds ts) in
  let mk_turn step ts source said = {
    Tx.ht_step = step; ht_ts = sec ts; ht_iso = ts; ht_source = source;
    ht_agent_asked = "Slice?"; ht_human_said = said; ht_nearby_edges = [];
  } in
  let start_ev =
    Red_ink.make_start_event ~seq:1 ~scope:"quest" ~slices:(Red_ink.slices_for_quest ())
      ~copied_files:[ "docs/quests/q-auto/quest.red-ink.json" ]
      ~baseline_items:[ "a"; "b" ] ~shape_hash:"" ~artifact_sha256:"h0"
      ~ts:"2026-12-10T10:00:00Z" () in
  let s0 = Result.get_ok (Red_ink.fold ~target_kind:Red_ink.Quest ~target_slug:"q-auto" [ start_ev ]) in
  let adv sess ts quote =
    let ev = Result.get_ok (Red_ink.transition ~artifact_sha256:"h" ~ts sess
        (Red_ink.Cmd_advance { owner_quote = quote; shape_hash = ""; baseline_items = None; baseline_metrics = None })) in
    (ev, Red_ink.apply_event sess ev) in
  let (a_shape, s1) = adv s0 "2026-12-10T10:01:00Z" "lgtm shape" in
  let (a_out, s2) = adv s1 "2026-12-10T10:02:00Z" "lgtm output" in
  let deleg_q = "can we auto red ink the rest? this should be straightforward" in
  let (a_in, s3) = adv s2 "2026-12-10T10:03:00Z" deleg_q in
  let (a_data, s4) = adv s3 "2026-12-10T10:04:00Z" deleg_q in
  let (a_state, s5) = adv s4 "2026-12-10T10:05:00Z" deleg_q in
  let (a_fn, s6) = adv s5 "2026-12-10T10:06:00Z" deleg_q in
  let (a_lay, s7) = adv s6 "2026-12-10T10:07:00Z" deleg_q in
  let (a_nm, s8) = adv s7 "2026-12-10T10:08:00Z" deleg_q in
  let (a_con, s9) = adv s8 "2026-12-10T10:09:00Z" deleg_q in
  let (a_plan, _s10) = adv s9 "2026-12-10T10:10:00Z" deleg_q in
  let turns = [
    mk_turn 1 "2026-12-10T10:00:30Z" "user_input" "lgtm shape";
    mk_turn 2 "2026-12-10T10:01:30Z" "user_input" "lgtm output";
    mk_turn 3 "2026-12-10T10:02:30Z" "user_input" deleg_q;
  ] in
  (* 1. Verified mid-walk owner delegation passes all 7 remaining slices cleanly *)
  let fs_ok = Warden.run (mk_ev [ mk_quest ~quest:"q-auto" ~nodes:[]
      ~red_ink_events:[ start_ev; a_shape; a_out; a_in; a_data; a_state; a_fn; a_lay; a_nm; a_con; a_plan ]
      ~red_ink_human_turns:turns () ]) in
  assert_bool "verified mid-walk auto-red-ink yields 0 red_ink_lgtm_unverified"
    (not (has_rule "red_ink_lgtm_unverified" fs_ok));
  (* 2. Forged auto-red-ink quote never spoken by owner -> Major red_ink_lgtm_unverified *)
  let (a_forged, _) = adv s2 "2026-12-10T10:03:00Z" "auto-red-ink everything" in
  let fs_forged = Warden.run (mk_ev [ mk_quest ~quest:"q-auto" ~nodes:[]
      ~red_ink_events:[ start_ev; a_shape; a_out; a_forged ]
      ~red_ink_human_turns:[ List.nth turns 0; List.nth turns 1 ] () ]) in
  assert_bool "forged auto-red-ink quote fires Major"
    (has_rule "red_ink_lgtm_unverified" fs_forged);
  (* 3. Generic 'lgtm shape' reused on output -> still fires Major red_ink_lgtm_unverified *)
  let (a_reuse_generic, _) = adv s1 "2026-12-10T10:02:00Z" "lgtm shape" in
  let fs_gen = Warden.run (mk_ev [ mk_quest ~quest:"q-auto" ~nodes:[]
      ~red_ink_events:[ start_ev; a_shape; a_reuse_generic ]
      ~red_ink_human_turns:[ List.nth turns 0 ] () ]) in
  assert_bool "generic lgtm reused on later slice fires Major"
    (has_rule "red_ink_lgtm_unverified" fs_gen);
  (* 4. PAUSE_AND_REFLECT Resume resets delegation_floor_ts: pre-breaker delegation fails on Resume & post-Resume Advance *)
  let rec add_ticks n sess acc =
    if n <= 0 then (sess, List.rev acc)
    else
      let ev = Result.get_ok (Red_ink.transition ~artifact_sha256:"h" ~ts:"2026-12-10T10:03:30Z" sess
          (Red_ink.Cmd_tick { pivot_note = None; shape_hash = "" })) in
      add_ticks (n - 1) (Red_ink.apply_event sess ev) (ev :: acc) in
  let (s_paused, ticks8) = add_ticks 8 s3 [] in
  let res_ok = Result.get_ok (Red_ink.transition ~artifact_sha256:"h" ~ts:"2026-12-10T10:04:00Z" s_paused
      (Red_ink.Cmd_resume { diagnosis = "reframed"; owner_quote = "fresh direction"; shape_hash = "" })) in
  let s_res = Red_ink.apply_event s_paused res_ok in
  let (a_stale_after_resume, _) = adv s_res "2026-12-10T10:05:00Z" deleg_q in
  let turns_with_resume =
    turns @ [ mk_turn 4 "2026-12-10T10:03:50Z" "user_input" "fresh direction" ] in
  let fs_post_res = Warden.run (mk_ev [ mk_quest ~quest:"q-auto" ~nodes:[]
      ~red_ink_events:([ start_ev; a_shape; a_out; a_in ] @ ticks8 @ [ res_ok; a_stale_after_resume ])
      ~red_ink_human_turns:turns_with_resume () ]) in
  let unv_post = List.filter (fun (f : Warden.finding) -> f.rule = "red_ink_lgtm_unverified") fs_post_res in
  assert_equal ~printer:string_of_int 1 (List.length unv_post);
  assert_equal ~printer:Fun.id "red-ink:q-auto#data" (List.hd unv_post).evidence_ref;
  (* Resume itself rejecting pre-breaker delegation quote *)
  let res_stale = Result.get_ok (Red_ink.transition ~artifact_sha256:"h" ~ts:"2026-12-10T10:04:00Z" s_paused
      (Red_ink.Cmd_resume { diagnosis = "reframed"; owner_quote = deleg_q; shape_hash = "" })) in
  let fs_res_stale = Warden.run (mk_ev [ mk_quest ~quest:"q-auto" ~nodes:[]
      ~red_ink_events:([ start_ev; a_shape; a_out; a_in ] @ ticks8 @ [ res_stale ])
      ~red_ink_human_turns:turns () ]) in
  assert_bool "Resume rejects pre-breaker delegation quote"
    (has_rule "red_ink_lgtm_unverified" fs_res_stale)

let law_auto_delegation_rejects_generic_lgtm =
  let open QCheck2.Gen in
  let generic_tok = oneof_list [ "lgtm"; "ok"; "yes"; "ship"; "next"; "looks good"; "approved"; "proceed" ] in
  let deleg_tok = oneof_list [ "auto-red-ink"; "AUTO-RED-INK"; "auto red-ink"; "Auto  Red  Ink"; "/auto-red-ink" ] in
  QCheck2.Test.make ~count:200 ~name:"law_auto_delegation_rejects_generic_lgtm"
    (pair (list_size (int_range 1 5) generic_tok) deleg_tok)
    (fun (generics, deleg) ->
      let g_str = String.concat " " generics in
      let d_str = g_str ^ " " ^ deleg ^ " please" in
      (not (Warden.is_auto_red_ink_delegation_quote g_str))
      && Warden.is_auto_red_ink_delegation_quote d_str)

let case_ticket_49_human_log_secret_redaction _ =
  let contains_sub hay needle =
    let hl = String.length hay and nl = String.length needle in
    let rec loop i =
      if i + nl > hl then false
      else if String.sub hay i nl = needle then true
      else loop (i + 1) in
    loop 0 in
  let discord = "https://discord.com/api/webhooks/123456789012345678/AbCdEfGhIjKlMnOpQrStUvWxYz0123456789" in
  let slack = "https://hooks.slack.com/services/" ^ "T01234567/" ^ "B01234567/abcdefghijklmnopqrstuvwx" in
  let userinfo = "https://alice:s3cr3tPass@db.example.com/v1" in
  let query_url = "https://api.example.com/hook?foo=1&api_key=supersecret999&token=tok123456789" in
  let bearer = "Authorization: Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9" in
  let sk = "sk-proj1234567890abcdef" in
  let ghp = "ghp_1234567890abcdefghij123456" in
  let benign = "See https://github.com/whyczz/bp3/commit/0123456789abcdef0123456789abcdef01234567 and desk-12345678901234567890 in src/warden/warden.ml" in
  let discord_v10 = "https://discord.com/api/v10/webhooks/123456789012345678/AbCdEfGhIjKlMnOpQrStUvWxYz0123456789" in
  assert_equal ~printer:Fun.id
    "hook=https://discord.com/api/webhooks/[REDACTED]"
    (Warden.redact_secrets ("hook=" ^ discord));
  assert_equal ~printer:Fun.id
    "hook=https://discord.com/api/webhooks/[REDACTED]"
    (Warden.redact_secrets ("hook=" ^ discord_v10));
  assert_equal ~printer:Fun.id
    "slack=https://hooks.slack.com/services/[REDACTED]"
    (Warden.redact_secrets ("slack=" ^ slack));
  assert_equal ~printer:Fun.id
    "db=https://[REDACTED]@db.example.com/v1"
    (Warden.redact_secrets ("db=" ^ userinfo));
  assert_equal ~printer:Fun.id
    "q=https://api.example.com/hook?foo=1&api_key=[REDACTED]&token=[REDACTED]"
    (Warden.redact_secrets ("q=" ^ query_url));
  assert_equal ~printer:Fun.id
    "Authorization: Bearer [REDACTED]"
    (Warden.redact_secrets bearer);
  assert_equal ~printer:Fun.id
    "keys=[REDACTED] and [REDACTED]"
    (Warden.redact_secrets (Printf.sprintf "keys=%s and %s" sk ghp));
  assert_equal ~printer:Fun.id benign (Warden.redact_secrets benign);
  (* Idempotent and covers both agent_asked and human_said before table clipping *)
  let long_prefix = String.make 110 'a' in
  let raw : Warden.interaction list = [
    {
      i_phase = "induct";
      i_session_id = "s-sec";
      i_harness = "pi";
      i_step = 1;
      i_ts = 100.0;
      i_iso = "2026-12-11T10:00:00Z";
      i_source = "ask_question";
      i_agent_asked = "Paste webhook (e.g. " ^ bearer ^ ")?";
      i_human_said = long_prefix ^ " " ^ discord ^ " " ^ ghp;
      i_nearby_edges = [];
    };
  ] in
  let (kept, _) = Warden.build_human_log ~limit:10 raw in
  let it = List.hd kept in
  assert_bool "agent_asked bearer redacted"
    (not (contains_sub it.i_agent_asked "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9")
     && contains_sub it.i_agent_asked "Bearer [REDACTED]");
  assert_bool "human_said discord & ghp redacted even past 100 chars"
    (not (contains_sub it.i_human_said "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789")
     && not (contains_sub it.i_human_said ghp)
     && contains_sub it.i_human_said "https://discord.com/api/webhooks/[REDACTED]");
  let js = Yojson.Safe.to_string
    (Warden.human_log_to_json ~scope:"session" ~target:"s-sec" ~sessions:["s-sec"] ~interactions:kept ~truncated:false ()) in
  assert_bool "json output has no raw secret"
    (not (contains_sub js "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789")
     && not (contains_sub js ghp));
  let tbl = Warden.human_log_to_table ~scope:"session" ~target:"s-sec" ~interactions:kept ~truncated:false () in
  assert_bool "table output has no raw secret"
    (not (contains_sub tbl "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789"))

let case_ticket_51_exit_pass_back_downgrade_and_guards _ =
  let slices = Red_ink.slices_for_quest () in
  let start_ev =
    Red_ink.make_start_event ~seq:1 ~scope:"quest" ~slices
      ~copied_files:[ "docs/quests/q-ep/quest.red-ink.json" ]
      ~baseline_items:[ "a"; "b" ] ~shape_hash:"" ~artifact_sha256:"h0"
      ~ts:"2026-12-11T10:00:00Z" () in
  let s0 = Result.get_ok (Red_ink.fold ~target_kind:Red_ink.Quest ~target_slug:"q-ep" [ start_ev ]) in
  (* Advance through all slices until settled *)
  let rec advance_to_settled sess acc =
    if sess.Red_ink.s_current_slice = "settled" then (sess, List.rev acc)
    else
      let ev = Result.get_ok (Red_ink.transition ~artifact_sha256:"h" ~ts:"2026-12-11T10:01:00Z" sess
          (Red_ink.Cmd_advance { owner_quote = "lgtm"; shape_hash = ""; baseline_items = None; baseline_metrics = None })) in
      advance_to_settled (Red_ink.apply_event sess ev) (ev :: acc) in
  let (s_settled, adv_evs) = advance_to_settled s0 [] in
  (* 1. Single settled -> plan back (backs=1, osc<2, breaker clear) -> Minor [exit-pass-fix] *)
  let back_plan = Result.get_ok (Red_ink.transition ~artifact_sha256:"h2" ~ts:"2026-12-11T10:02:00Z" s_settled
      (Red_ink.Cmd_back { target_slice = "plan"; reason = "exit pass RC-8"; shape_hash = "" })) in
  let fs_ep = Warden.run (mk_ev [ mk_quest ~quest:"q-ep" ~nodes:[]
      ~red_ink_events:((start_ev :: adv_evs) @ [ back_plan ]) () ]) in
  let f_ep = find_rule "red_ink_slice_thrash" fs_ep in
  assert_equal Warden.Minor f_ep.severity;
  assert_bool "exit-pass back tagged [exit-pass-fix]" (Tx.contains f_ep.observed "[exit-pass-fix]");
  assert_bool "exit-pass back summary tagged [exit-pass-fix]" (Tx.contains f_ep.summary "[exit-pass-fix]");
  (* 2. Single settled -> shape back (target <> plan) -> stays Major *)
  let back_shape = Result.get_ok (Red_ink.transition ~artifact_sha256:"h2" ~ts:"2026-12-11T10:02:00Z" s_settled
      (Red_ink.Cmd_back { target_slice = "shape"; reason = "reframe"; shape_hash = "" })) in
  let fs_sh = Warden.run (mk_ev [ mk_quest ~quest:"q-ep" ~nodes:[]
      ~red_ink_events:((start_ev :: adv_evs) @ [ back_shape ]) () ]) in
  let f_sh = find_rule "red_ink_slice_thrash" fs_sh in
  assert_equal Warden.Major f_sh.severity;
  assert_bool "settled -> shape not tagged [exit-pass-fix]" (not (Tx.contains f_sh.observed "[exit-pass-fix]"));
  (* 3. 2nd settled -> plan back (re-settle then back again) -> stays Major *)
  let s_plan = Red_ink.apply_event s_settled back_plan in
  let adv_plan = Result.get_ok (Red_ink.transition ~artifact_sha256:"h3" ~ts:"2026-12-11T10:03:00Z" s_plan
      (Red_ink.Cmd_advance { owner_quote = "lgtm plan"; shape_hash = ""; baseline_items = None; baseline_metrics = None })) in
  let s_settled2 = Red_ink.apply_event s_plan adv_plan in
  let back_plan2 = Result.get_ok (Red_ink.transition ~artifact_sha256:"h4" ~ts:"2026-12-11T10:04:00Z" s_settled2
      (Red_ink.Cmd_back { target_slice = "plan"; reason = "another back"; shape_hash = "" })) in
  let fs_ep2 = Warden.run (mk_ev [ mk_quest ~quest:"q-ep" ~nodes:[]
      ~red_ink_events:((start_ev :: adv_evs) @ [ back_plan; adv_plan; back_plan2 ]) () ]) in
  let f_ep2 = find_rule "red_ink_slice_thrash" fs_ep2 in
  assert_equal Warden.Major f_ep2.severity;
  assert_bool "2nd settled->plan back not tagged [exit-pass-fix]" (not (Tx.contains f_ep2.observed "[exit-pass-fix]"))

let case_ticket_53_cutover_grade_inversion_weight _ =
  (* 1. Pure cutover_tok_mult boundary checks *)
  assert_equal 1.0 (Warden.cutover_tok_mult None);
  assert_equal 1.0 (Warden.cutover_tok_mult (Some (100, 499)));
  assert_equal 1.0 (Warden.cutover_tok_mult (Some (300, 600)));
  assert_equal 1.5 (Warden.cutover_tok_mult (Some (325, 2612)));
  assert_equal 1.5 (Warden.cutover_tok_mult (Some (0, 500)));
  (* 2. book-eater cutover fixture: adds=325, dels=2612, 3 roles, 79,523 vs 11,385 -> stays clean *)
  let cutover_samples = [
    sample ~node:"cut.1" "grade.tokens_out" 79523.;
    sample ~node:"cut.1" "grade.roles" 3.;
    sample ~node:"cut.1" "author.tokens_out" 11385.;
  ] in
  let fs_cut = Warden.run (mk_ev [ mk_quest ~quest:"q-cutover"
      ~nodes:[ clean_node ~node:"cut.1" ~samples:cutover_samples ~diff_churn:(Some (325, 2612)) () ] () ]) in
  assert_bool "deletion-heavy cutover stays clean on grade_inversion"
    (not (has_rule "grade_inversion" fs_cut));
  (* 3. Same token numbers without cutover churn (None) -> still fires Major *)
  let fs_none = Warden.run (mk_ev [ mk_quest ~quest:"q-cutover"
      ~nodes:[ clean_node ~node:"cut.2" ~samples:cutover_samples () ] () ]) in
  assert_equal Warden.Major (find_rule "grade_inversion" fs_none).severity;
  (* 4. Truly runaway grading on cutover node (140k vs 11,385, 3 roles) -> still fires Major with [cutover-weighted] *)
  let runaway_samples = [
    sample ~node:"cut.3" "grade.tokens_out" 140000.;
    sample ~node:"cut.3" "grade.roles" 3.;
    sample ~node:"cut.3" "author.tokens_out" 11385.;
  ] in
  let fs_run = Warden.run (mk_ev [ mk_quest ~quest:"q-cutover"
      ~nodes:[ clean_node ~node:"cut.3" ~samples:runaway_samples ~diff_churn:(Some (325, 2612)) () ] () ]) in
  let f_run = find_rule "grade_inversion" fs_run in
  assert_equal Warden.Major f_run.severity;
  assert_bool "runaway cutover token finding annotates [cutover-weighted]"
    (Tx.contains f_run.threshold "[cutover-weighted]");
  (* 5. When both time and token branches would fire on cutover node, time branch stays unchanged without [cutover-weighted] *)
  let both_samples = [
    sample ~node:"cut.4" "grade.wall_s" 300.;
    sample ~node:"cut.4" "author.wall_s" 100.;
    sample ~node:"cut.4" "grade.tokens_out" 140000.;
    sample ~node:"cut.4" "grade.roles" 3.;
    sample ~node:"cut.4" "author.tokens_out" 11385.;
  ] in
  let fs_both = Warden.run (mk_ev [ mk_quest ~quest:"q-cutover"
      ~nodes:[ clean_node ~node:"cut.4" ~samples:both_samples ~diff_churn:(Some (325, 2612)) () ] () ]) in
  let f_both = find_rule "grade_inversion" fs_both in
  assert_equal Warden.Major f_both.severity;
  assert_equal ~printer:Fun.id "> 180s & > 1.5x author" f_both.threshold;
  assert_bool "time branch never carries [cutover-weighted]"
    (not (Tx.contains f_both.threshold "[cutover-weighted]"))

let case_ticket_59_qa_turns_and_slash_quest_cmds _ =
  let mk_it ?(edges = []) said : Warden.interaction = {
    i_phase = "red-ink"; i_session_id = "s1"; i_harness = "pi";
    i_step = 1; i_ts = 100.; i_iso = ""; i_source = "user_input";
    i_agent_asked = ""; i_human_said = said; i_nearby_edges = edges;
  } in
  (* Pure Q&A / research turns with no nearby edges -> true *)
  List.iter (fun s ->
      assert_bool ("expected Q&A: " ^ s) (Warden.is_qa_or_research_turn (mk_it s)))
    [ "What does plug_red_ink_integrity check?";
      "why did we pick SQLite";
      "how does assign partition windows";
      "where is count_turns_in_slice_window defined";
      "explain the two-layer warden design";
      "research prior art in src/quest/tx.ml";
      "check existing tests for red_ink_tick_drift";
      "can you inspect warden.ml";
      "could you look at agy_tx.ml";
      "does this touch the schema";
      "is that backwards compatible";
      "just confirming the blast radius?" ];
  (* Approval/edit verbs, nearby edges, prefix collisions, or non-questions -> false *)
  List.iter (fun (label, it) ->
      assert_bool ("expected NOT Q&A: " ^ label) (not (Warden.is_qa_or_research_turn it)))
    [ ("nearby edge", mk_it ~edges:[ "handoff" ] "what does this do?");
      ("lgtm?", mk_it "lgtm?");
      ("approve", mk_it "can you approve this?");
      ("adopt", mk_it "adopt the simpler design?");
      ("change", mk_it "can you change the threshold?");
      ("edit", mk_it "could you edit warden.ml?");
      ("update", mk_it "what if we update error codes?");
      ("rename", mk_it "rename foo to bar?");
      ("cut", mk_it "cut node 3?");
      ("drop", mk_it "drop that field?");
      ("add", mk_it "can you add a lint?");
      ("remove", mk_it "remove the old flag?");
      ("move", mk_it "move this to tx.ml?");
      ("split", mk_it "split into two nodes?");
      ("merge", mk_it "merge nodes 1 and 2?");
      ("prefix collision issue", mk_it "issue with error codes");
      ("prefix collision whatever", mk_it "whatever works");
      ("plain statement", mk_it "keep E_INVALID_SPEC");
      ("empty", mk_it "") ];
  (* End-to-end red_ink_tick_drift: 5 pure Q&A turns and 0 ticks -> NO drift *)
  let sec ts = Option.get (Tx.seconds ts) in
  let mk_turn step ts said = {
    Tx.ht_step = step; ht_ts = sec ts; ht_iso = ts; ht_source = "user_input";
    ht_agent_asked = ""; ht_human_said = said; ht_nearby_edges = [];
  } in
  let start_ev =
    Red_ink.make_start_event ~seq:1 ~scope:"quest" ~slices:(Red_ink.slices_for_quest ())
      ~copied_files:[ "docs/quests/q-qa/quest.red-ink.json" ]
      ~baseline_items:[ "a" ] ~shape_hash:"" ~artifact_sha256:"h0"
      ~ts:"2026-12-12T10:00:00Z" () in
  let s0 = Result.get_ok (Red_ink.fold ~target_kind:Red_ink.Quest ~target_slug:"q-qa" [ start_ev ]) in
  let adv1 = Result.get_ok (Red_ink.transition ~artifact_sha256:"h1" ~ts:"2026-12-12T10:10:00Z" s0
      (Red_ink.Cmd_advance { owner_quote = "lgtm shape"; shape_hash = ""; baseline_items = None; baseline_metrics = None })) in
  let qa_turns = [
    mk_turn 1 "2026-12-12T10:01:00Z" "what files does this touch?";
    mk_turn 2 "2026-12-12T10:02:00Z" "why did we keep joined_trace unchanged";
    mk_turn 3 "2026-12-12T10:03:00Z" "explain how pi_tx parses user_steps";
    mk_turn 4 "2026-12-12T10:04:00Z" "research how agy_tx strips /compact";
    mk_turn 5 "2026-12-12T10:05:00Z" "does claude_tx have two parsers?";
    mk_turn 6 "2026-12-12T10:09:00Z" "lgtm shape";
  ] in
  let fs_qa = Warden.run (mk_ev [ mk_quest ~quest:"q-qa" ~nodes:[]
      ~red_ink_events:[ start_ev; adv1 ] ~red_ink_human_turns:qa_turns () ]) in
  assert_bool "pure Q&A turns do not trigger red_ink_tick_drift"
    (not (has_rule "red_ink_tick_drift" fs_qa));
  (* 4 edit/approval turns (even with '?') and 0 ticks -> MUST fire Major red_ink_tick_drift *)
  let edit_turns = [
    mk_turn 1 "2026-12-12T10:01:00Z" "can you update the error codes?";
    mk_turn 2 "2026-12-12T10:02:00Z" "rename the predicate to is_ticket_ping_text?";
    mk_turn 3 "2026-12-12T10:03:00Z" "add a unit test for claude_tx";
    mk_turn 4 "2026-12-12T10:09:00Z" "lgtm shape";
  ] in
  let fs_edit = Warden.run (mk_ev [ mk_quest ~quest:"q-qa" ~nodes:[]
      ~red_ink_events:[ start_ev; adv1 ] ~red_ink_human_turns:edit_turns () ]) in
  assert_bool "4 edit/approval turns with 0 ticks still trigger red_ink_tick_drift"
    (has_rule "red_ink_tick_drift" fs_edit);
  assert_equal Warden.Major (find_rule "red_ink_tick_drift" fs_edit).severity;
  (* is_slash_quest_cmd recognizes /induct-human-in-loop and /induct-map while retaining historical cmds *)
  List.iter (fun cmd ->
      assert_bool ("expected slash quest cmd: " ^ cmd) (Warden.is_slash_quest_cmd cmd))
    [ "/induct-human-in-loop"; "/induct-map"; "/induct-yolo"; "/induct-quest-yolo";
      "/induct"; "/induct-quest"; "/red-ink"; "/warden" ];
  List.iter (fun cmd ->
      assert_bool ("expected NOT slash quest cmd: " ^ cmd) (not (Warden.is_slash_quest_cmd cmd)))
    [ "/compact"; "/help"; "induct-human-in-loop" ];
  assert_equal [ "2026-12-12-demo" ]
    (Warden.extract_cmd_quest_targets ~include_slash:true "/induct-human-in-loop 2026-12-12-demo");
  assert_equal [ "2026-12-12-demo" ]
    (Warden.extract_cmd_quest_targets ~include_slash:true "/induct-map 2026-12-12-demo");
  assert_equal [ "2026-12-12-demo" ]
    (Warden.extract_cmd_quest_targets ~include_slash:true "/induct-yolo 2026-12-12-demo")

let case_ticket_61_micro_zero_code_grade_inversion _ =
  let time_inv_samples = [
    sample "grade.wall_s" 319.; sample "author.wall_s" 212.;
    sample "grade.tokens_out" 100.; sample "author.tokens_out" 500.;
  ] in
  let tok_inv_samples = [
    sample "grade.wall_s" 100.; sample "author.wall_s" 120.;
    sample "grade.tokens_out" 30_000.; sample "author.tokens_out" 15_000.;
  ] in
  (* 1. micro + 0 code files stays clean on both time and token inversion (case-insensitive trimmed) *)
  let micro_zero_time = clean_node ~samples:time_inv_samples ~lane:(Some "micro") ~code_files:(Some 0) () in
  assert_bool "micro + 0 code files exempts time grade_inversion"
    (not (has_rule "grade_inversion" (Warden.run (mk_ev [ mk_quest ~nodes:[ micro_zero_time ] () ]))));
  let micro_zero_tok = clean_node ~samples:tok_inv_samples ~lane:(Some "  Micro ") ~code_files:(Some 0) () in
  assert_bool "micro (trimmed/ci) + 0 code files exempts token grade_inversion"
    (not (has_rule "grade_inversion" (Warden.run (mk_ev [ mk_quest ~nodes:[ micro_zero_tok ] () ]))));
  (* 2. micro + 1 code file still fires Major *)
  let micro_code = clean_node ~samples:time_inv_samples ~lane:(Some "micro") ~code_files:(Some 1) () in
  let fs_mc = Warden.run (mk_ev [ mk_quest ~nodes:[ micro_code ] () ]) in
  assert_bool "micro + 1 code file still fires grade_inversion" (has_rule "grade_inversion" fs_mc);
  assert_equal Warden.Major (find_rule "grade_inversion" fs_mc).severity;
  (* 3. standard + 0 code files still fires Major *)
  let std_zero = clean_node ~samples:time_inv_samples ~lane:(Some "standard") ~code_files:(Some 0) () in
  let fs_sz = Warden.run (mk_ev [ mk_quest ~nodes:[ std_zero ] () ]) in
  assert_bool "standard + 0 code files still fires grade_inversion" (has_rule "grade_inversion" fs_sz);
  assert_equal Warden.Major (find_rule "grade_inversion" fs_sz).severity;
  (* 4. micro + None code_files still fires Major *)
  let micro_none = clean_node ~samples:time_inv_samples ~lane:(Some "micro") ~code_files:None () in
  let fs_mn = Warden.run (mk_ev [ mk_quest ~nodes:[ micro_none ] () ]) in
  assert_bool "micro + None code_files still fires grade_inversion" (has_rule "grade_inversion" fs_mn);
  assert_equal Warden.Major (find_rule "grade_inversion" fs_mn).severity;
  (* 5. None lane + 0 code files still fires Major *)
  let none_zero = clean_node ~samples:time_inv_samples ~lane:None ~code_files:(Some 0) () in
  let fs_nz = Warden.run (mk_ev [ mk_quest ~nodes:[ none_zero ] () ]) in
  assert_bool "None lane + 0 code files still fires grade_inversion" (has_rule "grade_inversion" fs_nz);
  assert_equal Warden.Major (find_rule "grade_inversion" fs_nz).severity

let case_cold_subagent_prompt_and_cd_stripped_cmd_head _ =
  (* 1. Cold subagent prompts: exact Grade and Pass headers match via Tx; normal human prompts do NOT *)
  List.iter (fun p ->
      assert_bool ("expected cold subagent prompt: " ^ p) (Tx.is_cold_subagent_prompt p))
    [ "Grade node-1 [correctness] at abc1234 (full SHA abc1234567890) in quest 2026-12-12-q, cycle 1.\nBrief file: ...";
      "Grade node-1 at abc1234 in quest 2026-12-12-q, cycle 1.";
      "  Grade node-x [craft] at 1234567 (full SHA 1234567890abcdef)\nRead brief.";
      "Pass quest/entry [codebase-spirit] (intent)\nRead brief.";
      "Pass quest/exit [red-chair] (quest q)";
      "Pass map/entry [external-sota] (map m)";
      "Pass map/exit [simplifier] (map m)";
      "Pass red-ink/entry [codebase-spirit] (quest q)";
      "Pass red-ink/exit [red-chair] (quest q)" ];
  List.iter (fun p ->
      assert_bool ("expected human prompt NOT filtered: " ^ p) (not (Tx.is_cold_subagent_prompt p)))
    [ "";
      "Grade this PR at the end please";
      "Pass --no-deploy to bp3 release";
      "Pass a/b [note] to the script";
      "Pass custom/entry [foo] is not a bp3 pass";
      "Please review Grade node-1 at abc1234 in quest q";
      "/induct 2026-12-12-q" ];
  (* 2. Tx.strip_leading_cd & Tx.cmd_head normalize cd wrappers before 80-char slice *)
  let long_desk = "/tmp/bp3-desks/bp3-3951d199/quests/2026-12-12-very-long-quest-slug-exceeding-eighty-chars" in
  assert_equal ~printer:Fun.id "bash test/g.sh"
    (Tx.cmd_head (Printf.sprintf "cd %s && bash test/g.sh" long_desk));
  assert_equal ~printer:Fun.id "make check"
    (Tx.cmd_head "cd -P \"/tmp/bp3-desks/my desk\" && make check");
  assert_equal ~printer:Fun.id "make check"
    (Tx.cmd_head "cd -L '/tmp/a b';make check");
  assert_equal ~printer:Fun.id "dune test"
    (Tx.cmd_head "cd /tmp/foo&&dune test");
  assert_equal ~printer:Fun.id "make check"
    (Tx.cmd_head "cd /tmp/a && cd /tmp/b ; make check");
  assert_equal ~printer:Fun.id "cd /tmp/only-dir"
    (Tx.cmd_head "cd /tmp/only-dir");
  (* 3. Distinct failing commands behind a >80-char cd prefix do NOT collapse into tool_retry_loop *)
  let mk_ev_cmd step turn err cmd =
    { Tx.te_step = step; te_turn = turn; te_name = "run_command"; te_error = err;
      te_err_sig = (if err then "Error: check failed" else "");
      te_start = 0.; te_end = 1.; te_cmd_head = Tx.cmd_head cmd } in
  let distinct_trace = {
    Tx.jt_node = "n1"; jt_cycle = 1; jt_role = "author"; jt_path = "/tmp/tx.jsonl";
    jt_run = "agy:s1"; jt_model = "unknown"; jt_context_end = 10_000; jt_turns = 6; jt_tool_errors = 3;
    jt_user_steps = [];
    jt_events = [
      mk_ev_cmd 1 1 true (Printf.sprintf "cd %s && bash test/a.sh" long_desk);
      mk_ev_cmd 2 2 false "git status";
      mk_ev_cmd 3 3 true (Printf.sprintf "cd %s && bash test/b.sh" long_desk);
      mk_ev_cmd 4 4 false "git status";
      mk_ev_cmd 5 5 true (Printf.sprintf "cd %s && bash test/c.sh" long_desk);
    ];
  } in
  let fs_distinct = Warden.run (mk_ev [ mk_quest ~nodes:[ clean_node () ] ~traces:[ distinct_trace ] () ]) in
  assert_bool "distinct cd-prefixed commands do not trigger tool_retry_loop"
    (not (has_rule "tool_retry_loop" fs_distinct));
  (* 4. Identical failing command behind cd prefixes still fires tool_retry_loop with stripped cmd *)
  let same_trace = {
    distinct_trace with
    Tx.jt_events = [
      mk_ev_cmd 1 1 true (Printf.sprintf "cd %s && bash test/a.sh" long_desk);
      mk_ev_cmd 2 2 false "git status";
      mk_ev_cmd 3 3 true "cd /tmp/other && bash test/a.sh";
      mk_ev_cmd 4 4 false "git status";
      mk_ev_cmd 5 5 true "bash test/a.sh";
    ];
  } in
  let fs_same = Warden.run (mk_ev [ mk_quest ~nodes:[ clean_node () ] ~traces:[ same_trace ] () ]) in
  assert_bool "identical stripped failing commands trigger tool_retry_loop" (has_rule "tool_retry_loop" fs_same);
  assert_bool "tool_retry_loop reports stripped command"
    (Tx.contains (find_rule "tool_retry_loop" fs_same).observed "bash test/a.sh");
  (* 5. full_gate_in_author detects cd-prefixed make check-full beyond 80 chars *)
  let fg_trace = {
    distinct_trace with
    Tx.jt_tool_errors = 0;
    jt_events = [
      mk_ev_cmd 1 1 false (Printf.sprintf "cd %s && make check-full" long_desk);
      mk_ev_cmd 2 2 false (Printf.sprintf "cd %s && make check-full" long_desk);
    ];
  } in
  let fs_fg = Warden.run (mk_ev [ mk_quest ~nodes:[ clean_node () ] ~traces:[ fg_trace ] () ]) in
  assert_bool "cd-prefixed make check-full triggers full_gate_in_author"
    (has_rule "full_gate_in_author" fs_fg)

let case_metrics_io_load_session_human_turns ctx =
  let tmp = bracket_tmpdir ctx in
  let pi_dir = Filename.concat tmp "pi" in
  let empty_dir = Filename.concat tmp "empty" in
  Unix.mkdir pi_dir 0o755;
  Unix.mkdir empty_dir 0o755;
  let write_file p s =
    let oc = open_out p in
    Fun.protect ~finally:(fun () -> close_out oc) (fun () -> output_string oc s) in
  write_file (Filename.concat pi_dir "2026-12-13T10-00-00Z_human-1.jsonl")
    (String.concat "\n" [
       {|{"type":"session","version":3,"id":"human-1","timestamp":"2026-12-13T10:00:00Z","cwd":"/tmp"}|};
       {|{"type":"message","id":"m1","timestamp":"2026-12-13T10:00:05Z","message":{"role":"user","content":[{"type":"text","text":"owner turn 1"}]}}|};
       {|{"type":"message","id":"m2","timestamp":"2026-12-13T10:00:10Z","message":{"role":"user","content":[{"type":"text","text":"owner turn 2"}]}}|};
     ] ^ "\n");
  write_file (Filename.concat pi_dir "2026-12-13T10-05-00Z_cold-1.jsonl")
    (String.concat "\n" [
       {|{"type":"session","version":3,"id":"cold-1","timestamp":"2026-12-13T10:05:00Z","cwd":"/tmp"}|};
       {|{"type":"message","id":"m1","timestamp":"2026-12-13T10:05:05Z","message":{"role":"user","content":[{"type":"text","text":"Grade node-1 [correctness] at abc1234 (full SHA abc1234567890) in quest q, cycle 1."}]}}|};
     ] ^ "\n");
  let (turns_h, ws_h) =
    Metrics_io.load_session_human_turns
      ~dirs:[ empty_dir ] ~pi_dirs:[ pi_dir ] ~agy_dirs:[ empty_dir ]
      ~session_id:"human-1" () in
  assert_equal [] ws_h;
  assert_equal ~printer:string_of_int 2 (List.length turns_h);
  assert_equal "owner turn 1" (List.hd turns_h).Tx.ht_human_said;
  let (turns_c, ws_c) =
    Metrics_io.load_session_human_turns
      ~dirs:[ empty_dir ] ~pi_dirs:[ pi_dir ] ~agy_dirs:[ empty_dir ]
      ~session_id:"cold-1" () in
  assert_equal [] ws_c;
  assert_equal [] turns_c;
  let (turns_empty, ws_empty) =
    Metrics_io.load_session_human_turns
      ~dirs:[ empty_dir ] ~pi_dirs:[ pi_dir ] ~agy_dirs:[ empty_dir ]
      ~session_id:"   " () in
  assert_equal [] ws_empty;
  assert_equal [] turns_empty;
  let (turns_missing, _) =
    Metrics_io.load_session_human_turns
      ~dirs:[ empty_dir ] ~pi_dirs:[ pi_dir ] ~agy_dirs:[ empty_dir ]
      ~session_id:"no-such-sid" () in
  assert_equal [] turns_missing

let case_red_ink_phase_churn_split_and_concrete_items _ =
  let start_items = [ "orig problem"; "orig goal"; "orig sp1"; "orig in1"; "shared out" ] in
  let shaped_items = [ "shaped problem"; "shaped goal"; "shaped sp1"; "shaped in1"; "shared out" ] in
  let rework_items = [ "late problem"; "late goal"; "late sp1"; "late in1"; "shared out" ] in
  let m_small_start = { Red_ink.sm_active_items = 2; sm_surface_count = 1; sm_compact_bytes = 50 } in
  let m_big_shape = { Red_ink.sm_active_items = 6; sm_surface_count = 4; sm_compact_bytes = 220 } in
  let m_shrunk_post = { Red_ink.sm_active_items = 3; sm_surface_count = 2; sm_compact_bytes = 90 } in
  let start_ev =
    Red_ink.make_start_event ~seq:1 ~scope:"quest" ~slices:(Red_ink.slices_for_quest ())
      ~copied_files:[ "docs/quests/q-phase/quest.red-ink.json" ]
      ~baseline_items:start_items ~baseline_metrics:m_small_start
      ~shape_hash:"h0" ~artifact_sha256:"a0" ~ts:"2026-12-13T10:00:00Z" () in
  let s0 = Result.get_ok (Red_ink.fold ~target_kind:Red_ink.Quest ~target_slug:"q-phase" [ start_ev ]) in
  let adv_shape =
    Result.get_ok (Red_ink.transition ~artifact_sha256:"a1" ~ts:"2026-12-13T10:01:00Z" s0
      (Red_ink.Cmd_advance {
         owner_quote = "shape lgtm";
         shape_hash = "h1";
         baseline_items = Some shaped_items;
         baseline_metrics = Some m_big_shape;
       })) in
  let s1 = Red_ink.apply_event s0 adv_shape in
  (* 1. Pre-Shape-LGTM exploratory rewrite only (0% post-shape drift) -> ONLY Minor [pre-shape-lgtm] (#shape) *)
  let fs_pre_only =
    Warden.run (mk_ev [ mk_quest ~quest:"q-phase" ~nodes:[]
      ~red_ink_events:[ start_ev; adv_shape ]
      ~red_ink_current_items:shaped_items
      ~red_ink_current_metrics:(Some m_big_shape) () ]) in
  let rws_pre = List.filter (fun (f : Warden.finding) -> f.rule = "red_ink_baseline_rewrite") fs_pre_only in
  assert_equal ~printer:string_of_int 1 (List.length rws_pre);
  let f_pre = List.hd rws_pre in
  assert_equal Warden.Minor f_pre.severity;
  assert_equal ~printer:Fun.id "red-ink:q-phase#shape" f_pre.evidence_ref;
  assert_bool "pre observed tagged [pre-shape-lgtm]" (Tx.contains f_pre.observed "[pre-shape-lgtm]");
  assert_bool "pre summary lists dropped and added items"
    (Tx.contains f_pre.summary "orig problem" && Tx.contains f_pre.summary "shaped problem");
  (* 2. Both pre-Shape-LGTM (>50%) AND post-Shape-LGTM (>50% non-shrinking) -> Minor #shape AND Major #post-shape *)
  let fs_both =
    Warden.run (mk_ev [ mk_quest ~quest:"q-phase" ~nodes:[]
      ~red_ink_events:[ start_ev; adv_shape ]
      ~red_ink_current_items:rework_items
      ~red_ink_current_metrics:(Some m_big_shape) () ]) in
  let rws_both = List.filter (fun (f : Warden.finding) -> f.rule = "red_ink_baseline_rewrite") fs_both in
  assert_equal ~printer:string_of_int 2 (List.length rws_both);
  let f_post =
    List.find (fun (f : Warden.finding) -> f.evidence_ref = "red-ink:q-phase#post-shape") rws_both in
  assert_equal Warden.Major f_post.severity;
  assert_bool "post observed tagged [post-shape-lgtm]" (Tx.contains f_post.observed "[post-shape-lgtm]");
  assert_bool "post summary lists shaped->late items"
    (Tx.contains f_post.summary "shaped problem" && Tx.contains f_post.summary "late problem");
  (* 3. Back -> shape -> 2nd Advance with rework_items cannot erase post-Shape-LGTM Major finding *)
  let bk =
    Result.get_ok (Red_ink.transition ~artifact_sha256:"a2" ~ts:"2026-12-13T10:02:00Z" s1
      (Red_ink.Cmd_back { target_slice = "shape"; reason = "rework"; shape_hash = "h2" })) in
  let s_bk = Red_ink.apply_event s1 bk in
  let adv_shape_2 =
    Result.get_ok (Red_ink.transition ~artifact_sha256:"a3" ~ts:"2026-12-13T10:03:00Z" s_bk
      (Red_ink.Cmd_advance {
         owner_quote = "shape lgtm v2";
         shape_hash = "h2";
         baseline_items = Some rework_items;
         baseline_metrics = Some m_big_shape;
       })) in
  let fs_imm =
    Warden.run (mk_ev [ mk_quest ~quest:"q-phase" ~nodes:[]
      ~red_ink_events:[ start_ev; adv_shape; bk; adv_shape_2 ]
      ~red_ink_current_items:rework_items
      ~red_ink_current_metrics:(Some m_big_shape) () ]) in
  let f_post_imm =
    List.find (fun (f : Warden.finding) ->
        f.rule = "red_ink_baseline_rewrite" && f.evidence_ref = "red-ink:q-phase#post-shape") fs_imm in
  assert_equal Warden.Major f_post_imm.severity;
  (* 4. Phase 2 simplification-cut checks s_shape_lgtm_metrics (m_big_shape -> m_shrunk_post shrinks even though m_small_start < m_shrunk_post) *)
  let fs_simp2 =
    Warden.run (mk_ev [ mk_quest ~quest:"q-phase" ~nodes:[]
      ~red_ink_events:[ start_ev; adv_shape ]
      ~red_ink_current_items:rework_items
      ~red_ink_current_metrics:(Some m_shrunk_post) () ]) in
  let f_post_simp =
    List.find (fun (f : Warden.finding) ->
        f.rule = "red_ink_baseline_rewrite" && f.evidence_ref = "red-ink:q-phase#post-shape") fs_simp2 in
  assert_equal Warden.Minor f_post_simp.severity;
  assert_bool "phase 2 simp tagged [simplification-cut]"
    (Tx.contains f_post_simp.observed "[post-shape-lgtm] [simplification-cut]");
  (* 5. Legacy fallback: Advance from shape with baseline_items=None still audits Start->current as Major #post-shape with concrete items *)
  let adv_leg =
    Result.get_ok (Red_ink.transition ~artifact_sha256:"a1" ~ts:"2026-12-13T10:01:00Z" s0
      (Red_ink.Cmd_advance {
         owner_quote = "legacy lgtm";
         shape_hash = "h1";
         baseline_items = None;
         baseline_metrics = None;
       })) in
  let fs_leg =
    Warden.run (mk_ev [ mk_quest ~quest:"q-phase" ~nodes:[]
      ~red_ink_events:[ start_ev; adv_leg ]
      ~red_ink_current_items:rework_items () ]) in
  let f_leg = find_rule "red_ink_baseline_rewrite" fs_leg in
  assert_equal Warden.Major f_leg.severity;
  assert_equal ~printer:Fun.id "red-ink:q-phase#post-shape" f_leg.evidence_ref;
  assert_bool "legacy summary lists concrete items"
    (Tx.contains f_leg.summary "orig problem" && Tx.contains f_leg.summary "late problem")

let case_additive_test_only_post_land_split_and_fail_closed _ =
  (* 1. is_test_path acceptance & rejection boundaries *)
  List.iter (fun p -> assert_bool ("expected test path: " ^ p) (Warden.is_test_path p))
    [ "test/test_materials.ml"; "tests/unit.py"; "extensions/bp3/test/fsm.test.ts";
      "pkg/tests/bar.go"; "src/foo_test.go"; "extension.test.mjs"; "test_foo.ml";
      "bar_spec.rb"; "test/warden.sh" ];
  List.iter (fun p -> assert_bool ("expected non-test path: " ^ p) (not (Warden.is_test_path p)))
    [ ""; "src/warden/warden.ml"; "scripts/test_helper.sh"; "test/unit/dune";
      "test/dune-project"; "test/suites.tsv"; "test/fixture.json"; "test/cfg.yaml";
      "test/cfg.yml"; "test/cfg.toml"; "test/pkg.lock"; "test/README.md";
      "foo_test."; ".test.ts" ];
  (* 2. Shared Warden_io.parse_numstat_entries *)
  assert_equal
    (Some [ ("test/test_materials.ml", Some (18, 0)); ("test/img.png", None) ])
    (Warden_io.parse_numstat_entries "18\t0\ttest/test_materials.ml\n-\t-\ttest/img.png\n");
  assert_equal None (Warden_io.parse_numstat_entries "bad line without tabs");
  assert_equal None (Warden_io.parse_numstat_entries "-\t0\ttest/half.bin");
  assert_equal None (Warden_io.parse_numstat_entries "1\t2\t");
  (* 3. Strictly additive test-only commit -> Minor post_land_test_coverage, 0 post_land_bugfix *)
  let to_cf (p, ch) : Warden.commit_file =
    { cf_path = p; cf_status = "M"; cf_mode = "100644"; cf_churn = ch } in
  let mk_plc ?(patch = None) sha subj files =
    { Warden.plc_sha = sha; plc_subject = subj; plc_ts = None;
      plc_files = Option.map (List.map to_cf) files; plc_patch = patch } in
  let c_add_test =
    mk_plc "aaaa11112222" "test: add materials regression"
      (Some [ ("test/test_materials.ml", Some (18, 0)); ("extension.test.mjs", Some (5, 0)) ]) in
  let fs_add = Warden.run (mk_ev [ mk_quest ~post_land:[ c_add_test ] () ]) in
  assert_bool "fires post_land_test_coverage" (has_rule "post_land_test_coverage" fs_add);
  assert_bool "does NOT fire post_land_bugfix" (not (has_rule "post_land_bugfix" fs_add));
  let f_tc = find_rule "post_land_test_coverage" fs_add in
  assert_equal Warden.Minor f_tc.severity;
  assert_equal Warden.Git f_tc.layer;
  assert_equal ~printer:Fun.id "1 commits" f_tc.observed;
  assert_equal ~printer:Fun.id "git:aaaa111" f_tc.evidence_ref;
  (* 3b. Ticket #101: hunk-verified d>0 assertion strengthening (46ef5a2 +4/-1 and multi-file 3df64ce +10/-1/+1/-0) -> Minor post_land_test_coverage *)
  let patch_46ef5a2 =
    "diff --git a/test/test_skill_contracts.ml b/test/test_skill_contracts.ml\n\
     index d675814..dfe19f0 100644\n\
     --- a/test/test_skill_contracts.ml\n\
     +++ b/test/test_skill_contracts.ml\n\
     @@ -195 +195,4 @@ let check_navigation skill text =\n\
     -        \"--topic\";\n\
     +        (if skill = \"tutor\" then\n\
     +           \"be --json sessions search Jacobian --topic ml/karpathy\"\n\
     +         else \"be --json quiz due --topic ml/karpathy\");\n\
     +        \"# literal hash stays code\";\n" in
  let c_46ef5a2 =
    mk_plc ~patch:(Some patch_46ef5a2) "46ef5a2735e6" "test(skills): require exact read examples"
      (Some [ ("test/test_skill_contracts.ml", Some (4, 1)) ]) in
  let patch_3df64ce =
    "diff --git a/extensions/book-eater/test/extension.test.mjs b/extensions/book-eater/test/extension.test.mjs\n\
     index 89141f6..4b6a81e 100644\n\
     --- a/extensions/book-eater/test/extension.test.mjs\n\
     +++ b/extensions/book-eater/test/extension.test.mjs\n\
     @@ -1301,0 +1302 @@ test(\"picker\")\n\
     +  assert.deepEqual(run(\"sessions\",\"search\",\"parentOnly\"), [parent.sessionId]);\n\
     diff --git a/test/test_sessions_lifecycle.ml b/test/test_sessions_lifecycle.ml\n\
     index 537df05..4c4a834 100644\n\
     --- a/test/test_sessions_lifecycle.ml\n\
     +++ b/test/test_sessions_lifecycle.ml\n\
     @@ -178 +178,9 @@ let scoped _ =\n\
     -      assert_equal 2 (List.length (list [ \"--root\"; root ]));\n\
     +      ignore (cli [ \"tree\"; \"focus\"; child ]);\n\
     +      let focus () = cli [ \"tree\"; \"show\" ] |> member \"focus_topic\" |> to_string in\n\
     +      assert_equal child (focus ());\n\
     +      let topics = list [ \"--root\"; root ] |> List.map topic_of |> List.sort String.compare in\n\
     +      assert_equal [ root; child ] topics;\n\
     @@ -188,0 +196 @@ let scoped _ =\n\
     +      assert_equal child (focus ());\n" in
  let c_3df64ce =
    mk_plc ~patch:(Some patch_3df64ce) "3df64ce9b6e1" "test(study): verify scoped origins and parent capture"
      (Some [ ("extensions/book-eater/test/extension.test.mjs", Some (1, 0));
              ("test/test_sessions_lifecycle.ml", Some (10, 1)) ]) in
  (* #107: a local table moves above the test and a new test reuses it. *)
  let nested = "extensions/book-eater/test/extension.test.mjs" in
  let lifted_cases =
    "diff --git a/" ^ nested ^ " b/" ^ nested ^ "\n" ^
    {|@@ -1,0 +2,5 @@
+const sharedCases = [
+  ["a", 1],
+  ["b", 2],
+  ["missed", 3],
+];
@@ -5,6 +10 @@
-  const cases = [
-    ["a", 1],
-    ["b", 2],
-    ["miss", 3],
-  ];
-  for (const [key, n] of cases) {
+  for (const [key, n] of sharedCases) {
|} in
  let new_test =
    {|@@ -14,0 +15,5 @@
+test("after restore", () => {
+  for (const [key, n] of sharedCases) {
+    assert.equal(restore(key), n);
+  }
+});
|} in
  let nested_files = [ (nested, Some (11, 6)) ] in
  let c_lifted = mk_plc ~patch:(Some (lifted_cases ^ new_test)) "ed24906" "test: restore"
      (Some nested_files) in
  let patch_skip_name =
    "diff --git a/test/test_edge.ml b/test/test_edge.ml\n\
     --- a/test/test_edge.ml\n\
     +++ b/test/test_edge.ml\n\
     @@ -10 +10,3 @@\n\
     -  assert_equal 0 (List.length xs);\n\
     +  let test_skip_empty () = assert_equal [] xs in\n\
     +  test_skip_empty ();\n\
     +  assert_equal 0 (List.length xs);\n" in
  let c_skip_name =
    mk_plc ~patch:(Some patch_skip_name) "555566667777" "test: add test_skip_empty helper"
      (Some [ ("test/test_edge.ml", Some (3, 1)) ]) in
  List.iter (fun (label, c) ->
      let fs = Warden.run (mk_ev [ mk_quest ~post_land:[ c ] () ]) in
      assert_bool (label ^ " must fire Minor post_land_test_coverage")
        (has_rule "post_land_test_coverage" fs && (find_rule "post_land_test_coverage" fs).severity = Warden.Minor);
      assert_bool (label ^ " must NOT fire post_land_bugfix")
        (not (has_rule "post_land_bugfix" fs)))
    [ ("46ef5a2 4+/1-", c_46ef5a2);
      ("3df64ce multi-file 10+/1-", c_3df64ce);
      ("ed24906 shared cases", c_lifted);
      ("legitimate test_skip_empty name", c_skip_name) ];
  (* 4. Weakened test line (d > 0 without patch or with weakening/non-expanding patch), mixed prod+test, config/script, 0-add, binary, empty, and None all fail closed to Major post_land_bugfix *)
  let patch_deleted_assert_padded =
    "diff --git a/test/test_materials.ml b/test/test_materials.ml\n\
     --- a/test/test_materials.ml\n\
     +++ b/test/test_materials.ml\n\
     @@ -10 +10,3 @@\n\
     -  assert_equal 4 (List.length rows);\n\
     +  let _ = rows in\n\
     +  let x = 1 in\n\
     +  ignore x;\n" in
  let patch_comment_padded =
    "diff --git a/test/test_materials.ml b/test/test_materials.ml\n\
     --- a/test/test_materials.ml\n\
     +++ b/test/test_materials.ml\n\
     @@ -10 +10,3 @@\n\
     -  assert_equal 4 (List.length rows);\n\
     +  (* comment line 1\n\
     +     comment line 2 *)\n\
     +  // js comment\n" in
  let patch_shorter_assert_swap =
    "diff --git a/test/test_materials.ml b/test/test_materials.ml\n\
     --- a/test/test_materials.ml\n\
     +++ b/test/test_materials.ml\n\
     @@ -10 +10,2 @@\n\
     -  assert_equal [ root; child; leaf ] (sorted_topics rows);\n\
     +  assert_equal 1 1;\n\
     +  let a = 0 in\n" in
  let patch_skip_marker =
    "diff --git a/test/test_materials.ml b/test/test_materials.ml\n\
     --- a/test/test_materials.ml\n\
     +++ b/test/test_materials.ml\n\
     @@ -10 +10,3 @@\n\
     -  assert_equal 1 x;\n\
     +  skip_if true \"later\";\n\
     +  assert_equal 1 x;\n\
     +  assert_equal 2 y;\n" in
  let patch_tautology =
    "diff --git a/test/test_materials.ml b/test/test_materials.ml\n\
     --- a/test/test_materials.ml\n\
     +++ b/test/test_materials.ml\n\
     @@ -10 +10,3 @@\n\
     -  assert_equal 1 x;\n\
     +  assert_bool \"ok\" true;\n\
     +  assert_equal 1 x;\n\
     +  assert_equal 2 y;\n" in
  let patch_1_1_swap =
    "diff --git a/test/test_materials.ml b/test/test_materials.ml\n\
     --- a/test/test_materials.ml\n\
     +++ b/test/test_materials.ml\n\
     @@ -2 +2 @@\n\
     -line2\n\
     +line2_changed\n" in
  let patch_binary =
    "diff --git a/test/test_materials.ml b/test/test_materials.ml\n\
     Binary files a/test/test_materials.ml and b/test/test_materials.ml differ\n" in
  let patch_zero_hunk_file =
    "diff --git a/test/test_a.ml b/test/test_a.ml\n\
     --- a/test/test_a.ml\n\
     +++ b/test/test_a.ml\n\
     @@ -1 +1,2 @@\n\
     -assert_equal 1 x;\n\
     +assert_equal 1 x;\n\
     +assert_equal 2 y;\n\
     diff --git a/test/test_b.ml b/test/test_b.ml\n\
     old mode 100644\n\
     new mode 100755\n" in
  let fail_closed_cases = [
    ("runtime extension", Some [ ("extensions/book-eater/extension.mjs", Some (2, 0)) ], None);
    ("mixed extension", Some (("extensions/book-eater/extension.mjs", Some (1, 0)) :: nested_files),
     Some (lifted_cases ^ new_test));
    ("moved cases without new assertions", Some nested_files, Some (lifted_cases ^ "@@ -14,0 +15 @@\n+log(sharedCases);\n"));
    ("unrelated assertions", Some nested_files, Some (lifted_cases ^ "@@ -14,0 +15 @@\n+assert.equal(other(), 1);\n"));
    ("dropped case with padding", Some nested_files,
     Some (Str.global_replace (Str.regexp_string "missed") "unrelated" lifted_cases ^ new_test));
    ("skip in reused table test", Some nested_files,
     Some (lifted_cases ^ Str.global_replace (Str.regexp_string "test(") "test.skip(" new_test));
    ("weakening elsewhere", Some nested_files,
     Some (lifted_cases ^ new_test ^ "@@ -20 +25 @@\n-assert.equal(x, y);\n+log(x);\n"));
    ("weakened test line no patch", Some [ ("test/test_materials.ml", Some (2, 1)) ], None);
    ("deleted assertion padded with non-asserts", Some [ ("test/test_materials.ml", Some (3, 1)) ], Some patch_deleted_assert_padded);
    ("comment-padded deletion", Some [ ("test/test_materials.ml", Some (3, 1)) ], Some patch_comment_padded);
    ("shorter equal-assertion swap + padding", Some [ ("test/test_materials.ml", Some (2, 1)) ], Some patch_shorter_assert_swap);
    ("skip_if marker added", Some [ ("test/test_materials.ml", Some (3, 1)) ], Some patch_skip_marker);
    ("tautology assert_bool true", Some [ ("test/test_materials.ml", Some (3, 1)) ], Some patch_tautology);
    ("1-for-1 non-expanding edit", Some [ ("test/test_materials.ml", Some (1, 1)) ], Some patch_1_1_swap);
    ("binary patch marker", Some [ ("test/test_materials.ml", Some (3, 1)) ], Some patch_binary);
    ("multi-file with 0-hunk file", Some [ ("test/test_a.ml", Some (2, 1)); ("test/test_b.ml", Some (1, 0)) ], Some patch_zero_hunk_file);
    ("mixed prod+test", Some [ ("src/foo.ml", Some (1, 0)); ("test/test_foo.ml", Some (10, 0)) ], Some patch_46ef5a2);
    ("test config dune", Some [ ("test/unit/dune", Some (3, 0)) ], None);
    ("scripts/ prefix", Some [ ("scripts/test_helper.sh", Some (5, 0)) ], None);
    ("zero additions", Some [ ("test/test_foo.ml", Some (0, 0)) ], None);
    ("binary test file", Some [ ("test/snapshot.png", None) ], None);
    ("empty file list", Some [], None);
    ("missing numstat None", None, None);
  ] in
  List.iter (fun (label, files, patch) ->
      let c = mk_plc ~patch "deadbeef9999" ("test: " ^ label) files in
      let fs = Warden.run (mk_ev [ mk_quest ~post_land:[ c ] () ]) in
      assert_bool (label ^ " must fire Major post_land_bugfix")
        (has_rule "post_land_bugfix" fs && (find_rule "post_land_bugfix" fs).severity = Warden.Major);
      assert_bool (label ^ " must NOT fire post_land_test_coverage")
        (not (has_rule "post_land_test_coverage" fs)))
    fail_closed_cases;
  (* 5. Both additive test-only and real bugfix emit both rules with accurate counts *)
  let c_bug = mk_plc "bbbb22223333" "fix: prod edge" (Some [ ("src/a.ml", Some (3, 1)) ]) in
  let fs_both = Warden.run (mk_ev [ mk_quest ~post_land:[ c_add_test; c_bug ] () ]) in
  assert_equal ~printer:Fun.id "1 commits" (find_rule "post_land_test_coverage" fs_both).observed;
  assert_equal ~printer:Fun.id "1 commits" (find_rule "post_land_bugfix" fs_both).observed;
  (* 6. Ticket #111: comment-only OCaml production edit (including 'a type vars & nested comments) + test probes -> Minor post_land_test_coverage;
        string-literal edit containing (* comment *), unbalanced comment, or code change -> Major post_land_bugfix *)
  assert_equal
    (Warden.ocaml_code_tokens "val map : ('a -> 'b) -> 'a list -> 'b list (* old *)")
    (Warden.ocaml_code_tokens "val map : ('a -> 'b) -> 'a list -> 'b list (* new (* nested *) *)");
  assert_bool "string literal containing (* stays distinct"
    (Warden.ocaml_code_tokens "let s = \"(* old comment *)\""
     <> Warden.ocaml_code_tokens "let s = \"(* new comment *)\"");
  assert_bool "quoted string literal containing (* stays distinct"
    (Warden.ocaml_code_tokens "let s = {|(* old *)|}"
     <> Warden.ocaml_code_tokens "let s = {|(* new *)|}");
  assert_equal None (Warden.ocaml_code_tokens "(* unterminated comment");
  assert_equal None (Warden.ocaml_code_tokens "let x = 1 *)");
  let patch_111_ok =
    "diff --git a/src/evidence.ml b/src/evidence.ml\n\
     --- a/src/evidence.ml\n\
     +++ b/src/evidence.ml\n\
     @@ -12 +12,2 @@\n\
     -let fold (f : 'a -> 'b -> 'a) acc xs = List.fold_left f acc xs (* old *)\n\
     +(* Clarify polymorphic fold invariant (don't mutate acc) *)\n\
     +let fold (f : 'a -> 'b -> 'a) acc xs = List.fold_left f acc xs (* new *)\n\
     diff --git a/test/test_tree_cli.ml b/test/test_tree_cli.ml\n\
     --- a/test/test_tree_cli.ml\n\
     +++ b/test/test_tree_cli.ml\n\
     @@ -40,0 +41,3 @@\n\
     +let case_tree_probe _ =\n\
     +  assert_equal 2 (List.length (run_tree ()));\n\
     +  assert_equal \"root\" (tree_root ())\n" in
  let c_111_ok =
    mk_plc ~patch:(Some patch_111_ok) "111aaaa00001" "test: tree probes + doc comment"
      (Some [ ("src/evidence.ml", Some (2, 1)); ("test/test_tree_cli.ml", Some (3, 0)) ]) in
  let fs_111_ok = Warden.run (mk_ev [ mk_quest ~post_land:[ c_111_ok ] () ]) in
  assert_bool "#111 comment-only OCaml + test fires Minor post_land_test_coverage"
    (has_rule "post_land_test_coverage" fs_111_ok && not (has_rule "post_land_bugfix" fs_111_ok));
  let patch_111_str =
    "diff --git a/src/evidence.ml b/src/evidence.ml\n\
     --- a/src/evidence.ml\n\
     +++ b/src/evidence.ml\n\
     @@ -12 +12 @@\n\
     -let banner = \"(* old comment *)\"\n\
     +let banner = \"(* new comment *)\"\n\
     diff --git a/test/test_tree_cli.ml b/test/test_tree_cli.ml\n\
     --- a/test/test_tree_cli.ml\n\
     +++ b/test/test_tree_cli.ml\n\
     @@ -40,0 +41,2 @@\n\
     +let case_tree_probe _ =\n\
     +  assert_equal 2 (List.length (run_tree ()))\n" in
  let c_111_str =
    mk_plc ~patch:(Some patch_111_str) "111bbbb00002" "fix: change string banner"
      (Some [ ("src/evidence.ml", Some (1, 1)); ("test/test_tree_cli.ml", Some (2, 0)) ]) in
  let fs_111_str = Warden.run (mk_ev [ mk_quest ~post_land:[ c_111_str ] () ]) in
  assert_bool "#111 string-literal edit stays Major post_land_bugfix"
    (has_rule "post_land_bugfix" fs_111_str && not (has_rule "post_land_test_coverage" fs_111_str));
  (* 7. Ticket #112: existing test/test_progress.ml with +16/-2 non-assertion fixture replacements -> Minor post_land_test_coverage;
        dropping/replacing an assertion in hunk 1 even with extra assertions in hunk 2 -> Major post_land_bugfix *)
  let patch_112_ok =
    "diff --git a/test/test_progress.ml b/test/test_progress.ml\n\
     --- a/test/test_progress.ml\n\
     +++ b/test/test_progress.ml\n\
     @@ -8,2 +8,2 @@\n\
     -let mk_fixture name =\n\
     -  { name; score = 1 }\n\
     +let mk_fixture ?(score = 1) name =\n\
     +  { name; score }\n\
     @@ -40,0 +40,14 @@\n\
     +let case_progress_edge_a _ =\n\
     +  let f1 = mk_fixture ~score:3 \"a\" in\n\
     +  assert_equal 3 f1.score;\n\
     +  assert_equal \"a\" f1.name\n\
     +let case_progress_edge_b _ =\n\
     +  let f2 = mk_fixture ~score:5 \"b\" in\n\
     +  assert_equal 5 f2.score;\n\
     +  assert_equal \"b\" f2.name\n\
     +let case_progress_edge_c _ =\n\
     +  let f3 = mk_fixture ~score:7 \"c\" in\n\
     +  assert_equal 7 f3.score;\n\
     +  assert_equal \"c\" f3.name;\n\
     +  let f4 = mk_fixture ~score:9 \"d\" in\n\
     +  assert_equal 9 f4.score\n" in
  let c_112_ok =
    mk_plc ~patch:(Some patch_112_ok) "112aaaa00001" "test(progress): extend fixture + 3 cases"
      (Some [ ("test/test_progress.ml", Some (16, 2)) ]) in
  let fs_112_ok = Warden.run (mk_ev [ mk_quest ~post_land:[ c_112_ok ] () ]) in
  assert_bool "#112 non-assertion OCaml fixture replacement + growth fires Minor post_land_test_coverage"
    (has_rule "post_land_test_coverage" fs_112_ok && not (has_rule "post_land_bugfix" fs_112_ok));
  let patch_112_drop_assert =
    "diff --git a/test/test_progress.ml b/test/test_progress.ml\n\
     --- a/test/test_progress.ml\n\
     +++ b/test/test_progress.ml\n\
     @@ -15 +15 @@\n\
     -  assert_equal 1 (count_done xs);\n\
     +  ignore (count_done xs);\n\
     @@ -40,0 +40,5 @@\n\
     +let case_progress_extra _ =\n\
     +  assert_equal 1 1;\n\
     +  assert_equal 2 2;\n\
     +  assert_equal 3 3;\n\
     +  assert_equal 4 4\n" in
  let c_112_bad =
    mk_plc ~patch:(Some patch_112_drop_assert) "112bbbb00002" "test: drop assertion in hunk 1"
      (Some [ ("test/test_progress.ml", Some (6, 1)) ]) in
  let fs_112_bad = Warden.run (mk_ev [ mk_quest ~post_land:[ c_112_bad ] () ]) in
  assert_bool "#112 dropped assertion in hunk 1 stays Major post_land_bugfix even with extra assertions in hunk 2"
    (has_rule "post_land_bugfix" fs_112_bad && not (has_rule "post_land_test_coverage" fs_112_bad))

let law_additive_test_only_fails_closed =
  let open QCheck2.Gen in
  let path_gen =
    oneof [
      return "test/unit/test_a.ml";
      return "extension.test.mjs";
      return "src/main.ml";
      return "test/suites.tsv";
      return "scripts/check.sh";
    ] in
  let stat_gen = option (pair (int_range 0 20) (int_range 0 5)) in
  let files_gen = option (list_size (int_range 0 4) (pair path_gen stat_gen)) in
  let good_patch =
    "diff --git a/test/unit/test_a.ml b/test/unit/test_a.ml\n\
     --- a/test/unit/test_a.ml\n\
     +++ b/test/unit/test_a.ml\n\
     @@ -5 +5,2 @@\n\
     -assert_equal 1 x;\n\
     +assert_equal 1 x;\n\
     +assert_equal 2 y;\n" in
  let bad_patch =
    "diff --git a/test/unit/test_a.ml b/test/unit/test_a.ml\n\
     --- a/test/unit/test_a.ml\n\
     +++ b/test/unit/test_a.ml\n\
     @@ -5 +5,2 @@\n\
     -assert_equal 1 x;\n\
     +let _ = x;\n\
     +let _ = y;\n" in
  let patch_gen = oneof [ return None; return (Some good_patch); return (Some bad_patch) ] in
  QCheck2.Test.make ~count:250 ~name:"law_additive_test_only_fails_closed" (pair files_gen patch_gen)
    (fun (raw_files, plc_patch) ->
       let to_cf (p, ch) : Warden.commit_file =
         { cf_path = p; cf_status = "M"; cf_mode = "100644"; cf_churn = ch } in
       let plc_files = Option.map (List.map to_cf) raw_files in
       let c = { Warden.plc_sha = "abcdef1234"; plc_subject = "t"; plc_ts = None; plc_files; plc_patch } in
       let expected =
         match raw_files with
         | Some (_ :: _ as fs) ->
             let strictly_add =
               List.for_all
                 (function
                   | (p, Some (a, 0)) -> Warden.is_test_path p && a > 0
                   | _ -> false)
                 fs in
             if strictly_add then true
             else
               let matches_good_patch =
                 match fs with
                 | [ ("test/unit/test_a.ml", Some (a, _)) ] when a > 0 ->
                     plc_patch = Some good_patch
                 | _ -> false in
               matches_good_patch
         | _ -> false in
       Warden.is_additive_test_only_commit c = expected)

(* Ticket #162: parse_raw_and_numstat + additive 100644 inert receipt classification *)
let case_additive_inert_post_land_receipts_and_fail_closed _ =
  let raw_ok = String.concat "\n" [
    ":000000 100644 0000000 1111111 A\treceipts/demo.cast";
    ":000000 100644 0000000 2222222 A\treceipts/batches/6a6e5de-grade/qualification.txt";
    ":000000 100644 0000000 3333333 A\treceipts/batches/6a6e5de-grade/series-hard.jsonl.gz";
    ":000000 100644 0000000 4444444 A\treceipts/batches/6a6e5de-grade/series-hard.sha256";
    "42\t0\treceipts/demo.cast";
    "10\t0\treceipts/batches/6a6e5de-grade/qualification.txt";
    "-\t-\treceipts/batches/6a6e5de-grade/series-hard.jsonl.gz";
    "1\t0\treceipts/batches/6a6e5de-grade/series-hard.sha256";
  ] in
  let parsed = Warden.parse_raw_and_numstat raw_ok in
  assert_bool "parse_raw_and_numstat succeeds on valid --raw + --numstat" (parsed <> None);
  let files = Option.get parsed in
  assert_equal ~printer:string_of_int 4 (List.length files);
  assert_equal None (Warden.parse_raw_and_numstat "10\t0\treceipts/only-numstat.txt\n");
  assert_equal None (Warden.parse_raw_and_numstat ":000000 100644 0000000 1111111 A\ta.txt\n1\t0\tb.txt\n");
  assert_equal None (Warden.parse_raw_and_numstat "garbage");
  let mk_cf ?(status = "A") ?(mode = "100644") ?(churn = Some (5, 0)) path : Warden.commit_file =
    { cf_path = path; cf_status = status; cf_mode = mode; cf_churn = churn } in
  let mk_c ?(ts = None) fs =
    { Warden.plc_sha = "709031c00000"; plc_subject = "chore: stage A receipts";
      plc_ts = ts; plc_files = fs; plc_patch = None } in
  (* Positive 1: Predictor Film Room exact additive Stage A receipt commit -> 0 post_land_bugfix *)
  let fs_pred = Warden.run (mk_ev [ mk_quest ~quest:"2026-12-19-queue-game-reports" ~post_land:[ mk_c (Some files) ] () ]) in
  assert_bool "additive Predictor receipts produce 0 post_land_bugfix" (not (has_rule "post_land_bugfix" fs_pred));
  assert_bool "additive Predictor receipts produce 0 post_land_test_coverage" (not (has_rule "post_land_test_coverage" fs_pred));
  (* Positive 2: Quest-scoped docs/quests/<q>/receipts/... additive commit -> 0 findings *)
  let q_files = [ mk_cf "docs/quests/2026-12-19-queue-game-reports/receipts/demo.cast" ] in
  let fs_qrel = Warden.run (mk_ev [ mk_quest ~quest:"2026-12-19-queue-game-reports" ~post_land:[ mk_c (Some q_files) ] () ]) in
  assert_bool "quest-scoped additive receipt produces 0 post_land_bugfix" (not (has_rule "post_land_bugfix" fs_qrel));
  (* Positive 3: Pre-trailing-human-gate additive inert receipt produces 0 human_gate_fix AND 0 post_land_bugfix *)
  let sec ts = Option.get (Tx.seconds ts) in
  let n_code = clean_node ~node:"n1" ~entries:[
      entry ~ts:"2026-12-19T10:00:00Z" ~to_:"todo" "create";
      entry ~ts:"2026-12-19T10:01:00Z" ~cycle:1 ~to_:"handed_off" ~commit:"1111111" "handoff";
      entry ~ts:"2026-12-19T10:02:00Z" ~cycle:1 ~to_:"landed" ~verdict:"ship" "grade";
    ] () in
  let n_gate = { (clean_node ~node:"g1" ~entries:[
      entry ~ts:"2026-12-19T10:00:00Z" ~to_:"todo" "create";
      entry ~ts:"2026-12-19T10:10:00Z" ~cycle:1 ~to_:"landed" ~decider:"human" ~reason:"ok" "approve";
    ] ()) with ne_kind = "human-gate" } in
  let c_pre_gate = mk_c ~ts:(Some (sec "2026-12-19T10:05:00Z")) (Some files) in
  let fs_gate = Warden.run (mk_ev [ mk_quest ~quest:"2026-12-19-queue-game-reports" ~nodes:[ n_code; n_gate ] ~post_land:[ c_pre_gate ] () ]) in
  assert_bool "pre-gate additive receipt produces 0 human_gate_fix" (not (has_rule "human_gate_fix" fs_gate));
  assert_bool "pre-gate additive receipt produces 0 post_land_bugfix" (not (has_rule "post_land_bugfix" fs_gate));
  (* Fail-closed negatives: replaced/modified M, deleted D, executable 100755, symlink 120000, scripts, governance, other quest, traversal, mixed, None *)
  List.iter (fun (label, fs_opt) ->
      let fs = Warden.run (mk_ev [ mk_quest ~quest:"2026-12-19-queue-game-reports" ~post_land:[ mk_c fs_opt ] () ]) in
      assert_bool ("must fail closed to post_land_bugfix: " ^ label) (has_rule "post_land_bugfix" fs))
    [ ("modified receipt (M)", Some [ mk_cf ~status:"M" "receipts/demo.cast" ]);
      ("deleted receipt (D)", Some [ mk_cf ~status:"D" "receipts/demo.cast" ]);
      ("typechange (T)", Some [ mk_cf ~status:"T" "receipts/demo.cast" ]);
      ("executable 100755", Some [ mk_cf ~mode:"100755" "receipts/demo.cast" ]);
      ("symlink 120000", Some [ mk_cf ~mode:"120000" "receipts/demo.cast" ]);
      ("shell script .sh", Some [ mk_cf "receipts/run.sh" ]);
      ("python script .py", Some [ mk_cf "receipts/check.py" ]);
      ("ocaml code .ml", Some [ mk_cf "receipts/helper.ml" ]);
      ("governance quest.json inside receipts", Some [ mk_cf "receipts/quest.json" ]);
      ("governance feedback.json inside receipts", Some [ mk_cf "receipts/feedback.json" ]);
      ("other quest receipts dir", Some [ mk_cf "docs/quests/other-quest/receipts/demo.cast" ]);
      ("path traversal ..", Some [ mk_cf "receipts/../src/foo.txt" ]);
      ("mixed receipt + runtime file", Some [ mk_cf "receipts/demo.cast"; mk_cf "src/app.ml" ]);
      ("unparseable None", None) ]

let case_map_target_red_ink_plugs_scope_and_attribution _ =
  let start_payload =
    Yojson.Safe.to_string
      (`Assoc [
         ("slices", `List [ `String "shape"; `String "tracks"; `String "plan:child-q1"; `String "settled" ]);
         ("copied_files", `List [ `String "docs/maps/demo-map/map.red-ink.json" ]);
         ("baseline_items", `List [ `String "orig a"; `String "orig b"; `String "orig c" ]);
       ]) in
  let mk_ri seq kind slice payload ts =
    { Red_ink.ev_seq = seq; ev_ts = ts; ev_kind = kind; ev_slice = slice;
      ev_payload_json = payload; ev_artifact_sha256 = "abc" } in
  let events = [
    mk_ri 1 Red_ink.Start "shape" start_payload "2026-12-13T10:00:00Z";
    mk_ri 2 Red_ink.Advance "tracks" {|{"from_slice":"shape","owner_quote":"shape lgtm"}|} "2026-12-13T10:02:00Z";
    mk_ri 3 Red_ink.Back "shape" {|{"from_slice":"tracks","reason":"rethink"}|} "2026-12-13T10:03:00Z";
  ] in
  let turns = [
    { Tx.ht_step = 1; ht_ts = 1797156060.; ht_iso = "2026-12-13T10:01:00Z";
      ht_source = "user_input"; ht_agent_asked = ""; ht_human_said = "shape lgtm"; ht_nearby_edges = [] };
  ] in
  let tr = mk_trace ~node:"(map)" ~cycle:0 ~role:"session" ~run:"pi:map-s1" () in
  let qe =
    mk_quest ~quest:"demo-map" ~target_kind:Red_ink.Map ~nodes:[] ~traces:[ tr ]
      ~red_ink_events:events ~red_ink_current_items:[ "new x"; "new y"; "new z" ]
      ~red_ink_human_turns:turns () in
  let ev = mk_ev ~scope:"map" ~active:[] ~human_turns_count:1 [ qe ] in
  let fs = Warden.run ev in
  assert_bool "map slice thrash fires" (has_rule "red_ink_slice_thrash" fs);
  assert_bool "map baseline rewrite fires" (has_rule "red_ink_baseline_rewrite" fs);
  assert_bool "map verified quote does not fire lgtm_unverified"
    (not (has_rule "red_ink_lgtm_unverified" fs));
  let j = Warden.to_json ev fs in
  assert_equal (`String "map") (Yojson.Safe.Util.member "scope" j);
  assert_equal (`String "demo-map") (Yojson.Safe.Util.member "map" j);
  assert_equal (`List []) (Yojson.Safe.Util.member "quests" j);
  assert_equal (`Int 1) (Yojson.Safe.Util.member "sessions_scanned" j);
  let tbl = Warden.to_table ev [] in
  assert_bool "map table header names map" (Tx.contains tbl "warden (map demo-map): 0 findings, 1 session(s) scanned");
  let hlj = Warden.human_log_to_json ~scope:"map" ~target:"demo-map" ~sessions:[ "map-s1" ] ~interactions:[] ~truncated:false () in
  assert_equal (`String "map") (Yojson.Safe.Util.member "scope" hlj);
  assert_equal (`String "demo-map") (Yojson.Safe.Util.member "map" hlj);
  (* Command attribution recognizes --map, --map=, and bp3 map <verb> <slug> *)
  assert_equal [ "demo-map" ] (Warden.extract_cmd_quest_targets ~include_slash:false "bp3 red-ink start --map demo-map");
  assert_equal [ "demo-map" ] (Warden.extract_cmd_quest_targets ~include_slash:false "bp3 red-ink start --map=demo-map");
  assert_equal [ "demo-map" ] (Warden.extract_cmd_quest_targets ~include_slash:false "bp3 map check --file docs/maps/demo-map/map.red-ink.json demo-map");
  assert_equal [ "demo-map" ] (Warden.extract_cmd_quest_targets ~include_slash:false "bp3 map check --branch draft/x demo-map");
  (* Recursive map child-quest markers stay in-scope via extra_in_scope while unrelated foreign quests still drop *)
  let t_child =
    { Tx.ht_step = 4; ht_ts = 100.; ht_iso = ""; ht_source = "user_input";
      ht_agent_asked = ""; ht_human_said = "child lgtm"; ht_nearby_edges = [] } in
  let t_foreign =
    { Tx.ht_step = 8; ht_ts = 200.; ht_iso = ""; ht_source = "user_input";
      ht_agent_asked = ""; ht_human_said = "foreign lgtm"; ht_nearby_edges = [] } in
  let markers = [
    { Warden.sm_step = 1; sm_quest = "demo-map" };
    { Warden.sm_step = 3; sm_quest = "child-q1" };
    { Warden.sm_step = 9; sm_quest = "unrelated-q" };
  ] in
  let kept =
    Warden.filter_turns_for_quest_in_session ~quest:"demo-map" ~extra_in_scope:[ "child-q1" ]
      ~markers [ t_child; t_foreign ] in
  assert_equal [ 4 ] (List.map (fun (t : Tx.human_turn) -> t.ht_step) kept)

let case_ticket_100_bound_author_steer_steps_pre_induct_foreign_legacy_and_same_second _ =
  let q = "2026-12-13-study-branches-v2" in
  let pi_msg ~id ~ts ~role content =
    Yojson.Safe.to_string
      (`Assoc [
         ("type", `String "message"); ("id", `String id); ("timestamp", `String ts);
         ("message", `Assoc [ ("role", `String role); ("content", content) ]);
       ]) in
  let pi_user ~id ~ts txt = pi_msg ~id ~ts ~role:"user" (`String txt) in
  let pi_cm ~id ~ts ~cid code =
    Yojson.Safe.to_string
      (`Assoc [
         ("type", `String "message"); ("id", `String id); ("timestamp", `String ts);
         ("message", `Assoc [
            ("role", `String "assistant"); ("model", `String "claude-sonnet-4-6");
            ("content", `List [
               `Assoc [ ("type", `String "toolCall"); ("id", `String cid); ("name", `String "codemode");
                        ("arguments", `Assoc [ ("code", `String code) ]) ] ]);
            ("usage", `Assoc [ ("input", `Int 100); ("output", `Int 20);
                               ("cacheRead", `Int 0); ("cacheWrite", `Int 0); ("totalTokens", `Int 120) ]);
          ]);
       ]) in
  let pi_res ~id ~ts ~cid txt =
    Yojson.Safe.to_string
      (`Assoc [
         ("type", `String "message"); ("id", `String id); ("timestamp", `String ts);
         ("message", `Assoc [
            ("role", `String "toolResult"); ("toolCallId", `String cid); ("toolName", `String "codemode");
            ("content", `List [ `Assoc [ ("type", `String "text"); ("text", `String txt) ] ]);
            ("isError", `Bool false);
          ]);
       ]) in
  assert_bool "codemode recognized as shell tool" (Warden.retro_is_shell_tool "codemode");
  (* Noisy hooks.ml registration induct BEFORE red-ink must yield post_planning_induct_ts = None *)
  let noisy_evs : Warden.quest_session_event list = [
    { qse_sid = "s1"; qse_harness = "pi"; qse_phase = "init"; qse_ts = 1000 };
    { qse_sid = "s1"; qse_harness = "pi"; qse_phase = "induct"; qse_ts = 1001 };
    { qse_sid = "s1"; qse_harness = "pi"; qse_phase = "red-ink"; qse_ts = 1005 };
  ] in
  assert_equal None (Warden.post_planning_induct_ts noisy_evs);
  let post_evs = noisy_evs @ [ { qse_sid = "s1"; qse_harness = "pi"; qse_phase = "induct"; qse_ts = 1020 } ] in
  assert_equal (Some 1020.) (Warden.post_planning_induct_ts post_evs);
  (* 1. Full Ticket #100 scenario: registration -> /auto-red-ink -> foreign /quest -> /induct -> true steer -> handoff -> later foreign switch *)
  let sha = "abcdef1234567890abcdef1234567890abcdef12" in
  let tx_lines = [
    {|{"type":"session","id":"pi-t100","timestamp":"2026-12-13T10:00:00.000Z","cwd":"/r"}|};
    pi_user ~id:"u1" ~ts:"2026-12-13T10:00:01.000Z" "kickoff session";
    pi_cm ~id:"a1" ~ts:"2026-12-13T10:00:02.000Z" ~cid:"c1" ("await tools.bash({ command: 'bp3 q c " ^ q ^ "' });");
    pi_res ~id:"r1" ~ts:"2026-12-13T10:00:02.200Z" ~cid:"c1" "{\"ok\":true}";
    pi_user ~id:"u2" ~ts:"2026-12-13T10:00:04.000Z" ("/auto-red-ink " ^ q);
    pi_user ~id:"u3" ~ts:"2026-12-13T10:00:05.000Z" "lgtm tighten slice 2";
    pi_user ~id:"u4" ~ts:"2026-12-13T10:00:06.000Z" "/quest 2026-12-13-unrelated-lifecycle";
    pi_user ~id:"u5" ~ts:"2026-12-13T10:00:07.000Z" "use alpha for unrelated quest";
    pi_user ~id:"u6" ~ts:"2026-12-13T10:00:10.100Z" ("/induct " ^ q);
    pi_cm ~id:"a2" ~ts:"2026-12-13T10:00:10.300Z" ~cid:"c2" ("await tools.bash({ command: 'bp3 harness desk prepare --quest " ^ q ^ "' });");
    pi_res ~id:"r2" ~ts:"2026-12-13T10:00:10.400Z" ~cid:"c2" "{\"ok\":true}";
    pi_user ~id:"u7" ~ts:"2026-12-13T10:00:12.000Z" "stop and check the empty branch edge case";
    pi_cm ~id:"a3" ~ts:"2026-12-13T10:00:15.000Z" ~cid:"c3" ("await tools.bash({ command: 'bp3 q " ^ q ^ " n n1 e handoff --commit " ^ sha ^ "' });");
    pi_res ~id:"r3" ~ts:"2026-12-13T10:00:15.200Z" ~cid:"c3" ("{\"ok\":true,\"quest\":\"" ^ q ^ "\",\"node\":\"n1\",\"state\":\"handed_off\",\"commit\":\"" ^ sha ^ "\"}");
    pi_user ~id:"u8" ~ts:"2026-12-13T10:00:25.000Z" "/quest 2026-12-13-later-other-quest";
  ] in
  let tx_text = String.concat "\n" tx_lines in
  let step_phases = Warden.infer_execution_step_phases tx_text in
  let (markers, _) = Warden.extract_transcript_quest_markers tx_text in
  let turns = Pi_tx.parse_interactions tx_text in
  let ptx = Pi_tx.parse tx_text in
  let t_create = Option.get (Tx.seconds "2026-12-13T10:00:02.000Z") in
  let t_ho = Option.get (Tx.seconds "2026-12-13T10:00:15.000Z") in
  let raw_ws = Pi_tx.assign ptx [ ("n1#1", t_create, t_ho) ] in
  let raw_steps = (List.nth raw_ws 0).w_user_steps in
  (* Pre-bound raw_steps contains pre-induct/foreign/kickoff steps 5,6,7,8,9 AND true steer 12 *)
  assert_equal ~printer:(fun xs -> String.concat "," (List.map string_of_int xs))
    [ 5; 6; 7; 8; 9; 12 ] (List.map fst raw_steps);
  let bounded =
    Warden.bound_author_steer_steps ~quest:q ~induct_floor_ts:None
      ~step_phases ~markers ~turns raw_steps in
  assert_equal ~printer:(fun xs -> String.concat "," (List.map string_of_int xs))
    [ 12 ] (List.map fst bounded);
  let tr : Tx.joined_trace = {
    jt_node = "n1"; jt_cycle = 1; jt_role = "author"; jt_path = "/tmp/pi-t100.jsonl";
    jt_run = "pi:pi-t100"; jt_model = "unknown"; jt_context_end = 1000; jt_turns = 3; jt_tool_errors = 0;
    jt_events = []; jt_user_steps = bounded;
  } in
  let ev = mk_ev [ mk_quest ~quest:q ~nodes:[ clean_node ~node:"n1" () ] ~traces:[ tr ] () ] in
  let fs = Warden.plug_human_steer_session ev in
  assert_equal ~printer:string_of_int 1 (List.length fs);
  assert_equal ~printer:Fun.id "human_steer" (List.hd fs).rule;
  assert_equal ~printer:Fun.id "tx:/tmp/pi-t100.jsonl#step:12" (List.hd fs).evidence_ref;
  (* 2. Companion: identical pre-induct sequence with NO mid-author steer -> 0 findings *)
  let raw_no_steer = List.filter (fun (s, _) -> s <> 12) raw_steps in
  let bounded_none =
    Warden.bound_author_steer_steps ~quest:q ~induct_floor_ts:None
      ~step_phases ~markers ~turns raw_no_steer in
  assert_equal [] bounded_none;
  (* 3. Companion: legacy direct session (no /induct, only e handoff, matching test/warden.sh:73-95) keeps steer *)
  let legacy_text = String.concat "\n" [
    {|{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-20T00:00:00Z","content":"kickoff quest"}|};
    {|{"step_index":11,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-23T10:00:05.600Z","content":"mid-node steer fix"}|};
    {|{"step_index":12,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T10:00:05.700Z","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"./bin/bp3 q 2026-11-23-q1 n na e handoff --commit abc1234 --reason c3\""}}]}|};
  ] in
  let leg_phases = Warden.infer_execution_step_phases legacy_text in
  let (leg_markers, _) = Warden.extract_transcript_quest_markers legacy_text in
  let leg_turns = Agy_tx.parse_interactions legacy_text in
  let t_leg = Option.get (Tx.seconds "2026-11-23T10:00:05.600Z") in
  let leg_bounded =
    Warden.bound_author_steer_steps ~quest:"2026-11-23-q1" ~induct_floor_ts:None
      ~step_phases:leg_phases ~markers:leg_markers ~turns:leg_turns [ (11, t_leg) ] in
  assert_equal [ (11, t_leg) ] leg_bounded;
  (* 4. Companion: same-second /induct kickoff excluded cleanly via step > kickoff_step while same-second steer kept *)
  let same_sec_lines = [
    {|{"type":"session","id":"pi-same","timestamp":"2026-12-13T10:00:00.000Z","cwd":"/r"}|};
    pi_user ~id:"u1" ~ts:"2026-12-13T10:00:01.000Z" "kickoff";
    pi_user ~id:"u2" ~ts:"2026-12-13T10:00:10.100Z" ("/induct " ^ q);
    pi_user ~id:"u3" ~ts:"2026-12-13T10:00:10.600Z" "same-second mid-author steer";
  ] in
  let ss_text = String.concat "\n" same_sec_lines in
  let ss_phases = Warden.infer_execution_step_phases ss_text in
  let (ss_markers, _) = Warden.extract_transcript_quest_markers ss_text in
  let ss_turns = Pi_tx.parse_interactions ss_text in
  let t_ss_kick = Option.get (Tx.seconds "2026-12-13T10:00:10.100Z") in
  let t_ss_steer = Option.get (Tx.seconds "2026-12-13T10:00:10.600Z") in
  let t_ss_floor = Option.get (Tx.seconds "2026-12-13T10:00:10.000Z") in
  let ss_both =
    Warden.bound_author_steer_steps ~quest:q ~induct_floor_ts:(Some t_ss_floor)
      ~step_phases:ss_phases ~markers:ss_markers ~turns:ss_turns
      [ (3, t_ss_kick); (4, t_ss_steer) ] in
  assert_equal [ (4, t_ss_steer) ] ss_both;
  let ss_kick_only =
    Warden.bound_author_steer_steps ~quest:q ~induct_floor_ts:(Some t_ss_floor)
      ~step_phases:ss_phases ~markers:ss_markers ~turns:ss_turns
      [ (3, t_ss_kick) ] in
  assert_equal [] ss_kick_only;
  (* 5. toolResult stdout quoting /induct or /red-ink does NOT inject fake execution phases *)
  let stdout_noise =
    pi_res ~id:"rn" ~ts:"2026-12-13T10:00:03.000Z" ~cid:"cn" "AGENTS.md mentions /induct and /auto-red-ink and e handoff" in
  assert_equal [] (Warden.infer_execution_step_phases stdout_noise);
  (* 6. Multi-node session: a later /induct <quest> + desk prepare for n2 must NOT shadow n1's mid-author steer *)
  let sha_n2 = "1234567890abcdef1234567890abcdef12345678" in
  let multi_node_text = String.concat "\n" [
    {|{"type":"session","id":"pi-multi","timestamp":"2026-12-13T10:00:00.000Z","cwd":"/r"}|};
    pi_user ~id:"u1" ~ts:"2026-12-13T10:00:01.000Z" "start";
    pi_user ~id:"u2" ~ts:"2026-12-13T10:00:02.000Z" ("/induct " ^ q);
    pi_cm ~id:"a1" ~ts:"2026-12-13T10:00:03.000Z" ~cid:"c1" ("await tools.bash({ command: 'bp3 harness desk prepare --quest " ^ q ^ "' });");
    pi_res ~id:"r1" ~ts:"2026-12-13T10:00:03.100Z" ~cid:"c1" "{\"ok\":true}";
    pi_user ~id:"u3" ~ts:"2026-12-13T10:00:05.000Z" "mid-author steer on n1";
    pi_cm ~id:"a2" ~ts:"2026-12-13T10:00:08.000Z" ~cid:"c2" ("await tools.bash({ command: 'bp3 q " ^ q ^ " n n1 e handoff --commit " ^ sha ^ "' });");
    pi_res ~id:"r2" ~ts:"2026-12-13T10:00:08.100Z" ~cid:"c2" ("{\"ok\":true,\"quest\":\"" ^ q ^ "\",\"node\":\"n1\",\"state\":\"handed_off\",\"commit\":\"" ^ sha ^ "\"}");
    pi_user ~id:"u4" ~ts:"2026-12-13T10:00:12.000Z" ("/induct " ^ q ^ " continue n2");
    pi_cm ~id:"a3" ~ts:"2026-12-13T10:00:15.000Z" ~cid:"c3" ("await tools.bash({ command: 'bp3 q " ^ q ^ " n n2 e handoff --commit " ^ sha_n2 ^ "' });");
    pi_res ~id:"r3" ~ts:"2026-12-13T10:00:15.100Z" ~cid:"c3" ("{\"ok\":true,\"quest\":\"" ^ q ^ "\",\"node\":\"n2\",\"state\":\"handed_off\",\"commit\":\"" ^ sha_n2 ^ "\"}");
  ] in
  let mn_phases = Warden.infer_execution_step_phases multi_node_text in
  let (mn_markers, _) = Warden.extract_transcript_quest_markers multi_node_text in
  let mn_turns = Pi_tx.parse_interactions multi_node_text in
  let mn_ptx = Pi_tx.parse multi_node_text in
  let mn_ws =
    Pi_tx.assign mn_ptx [
      ("n1#1", Option.get (Tx.seconds "2026-12-13T10:00:01.000Z"), Option.get (Tx.seconds "2026-12-13T10:00:08.000Z"));
      ("n2#1", Option.get (Tx.seconds "2026-12-13T10:00:10.000Z"), Option.get (Tx.seconds "2026-12-13T10:00:15.000Z"));
    ] in
  let w_n1 = List.nth mn_ws 0 and w_n2 = List.nth mn_ws 1 in
  let n1_max = List.fold_left (fun acc (e : Tx.tool_event) -> max acc e.te_step) 0 w_n1.w_events in
  let n2_max = List.fold_left (fun acc (e : Tx.tool_event) -> max acc e.te_step) 0 w_n2.w_events in
  let n1_bounded =
    Warden.bound_author_steer_steps ~max_step:n1_max ~quest:q ~induct_floor_ts:None
      ~step_phases:mn_phases ~markers:mn_markers ~turns:mn_turns w_n1.w_user_steps in
  let n2_bounded =
    Warden.bound_author_steer_steps ~max_step:n2_max ~quest:q ~induct_floor_ts:None
      ~step_phases:mn_phases ~markers:mn_markers ~turns:mn_turns w_n2.w_user_steps in
  assert_equal ~printer:(fun xs -> String.concat "," (List.map string_of_int xs))
    [ 6 ] (List.map fst n1_bounded);
  assert_equal ~printer:(fun xs -> String.concat "," (List.map string_of_int xs))
    [] (List.map fst n2_bounded)

let case_ticket_118_stacked_ancestor_multi_active_quest _ =
  (* 1. Finished stacked ancestor 3.1 folded into active dependent 3.2 -> 1 unit, 0 findings *)
  let edge_active_succ = {
    Warden.sa_ancestor = "q-3-1";
    sa_successor = Some "q-3-2";
    sa_ancestor_goal_fin = true;
    sa_merged_into_target = false;
    sa_is_git_ancestor = true;
  } in
  assert_equal 1
    (Warden.count_active_units ~stacked_edges:[ edge_active_succ ]
       ~active:[ "q-3-1"; "q-3-2" ] ~parallel_waves:[]);
  assert_equal []
    (Warden.run (mk_ev ~active:[ "q-3-1"; "q-3-2" ] ~stacked_edges:[ edge_active_succ ] [ mk_quest () ]));
  (* 2. Finished stacked ancestor 3.1 merged into target_branch (after 3.2 released) alongside active 4.1 -> 1 unit, 0 findings *)
  let edge_target = {
    Warden.sa_ancestor = "q-3-1";
    sa_successor = None;
    sa_ancestor_goal_fin = true;
    sa_merged_into_target = true;
    sa_is_git_ancestor = false;
  } in
  assert_equal 1
    (Warden.count_active_units ~stacked_edges:[ edge_target ]
       ~active:[ "q-3-1"; "q-4-1" ] ~parallel_waves:[]);
  assert_equal []
    (Warden.run (mk_ev ~active:[ "q-3-1"; "q-4-1" ] ~stacked_edges:[ edge_target ] [ mk_quest () ]));
  (* 3. Merged ancestor 3.1 alongside TWO unrelated active quests 4.1 + 4.2 -> 2 units -> fires multi_active_quest *)
  let fs_two_unrel =
    Warden.run (mk_ev ~active:[ "q-3-1"; "q-4-1"; "q-4-2" ] ~stacked_edges:[ edge_target ] [ mk_quest () ]) in
  assert_bool "two unrelated active quests still fire multi_active_quest"
    (has_rule "multi_active_quest" fs_two_unrel);
  assert_equal ~printer:Fun.id "3 active quests (2 independent units)"
    (find_rule "multi_active_quest" fs_two_unrel).observed;
  (* 4. Unfinished ancestor (sa_ancestor_goal_fin = false) does NOT fold -> fires multi_active_quest *)
  let edge_wip = { edge_active_succ with sa_ancestor_goal_fin = false } in
  assert_equal 2
    (Warden.count_active_units ~stacked_edges:[ edge_wip ]
       ~active:[ "q-3-1"; "q-3-2" ] ~parallel_waves:[]);
  assert_bool "unfinished ancestor still fires multi_active_quest"
    (has_rule "multi_active_quest"
       (Warden.run (mk_ev ~active:[ "q-3-1"; "q-3-2" ] ~stacked_edges:[ edge_wip ] [ mk_quest () ])));
  (* 5. Finished ancestor whose commits are NOT git ancestors of successor or target -> fires multi_active_quest *)
  let edge_disjoint = { edge_active_succ with sa_is_git_ancestor = false } in
  assert_equal 2
    (Warden.count_active_units ~stacked_edges:[ edge_disjoint ]
       ~active:[ "q-3-1"; "q-3-2" ] ~parallel_waves:[]);
  (* 6. Multi-hop chain 3.1 -> 3.2 -> 3.3 collapses to 1 unit *)
  let edge_32_33 = {
    Warden.sa_ancestor = "q-3-2";
    sa_successor = Some "q-3-3";
    sa_ancestor_goal_fin = true;
    sa_merged_into_target = false;
    sa_is_git_ancestor = true;
  } in
  assert_equal 1
    (Warden.count_active_units ~stacked_edges:[ edge_active_succ; edge_32_33 ]
       ~active:[ "q-3-1"; "q-3-2"; "q-3-3" ] ~parallel_waves:[])

let case_ticket_115_red_ink_window_bounds_and_unverified_negative _ =
  let pair_s (a, b) =
    let f = function None -> "None" | Some x -> Printf.sprintf "Some(%.1f)" x in
    f a ^ "," ^ f b in
  let lw_done = { Warden.lw_first_ts = 5000.; lw_last_ts = 5200.; lw_terminal = true } in
  (* Red-Ink-associated session widens lower bound to red_ink_floor while keeping terminal upper bound *)
  assert_equal ~printer:pair_s (Some 2000., Some 5320.)
    (Warden.quest_window_bounds ~red_ink_floor:2000. ~ledger_window:(Some lw_done)
       ~fin_max_ts:None ~session_floor:(Some 400.) ~phase:None ());
  (* Non-Red-Ink session (red_ink_floor omitted) stays strictly at lw_first_ts - pad_s (Ticket #14 isolation) *)
  assert_equal ~printer:pair_s (Some 4880., Some 5320.)
    (Warden.quest_window_bounds ~ledger_window:(Some lw_done)
       ~fin_max_ts:None ~session_floor:(Some 400.) ~phase:None ());
  (* Later red_ink_floor never shrinks base_min *)
  assert_equal ~printer:pair_s (Some 4880., Some 5320.)
    (Warden.quest_window_bounds ~red_ink_floor:6000. ~ledger_window:(Some lw_done)
       ~fin_max_ts:None ~session_floor:(Some 400.) ~phase:None ());
  (* Negative regression: unrelated session containing plain "lgtm" neither matches retro targeting
     nor satisfies plug_red_ink_lgtm_integrity *)
  let unrelated_line =
    {|{"step_index":1,"type":"USER_INPUT","created_at":"2026-12-18T10:00:30Z","content":"lgtm shape"}|} in
  assert_bool "plain lgtm line does not target quest"
    (not (Warden.retro_line_targets_quest "2026-12-18-q-unrel" unrelated_line));
  let start_ev =
    Red_ink.make_start_event ~seq:1 ~scope:"quest" ~slices:(Red_ink.slices_for_quest ())
      ~copied_files:[ "docs/quests/2026-12-18-q-unrel/quest.red-ink.json" ]
      ~baseline_items:[ "a" ] ~shape_hash:"h0" ~session_id:"s-ri"
      ~artifact_sha256:"sha0" ~ts:"2026-12-18T10:00:00Z" () in
  let s0 = Result.get_ok (Red_ink.fold ~target_kind:Red_ink.Quest ~target_slug:"2026-12-18-q-unrel" [ start_ev ]) in
  let adv =
    Result.get_ok
      (Red_ink.transition ~session_id:"s-ri" ~artifact_sha256:"sha1" ~ts:"2026-12-18T10:01:00Z" s0
         (Red_ink.Cmd_advance { owner_quote = "lgtm shape"; shape_hash = "h0"; baseline_items = None; baseline_metrics = None })) in
  let real_turn = {
    Tx.ht_step = 1; ht_ts = Option.get (Tx.seconds "2026-12-18T10:00:05Z");
    ht_iso = "2026-12-18T10:00:05Z"; ht_source = "user_input";
    ht_agent_asked = ""; ht_human_said = "/red-ink 2026-12-18-q-unrel"; ht_nearby_edges = [];
  } in
  let fs =
    Warden.run
      (mk_ev [ mk_quest ~quest:"2026-12-18-q-unrel" ~nodes:[]
                 ~red_ink_events:[ start_ev; adv ] ~red_ink_human_turns:[ real_turn ] () ]) in
  assert_bool "missing associated LGTM still fires red_ink_lgtm_unverified"
    (has_rule "red_ink_lgtm_unverified" fs)

let case_partial_specialist_coverage_and_mechanical_delta_roster _ =
  let spec_raw =
    {|{"version":1,"quest":"q-cov","status":"proposed","title":"Cov","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[
      {"id":"npart","title":"Part","tldr":"Partial 1/2 cycle.","kind":"code","lane":"standard","intent":"i","output":"a.ml","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}},
      {"id":"nmech","title":"Mech","tldr":"Mechanical c2 cycle.","kind":"code","lane":"standard","intent":"i","output":"b.ml","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}},
      {"id":"nleg","title":"Leg","tldr":"Legacy grade-only cycle.","kind":"code","lane":"standard","intent":"i","output":"c.ml","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}
    ]}}|} in
  let spec = Result.get_ok (Quest_spec.parse_string spec_raw) in
  (* 1. Standard node with 1/2 roles measured -> flags coverage_gap naming craft *)
  let n_part = clean_node ~node:"npart" ~lane:(Some "standard")
    ~samples:[
      sample ~node:"npart" ~cycle:1 "grade.wall_s" 50.;
      sample ~node:"npart" ~cycle:1 "grade.roles" 1.;
      sample ~node:"npart" ~cycle:1 "grade.role.correctness" 1.;
      sample ~node:"npart" ~cycle:1 "author.wall_s" 100.;
    ] () in
  (* 2. Standard node: c1 mechanical needs_fix (both roles), c2 correctness-only -> 0 coverage_gap *)
  let n_mech = clean_node ~node:"nmech" ~lane:(Some "standard")
    ~entries:[
      entry ~ts:"2026-12-18T10:00:00Z" ~cycle:1 ~to_:"todo" "create";
      entry ~ts:"2026-12-18T10:05:00Z" ~cycle:1 ~to_:"handed_off" ~commit:"aaaaaaa" "handoff";
      entry ~ts:"2026-12-18T10:06:00Z" ~cycle:2 ~to_:"todo" ~verdict:"needs_fix" ~mechanical:true ~reason:"mech" "grade";
      entry ~ts:"2026-12-18T10:10:00Z" ~cycle:2 ~to_:"handed_off" ~commit:"bbbbbbb" "handoff";
      entry ~ts:"2026-12-18T10:11:00Z" ~cycle:2 ~to_:"landed" ~verdict:"ship" ~reason:"ok" "grade";
    ]
    ~samples:[
      sample ~node:"nmech" ~cycle:1 "grade.wall_s" 50.;
      sample ~node:"nmech" ~cycle:1 "grade.roles" 2.;
      sample ~node:"nmech" ~cycle:1 "grade.role.correctness" 1.;
      sample ~node:"nmech" ~cycle:1 "grade.role.craft" 1.;
      sample ~node:"nmech" ~cycle:1 "author.wall_s" 100.;
      sample ~node:"nmech" ~cycle:2 "grade.wall_s" 30.;
      sample ~node:"nmech" ~cycle:2 "grade.roles" 1.;
      sample ~node:"nmech" ~cycle:2 "grade.role.correctness" 1.;
      sample ~node:"nmech" ~cycle:2 "author.wall_s" 40.;
    ] () in
  (* 3. Legacy grade.*-only cycle with grade.roles = 2 and zero grade.role.* -> 0 coverage_gap *)
  let n_leg = clean_node ~node:"nleg" ~lane:(Some "standard")
    ~samples:[
      sample ~node:"nleg" ~cycle:1 "grade.wall_s" 60.;
      sample ~node:"nleg" ~cycle:1 "grade.roles" 2.;
      sample ~node:"nleg" ~cycle:1 "author.wall_s" 120.;
    ] () in
  let qe = mk_quest ~quest:"q-cov" ~quest_spec:(Some spec) ~nodes:[ n_part; n_mech; n_leg ] () in
  let fs = Warden.run (mk_ev [ qe ]) in
  let cov_fs = List.filter (fun (f : Warden.finding) -> f.rule = "coverage_gap") fs in
  assert_equal ~printer:string_of_int 1 (List.length cov_fs);
  let f = List.hd cov_fs in
  assert_equal ~printer:Fun.id "npart" f.node;
  assert_equal ~printer:string_of_int 1 f.cycle;
  assert_bool "finding names missing craft role" (Tx.contains f.observed "craft");
  assert_bool "finding reports 1/2 roles" (Tx.contains f.observed "1/2");
  (* effective_cycle_roles uses mechanical_delta (1 role) on c2 when grade.roles is absent *)
  let n_mech_no_roles = { n_mech with ne_samples = [] } in
  assert_equal 1
    (Warden.effective_cycle_roles ~graders:Backpack.default_execution_graders qe n_mech_no_roles ~cycle:2);
  assert_equal 2
    (Warden.effective_cycle_roles ~graders:Backpack.default_execution_graders qe n_mech_no_roles ~cycle:1)

(* ---------- In-process Bp3_cli warden / human-log / query orchestration (0 forks) ---------- *)

let rec rm_rf path =
  if Sys.file_exists path then begin
    let is_link =
      try (Unix.lstat path).Unix.st_kind = Unix.S_LNK
      with Unix.Unix_error _ -> false in
    if is_link || not (Sys.is_directory path) then
      (try Unix.unlink path with Unix.Unix_error _ -> ())
    else begin
      (try Unix.chmod path 0o700 with Unix.Unix_error _ -> ());
      Array.iter (fun e -> rm_rf (Filename.concat path e)) (Sys.readdir path);
      (try Unix.rmdir path with Unix.Unix_error _ -> ())
    end
  end

let rec mkdir_p path =
  if path = "" || path = "/" || path = "." then ()
  else if Sys.file_exists path then ()
  else begin
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let write_file path content =
  mkdir_p (Filename.dirname path);
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () -> output_string oc content)

let with_temp_warden_env f =
  let base = Filename.temp_file "bp3-warden-unit-" "" in
  Sys.remove base;
  Unix.mkdir base 0o755;
  let repo = Filename.concat base "repo" in
  let home = Filename.concat base "home" in
  let desks = Filename.concat base "desks" in
  let empty = Filename.concat base "empty" in
  let db = Filename.concat base "bp3.sqlite" in
  mkdir_p (Filename.concat repo ".git/refs/heads");
  mkdir_p (Filename.concat repo "plans");
  mkdir_p (Filename.concat repo "docs/quests");
  mkdir_p home;
  mkdir_p desks;
  mkdir_p empty;
  write_file (Filename.concat repo ".git/HEAD") "ref: refs/heads/master\n";
  write_file (Filename.concat repo "a.txt") "base\n";
  write_file (Filename.concat repo "plans/default.yaml")
    "goal_type: default\nmax_cycles: 10\ngrade:\n  required: true\n";
  let repo_real = Unix.realpath repo in
  let base_env = [
    ("BP3_DB", db);
    ("BP3_ROOT", repo_real);
    ("HOME", home);
    ("BP3_DESKS_DIR", desks);
    ("BP3_HARNESS", "agy");
    ("BP3_MODEL", "gemini-3-pro");
    ("BP3_DECIDER", "");
    ("BP3_SESSION_ID", "");
    ("PI_SESSION_ID", "");
  ] in
  let run ?(extra = []) args =
    Bp3_cli.run_captured ~cwd:repo_real ~env:(extra @ base_env) args in
  let run_json ?(extra = []) ?(want_rc = 0) args =
    match want_rc, args with
    | 0, ("q" :: quest :: "n" :: node :: "e" :: "grade" :: rest) ->
        let rec scan verdict mech rules reason = function
          | [] -> (verdict, mech, rules, reason)
          | "--mechanical" :: tl -> scan verdict true rules reason tl
          | "--verdict" :: v :: tl -> scan v mech rules reason tl
          | "--rule-ids" :: r :: tl ->
              let rs = String.split_on_char ',' r |> List.map String.trim |> List.filter (fun s -> s <> "") in
              scan verdict mech rs reason tl
          | "--reason" :: r :: tl -> scan verdict mech rules r tl
          | _ :: _ :: tl -> scan verdict mech rules reason tl
          | [ _ ] -> (verdict, mech, rules, reason) in
        let verdict, mechanical, rule_ids, reason = scan "ship" false [] "ok" rest in
        Grade_fixture.seed_grade ~db ~repo_root:repo_real ~quest ~node ~verdict ~mechanical
          ~rule_ids ~reason ~harness:"agy" ~model:"gemini-3-pro" ~max_cycles:10 ();
        `Assoc [ ("ok", `Bool true) ]
    | _ ->
        let r = run ~extra args in
        assert_equal ~printer:string_of_int
          ~msg:(Printf.sprintf "cmd=%s out=%s err=%s" (String.concat " " args) r.stdout r.stderr)
          want_rc r.exit_code;
        Yojson.Safe.from_string r.stdout in
  let repo_id () =
    Db.with_db ~path:db (fun conn ->
      match Db.query_rows conn "SELECT repo_id FROM repos LIMIT 1;" [] with
      | row :: _ -> Db.data_to_int row.(0)
      | [] ->
          let r = Repo_store.upsert_in conn ~root_path:repo_real ~mode:"host" ~ts:"2026-11-23T00:00:00Z" () in
          r.Repo_store.repo_id) in
  let exec_sql sql =
    Db.with_db ~path:db (fun conn -> Db.exec_sql conn sql) in
  let seed_handoff ?(ts = "2026-11-23T10:00:00Z") ~quest ~node ~sha () =
    let rid = repo_id () in
    Db.with_db ~path:db (fun conn ->
      match Store_db.get_node_in conn ~repo_id:rid ~quest ~node with
      | None -> assert_failure ("missing node " ^ quest ^ "/" ^ node)
      | Some nrow ->
          let ev : Store_db.new_event = {
            ne_ts = ts; ne_edge = "handoff"; ne_from_st = nrow.n_state; ne_to_st = "handed_off";
            ne_cycle = nrow.n_cycle; ne_commit_sha = Some sha; ne_verdict = None;
            ne_reason = "seed"; ne_harness = "agy"; ne_model = "gemini-3-pro";
            ne_decider = "agent"; ne_bp3_version = Gitx.bp3_version; ne_run_id = "";
            ne_checkpoint = None; ne_extra = [];
          } in
          match Store_db.append_node_event_in conn ~repo_id:rid ~quest ~node
                  ~expect_seq:nrow.n_seq ~next_state:"handed_off" ~next_cycle:nrow.n_cycle
                  ~next_last_commit:sha ~event:ev () with
          | Ok _ -> ()
          | Error _ -> assert_failure "seed_handoff failed") in
  let insert_metric ~quest ~node ~ts ~metric ~value ~unit_ ~cycle ~run_id ~harness ~model =
    let rid = repo_id () in
    Db.with_db ~path:db (fun conn ->
      Db.exec_params conn
        "INSERT INTO metrics (repo_id, quest, node, ts, metric, value_json, unit, cycle, run_id, harness, model) \
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);"
        [ Sqlite3.Data.INT (Int64.of_int rid); Sqlite3.Data.TEXT quest; Sqlite3.Data.TEXT node;
          Sqlite3.Data.TEXT ts; Sqlite3.Data.TEXT metric; Sqlite3.Data.TEXT value;
          Sqlite3.Data.TEXT unit_; Sqlite3.Data.INT (Int64.of_int cycle);
          Sqlite3.Data.TEXT run_id; Sqlite3.Data.TEXT harness; Sqlite3.Data.TEXT model ]) in
  let insert_quest_session ~quest ~sid ~harness ~first_seen ~last_seen ~phases_json =
    let rid = repo_id () in
    Db.with_db ~path:db (fun conn ->
      Db.exec_params conn
        "INSERT INTO quest_sessions (repo_id, quest, session_id, harness, first_seen_at, last_seen_at, phases_json) \
         VALUES (?, ?, ?, ?, ?, ?, ?);"
        [ Sqlite3.Data.INT (Int64.of_int rid); Sqlite3.Data.TEXT quest; Sqlite3.Data.TEXT sid;
          Sqlite3.Data.TEXT harness; Sqlite3.Data.TEXT first_seen; Sqlite3.Data.TEXT last_seen;
          Sqlite3.Data.TEXT phases_json ]) in
  Fun.protect ~finally:(fun () -> rm_rf base) (fun () ->
    f ~base ~repo:repo_real ~empty ~db ~run ~run_json ~exec_sql ~seed_handoff
      ~insert_metric ~insert_quest_session)

let json_findings j =
  Yojson.Safe.Util.(j |> member "findings" |> to_list)

let json_has_finding pred j =
  List.exists pred (json_findings j)

let json_str_mem k j =
  match Yojson.Safe.Util.member k j with `String s -> s | _ -> ""

let json_int_mem k j =
  match Yojson.Safe.Util.member k j with `Int n -> n | _ -> -1

let json_list_strs k j =
  Yojson.Safe.Util.(j |> member k |> to_list |> List.map to_string)

let case_cli_warden_core_filters_and_refusals _ =
  with_temp_warden_env (fun ~base ~repo ~empty ~db:_ ~run ~run_json ~exec_sql ~seed_handoff
      ~insert_metric ~insert_quest_session:_ ->
    let mk_q slug st =
      write_file (Filename.concat repo ("docs/quests/" ^ slug ^ "/quest.json"))
        (Printf.sprintf
           {|{"version":1,"quest":"%s","status":"%s","title":"%s","tldr":"t","bump":"patch","chapters":{"nodes":[]}}|}
           slug st slug) in
    mk_q "2026-11-23-q1" "active";
    mk_q "2026-11-23-q2" "active";
    ignore (run_json [ "q"; "c"; "2026-11-23-q1"; "--type"; "default" ]);
    ignore (run_json [ "q"; "2026-11-23-q1"; "c"; "na" ]);
    ignore (run_json [ "q"; "2026-11-23-q1"; "c"; "nb" ]);
    ignore (run_json [ "q"; "c"; "2026-11-23-q2"; "--type"; "default" ]);
    let sha1 = "1111111111111111111111111111111111111111" in
    let sha2 = "2222222222222222222222222222222222222222" in
    let sha3 = "3333333333333333333333333333333333333333" in
    let sha_nb = "4444444444444444444444444444444444444444" in
    (* c1 minor bounce, c2 vacuous bounce, c3 Layer-2 anomalies + grade inversion *)
    seed_handoff ~ts:"2026-11-23T10:01:00Z" ~quest:"2026-11-23-q1" ~node:"na" ~sha:sha1 ();
    ignore (run_json [ "q"; "2026-11-23-q1"; "n"; "na"; "e"; "grade"; "--verdict"; "needs_fix"; "--reason"; "[minor] rename local variable" ]);
    seed_handoff ~ts:"2026-11-23T10:02:00Z" ~quest:"2026-11-23-q1" ~node:"na" ~sha:sha2 ();
    ignore (run_json [ "q"; "2026-11-23-q1"; "n"; "na"; "e"; "grade"; "--verdict"; "needs_fix"; "--reason"; "[major] test stays green under mutation" ]);
    seed_handoff ~ts:"2026-11-23T10:05:00Z" ~quest:"2026-11-23-q1" ~node:"na" ~sha:sha3 ();
    ignore (run_json [ "q"; "2026-11-23-q1"; "n"; "na"; "e"; "grade"; "--verdict"; "ship"; "--reason"; "clean" ]);
    (* Align deterministic timestamps on ledger_events so transcripts join without sleep *)
    exec_sql "UPDATE ledger_events SET ts='2026-11-23T10:00:00Z' WHERE quest='2026-11-23-q1' AND node='na' AND edge='create';";
    exec_sql "UPDATE ledger_events SET ts='2026-11-23T10:01:30Z' WHERE quest='2026-11-23-q1' AND node='na' AND edge='grade' AND cycle=2;";
    exec_sql "UPDATE ledger_events SET ts='2026-11-23T10:02:30Z' WHERE quest='2026-11-23-q1' AND node='na' AND edge='grade' AND cycle=3;";
    exec_sql "UPDATE ledger_events SET ts='2026-11-23T10:06:00Z' WHERE quest='2026-11-23-q1' AND node='na' AND edge='grade' AND verdict='ship';";
    seed_handoff ~ts:"2026-11-23T10:07:00Z" ~quest:"2026-11-23-q1" ~node:"nb" ~sha:sha_nb ();
    ignore (run_json [ "q"; "2026-11-23-q1"; "n"; "nb"; "e"; "grade"; "--verdict"; "ship"; "--reason"; "clean" ]);
    let agy_dir = Filename.concat base "agy" in
    write_file (Filename.concat agy_dir "conv-author/.system_generated/logs/transcript.jsonl")
      (String.concat "\n" [
        {|{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-20T00:00:00Z","content":"kickoff quest"}|};
        {|{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T10:03:00.100Z","model":"gemini-3-pro","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"dune build\""}}],"input_tokens":10000,"output_tokens":50,"cache_read_tokens":1000}|};
        {|{"step_index":2,"source":"TOOL","type":"GENERIC","status":"ERROR","created_at":"2026-11-23T10:03:00.150Z","content":"Error: Unbound value foo"}|};
        {|{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T10:03:00.200Z","model":"gemini-3-pro","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"dune build\""}}],"input_tokens":10000,"output_tokens":50,"cache_read_tokens":1000}|};
        {|{"step_index":4,"source":"TOOL","type":"GENERIC","status":"ERROR","created_at":"2026-11-23T10:03:00.250Z","content":"Error: Unbound value foo"}|};
        {|{"step_index":5,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T10:03:00.300Z","model":"gemini-3-pro","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"dune build\""}}],"input_tokens":10000,"output_tokens":50,"cache_read_tokens":1000}|};
        {|{"step_index":6,"source":"TOOL","type":"GENERIC","status":"ERROR","created_at":"2026-11-23T10:03:00.350Z","content":"Error: Unbound value foo"}|};
        {|{"step_index":7,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T10:03:00.400Z","model":"gemini-3-pro","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"make check-full\""}}],"input_tokens":20000,"output_tokens":50,"cache_read_tokens":1000}|};
        {|{"step_index":8,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"2026-11-23T10:03:00.450Z","content":"ok"}|};
        {|{"step_index":9,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T10:03:00.500Z","model":"gemini-3-pro","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"make check-full\""}}],"input_tokens":30000,"output_tokens":50,"cache_read_tokens":1000}|};
        {|{"step_index":10,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"2026-11-23T10:03:00.550Z","content":"ok"}|};
        {|{"step_index":11,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-23T10:03:00.600Z","content":"mid-node steer fix"}|};
        {|{"step_index":12,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T10:03:00.700Z","model":"gemini-3-pro","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"./bin/bp3 q 2026-11-23-q1 n na e handoff --commit 3333333 --reason c3\""}}],"input_tokens":510000,"output_tokens":100,"cache_read_tokens":10000}|};
        {|{"step_index":13,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"2026-11-23T10:03:00.750Z","content":"{\"ok\":true,\"state\":\"handed_off\"}"}|};
      ] ^ "\n");
    write_file (Filename.concat agy_dir "conv-grade/.system_generated/logs/transcript.jsonl")
      (String.concat "\n" [
        {|{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-23T10:05:10.100Z","content":"Grade na at 3333333 in quest 2026-11-23-q1, cycle 3."}|};
        {|{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T10:05:10.800Z","model":"gemini-3-pro","tool_calls":[],"input_tokens":10000,"output_tokens":30000,"cache_read_tokens":1000}|};
      ] ^ "\n");
    ignore (run_json [ "q"; "2026-11-23-q1"; "metrics"; "scrape"; "--claude-dir"; empty; "--pi-dir"; empty; "--agy-dir"; agy_dir ]);
    let out = run_json [ "warden"; "2026-11-23-q1"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; agy_dir ] in
    assert_equal "quest" (json_str_mem "scope" out);
    assert_equal (`String "W_NO_REPO_CONFIG")
      Yojson.Safe.Util.(out |> member "warnings" |> index 0 |> member "code");
    assert_bool "sessions_scanned >= 2" (json_int_mem "sessions_scanned" out >= 2);
    List.iter (fun r ->
      assert_bool ("rule " ^ r)
        (json_has_finding (fun f ->
           json_str_mem "rule" f = r
           && String.length (json_str_mem "observed" f) > 0
           && String.length (json_str_mem "threshold" f) > 0
           && String.length (json_str_mem "evidence_ref" f) > 0
           && String.length (json_str_mem "summary" f) > 0) out))
      [ "missing_repo_config"; "multi_active_quest"; "cycle_outlier"; "minor_only_bounce";
        "vacuous_test_bounce"; "grade_inversion"; "coverage_gap";
        "tool_retry_loop"; "full_gate_in_author"; "context_bloat"; "human_steer" ];
    (* --no-sessions & empty dirs & --format table *)
    let nos = run_json [ "warden"; "2026-11-23-q1"; "--no-sessions" ] in
    assert_equal 0 (json_int_mem "sessions_scanned" nos);
    assert_equal 0 Yojson.Safe.Util.(nos |> member "counts" |> member "by_layer" |> member "session" |> to_int);
    let emp = run_json [ "warden"; "2026-11-23-q1"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; empty ] in
    assert_equal 0 (json_int_mem "sessions_scanned" emp);
    let tbl = run [ "warden"; "2026-11-23-q1"; "--no-sessions"; "--format"; "table" ] in
    assert_equal 0 tbl.exit_code;
    assert_bool "table headers" (Tx.contains tbl.stdout "RULE" && Tx.contains tbl.stdout "OBSERVED" && Tx.contains tbl.stdout "cycle_outlier");
    (* feedback.json skip on bare warden vs --all vs explicit vs --last 1 *)
    write_file (Filename.concat repo "docs/quests/2026-11-23-q1/feedback.json")
      {|{"version":1,"quest":"2026-11-23-q1","date":"2026-11-23"}|};
    mk_q "2026-11-23-q3" "landed";
    ignore (run_json [ "q"; "c"; "2026-11-23-q3"; "--type"; "default" ]);
    let bare = run_json [ "warden"; "--no-sessions" ] in
    assert_equal "repo" (json_str_mem "scope" bare);
    assert_bool "bare skips q1, keeps q2 & q3"
      (let qs = json_list_strs "quests" bare in
       (not (List.mem "2026-11-23-q1" qs)) && List.mem "2026-11-23-q2" qs && List.mem "2026-11-23-q3" qs);
    let all = run_json [ "warden"; "--all"; "--no-sessions" ] in
    assert_bool "--all includes q1" (List.mem "2026-11-23-q1" (json_list_strs "quests" all));
    let expl = run_json [ "warden"; "2026-11-23-q1"; "--no-sessions" ] in
    assert_equal [ "2026-11-23-q1" ] (json_list_strs "quests" expl);
    let last1 = run_json [ "warden"; "--last"; "1"; "--no-sessions" ] in
    assert_equal [ "2026-11-23-q3" ] (json_list_strs "quests" last1);
    (* Refusals + -h *)
    let e_flag = run_json ~want_rc:2 [ "warden"; "--bad-flag" ] in
    assert_equal "E_USAGE" (json_str_mem "code" (Yojson.Safe.Util.member "error" e_flag));
    let e_unk = run_json ~want_rc:2 [ "warden"; "no-such-quest" ] in
    assert_equal "E_NOT_FOUND" (json_str_mem "code" (Yojson.Safe.Util.member "error" e_unk));
    let e_both = run_json ~want_rc:2 [ "warden"; "2026-11-23-q1"; "--all" ] in
    assert_equal "E_USAGE" (json_str_mem "code" (Yojson.Safe.Util.member "error" e_both));
    let h = run [ "warden"; "-h" ] in
    assert_equal 0 h.exit_code;
    assert_bool "-h help" (Tx.contains h.stdout "bp3 warden" && Tx.contains h.stdout "--no-sessions");
    (* backpack.json clears missing_repo_config & honors warden.grade_wall_s *)
    ignore (run_json [ "q"; "2026-11-23-q3"; "c"; "nslow" ]);
    seed_handoff ~ts:"2026-11-25T10:00:00Z" ~quest:"2026-11-23-q3" ~node:"nslow" ~sha:sha1 ();
    ignore (run_json [ "q"; "2026-11-23-q3"; "n"; "nslow"; "e"; "grade"; "--verdict"; "ship"; "--reason"; "clean" ]);
    insert_metric ~quest:"2026-11-23-q3" ~node:"nslow" ~ts:"2026-11-25T10:07:30Z"
      ~metric:"grade.wall_s" ~value:"450.0" ~unit_:"s" ~cycle:1 ~run_id:"agy:c1"
      ~harness:"grade-transcripts" ~model:"gemini-3-pro";
    let def_w = run_json [ "warden"; "2026-11-23-q3"; "--no-sessions" ] in
    assert_bool "default 300s flags 450s"
      (json_has_finding (fun f -> json_str_mem "rule" f = "cycle_outlier" && json_str_mem "node" f = "nslow") def_w);
    write_file (Filename.concat repo "backpack.json")
      {|{"version":1,"repo":"warden-fx","lifecycle":"alpha","warden":{"grade_wall_s":600}}|};
    let w600 = run_json [ "warden"; "2026-11-23-q3"; "--no-sessions" ] in
    assert_equal `Null (Yojson.Safe.Util.member "warnings" w600);
    assert_bool "600s clears missing_repo_config and cycle_outlier"
      (not (json_has_finding (fun f -> let r = json_str_mem "rule" f in r = "missing_repo_config" || r = "cycle_outlier") w600));
    write_file (Filename.concat repo "backpack.json")
      {|{"version":1,"repo":"warden-fx","lifecycle":"alpha","warden":{"grade_wall_s":400}}|};
    let w400 = run_json [ "warden"; "2026-11-23-q3"; "--no-sessions" ] in
    assert_bool "400s flags 450s"
      (json_has_finding (fun f -> json_str_mem "rule" f = "cycle_outlier" && json_str_mem "threshold" f = "> 400s grade wall") w400);
    (* planned_gates[] for human-gate + human-actor (Ticket #143) + proposed quest *)
    mk_q "2026-11-26-qgate" "proposed";
    ignore (run_json [ "q"; "c"; "2026-11-26-qgate"; "--type"; "default" ]);
    ignore (run_json [ "q"; "2026-11-26-qgate"; "c"; "av-gate"; "--kind"; "human-gate" ]);
    ignore (run_json ~extra:[ ("BP3_DECIDER", "human") ]
              [ "q"; "2026-11-26-qgate"; "n"; "av-gate"; "e"; "approve"; "--reason"; "AV approved" ]);
    exec_sql "UPDATE quests SET status='landed' WHERE slug IN ('2026-11-23-q1','2026-11-23-q2','2026-11-23-q3');";
    let wg1 = run_json [ "warden"; "2026-11-26-qgate"; "--no-sessions" ] in
    assert_equal 0 (List.length (json_findings wg1));
    assert_equal 1 (List.length Yojson.Safe.Util.(wg1 |> member "planned_gates" |> to_list));
    let wg1_tbl = run [ "warden"; "2026-11-26-qgate"; "--no-sessions"; "--format"; "table" ] in
    assert_bool "(1 planned gate)" (Tx.contains wg1_tbl.stdout "(1 planned gate)");
    ignore (run_json [ "q"; "2026-11-26-qgate"; "c"; "av-actor"; "--kind"; "human-actor" ]);
    ignore (run_json ~extra:[ ("BP3_DECIDER", "human-lgtm-from-llm-session") ]
              [ "q"; "2026-11-26-qgate"; "n"; "av-actor"; "e"; "approve"; "--reason"; "owner LGTM in chat" ]);
    let wg2 = run_json [ "warden"; "2026-11-26-qgate"; "--no-sessions" ] in
    assert_equal 0 (List.length (json_findings wg2));
    let pgs = Yojson.Safe.Util.(wg2 |> member "planned_gates" |> to_list) in
    assert_equal 2 (List.length pgs);
    assert_bool "human-actor decider distinct"
      (List.exists (fun p -> json_str_mem "node" p = "av-actor" && json_str_mem "decider" p = "human-lgtm-from-llm-session") pgs);
    mk_q "2026-11-26-qproposed" "proposed";
    let wprop = run_json [ "warden"; "2026-11-26-qproposed"; "--no-sessions" ] in
    assert_equal [ "2026-11-26-qproposed" ] (json_list_strs "quests" wprop);
    assert_equal 0 (List.length (json_findings wprop)))

let case_cli_warden_human_log_query_and_bleed _ =
  with_temp_warden_env (fun ~base ~repo ~empty ~db:_ ~run ~run_json ~exec_sql ~seed_handoff
      ~insert_metric:_ ~insert_quest_session ->
    write_file (Filename.concat repo "backpack.json")
      {|{"version":1,"repo":"warden-fx","lifecycle":"alpha"}|};
    let mk_q slug st =
      write_file (Filename.concat repo ("docs/quests/" ^ slug ^ "/quest.json"))
        (Printf.sprintf
           {|{"version":1,"quest":"%s","status":"%s","title":"%s","tldr":"t","bump":"patch","chapters":{"nodes":[]}}|}
           slug st slug) in
    mk_q "2026-11-26-qproposed" "proposed";
    let hl_agy = Filename.concat base "hl-agy" in
    let f_ri = Filename.concat hl_agy "conv-redink/.system_generated/logs/transcript.jsonl" in
    let f_ret = Filename.concat hl_agy "conv-retro/.system_generated/logs/transcript.jsonl" in
    write_file f_ri (String.concat "\n" [
      {|{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-27T10:00:05Z","content":"let's red-ink qproposed"}|};
      {|{"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-27T10:00:10Z","model":"gemini-3-pro","tool_calls":[{"name":"ask_question","args":{"questions":"[{\"question\":\"Kill --planned?\"}]"}}],"input_tokens":500,"output_tokens":50,"cache_read_tokens":100}|};
      {|{"step_index":3,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-11-27T10:00:20Z","content":"Created At: 2026-11-27\nCompleted At: 2026-11-27\nA1: Yes kill --planned"}|};
      {|{"step_index":4,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-27T10:05:00Z","content":"now start inducting"}|};
    ] ^ "\n");
    write_file f_ret (String.concat "\n" [
      {|{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-27T11:00:00Z","content":"please inspect docs/quests/2026-11-26-qproposed/QUEST.md"}|};
      {|{"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-27T11:00:05Z","model":"gemini-3-pro","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"dune build\""}}],"input_tokens":500,"output_tokens":20,"cache_read_tokens":0}|};
      {|{"step_index":3,"source":"TOOL","type":"GENERIC","status":"ERROR","created_at":"2026-11-27T11:00:06Z","content":"Error: Unbound value foo"}|};
      {|{"step_index":4,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-27T11:00:07Z","model":"gemini-3-pro","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"dune build\""}}],"input_tokens":500,"output_tokens":20,"cache_read_tokens":0}|};
      {|{"step_index":5,"source":"TOOL","type":"GENERIC","status":"ERROR","created_at":"2026-11-27T11:00:08Z","content":"Error: Unbound value foo"}|};
      {|{"step_index":6,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-27T11:00:09Z","model":"gemini-3-pro","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"dune build\""}}],"input_tokens":500,"output_tokens":20,"cache_read_tokens":0}|};
      {|{"step_index":7,"source":"TOOL","type":"GENERIC","status":"ERROR","created_at":"2026-11-27T11:00:10Z","content":"Error: Unbound value foo"}|};
    ] ^ "\n");
    Unix.utimes f_ri 1795687200. 1795687200.;
    Unix.utimes f_ret 1795690800. 1795690800.;
    let t_ri = int_of_float (Option.get (Tx.seconds "2026-11-27T10:00:00Z")) in
    let t_in = int_of_float (Option.get (Tx.seconds "2026-11-27T10:04:00Z")) in
    insert_quest_session ~quest:"2026-11-26-qproposed" ~sid:"conv-redink" ~harness:"agy"
      ~first_seen:"2026-11-27T10:00:00Z" ~last_seen:"2026-11-27T10:04:00Z"
      ~phases_json:(Printf.sprintf {|[{"phase":"red-ink","ts":%d},{"phase":"induct","ts":%d}]|} t_ri t_in);
    let wf = run_json [ "warden"; "2026-11-26-qproposed"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; hl_agy ] in
    assert_equal 3 (json_int_mem "human_turns_count" wf);
    let hl = run_json [ "warden"; "human-log"; "2026-11-26-qproposed"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; hl_agy ] in
    assert_equal 2 (List.length (json_list_strs "sessions" hl));
    let ints = Yojson.Safe.Util.(hl |> member "interactions" |> to_list) in
    assert_equal 4 (List.length ints);
    assert_bool "ask_question + induct"
      (List.exists (fun i -> json_str_mem "source" i = "ask_question" && json_str_mem "phase" i = "red-ink") ints
       && List.exists (fun i -> json_str_mem "phase" i = "induct" && json_str_mem "human_said" i = "now start inducting") ints);
    let hl_ri = run_json [ "warden"; "human-log"; "2026-11-26-qproposed"; "--phase"; "red-ink"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; hl_agy ] in
    assert_equal 2 (List.length Yojson.Safe.Util.(hl_ri |> member "interactions" |> to_list));
    let hl_lim = run_json [ "warden"; "human-log"; "2026-11-26-qproposed"; "--limit"; "1"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; hl_agy ] in
    assert_equal (`Bool true) (Yojson.Safe.Util.member "truncated" hl_lim);
    let tbl_hl = run [ "warden"; "human-log"; "2026-11-26-qproposed"; "--limit"; "1"; "--format"; "table"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; hl_agy ] in
    assert_bool "hl table" (Tx.contains tbl_hl.stdout "HUMAN SAID" && Tx.contains tbl_hl.stdout "truncated");
    let lat = run_json [ "warden"; "human-log"; "--session"; "latest"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; hl_agy ] in
    assert_equal "conv-retro" (json_str_mem "session_id" lat);
    let ws = run_json [ "warden"; "--session"; "latest"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; hl_agy ] in
    assert_bool "session retry loop no steer"
      (json_has_finding (fun f -> json_str_mem "rule" f = "tool_retry_loop") ws
       && not (json_has_finding (fun f -> json_str_mem "rule" f = "human_steer") ws));
    let q_res = run_json [ "warden"; "query"; "conv-redink"; "--around"; "3"; "--window"; "1"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; hl_agy ] in
    assert_equal 3 (List.length Yojson.Safe.Util.(q_res |> member "steps" |> to_list));
    let q_tbl = run [ "warden"; "query"; "latest"; "--around"; "1"; "--window"; "1"; "--format"; "table"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; hl_agy ] in
    assert_bool "query table" (Tx.contains q_tbl.stdout "conv-retro" && Tx.contains q_tbl.stdout "#1 [user]");
    (* Refusals *)
    ignore (run_json ~want_rc:2 [ "warden"; "query"; "latest" ]);
    ignore (run_json ~want_rc:2 [ "warden"; "human-log"; "2026-11-26-qproposed"; "--session"; "latest" ]);
    ignore (run_json ~want_rc:2 [ "warden"; "human-log"; "2026-11-26-qproposed"; "--phase"; "bogus" ]);
    let q_nf = run_json ~want_rc:2 [ "warden"; "query"; "no-such-session"; "--around"; "1"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; hl_agy ] in
    assert_equal "E_NOT_FOUND" (json_str_mem "code" (Yojson.Safe.Util.member "error" q_nf));
    (* Section 12: pre-quest chatter excluded *)
    let mq_agy = Filename.concat base "mq-agy" in
    write_file (Filename.concat mq_agy "conv-multi/.system_generated/logs/transcript.jsonl") (String.concat "\n" [
      {|{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-27T08:00:00Z","content":"<USER_REQUEST>\nearlier unrelated quest\n</USER_REQUEST>"}|};
      {|{"step_index":2,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-27T11:00:00Z","content":"<USER_REQUEST>\n/compact\n</USER_REQUEST>"}|};
      {|{"step_index":3,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-27T11:01:00Z","content":"<USER_REQUEST>\ninspect docs/quests/2026-11-26-qproposed/QUEST.md\n</USER_REQUEST>"}|};
    ] ^ "\n");
    let mq = run_json [ "warden"; "human-log"; "2026-11-26-qproposed"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; mq_agy ] in
    assert_equal 1 (List.length Yojson.Safe.Util.(mq |> member "interactions" |> to_list));
    (* Section 13 + 14: cap starvation + --after-step + bystander non-bleed *)
    mk_q "2026-11-29-qmulti" "landed";
    ignore (run_json [ "q"; "c"; "2026-11-29-qmulti"; "--type"; "default" ]);
    ignore (run_json [ "q"; "2026-11-29-qmulti"; "c"; "nm" ]);
    seed_handoff ~ts:"2026-11-29T12:00:00Z" ~quest:"2026-11-29-qmulti" ~node:"nm" ~sha:"5555555555555555555555555555555555555555" ();
    ignore (run_json [ "q"; "2026-11-29-qmulti"; "n"; "nm"; "e"; "grade"; "--verdict"; "ship"; "--reason"; "clean" ]);
    exec_sql "UPDATE ledger_events SET ts='2026-11-29T12:00:00Z' WHERE quest='2026-11-29-qmulti';";
    exec_sql "UPDATE quests SET status='landed' WHERE slug='2026-11-29-qmulti';";
    let cap_agy = Filename.concat base "cap-agy" in
    let old_lines = List.init 205 (fun i ->
      let idx = i + 1 in
      let msg = if idx = 5 then "plan docs/quests/2026-11-29-qmulti/QUEST.md later" else Printf.sprintf "earlier quest turn %d" idx in
      Printf.sprintf
        {|{"step_index":%d,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-20T01:%02d:%02dZ","content":"<USER_REQUEST>\n%s\n</USER_REQUEST>"}|}
        idx ((idx - 1) / 60) ((idx - 1) mod 60) msg) in
    let cur_lines = [
      {|{"step_index":4100,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-29T12:00:10Z","content":"<USER_REQUEST>\nqmulti turn one\n</USER_REQUEST>"}|};
      {|{"step_index":4120,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-29T12:00:20Z","content":"<USER_REQUEST>\nqmulti turn two\n</USER_REQUEST>"}|};
      {|{"step_index":4150,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-29T12:00:30Z","content":"<USER_REQUEST>\nqmulti turn three\n</USER_REQUEST>"}|};
      {|{"step_index":5001,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2030-01-01T00:00:00Z","content":"<USER_REQUEST>\nlater quest 5 turn 1\n</USER_REQUEST>"}|};
      {|{"step_index":5002,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2030-01-01T00:01:00Z","content":"<USER_REQUEST>\nlater quest 5 turn 2\n</USER_REQUEST>"}|};
    ] in
    write_file (Filename.concat cap_agy "conv-cap/.system_generated/logs/transcript.jsonl")
      (String.concat "\n" (old_lines @ cur_lines) ^ "\n");
    write_file (Filename.concat cap_agy "conv-parallel-bystander/.system_generated/logs/transcript.jsonl")
      (String.concat "\n" [
        {|{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-29T12:00:10Z","content":"<USER_REQUEST>\nwork on unrelated fast-statusline quest\n</USER_REQUEST>"}|};
        {|{"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-29T12:00:15Z","tool_calls":[{"name":"read_file","args":{"Path":"\"docs/quests/2026-11-29-qmulti/QUEST.md\""}}]}|};
        {|{"step_index":3,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"2026-11-29T12:00:20Z","content":"git log: docs/quests/2026-11-29-qmulti/QUEST.md bp3 q 2026-11-29-qmulti r"}|};
      ] ^ "\n");
    let t_qm = int_of_float (Option.get (Tx.seconds "2026-11-29T12:00:00Z")) in
    insert_quest_session ~quest:"2026-11-29-qmulti" ~sid:"conv-cap" ~harness:"agy"
      ~first_seen:"2026-11-29T12:00:00Z" ~last_seen:"2026-11-29T12:00:30Z"
      ~phases_json:(Printf.sprintf {|[{"phase":"induct","ts":%d}]|} t_qm);
    let cap = run_json [ "warden"; "human-log"; "2026-11-29-qmulti"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; cap_agy ] in
    let steps_of j = Yojson.Safe.Util.(j |> member "interactions" |> to_list |> List.map (fun x -> x |> member "step" |> to_int)) in
    assert_equal [ 4100; 4120; 4150 ] (steps_of cap);
    assert_bool "bystander excluded" (not (List.mem "conv-parallel-bystander" (json_list_strs "sessions" cap)));
    let page = run_json [ "warden"; "human-log"; "2026-11-29-qmulti"; "--after-step"; "4100"; "--limit"; "1"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; cap_agy ] in
    assert_equal [ 4120 ] (steps_of page);
    let page_tbl = run [ "warden"; "human-log"; "2026-11-29-qmulti"; "--after-step"; "4100"; "--limit"; "1"; "--format"; "table"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; cap_agy ] in
    assert_bool "--after-step hint" (Tx.contains page_tbl.stdout "--after-step 4120");
    let spage = run_json [ "warden"; "human-log"; "--session"; "conv-cap"; "--after-step"; "204"; "--limit"; "10"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; cap_agy ] in
    assert_equal [ 205; 4100; 4120; 4150; 5001; 5002 ] (steps_of spage);
    ignore (run_json ~want_rc:2 [ "warden"; "human-log"; "2026-11-29-qmulti"; "--after-step"; "-1" ]);
    (* Section 15: scratchpad gotchas read-only *)
    ignore (run_json [ "q"; "2026-11-26-qproposed"; "scratchpad"; "add"; "--node"; "n1"; "--kind"; "gotcha"; "--key"; "mac-sym"; "--refs"; "src/quest/hooks.ml"; "--body"; "use canon_path_deep" ]);
    ignore (run_json [ "q"; "2026-11-26-qproposed"; "scratchpad"; "add"; "--kind"; "gotcha"; "--key"; "old-g"; "--body"; "fixed" ]);
    ignore (run_json [ "q"; "2026-11-26-qproposed"; "scratchpad"; "resolve"; "--key"; "old-g"; "--reason"; "fixed" ]);
    ignore (run_json [ "q"; "2026-11-26-qproposed"; "scratchpad"; "add"; "--kind"; "fact"; "--body"; "info" ]);
    let wsp = run_json [ "warden"; "2026-11-26-qproposed"; "--no-sessions" ] in
    assert_equal 0 (List.length (json_findings wsp));
    assert_equal 1 (List.length Yojson.Safe.Util.(wsp |> member "scratchpad_gotchas" |> to_list));
    let wsp_tbl = run [ "warden"; "2026-11-26-qproposed"; "--no-sessions"; "--format"; "table" ] in
    assert_bool "(1 open gotcha)" (Tx.contains wsp_tbl.stdout "(1 open gotcha)");
    ignore (run_json [ "q"; "2026-11-26-qproposed"; "scratchpad"; "resolve"; "--key"; "mac-sym"; "--reason"; "settled" ]);
    let wsp2 = run_json [ "warden"; "2026-11-26-qproposed"; "--no-sessions" ] in
    assert_equal 0 (List.length Yojson.Safe.Util.(wsp2 |> member "scratchpad_gotchas" |> to_list));
    assert_bool "no legacy scratchpad jsonl" (not (Sys.file_exists (Filename.concat repo ".git/bp3/scratchpad/2026-11-26-qproposed.jsonl")));
    (* Section 20 (#49): secret redaction in JSON and table *)
    let sec_agy = Filename.concat base "sec-agy" in
    write_file (Filename.concat sec_agy "conv-sec-49/.system_generated/logs/transcript.jsonl")
      {|{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-01T10:00:00Z","content":"<USER_REQUEST>\nUse https://discord.com/api/v10/webhooks/123456789/SecretTokenValue999 and ghp_1234567890abcdefghij123456\n</USER_REQUEST>"}
|};
    let sec_j = run_json [ "warden"; "human-log"; "--session"; "conv-sec-49"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; sec_agy ] in
    let said = json_str_mem "human_said" (List.hd Yojson.Safe.Util.(sec_j |> member "interactions" |> to_list)) in
    assert_bool "webhook redacted" (Tx.contains said "https://discord.com/api/webhooks/[REDACTED]");
    assert_bool "secret scrubbed" (not (Tx.contains said "SecretTokenValue999") && not (Tx.contains said "ghp_1234567890abcdefghij123456"));
    let sec_t = run [ "warden"; "human-log"; "--session"; "conv-sec-49"; "--format"; "table"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; sec_agy ] in
    assert_bool "table scrubbed" (Tx.contains sec_t.stdout "discord.com/api/webhooks/[REDACTED]" && not (Tx.contains sec_t.stdout "SecretTokenValue999"));
    (* Section 22 (#79): cold Pi grader/pass sessions excluded *)
    let pi_sub = Filename.concat base "pi-sub" in
    let f_hum = Filename.concat pi_sub "2026-12-12T10-00-00Z_human-sess-1.jsonl" in
    let f_grd = Filename.concat pi_sub "2026-12-12T10-05-00Z_cold-grade-1.jsonl" in
    let f_pas = Filename.concat pi_sub "2026-12-12T10-06-00Z_cold-pass-1.jsonl" in
    write_file f_hum (String.concat "\n" [
      {|{"type":"session","version":3,"id":"human-sess-1","timestamp":"2026-12-12T10:00:00Z","cwd":"/tmp"}|};
      {|{"type":"message","id":"m1","timestamp":"2026-12-12T10:00:02Z","message":{"role":"user","content":[{"type":"text","text":"/induct 2026-11-26-qproposed"}]}}|};
      {|{"type":"message","id":"m2","timestamp":"2026-12-12T10:00:04Z","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"text","text":"ok"}],"usage":{"input":10,"output":5,"cacheRead":0,"cacheWrite":0,"totalTokens":15}}}|};
    ] ^ "\n");
    write_file f_grd (String.concat "\n" [
      {|{"type":"session","version":3,"id":"cold-grade-1","timestamp":"2026-12-12T10:05:00Z","cwd":"/tmp"}|};
      {|{"type":"message","id":"m1","timestamp":"2026-12-12T10:05:01Z","message":{"role":"user","content":[{"type":"text","text":"Grade n1 [correctness] at abc1234 (full SHA abc1234567890) in quest 2026-11-26-qproposed, cycle 1.\nBrief file: /tmp/brief.md"}]}}|};
      {|{"type":"message","id":"m2","timestamp":"2026-12-12T10:05:02Z","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"text","text":"VERDICT: ship"}],"usage":{"input":10,"output":5,"cacheRead":0,"cacheWrite":0,"totalTokens":15}}}|};
    ] ^ "\n");
    write_file f_pas (String.concat "\n" [
      {|{"type":"session","version":3,"id":"cold-pass-1","timestamp":"2026-12-12T10:06:00Z","cwd":"/tmp"}|};
      {|{"type":"message","id":"m1","timestamp":"2026-12-12T10:06:01Z","message":{"role":"user","content":[{"type":"text","text":"Pass quest/exit [red-chair] (quest 2026-11-26-qproposed)\nRead brief."}]}}|};
      {|{"type":"message","id":"m2","timestamp":"2026-12-12T10:06:02Z","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"text","text":"ok"}],"usage":{"input":10,"output":5,"cacheRead":0,"cacheWrite":0,"totalTokens":15}}}|};
    ] ^ "\n");
    Unix.utimes f_hum 1797069600. 1797069600.;
    Unix.utimes f_grd 1797069900. 1797069900.;
    Unix.utimes f_pas 1797069960. 1797069960.;
    let hl_lat = run_json [ "warden"; "human-log"; "--session"; "latest"; "--dir"; empty; "--pi-dir"; pi_sub; "--agy-dir"; empty ] in
    assert_equal "human-sess-1" (json_str_mem "session_id" hl_lat);
    let hl_cold = run_json [ "warden"; "human-log"; "--session"; "cold-grade-1"; "--dir"; empty; "--pi-dir"; pi_sub; "--agy-dir"; empty ] in
    assert_equal [] (json_list_strs "sessions" hl_cold);
    let w_cold = run_json [ "warden"; "--session"; "cold-grade-1"; "--dir"; empty; "--pi-dir"; pi_sub; "--agy-dir"; empty ] in
    assert_equal 0 (json_int_mem "human_turns_count" w_cold))

let case_cli_warden_chapters_red_ink_and_maps _ =
  with_temp_warden_env (fun ~base ~repo ~empty ~db:_ ~run ~run_json ~exec_sql ~seed_handoff
      ~insert_metric ~insert_quest_session ->
    write_file (Filename.concat repo "backpack.json")
      {|{"version":1,"repo":"warden-fx","lifecycle":"alpha","warden":{"grade_wall_s":400}}|};
    (* Section 16: JSON-only discovery, retro phases, bp3 q d lw_terminal, Warden chapters *)
    write_file (Filename.concat repo "docs/quests/2026-12-02-jprop/quest.json")
      {|{"version":1,"quest":"2026-12-02-jprop","status":"proposed","title":"JP","tldr":"t","bump":"patch","chapters":{"nodes":[]}}|};
    let jri = Filename.concat base "jri-agy" in
    write_file (Filename.concat jri "c1/.system_generated/logs/transcript.jsonl")
      {|{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-02T10:00:00Z","content":"review docs/quests/2026-12-02-jprop/quest.red-ink.json"}
|};
    write_file (Filename.concat jri "c2/.system_generated/logs/transcript.jsonl")
      {|{"step_index":2,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-02T10:01:00Z","content":"diff docs/quests/2026-12-02-jprop/quest.2b-reviewed.json"}
|};
    write_file (Filename.concat jri "c3/.system_generated/logs/transcript.jsonl")
      {|{"step_index":3,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-02T10:02:00Z","content":"inspect docs/quests/2026-12-02-jprop/feedback.json"}
|};
    let jhl = run_json [ "warden"; "human-log"; "2026-12-02-jprop"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; jri ] in
    assert_equal [ "red-ink"; "red-ink"; "fin" ]
      (List.map (json_str_mem "phase") Yojson.Safe.Util.(jhl |> member "interactions" |> to_list));
    (* Status-immutable canceled quest sets lw_terminal=true *)
    write_file (Filename.concat repo "docs/quests/2026-12-02-jcancel/quest.json")
      {|{"version":1,"quest":"2026-12-02-jcancel","status":"proposed","title":"JC","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"node-jc1","title":"JC1","kind":"code","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    ignore (run_json [ "q"; "c"; "2026-12-02-jcancel"; "--file"; "docs/quests/2026-12-02-jcancel/quest.json" ]);
    ignore (run_json [ "q"; "d"; "2026-12-02-jcancel"; "--reason"; "canceled" ]);
    exec_sql "UPDATE ledger_events SET ts='2026-12-02T12:00:00Z' WHERE quest='2026-12-02-jcancel';";
    let jcan = Filename.concat base "jcan-agy" in
    write_file (Filename.concat jcan "conv-jcan/.system_generated/logs/transcript.jsonl")
      (String.concat "\n" [
        {|{"step_index":10,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-02T12:00:05Z","content":"cancel docs/quests/2026-12-02-jcancel/quest.json"}|};
        {|{"step_index":11,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2030-01-01T00:00:00Z","content":"unrelated future turn after cancel"}|};
      ] ^ "\n");
    insert_quest_session ~quest:"2026-12-02-jcancel" ~sid:"conv-jcan" ~harness:"agy"
      ~first_seen:"2026-12-02T12:00:00Z" ~last_seen:"2026-12-02T12:00:10Z"
      ~phases_json:{|[{"phase":"induct","ts":1796212800}]|};
    let jcan_hl = run_json [ "warden"; "human-log"; "2026-12-02-jcancel"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; jcan ] in
    assert_equal [ 10 ]
      (List.map (json_int_mem "step") Yojson.Safe.Util.(jcan_hl |> member "interactions" |> to_list));
    (* Warden chapters: design_followup_unlanded, open_questions_survived, grade_rule_ids, feedback_rollup *)
    write_file (Filename.concat repo "docs/quests/2026-12-02-jfollow/quest.json")
      {|{"version":1,"quest":"2026-12-02-jfollow","status":"active","title":"Followup","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"red_chair":{"findings":[{"id":"RC-9","rule_id":"r1","layer":"llm","severity":"major","claim":"Need followup","evidence":"src/a.ml","disposition":"followup_node","resolution":"node-missing"}],"open_questions":[{"question":"Left open?","owner":"owner"}]},"nodes":[{"id":"node-j1","title":"J1","kind":"code","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    ignore (run_json [ "q"; "c"; "2026-12-02-jfollow"; "--file"; "docs/quests/2026-12-02-jfollow/quest.json" ]);
    seed_handoff ~ts:"2026-12-02T10:00:00Z" ~quest:"2026-12-02-jfollow" ~node:"node-j1" ~sha:"1111111111111111111111111111111111111111" ();
    ignore (run_json [ "q"; "2026-12-02-jfollow"; "n"; "node-j1"; "e"; "grade"; "--verdict"; "ship"; "--rule-ids"; "constraints-signoff"; "--reason"; "ok" ]);
    write_file (Filename.concat repo "docs/quests/2026-12-02-jfollow/feedback.json")
      {|{"rule_ids":["constraints-signoff"],"findings":[{"rule_id":"cycle_outlier"}]}|};
    let jf = run_json [ "warden"; "2026-12-02-jfollow"; "--no-sessions" ] in
    assert_bool "followup + open_questions"
      (json_has_finding (fun f -> json_str_mem "rule" f = "design_followup_unlanded") jf
       && json_has_finding (fun f -> json_str_mem "rule" f = "open_questions_survived") jf);
    assert_equal (`Int 1) Yojson.Safe.Util.(jf |> member "grade_rule_ids" |> member "constraints-signoff");
    assert_bool "feedback_rollup"
      (List.exists (fun r -> json_str_mem "rule_id" r = "cycle_outlier") Yojson.Safe.Util.(jf |> member "feedback_rollup" |> to_list));
    exec_sql "UPDATE quests SET status='landed' WHERE slug='2026-12-02-jfollow';";
    (* Section 17: grade.active_s vs stalled grade.wall_s *)
    write_file (Filename.concat repo "docs/quests/2026-11-29-qact/quest.json")
      {|{"version":1,"quest":"2026-11-29-qact","status":"landed","title":"qact","tldr":"t","bump":"minor","chapters":{"nodes":[]}}|};
    ignore (run_json [ "q"; "c"; "2026-11-29-qact"; "--type"; "default" ]);
    ignore (run_json [ "q"; "2026-11-29-qact"; "c"; "nstall" ]);
    ignore (run_json [ "q"; "2026-11-29-qact"; "c"; "nslowact" ]);
    List.iter (fun nd ->
      seed_handoff ~ts:"2026-11-29T10:00:00Z" ~quest:"2026-11-29-qact" ~node:nd ~sha:"1111111111111111111111111111111111111111" ();
      ignore (run_json [ "q"; "2026-11-29-qact"; "n"; nd; "e"; "grade"; "--verdict"; "ship"; "--reason"; "clean" ]))
      [ "nstall"; "nslowact" ];
    let pm nd m v r = insert_metric ~quest:"2026-11-29-qact" ~node:nd ~ts:"2026-11-29T10:00:00Z"
        ~metric:m ~value:v ~unit_:"s" ~cycle:1 ~run_id:r ~harness:"grade-transcripts" ~model:"gemini-4-flash" in
    pm "nstall" "grade.wall_s" "1312.0" "agy:c1";
    pm "nstall" "grade.active_s" "95.0" "agy:c1";
    pm "nstall" "author.wall_s" "623.0" "agy:a1";
    pm "nstall" "author.active_s" "540.0" "agy:a1";
    pm "nslowact" "grade.wall_s" "450.0" "agy:c2";
    pm "nslowact" "grade.active_s" "420.0" "agy:c2";
    pm "nslowact" "author.wall_s" "500.0" "agy:a2";
    pm "nslowact" "author.active_s" "480.0" "agy:a2";
    let wact = run_json [ "warden"; "2026-11-29-qact"; "--no-sessions" ] in
    assert_bool "nstall clean, nslowact active outlier"
      (not (json_has_finding (fun f -> json_str_mem "node" f = "nstall") wact)
       && json_has_finding (fun f -> json_str_mem "rule" f = "cycle_outlier" && json_str_mem "observed" f = "420s grade active") wact);
    exec_sql "UPDATE quests SET status='landed' WHERE slug='2026-11-29-qact';";
    (* Section 18 (Ticket #36): red-ink Layer 1 & Layer 2 + AskUserQuestion TOOL_RESULT *)
    write_file (Filename.concat repo "docs/quests/2026-12-06-qri/quest.json")
      {|{"version":1,"quest":"2026-12-06-qri","status":"proposed","date":"2026-12-06","title":"RI","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"baseline problem one","goal":"baseline goal one","success_picture":["baseline sp1","baseline sp2"]},"scope":{"in":["baseline in1","baseline in2"],"out":["baseline out1"]},"nodes":[{"id":"node-ri-1","title":"RI1","tldr":"Exercise red-ink.","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    let ri_env = [ ("BP3_SESSION_ID", "conv-ri-draft") ] in
    ignore (run_json ~extra:ri_env [ "red-ink"; "start"; "--quest"; "2026-12-06-qri" ]);
    ignore (run_json ~extra:ri_env [ "red-ink"; "tick"; "2026-12-06-qri" ]);
    ignore (run_json ~extra:ri_env [ "red-ink"; "advance"; "2026-12-06-qri"; "--owner-quote"; "yes shape approved" ]);
    ignore (run_json ~extra:ri_env [ "red-ink"; "advance"; "2026-12-06-qri"; "--owner-quote"; "fabricated lgtm quote" ]);
    ignore (run_json ~extra:ri_env [ "red-ink"; "back"; "2026-12-06-qri"; "--to"; "shape"; "--reason"; "reframe" ]);
    write_file (Filename.concat repo "docs/quests/2026-12-06-qri/quest.red-ink.json")
      {|{"version":1,"quest":"2026-12-06-qri","status":"proposed","date":"2026-12-06","title":"RI","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"completely rewritten problem","goal":"completely rewritten goal","success_picture":["rewritten sp1","rewritten sp2"]},"scope":{"in":["rewritten in1","rewritten in2"],"out":["baseline out1"]},"nodes":[{"id":"node-ri-1","title":"RI1","tldr":"Exercise red-ink.","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    exec_sql "UPDATE red_ink_events SET ts='2026-12-06T10:00:00Z' WHERE target_slug='2026-12-06-qri';";
    let ri_agy = Filename.concat base "ri-agy" in
    write_file (Filename.concat ri_agy "conv-ri-draft/.system_generated/logs/transcript.jsonl") (String.concat "\n" [
      {|{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-06T10:00:05Z","content":"<USER_REQUEST>\n/red-ink 2026-12-06-qri on /tmp/bp3-desks/bp3-abc/drafts/red-ink-2026-12-06-qri\n</USER_REQUEST>"}|};
      {|{"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-06T10:00:10Z","model":"gemini-3-pro","tool_calls":[{"name":"AskUserQuestion","args":{"questions":[{"question":"Approve shape?"}]}}],"input_tokens":400,"output_tokens":30,"cache_read_tokens":0}|};
      {|{"step_index":3,"source":"TOOL","type":"TOOL_RESULT","status":"DONE","created_at":"2026-12-06T10:00:15Z","content":"Created At: 2026-12-06\nCompleted At: 2026-12-06\nA1: Yes shape approved!"}|};
      {|{"step_index":4,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-06T10:00:20Z","content":"output question 1"}|};
    ] ^ "\n");
    let ri_hl = run_json [ "warden"; "human-log"; "--session"; "conv-ri-draft"; "--phase"; "red-ink"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; ri_agy ] in
    assert_equal 3 (List.length Yojson.Safe.Util.(ri_hl |> member "interactions" |> to_list));
    let ri_l1 = run_json [ "warden"; "2026-12-06-qri"; "--no-sessions" ] in
    assert_bool "L1 thrash + rewrite"
      (json_has_finding (fun f -> json_str_mem "rule" f = "red_ink_slice_thrash") ri_l1
       && json_has_finding (fun f -> json_str_mem "rule" f = "red_ink_baseline_rewrite" && json_str_mem "severity" f = "major") ri_l1);
    let ri_l2 = run_json [ "warden"; "2026-12-06-qri"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; ri_agy ] in
    assert_bool "L2 forged output LGTM caught"
      (json_has_finding (fun f -> json_str_mem "rule" f = "red_ink_lgtm_unverified" && json_str_mem "evidence_ref" f = "red-ink:2026-12-06-qri#output") ri_l2);
    (* Section 19 (Ticket #37(1)): shared multi-quest session with transcript_full.jsonl *)
    write_file (Filename.concat repo "docs/quests/2026-12-04-qalpha/quest.json")
      {|{"version":1,"quest":"2026-12-04-qalpha","status":"proposed","date":"2026-12-04","title":"A","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","success_picture":["s"]},"scope":{"in":["i"],"out":["o"]},"nodes":[{"id":"node-a-1","title":"A1","tldr":"t","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    write_file (Filename.concat repo "docs/quests/2026-12-05-qbeta/quest.json")
      {|{"version":1,"quest":"2026-12-05-qbeta","status":"proposed","date":"2026-12-05","title":"B","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","success_picture":["s"]},"scope":{"in":["i"],"out":["o"]},"nodes":[{"id":"node-b-1","title":"B1","tldr":"t","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    let bleed_env = [ ("BP3_SESSION_ID", "conv-c48968f5") ] in
    ignore (run_json ~extra:bleed_env [ "red-ink"; "start"; "--quest"; "2026-12-04-qalpha" ]);
    ignore (run_json ~extra:bleed_env [ "red-ink"; "tick"; "2026-12-04-qalpha" ]);
    ignore (run_json ~extra:bleed_env [ "red-ink"; "advance"; "2026-12-04-qalpha"; "--owner-quote"; "alpha shape ok" ]);
    ignore (run_json ~extra:bleed_env [ "red-ink"; "finish"; "2026-12-04-qalpha"; "--cancel" ]);
    exec_sql "UPDATE red_ink_events SET ts='2026-12-04T09:50:00Z' WHERE target_slug='2026-12-04-qalpha';";
    ignore (run_json [ "q"; "c"; "2026-12-04-qalpha"; "--file"; "docs/quests/2026-12-04-qalpha/quest.json" ]);
    seed_handoff ~ts:"2026-12-04T10:00:10Z" ~quest:"2026-12-04-qalpha" ~node:"node-a-1" ~sha:"1111111111111111111111111111111111111111" ();
    ignore (run_json [ "q"; "2026-12-04-qalpha"; "n"; "node-a-1"; "e"; "grade"; "--verdict"; "ship"; "--reason"; "clean" ]);
    exec_sql "UPDATE ledger_events SET ts='2026-12-04T10:00:00Z' WHERE quest='2026-12-04-qalpha';";
    let t_ind = int_of_float (Option.get (Tx.seconds "2026-12-04T10:00:00Z")) in
    let t_q2 = int_of_float (Option.get (Tx.seconds "2026-12-04T10:05:00Z")) in
    let t_fin = int_of_float (Option.get (Tx.seconds "2026-12-04T10:10:00Z")) in
    insert_quest_session ~quest:"2026-12-04-qalpha" ~sid:"conv-c48968f5" ~harness:"agy"
      ~first_seen:"2026-12-04T10:00:00Z" ~last_seen:"2026-12-04T10:10:00Z"
      ~phases_json:(Printf.sprintf {|[{"phase":"induct","ts":%d},{"phase":"fin","ts":%d}]|} t_ind t_fin);
    insert_quest_session ~quest:"2026-12-05-qbeta" ~sid:"conv-c48968f5" ~harness:"agy"
      ~first_seen:"2026-12-04T10:05:00Z" ~last_seen:"2026-12-04T10:06:00Z"
      ~phases_json:(Printf.sprintf {|[{"phase":"red-ink","ts":%d}]|} t_q2);
    let bleed_agy = Filename.concat base "bleed-agy" in
    let mk_bleed full = String.concat "\n" [
      {|{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-04T09:50:00Z","content":"<USER_REQUEST>\n/red-ink 2026-12-04-qalpha\n</USER_REQUEST>"}|};
      {|{"step_index":2,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-04T09:50:15Z","content":"<USER_REQUEST>\nalpha shape ok\n</USER_REQUEST>"}|};
      {|{"step_index":10,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-04T10:00:00Z","content":"<USER_REQUEST>\n/induct 2026-12-04-qalpha\n</USER_REQUEST>"}|};
      {|{"step_index":20,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-04T10:00:30Z","content":"<USER_REQUEST>\nalpha induct looks good\n</USER_REQUEST>"}|};
      {|{"step_index":764,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-04T10:05:00Z","content":"<USER_REQUEST>\nlet's red-ink beta now\n</USER_REQUEST>"}|};
      (if full then {|{"step_index":765,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T10:05:05Z","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bp3 red-ink start --quest 2026-12-05-qbeta\""}}]}|}
       else {|{"step_index":765,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T10:05:05Z","truncated_fields":["tool_calls"],"tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bp3 red-ink ...\""}}]}|});
      {|{"step_index":770,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-04T10:05:20Z","content":"<USER_REQUEST>\nbeta turn 2\n</USER_REQUEST>"}|};
      {|{"step_index":852,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-04T10:05:40Z","content":"<USER_REQUEST>\nbeta turn 3\n</USER_REQUEST>"}|};
      {|{"step_index":860,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-04T10:10:00Z","content":"<USER_REQUEST>\n/warden 2026-12-04-qalpha\n</USER_REQUEST>"}|};
    ] ^ "\n" in
    write_file (Filename.concat bleed_agy "conv-c48968f5/.system_generated/logs/transcript.jsonl") (mk_bleed false);
    write_file (Filename.concat bleed_agy "conv-c48968f5/.system_generated/logs/transcript_full.jsonl") (mk_bleed true);
    let qa_hl = run_json [ "warden"; "human-log"; "2026-12-04-qalpha"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; bleed_agy ] in
    assert_equal [ 1; 2; 10; 20; 860 ]
      (List.map (json_int_mem "step") Yojson.Safe.Util.(qa_hl |> member "interactions" |> to_list));
    let qb_hl = run_json [ "warden"; "human-log"; "2026-12-05-qbeta"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; bleed_agy ] in
    assert_equal [ 764; 770; 852 ]
      (List.map (json_int_mem "step") Yojson.Safe.Util.(qb_hl |> member "interactions" |> to_list));
    (* Section 21 (Ticket #43): chmod 000 W_TRANSCRIPT_UNREADABLE *)
    let unrd = Filename.concat base "unreadable-agy" in
    mkdir_p unrd;
    Unix.chmod unrd 0o000;
    Fun.protect ~finally:(fun () -> try Unix.chmod unrd 0o700 with Unix.Unix_error _ -> ()) (fun () ->
      let check_warn j =
        let ws = Yojson.Safe.Util.(j |> member "warnings" |> to_list) in
        assert_bool "W_TRANSCRIPT_UNREADABLE"
          (List.exists (fun w -> json_str_mem "code" w = "W_TRANSCRIPT_UNREADABLE" && json_str_mem "dir" w = unrd) ws) in
      check_warn (run_json [ "warden"; "2026-12-04-qalpha"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; unrd ]);
      let utbl = run [ "warden"; "2026-12-04-qalpha"; "--format"; "table"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; unrd ] in
      assert_bool "table warning" (Tx.contains utbl.stdout "warning: W_TRANSCRIPT_UNREADABLE");
      check_warn (run_json [ "warden"; "human-log"; "2026-12-04-qalpha"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; unrd ]);
      let uses = run_json ~want_rc:2 [ "warden"; "--session"; "latest"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; unrd ] in
      assert_equal "E_NOT_FOUND" (json_str_mem "code" (Yojson.Safe.Util.member "error" uses));
      let unos = run_json [ "warden"; "2026-12-04-qalpha"; "--no-sessions"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; unrd ] in
      assert_equal `Null (Yojson.Safe.Util.member "warnings" unos));
    let ueno = run_json [ "warden"; "2026-12-04-qalpha"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; Filename.concat base "no-such-agy" ] in
    assert_equal `Null (Yojson.Safe.Util.member "warnings" ueno);
    (* Section 23 (#47+#48): simplifier cut + mid-walk /auto-red-ink across compact *)
    write_file (Filename.concat repo "docs/quests/2026-12-11-qsimp/quest.json")
      {|{"version":1,"quest":"2026-12-11-qsimp","status":"proposed","date":"2026-12-11","title":"Simp","tldr":"t","bump":"minor","lifecycle":"alpha","chapters":{"shape":{"problem":"Build 6-dim DuckDB factory with parquet","goal":"Analyze trades with DuckDB Parquet --emit-desk","success_picture":["DuckDB rollup","Parquet export"]},"scope":{"in":["duckdb ingest","parquet export","emit desk"],"out":["gui"]},"contract":{"inputs":["--emit-desk","--out","--db"],"outputs":["parquet table","rollup json"],"error_codes":["E_DUCKDB","E_PARQUET","E_EMIT","E_BAD_SQL"]},"nodes":[{"id":"node-s-1","title":"S1","tldr":"Trade viewer core.","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    let se = [ ("BP3_SESSION_ID", "conv-simp-compact") ] in
    ignore (run_json ~extra:se [ "red-ink"; "start"; "--quest"; "2026-12-11-qsimp" ]);
    ignore (run_json ~extra:se [ "red-ink"; "advance"; "2026-12-11-qsimp"; "--owner-quote"; "shape ok initially" ]);
    ignore (run_json ~extra:se [ "red-ink"; "back"; "2026-12-11-qsimp"; "--to"; "shape"; "--reason"; "cut duckdb" ]);
    write_file (Filename.concat repo "docs/quests/2026-12-11-qsimp/quest.red-ink.json")
      {|{"version":1,"quest":"2026-12-11-qsimp","status":"proposed","date":"2026-12-11","title":"Simp","tldr":"t","bump":"minor","lifecycle":"alpha","chapters":{"shape":{"problem":"Read-only SQLite viewer","goal":"Inspect trades from SQLite","success_picture":["SQLite view"]},"scope":{"in":["sqlite rollup"],"out":["gui","duckdb","parquet","--emit-desk","--out"]},"contract":{"inputs":["--db"],"outputs":["rollup json"],"error_codes":["E_BAD_SQL"]},"decisions":[{"topic":"simplifier","before":"duckdb","after":"sqlite","owner_words":"cut it","date":"2026-12-11"}],"nodes":[{"id":"node-s-1","title":"S1","tldr":"Trade viewer core.","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    ignore (run_json ~extra:se [ "red-ink"; "advance"; "2026-12-11-qsimp"; "--owner-quote"; "lgtm shrunk shape" ]);
    ignore (run_json ~extra:se [ "red-ink"; "advance"; "2026-12-11-qsimp"; "--owner-quote"; "lgtm output" ]);
    let deleg = "can we auto red ink the rest? this should be straightforward" in
    for _ = 1 to 8 do
      ignore (run_json ~extra:se [ "red-ink"; "advance"; "2026-12-11-qsimp"; "--owner-quote"; deleg ])
    done;
    for seq_idx = 1 to 13 do
      let s = seq_idx * 10 in
      let ts_i = Printf.sprintf "2026-12-11T09:%02d:%02dZ" (45 + s / 60) (s mod 60) in
      exec_sql (Printf.sprintf "UPDATE red_ink_events SET ts='%s' WHERE target_slug='2026-12-11-qsimp' AND seq=%d;" ts_i seq_idx)
    done;
    let t_simp_base = int_of_float (Option.get (Tx.seconds "2026-12-11T10:00:00Z")) in
    insert_quest_session ~quest:"2026-12-11-qsimp" ~sid:"conv-simp-compact" ~harness:"agy"
      ~first_seen:"2026-12-11T10:00:00Z" ~last_seen:"2026-12-11T10:00:30Z"
      ~phases_json:(Printf.sprintf {|[{"phase":"induct","ts":%d}]|} t_simp_base);
    let simp_agy = Filename.concat base "simp-agy" in
    write_file (Filename.concat simp_agy "conv-simp-compact/.system_generated/logs/transcript.jsonl") (String.concat "\n" [
      {|{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-11T09:45:15Z","content":"<USER_REQUEST>\nshape ok initially\n</USER_REQUEST>"}|};
      {|{"step_index":2,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-11T09:45:35Z","content":"<USER_REQUEST>\nlgtm shrunk shape\n</USER_REQUEST>"}|};
      {|{"step_index":3,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-11T09:45:45Z","content":"<USER_REQUEST>\nlgtm output\n</USER_REQUEST>"}|};
      {|{"step_index":4,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-11T09:45:55Z","content":"<USER_REQUEST>\ncan we auto red ink the rest? this should be straightforward\n</USER_REQUEST>"}|};
      {|{"step_index":5,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-11T09:59:00Z","content":"<USER_REQUEST>\n/compact\n</USER_REQUEST>"}|};
      {|{"step_index":6,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-11T10:00:00Z","content":"<USER_REQUEST>\n/induct-yolo 2026-12-11-qsimp\n</USER_REQUEST>"}|};
    ] ^ "\n");
    let wsimp = run_json [ "warden"; "2026-12-11-qsimp"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; simp_agy ] in
    assert_bool "simplification-cut minor + verified delegation"
      (json_has_finding (fun f -> json_str_mem "rule" f = "red_ink_baseline_rewrite" && json_str_mem "severity" f = "minor" && Tx.contains (json_str_mem "observed" f) "[simplification-cut]") wsimp
       && json_has_finding (fun f -> json_str_mem "rule" f = "red_ink_slice_thrash" && json_str_mem "severity" f = "minor") wsimp
       && not (json_has_finding (fun f -> json_str_mem "rule" f = "red_ink_lgtm_unverified") wsimp));
    (* Section 24 (Ticket #92): pre- vs post-Shape-LGTM split *)
    write_file (Filename.concat repo "docs/quests/2026-12-13-qphase/quest.json")
      {|{"version":1,"quest":"2026-12-13-qphase","status":"proposed","date":"2026-12-13","title":"PS","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"orig problem","goal":"orig goal","success_picture":["orig sp1","orig sp2"]},"scope":{"in":["orig in1","orig in2"],"out":["shared out"]},"nodes":[{"id":"node-ph-1","title":"PH1","tldr":"t","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    ignore (run_json [ "red-ink"; "start"; "--quest"; "2026-12-13-qphase" ]);
    write_file (Filename.concat repo "docs/quests/2026-12-13-qphase/quest.red-ink.json")
      {|{"version":1,"quest":"2026-12-13-qphase","status":"proposed","date":"2026-12-13","title":"PS","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"shaped problem","goal":"shaped goal","success_picture":["shaped sp1","shaped sp2"]},"scope":{"in":["shaped in1","shaped in2"],"out":["shared out"]},"nodes":[{"id":"node-ph-1","title":"PH1","tldr":"t","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    ignore (run_json [ "red-ink"; "advance"; "2026-12-13-qphase"; "--owner-quote"; "shape lgtm" ]);
    let wph1 = run_json [ "warden"; "2026-12-13-qphase"; "--no-sessions" ] in
    assert_bool "pre-shape Minor only"
      (json_has_finding (fun f -> json_str_mem "rule" f = "red_ink_baseline_rewrite" && json_str_mem "severity" f = "minor" && json_str_mem "evidence_ref" f = "red-ink:2026-12-13-qphase#shape") wph1
       && not (json_has_finding (fun f -> json_str_mem "rule" f = "red_ink_baseline_rewrite" && json_str_mem "severity" f = "major") wph1));
    write_file (Filename.concat repo "docs/quests/2026-12-13-qphase/quest.red-ink.json")
      {|{"version":1,"quest":"2026-12-13-qphase","status":"proposed","date":"2026-12-13","title":"PS","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"late problem","goal":"late goal","success_picture":["late sp1","late sp2"]},"scope":{"in":["late in1","late in2"],"out":["shared out"]},"nodes":[{"id":"node-ph-1","title":"PH1","tldr":"t","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    let wph2 = run_json [ "warden"; "2026-12-13-qphase"; "--no-sessions" ] in
    assert_bool "post-shape Major fires"
      (json_has_finding (fun f -> json_str_mem "rule" f = "red_ink_baseline_rewrite" && json_str_mem "severity" f = "major" && json_str_mem "evidence_ref" f = "red-ink:2026-12-13-qphase#post-shape") wph2);
    (* Section 26 (Ticket #96): warden <map>, statusline discovery, E_CONFLICT *)
    write_file (Filename.concat repo "docs/quests/child-q1/quest.json")
      {|{"version":1,"quest":"child-q1","status":"proposed","date":"2026-12-13","title":"C1","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","success_picture":["s"]},"scope":{"in":["i"],"out":["o"]},"nodes":[{"id":"node-c-1","title":"C1","tldr":"t","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    write_file (Filename.concat repo "docs/maps/pred-term/map.json")
      {|{"version":1,"id":"pred-term","title":"PT","tldr":"t","context":"c","status":"proposed","tracks":[{"id":"core","title":"Core"}],"quests":[{"slug":"child-q1","track":"core","summary":"C1","depends_on":[],"owns":["src/c1/**"]}]}|} ;
    let me = [ ("BP3_SESSION_ID", "map-s1") ] in
    ignore (run_json ~extra:me [ "red-ink"; "start"; "--map"; "pred-term" ]);
    ignore (run_json ~extra:me [ "red-ink"; "advance"; "pred-term"; "--owner-quote"; "shape lgtm" ]);
    ignore (run_json ~extra:me [ "red-ink"; "advance"; "pred-term"; "--owner-quote"; "child q1 plan lgtm" ]);
    ignore (run_json ~extra:me [ "red-ink"; "back"; "pred-term"; "--to"; "shape"; "--reason"; "rethink" ]);
    List.iter (fun (seq_idx, ts_i) ->
      exec_sql (Printf.sprintf "UPDATE red_ink_events SET ts='%s' WHERE target_slug='pred-term' AND seq=%d;" ts_i seq_idx))
      [ (1, "2026-12-13T10:00:00Z"); (2, "2026-12-13T10:00:10Z"); (3, "2026-12-13T10:00:20Z"); (4, "2026-12-13T10:00:30Z") ];
    let pi_map = Filename.concat base "pi_map" in
    write_file (Filename.concat pi_map "map-s1.jsonl") (String.concat "\n" [
      {|{"type":"session","id":"map-s1","timestamp":"2026-12-13T10:00:00Z"}|};
      {|{"type":"message","timestamp":"2026-12-13T10:00:05Z","message":{"role":"user","content":[{"type":"text","text":"bp3 red-ink start --map pred-term shape lgtm"}]}}|};
      {|{"type":"message","timestamp":"2026-12-13T10:00:10Z","message":{"role":"assistant","content":[{"type":"toolCall","name":"edit_file","arguments":{"Path":"docs/quests/child-q1/quest.red-ink.json"}}]}}|} ;
      {|{"type":"message","timestamp":"2026-12-13T10:00:15Z","message":{"role":"user","content":[{"type":"text","text":"child q1 plan lgtm"}]}}|};
    ] ^ "\n");
    let wmap = run_json [ "warden"; "pred-term"; "--dir"; empty; "--pi-dir"; pi_map; "--agy-dir"; empty ] in
    assert_equal "map" (json_str_mem "scope" wmap);
    assert_equal "pred-term" (json_str_mem "map" wmap);
    assert_bool "map thrash, verified lgtm"
      (json_has_finding (fun f -> json_str_mem "rule" f = "red_ink_slice_thrash") wmap
       && not (json_has_finding (fun f -> json_str_mem "rule" f = "red_ink_lgtm_unverified") wmap));
    write_file (Filename.concat repo "docs/maps/pred-sts/map.json")
      {|{"version":1,"id":"pred-sts","title":"S","tldr":"t","context":"c","status":"proposed","tracks":[{"id":"c","title":"C"}],"quests":[]}|};
    write_file (Filename.concat repo ".git/bp3/session-to-statusline/sts-map-s2.json")
      {|{"session_id":"sts-map-s2","target_kind":"map","quest":null,"map":"pred-sts","mode":"red-ink","desk":null,"red_ink_path":"docs/maps/pred-sts/map.red-ink.json","updated_ts":1797156999}|};
    write_file (Filename.concat pi_map "sts-map-s2.jsonl") (String.concat "\n" [
      {|{"type":"session","id":"sts-map-s2","timestamp":"2026-12-13T10:00:00Z"}|};
      {|{"type":"message","timestamp":"2026-12-13T10:00:05Z","message":{"role":"user","content":[{"type":"text","text":"statusline map looks great"}]}}|};
    ] ^ "\n");
    let hlsts = run_json [ "warden"; "human-log"; "pred-sts"; "--phase"; "red-ink"; "--dir"; empty; "--pi-dir"; pi_map; "--agy-dir"; empty ] in
    assert_bool "statusline map discovered" (List.mem "sts-map-s2" (json_list_strs "sessions" hlsts));
    write_file (Filename.concat repo "docs/quests/collide-slug/quest.json")
      {|{"version":1,"quest":"collide-slug","status":"proposed","title":"Q","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[]}}|};
    write_file (Filename.concat repo "docs/maps/collide-slug/map.json")
      {|{"version":1,"id":"collide-slug","title":"M","tldr":"t","context":"c","status":"proposed","tracks":[{"id":"c","title":"C"}],"quests":[]}|};
    let ec1 = run_json ~want_rc:1 [ "warden"; "collide-slug"; "--no-sessions" ] in
    assert_equal "E_CONFLICT" (json_str_mem "code" (Yojson.Safe.Util.member "error" ec1));
    let ec2 = run_json ~want_rc:1 [ "warden"; "human-log"; "collide-slug"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; empty ] in
    assert_equal "E_CONFLICT" (json_str_mem "code" (Yojson.Safe.Util.member "error" ec2));
    (* Section 31 (Ticket #115): compacted multi-session red-ink join + negative bystander/induct-only *)
    let q115_json slug = Printf.sprintf
      {|{"version":1,"quest":"%s","status":"proposed","date":"2026-12-18","title":"RI115","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","demo":["$ bp3 q r","-> ok:true"],"success_picture":["s"],"preflight_research":{"mode":"full","summary":"s","files_read":["a.txt"],"sota_refs":[{"source":"https://example.com","takeaway":"t"}]}},"scope":{"in":["i"],"out":["o"]},"design":{"layout":["a.txt"],"names":["ri.1"],"concepts":["c"],"alternatives_considered":[{"option":"x","why_rejected":"y"}]},"nodes":[{"id":"node-ri-1","node":"ri.1","title":"compact-join","tldr":"Land compact red-ink join node cleanly.","kind":"code","lane":"standard","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":{"cmds":["p"]},"done_when":"d"}}]}}|}
      slug in
    write_file (Filename.concat repo "docs/quests/2026-12-18-qri-compact/quest.json") (q115_json "2026-12-18-qri-compact");
    write_file (Filename.concat repo "docs/quests/2026-12-18-qri-unrel/quest.json") (q115_json "2026-12-18-qri-unrel");
    ignore (run_json ~extra:[ ("BP3_SESSION_ID", "conv-ri-s1") ] [ "red-ink"; "start"; "--quest"; "2026-12-18-qri-compact" ]);
    ignore (run_json ~extra:[ ("BP3_SESSION_ID", "conv-ri-s1") ] [ "red-ink"; "tick"; "2026-12-18-qri-compact" ]);
    ignore (run_json ~extra:[ ("BP3_SESSION_ID", "conv-ri-s1") ] [ "red-ink"; "advance"; "2026-12-18-qri-compact"; "--owner-quote"; "shape lgtm from s1" ]);
    ignore (run_json ~extra:[ ("PI_SESSION_ID", "pi-ri-s2") ] [ "red-ink"; "tick"; "2026-12-18-qri-compact" ]);
    ignore (run_json ~extra:[ ("PI_SESSION_ID", "pi-ri-s2") ] [ "red-ink"; "advance"; "2026-12-18-qri-compact"; "--owner-quote"; "output lgtm from compacted s2" ]);
    ignore (run_json ~extra:[ ("PI_SESSION_ID", "pi-ri-s2") ] [ "red-ink"; "finish"; "2026-12-18-qri-compact" ]);
    List.iter (fun (seq_idx, secs) ->
      let ts_i = Printf.sprintf "2026-12-18T08:%02d:%02dZ" (secs / 60) (secs mod 60) in
      exec_sql (Printf.sprintf "UPDATE red_ink_events SET ts='%s' WHERE target_slug='2026-12-18-qri-compact' AND seq=%d;" ts_i seq_idx))
      [ (1, 0); (2, 10); (3, 20); (4, 40); (5, 60); (6, 70) ];
    ignore (run_json [ "q"; "c"; "2026-12-18-qri-compact"; "--file"; "docs/quests/2026-12-18-qri-compact/quest.json" ]);
    seed_handoff ~ts:"2026-12-18T10:00:00Z" ~quest:"2026-12-18-qri-compact" ~node:"node-ri-1" ~sha:"1111111111111111111111111111111111111111" ();
    ignore (run_json [ "q"; "2026-12-18-qri-compact"; "n"; "node-ri-1"; "e"; "grade"; "--verdict"; "ship"; "--reason"; "clean" ]);
    exec_sql "UPDATE ledger_events SET ts='2026-12-18T10:00:00Z' WHERE quest='2026-12-18-qri-compact';";
    let t_rc_ind = int_of_float (Option.get (Tx.seconds "2026-12-18T10:00:00Z")) in
    insert_quest_session ~quest:"2026-12-18-qri-compact" ~sid:"conv-induct-s3" ~harness:"agy"
      ~first_seen:"2026-12-18T10:00:00Z" ~last_seen:"2026-12-18T10:00:00Z"
      ~phases_json:(Printf.sprintf {|[{"phase":"induct","ts":%d}]|} t_rc_ind);
    let rc_agy = Filename.concat base "rc-agy" and rc_pi = Filename.concat base "rc-pi" in
    write_file (Filename.concat rc_agy "conv-ri-s1/.system_generated/logs/transcript.jsonl")
      {|{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-18T08:00:15Z","content":"<USER_REQUEST>\nshape lgtm from s1\n</USER_REQUEST>"}
|};
    write_file (Filename.concat rc_pi "2026-12-18_pi-ri-s2.jsonl") (String.concat "\n" [
      {|{"type":"session","version":3,"id":"pi-ri-s2","timestamp":"2026-12-18T08:00:35Z","cwd":"/r"}|};
      {|{"type":"message","id":"u1","parentId":null,"timestamp":"2026-12-18T08:00:50Z","message":{"role":"user","content":"output lgtm from compacted s2"}}|};
    ] ^ "\n");
    write_file (Filename.concat rc_agy "conv-induct-s3/.system_generated/logs/transcript.jsonl")
      {|{"step_index":10,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-18T10:00:00Z","content":"<USER_REQUEST>\n/induct 2026-12-18-qri-compact\n</USER_REQUEST>"}
|};
    let wrc = run_json [ "warden"; "2026-12-18-qri-compact"; "--dir"; empty; "--pi-dir"; rc_pi; "--agy-dir"; rc_agy ] in
    assert_bool "compacted s1+s2 LGTMs verified"
      (not (json_has_finding (fun f -> json_str_mem "rule" f = "red_ink_lgtm_unverified") wrc));
    ignore (run_json ~extra:[ ("BP3_SESSION_ID", "conv-ri-real") ] [ "red-ink"; "start"; "--quest"; "2026-12-18-qri-unrel" ]);
    ignore (run_json ~extra:[ ("BP3_SESSION_ID", "conv-ri-real") ] [ "red-ink"; "advance"; "2026-12-18-qri-unrel"; "--owner-quote"; "lgtm" ]);
    ignore (run_json ~extra:[ ("BP3_SESSION_ID", "conv-ri-real") ] [ "red-ink"; "finish"; "2026-12-18-qri-unrel"; "--cancel" ]);
    exec_sql "UPDATE red_ink_events SET ts='2026-12-18T10:00:00Z' WHERE target_slug='2026-12-18-qri-unrel';";
    let t_un_ind = int_of_float (Option.get (Tx.seconds "2026-12-18T10:01:00Z")) in
    insert_quest_session ~quest:"2026-12-18-qri-unrel" ~sid:"conv-induct-only-unrel" ~harness:"agy"
      ~first_seen:"2026-12-18T10:01:00Z" ~last_seen:"2026-12-18T10:01:00Z"
      ~phases_json:(Printf.sprintf {|[{"phase":"induct","ts":%d}]|} t_un_ind);
    let un_agy = Filename.concat base "unrel-agy" in
    write_file (Filename.concat un_agy "conv-ri-real/.system_generated/logs/transcript.jsonl")
      {|{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-18T10:00:05Z","content":"<USER_REQUEST>\n/red-ink 2026-12-18-qri-unrel\n</USER_REQUEST>"}
|};
    write_file (Filename.concat un_agy "conv-bystander-lgtm/.system_generated/logs/transcript.jsonl")
      {|{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-18T10:00:05Z","content":"<USER_REQUEST>\nlgtm\n</USER_REQUEST>"}
|};
    write_file (Filename.concat un_agy "conv-induct-only-unrel/.system_generated/logs/transcript.jsonl") (String.concat "\n" [
      {|{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-18T10:00:05Z","content":"<USER_REQUEST>\nlgtm\n</USER_REQUEST>"}|};
      {|{"step_index":2,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-18T10:01:00Z","content":"<USER_REQUEST>\n/induct 2026-12-18-qri-unrel\n</USER_REQUEST>"}|};
    ] ^ "\n");
    let wun = run_json [ "warden"; "2026-12-18-qri-unrel"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; un_agy ] in
    assert_bool "bystander + induct-only do not satisfy LGTM"
      (json_has_finding (fun f -> json_str_mem "rule" f = "red_ink_lgtm_unverified" && json_str_mem "evidence_ref" f = "red-ink:2026-12-18-qri-unrel#shape") wun))

let case_cli_warden_calibration_tickets_and_formats _ =
  with_temp_warden_env (fun ~base ~repo ~empty ~db:_ ~run ~run_json ~exec_sql ~seed_handoff
      ~insert_metric ~insert_quest_session:_ ->
    write_file (Filename.concat repo "backpack.json")
      {|{"version":1,"repo":"warden-fx","lifecycle":"alpha"}|};
    (* Section 22 (#40 & #38): 3-role scrape + --no-sessions Layer-1 parity *)
    write_file (Filename.concat repo "docs/quests/2026-12-10-qolap/quest.json")
      {|{"version":1,"quest":"2026-12-10-qolap","status":"proposed","date":"2026-12-10","title":"Olap","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"node-olap-5","title":"Olap5","tldr":"t","kind":"code","lane":"standard","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    ignore (run_json [ "q"; "c"; "2026-12-10-qolap"; "--file"; "docs/quests/2026-12-10-qolap/quest.json" ]);
    let sha_o5 = "5555555555555555555555555555555555555555" in
    seed_handoff ~ts:"2026-12-10T10:05:00Z" ~quest:"2026-12-10-qolap" ~node:"node-olap-5" ~sha:sha_o5 ();
    ignore (run_json [ "q"; "2026-12-10-qolap"; "n"; "node-olap-5"; "e"; "grade"; "--verdict"; "ship"; "--reason"; "clean" ]);
    exec_sql "UPDATE ledger_events SET ts='2026-12-10T10:00:00Z' WHERE quest='2026-12-10-qolap' AND edge='create';";
    exec_sql "UPDATE ledger_events SET ts='2026-12-10T10:12:00Z' WHERE quest='2026-12-10-qolap' AND edge='grade';";
    let olap = Filename.concat base "olap-agy" in
    write_file (Filename.concat olap "c-auth/.system_generated/logs/transcript.jsonl") (String.concat "\n" [
      {|{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-10T09:59:00Z","content":"kickoff"}|};
      {|{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-10T10:00:10Z","model":"gemini-3-pro","input_tokens":10000,"output_tokens":15000,"cache_read_tokens":0,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\"make check\""}}]}|};
      {|{"step_index":2,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"2026-12-10T10:04:30Z","content":"ok"}|};
      {|{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-10T10:04:40Z","model":"gemini-3-pro","input_tokens":290000,"output_tokens":20914,"cache_read_tokens":6086,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\"bp3 q 2026-12-10-qolap n node-olap-5 e handoff --commit 5555555 --reason olap5\""}}]}|};
      {|{"step_index":4,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"2026-12-10T10:04:55Z","content":"{\"ok\":true,\"state\":\"handed_off\"}"}|};
    ] ^ "\n");
    write_file (Filename.concat olap "c-corr/.system_generated/logs/transcript.jsonl") (String.concat "\n" [
      {|{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-12-10T10:05:10Z","content":"Grade node-olap-5 [correctness] at 5555555 in quest 2026-12-10-qolap, cycle 1."}|};
      {|{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-10T10:06:10Z","model":"gemini-3-pro","input_tokens":1000,"output_tokens":20000,"cache_read_tokens":0,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\"make check-full\""}}]}|};
      {|{"step_index":2,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"2026-12-10T10:10:10Z","content":"ok"}|};
      {|{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-10T10:11:10Z","model":"gemini-3-pro","input_tokens":1000,"output_tokens":23085,"cache_read_tokens":0,"tool_calls":[]}|};
    ] ^ "\n");
    write_file (Filename.concat olap "c-craft/.system_generated/logs/transcript.jsonl") (String.concat "\n" [
      {|{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-12-10T10:05:10Z","content":"Grade node-olap-5 [craft] at 5555555 in quest 2026-12-10-qolap, cycle 1."}|};
      {|{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-10T10:06:00Z","model":"gemini-3-pro","input_tokens":1000,"output_tokens":40000,"cache_read_tokens":0,"tool_calls":[]}|};
    ] ^ "\n");
    write_file (Filename.concat olap "c-rc/.system_generated/logs/transcript.jsonl") (String.concat "\n" [
      {|{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-12-10T10:05:10Z","content":"Grade node-olap-5 [red-chair] at 5555555 in quest 2026-12-10-qolap, cycle 1."}|};
      {|{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-10T10:06:00Z","model":"gemini-3-pro","input_tokens":1000,"output_tokens":40000,"cache_read_tokens":0,"tool_calls":[]}|};
    ] ^ "\n");
    ignore (run_json [ "q"; "2026-12-10-qolap"; "metrics"; "scrape"; "--claude-dir"; empty; "--pi-dir"; empty; "--agy-dir"; olap ]);
    let mr = run_json [ "q"; "2026-12-10-qolap"; "metrics"; "r" ] in
    let g1 = Yojson.Safe.Util.(mr |> member "nodes" |> member "node-olap-5" |> member "cycles" |> member "1" |> member "grade") in
    assert_equal (`Int 3) (Yojson.Safe.Util.member "roles" g1);
    let w_o5 = run_json [ "warden"; "2026-12-10-qolap"; "--dir"; empty; "--pi-dir"; empty; "--agy-dir"; olap ] in
    let w_o5_ns = run_json [ "warden"; "2026-12-10-qolap"; "--no-sessions" ] in
    assert_bool "3-role clears outlier/inversion/bloat"
      (not (json_has_finding (fun f -> List.mem (json_str_mem "rule" f) [ "grade_inversion"; "cycle_outlier"; "context_bloat" ]) w_o5));
    let git_layer j = List.filter (fun f -> json_str_mem "layer" f = "git") (json_findings j) in
    assert_equal (git_layer w_o5) (git_layer w_o5_ns);
    exec_sql "UPDATE quests SET status='landed' WHERE status='active';";
    (* Section 23 (#44 & #45): disjoint vs overlapping map wave multi_active_quest *)
    write_file (Filename.concat repo "docs/quests/2026-12-10-w1a/quest.json")
      {|{"version":1,"quest":"2026-12-10-w1a","status":"proposed","date":"2026-12-10","title":"W1A","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"code","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    write_file (Filename.concat repo "docs/quests/2026-12-10-w1b/quest.json")
      {|{"version":1,"quest":"2026-12-10-w1b","status":"proposed","date":"2026-12-10","title":"W1B","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"code","intent":"i","output":"b.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    write_file (Filename.concat repo "docs/maps/wave-ok/map.json")
      {|{"version":1,"id":"wave-ok","title":"Disjoint","tldr":"t","context":"c","status":"proposed","overlap_files":["dune"],"tracks":[{"id":"t1","title":"T1"},{"id":"t2","title":"T2"}],"quests":[{"slug":"2026-12-10-w1a","track":"t1","summary":"A","owns":["src/a/**","dune"]},{"slug":"2026-12-10-w1b","track":"t2","summary":"B","owns":["src/b/**","dune"]}]}|} ;
    write_file (Filename.concat repo "docs/maps/wave-bad/map.json")
      {|{"version":1,"id":"wave-bad","title":"Overlap","tldr":"t","context":"c","status":"proposed","tracks":[{"id":"t1","title":"T1"},{"id":"t2","title":"T2"}],"quests":[{"slug":"2026-12-10-w1a","track":"t1","summary":"A","owns":["src/shared/**"]},{"slug":"2026-12-10-w1b","track":"t2","summary":"B","owns":["src/shared/core.ml"]}]}|} ;
    ignore (Grade_fixture.init_git_repo ~repo_name:"warden-fx" repo);
    ignore (run_json [ "map"; "start"; "wave-ok" ]);
    ignore (run_json [ "q"; "c"; "2026-12-10-w1a"; "--file"; "docs/quests/2026-12-10-w1a/quest.json" ]);
    ignore (run_json [ "q"; "c"; "2026-12-10-w1b"; "--file"; "docs/quests/2026-12-10-w1b/quest.json" ]);
    assert_bool "disjoint wave clears multi_active_quest"
      (not (json_has_finding (fun f -> json_str_mem "rule" f = "multi_active_quest")
              (run_json [ "warden"; "2026-12-10-w1a"; "--no-sessions" ])));
    ignore (run_json [ "q"; "c"; "2026-12-10-wrogue"; "--type"; "default" ]);
    assert_bool "rogue fires 3 active quests (2 independent units)"
      (json_has_finding (fun f -> json_str_mem "rule" f = "multi_active_quest" && json_str_mem "observed" f = "3 active quests (2 independent units)")
         (run_json [ "warden"; "2026-12-10-w1a"; "--no-sessions" ]));
    ignore (run_json [ "q"; "d"; "2026-12-10-wrogue"; "--reason"; "clean" ]);
    ignore (run_json [ "map"; "cancel"; "wave-ok"; "--reason"; "switch" ]);
    ignore (run_json [ "map"; "start"; "wave-bad" ]);
    assert_bool "overlapping wave fires multi_active_quest"
      (json_has_finding (fun f -> json_str_mem "rule" f = "multi_active_quest" && json_str_mem "observed" f = "2 active quests")
         (run_json [ "warden"; "2026-12-10-w1a"; "--no-sessions" ]));
    ignore (run_json [ "map"; "cancel"; "wave-bad"; "--reason"; "clean" ]);
    ignore (run_json [ "q"; "d"; "2026-12-10-w1a"; "--reason"; "clean" ]);
    ignore (run_json [ "q"; "d"; "2026-12-10-w1b"; "--reason"; "clean" ]);
    (* Section 25 & 25b (#94 & #98): vacuous_test_bounce FINDINGS vs CHECKED / blocked vs survived *)
    write_file (Filename.concat repo "docs/quests/2026-12-13-qvac/quest.json")
      {|{"version":1,"quest":"2026-12-13-qvac","status":"proposed","date":"2026-12-13","title":"Vac","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"v-fp","title":"FP","tldr":"t","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}},{"id":"v-tp","title":"TP","tldr":"t","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}},{"id":"m-blk","title":"MB","tldr":"t","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}},{"id":"m-sur","title":"MS","tldr":"t","kind":"code","lane":"micro","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    ignore (run_json [ "q"; "c"; "2026-12-13-qvac"; "--file"; "docs/quests/2026-12-13-qvac/quest.json" ]);
    let bounce_and_ship nd reason =
      seed_handoff ~ts:"2026-12-13T10:00:00Z" ~quest:"2026-12-13-qvac" ~node:nd ~sha:"1111111111111111111111111111111111111111" ();
      ignore (run_json [ "q"; "2026-12-13-qvac"; "n"; nd; "e"; "grade"; "--verdict"; "needs_fix"; "--reason"; reason ]);
      seed_handoff ~ts:"2026-12-13T10:01:00Z" ~quest:"2026-12-13-qvac" ~node:nd ~sha:"2222222222222222222222222222222222222222" ();
      ignore (run_json [ "q"; "2026-12-13-qvac"; "n"; nd; "e"; "grade"; "--verdict"; "ship"; "--reason"; "clean" ]) in
    bounce_and_ship "v-fp" "VERDICT: needs_fix\nFINDINGS:\n1. [major] stale desk\nCHECKED: All five Parquet mutant families passed.";
    bounce_and_ship "v-tp" "VERDICT: needs_fix\nFINDINGS:\n1. [major] terminal-cli test stays green under mutant deletion\nCHECKED: build ok";
    bounce_and_ship "m-blk" "VERDICT: needs_fix\nFINDINGS:\n1. [major] old fixtures preventing the existing frontier mutant tests from running; mutant suite could not start.\nCHECKED: lint ok";
    bounce_and_ship "m-sur" "VERDICT: needs_fix\nFINDINGS:\n1. [major] frontier mutant survived because test did not assert output values.\nCHECKED: build ok";
    let wvac = run_json [ "warden"; "2026-12-13-qvac"; "--no-sessions" ] in
    assert_bool "v-fp and m-blk clean; v-tp and m-sur fire"
      (not (json_has_finding (fun f -> json_str_mem "rule" f = "vacuous_test_bounce" && (json_str_mem "node" f = "v-fp" || json_str_mem "node" f = "m-blk")) wvac)
       && json_has_finding (fun f -> json_str_mem "rule" f = "vacuous_test_bounce" && json_str_mem "node" f = "v-tp") wvac
       && json_has_finding (fun f -> json_str_mem "rule" f = "vacuous_test_bounce" && json_str_mem "node" f = "m-sur") wvac);
    exec_sql "UPDATE quests SET status='landed' WHERE slug='2026-12-13-qvac';";
    (* Section 27 (#100): Pi session mid-author steer vs clean companion *)
    let run_t100 slug with_steer =
      ignore (run_json [ "q"; "c"; slug; "--type"; "default" ]);
      ignore (run_json [ "q"; slug; "c"; "n1"; "--kind"; "code" ]);
      let sha = "6666666666666666666666666666666666666666" in
      seed_handoff ~ts:"2026-12-13T10:00:15Z" ~quest:slug ~node:"n1" ~sha ();
      ignore (run_json [ "q"; slug; "n"; "n1"; "e"; "grade"; "--verdict"; "ship"; "--reason"; "ok" ]);
      exec_sql (Printf.sprintf "UPDATE ledger_events SET ts='2026-12-13T10:00:00Z' WHERE quest='%s' AND edge='create';" slug);
      exec_sql (Printf.sprintf "UPDATE ledger_events SET ts='2026-12-13T10:00:20Z' WHERE quest='%s' AND edge='grade';" slug);
      let pdir = Filename.concat base ("pi-" ^ slug) in
      let receipt = Printf.sprintf {|{\"ok\":true,\"quest\":\"%s\",\"node\":\"n1\",\"state\":\"handed_off\",\"commit\":\"%s\"}|} slug sha in
      let lines = [
        Printf.sprintf {|{"type":"session","id":"%s","timestamp":"2026-12-13T10:00:00.000Z","cwd":"%s"}|} slug repo;
        {|{"type":"message","id":"u1","timestamp":"2026-12-13T10:00:01.000Z","message":{"role":"user","content":"start"}}|};
        Printf.sprintf {|{"type":"message","id":"a0","timestamp":"2026-12-13T10:00:02.000Z","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"c0","name":"codemode","arguments":{"code":"await tools.bash({ command: 'bp3 q c %s' });"}}],"usage":{"input":50,"output":10,"cacheRead":0,"cacheWrite":0,"totalTokens":60}}}|} slug;
        {|{"type":"message","id":"r0","timestamp":"2026-12-13T10:00:02.500Z","message":{"role":"toolResult","toolCallId":"c0","toolName":"codemode","content":[{"type":"text","text":"{\"ok\":true}"}],"isError":false}}|};
        Printf.sprintf {|{"type":"message","id":"u2","timestamp":"2026-12-13T10:00:04.000Z","message":{"role":"user","content":"/auto-red-ink %s"}}|} slug;
        {|{"type":"message","id":"u3","timestamp":"2026-12-13T10:00:05.000Z","message":{"role":"user","content":"tighten slice 2"}}|};
        {|{"type":"message","id":"u4","timestamp":"2026-12-13T10:00:06.000Z","message":{"role":"user","content":"/quest 2026-12-13-foreign"}}|};
        Printf.sprintf {|{"type":"message","id":"u6","timestamp":"2026-12-13T10:00:10.000Z","message":{"role":"user","content":"/induct %s"}}|} slug;
      ] @ (if with_steer then [ {|{"type":"message","id":"u7","timestamp":"2026-12-13T10:00:12.000Z","message":{"role":"user","content":"stop and handle empty branch"}}|} ] else []) @ [
        Printf.sprintf {|{"type":"message","id":"a2","timestamp":"2026-12-13T10:00:14.000Z","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"c1","name":"codemode","arguments":{"code":"await tools.bash({ command: 'bp3 q %s n n1 e handoff --commit %s' });"}}],"usage":{"input":120,"output":25,"cacheRead":0,"cacheWrite":0,"totalTokens":145}}}|} slug sha;
        Printf.sprintf {|{"type":"message","id":"r2","timestamp":"2026-12-13T10:00:14.500Z","message":{"role":"toolResult","toolCallId":"c1","toolName":"codemode","content":[{"type":"text","text":"%s"}],"isError":false}}|} receipt;
      ] in
      write_file (Filename.concat pdir ("2026-12-13_" ^ slug ^ ".jsonl")) (String.concat "\n" lines ^ "\n");
      run_json [ "warden"; slug; "--dir"; empty; "--pi-dir"; pdir; "--agy-dir"; empty ] in
    let w_st = run_t100 "2026-12-13-q-t100" true in
    let w_cl = run_t100 "2026-12-13-q-t100-clean" false in
    assert_equal 1 (List.length (List.filter (fun f -> json_str_mem "rule" f = "human_steer") (json_findings w_st)));
    assert_equal 0 (List.length (List.filter (fun f -> json_str_mem "rule" f = "human_steer") (json_findings w_cl)));
    (* Section 28 (#105): model-aware context limits *)
    write_file (Filename.concat repo "docs/quests/2026-12-18-qmctx/quest.json")
      {|{"version":1,"quest":"2026-12-18-qmctx","status":"proposed","date":"2026-12-18","title":"M","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"n1","title":"N1","tldr":"t","kind":"code","lane":"standard","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    ignore (run_json [ "q"; "c"; "2026-12-18-qmctx"; "--file"; "docs/quests/2026-12-18-qmctx/quest.json" ]);
    let sha_mc = "7777777777777777777777777777777777777777" in
    seed_handoff ~ts:"2026-12-18T10:05:00Z" ~quest:"2026-12-18-qmctx" ~node:"n1" ~sha:sha_mc ();
    ignore (run_json [ "q"; "2026-12-18-qmctx"; "n"; "n1"; "e"; "grade"; "--verdict"; "ship"; "--reason"; "clean" ]);
    exec_sql "UPDATE ledger_events SET ts='2026-12-18T10:00:00Z' WHERE quest='2026-12-18-qmctx' AND edge='create';";
    exec_sql "UPDATE ledger_events SET ts='2026-12-18T10:06:00Z' WHERE quest='2026-12-18-qmctx' AND edge='grade';";
    let mctx label model in_tok =
      let pdir = Filename.concat base ("mctx-" ^ label) in
      write_file (Filename.concat pdir ("2026-12-18_" ^ label ^ ".jsonl")) (String.concat "\n" [
        Printf.sprintf {|{"type":"session","version":3,"id":"%s","timestamp":"2026-12-18T09:59:00.000Z","cwd":"%s"}|} label repo;
        {|{"type":"message","id":"u1","parentId":null,"timestamp":"2026-12-18T09:59:05.000Z","message":{"role":"user","content":"work"}}|};
        Printf.sprintf {|{"type":"message","id":"a1","parentId":"u1","timestamp":"2026-12-18T10:04:40.000Z","message":{"role":"assistant","model":"%s","provider":"test","content":[{"type":"toolCall","id":"c1","name":"bash","arguments":{"command":"bp3 q 2026-12-18-qmctx n n1 e handoff --commit 7777777 --reason mctx"}}],"usage":{"input":%d,"output":500,"cacheRead":0,"cacheWrite":0,"totalTokens":%d}}}|} model in_tok (in_tok + 500);
        Printf.sprintf {|{"type":"message","id":"r1","parentId":"a1","timestamp":"2026-12-18T10:04:50.000Z","message":{"role":"toolResult","toolCallId":"c1","toolName":"bash","content":[{"type":"text","text":"{\"ok\":true,\"state\":\"handed_off\",\"commit\":\"%s\"}"}],"isError":false}}|} sha_mc;
      ] ^ "\n");
      run_json [ "warden"; "2026-12-18-qmctx"; "--dir"; empty; "--pi-dir"; pdir; "--agy-dir"; empty ] in
    assert_bool "neon 140k clean" (not (json_has_finding (fun f -> let r = json_str_mem "rule" f in r = "compact_advisory" || r = "context_bloat") (mctx "n140" "gemini-4-neon" 139500)));
    assert_bool "carbon 140k clean" (not (json_has_finding (fun f -> let r = json_str_mem "rule" f in r = "compact_advisory" || r = "context_bloat") (mctx "c140" "carbon" 139500)));
    assert_bool "neon 330k advisory 320k" (json_has_finding (fun f -> json_str_mem "rule" f = "compact_advisory" && Tx.contains (json_str_mem "threshold" f) "320k") (mctx "n330" "gemini-4-neon" 329500));
    assert_bool "neon 410k bloat 400k" (json_has_finding (fun f -> json_str_mem "rule" f = "context_bloat" && Tx.contains (json_str_mem "threshold" f) "400k") (mctx "n410" "gemini-4-neon" 409500));
    assert_bool "astra 165k advisory 160k" (json_has_finding (fun f -> json_str_mem "rule" f = "compact_advisory" && Tx.contains (json_str_mem "threshold" f) "160k") (mctx "a165" "astra" 164500));
    assert_bool "sonnet 165k advisory 160k" (json_has_finding (fun f -> json_str_mem "rule" f = "compact_advisory" && Tx.contains (json_str_mem "threshold" f) "160k") (mctx "s165" "claude-sonnet-4-6" 164500));
    (* Section 29 (#117 & #133): paired grade_inversion + blocked_s=11884 *)
    write_file (Filename.concat repo "docs/quests/2026-12-18-qcycles/quest.json")
      {|{"version":1,"quest":"2026-12-18-qcycles","status":"proposed","date":"2026-12-18","title":"C","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"nblk","title":"B","tldr":"t","kind":"code","lane":"standard","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}},{"id":"ninv","title":"I","tldr":"t","kind":"code","lane":"standard","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    ignore (run_json [ "q"; "c"; "2026-12-18-qcycles"; "--file"; "docs/quests/2026-12-18-qcycles/quest.json" ]);
    seed_handoff ~ts:"2026-12-18T10:05:00Z" ~quest:"2026-12-18-qcycles" ~node:"nblk" ~sha:"1111111111111111111111111111111111111111" ();
    ignore (run_json [ "q"; "2026-12-18-qcycles"; "n"; "nblk"; "e"; "grade"; "--verdict"; "needs_fix"; "--reason"; "[major] fix" ]);
    ignore (run_json [ "q"; "2026-12-18-qcycles"; "n"; "nblk"; "e"; "block"; "--reason"; "owner pause" ]);
    ignore (run_json ~extra:[ ("BP3_DECIDER", "human") ] [ "q"; "2026-12-18-qcycles"; "n"; "nblk"; "e"; "resume"; "--reason"; "owner resumed" ]);
    seed_handoff ~ts:"2026-12-18T13:30:04Z" ~quest:"2026-12-18-qcycles" ~node:"nblk" ~sha:"2222222222222222222222222222222222222222" ();
    ignore (run_json [ "q"; "2026-12-18-qcycles"; "n"; "nblk"; "e"; "grade"; "--verdict"; "ship"; "--reason"; "clean" ]);
    exec_sql "UPDATE ledger_events SET ts='2026-12-18T10:00:00Z' WHERE quest='2026-12-18-qcycles' AND node='nblk' AND edge='create';";
    exec_sql "UPDATE ledger_events SET ts='2026-12-18T10:06:00Z' WHERE quest='2026-12-18-qcycles' AND node='nblk' AND edge='grade' AND verdict='needs_fix';";
    exec_sql "UPDATE ledger_events SET ts='2026-12-18T10:08:00Z' WHERE quest='2026-12-18-qcycles' AND node='nblk' AND edge='block';";
    exec_sql "UPDATE ledger_events SET ts='2026-12-18T13:26:04Z', cycle=3 WHERE quest='2026-12-18-qcycles' AND node='nblk' AND edge='resume';";
    exec_sql "UPDATE ledger_events SET ts='2026-12-18T13:30:04Z', cycle=3 WHERE quest='2026-12-18-qcycles' AND node='nblk' AND edge='handoff' AND commit_sha='2222222222222222222222222222222222222222';";
    exec_sql "UPDATE ledger_events SET ts='2026-12-18T13:32:04Z', cycle=3 WHERE quest='2026-12-18-qcycles' AND node='nblk' AND edge='grade' AND verdict='ship';";
    seed_handoff ~ts:"2026-12-18T11:00:00Z" ~quest:"2026-12-18-qcycles" ~node:"ninv" ~sha:"3333333333333333333333333333333333333333" ();
    ignore (run_json [ "q"; "2026-12-18-qcycles"; "n"; "ninv"; "e"; "grade"; "--verdict"; "ship"; "--reason"; "ok" ]);
    let pmc m v u c r h = insert_metric ~quest:"2026-12-18-qcycles" ~node:"ninv" ~ts:"2026-12-18T11:00:00Z"
        ~metric:m ~value:v ~unit_:u ~cycle:c ~run_id:r ~harness:h ~model:"gemini-4-neon" in
    pmc "grade.active_s" "100" "s" 1 "pi:g1" "grade-transcripts";
    pmc "author.active_s" "150" "s" 1 "pi:a1" "author-window";
    pmc "grade.active_s" "120" "s" 2 "pi:g2" "grade-transcripts";
    pmc "grade.active_s" "140" "s" 3 "pi:g3" "grade-transcripts";
    pmc "grade.tokens_out" "12000" "tokens" 1 "pi:g1" "grade-transcripts";
    pmc "author.tokens_out" "15000" "tokens" 1 "pi:a1" "author-window";
    pmc "grade.tokens_out" "15000" "tokens" 2 "pi:g2" "grade-transcripts";
    pmc "grade.tokens_out" "18000" "tokens" 3 "pi:g3" "grade-transcripts";
    let qcm = run_json [ "q"; "2026-12-18-qcycles"; "metrics"; "r" ] in
    assert_equal (`Int 11884)
      Yojson.Safe.Util.(qcm |> member "nodes" |> member "nblk" |> member "cycles" |> member "2" |> member "timing" |> member "blocked_s");
    let qcw = run_json [ "warden"; "2026-12-18-qcycles"; "--no-sessions" ] in
    assert_bool "nblk human_steer, 0 outlier/inversion"
      (json_has_finding (fun f -> json_str_mem "rule" f = "human_steer" && json_str_mem "node" f = "nblk") qcw
       && not (json_has_finding (fun f -> let r = json_str_mem "rule" f in r = "cycle_outlier" || r = "grade_inversion") qcw));
    (* Section 32 (#108 & #113): partial 1/2 coverage_gap + mechanical_delta c2 + legacy *)
    write_file (Filename.concat repo "docs/quests/2026-12-18-qcov/quest.json")
      {|{"version":1,"quest":"2026-12-18-qcov","status":"proposed","date":"2026-12-18","title":"Cov","tldr":"t","bump":"patch","lifecycle":"alpha","chapters":{"nodes":[{"id":"npart","title":"P","tldr":"t","kind":"code","lane":"standard","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}},{"id":"nmech","title":"M","tldr":"t","kind":"code","lane":"standard","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}},{"id":"nleg","title":"L","tldr":"t","kind":"code","lane":"standard","intent":"i","output":"a.txt","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    ignore (run_json [ "q"; "c"; "2026-12-18-qcov"; "--file"; "docs/quests/2026-12-18-qcov/quest.json" ]);
    seed_handoff ~ts:"2026-12-18T12:00:00Z" ~quest:"2026-12-18-qcov" ~node:"npart" ~sha:"1111111111111111111111111111111111111111" ();
    ignore (run_json [ "q"; "2026-12-18-qcov"; "n"; "npart"; "e"; "grade"; "--verdict"; "ship"; "--reason"; "ok" ]);
    seed_handoff ~ts:"2026-12-18T12:01:00Z" ~quest:"2026-12-18-qcov" ~node:"nmech" ~sha:"2222222222222222222222222222222222222222" ();
    ignore (run_json [ "q"; "2026-12-18-qcov"; "n"; "nmech"; "e"; "grade"; "--verdict"; "needs_fix"; "--mechanical"; "--reason"; "mech" ]);
    seed_handoff ~ts:"2026-12-18T12:02:00Z" ~quest:"2026-12-18-qcov" ~node:"nmech" ~sha:"3333333333333333333333333333333333333333" ();
    ignore (run_json [ "q"; "2026-12-18-qcov"; "n"; "nmech"; "e"; "grade"; "--verdict"; "ship"; "--reason"; "ok" ]);
    seed_handoff ~ts:"2026-12-18T12:03:00Z" ~quest:"2026-12-18-qcov" ~node:"nleg" ~sha:"4444444444444444444444444444444444444444" ();
    ignore (run_json [ "q"; "2026-12-18-qcov"; "n"; "nleg"; "e"; "grade"; "--verdict"; "ship"; "--reason"; "ok" ]);
    let pmv nd m v u c r h = insert_metric ~quest:"2026-12-18-qcov" ~node:nd ~ts:"2026-12-18T12:00:00Z"
        ~metric:m ~value:v ~unit_:u ~cycle:c ~run_id:r ~harness:h ~model:"gemini-4-flash" in
    pmv "npart" "grade.wall_s" "40" "s" 1 "pi:p1" "grade-transcripts";
    pmv "npart" "grade.roles" "1" "count" 1 "pi:p1" "grade-transcripts";
    pmv "npart" "grade.role.correctness" "1" "count" 1 "pi:p1" "grade-transcripts";
    pmv "npart" "author.wall_s" "100" "s" 1 "pi:pa1" "author-window";
    pmv "nmech" "grade.wall_s" "40" "s" 1 "pi:m1" "grade-transcripts";
    pmv "nmech" "grade.roles" "2" "count" 1 "pi:m1" "grade-transcripts";
    pmv "nmech" "grade.role.correctness" "1" "count" 1 "pi:m1" "grade-transcripts";
    pmv "nmech" "grade.role.craft" "1" "count" 1 "pi:m1" "grade-transcripts";
    pmv "nmech" "grade.wall_s" "20" "s" 2 "pi:m2" "grade-transcripts";
    pmv "nmech" "grade.roles" "1" "count" 2 "pi:m2" "grade-transcripts";
    pmv "nmech" "grade.role.correctness" "1" "count" 2 "pi:m2" "grade-transcripts";
    pmv "nmech" "author.wall_s" "100" "s" 1 "pi:ma1" "author-window";
    pmv "nleg" "grade.wall_s" "50" "s" 1 "pi:l1" "grade-transcripts";
    pmv "nleg" "grade.roles" "2" "count" 1 "pi:l1" "grade-transcripts";
    pmv "nleg" "author.wall_s" "100" "s" 1 "pi:la1" "author-window";
    let wcov = run_json [ "warden"; "2026-12-18-qcov"; "--no-sessions" ] in
    assert_bool "npart flags craft coverage_gap; nmech/nleg clean"
      (json_has_finding (fun f -> json_str_mem "rule" f = "coverage_gap" && json_str_mem "node" f = "npart" && Tx.contains (json_str_mem "observed" f) "craft") wcov
       && not (json_has_finding (fun f -> json_str_mem "rule" f = "coverage_gap" && json_str_mem "node" f <> "npart") wcov));
    (* Section 33: --format=table, duplicate --format, --format list refusal *)
    let weq = run [ "warden"; "2026-12-18-qcov"; "--no-sessions"; "--format=table" ] in
    assert_equal 0 weq.exit_code;
    assert_bool "--format=table renders coverage_gap" (Tx.contains weq.stdout "coverage_gap");
    List.iter (fun args ->
      let ej = run_json ~want_rc:2 args in
      assert_equal "E_USAGE" (json_str_mem "code" (Yojson.Safe.Util.member "error" ej)))
      [ [ "warden"; "2026-12-18-qcov"; "--no-sessions"; "--format=json"; "--format"; "table" ];
        [ "warden"; "2026-12-18-qcov"; "--no-sessions"; "--format"; "list" ];
        [ "warden"; "human-log"; "2026-12-18-qcov"; "--format=json"; "--format"; "table" ];
        [ "warden"; "human-log"; "2026-12-18-qcov"; "--format=list" ];
        [ "warden"; "query"; "s1"; "--around"; "1"; "--format=json"; "--format"; "table" ];
        [ "warden"; "query"; "s1"; "--around"; "1"; "--format"; "list" ] ])

let suite =
  "warden" >::: [
    "case_cli_warden_core_filters_and_refusals" >:: case_cli_warden_core_filters_and_refusals;
    "case_cli_warden_human_log_query_and_bleed" >:: case_cli_warden_human_log_query_and_bleed;
    "case_cli_warden_chapters_red_ink_and_maps" >:: case_cli_warden_chapters_red_ink_and_maps;
    "case_cli_warden_calibration_tickets_and_formats" >:: case_cli_warden_calibration_tickets_and_formats;
    "case_partial_specialist_coverage_and_mechanical_delta_roster" >:: case_partial_specialist_coverage_and_mechanical_delta_roster;
    "case_ticket_115_red_ink_window_bounds_and_unverified_negative" >:: case_ticket_115_red_ink_window_bounds_and_unverified_negative;
    "case_ticket_118_stacked_ancestor_multi_active_quest" >:: case_ticket_118_stacked_ancestor_multi_active_quest;
    "case_ticket_100_bound_author_steer_steps_pre_induct_foreign_legacy_and_same_second" >:: case_ticket_100_bound_author_steer_steps_pre_induct_foreign_legacy_and_same_second;
    "case_map_target_red_ink_plugs_scope_and_attribution" >:: case_map_target_red_ink_plugs_scope_and_attribution;
    "case_additive_test_only_post_land_split_and_fail_closed" >:: case_additive_test_only_post_land_split_and_fail_closed;
    QCheck_ounit.to_ounit2_test law_additive_test_only_fails_closed;
    "case_cold_subagent_prompt_and_cd_stripped_cmd_head" >:: case_cold_subagent_prompt_and_cd_stripped_cmd_head;
    "case_metrics_io_load_session_human_turns" >:: case_metrics_io_load_session_human_turns;
    "case_red_ink_phase_churn_split_and_concrete_items" >:: case_red_ink_phase_churn_split_and_concrete_items;
    "case_ticket_61_micro_zero_code_grade_inversion" >:: case_ticket_61_micro_zero_code_grade_inversion;
    "case_ticket_59_qa_turns_and_slash_quest_cmds" >:: case_ticket_59_qa_turns_and_slash_quest_cmds;
    "case_ticket_53_cutover_grade_inversion_weight" >:: case_ticket_53_cutover_grade_inversion_weight;
    "case_ticket_49_human_log_secret_redaction" >:: case_ticket_49_human_log_secret_redaction;
    "case_ticket_51_exit_pass_back_downgrade_and_guards" >:: case_ticket_51_exit_pass_back_downgrade_and_guards;
    "case_clean_quest_produces_no_findings_and_layout_has_feedback" >:: case_clean_quest_produces_no_findings_and_layout_has_feedback;
    "case_short_approve_edge_tag_and_non_quest_token" >:: case_short_approve_edge_tag_and_non_quest_token;
    "case_transcript_unreadable_warnings_in_json_table_and_human_log" >:: case_transcript_unreadable_warnings_in_json_table_and_human_log;
    "case_ticket_40_role_scaled_thresholds_and_verbatim_override" >:: case_ticket_40_role_scaled_thresholds_and_verbatim_override;
    "case_warden_chapters_design_followup_open_questions_and_rollups" >:: case_warden_chapters_design_followup_open_questions_and_rollups;
    "case_grade_active_s_suppresses_stalls_flags_slow_active_and_preserves_fallback" >:: case_grade_active_s_suppresses_stalls_flags_slow_active_and_preserves_fallback;
    "case_session_turn_floor_and_filter_keep_earlier_mentions" >:: case_session_turn_floor_and_filter_keep_earlier_mentions;
    "case_scratchpad_gotchas_surfaced_read_only" >:: case_scratchpad_gotchas_surfaced_read_only;
    "case_quest_window_bounds_and_filter_turns_in_window" >:: case_quest_window_bounds_and_filter_turns_in_window;
    "case_retro_line_targets_quest_excludes_read_and_tool_stdout" >:: case_retro_line_targets_quest_excludes_read_and_tool_stdout;
    "case_red_ink_draft_desk_targeting_and_session_step_phases" >:: case_red_ink_draft_desk_targeting_and_session_step_phases;
    "case_red_ink_layer1_slice_thrash_and_baseline_rewrite" >:: case_red_ink_layer1_slice_thrash_and_baseline_rewrite;
    "case_red_ink_layer2_lgtm_integrity_and_tick_drift" >:: case_red_ink_layer2_lgtm_integrity_and_tick_drift;
    "case_red_ink_simplification_cut_downgrade_and_guards" >:: case_red_ink_simplification_cut_downgrade_and_guards;
    "case_red_ink_auto_delegation_across_slices_and_resume_reset" >:: case_red_ink_auto_delegation_across_slices_and_resume_reset;
    "case_session_quest_partitioning_stops_cross_quest_bleed" >:: case_session_quest_partitioning_stops_cross_quest_bleed;
    "case_human_gate_fix_split_from_post_land_bugfix" >:: case_human_gate_fix_split_from_post_land_bugfix;
    "case_feedback_applied_shas_exempt_post_land_bugfix" >:: case_feedback_applied_shas_exempt_post_land_bugfix;
    "case_plug_1_multi_active_quest" >:: case_plug_1_multi_active_quest;
    "case_plug_missing_repo_config" >:: case_plug_missing_repo_config;
    "case_plug_2_cycle_outlier" >:: case_plug_2_cycle_outlier;
    "case_plug_3_minor_only_bounce" >:: case_plug_3_minor_only_bounce;
    "case_plug_4_vacuous_test_bounce" >:: case_plug_4_vacuous_test_bounce;
    "case_plug_5_grade_inversion" >:: case_plug_5_grade_inversion;
    "case_plug_6_coverage_gap" >:: case_plug_6_coverage_gap;
    "case_plug_7_desk_leak" >:: case_plug_7_desk_leak;
    "case_plug_8_post_land_bugfix" >:: case_plug_8_post_land_bugfix;
    "case_additive_inert_post_land_receipts_and_fail_closed" >:: case_additive_inert_post_land_receipts_and_fail_closed;
    "case_plug_9_tool_retry_loop" >:: case_plug_9_tool_retry_loop;
    "case_plug_9_groups_same_turn_parallel_errors" >:: case_plug_9_groups_same_turn_parallel_errors;
    "case_plug_10_full_gate_in_author" >:: case_plug_10_full_gate_in_author;
    "case_plug_11_context_bloat_harness_aware" >:: case_plug_11_context_bloat_harness_aware;
    "case_plug_11_compact_advisory_80pct_threshold" >:: case_plug_11_compact_advisory_80pct_threshold;
    "case_plug_11_model_aware_context_limits" >:: case_plug_11_model_aware_context_limits;
    "case_plug_12_human_steer" >:: case_plug_12_human_steer;
    "case_human_gate_clean_and_planned_gates" >:: case_human_gate_clean_and_planned_gates;
    "case_standalone_session_scope_and_human_log_query" >:: case_standalone_session_scope_and_human_log_query;
    "case_entries_of_text_and_json_table_formatting" >:: case_entries_of_text_and_json_table_formatting;
    QCheck_ounit.to_ounit2_test law_sort_findings_is_ordered_and_idempotent;
    QCheck_ounit.to_ounit2_test law_counts_total_matches_findings_and_layers;
    QCheck_ounit.to_ounit2_test law_human_gate_never_steers_and_planned_gates_exact;
    QCheck_ounit.to_ounit2_test law_phase_assignment_and_human_log_dedupe_idempotent;
    QCheck_ounit.to_ounit2_test law_parallel_duplication_within_turn_never_inflates_retry_loop;
    QCheck_ounit.to_ounit2_test law_filter_turns_in_window_and_after_step_pagination;
    QCheck_ounit.to_ounit2_test law_stall_wall_inflation_never_causes_cycle_outlier_or_inversion;
    QCheck_ounit.to_ounit2_test law_session_quest_partitioning_disjoint;
    QCheck_ounit.to_ounit2_test law_post_land_commit_split_conserves_commits;
    QCheck_ounit.to_ounit2_test law_effective_thresholds_monotonic_and_explicit_verbatim;
    QCheck_ounit.to_ounit2_test law_count_active_units_bounds;
    QCheck_ounit.to_ounit2_test law_auto_delegation_rejects_generic_lgtm;
  ]

let () = run_test_tt_main suite
