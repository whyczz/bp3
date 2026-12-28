(* pi sessions (pi-metrics reader.1): Pi_tx reads a pi session into the
   Claude_tx cost record and checks its own read. Pure: sessions are
   built here as synthetic lines, never real prompts. *)
open OUnit2

let jline fields = Yojson.Safe.to_string (`Assoc fields)
let s v = `String v

let usage ?total (i, o, cr, cw) =
  `Assoc [ ("input", `Int i); ("output", `Int o); ("cacheRead", `Int cr); ("cacheWrite", `Int cw);
           ("reasoning", `Int 0); ("totalTokens", `Int (Option.value total ~default:(i + o + cr + cw)));
           ("cost", `Assoc [ ("total", `Float 0.01) ]) ]

let header id = jline [ ("type", s "session"); ("version", `Int 3); ("id", s id);
                        ("timestamp", s "2026-11-21T12:00:00.000Z"); ("cwd", s "/r") ]
let msg ~id ~ts m = jline [ ("type", s "message"); ("id", s id); ("parentId", `Null); ("timestamp", s ts); ("message", `Assoc m) ]
let user ~ts text = msg ~id:"u1" ~ts [ ("role", s "user"); ("content", s text) ]
let assistant ?(model = "gpt-6.1-sol") ?(calls = []) ?u ~id ~ts counts =
  msg ~id ~ts ([ ("role", s "assistant"); ("model", s model); ("provider", s "openai"); ("durationMs", `Int 900);
                 ("content", `List (`Assoc [ ("type", s "text"); ("text", s "ok") ]
                                    :: List.map (fun c -> `Assoc [ ("type", s "toolCall"); ("id", s c); ("name", s "bash");
                                                                   ("arguments", `Assoc [ ("command", s "make check-full") ]) ]) calls)) ]
               @ [ ("usage", Option.value u ~default:(usage counts)) ])
let result ~ts call = msg ~id:("r" ^ call) ~ts [ ("role", s "toolResult"); ("toolCallId", s call); ("toolName", s "bash");
                                                ("content", `List []); ("isError", `Bool false) ]
let usage_entry ~ts counts = jline [ ("type", s "usage"); ("id", s "ue1"); ("parentId", `Null); ("timestamp", s ts);
                                     ("kind", s "cache_warm"); ("model", s "gpt-6.1-sol"); ("usage", usage counts) ]

let grader = [
  header "g1";
  msg ~id:"sys" ~ts:"2026-11-21T12:00:00.100Z" [ ("role", s "system"); ("content", s "") ];
  user ~ts:"2026-11-21T12:00:01.000Z" "Grade nd at abc1234.";
  assistant ~id:"a1" ~ts:"2026-11-21T12:00:05.000Z" ~calls:[ "t1" ] (100, 10, 0, 0);
  result ~ts:"2026-11-21T12:00:40.000Z" "t1";
  usage_entry ~ts:"2026-11-21T12:00:41.000Z" (0, 0, 50, 0);
  assistant ~id:"a2" ~ts:"2026-11-21T12:00:43.500Z" (120, 5, 0, 0) ]

let case_a_pi_session_reads_into_the_claude_cost_record _ =
  let tx = Pi_tx.parse (Gen.text grader) in
  assert_equal ~printer:Fun.id "g1" tx.session;
  assert_equal ~printer:Fun.id "/r" tx.cwd;
  assert_equal ~printer:Fun.id "Grade nd at abc1234." tx.first_prompt;
  assert_equal ~printer:Fun.id "2026-11-21T12:00:01.000Z" tx.first_ts;
  assert_equal ~printer:Fun.id "2026-11-21T12:00:43.500Z" tx.last_ts;
  assert_equal [ ("t1", 4) ] tx.tool_calls;
  let c = Pi_tx.cost tx in
  let i = string_of_int in
  assert_equal ~printer:string_of_float 42.5 c.wall_s;
  assert_equal ~printer:i 1 c.tool_calls;
  assert_equal ~printer:string_of_float 35. c.tool_s;   (* toolCall 12:00:05 to its toolResult 12:00:40 (measure.1) *)
  assert_equal ~printer:i 220 c.tokens_in;
  assert_equal ~printer:i 15 c.tokens_out;
  assert_equal ~printer:i 50 c.tokens_cache_read;       (* the usage entry counts, as in pi's own totals *)
  assert_equal ~printer:i 0 c.tokens_cache_write;
  assert_equal ~printer:i 125 c.context_end;            (* the last assistant's prompt plus its output, as Claude's *)
  assert_equal ~printer:Fun.id "gpt-6.1-sol" c.model;
  assert_bool "self-checks" (Pi_tx.self_checks tx)

let case_self_check_fails_on_a_bad_total_a_missing_count_or_an_unpaired_call _ =
  let swap i line l = List.mapi (fun j x -> if j = i then line else x) l in
  let off_by_one = swap 6 (assistant ~id:"a2" ~ts:"2026-11-21T12:00:43.500Z" ~u:(usage ~total:126 (120, 5, 0, 0)) (120, 5, 0, 0)) grader in
  let missing = swap 6 (assistant ~id:"a2" ~ts:"2026-11-21T12:00:43.500Z"
                          ~u:(`Assoc [ ("input", `Int 120); ("cacheRead", `Int 0); ("cacheWrite", `Int 0); ("totalTokens", `Int 120) ])
                          (120, 0, 0, 0)) grader in
  let unpaired = List.filteri (fun j _ -> j <> 4) grader in
  (* an assistant message always carries usage: one without any is a bad read *)
  let absent = swap 6 (msg ~id:"a2" ~ts:"2026-11-21T12:00:43.500Z"
                         [ ("role", s "assistant"); ("model", s "gpt-6.1-sol"); ("content", `List []) ]) grader in
  List.iter (fun (name, lines) ->
      let tx = Pi_tx.parse (Gen.text lines) in
      assert_bool name (not (Pi_tx.self_checks tx)))
    [ ("total off by one", off_by_one); ("a count missing", missing); ("a call with no result", unpaired);
      ("no usage at all", absent) ];
  assert_equal ~printer:string_of_int 1 (Pi_tx.parse (Gen.text absent)).bad_usage;
  (* a bad line never counts as zero spend: it is left out and flagged *)
  let tx = Pi_tx.parse (Gen.text off_by_one) in
  assert_equal ~printer:string_of_int 1 tx.bad_usage;
  assert_equal ~printer:string_of_int 100 (Pi_tx.cost tx).tokens_in

let case_junk_lines_are_skipped_never_read_as_zero _ =
  let tx = Pi_tx.parse (Gen.text (grader @ [ "not json"; "[1,2]"; "" ])) in
  assert_equal ~printer:string_of_int 2 tx.skipped_lines;
  assert_equal ~printer:string_of_int 220 (Pi_tx.cost tx).tokens_in;
  assert_bool "still self-checks" (Pi_tx.self_checks tx)

let case_model_ok_knows_four_families_and_nothing_else _ =
  List.iter (fun m -> assert_bool m (Metrics.model_ok m))
    [ "gpt-6.1-sol"; "claude-opus-5-5"; "claude-opus-4-6[1m]"; "claude-sonnet-4-6-1m";
      "gemini-3-pro"; "gemini-4-neon"; "grok-5"; "carbon"; "astra"; "neon";
      "neon-medium"; "carbon-high"; "astra-low"; "unknown"; "other" ];
  List.iter (fun m -> assert_bool m (not (Metrics.model_ok m)))
    [ "sk-proj-abc"; "GPT-6"; "gpt 6"; "gpt-"; "claude-[1m]"; "unknown[1m]";
      "other[1m]"; "[1m]"; "claude-opus[2m]"; "claude-opus[1m][1m]";
      "openai/gpt-6"; "claude-opus/1m"; "carbon 1m"; "mlx-local-qwen"; "gpt-6\nsecret" ];
  let tx = Pi_tx.parse (Gen.text [ header "g2"; user ~ts:"2026-11-21T12:00:01.000Z" "x";
                                   assistant ~model:"mlx-local-qwen" ~id:"a1" ~ts:"2026-11-21T12:00:02.000Z" (1, 1, 0, 0) ]) in
  assert_equal ~printer:Fun.id "other" (Pi_tx.cost tx).model

(* law: for any assistant usages, the cost sums are the sums of the
   lines, and corrupting any one total fails the self-check *)
let law_cost_sums_the_lines_and_one_bad_total_fails_the_check =
  let gen = QCheck2.Gen.(pair (list_size (int_range 1 8) (quad (int_range 0 9999) (int_range 0 999) (int_range 0 9999) (int_range 0 999)))
                              nat) in
  QCheck2.Test.make ~count:300 ~name:"law_cost_sums_the_lines_and_one_bad_total_fails_the_check" gen
    (fun (counts, k) ->
       let line ?total j c = assistant ~id:(Printf.sprintf "a%d" j) ~ts:(Printf.sprintf "2026-11-21T12:00:%02d.000Z" (j + 2))
           ~u:(usage ?total c) c in
       let good = header "g" :: user ~ts:"2026-11-21T12:00:01.000Z" "x" :: List.mapi (fun j c -> line j c) counts in
       let tx = Pi_tx.parse (Gen.text good) in
       let c = Pi_tx.cost tx in
       let sum f = List.fold_left (fun acc q -> acc + f q) 0 counts in
       let bad_at = k mod List.length counts in
       let bad = header "g" :: user ~ts:"2026-11-21T12:00:01.000Z" "x"
                 :: List.mapi (fun j ((i, o, cr, cw) as q) -> if j = bad_at then line ~total:(i + o + cr + cw + 1) j q else line j q) counts in
       Pi_tx.self_checks tx
       && c.tokens_in = sum (fun (i, _, _, _) -> i) && c.tokens_out = sum (fun (_, o, _, _) -> o)
       && c.tokens_cache_read = sum (fun (_, _, cr, _) -> cr) && c.tokens_cache_write = sum (fun (_, _, _, cw) -> cw)
       && not (Pi_tx.self_checks (Pi_tx.parse (Gen.text bad))))

let case_pi_records_user_steps _ =
  let lines = grader @ [ user ~ts:"2026-11-21T12:00:50.000Z" "steer: check edge case" ] in
  let tx = Pi_tx.parse (Gen.text lines) in
  assert_equal ~printer:(fun xs -> String.concat "," (List.map string_of_int xs))
    [ 3; 8 ] (List.map fst tx.s_user_steps)

let case_pi_parallel_tool_calls_share_te_turn _ =
  let err_result ~ts call =
    msg ~id:("r" ^ call) ~ts [ ("role", s "toolResult"); ("toolCallId", s call); ("toolName", s "bash");
                               ("content", `List []); ("isError", `Bool true) ] in
  let lines = [
    header "g-par";
    user ~ts:"2026-11-21T12:00:01.000Z" "work";
    assistant ~id:"a1" ~ts:"2026-11-21T12:00:05.000Z" ~calls:[ "t1"; "t2"; "t3"; "t4" ] (100, 10, 0, 0);
    err_result ~ts:"2026-11-21T12:00:06.000Z" "t1";
    err_result ~ts:"2026-11-21T12:00:06.000Z" "t2";
    err_result ~ts:"2026-11-21T12:00:06.000Z" "t3";
    err_result ~ts:"2026-11-21T12:00:06.000Z" "t4";
    assistant ~id:"a2" ~ts:"2026-11-21T12:00:07.000Z" ~calls:[ "t5" ] (120, 5, 0, 0);
    result ~ts:"2026-11-21T12:00:08.000Z" "t5";
  ] in
  let tx = Pi_tx.parse (Gen.text lines) in
  assert_equal ~printer:(fun xs -> String.concat "," (List.map string_of_int xs))
    [ 1; 1; 1; 1; 2 ] (List.map (fun (e : Tx.tool_event) -> e.te_turn) tx.tool_events);
  assert_bool "non-error tool_event has empty te_err_sig"
    ((List.nth tx.tool_events 4).Tx.te_err_sig = "");
  (* Ticket #157: distinct Pi red probes under shared prefix yield distinct te_err_sig *)
  let p_lines = [
    header "g-red";
    user ~ts:"2026-11-21T12:00:01.000Z" "grade";
    msg ~id:"a1" ~ts:"2026-11-21T12:00:02.000Z" [
      ("role", s "assistant"); ("model", s "claude-sonnet-4-6");
      ("content", `List [ `Assoc [ ("type", s "toolCall"); ("id", s "c1"); ("name", s "bash");
                                   ("arguments", `Assoc [ ("command", s "bash -c 'run probe 1'") ]) ] ]);
      ("usage", `Assoc [ ("input", `Int 10); ("output", `Int 5); ("cacheRead", `Int 0); ("cacheWrite", `Int 0); ("totalTokens", `Int 15) ]) ];
    msg ~id:"r1" ~ts:"2026-11-21T12:00:03.000Z" [
      ("role", s "toolResult"); ("toolCallId", s "c1"); ("toolName", s "bash");
      ("content", `List [ `Assoc [ ("type", s "text"); ("text", s "FAIL: test_one expected 1 got 2") ] ]);
      ("isError", `Bool true) ];
    msg ~id:"a2" ~ts:"2026-11-21T12:00:04.000Z" [
      ("role", s "assistant"); ("model", s "claude-sonnet-4-6");
      ("content", `List [ `Assoc [ ("type", s "toolCall"); ("id", s "c2"); ("name", s "bash");
                                   ("arguments", `Assoc [ ("command", s "bash -c 'run probe 2'") ]) ] ]);
      ("usage", `Assoc [ ("input", `Int 10); ("output", `Int 5); ("cacheRead", `Int 0); ("cacheWrite", `Int 0); ("totalTokens", `Int 15) ]) ];
    msg ~id:"r2" ~ts:"2026-11-21T12:00:05.000Z" [
      ("role", s "toolResult"); ("toolCallId", s "c2"); ("toolName", s "bash");
      ("content", `List [ `Assoc [ ("type", s "text"); ("text", s "FAIL: test_two expected true got false") ] ]);
      ("isError", `Bool true) ];
  ] in
  let ptx = Pi_tx.parse (Gen.text p_lines) in
  assert_equal ~printer:string_of_int 2 (List.length ptx.tool_events);
  let e1 = List.nth ptx.tool_events 0 and e2 = List.nth ptx.tool_events 1 in
  assert_bool "pi error sigs non-empty and distinct"
    (e1.Tx.te_err_sig <> "" && e2.Tx.te_err_sig <> "" && e1.Tx.te_err_sig <> e2.Tx.te_err_sig)

let bash_call ~id ~ts ~call_id ~cmd (i, o, cr, cw) =
  msg ~id ~ts [
    ("role", s "assistant"); ("model", s "claude-sonnet-4-6");
    ("content", `List [ `Assoc [ ("type", s "toolCall"); ("id", s call_id); ("name", s "bash");
                                 ("arguments", `Assoc [ ("command", s cmd) ]) ] ]);
    ("usage", `Assoc [ ("input", `Int i); ("output", `Int o); ("cacheRead", `Int cr);
                       ("cacheWrite", `Int cw); ("totalTokens", `Int (i + o + cr + cw)) ]) ]

let tool_result_text ~id ~ts ~call_id ~name ?(is_err = false) txt =
  msg ~id ~ts [
    ("role", s "toolResult"); ("toolCallId", s call_id); ("toolName", s name);
    ("content", `List [ `Assoc [ ("type", s "text"); ("text", s txt) ] ]);
    ("isError", `Bool is_err) ]

let case_pi_casts_handoff_and_assign_non_overlapping _ =
  let sha = "abcdef1234567890" in
  let lines = [
    header "auth-1";
    user ~ts:"2026-11-21T12:00:00.000Z" "run quest";
    bash_call ~id:"a1" ~ts:"2026-11-21T12:00:05.000Z" ~call_id:"c1"
      ~cmd:"bp3 q demo n n1 e handoff --commit $SHA --reason ok" (100, 20, 10, 0);
    tool_result_text ~id:"r1" ~ts:"2026-11-21T12:00:06.000Z" ~call_id:"c1" ~name:"bash"
      ("{\"ok\":true,\"state\":\"handed_off\",\"commit\":\"" ^ sha ^ "\"}");
    bash_call ~id:"a2" ~ts:"2026-11-21T12:00:20.000Z" ~call_id:"c2"
      ~cmd:"bp3 q demo n n1 e handoff --commit 9999999999 --reason c2" (200, 30, 0, 0);
    tool_result_text ~id:"r2" ~ts:"2026-11-21T12:00:21.000Z" ~call_id:"c2" ~name:"bash"
      "{\"ok\":true,\"state\":\"handed_off\"}";
  ] in
  let tx = Pi_tx.parse (Gen.text lines) in
  let t0 = Option.get (Tx.seconds "2026-11-21T12:00:00.000Z") in
  let t1 = Option.get (Tx.seconds "2026-11-21T12:00:10.000Z") in
  let t2 = Option.get (Tx.seconds "2026-11-21T12:00:25.000Z") in
  assert_bool "matches handoff via toolResult JSON"
    (Pi_tx.casts_handoff tx ~quest:"demo" ~node:"n1" ~commit:sha ~from:t0 ~upto:t1);
  assert_bool "does not match wrong node"
    (not (Pi_tx.casts_handoff tx ~quest:"demo" ~node:"n2" ~commit:sha ~from:t0 ~upto:t1));
  assert_bool "rejects handed_off result reporting a different commit"
    (not (Pi_tx.casts_handoff tx ~quest:"demo" ~node:"n1" ~commit:"deadbeef00000000" ~from:t0 ~upto:t1));
  let ws = Pi_tx.assign tx [ ("w1", t0, t1); ("w2", t0, t2) ] in
  assert_equal 2 (List.length ws);
  let w1 = List.nth ws 0 and w2 = List.nth ws 1 in
  let c1 = Pi_tx.author_cost w1.w_entries w1.w_tools w1.w_errors in
  let c2 = Pi_tx.author_cost w2.w_entries w2.w_tools w2.w_errors in
  assert_equal ~printer:string_of_int 100 c1.tokens_in;
  assert_equal ~printer:string_of_int 200 c2.tokens_in;
  let tm = Pi_tx.window_times tx ~from:t0 ~upto:t1 in
  assert_bool "wall_s positive" (tm.t_wall >= 9.9)

let case_pi_bad_usage_locality _ =
  let bad_a =
    msg ~id:"b1" ~ts:"2026-11-21T12:00:15.000Z" [
      ("role", s "assistant"); ("model", s "claude-sonnet-4-6");
      ("content", `List []);
      ("usage", `Assoc [ ("input", `Int 10); ("output", `Int 5); ("cacheRead", `Int 0);
                         ("cacheWrite", `Int 0); ("totalTokens", `Int 999) ]) ] in
  let lines = [
    header "bad-loc";
    user ~ts:"2026-11-21T12:00:00.000Z" "go";
    assistant ~id:"a1" ~ts:"2026-11-21T12:00:05.000Z" (50, 10, 0, 0);
    bad_a;
  ] in
  let tx = Pi_tx.parse (Gen.text lines) in
  let t0 = Option.get (Tx.seconds "2026-11-21T12:00:00.000Z") in
  let t1 = Option.get (Tx.seconds "2026-11-21T12:00:10.000Z") in
  let t2 = Option.get (Tx.seconds "2026-11-21T12:00:20.000Z") in
  let ws = Pi_tx.assign tx [ ("w1", t0, t1); ("w2", t1, t2) ] in
  assert_equal ~printer:string_of_int 0 (List.nth ws 0).w_bad;
  assert_equal ~printer:string_of_int 1 (List.nth ws 1).w_bad

let case_pi_parse_interactions_ask_question _ =
  let ask_call ~id ~ts ~call_id ~prompt =
    msg ~id ~ts [
      ("role", s "assistant"); ("model", s "claude-sonnet-4-6");
      ("content", `List [ `Assoc [ ("type", s "toolCall"); ("id", s call_id); ("name", s "ask_question");
                                   ("arguments", `Assoc [ ("prompt", s prompt) ]) ] ]);
      ("usage", `Assoc [ ("input", `Int 10); ("output", `Int 5); ("cacheRead", `Int 0);
                         ("cacheWrite", `Int 0); ("totalTokens", `Int 15) ]) ] in
  let lines = [
    header "ask-1";
    user ~ts:"2026-11-21T12:00:01.000Z" "review";
    ask_call ~id:"a1" ~ts:"2026-11-21T12:00:02.000Z" ~call_id:"q1" ~prompt:"Pick lane?";
    ask_call ~id:"a2" ~ts:"2026-11-21T12:00:03.000Z" ~call_id:"q2" ~prompt:"Canceled one?";
    ask_call ~id:"a3" ~ts:"2026-11-21T12:00:04.000Z" ~call_id:"q3" ~prompt:"Headless one?";
    tool_result_text ~id:"r2" ~ts:"2026-11-21T12:00:05.000Z" ~call_id:"q2" ~name:"ask_question"
      "{\"answered\":false,\"reason\":\"canceled\"}";
    tool_result_text ~id:"r1" ~ts:"2026-11-21T12:00:06.000Z" ~call_id:"q1" ~name:"ask_question"
      "{\"answered\":true,\"selection\":\"standard\"}";
    tool_result_text ~id:"r3" ~ts:"2026-11-21T12:00:07.000Z" ~call_id:"q3" ~name:"ask_question"
      "{\"answered\":false,\"reason\":\"headless\"}";
    ask_call ~id:"a4" ~ts:"2026-11-21T12:00:08.000Z" ~call_id:"q4" ~prompt:"Freeform?";
    tool_result_text ~id:"r4" ~ts:"2026-11-21T12:00:09.000Z" ~call_id:"q4" ~name:"ask_question"
      "{\"answered\":true,\"selection\":\"custom\",\"freeform\":\"lgtm ship it\"}";
    ask_call ~id:"a5" ~ts:"2026-11-21T12:00:10.000Z" ~call_id:"q5" ~prompt:"Errored?";
    tool_result_text ~id:"r5" ~ts:"2026-11-21T12:00:11.000Z" ~call_id:"q5" ~name:"ask_question" ~is_err:true
      "{\"answered\":true,\"selection\":\"ignored\"}";
  ] in
  let turns = Pi_tx.parse_interactions (Gen.text lines) in
  assert_equal ~printer:string_of_int 3 (List.length turns);
  let t1 = List.nth turns 1 and t2 = List.nth turns 2 in
  assert_equal "ask_question" t1.ht_source;
  assert_equal "Pick lane?" t1.ht_agent_asked;
  assert_equal "standard" t1.ht_human_said;
  assert_equal "ask_question" t2.ht_source;
  assert_equal "lgtm ship it" t2.ht_human_said

let law_assign_never_double_counts_entries =
  QCheck2.Test.make ~count:40 ~name:"Pi_tx.assign never double-counts entries across overlapping windows"
    QCheck2.Gen.(list_size (int_range 1 8) (int_range 1 50))
    (fun inputs ->
       let lines =
         header "qcheck"
         :: user ~ts:"2026-11-21T12:00:00.000Z" "go"
         :: List.mapi (fun i inp ->
                let ts = Printf.sprintf "2026-11-21T12:00:%02d.000Z" (i + 1) in
                assistant ~id:("a" ^ string_of_int i) ~ts (inp, 1, 0, 0))
              inputs in
       let tx = Pi_tx.parse (Gen.text lines) in
       let t0 = Option.get (Tx.seconds "2026-11-21T12:00:00.000Z") in
       let t_mid = Option.get (Tx.seconds "2026-11-21T12:00:04.000Z") in
       let t_end = Option.get (Tx.seconds "2026-11-21T12:00:59.000Z") in
       let ws = Pi_tx.assign tx [ ("w1", t0, t_mid); ("w2", t0, t_end) ] in
       let assigned = List.fold_left (fun acc (w : Pi_tx.window_spend) -> acc + List.length w.w_entries) 0 ws in
       assigned = List.length tx.entries)

let case_pi_codemode_casts_handoff _ =
  let cm_call ~id ~ts ~call_id ~code =
    msg ~id ~ts [
      ("role", s "assistant"); ("model", s "claude-sonnet-4-6");
      ("content", `List [ `Assoc [ ("type", s "toolCall"); ("id", s call_id); ("name", s "codemode");
                                   ("arguments", `Assoc [ ("code", s code) ]) ] ]);
      ("usage", `Assoc [ ("input", `Int 100); ("output", `Int 25); ("cacheRead", `Int 0);
                         ("cacheWrite", `Int 0); ("totalTokens", `Int 125) ]) ] in
  let lines = [
    header "cm-ho";
    user ~ts:"2026-12-11T10:00:00.000Z" "work";
    cm_call ~id:"a1" ~ts:"2026-12-11T10:00:05.000Z" ~call_id:"c1"
      ~code:"await tools.bash({ command: 'bp3 q q-cm n n1 e handoff --commit deadbeef --reason ok' })";
    tool_result_text ~id:"r1" ~ts:"2026-12-11T10:00:06.000Z" ~call_id:"c1" ~name:"codemode"
      "{\"ok\":true,\"commit\":\"deadbeef123456\"}";
  ] in
  let tx = Pi_tx.parse (Gen.text lines) in
  let t0 = Option.get (Tx.seconds "2026-12-11T10:00:00.000Z") in
  let t1 = Option.get (Tx.seconds "2026-12-11T10:00:10.000Z") in
  assert_bool "codemode handoff detected by Pi_tx.casts_handoff"
    (Pi_tx.casts_handoff tx ~quest:"q-cm" ~node:"n1" ~commit:"deadbeef123456" ~from:t0 ~upto:t1);
  (* Distinct codemode scripts sharing an 80-char prefix get distinct te_cmd_head hashes *)
  let pfx = "const desk = \"/tmp/bp3-desks/bp3-3951d199/quests/2026-12-11-cross-repo-depends-on\";\n" in
  let lines2 = [
    header "cm-head";
    user ~ts:"2026-12-11T10:00:00.000Z" "work";
    cm_call ~id:"a1" ~ts:"2026-12-11T10:00:01.000Z" ~call_id:"c1" ~code:(pfx ^ "return 1;");
    tool_result_text ~id:"r1" ~ts:"2026-12-11T10:00:02.000Z" ~call_id:"c1" ~name:"codemode" "err1";
    cm_call ~id:"a2" ~ts:"2026-12-11T10:00:03.000Z" ~call_id:"c2" ~code:(pfx ^ "return 2;");
    tool_result_text ~id:"r2" ~ts:"2026-12-11T10:00:04.000Z" ~call_id:"c2" ~name:"codemode" "err2";
    cm_call ~id:"a3" ~ts:"2026-12-11T10:00:05.000Z" ~call_id:"c3" ~code:(pfx ^ "return 1;");
    tool_result_text ~id:"r3" ~ts:"2026-12-11T10:00:06.000Z" ~call_id:"c3" ~name:"codemode" "err3";
  ] in
  let tx2 = Pi_tx.parse (Gen.text lines2) in
  let heads = List.map (fun (e : Tx.tool_event) -> e.te_cmd_head) tx2.tool_events in
  assert_equal 3 (List.length heads);
  assert_bool "same codemode script gets same hash" (List.nth heads 0 = List.nth heads 2);
  assert_bool "different codemode scripts sharing prefix get different hashes"
    (List.nth heads 0 <> List.nth heads 1)

let cm_call ~id ~ts ~call_id ~code =
  msg ~id ~ts [
    ("role", s "assistant"); ("model", s "claude-sonnet-4-6");
    ("content", `List [ `Assoc [ ("type", s "toolCall"); ("id", s call_id); ("name", s "codemode");
                                 ("arguments", `Assoc [ ("code", s code) ]) ] ]);
    ("usage", `Assoc [ ("input", `Int 100); ("output", `Int 25); ("cacheRead", `Int 0);
                       ("cacheWrite", `Int 0); ("totalTokens", `Int 125) ]) ]

let case_stored_helper_handoff _ =
  let sha = "820c14ab7b401727254ed3b5c3931d2acaf60fe1" in
  let at time = "2026-12-15T19:14:" ^ time ^ "Z" in
  let edge time e c =
    ("nd", { Metrics.e_ts = at time; e_edge = e; e_cycle = 1; e_commit = c; e_to = ""; e_decider = ""; e_mechanical = false; e_session_id = None; e_skip_verify = None }) in
  let edges = [ edge "00" "create" None; edge "04" "handoff" (Some sha) ] in
  let run = "grade-nd-c1-a1" in
  let child ?(quest = "q") ?(commit = sha) () =
    let cwd = Layout.run_desk_dir "/tmp/desks" quest "nd" run in
    let tx = Pi_tx.parse (Gen.text [
        jline [ ("type", s "session"); ("id", s "grader"); ("cwd", s cwd) ];
        user ~ts:(at "04.735") ("Grade nd [craft] at 820c14a (full SHA " ^ commit ^ ")");
      ]) in
    Metrics_io.Pi_s ("child", tx) in
  let receipt ?(node = "nd") ?(commit = sha) ?(desk = run) ?(ok = true) () =
    let job = jline [ ("ok", `Bool ok); ("job_id", s "bp3-job-4");
                      ("session_ids", `List [s "grader"]) ] in
    Yojson.Safe.to_string (`List [s node; s commit; s desk; s job]) in
  let code = "await eval(load('handSE'))(4,'fix(pi): bind evidence')" in
  let pair ?(cmd = code) ?(start = "03.979") ?(stop = "04.541") ?(is_err = false)
      ?(tool = "codemode") ?(out = receipt ()) id =
    let call = cm_call ~id ~ts:(at start) ~call_id:id ~code:cmd in
    let block text = `Assoc [ ("type", s "text"); ("text", s text) ] in
    let res = msg ~id:("r" ^ id) ~ts:(at stop) [
        ("role", s "toolResult"); ("toolCallId", s id); ("toolName", s tool);
        ("content", `List [ block "Script completed\nWall time 0.6 seconds\nOutput:\n"; block out ]);
        ("isError", `Bool is_err) ] in
    [call; res] in
  let author id lines =
    Metrics_io.Pi_s (id, Pi_tx.parse (Gen.text
      ([header id; user ~ts:(at "00") "work"] @ lines @ [user ~ts:(at "04.800") "next"]))) in
  let collect sessions = Hashtbl.find (Metrics_io.author_pass "q" edges sessions) "nd" in
  let lines = pair "c1" in
  let a = author "author" lines and g = child () in
  let samples, traces, tally = collect [a; g] in
  assert_equal ~msg:"stored helper measured" ~printer:string_of_int 1 tally.authored;
  assert_bool "author usage attributed once" (List.exists (fun (m : Metrics.sample) ->
      m.metric = "author.tokens_in" && m.value = 100. && m.run = "pi:author") samples);
  assert_equal [] (List.hd traces).Tx.jt_user_steps;
  let missing label sessions =
    let batch, _, t = collect sessions in
    assert_bool label (batch = [] && t.author_missing = 1) in
  List.iter (fun (label, bad) -> missing label [author "a" bad; g]) [
    "wrong node", pair ~out:(receipt ~node:"other" ()) "x";
    "short SHA", pair ~out:(receipt ~commit:"820c14a" ()) "x";
    "same prefix", pair ~out:(receipt ~commit:("820c14a" ^ String.make 33 '0') ()) "x";
    "wrong cycle", pair ~out:(receipt ~desk:"grade-nd-c2-a1" ()) "x";
    "wrong run", pair ~out:(receipt ~desk:"grade-nd-c1-a2" ()) "x";
    "job failed", pair ~out:(receipt ~ok:false ()) "x";
    "tool error", pair ~is_err:true "x";
    "wrong tool", pair ~tool:"bash" "x";
    "read-back", pair ~cmd:"text(load('handSE'))" "x";
    "diff", pair ~out:("+" ^ receipt ()) "x";
    "two receipts", pair ~out:(receipt () ^ "\n" ^ receipt ()) "x";
    "earlier in author window", pair ~stop:"03.990" "x";
    "reversed", pair ~start:"04.800" "x";
    "duplicate call", List.hd lines :: lines;
    "duplicate result", lines @ List.tl lines;
    "result before call", List.tl lines @ lines;
    "grade edge", pair ~cmd:(code ^ "; bp3 q q n nd e grade --verdict ship") "x";
    "unpaired", [List.hd lines];
    "stale replay", pair ~start:"05.000" ~stop:"05.030" "x";
  ];
  missing "absent child" [a];
  missing "duplicate child id" [a; g; g];
  missing "wrong quest" [a; child ~quest:"other" ()];
  missing "wrong grade" [a; child ~commit:"820c14a" ()];
  List.iter (fun sessions ->
      let batch, _, t = collect sessions in
      assert_bool "competing receipts" (batch = [] && t.author_ambiguous = 1))
    [[a; author "other" lines; g]; [author "a" (lines @ pair "c2"); g]]

let case_pi_codemode_helper_receipt_attribution_and_negatives _ =
  let sha1 = "abcdef1234567890abcdef1234567890abcdef12" in
  let sha2 = "1234567890abcdef1234567890abcdef12345678" in
  let t0 = Option.get (Tx.seconds "2026-12-12T10:00:00.000Z") in
  let t1 = Option.get (Tx.seconds "2026-12-12T10:00:10.000Z") in
  (* 1. Helper-composed code-node handoff with multi-line stdout + user step right after handoff *)
  let helper_lines = [
    header "cm-helper";
    user ~ts:"2026-12-12T10:00:00.000Z" "run quest";
    cm_call ~id:"a1" ~ts:"2026-12-12T10:00:05.000Z" ~call_id:"c1"
      ~code:"await handoffNode(node, sha);";
    tool_result_text ~id:"r1" ~ts:"2026-12-12T10:00:06.000Z" ~call_id:"c1" ~name:"codemode"
      ("committed " ^ sha1 ^ "\n"
       ^ "{\"ok\":true,\"quest\":\"q-help\",\"node\":\"n-code\",\"kind\":\"code\",\"state\":\"handed_off\",\"cycle\":1,\"commit\":\"" ^ sha1 ^ "\"}");
    user ~ts:"2026-12-12T10:00:10.500Z" "next node please";
  ] in
  let tx_help = Pi_tx.parse (Gen.text helper_lines) in
  assert_bool "helper-composed codemode handoff attributes via receipt"
    (Pi_tx.casts_handoff tx_help ~quest:"q-help" ~node:"n-code" ~commit:sha1 ~from:t0 ~upto:t1);
  assert_bool "rejects wrong commit on helper receipt"
    (not (Pi_tx.casts_handoff tx_help ~quest:"q-help" ~node:"n-code" ~commit:sha2 ~from:t0 ~upto:t1));
  (* Pi_tx.assign finds handoff_step via result_is_handoff_receipt so post-handoff user msg is excluded *)
  let ws_help = Pi_tx.assign tx_help [ ("n-code#1", t0, t1) ] in
  assert_equal ~printer:string_of_int 0 (List.length (List.nth ws_help 0).w_user_steps);
  (* 2. Direct / research / explore auto-land handoff receipt *)
  let direct_lines = [
    header "cm-direct";
    user ~ts:"2026-12-12T10:00:00.000Z" "run direct";
    cm_call ~id:"a1" ~ts:"2026-12-12T10:00:05.000Z" ~call_id:"c1"
      ~code:"await runHelper('handoff');";
    tool_result_text ~id:"r1" ~ts:"2026-12-12T10:00:06.000Z" ~call_id:"c1" ~name:"codemode"
      ("{\"ok\":true,\"quest\":\"q-help\",\"node\":\"n-dir\",\"kind\":\"direct\",\"state\":\"landed\",\"fin\":\"node_fin\",\"commit\":\"" ^ sha2 ^ "\"}");
  ] in
  let tx_dir = Pi_tx.parse (Gen.text direct_lines) in
  assert_bool "direct auto-land receipt attributes"
    (Pi_tx.casts_handoff tx_dir ~quest:"q-help" ~node:"n-dir" ~commit:sha2 ~from:t0 ~upto:t1);
  (* 3. Negative cases: read-only bp3 q n r, code-node e grade --verdict ship, e land, git show diff, and errored result *)
  let negatives = [
    ("read-only bp3 q n r with revisions/grades",
     "await inspectNode(node);",
     "{\"ok\":true,\"quest\":\"q-help\",\"node\":\"n-code\",\"kind\":\"code\",\"state\":\"handed_off\",\"commit\":\"" ^ sha1 ^ "\",\"revisions\":[],\"grades\":[]}",
     false);
    ("code-node e grade --verdict ship landed receipt",
     "await castGrade(node, 'ship');",
     "{\"ok\":true,\"quest\":\"q-help\",\"node\":\"n-code\",\"kind\":\"code\",\"state\":\"landed\",\"fin\":\"node_fin\",\"commit\":\"" ^ sha1 ^ "\"}",
     false);
    ("grade receipt with released/quest_fin keys",
     "await castGrade(node, 'ship');",
     "{\"ok\":true,\"quest\":\"q-help\",\"node\":\"n-dir\",\"kind\":\"direct\",\"state\":\"landed\",\"fin\":\"node_fin\",\"commit\":\"" ^ sha1 ^ "\",\"released\":true,\"quest_fin\":false}",
     false);
    ("non-handoff edge tag e grade in cmd",
     "bp3 q q-help n n-code e grade --verdict ship --reason ok",
     "{\"ok\":true,\"quest\":\"q-help\",\"node\":\"n-code\",\"kind\":\"code\",\"state\":\"handed_off\",\"commit\":\"" ^ sha1 ^ "\"}",
     false);
    ("git show diff quoting receipt line",
     "git show HEAD",
     "+ {\"ok\":true,\"quest\":\"q-help\",\"node\":\"n-code\",\"kind\":\"code\",\"state\":\"handed_off\",\"commit\":\"" ^ sha1 ^ "\"}",
     false);
    ("errored toolResult",
     "await handoffNode(node, sha);",
     "{\"ok\":true,\"quest\":\"q-help\",\"node\":\"n-code\",\"kind\":\"code\",\"state\":\"handed_off\",\"commit\":\"" ^ sha1 ^ "\"}",
     true);
  ] in
  List.iter (fun (label, code, rtxt, is_err) ->
      let lines = [
        header "cm-neg";
        user ~ts:"2026-12-12T10:00:00.000Z" "work";
        cm_call ~id:"a1" ~ts:"2026-12-12T10:00:05.000Z" ~call_id:"c1" ~code;
        tool_result_text ~id:"r1" ~ts:"2026-12-12T10:00:06.000Z" ~call_id:"c1" ~name:"codemode" ~is_err rtxt;
      ] in
      let tx = Pi_tx.parse (Gen.text lines) in
      assert_bool ("must NOT attribute: " ^ label)
        (not (Pi_tx.casts_handoff tx ~quest:"q-help" ~node:"n-code" ~commit:sha1 ~from:t0 ~upto:t1)
         && not (Pi_tx.casts_handoff tx ~quest:"q-help" ~node:"n-dir" ~commit:sha1 ~from:t0 ~upto:t1)))
    negatives

let case_ticket_ping_filtering_across_harnesses _ =
  (* Pure ticket-filing pings -> true *)
  List.iter (fun s ->
      assert_bool ("expected ticket ping: " ^ s) (Tx.is_ticket_ping_text s))
    [ "bp3 ticket add --title 'calibrate warden'";
      "file a bp3 ticket for the 80% compact advisory";
      "please create a ticket about split skill wiring";
      "add a ticket for micro grade_inversion";
      "open a ticket for warden calibration";
      "log a ticket: check retry threshold" ];
  (* Real steers, mixed ticket + edit, empty, or overly long -> false *)
  List.iter (fun s ->
      assert_bool ("expected NOT ticket ping: " ^ s) (not (Tx.is_ticket_ping_text s)))
    [ "";
      "steer: check edge case";
      "file a ticket AND also rewrite foo.ml";
      "stop and file a ticket instead";
      "change the threshold and file a bp3 ticket";
      "don't use regex, file a bp3 ticket";
      "fix warden.ml and add a ticket";
      "edit src/warden/warden.ml and create a ticket";
      "file a bp3 ticket " ^ String.make 300 'x' ];
  (* Pi_tx: skips pure ticket ping, keeps kickoff and real mid-node steers *)
  let pi_lines =
    grader @ [
      user ~ts:"2026-11-21T12:00:45.000Z" "file a bp3 ticket for warden calibration";
      user ~ts:"2026-11-21T12:00:50.000Z" "file a ticket AND also rewrite foo.ml";
      user ~ts:"2026-11-21T12:00:55.000Z" "steer: check edge case";
    ] in
  let ptx = Pi_tx.parse (Gen.text pi_lines) in
  assert_equal ~printer:(fun xs -> String.concat "," (List.map string_of_int xs))
    [ 3; 9; 10 ] (List.map fst ptx.s_user_steps);
  (* Agy_tx: skips pure ticket ping inside <USER_REQUEST>, keeps real steer *)
  let agy_lines = [
    {|{"step_index":1,"type":"USER_INPUT","created_at":"2026-11-21T12:00:00Z","content":"<USER_REQUEST>\n/induct 2026-12-12-demo\n</USER_REQUEST>"}|};
    {|{"step_index":2,"type":"USER_INPUT","created_at":"2026-11-21T12:00:10Z","content":"<USER_REQUEST>\nplease file a bp3 ticket for split wiring\n</USER_REQUEST>"}|};
    {|{"step_index":3,"type":"USER_INPUT","created_at":"2026-11-21T12:00:20Z","content":"<USER_REQUEST>\nstop and change the error code\n</USER_REQUEST>"}|};
  ] in
  let atx = Agy_tx.parse (Gen.text agy_lines) in
  assert_equal ~printer:(fun xs -> String.concat "," (List.map string_of_int xs))
    [ 1; 3 ] (List.map fst atx.s_user_steps);
  (* Claude_tx: parse and parse_session both skip pure ticket ping and keep real steer *)
  let claude_lines = [
    {|{"type":"user","timestamp":"2026-11-21T12:00:00Z","sessionId":"s1","message":{"role":"user","content":"run quest"}}|};
    {|{"type":"user","timestamp":"2026-11-21T12:00:10Z","sessionId":"s1","message":{"role":"user","content":"bp3 ticket add --title 'compact advisory'"}}|};
    {|{"type":"user","timestamp":"2026-11-21T12:00:20Z","sessionId":"s1","message":{"role":"user","content":"file a ticket AND also rewrite foo.ml"}}|};
  ] in
  let ctx = Claude_tx.parse (Gen.text claude_lines) in
  assert_equal ~printer:(fun xs -> String.concat "," (List.map string_of_int xs))
    [ 1; 3 ] (List.map fst ctx.s_user_steps);
  let csess = Claude_tx.parse_session (Gen.text claude_lines) in
  assert_equal ~printer:(fun xs -> String.concat "," (List.map string_of_int xs))
    [ 1; 3 ] (List.map fst csess.s_user_steps)

let case_pi_cd_stripped_cmd_head_and_intact_grade_steps _ =
  let long_desk = "/tmp/bp3-desks/bp3-3951d199/quests/2026-12-12-very-long-quest-slug-exceeding-eighty-chars" in
  let lines = [
    header "cd-1";
    user ~ts:"2026-11-21T12:00:00.000Z" "work";
    bash_call ~id:"a1" ~ts:"2026-11-21T12:00:05.000Z" ~call_id:"c1"
      ~cmd:(Printf.sprintf "cd -P \"%s\" && bash test/g.sh" long_desk) (10, 5, 0, 0);
    tool_result_text ~id:"r1" ~ts:"2026-11-21T12:00:06.000Z" ~call_id:"c1" ~name:"bash" "ok";
    bash_call ~id:"a2" ~ts:"2026-11-21T12:00:10.000Z" ~call_id:"c2"
      ~cmd:"cd /tmp/foo;make check" (10, 5, 0, 0);
    tool_result_text ~id:"r2" ~ts:"2026-11-21T12:00:11.000Z" ~call_id:"c2" ~name:"bash" "ok";
  ] in
  let tx = Pi_tx.parse (Gen.text lines) in
  assert_equal ~printer:(String.concat "|") [ "bash test/g.sh"; "make check" ]
    (List.map (fun (e : Tx.tool_event) -> e.te_cmd_head) tx.tool_events);
  (* Pi_tx.parse keeps cold grader first user step intact for metrics scrape *)
  let gtx = Pi_tx.parse (Gen.text grader) in
  assert_equal ~printer:(fun xs -> String.concat "," (List.map string_of_int xs))
    [ 3 ] (List.map fst gtx.s_user_steps)

let case_pi_codemode_wrapped_receipts_multistep_and_spanning_window _ =
  let cm_call ~id ~ts ~call_id ~code =
    msg ~id ~ts [
      ("role", s "assistant"); ("model", s "claude-sonnet-4-6");
      ("content", `List [ `Assoc [ ("type", s "toolCall"); ("id", s call_id); ("name", s "codemode");
                                   ("arguments", `Assoc [ ("code", s code) ]) ] ]);
      ("usage", `Assoc [ ("input", `Int 140); ("output", `Int 30); ("cacheRead", `Int 10);
                         ("cacheWrite", `Int 0); ("totalTokens", `Int 180) ]) ] in
  let sha = "feedface1234567890abcdef1234567890abcdef" in
  let receipt =
    "{\"ok\":true,\"quest\":\"q-cm2\",\"node\":\"n-cm\",\"kind\":\"code\",\"state\":\"handed_off\",\"cycle\":1,\"commit\":\"" ^ sha ^ "\"}" in
  let t0 = Option.get (Tx.seconds "2026-12-13T10:00:10.000Z") in
  let t1 = Option.get (Tx.seconds "2026-12-13T10:00:20.000Z") in
  (* 1. Constructed tools.bash command + 'stdout: {...}' prefixed receipt + multi-block content *)
  let prefixed_res =
    msg ~id:"r1" ~ts:"2026-12-13T10:00:15.000Z" [
      ("role", s "toolResult"); ("toolCallId", s "c1"); ("toolName", s "codemode");
      ("content", `List [
        `Assoc [ ("type", s "text"); ("text", s "running dynamic handoff") ];
        `Assoc [ ("type", s "text"); ("text", s ("stdout: " ^ receipt)) ];
      ]);
      ("isError", `Bool false) ] in
  let tx_pref =
    Pi_tx.parse (Gen.text [
      header "cm-pref";
      user ~ts:"2026-12-13T10:00:10.000Z" "work";
      cm_call ~id:"a1" ~ts:"2026-12-13T10:00:14.000Z" ~call_id:"c1"
        ~code:"const cmd = ['bp3','q',q,'n',n,'e','handoff','--commit',sha].join(' '); return await tools.bash({ command: cmd });";
      prefixed_res;
    ]) in
  assert_bool "prefixed stdout: receipt attributes codemode handoff"
    (Pi_tx.casts_handoff tx_pref ~quest:"q-cm2" ~node:"n-cm" ~commit:sha ~from:t0 ~upto:t1);
  (* 2. Stringified nested JSON wrapper {"stdout": "{\"ok\":true,...}"} and depth-2 wrapper *)
  let wrapped_json = Yojson.Safe.to_string (`Assoc [ ("stdout", `String ("ok\n" ^ receipt)); ("exitCode", `Int 0) ]) in
  let tx_wrap =
    Pi_tx.parse (Gen.text [
      header "cm-wrap";
      user ~ts:"2026-12-13T10:00:10.000Z" "work";
      cm_call ~id:"a1" ~ts:"2026-12-13T10:00:14.000Z" ~call_id:"c1"
        ~code:"return await tools.bash({ command: buildCmd() });";
      tool_result_text ~id:"r1" ~ts:"2026-12-13T10:00:15.000Z" ~call_id:"c1" ~name:"codemode" wrapped_json;
    ]) in
  assert_bool "nested stringified stdout JSON wrapper attributes codemode handoff"
    (Pi_tx.casts_handoff tx_wrap ~quest:"q-cm2" ~node:"n-cm" ~commit:sha ~from:t0 ~upto:t1);
  let deep_wrapped =
    Yojson.Safe.to_string (`Assoc [ ("result", `Assoc [ ("output", `String ("result: " ^ receipt)) ]) ]) in
  let tx_deep =
    Pi_tx.parse (Gen.text [
      header "cm-deep";
      user ~ts:"2026-12-13T10:00:10.000Z" "work";
      cm_call ~id:"a1" ~ts:"2026-12-13T10:00:14.000Z" ~call_id:"c1" ~code:"return run();";
      tool_result_text ~id:"r1" ~ts:"2026-12-13T10:00:15.000Z" ~call_id:"c1" ~name:"codemode" deep_wrapped;
    ]) in
  assert_bool "depth-2 nested wrapper attributes codemode handoff"
    (Pi_tx.casts_handoff tx_deep ~quest:"q-cm2" ~node:"n-cm" ~commit:sha ~from:t0 ~upto:t1);
  (* 3. Multi-step codemode script running e grade before e handoff *)
  let tx_multi =
    Pi_tx.parse (Gen.text [
      header "cm-multi";
      user ~ts:"2026-12-13T10:00:10.000Z" "work";
      cm_call ~id:"a1" ~ts:"2026-12-13T10:00:14.000Z" ~call_id:"c1"
        ~code:"await tools.bash({ command: 'bp3 q q-cm2 n n-prev e grade --verdict ship --reason ok' });\nreturn await tools.bash({ command: 'bp3 q q-cm2 n n-cm e handoff --commit ' + sha });";
      tool_result_text ~id:"r1" ~ts:"2026-12-13T10:00:15.000Z" ~call_id:"c1" ~name:"codemode" wrapped_json;
    ]) in
  assert_bool "multi-step codemode script (e grade before e handoff) attributes"
    (Pi_tx.casts_handoff tx_multi ~quest:"q-cm2" ~node:"n-cm" ~commit:sha ~from:t0 ~upto:t1);
  (* 4. toolCall started BEFORE window [t0, t1+1) whose toolResult lands INSIDE [t0, t1+1) *)
  let tx_span =
    Pi_tx.parse (Gen.text [
      header "cm-span";
      user ~ts:"2026-12-13T10:00:01.000Z" "kickoff";
      cm_call ~id:"a1" ~ts:"2026-12-13T10:00:08.000Z" ~call_id:"c1"
        ~code:"return await tools.bash({ command: buildHandoff() });";
      tool_result_text ~id:"r1" ~ts:"2026-12-13T10:00:15.000Z" ~call_id:"c1" ~name:"codemode" wrapped_json;
      user ~ts:"2026-12-13T10:00:20.500Z" "post-handoff chatter";
    ]) in
  assert_bool "spanning codemode call attributes via toolResult timestamp"
    (Pi_tx.casts_handoff tx_span ~quest:"q-cm2" ~node:"n-cm" ~commit:sha ~from:t0 ~upto:t1);
  let ws_span = Pi_tx.assign tx_span [ ("n-cm#1", t0, t1) ] in
  let w0 = List.nth ws_span 0 in
  assert_equal ~printer:string_of_int 1 (List.length w0.w_entries);
  assert_equal ~printer:string_of_int 1 w0.w_tools;
  assert_equal ~printer:string_of_int 140 (Pi_tx.author_cost w0.w_entries w0.w_tools w0.w_errors).tokens_in;
  (* Post-handoff user message at step 5 is excluded because handoff_step = Some 3 was detected *)
  assert_equal ~printer:string_of_int 0 (List.length w0.w_user_steps);
  (* 5. Negative: wrapped diff lines ('+ {...}' and '- {...}') stay rejected *)
  let diff_wrap = Yojson.Safe.to_string (`Assoc [ ("stdout", `String ("+ " ^ receipt ^ "\n- " ^ receipt)) ]) in
  let tx_diff =
    Pi_tx.parse (Gen.text [
      header "cm-diff";
      user ~ts:"2026-12-13T10:00:10.000Z" "work";
      cm_call ~id:"a1" ~ts:"2026-12-13T10:00:14.000Z" ~call_id:"c1" ~code:"return await tools.bash({ command: 'git show HEAD' });";
      tool_result_text ~id:"r1" ~ts:"2026-12-13T10:00:15.000Z" ~call_id:"c1" ~name:"codemode" diff_wrap;
    ]) in
  assert_bool "wrapped git-show +/- diff lines stay rejected"
    (not (Pi_tx.casts_handoff tx_diff ~quest:"q-cm2" ~node:"n-cm" ~commit:sha ~from:t0 ~upto:t1))

let case_pi_check_integrity_and_has_verdict_output _ =
  let clean = Pi_tx.parse (Gen.text grader) in
  assert_equal (Ok ()) (Pi_tx.check_integrity clean);
  assert_bool "clean has verdict output" (Pi_tx.has_verdict_output clean);
  let swap i line l = List.mapi (fun j x -> if j = i then line else x) l in
  let bad_u = Pi_tx.parse (Gen.text (swap 6 (assistant ~id:"a2" ~ts:"2026-11-21T12:00:43.500Z"
    ~u:(usage ~total:999 (120, 5, 0, 0)) (120, 5, 0, 0)) grader)) in
  assert_equal (Error "bad_usage") (Pi_tx.check_integrity bad_u);
  assert_equal (Error (Pi_tx.Bad_usage { step = 7 })) (Pi_tx.integrity_detail bad_u);
  assert_bool "self_checks wraps check_integrity (bad_usage)" (not (Pi_tx.self_checks bad_u));
  let unpaired = Pi_tx.parse (Gen.text (List.filteri (fun j _ -> j <> 4) grader)) in
  assert_equal (Error "missing_tool_result") (Pi_tx.check_integrity unpaired);
  assert_equal (Error (Pi_tx.Missing_tool_result { tool_call_id = "t1"; step = 4 }))
    (Pi_tx.integrity_detail unpaired);
  assert_bool "self_checks wraps check_integrity (missing_tool_result)" (not (Pi_tx.self_checks unpaired));
  (* Empty-verdict runs: zero assistant messages or blank/toolCall-only assistant content *)
  let no_ast = Pi_tx.parse (Gen.text [ header "e0"; user ~ts:"2026-11-21T12:00:01.000Z" "Grade nd at abc1234." ]) in
  assert_equal (Ok ()) (Pi_tx.check_integrity no_ast);
  assert_bool "no assistant -> has_verdict_output=false" (not (Pi_tx.has_verdict_output no_ast));
  let blank_ast = Pi_tx.parse (Gen.text [
    header "e1";
    user ~ts:"2026-11-21T12:00:01.000Z" "Grade nd at abc1234.";
    msg ~id:"a1" ~ts:"2026-11-21T12:00:02.000Z" [
      ("role", s "assistant"); ("model", s "gpt-6.1-sol");
      ("content", `List [ `Assoc [ ("type", s "text"); ("text", s "   \n ") ] ]);
      ("usage", usage (10, 0, 0, 0));
    ];
  ]) in
  assert_equal (Ok ()) (Pi_tx.check_integrity blank_ast);
  assert_bool "whitespace-only assistant -> has_verdict_output=false" (not (Pi_tx.has_verdict_output blank_ast))

let case_session_bound_codemode_handoffs _ =
  let sha1 = "aa11bb22cc33dd44ee55ff6677889900aabbccdd" in
  let sha2 = "11223344556677889900aabbccddeeff00112233" in
  let at time = "2026-12-18T12:00:" ^ time ^ "Z" in
  (* 1. edges_of_text parses session_id and author_spans propagates a_session_id *)
  let ledger_text =
    String.concat "\n" [
      {|{"ts":"2026-12-18T12:00:00Z","edge":"create","cycle":1,"to":"todo"}|};
      Printf.sprintf {|{"ts":"2026-12-18T12:00:10Z","edge":"handoff","cycle":1,"commit":"%s","to":"handed_off","session_id":"pi-desk-a"}|} sha1;
    ] in
  let parsed_edges = Metrics.edges_of_text ledger_text in
  let spans = Metrics.author_spans ~node:"n1" (List.map (fun e -> ("n1", e)) parsed_edges) in
  assert_equal ~printer:string_of_int 1 (List.length spans);
  assert_equal (Some "pi-desk-a") (List.hd spans).a_session_id;
  (* 2. Codemode helper invocation without expanded bp3 handoff text or JSON receipt
        joins strictly by session_id *)
  let make_opaque_cm_session ~sid ~ts_start ~ts_call ~ts_res ~tokens_in =
    let call =
      msg ~id:("a_" ^ sid) ~ts:(at ts_call) [
        ("role", s "assistant"); ("model", s "claude-sonnet-4-6");
        ("content", `List [ `Assoc [ ("type", s "toolCall"); ("id", s ("c_" ^ sid)); ("name", s "codemode");
                                     ("arguments", `Assoc [ ("code", s "await runHelper('submit');") ]) ] ]);
        ("usage", `Assoc [ ("input", `Int tokens_in); ("output", `Int 20); ("cacheRead", `Int 0);
                           ("cacheWrite", `Int 0); ("totalTokens", `Int (tokens_in + 20)) ]) ] in
    let res = tool_result_text ~id:("r_" ^ sid) ~ts:(at ts_res) ~call_id:("c_" ^ sid) ~name:"codemode" "ok" in
    Metrics_io.Pi_s (sid ^ ".jsonl", Pi_tx.parse (Gen.text [ header sid; user ~ts:(at ts_start) "work"; call; res ])) in
  let sess_a = make_opaque_cm_session ~sid:"pi-desk-a" ~ts_start:"01" ~ts_call:"05" ~ts_res:"10" ~tokens_in:111 in
  let sess_b = make_opaque_cm_session ~sid:"pi-desk-b" ~ts_start:"01" ~ts_call:"05" ~ts_res:"10" ~tokens_in:222 in
  (* Peer session that even casts a legacy handoff for n1 — bound span must NEVER fall back to it *)
  let peer_legacy_cast =
    let call =
      msg ~id:"a_peer" ~ts:(at "05") [
        ("role", s "assistant"); ("model", s "claude-sonnet-4-6");
        ("content", `List [ `Assoc [ ("type", s "toolCall"); ("id", s "c_peer"); ("name", s "bash");
                                     ("arguments", `Assoc [ ("command", s ("bp3 q q-par n n1 e handoff --commit " ^ sha1 ^ " --reason x")) ]) ] ]);
        ("usage", `Assoc [ ("input", `Int 333); ("output", `Int 20); ("cacheRead", `Int 0);
                           ("cacheWrite", `Int 0); ("totalTokens", `Int 353) ]) ] in
    let res = tool_result_text ~id:"r_peer" ~ts:(at "10") ~call_id:"c_peer" ~name:"bash"
        ("{\"ok\":true,\"quest\":\"q-par\",\"node\":\"n1\",\"state\":\"handed_off\",\"commit\":\"" ^ sha1 ^ "\"}") in
    Metrics_io.Pi_s ("pi-desk-b.jsonl", Pi_tx.parse (Gen.text [ header "pi-desk-b"; user ~ts:(at "01") "work"; call; res ])) in
  let mk_edge ?sid node time e c =
    (node, { Metrics.e_ts = at time; e_edge = e; e_cycle = 1; e_commit = c; e_to = "";
             e_decider = ""; e_mechanical = false; e_session_id = sid; e_skip_verify = None }) in
  let par_edges = [
    mk_edge "n1" "00" "create" None;
    mk_edge "n2" "00" "create" None;
    mk_edge ~sid:"pi-desk-a" "n1" "10" "handoff" (Some sha1);
    mk_edge ~sid:"pi-desk-b" "n2" "10" "handoff" (Some sha2);
  ] in
  let res_both = Metrics_io.author_pass "q-par" par_edges [ sess_a; sess_b ] in
  let samples_a, _, tally_a = Hashtbl.find res_both "n1" in
  let samples_b, _, tally_b = Hashtbl.find res_both "n2" in
  assert_equal ~msg:"desk a authored" ~printer:string_of_int 1 tally_a.authored;
  assert_equal ~msg:"desk a missing" ~printer:string_of_int 0 tally_a.author_missing;
  assert_equal [] tally_a.author_joins;
  (match Metrics.tally_json tally_a with
   | `Assoc fs ->
       assert_bool "author_joins omitted when empty" (not (List.mem_assoc "author_joins" fs));
       assert_equal 17 (List.length fs)
   | _ -> assert_failure "expected tally_json object");
  assert_bool "desk a tokens_in=111"
    (List.exists (fun (m : Metrics.sample) -> m.metric = "author.tokens_in" && m.value = 111. && m.run = "pi:pi-desk-a") samples_a);
  assert_equal ~msg:"desk b authored" ~printer:string_of_int 1 tally_b.authored;
  assert_bool "desk b tokens_in=222"
    (List.exists (fun (m : Metrics.sample) -> m.metric = "author.tokens_in" && m.value = 222. && m.run = "pi:pi-desk-b") samples_b);
  (* 3. Removing bound session yields author_missing = 1 with ZERO fallback + reason=session_not_found *)
  let res_removed = Metrics_io.author_pass "q-par" par_edges [ peer_legacy_cast ] in
  let samples_miss, _, tally_miss = Hashtbl.find res_removed "n1" in
  assert_equal ~msg:"missing bound session stays author_missing=1" ~printer:string_of_int 1 tally_miss.author_missing;
  assert_equal ~msg:"no fallback authored=0" ~printer:string_of_int 0 tally_miss.authored;
  assert_equal [] samples_miss;
  assert_equal [ { Metrics.aj_cycle = 1; aj_status = "missing"; aj_reason = Some "session_not_found";
                   aj_claimants = 0; aj_session = Some "pi-desk-a" } ] tally_miss.author_joins;
  (* 4. Bound session outside time window does not match -> reason=time_window *)
  let sess_a_late = make_opaque_cm_session ~sid:"pi-desk-a" ~ts_start:"30" ~ts_call:"35" ~ts_res:"40" ~tokens_in:111 in
  let _, _, tally_late = Hashtbl.find (Metrics_io.author_pass "q-par" par_edges [ sess_a_late ]) "n1" in
  assert_equal ~msg:"non-overlapping bound session stays author_missing=1" ~printer:string_of_int 1 tally_late.author_missing;
  assert_equal [ { Metrics.aj_cycle = 1; aj_status = "missing"; aj_reason = Some "time_window";
                   aj_claimants = 0; aj_session = Some "pi-desk-a" } ] tally_late.author_joins;
  (* 4b. Bound session overlapping window with zero usage entries -> reason=empty_window, claimants=1 *)
  let sess_a_empty =
    Metrics_io.Pi_s ("pi-desk-a.jsonl", Pi_tx.parse (Gen.text [ header "pi-desk-a"; user ~ts:(at "05") "work" ])) in
  let _, _, tally_empty = Hashtbl.find (Metrics_io.author_pass "q-par" par_edges [ sess_a_empty ]) "n1" in
  assert_equal 1 tally_empty.author_missing;
  assert_equal [ { Metrics.aj_cycle = 1; aj_status = "missing"; aj_reason = Some "empty_window";
                   aj_claimants = 1; aj_session = Some "pi-desk-a" } ] tally_empty.author_joins;
  (* 4c. Bound session with bad_usage inside window -> status=bad_usage, reason omitted *)
  let sess_a_bad =
    let bad_call =
      msg ~id:"a_bad" ~ts:(at "05") [
        ("role", s "assistant"); ("model", s "claude-sonnet-4-6");
        ("content", `List [ `Assoc [ ("type", s "text"); ("text", s "oops") ] ]);
        ("usage", `Assoc [ ("input", `Int 10); ("output", `Int 5); ("cacheRead", `Int 0);
                           ("cacheWrite", `Int 0); ("totalTokens", `Int 999) ]) ] in
    Metrics_io.Pi_s ("pi-desk-a.jsonl", Pi_tx.parse (Gen.text [ header "pi-desk-a"; user ~ts:(at "01") "work"; bad_call ])) in
  let _, _, tally_bad = Hashtbl.find (Metrics_io.author_pass "q-par" par_edges [ sess_a_bad ]) "n1" in
  assert_equal 1 tally_bad.author_bad_usage;
  assert_equal [ { Metrics.aj_cycle = 1; aj_status = "bad_usage"; aj_reason = None;
                   aj_claimants = 1; aj_session = Some "pi-desk-a" } ] tally_bad.author_joins;
  (match Metrics.author_join_to_json (List.hd tally_bad.author_joins) with
   | `Assoc fs -> assert_bool "bad_usage omits redundant reason" (not (List.mem_assoc "reason" fs))
   | _ -> assert_failure "expected author_join object");
  (* 5. Negative unbound (session_id = None) with two opaque adjacent sessions stays author_missing -> reason=unbound *)
  let unbound_edges = [
    mk_edge "n1" "00" "create" None;
    mk_edge "n1" "10" "handoff" (Some sha1);
  ] in
  let _, _, tally_unbound = Hashtbl.find (Metrics_io.author_pass "q-par" unbound_edges [ sess_a; sess_b ]) "n1" in
  assert_equal ~msg:"unbound opaque sessions stay author_missing=1" ~printer:string_of_int 1 tally_unbound.author_missing;
  assert_equal [ { Metrics.aj_cycle = 1; aj_status = "missing"; aj_reason = Some "unbound";
                   aj_claimants = 0; aj_session = None } ] tally_unbound.author_joins;
  (* Unbound with two legacy-matching sessions stays author_ambiguous = 1, reason omitted *)
  let peer_legacy_2 =
    let call =
      msg ~id:"a_peer2" ~ts:(at "06") [
        ("role", s "assistant"); ("model", s "claude-sonnet-4-6");
        ("content", `List [ `Assoc [ ("type", s "toolCall"); ("id", s "c_peer2"); ("name", s "bash");
                                     ("arguments", `Assoc [ ("command", s ("bp3 q q-par n n1 e handoff --commit " ^ sha1 ^ " --reason y")) ]) ] ]);
        ("usage", `Assoc [ ("input", `Int 444); ("output", `Int 20); ("cacheRead", `Int 0);
                           ("cacheWrite", `Int 0); ("totalTokens", `Int 464) ]) ] in
    let res = tool_result_text ~id:"r_peer2" ~ts:(at "10") ~call_id:"c_peer2" ~name:"bash"
        ("{\"ok\":true,\"quest\":\"q-par\",\"node\":\"n1\",\"state\":\"handed_off\",\"commit\":\"" ^ sha1 ^ "\"}") in
    Metrics_io.Pi_s ("pi-desk-c.jsonl", Pi_tx.parse (Gen.text [ header "pi-desk-c"; user ~ts:(at "01") "work"; call; res ])) in
  let _, _, tally_ambig =
    Hashtbl.find (Metrics_io.author_pass "q-par" unbound_edges [ peer_legacy_cast; peer_legacy_2 ]) "n1" in
  assert_equal ~msg:"unbound competing legacy casts stay author_ambiguous=1" ~printer:string_of_int 1 tally_ambig.author_ambiguous;
  assert_equal [ { Metrics.aj_cycle = 1; aj_status = "ambiguous"; aj_reason = None;
                   aj_claimants = 2; aj_session = None } ] tally_ambig.author_joins

(* ---------- In-process Bp3_cli Pi metrics scrape & cross-dir matrices (0 forks) ---------- *)

let rec rm_rf_p path =
  if Sys.file_exists path then begin
    let is_link =
      try (Unix.lstat path).Unix.st_kind = Unix.S_LNK
      with Unix.Unix_error _ -> false in
    if is_link || not (Sys.is_directory path) then
      (try Unix.unlink path with Unix.Unix_error _ -> ())
    else begin
      Array.iter (fun e -> rm_rf_p (Filename.concat path e)) (Sys.readdir path);
      (try Unix.rmdir path with Unix.Unix_error _ -> ())
    end
  end

let rec mkdir_p_p path =
  if path = "" || path = "/" || path = "." then ()
  else if Sys.file_exists path then ()
  else begin
    mkdir_p_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let write_file_p path content =
  mkdir_p_p (Filename.dirname path);
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () -> output_string oc content)

let case_cli_pi_metrics_full_matrix _ =
  let open Yojson.Safe.Util in
  let base = Filename.temp_file "bp3-pi-metrics-unit-" "" in
  Sys.remove base; Unix.mkdir base 0o755;
  Fun.protect ~finally:(fun () -> rm_rf_p base) (fun () ->
    let repo = Filename.concat base "repo" and home = Filename.concat base "home"
    and desks = Filename.concat base "desks" and db = Filename.concat base "bp3.sqlite" in
    mkdir_p_p (Filename.concat repo ".git/refs/heads");
    mkdir_p_p (Filename.concat repo "plans");
    mkdir_p_p home; mkdir_p_p desks;
    write_file_p (Filename.concat repo ".git/HEAD") "ref: refs/heads/master\n";
    write_file_p (Filename.concat repo "backpack.json") {|{"version":1,"repo":"pi-fx","lifecycle":"alpha"}|};
    write_file_p (Filename.concat repo "plans/default.yaml")
      "goal_type: default\nmax_cycles: 10\ngrade:\n  required: true\n";
    let repo_real = Unix.realpath repo in
    let base_env = [
      ("BP3_DB", db); ("BP3_ROOT", repo_real); ("HOME", home); ("BP3_DESKS_DIR", desks);
      ("BP3_HARNESS", "pi"); ("BP3_MODEL", "claude-sonnet-4-6");
      ("BP3_DECIDER", ""); ("BP3_SESSION_ID", ""); ("PI_SESSION_ID", "");
    ] in
    let run_json ?(want_rc = 0) args =
      let r = Bp3_cli.run_captured ~cwd:repo_real ~env:base_env args in
      assert_equal ~printer:string_of_int
        ~msg:(Printf.sprintf "cmd=%s out=%s err=%s" (String.concat " " args) r.stdout r.stderr)
        want_rc r.exit_code;
      Yojson.Safe.from_string r.stdout in
    let repo_id () =
      Db.with_db ~path:db (fun conn ->
        match Db.query_rows conn "SELECT repo_id FROM repos LIMIT 1;" [] with
        | row :: _ -> Db.data_to_int row.(0)
        | [] -> (Repo_store.upsert_in conn ~root_path:repo_real ~mode:"host" ~ts:"2026-12-11T00:00:00Z" ()).repo_id) in
    let exec_sql sql = Db.with_db ~path:db (fun conn -> Db.exec_sql conn sql) in
    let seed_handoff ?sid ~ts ~quest ~node ~sha () =
      let rid = repo_id () in
      Db.with_db ~path:db (fun conn ->
        let nrow = Option.get (Store_db.get_node_in conn ~repo_id:rid ~quest ~node) in
        let extra = match sid with Some s -> [ ("session_id", `String s) ] | None -> [] in
        let ev : Store_db.new_event = {
          ne_ts = ts; ne_edge = "handoff"; ne_from_st = nrow.n_state; ne_to_st = "handed_off";
          ne_cycle = nrow.n_cycle; ne_commit_sha = Some sha; ne_verdict = None;
          ne_reason = "ho"; ne_harness = "pi"; ne_model = "claude-sonnet-4-6";
          ne_decider = "agent"; ne_bp3_version = Gitx.bp3_version; ne_run_id = "";
          ne_checkpoint = None; ne_extra = extra;
        } in
        match Store_db.append_node_event_in conn ~repo_id:rid ~quest ~node
                ~expect_seq:nrow.n_seq ~next_state:"handed_off" ~next_cycle:nrow.n_cycle
                ~next_last_commit:sha ~event:ev () with
        | Ok _ -> () | Error _ -> assert_failure "seed_handoff") in
    let seed_grade ~ts ~quest ~node ?(verdict = "ship") () =
      Grade_fixture.seed_grade ~db ~repo_root:repo_real ~quest ~node ~verdict ~reason:"ok" ~ts ~harness:"pi" ~model:"claude-sonnet-4-6" () in
    (* 1. Multi-cycle Pi author session + ask_question human-log *)
    let pi_s = Filename.concat base "pi-sessions" in
    ignore (run_json [ "q"; "c"; "q-pi"; "--type"; "default" ]);
    ignore (run_json [ "q"; "q-pi"; "c"; "n1"; "--kind"; "code" ]);
    exec_sql "UPDATE ledger_events SET ts='2026-12-11T10:00:00Z' WHERE quest='q-pi' AND edge='create';";
    let sha1 = "1111111111111111111111111111111111111111"
    and sha2 = "2222222222222222222222222222222222222222" in
    seed_handoff ~ts:"2026-12-11T10:00:10Z" ~quest:"q-pi" ~node:"n1" ~sha:sha1 ();
    seed_grade ~ts:"2026-12-11T10:00:15Z" ~quest:"q-pi" ~node:"n1" ~verdict:"needs_fix" ();
    seed_handoff ~ts:"2026-12-11T10:00:30Z" ~quest:"q-pi" ~node:"n1" ~sha:sha2 ();
    seed_grade ~ts:"2026-12-11T10:00:35Z" ~quest:"q-pi" ~node:"n1" ();
    write_file_p (Filename.concat pi_s "2026-12-11T10-00-00-000Z_pi-auth-1.jsonl") (String.concat "\n" [
      Printf.sprintf {|{"type":"session","id":"pi-auth-1","cwd":"%s"}|} repo_real;
      {|{"type":"message","id":"u1","timestamp":"2026-12-11T10:00:01.000Z","message":{"role":"user","content":"run q-pi"}}|};
      Printf.sprintf {|{"type":"message","id":"a1","timestamp":"2026-12-11T10:00:09.000Z","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"c1","name":"bash","arguments":{"command":"bp3 q q-pi n n1 e handoff --commit %s --reason c1"}}],"usage":{"input":100,"output":20,"cacheRead":50,"cacheWrite":0,"totalTokens":170}}}|} sha1;
      Printf.sprintf {|{"type":"message","id":"r1","timestamp":"2026-12-11T10:00:09.500Z","message":{"role":"toolResult","toolCallId":"c1","toolName":"bash","content":[{"type":"text","text":"{\"ok\":true,\"state\":\"handed_off\",\"commit\":\"%s\"}"}],"isError":false}}|} sha1;
      {|{"type":"message","id":"a2","timestamp":"2026-12-11T10:00:20.000Z","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"q1","name":"ask_question","arguments":{"prompt":"Ship cycle 2?"}}],"usage":{"input":200,"output":30,"cacheRead":0,"cacheWrite":0,"totalTokens":230}}}|};
      {|{"type":"message","id":"r2","timestamp":"2026-12-11T10:00:20.500Z","message":{"role":"toolResult","toolCallId":"q1","toolName":"ask_question","content":[{"type":"text","text":"{\"answered\":true,\"selection\":\"yes\"}"}],"isError":false}}|} ;
      Printf.sprintf {|{"type":"message","id":"a3","timestamp":"2026-12-11T10:00:29.000Z","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"c2","name":"bash","arguments":{"command":"bp3 q q-pi n n1 e handoff --commit %s --reason c2"}}],"usage":{"input":150,"output":15,"cacheRead":0,"cacheWrite":0,"totalTokens":165}}}|} sha2;
      Printf.sprintf {|{"type":"message","id":"r3","timestamp":"2026-12-11T10:00:29.500Z","message":{"role":"toolResult","toolCallId":"c2","toolName":"bash","content":[{"type":"text","text":"{\"ok\":true,\"state\":\"handed_off\",\"commit\":\"%s\"}"}],"isError":false}}|} sha2;
    ] ^ "\n");
    let sc1 = run_json [ "q"; "q-pi"; "metrics"; "scrape"; "--pi-dir"; pi_s ] in
    assert_equal 2 (sc1 |> member "nodes" |> member "n1" |> member "authored" |> to_int);
    let r1 = run_json [ "q"; "q-pi"; "metrics"; "r" ] in
    assert_equal 100 (r1 |> member "nodes" |> member "n1" |> member "cycles" |> member "1" |> member "author" |> member "tokens_in" |> to_int);
    assert_equal 350 (r1 |> member "nodes" |> member "n1" |> member "cycles" |> member "2" |> member "author" |> member "tokens_in" |> to_int);
    assert_equal "pi:pi-auth-1" (r1 |> member "nodes" |> member "n1" |> member "cycles" |> member "1" |> member "author" |> member "run" |> to_string);
    let hl = run_json [ "warden"; "human-log"; "--session"; "pi-auth-1"; "--pi-dir"; pi_s; "--format"; "json" ] in
    assert_bool "human-log ask_question yes"
      (List.exists (fun i -> i |> member "source" |> to_string = "ask_question" && i |> member "human_said" |> to_string = "yes")
         (hl |> member "interactions" |> to_list));
    (* 2. Ticket #89 + #99: codemode helper receipt + wrapped/spanning vs read-only *)
    let pi_cm = Filename.concat base "pi-cm" in
    ignore (run_json [ "q"; "c"; "q-cm"; "--type"; "default" ]);
    ignore (run_json [ "q"; "q-cm"; "c"; "n1"; "--kind"; "code" ]);
    ignore (run_json [ "q"; "q-cm"; "c"; "n2"; "--kind"; "code" ]);
    exec_sql "UPDATE ledger_events SET ts='2026-12-13T10:00:10Z' WHERE quest='q-cm' AND edge='create';";
    seed_handoff ~ts:"2026-12-13T10:00:20Z" ~quest:"q-cm" ~node:"n1" ~sha:sha1 ();
    seed_grade ~ts:"2026-12-13T10:00:25Z" ~quest:"q-cm" ~node:"n1" ();
    seed_handoff ~ts:"2026-12-13T10:00:35Z" ~quest:"q-cm" ~node:"n2" ~sha:sha2 ();
    seed_grade ~ts:"2026-12-13T10:00:40Z" ~quest:"q-cm" ~node:"n2" ();
    let n1_rec = Printf.sprintf {|{"ok":true,"quest":"q-cm","node":"n1","kind":"code","state":"handed_off","cycle":1,"commit":"%s"}|} sha1 in
    let wrapped = Yojson.Safe.to_string (`Assoc [ ("stdout", `String ("stdout: " ^ n1_rec)); ("exitCode", `Int 0) ]) in
    let n2_read = Yojson.Safe.to_string (run_json [ "q"; "q-cm"; "n"; "n2"; "r" ]) in
    write_file_p (Filename.concat pi_cm "2026-12-13_pi-cm-1.jsonl") (String.concat "\n" [
      Printf.sprintf {|{"type":"session","id":"pi-cm-1","cwd":"%s"}|} repo_real;
      {|{"type":"message","id":"u1","timestamp":"2026-12-13T10:00:05.000Z","message":{"role":"user","content":"run q-cm"}}|};
      {|{"type":"message","id":"a1","timestamp":"2026-12-13T10:00:08.000Z","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"cm1","name":"codemode","arguments":{"code":"return await tools.bash({ command: buildHandoff() });"}}],"usage":{"input":210,"output":45,"cacheRead":15,"cacheWrite":0,"totalTokens":270}}}|};
      Yojson.Safe.to_string (`Assoc [
        ("type", `String "message"); ("id", `String "r1"); ("timestamp", `String "2026-12-13T10:00:18.000Z");
        ("message", `Assoc [ ("role", `String "toolResult"); ("toolCallId", `String "cm1"); ("toolName", `String "codemode");
          ("content", `List [ `Assoc [ ("type", `String "text"); ("text", `String wrapped) ] ]); ("isError", `Bool false) ]);
      ]);
      {|{"type":"message","id":"a2","timestamp":"2026-12-13T10:00:32.000Z","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"cm2","name":"codemode","arguments":{"code":"await readNode();"}}],"usage":{"input":80,"output":10,"cacheRead":0,"cacheWrite":0,"totalTokens":90}}}|};
      Yojson.Safe.to_string (`Assoc [
        ("type", `String "message"); ("id", `String "r2"); ("timestamp", `String "2026-12-13T10:00:33.000Z");
        ("message", `Assoc [ ("role", `String "toolResult"); ("toolCallId", `String "cm2"); ("toolName", `String "codemode");
          ("content", `List [ `Assoc [ ("type", `String "text"); ("text", `String n2_read) ] ]); ("isError", `Bool false) ]);
      ]);
    ] ^ "\n");
    let sc_cm = run_json [ "q"; "q-cm"; "metrics"; "scrape"; "--pi-dir"; pi_cm ] in
    assert_equal 1 (sc_cm |> member "nodes" |> member "n1" |> member "authored" |> to_int);
    assert_equal 0 (sc_cm |> member "nodes" |> member "n2" |> member "authored" |> to_int);
    assert_equal 1 (sc_cm |> member "nodes" |> member "n2" |> member "author_missing" |> to_int);
    let r_cm = run_json [ "q"; "q-cm"; "metrics"; "r" ] in
    assert_equal 210 (r_cm |> member "nodes" |> member "n1" |> member "cycles" |> member "1" |> member "author" |> member "tokens_in" |> to_int);
    (* 3. Ticket #110 + #149: session-bound cross-dir attribution + explicit --pi-dir isolation *)
    let repo_slug = "--" ^ String.map (fun c -> if c = '/' || c = ':' || c = '\\' then '-' else c)
        (String.sub repo_real 1 (String.length repo_real - 1)) ^ "--" in
    let pi_root = Filename.concat home ".pi/agent/sessions" in
    write_file_p (Filename.concat pi_root (repo_slug ^ "/2026-12-22_unrelated.jsonl"))
      (Printf.sprintf {|{"type":"session","id":"unrelated","cwd":"%s"}
{"type":"message","id":"u1","timestamp":"2026-12-22T09:00:01.000Z","message":{"role":"user","content":"hi"}}
|} repo_real);
    write_file_p (Filename.concat pi_root "--outside-caps-dir--/2026-12-22_pi-xdir-1.jsonl") (String.concat "\n" [
      {|{"type":"session","id":"pi-xdir-1","cwd":"/tmp/outside-caps"}|};
      {|{"type":"message","id":"u1","timestamp":"2026-12-22T17:41:00.000Z","message":{"role":"user","content":"cd repo && induct"}}|};
      {|{"type":"message","id":"a1","timestamp":"2026-12-22T17:41:05.000Z","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"xd1","name":"codemode","arguments":{"code":"await cdAndHandoff();"}}],"usage":{"input":175,"output":30,"cacheRead":0,"cacheWrite":0,"totalTokens":205}}}|};
      {|{"type":"message","id":"r1","timestamp":"2026-12-22T17:41:06.000Z","message":{"role":"toolResult","toolCallId":"xd1","toolName":"codemode","content":[{"type":"text","text":"done"}],"isError":false}}|} ;
    ] ^ "\n");
    ignore (run_json [ "q"; "c"; "q-xdir"; "--type"; "default" ]);
    ignore (run_json [ "q"; "q-xdir"; "c"; "n1"; "--kind"; "code" ]);
    exec_sql "UPDATE ledger_events SET ts='2026-12-22T17:40:55Z' WHERE quest='q-xdir' AND edge='create';";
    seed_handoff ~sid:"pi-xdir-1" ~ts:"2026-12-22T17:41:10Z" ~quest:"q-xdir" ~node:"n1" ~sha:sha1 ();
    seed_grade ~ts:"2026-12-22T17:41:20Z" ~quest:"q-xdir" ~node:"n1" ();
    let sc_xd = run_json [ "q"; "q-xdir"; "metrics"; "scrape" ] in
    assert_equal 1 (sc_xd |> member "nodes" |> member "n1" |> member "authored" |> to_int);
    assert_equal `Null (sc_xd |> member "nodes" |> member "n1" |> member "author_joins");
    assert_bool "outside dir not leaked in pi_dirs"
      (List.for_all (fun p -> not (Tx.contains (to_string p) "outside-caps")) (sc_xd |> member "pi_dirs" |> to_list));
    let hl_xd = run_json [ "warden"; "human-log"; "--session"; "pi-xdir-1"; "--format"; "json" ] in
    assert_equal "pi-xdir-1" (hl_xd |> member "session_id" |> to_string);
    let empty_pi = Filename.concat base "pi-empty" in mkdir_p_p empty_pi;
    let sc_iso = run_json [ "q"; "q-xdir"; "metrics"; "scrape"; "--pi-dir"; empty_pi ] in
    assert_equal 0 (sc_iso |> member "nodes" |> member "n1" |> member "authored" |> to_int);
    assert_equal "session_not_found" (sc_iso |> member "nodes" |> member "n1" |> member "author_joins" |> index 0 |> member "reason" |> to_string);
    (* 4. Ticket #152: interrupted codemode wait leaf -> mismatched exit 1 with step + tool_call_id *)
    let pi_mtr = Filename.concat base "pi-mtr" in
    ignore (run_json [ "q"; "c"; "q-mtr"; "--type"; "default" ]);
    ignore (run_json [ "q"; "q-mtr"; "c"; "n1"; "--kind"; "code" ]);
    seed_handoff ~ts:"2026-12-22T18:00:00Z" ~quest:"q-mtr" ~node:"n1" ~sha:sha1 ();
    seed_grade ~ts:"2026-12-22T18:00:30Z" ~quest:"q-mtr" ~node:"n1" ();
    write_file_p (Filename.concat pi_mtr "2026-12-22_3ed34a91-8921-4b8f-b63c-f7a84247b5f2.jsonl") (String.concat "\n" [
      Printf.sprintf {|{"type":"session","id":"3ed34a91-8921-4b8f-b63c-f7a84247b5f2","cwd":"%s"}|} repo_real;
      {|{"type":"message","id":"u1","timestamp":"2026-12-22T18:00:05.000Z","message":{"role":"user","content":"Grade n1 [correctness] at 1111111 in quest q-mtr, cycle 1."}}|};
      {|{"type":"message","id":"a1","timestamp":"2026-12-22T18:00:10.000Z","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"toolCall","id":"call_cm_wait_1","name":"codemode","arguments":{"code":"await waitForReceipt();"}}],"usage":{"input":110,"output":20,"cacheRead":0,"cacheWrite":0,"totalTokens":130}}}|};
      {|{"type":"message","id":"a2","timestamp":"2026-12-22T18:00:20.000Z","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"text","text":"VERDICT: ship"}],"usage":{"input":120,"output":15,"cacheRead":0,"cacheWrite":0,"totalTokens":135}}}|};
    ] ^ "\n");
    let sc_mtr = run_json ~want_rc:1 [ "q"; "q-mtr"; "metrics"; "scrape"; "--pi-dir"; pi_mtr ] in
    let rj0 = sc_mtr |> member "nodes" |> member "n1" |> member "role_joins" |> index 0 in
    assert_equal "missing_tool_result" (rj0 |> member "reason" |> to_string);
    assert_equal 3 (rj0 |> member "step" |> to_int);
    assert_equal "call_cm_wait_1" (rj0 |> member "tool_call_id" |> to_string);
    (* 5. Ticket #150: micro-lane diagnostics (delay ok, late time_window, absent missing_transcript, wrong role_mismatch, bad bad_usage) *)
    let pi_mic = Filename.concat base "pi-mic" and pi_mbad = Filename.concat base "pi-mbad" in
    write_file_p (Filename.concat repo "docs/quests/q-micro/quest.json")
      {|{"version":1,"quest":"q-micro","status":"proposed","title":"QM","tldr":"t","bump":"patch","chapters":{"nodes":[{"id":"nm-delay","title":"nm-delay","lane":"micro","intent":"i","output":"a","acceptance":{"objective":"a","prove_by":["make check"],"done_when":"ok"}},{"id":"nm-late","title":"nm-late","lane":"micro","intent":"i","output":"b","acceptance":{"objective":"b","prove_by":["make check"],"done_when":"ok"}},{"id":"nm-absent","title":"nm-absent","lane":"micro","intent":"i","output":"c","acceptance":{"objective":"c","prove_by":["make check"],"done_when":"ok"}},{"id":"nm-role","title":"nm-role","lane":"micro","intent":"i","output":"d","acceptance":{"objective":"d","prove_by":["make check"],"done_when":"ok"}}]}}|} ;
    write_file_p (Filename.concat repo "docs/quests/q-micro-bad/quest.json")
      {|{"version":1,"quest":"q-micro-bad","status":"proposed","title":"QMB","tldr":"t","bump":"patch","chapters":{"nodes":[{"id":"nm-bad","title":"nm-bad","lane":"micro","intent":"i","output":"e","acceptance":{"objective":"e","prove_by":["make check"],"done_when":"ok"}}]}}|} ;
    ignore (run_json [ "q"; "c"; "q-micro"; "--type"; "default" ]);
    List.iter (fun (nd, sha) ->
      ignore (run_json [ "q"; "q-micro"; "c"; nd; "--kind"; "code" ]);
      seed_handoff ~ts:"2026-12-22T18:10:00Z" ~quest:"q-micro" ~node:nd ~sha ();
      seed_grade ~ts:"2026-12-22T18:10:10Z" ~quest:"q-micro" ~node:nd ())
      [ ("nm-delay", "1111111111111111111111111111111111111111");
        ("nm-late", "2222222222222222222222222222222222222222");
        ("nm-absent", "3333333333333333333333333333333333333333");
        ("nm-role", "4444444444444444444444444444444444444444") ];
    ignore (run_json [ "q"; "c"; "q-micro-bad"; "--type"; "default" ]);
    ignore (run_json [ "q"; "q-micro-bad"; "c"; "nm-bad"; "--kind"; "code" ]);
    seed_handoff ~ts:"2026-12-22T18:10:00Z" ~quest:"q-micro-bad" ~node:"nm-bad" ~sha:"5555555555555555555555555555555555555555" ();
    seed_grade ~ts:"2026-12-22T18:10:10Z" ~quest:"q-micro-bad" ~node:"nm-bad" ();
    let write_m dir sid prompt ts1 tot =
      write_file_p (Filename.concat dir ("2026-12-22_" ^ sid ^ ".jsonl")) (String.concat "\n" [
        Printf.sprintf {|{"type":"session","id":"%s","cwd":"%s"}|} sid repo_real;
        Printf.sprintf {|{"type":"message","id":"u1","timestamp":"2026-12-22T18:10:01.000Z","message":{"role":"user","content":"%s"}}|} prompt;
        Printf.sprintf {|{"type":"message","id":"a1","timestamp":"%s","message":{"role":"assistant","model":"claude-sonnet-4-6","content":[{"type":"text","text":"VERDICT: ship"}],"usage":{"input":100,"output":20,"cacheRead":0,"cacheWrite":0,"totalTokens":%d}}}|} ts1 tot;
      ] ^ "\n") in
    write_m pi_mic "pi-micro-delay" "Grade nm-delay [correctness] at 1111111 in quest q-micro, cycle 1." "2026-12-22T18:10:08.000Z" 120;
    write_m pi_mic "pi-micro-late" "Grade nm-late [correctness] at 2222222 in quest q-micro, cycle 1." "2026-12-22T18:10:15.000Z" 120;
    write_m pi_mic "pi-micro-wrong-role" "Grade nm-role [craft] at 4444444 in quest q-micro, cycle 1." "2026-12-22T18:10:08.000Z" 120;
    write_m pi_mbad "pi-micro-bad" "Grade nm-bad [correctness] at 5555555 in quest q-micro-bad, cycle 1." "2026-12-22T18:10:08.000Z" 999;
    let sc_m = run_json [ "q"; "q-micro"; "metrics"; "scrape"; "--pi-dir"; pi_mic ] in
    assert_equal 1 (sc_m |> member "nodes" |> member "nm-delay" |> member "self_checked" |> to_int);
    assert_equal "time_window" (sc_m |> member "nodes" |> member "nm-late" |> member "role_joins" |> index 0 |> member "reason" |> to_string);
    assert_equal "missing_transcript" (sc_m |> member "nodes" |> member "nm-absent" |> member "role_joins" |> index 0 |> member "reason" |> to_string);
    assert_bool "nm-role role_mismatch"
      (List.exists (fun r -> r |> member "role" |> to_string = "correctness" && r |> member "reason" |> to_string = "role_mismatch")
         (sc_m |> member "nodes" |> member "nm-role" |> member "role_joins" |> to_list));
    let sc_mb = run_json ~want_rc:1 [ "q"; "q-micro-bad"; "metrics"; "scrape"; "--pi-dir"; pi_mbad ] in
    assert_equal "bad_usage" (sc_mb |> member "nodes" |> member "nm-bad" |> member "role_joins" |> index 0 |> member "reason" |> to_string))

let case_pi_codemode_bp3_run_data_wrapper_attribution _ =
  let cm_call ~id ~ts ~call_id ~code =
    msg ~id ~ts [
      ("role", s "assistant"); ("model", s "claude-sonnet-4-6");
      ("content", `List [ `Assoc [ ("type", s "toolCall"); ("id", s call_id); ("name", s "codemode");
                                   ("arguments", `Assoc [ ("code", s code) ]) ] ]);
      ("usage", `Assoc [ ("input", `Int 120); ("output", `Int 25); ("cacheRead", `Int 0);
                         ("cacheWrite", `Int 0); ("totalTokens", `Int 145) ]) ] in
  let sha = "abcdef0123456789abcdef0123456789abcdef01" in
  let receipt_json =
    `Assoc [
      ("ok", `Bool true);
      ("quest", s "q-cm-data");
      ("node", s "n-data");
      ("kind", s "code");
      ("state", s "handed_off");
      ("cycle", `Int 1);
      ("commit", s sha);
    ] in
  let bp3_run_envelope =
    Yojson.Safe.to_string
      (`Assoc [
        ("ok", `Bool true);
        ("exit_code", `Int 0);
        ("data", receipt_json);
        ("stdout", `Null);
        ("stderr", `Null);
      ]) in
  let t0 = Option.get (Tx.seconds "2026-12-25T10:00:00.000Z") in
  let t1 = Option.get (Tx.seconds "2026-12-25T10:00:20.000Z") in
  let tx =
    Pi_tx.parse (Gen.text [
      header "cm-data";
      user ~ts:"2026-12-25T10:00:05.000Z" "work";
      cm_call ~id:"a1" ~ts:"2026-12-25T10:00:10.000Z" ~call_id:"c1"
        ~code:"return await tools.bp3.run({ args: ['q', 'q-cm-data', 'n', 'n-data', 'e', 'handoff', '--commit', sha] });";
      tool_result_text ~id:"r1" ~ts:"2026-12-25T10:00:15.000Z" ~call_id:"c1" ~name:"codemode" bp3_run_envelope;
      user ~ts:"2026-12-25T10:00:18.000Z" "post-handoff chatter";
    ]) in
  assert_bool "bp3__run data wrapper attributes codemode handoff"
    (Pi_tx.casts_handoff tx ~quest:"q-cm-data" ~node:"n-data" ~commit:sha ~from:t0 ~upto:t1);
  let ws = Pi_tx.assign tx [ ("n-data", t0, t1) ] in
  assert_equal 1 (List.length ws);
  (* Post-handoff user message at line 5 must be excluded from w_user_steps because handoff_step was found at line 3 *)
  assert_equal ~printer:(fun xs -> String.concat "," (List.map string_of_int xs))
    [] (List.map fst (List.hd ws).w_user_steps);
  (* Negative: non-handoff payload under data must not falsely attribute *)
  let non_handoff =
    Yojson.Safe.to_string
      (`Assoc [
        ("ok", `Bool true);
        ("exit_code", `Int 0);
        ("data", `Assoc [ ("ok", `Bool true); ("quest", s "q-cm-data"); ("node", s "n-data"); ("state", s "todo") ]);
        ("stdout", `Null);
        ("stderr", `Null);
      ]) in
  let tx_neg =
    Pi_tx.parse (Gen.text [
      header "cm-data-neg";
      user ~ts:"2026-12-25T10:00:05.000Z" "read";
      cm_call ~id:"a1" ~ts:"2026-12-25T10:00:10.000Z" ~call_id:"c1"
        ~code:"return await tools.bp3.run({ args: ['q', 'q-cm-data', 'n', 'n-data', 'r'] });";
      tool_result_text ~id:"r1" ~ts:"2026-12-25T10:00:15.000Z" ~call_id:"c1" ~name:"codemode" non_handoff;
    ]) in
  assert_bool "non-handoff data wrapper does not match casts_handoff"
    (not (Pi_tx.casts_handoff tx_neg ~quest:"q-cm-data" ~node:"n-data" ~commit:sha ~from:t0 ~upto:t1))

let () =
  run_test_tt_main
    ("pi_tx" >::: [
       "case_cli_pi_metrics_full_matrix" >:: case_cli_pi_metrics_full_matrix;
       "case_pi_codemode_bp3_run_data_wrapper_attribution" >:: case_pi_codemode_bp3_run_data_wrapper_attribution;
       "case_session_bound_codemode_handoffs" >:: case_session_bound_codemode_handoffs;
       "case_pi_check_integrity_and_has_verdict_output" >:: case_pi_check_integrity_and_has_verdict_output;
       "case_pi_codemode_wrapped_receipts_multistep_and_spanning_window" >:: case_pi_codemode_wrapped_receipts_multistep_and_spanning_window;
       "case_pi_cd_stripped_cmd_head_and_intact_grade_steps" >:: case_pi_cd_stripped_cmd_head_and_intact_grade_steps;
       "case_ticket_ping_filtering_across_harnesses" >:: case_ticket_ping_filtering_across_harnesses;
       "case_pi_codemode_casts_handoff" >:: case_pi_codemode_casts_handoff;
       "case_stored_helper_handoff" >:: case_stored_helper_handoff;
       "case_pi_codemode_helper_receipt_attribution_and_negatives" >:: case_pi_codemode_helper_receipt_attribution_and_negatives;
       "case_a_pi_session_reads_into_the_claude_cost_record" >:: case_a_pi_session_reads_into_the_claude_cost_record;
       "case_self_check_fails_on_a_bad_total_a_missing_count_or_an_unpaired_call" >:: case_self_check_fails_on_a_bad_total_a_missing_count_or_an_unpaired_call;
       "case_junk_lines_are_skipped_never_read_as_zero" >:: case_junk_lines_are_skipped_never_read_as_zero;
       "case_model_ok_knows_four_families_and_nothing_else" >:: case_model_ok_knows_four_families_and_nothing_else;
       "case_pi_records_user_steps" >:: case_pi_records_user_steps;
       "case_pi_parallel_tool_calls_share_te_turn" >:: case_pi_parallel_tool_calls_share_te_turn;
       "case_pi_casts_handoff_and_assign_non_overlapping" >:: case_pi_casts_handoff_and_assign_non_overlapping;
       "case_pi_bad_usage_locality" >:: case_pi_bad_usage_locality;
       "case_pi_parse_interactions_ask_question" >:: case_pi_parse_interactions_ask_question;
       QCheck_ounit.to_ounit2_test law_cost_sums_the_lines_and_one_bad_total_fails_the_check;
       QCheck_ounit.to_ounit2_test law_assign_never_double_counts_entries;
     ])
