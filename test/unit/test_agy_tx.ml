(* agy transcripts (fast-agy-induct agy.1): Agy_tx reads an agy
   transcript.jsonl into the shared Tx.cost record + tool_events +
   author windows, with transcript_full.jsonl fallback on truncation. *)
open OUnit2

let jline fields = Yojson.Safe.to_string (`Assoc fields)
let s v = `String v

let user_line ?(step = 0) ?(trunc = false) ~ts content =
  let base = [ ("step_index", `Int step); ("source", s "USER_EXPLICIT"); ("type", s "USER_INPUT");
               ("status", s "DONE"); ("created_at", s ts); ("content", s content) ] in
  jline (if trunc then base @ [ ("truncated_fields", `List [ s "content" ]) ] else base)

let planner_line ?(step = 1) ?(model = "gemini-4-neon-medium") ?(calls = []) ?(missing_usage = false) ~ts (i, o, cr) =
  let tcs = List.map (fun (name, cmd) ->
      `Assoc [ ("name", s name); ("args", `Assoc [ ("CommandLine", s ("\"" ^ cmd ^ "\"")) ]) ]) calls in
  let base = [ ("step_index", `Int step); ("source", s "MODEL"); ("type", s "PLANNER_RESPONSE");
               ("status", s "DONE"); ("created_at", s ts); ("model", s model);
               ("tool_calls", `List tcs) ] in
  let usage = if missing_usage then [] else
    [ ("input_tokens", `Int i); ("output_tokens", `Int o); ("cache_read_tokens", `Int cr) ] in
  jline (base @ usage)

let generic_line ?(step = 2) ?(status = "DONE") ~ts content =
  jline [ ("step_index", `Int step); ("source", s "TOOL"); ("type", s "GENERIC");
          ("status", s status); ("created_at", s ts); ("content", s content) ]

let case_agy_grader_reads_cost_and_tool_events _ =
  let lines = [
    user_line ~step:0 ~ts:"2026-11-23T19:00:00Z" "Grade nd at abc1234 in quest q1, cycle 1.";
    planner_line ~step:1 ~ts:"2026-11-23T19:00:05Z" ~calls:[ ("run_command", "make check-full") ] (1000, 50, 200);
    generic_line ~step:2 ~status:"ERROR" ~ts:"2026-11-23T19:00:20Z" "exit 1";
    planner_line ~step:3 ~ts:"2026-11-23T19:00:25Z" ~calls:[] (1200, 80, 400);
  ] in
  let tx = Agy_tx.parse ~conv_id:"conv-1" (Gen.text lines) in
  assert_bool "self_checks" (Agy_tx.self_checks tx);
  assert_equal ~printer:Fun.id "conv-1" tx.conv_id;
  assert_equal ~printer:Fun.id "Grade nd at abc1234 in quest q1, cycle 1." tx.first_prompt;
  let c = Agy_tx.cost tx in
  let i = string_of_int in
  assert_equal ~printer:string_of_float 25. c.wall_s;
  assert_equal ~printer:i 1 c.tool_calls;
  assert_equal ~printer:string_of_float 15. c.tool_s;
  assert_equal ~printer:i 1 c.tool_errors;
  assert_equal ~printer:i 2 c.turns;
  assert_equal ~printer:i 2200 c.tokens_in;
  assert_equal ~printer:i 130 c.tokens_out;
  assert_equal ~printer:i 600 c.tokens_cache_read;
  assert_equal ~printer:i 0 c.tokens_cache_write;
  assert_equal ~printer:i 1680 c.context_end;
  assert_equal ~printer:Fun.id "gemini-4-neon-medium" c.model;
  assert_equal ~printer:i 1 (List.length tx.tool_events);
  let ev = List.hd tx.tool_events in
  assert_equal ~printer:Fun.id "run_command" ev.te_name;
  assert_equal ~printer:Fun.id "make check-full" ev.te_cmd_head;
  assert_bool "error flag" ev.te_error;
  assert_equal ~printer:i 1 ev.te_step

let case_truncated_fields_falls_back_to_full_transcript _ =
  let compact = [
    user_line ~step:0 ~trunc:true ~ts:"2026-11-23T19:00:00Z" "Grade nd (truncated)";
    planner_line ~step:1 ~ts:"2026-11-23T19:00:10Z" (500, 20, 0);
  ] in
  let full = [
    user_line ~step:0 ~ts:"2026-11-23T19:00:00Z" "Grade nd at abc1234 (full SHA abc1234567) in quest q1, cycle 1.";
    planner_line ~step:1 ~ts:"2026-11-23T19:00:10Z" (500, 20, 0);
  ] in
  let tx = Agy_tx.parse ~conv_id:"c-trunc" ~full_text:(Gen.text full) (Gen.text compact) in
  assert_bool "prompt came from full" (Tx.prompt_names_grade tx.first_prompt ~node:"nd" ~commit:"abc1234567")

let case_missing_usage_fails_self_check _ =
  let lines = [
    user_line ~step:0 ~ts:"2026-11-23T19:00:00Z" "Grade nd at abc1234.";
    planner_line ~step:1 ~missing_usage:true ~ts:"2026-11-23T19:00:05Z" (0, 0, 0);
  ] in
  let tx = Agy_tx.parse ~conv_id:"c-bad" (Gen.text lines) in
  assert_bool "self_checks must fail" (not (Agy_tx.self_checks tx));
  assert_equal ~printer:string_of_int 1 tx.bad_usage

let case_agy_author_window_casts_handoff_and_active_time _ =
  let lines = [
    user_line ~step:0 ~ts:"2026-11-23T19:00:00Z" "implement nd";
    planner_line ~step:1 ~ts:"2026-11-23T19:00:10Z" ~calls:[ ("run_command", "make check") ] (800, 40, 100);
    generic_line ~step:2 ~ts:"2026-11-23T19:00:25Z" "ok";
    (* end_turn gap: tool_calls=[] at 19:00:30 -> idle until 19:05:00 *)
    planner_line ~step:3 ~ts:"2026-11-23T19:00:30Z" ~calls:[] (900, 30, 100);
    planner_line ~step:4 ~ts:"2026-11-23T19:05:00Z" ~calls:[ ("run_command", "./bin/bp3 q q1 n nd e handoff --commit abc1234 --reason ok") ] (1000, 20, 100);
    generic_line ~step:5 ~ts:"2026-11-23T19:05:05Z" "{\"ok\":true,\"state\":\"handed_off\"}";
  ] in
  let tx = Agy_tx.parse ~conv_id:"auth-1" (Gen.text lines) in
  let from = Option.get (Tx.seconds "2026-11-23T19:00:00Z") in
  let upto = Option.get (Tx.seconds "2026-11-23T19:05:05Z") in
  assert_bool "casts_handoff" (Agy_tx.casts_handoff tx ~quest:"q1" ~node:"nd" ~commit:"abc1234567" ~from ~upto);
  let tm = Agy_tx.window_times tx ~from ~upto in
  assert_equal ~printer:string_of_float 305. tm.t_wall;
  (* active: [19:00:10..19:00:30] (20s) + [19:05:00..19:05:05] (5s) = 25s *)
  assert_equal ~printer:string_of_float 25. tm.t_active;
  (* tool: [19:00:10..19:00:25] (15s) + [19:05:00..19:05:05] (5s) = 20s *)
  assert_equal ~printer:string_of_float 20. tm.t_tool

let case_subagent_system_message_prompt_unwraps_and_joins _ =
  let prompt = "Grade nd at abc1234 (full SHA abc1234567) in quest q1, cycle 1.\n\nRules:\n- ok" in
  let wrapped =
    "The following is a <SYSTEM_MESSAGE> not actually sent by the user.\n\n<SYSTEM_MESSAGE>\n"
    ^ "[Message] timestamp=2026-11-23T21:06:45Z sender=parent priority=HIGH content=" ^ prompt ^ "\n</SYSTEM_MESSAGE>" in
  let compact = [
    jline [ ("step_index", `Int 0); ("source", s "SYSTEM"); ("type", s "SYSTEM_MESSAGE");
            ("status", s "DONE"); ("created_at", s "2026-11-23T19:00:00Z");
            ("content", s "The following is a <SYSTEM_MESSAGE> ... truncated");
            ("truncated_fields", `List [ s "content" ]) ];
    planner_line ~step:1 ~ts:"2026-11-23T19:00:10Z" (600, 30, 100);
  ] in
  let full = [
    jline [ ("step_index", `Int 0); ("source", s "SYSTEM"); ("type", s "SYSTEM_MESSAGE");
            ("status", s "DONE"); ("created_at", s "2026-11-23T19:00:00Z"); ("content", s wrapped) ];
    planner_line ~step:1 ~ts:"2026-11-23T19:00:10Z" (600, 30, 100);
  ] in
  let tx = Agy_tx.parse ~conv_id:"sub-1" ~full_text:(Gen.text full) (Gen.text compact) in
  assert_equal ~printer:Fun.id prompt tx.first_prompt;
  assert_bool "join_line_names" (Tx.join_line_names tx.first_prompt ~node:"nd" ~commit:"abc1234567")

let case_agy_user_steps_skips_kickoff_and_captures_mid_node_steers _ =
  let lines = [
    user_line ~step:0 ~ts:"2026-11-23T19:00:00Z" "kickoff: implement nd";
    planner_line ~step:1 ~ts:"2026-11-23T19:00:10Z" ~calls:[ ("run_command", "make check") ] (800, 40, 100);
    generic_line ~step:2 ~ts:"2026-11-23T19:00:20Z" "ok";
    user_line ~step:3 ~ts:"2026-11-23T19:01:00Z" "/compact";
    user_line ~step:4 ~ts:"2026-11-23T19:02:00Z" "mid-node steer: fix edge case";
    planner_line ~step:5 ~ts:"2026-11-23T19:02:10Z" ~calls:[ ("run_command", "./bin/bp3 q q1 n nd e handoff --commit abc1234 --reason ok") ] (900, 30, 100);
    generic_line ~step:6 ~ts:"2026-11-23T19:02:15Z" "{\"ok\":true,\"state\":\"handed_off\"}";
  ] in
  let tx = Agy_tx.parse ~conv_id:"auth-steer" (Gen.text lines) in
  (* /compact is excluded; kickoff (step 0) + mid-node steer (step 4) are recorded *)
  assert_equal ~printer:(fun xs -> String.concat "," (List.map string_of_int xs))
    [ 0; 4 ] (List.map fst tx.s_user_steps);
  let from = Option.get (Tx.seconds "2026-11-23T19:00:00Z") in
  let upto = Option.get (Tx.seconds "2026-11-23T19:02:15Z") in
  let ws = Agy_tx.assign tx [ ("nd|1", from, upto) ] in
  (* assign drops the session kickoff prompt (step 0) and keeps only mid-node steer (step 4) *)
  assert_equal ~printer:(fun xs -> String.concat "," (List.map string_of_int xs))
    [ 4 ] (List.map fst (List.hd ws).w_user_steps)

let case_agy_parse_interactions_and_ask_question_and_query_window _ =
  let ask_args = `Assoc [ ("questions", s "[{\"question\":\"Keep e resume unchanged?\"},{\"question\":\"Add latest?\"}]") ] in
  let ask_planner = jline [
      ("step_index", `Int 10); ("source", s "MODEL"); ("type", s "PLANNER_RESPONSE");
      ("status", s "DONE"); ("created_at", s "2026-11-27T12:00:10Z");
      ("tool_calls", `List [ `Assoc [ ("name", s "ask_question"); ("args", ask_args) ] ]);
    ] in
  let ask_reply_compact = jline [
      ("step_index", `Int 11); ("source", s "MODEL"); ("type", s "GENERIC");
      ("status", s "DONE"); ("created_at", s "2026-11-27T12:00:20Z");
      ("content", s "Created At: 2026-11-27\nCompleted At: 2026-11-27\nA1: trunc");
      ("truncated_fields", `List [ s "content" ]);
    ] in
  let ask_reply_full = jline [
      ("step_index", `Int 11); ("source", s "MODEL"); ("type", s "GENERIC");
      ("status", s "DONE"); ("created_at", s "2026-11-27T12:00:20Z");
      ("content", s "Created At: 2026-11-27\nCompleted At: 2026-11-27\nA1: Keep unchanged\nA2: Yes add latest");
    ] in
  let compact = [
    user_line ~step:8 ~ts:"2026-11-27T12:00:00Z" "let's red-ink warden";
    planner_line ~step:9 ~ts:"2026-11-27T12:00:05Z" ~calls:[ ("run_command", "./bin/bp3 q q1 n n1 e approve --reason ok") ] (100, 10, 0);
    generic_line ~step:9 ~ts:"2026-11-27T12:00:06Z" "ok";
    ask_planner;
    ask_reply_compact;
    user_line ~step:12 ~ts:"2026-11-27T12:00:30Z" "/compact";
    user_line ~step:15 ~ts:"2026-11-27T12:00:40Z" "lgtm ship it";
  ] in
  let full = [
    user_line ~step:8 ~ts:"2026-11-27T12:00:00Z" "let's red-ink warden";
    planner_line ~step:9 ~ts:"2026-11-27T12:00:05Z" ~calls:[ ("run_command", "./bin/bp3 q q1 n n1 e approve --reason ok") ] (100, 10, 0);
    generic_line ~step:9 ~ts:"2026-11-27T12:00:06Z" "ok";
    ask_planner;
    ask_reply_full;
    user_line ~step:12 ~ts:"2026-11-27T12:00:30Z" "/compact";
    user_line ~step:15 ~ts:"2026-11-27T12:00:40Z" "lgtm ship it";
  ] in
  let turns = Agy_tx.parse_interactions ~full_text:(Gen.text full) (Gen.text compact) in
  assert_equal ~printer:string_of_int 3 (List.length turns);
  let t0 = List.nth turns 0 and t1 = List.nth turns 1 and t2 = List.nth turns 2 in
  assert_equal ~printer:Fun.id "user_input" t0.ht_source;
  assert_equal ~printer:Fun.id "let's red-ink warden" t0.ht_human_said;
  assert_equal ~printer:Fun.id "ask_question" t1.ht_source;
  assert_equal ~printer:Fun.id "Keep e resume unchanged? | Add latest?" t1.ht_agent_asked;
  assert_equal ~printer:Fun.id "A1: Keep unchanged A2: Yes add latest" t1.ht_human_said;
  assert_equal ~printer:(String.concat ",") [ "approve" ] t1.ht_nearby_edges;
  assert_equal ~printer:Fun.id "user_input" t2.ht_source;
  assert_equal ~printer:Fun.id "lgtm ship it" t2.ht_human_said;
  (* query_window returns bounded steps strictly inside [around-w .. around+w] *)
  let win = Agy_tx.query_window ~full_text:(Gen.text full) ~around:11 ~window:1 (Gen.text compact) in
  assert_bool "window non-empty" (win <> []);
  assert_bool "all steps in [10..12]" (List.for_all (fun (q : Tx.query_step) -> q.qs_step >= 10 && q.qs_step <= 12) win);
  assert_bool "full_text resolved in query_window"
    (List.exists (fun (q : Tx.query_step) -> Tx.contains q.qs_text "Yes add latest") win)

let case_agy_unwraps_user_request_skips_wrapped_compact_and_classifies_output_assistant _ =
  let lines = [
    user_line ~step:1 ~ts:"2026-11-27T12:00:00Z"
      "<USER_REQUEST>\nlet's red-ink warden\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nThe current local time is: 2026-11-27T12:00:00Z.\n</ADDITIONAL_METADATA>";
    user_line ~step:2 ~ts:"2026-11-27T12:00:10Z"
      "<USER_REQUEST>\n/compact\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nThe current local time is: 2026-11-27T12:00:10Z.\n</ADDITIONAL_METADATA>";
    jline [ ("step_index", `Int 3); ("type", s "PLANNER_RESPONSE"); ("created_at", s "2026-11-27T12:00:20Z");
            ("output", s "summarized answer");
            ("tool_calls", `List [ `Assoc [ ("name", s "run_command"); ("args", `Assoc []) ] ]) ];
  ] in
  let text = Gen.text lines in
  let tx = Agy_tx.parse text in
  assert_equal ~printer:string_of_int 1 (List.length tx.s_user_steps);
  let turns = Agy_tx.parse_interactions text in
  assert_equal ~printer:string_of_int 1 (List.length turns);
  assert_equal ~printer:Fun.id "let's red-ink warden" (List.hd turns).ht_human_said;
  let win = Agy_tx.query_window ~around:2 ~window:1 text in
  let s1 = List.find (fun (q : Tx.query_step) -> q.qs_step = 1) win in
  let s3 = List.find (fun (q : Tx.query_step) -> q.qs_step = 3) win in
  assert_equal ~printer:Fun.id "let's red-ink warden" s1.qs_text;
  assert_equal ~printer:Fun.id "assistant" s3.qs_role;
  assert_equal ~printer:Fun.id "summarized answer" s3.qs_text

let case_claude_and_pi_parse_interactions_and_query_window _ =
  let claude_lines = [
    jline [ ("type", s "assistant"); ("timestamp", s "2026-11-27T12:00:01Z");
            ("message", `Assoc [ ("content", `List [
                `Assoc [ ("type", s "text"); ("text", s "Pick option A or B?") ];
                `Assoc [ ("type", s "tool_use"); ("id", s "tu1"); ("name", s "AskUserQuestion");
                         ("input", `Assoc [ ("questions", `List [ `Assoc [ ("question", s "Ship now?") ] ]) ]) ] ]) ]) ];
    jline [ ("type", s "user"); ("timestamp", s "2026-11-27T12:00:05Z");
            ("message", `Assoc [ ("content", `List [
                `Assoc [ ("type", s "tool_result"); ("tool_use_id", s "tu1"); ("content", s "Yes ship now") ] ]) ]) ];
    jline [ ("type", s "user"); ("timestamp", s "2026-11-27T12:00:10Z");
            ("message", `Assoc [ ("content", s "define jargon inline") ]) ];
  ] in
  let c_turns = Claude_tx.parse_interactions (Gen.text claude_lines) in
  assert_equal ~printer:string_of_int 2 (List.length c_turns);
  assert_equal ~printer:Fun.id "ask_question" (List.nth c_turns 0).ht_source;
  assert_equal ~printer:Fun.id "Ship now?" (List.nth c_turns 0).ht_agent_asked;
  assert_equal ~printer:Fun.id "Yes ship now" (List.nth c_turns 0).ht_human_said;
  assert_equal ~printer:Fun.id "define jargon inline" (List.nth c_turns 1).ht_human_said;
  let c_win = Claude_tx.query_window ~around:2 ~window:1 (Gen.text claude_lines) in
  assert_equal ~printer:string_of_int 3 (List.length c_win);
  let pi_lines = [
    jline [ ("type", s "message"); ("timestamp", s "2026-11-27T12:00:01Z");
            ("message", `Assoc [ ("role", s "assistant"); ("content", s "Ready to go?") ]) ];
    jline [ ("type", s "message"); ("timestamp", s "2026-11-27T12:00:05Z");
            ("message", `Assoc [ ("role", s "user"); ("content", s "go ahead") ]) ];
  ] in
  let p_turns = Pi_tx.parse_interactions (Gen.text pi_lines) in
  assert_equal ~printer:string_of_int 1 (List.length p_turns);
  assert_equal ~printer:Fun.id "Ready to go?" (List.hd p_turns).ht_agent_asked;
  assert_equal ~printer:Fun.id "go ahead" (List.hd p_turns).ht_human_said;
  let p_win = Pi_tx.query_window ~around:2 ~window:0 (Gen.text pi_lines) in
  assert_equal ~printer:string_of_int 1 (List.length p_win)

let case_agy_batched_planner_response_assigns_shared_te_turn _ =
  let lines = [
    user_line ~step:0 ~ts:"2026-11-30T10:00:00Z" "work";
    planner_line ~step:2920 ~ts:"2026-11-30T10:00:01Z"
      ~calls:[ ("edit_file", ""); ("edit_file", ""); ("edit_file", ""); ("edit_file", "") ] (1000, 50, 0);
    generic_line ~step:2925 ~status:"ERROR" ~ts:"2026-11-30T10:00:02Z" "err1";
    generic_line ~step:2926 ~status:"ERROR" ~ts:"2026-11-30T10:00:02Z" "err2";
    generic_line ~step:2927 ~status:"ERROR" ~ts:"2026-11-30T10:00:02Z" "err3";
    generic_line ~step:2928 ~status:"ERROR" ~ts:"2026-11-30T10:00:02Z" "err4";
    planner_line ~step:2929 ~ts:"2026-11-30T10:00:03Z" ~calls:[ ("run_command", "make check") ] (1200, 40, 0);
    generic_line ~step:2930 ~status:"DONE" ~ts:"2026-11-30T10:00:04Z" "ok";
  ] in
  let tx = Agy_tx.parse ~conv_id:"c-batch" (Gen.text lines) in
  assert_equal ~printer:(fun xs -> String.concat "," (List.map string_of_int xs))
    [ 1; 1; 1; 1; 2 ] (List.map (fun (e : Tx.tool_event) -> e.te_turn) tx.tool_events)

let case_agy_clock_skew_and_post_handoff_user_turns_never_leak_into_earlier_nodes _ =
  (* Ticket #25: a post-check-in queued USER_INPUT whose created_at skewed
     backwards into node-1's window must not fire human_steer on node-1 or node-2;
     a queued input actually delivered mid-node-2 attributes to node-2, not node-1;
     and a post-handoff input right after node-2's handoff is blocked by handoff_step. *)
  let sec ts = Option.get (Tx.seconds ts) in
  let p_ints xs = String.concat "," (List.map string_of_int xs) in
  let lines = [
    user_line ~step:1457 ~ts:"2026-12-02T21:48:31Z" "kickoff induct-yolo";
    (* node-1: steps 1458..1501, [21:48:31Z .. 22:20:00Z] *)
    planner_line ~step:1458 ~ts:"2026-12-02T21:49:00Z" ~calls:[ ("run_command", "dune build") ] (800, 40, 100);
    generic_line ~step:1459 ~ts:"2026-12-02T21:49:10Z" "ok";
    planner_line ~step:1500 ~ts:"2026-12-02T22:19:55Z"
      ~calls:[ ("run_command", "bp3 q q1 n n1 e handoff --commit aaa1111 --reason ok") ] (900, 30, 100);
    generic_line ~step:1501 ~ts:"2026-12-02T22:20:00Z" "{\"ok\":true,\"state\":\"handed_off\"}";
    (* node-2: steps 2000..2011, [22:30:00Z .. 22:50:00Z] *)
    planner_line ~step:2000 ~ts:"2026-12-02T22:35:00Z" ~calls:[ ("run_command", "dune test") ] (800, 40, 100);
    generic_line ~step:2001 ~ts:"2026-12-02T22:35:10Z" "ok";
    (* queued during node-1 (21:50:06Z) but delivered mid-node-2 at step 2005 -> belongs to node-2 *)
    user_line ~step:2005 ~ts:"2026-12-02T21:50:06Z" "queued steer delivered mid-node-2";
    planner_line ~step:2010 ~ts:"2026-12-02T22:49:55Z"
      ~calls:[ ("run_command", "bp3 q q1 n n2 e handoff --commit bbb2222 --reason ok") ] (900, 30, 100);
    generic_line ~step:2011 ~ts:"2026-12-02T22:50:00Z" "{\"ok\":true,\"state\":\"handed_off\"}";
    (* post-handoff immediate turn at step 2012 with sub-second ts still < upto+1 -> blocked by handoff_step *)
    user_line ~step:2012 ~ts:"2026-12-02T22:50:00.200Z" "immediate post-handoff note";
    (* check-in report at step 2617, then post-check-in turn at step 2618 with skewed ts inside node-1 *)
    planner_line ~step:2617 ~ts:"2026-12-02T23:52:11Z" ~calls:[] (1000, 200, 100);
    user_line ~step:2618 ~ts:"2026-12-02T21:50:06Z" "this should be the one where we build the pipeline -";
  ] in
  let tx = Agy_tx.parse ~conv_id:"b2802c8a-repro" (Gen.text lines) in
  let ws = Agy_tx.assign tx [
      ("n1|1", sec "2026-12-02T21:48:31Z", sec "2026-12-02T22:20:00Z");
      ("n2|1", sec "2026-12-02T22:30:00Z", sec "2026-12-02T22:50:00Z");
    ] in
  let w1 = List.nth ws 0 and w2 = List.nth ws 1 in
  assert_equal ~msg:"n1 gets zero leaked steers" ~printer:p_ints [] (List.map fst w1.w_user_steps);
  assert_equal ~msg:"n2 gets only mid-node step 2005 (not 2012 or 2618)" ~printer:p_ints [ 2005 ] (List.map fst w2.w_user_steps)

let law_clip_and_query_window_respect_bounds =
  let open QCheck2.Gen in
  QCheck2.Test.make ~count:200 ~name:"law_clip_and_query_window_respect_bounds"
    (triple (string_size ~gen:printable (int_range 0 2500)) (int_range 0 200) (int_range 0 10))
    (fun (raw, cap, win) ->
      let clipped = Tx.clip ~max_chars:cap raw in
      let steps = List.init 20 (fun i ->
          { Tx.qs_step = i; qs_ts = "2026-11-27T00:00:00Z"; qs_role = "user";
            qs_text = Tx.clip ~max_chars:2000 raw }) in
      let sub = Tx.filter_window ~around:10 ~window:win steps in
      String.length clipped <= cap
      && List.for_all (fun (q : Tx.query_step) ->
             q.qs_step >= 10 - win && q.qs_step <= 10 + win && String.length q.qs_text <= 2000) sub)

let case_agy_tool_result_and_ask_user_question_extracted _ =
  let ask_args = `Assoc [ ("questions", `List [ `Assoc [ ("question", s "Approve Shape slice?") ] ]) ] in
  let lines = [
    user_line ~step:1 ~ts:"2026-12-06T10:00:00Z" "/red-ink 2026-12-06-demo";
    jline [
      ("step_index", `Int 2); ("source", s "MODEL"); ("type", s "PLANNER_RESPONSE");
      ("status", s "DONE"); ("created_at", s "2026-12-06T10:00:05Z");
      ("model", s "gemini-3-pro"); ("input_tokens", `Int 400); ("output_tokens", `Int 40); ("cache_read_tokens", `Int 0);
      ("tool_calls", `List [ `Assoc [ ("name", s "AskUserQuestion"); ("args", ask_args) ] ]);
    ];
    jline [
      ("step_index", `Int 3); ("source", s "TOOL"); ("type", s "TOOL_RESULT");
      ("status", s "DONE"); ("created_at", s "2026-12-06T10:00:12Z");
      ("content", s "Created At: 2026-12-06\nCompleted At: 2026-12-06\nA1: lgtm shape looks crisp");
    ];
    jline [
      ("step_index", `Int 4); ("source", s "MODEL"); ("type", s "PLANNER_RESPONSE");
      ("status", s "DONE"); ("created_at", s "2026-12-06T10:00:15Z");
      ("model", s "gemini-3-pro"); ("input_tokens", `Int 500); ("output_tokens", `Int 30); ("cache_read_tokens", `Int 0);
      ("tool_calls", `List [ `Assoc [ ("name", s "run_command"); ("args", `Assoc [ ("CommandLine", s "\"bp3 red-ink advance 2026-12-06-demo --owner-quote lgtm\"") ]) ] ]);
    ];
    jline [
      ("step_index", `Int 5); ("source", s "TOOL"); ("type", s "TOOL_RESULT");
      ("status", s "ERROR"); ("created_at", s "2026-12-06T10:00:20Z");
      ("output", s "E_ILLEGAL_EDGE");
    ];
  ] in
  let text = Gen.text lines in
  let tx = Agy_tx.parse ~conv_id:"c-tr" text in
  assert_equal ~printer:string_of_int 2 (List.length tx.tool_events);
  assert_equal ~printer:string_of_int 1 (Agy_tx.cost tx).tool_errors;
  let ev_ok = List.nth tx.tool_events 0 and ev_err = List.nth tx.tool_events 1 in
  assert_equal ~printer:Fun.id "" ev_ok.Tx.te_err_sig;
  assert_bool "TOOL_RESULT output error populates te_err_sig"
    (Tx.contains ev_err.Tx.te_err_sig "E_ILLEGAL_EDGE");
  let turns = Agy_tx.parse_interactions text in
  assert_equal ~printer:string_of_int 2 (List.length turns);
  let t0 = List.nth turns 0 and t1 = List.nth turns 1 in
  assert_equal ~printer:string_of_int 1 t0.ht_step;
  assert_equal ~printer:Fun.id "user_input" t0.ht_source;
  assert_equal ~printer:string_of_int 3 t1.ht_step;
  assert_equal ~printer:Fun.id "ask_question" t1.ht_source;
  assert_equal ~printer:Fun.id "Approve Shape slice?" t1.ht_agent_asked;
  assert_bool "contains TOOL_RESULT answer" (Tx.contains t1.ht_human_said "lgtm shape looks crisp");
  let win = Agy_tx.query_window ~around:4 ~window:1 text in
  let s3 = List.find (fun (q : Tx.query_step) -> q.qs_step = 3) win in
  assert_equal ~printer:Fun.id "tool_result" s3.qs_role;
  assert_bool "query_window surfaces TOOL_RESULT" (Tx.contains s3.qs_text "lgtm shape looks crisp");
  let s5 = List.find (fun (q : Tx.query_step) -> q.qs_step = 5) win in
  assert_equal ~printer:Fun.id "E_ILLEGAL_EDGE" s5.qs_text

let suite =
  "agy_tx" >::: [
    "case_agy_grader_reads_cost_and_tool_events" >:: case_agy_grader_reads_cost_and_tool_events;
    "case_truncated_fields_falls_back_to_full_transcript" >:: case_truncated_fields_falls_back_to_full_transcript;
    "case_missing_usage_fails_self_check" >:: case_missing_usage_fails_self_check;
    "case_agy_author_window_casts_handoff_and_active_time" >:: case_agy_author_window_casts_handoff_and_active_time;
    "case_subagent_system_message_prompt_unwraps_and_joins" >:: case_subagent_system_message_prompt_unwraps_and_joins;
    "case_agy_user_steps_skips_kickoff_and_captures_mid_node_steers" >:: case_agy_user_steps_skips_kickoff_and_captures_mid_node_steers;
    "case_agy_parse_interactions_and_ask_question_and_query_window" >:: case_agy_parse_interactions_and_ask_question_and_query_window;
    "case_agy_unwraps_user_request_skips_wrapped_compact_and_classifies_output_assistant" >:: case_agy_unwraps_user_request_skips_wrapped_compact_and_classifies_output_assistant;
    "case_claude_and_pi_parse_interactions_and_query_window" >:: case_claude_and_pi_parse_interactions_and_query_window;
    "case_agy_batched_planner_response_assigns_shared_te_turn" >:: case_agy_batched_planner_response_assigns_shared_te_turn;
    "case_agy_clock_skew_and_post_handoff_user_turns_never_leak_into_earlier_nodes" >:: case_agy_clock_skew_and_post_handoff_user_turns_never_leak_into_earlier_nodes;
    "case_agy_tool_result_and_ask_user_question_extracted" >:: case_agy_tool_result_and_ask_user_question_extracted;
    QCheck_ounit.to_ounit2_test law_clip_and_query_window_respect_bounds;
  ]

let () = run_test_tt_main suite
