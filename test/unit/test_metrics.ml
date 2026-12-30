(* Metric collectors (metric-collectors): the registry, sample checks,
   dedupe, grade spans, and the Claude Code transcript reader. Pure:
   transcripts are built here as synthetic lines, never real prompts.
   pending_<node>_ tests are the spec of work not built yet: each is an
   OUnit skip naming its node (a todo would fail the run), and that
   node is done when its pending tests are real tests that pass. The
   sink's git writes and the CLI are the fixture tier (test/metrics.sh). *)
open OUnit2

let sample ?(metric = "grade.wall_s") ?(node = "node-a") ?(cycle = 1) ?(run = "claude:s1/a1")
    ?(model = "claude-opus-5-5") ?(value = 1.) ?(at = "2026-11-21T20:53:27.705Z")
    ?(source = "grade-transcripts") () =
  { Metrics.metric; quest = "q"; node; cycle; run; model; value; at; source }

let code = function Ok () -> "ok" | Error (c, _) -> c

(* ---------- registry and validate ---------- *)

let case_registry_names_each_metric_once_with_a_known_owner _ =
  let names = List.map (fun (r : Metrics.row) -> r.name) Metrics.registry in
  assert_equal ~printer:string_of_int (List.length names) (List.length (List.sort_uniq compare names));
  List.iter (fun (r : Metrics.row) ->
      assert_bool (r.name ^ " has an unknown owner") (List.memq r.owner Metrics.collectors)) Metrics.registry;
  List.iter (fun m -> assert_bool m (Metrics.find m <> None))
    [ "grade.wall_s"; "grade.active_s"; "grade.tool_calls"; "grade.context_end"; "grade.tokens_cache_read";
      "grade.role.correctness"; "grade.role.craft"; "grade.role.red-chair";
      "author.tool_calls"; "author.tokens_cache_write"; "cycle.todo_s"; "cycle.handed_off_s"; "cycle.blocked_s" ]

let case_validate_refuses_each_bad_sample_with_its_code _ =
  List.iter (fun (label, s, want) -> assert_equal ~msg:label ~printer:Fun.id want (code (Metrics.validate s)))
    [ ("clean", sample (), "ok");
      ("unknown metric", sample ~metric:"grade.nope" (), "E_METRIC_UNKNOWN");
      ("derived metric", sample ~metric:"cycle.todo_s" ~source:"node-cost" (), "E_METRIC_DERIVED");
      ("second owner", sample ~source:"author-window" (), "E_METRIC_OWNER");
      ("negative", sample ~value:(-1.) (), "E_METRIC_VALUE");
      ("nan", sample ~value:Float.nan (), "E_METRIC_VALUE");
      ("cycle 0", sample ~cycle:0 (), "E_METRIC_VALUE");
      ("text in model", sample ~model:"claude opus; rm" (), "E_METRIC_VALUE");
      ("text in run", sample ~run:"claude:s1/a1 please" (), "E_METRIC_VALUE");
      ("bad at", sample ~at:"yesterday" (), "E_METRIC_VALUE");
      ("whole-second at", sample ~at:"2026-11-21T20:53:27Z" (), "ok") ]

(* ---------- dedupe and the sink text ---------- *)

let case_dedupe_writes_a_repeated_sample_once _ =
  let a = sample () and b = sample ~metric:"grade.tool_calls" () in
  let fresh, skipped = Metrics.dedupe ~existing:[] [ a; b; a ] in
  assert_equal ~printer:string_of_int 2 (List.length fresh);
  assert_equal ~printer:string_of_int 1 skipped;
  let fresh, skipped = Metrics.dedupe ~existing:[ a ] [ a; b ] in
  assert_equal [ b ] fresh; assert_equal 1 skipped

let gen_sample =
  let open QCheck2.Gen in
  let id = string_size ~gen:(oneof [ char_range 'a' 'z'; char_range '0' '9' ]) (int_range 1 8) in
  map (fun (m, n, c, r, v) -> sample ~metric:m ~node:("node-" ^ n) ~cycle:c ~run:("claude:" ^ r) ~value:v ())
    (tup5 (oneof_list [ "grade.wall_s"; "grade.active_s"; "grade.tool_calls"; "grade.tokens_out" ]) id (int_range 1 5) id
       (map float_of_int (int_range 0 1_000_000)))

let law_appending_any_batch_twice_writes_it_once =
  QCheck2.Test.make ~count:300 ~name:"law_appending_any_batch_twice_writes_it_once"
    (QCheck2.Gen.list_size (QCheck2.Gen.int_range 0 20) gen_sample)
    (fun batch ->
      let first, _ = Metrics.dedupe ~existing:[] batch in
      let again, skipped = Metrics.dedupe ~existing:first batch in
      again = [] && skipped = List.length batch)

let law_sink_text_round_trips =
  QCheck2.Test.make ~count:300 ~name:"law_sink_text_round_trips"
    (QCheck2.Gen.list_size (QCheck2.Gen.int_range 0 20) gen_sample)
    (fun batch -> Metrics.of_text (Metrics.to_text batch) = batch)

(* ---------- grade spans from ledger edges ---------- *)

(* rules.4's real shape (constraints-context, 2026-11-20..21): each
   needs_fix grade line carries the next cycle's number. *)
let rules4 = Gen.text [
    Gen.edge ~ts:"2026-11-20T22:02:00Z" "create" "" "todo";
    Gen.edge ~ts:"2026-11-20T23:13:58Z" ~commit:"0ccf25d" "handoff" "todo" "handed_off";
    Gen.edge ~ts:"2026-11-20T23:25:00Z" ~cycle:2 ~verdict:"needs_fix" "grade" "handed_off" "todo";
    Gen.edge ~ts:"2026-11-20T23:30:04Z" ~cycle:2 ~commit:"61420a4" "handoff" "todo" "handed_off";
    Gen.edge ~ts:"2026-11-20T23:38:51Z" ~cycle:3 ~verdict:"needs_fix" "grade" "handed_off" "todo";
    Gen.edge ~ts:"2026-11-20T23:51:25Z" ~cycle:3 ~commit:"cc58737" "handoff" "todo" "handed_off";
    Gen.edge ~ts:"2026-11-21T00:01:26Z" ~cycle:3 ~verdict:"needs_fix" "grade" "handed_off" "blocked";
    Gen.edge ~ts:"2026-11-21T20:52:01Z" ~cycle:4 "resume" "blocked" "todo";
    Gen.edge ~ts:"2026-11-21T20:52:09Z" ~cycle:4 ~commit:"d194196" "handoff" "todo" "handed_off";
    Gen.edge ~ts:"2026-11-21T21:14:59Z" ~cycle:4 ~verdict:"ship" "grade" "handed_off" "approved";
    Gen.edge ~ts:"2026-11-21T21:15:03Z" ~cycle:4 "land" "approved" "landed" ]

let case_grade_spans_take_the_cycle_from_the_handoff_not_the_grade_line _ =
  let spans = Metrics.grade_spans (Metrics.edges_of_text rules4) in
  assert_equal ~printer:(fun l -> String.concat "," (List.map string_of_int l))
    [ 1; 2; 3; 4 ] (List.map (fun (s : Metrics.grade_span) -> s.g_cycle) spans);
  assert_equal [ "0ccf25d"; "61420a4"; "cc58737"; "d194196" ]
    (List.map (fun (s : Metrics.grade_span) -> s.g_commit) spans);
  let last = List.nth spans 3 in
  assert_equal ("2026-11-21T20:52:09Z", "2026-11-21T21:14:59Z") (last.handed_at, last.graded_at)

(* ---------- the transcript reader ---------- *)

let jline fields = Yojson.Safe.to_string (`Assoc fields)
let user ?(ts = "2026-11-21T20:53:27.705Z") text =
  jline [ ("type", `String "user"); ("timestamp", `String ts); ("sessionId", `String "s1"); ("agentId", `String "a1");
          ("message", `Assoc [ ("role", `String "user"); ("content", `String text) ]) ]
let assistant ?(model = "claude-opus-5-5") ?(tools = []) ~ts ~id (i, o, cr, cw) =
  jline [ ("type", `String "assistant"); ("timestamp", `String ts); ("isSidechain", `Bool true);
          ("message", `Assoc [ ("id", `String id); ("model", `String model);
                               ("content", `List (List.map (fun t -> `Assoc [ ("type", `String "tool_use"); ("id", `String t) ]) tools));
                               ("usage", `Assoc [ ("input_tokens", `Int i); ("output_tokens", `Int o);
                                                  ("cache_read_input_tokens", `Int cr);
                                                  ("cache_creation_input_tokens", `Int cw) ]) ]) ]

(* m1 streams over three lines that repeat its usage, output growing;
   m2 is one line; a synthetic message and two junk lines ride along. *)
let tx_text = Gen.text [
    user "Grade node-rules-4-lint-hardening at d19419614da69469e0ff65abc921b2406742e2c1.";
    assistant ~ts:"2026-11-21T20:53:31.726Z" ~id:"m1" ~tools:[ "t1" ] (2, 100, 0, 35843);
    assistant ~ts:"2026-11-21T20:53:32.512Z" ~id:"m1" ~tools:[ "t1"; "t2" ] (2, 328, 0, 35843);
    assistant ~ts:"2026-11-21T20:53:33.000Z" ~id:"m1" ~tools:[ "t2" ] (2, 328, 0, 35843);
    "not json";
    jline [ ("type", `String "assistant"); ("timestamp", `String "2026-11-21T20:53:34.000Z"); ("message", `Assoc []) ];
    assistant ~ts:"2026-11-21T21:14:40.000Z" ~id:"m2" ~tools:[ "t3" ] (1, 50, 35843, 120);
    assistant ~model:"<synthetic>" ~ts:"2026-11-21T21:14:47.995Z" ~id:"m3" (0, 0, 0, 0) ]

let case_parse_counts_each_message_once_and_keeps_its_last_snapshot _ =
  let tx = Claude_tx.parse tx_text in
  assert_equal ~printer:string_of_int 3 (List.length tx.msgs);
  assert_equal ~printer:string_of_int 328 (List.hd tx.msgs).usage.output;
  assert_equal [ "t1"; "t2"; "t3" ] tx.tool_use_ids;
  assert_equal ~printer:string_of_int 2 tx.skipped_lines;
  assert_equal ("s1", "a1") (tx.session, tx.agent);
  assert_equal ("2026-11-21T20:53:27.705Z", "2026-11-21T21:14:47.995Z") (tx.first_ts, tx.last_ts)

let case_cost_sums_fields_separately_and_ignores_synthetic_models _ =
  let c = Claude_tx.cost (Claude_tx.parse tx_text) in
  assert_equal ~printer:string_of_float 1280.29 c.wall_s;
  assert_equal ~printer:string_of_int 3 c.tool_calls;
  assert_equal ~printer:string_of_int (2 + 1 + 0) c.tokens_in;
  assert_equal ~printer:string_of_int (328 + 50) c.tokens_out;
  assert_equal ~printer:string_of_int 35843 c.tokens_cache_read;
  assert_equal ~printer:string_of_int (35843 + 120) c.tokens_cache_write;
  assert_equal ~printer:string_of_int (1 + 35843 + 120 + 50) c.context_end;   (* m2: the synthetic m3 is skipped *)
  assert_equal ~printer:Fun.id "claude-opus-5-5" c.model

let case_seconds_reads_milliseconds_and_whole_seconds _ =
  let s ts = match Claude_tx.seconds ts with Some f -> Printf.sprintf "%.3f" f | None -> "None" in
  assert_equal ~printer:Fun.id "1795294407.705" (s "2026-11-21T20:53:27.705Z");
  assert_equal ~printer:Fun.id "1795294407.000" (s "2026-11-21T20:53:27Z");
  assert_equal ~printer:Fun.id "None" (s "2026-11-21 20:53:27");
  assert_equal ~printer:Fun.id "None" (s "")

let case_a_grade_transcript_names_its_node_and_commit_inside_the_window _ =
  let tx = Claude_tx.parse tx_text in
  let node = "node-rules-4-lint-hardening" and commit = "d19419614da69469e0ff65abc921b2406742e2c1" in
  assert_bool "names it" (Claude_tx.names_grade tx ~node ~commit);
  assert_bool "other node" (not (Claude_tx.names_grade tx ~node:"node-rules-2-constraints-lint" ~commit));
  assert_bool "other commit" (not (Claude_tx.names_grade tx ~node ~commit:"cc58737c992ae02910da9fce81399b55ac958ad3"));
  assert_bool "short commit" (not (Claude_tx.names_grade tx ~node ~commit:"d19"));
  let w h g = Claude_tx.in_window tx ~handed_at:h ~graded_at:g in
  assert_bool "real window" (w "2026-11-21T20:52:09Z" "2026-11-21T21:14:59Z");
  assert_bool "grade stamped in the last line's second" (w "2026-11-21T20:52:09Z" "2026-11-21T21:14:47Z");
  assert_bool "starts before the handoff" (not (w "2026-11-21T20:53:28Z" "2026-11-21T21:14:59Z"));
  assert_bool "ends after the grade" (not (w "2026-11-21T20:52:09Z" "2026-11-21T21:14:46Z"))

let case_meta_names_the_parent_tool_call _ =
  assert_equal (Some "toolu_01") (Claude_tx.meta_tool_use_id {|{"agentType":"general-purpose","toolUseId":"toolu_01"}|});
  assert_equal None (Claude_tx.meta_tool_use_id {|{"agentType":"x"}|});
  assert_equal None (Claude_tx.meta_tool_use_id "not json")

let case_tally_buckets_add_up_to_the_grades _ =
  assert_bool "zero" (Metrics.buckets_add_up Metrics.zero);
  assert_bool "mixed" (Metrics.buckets_add_up { Metrics.zero with grades = 3; unchecked = 2; owner_graded = 1 });
  assert_bool "lost one" (not (Metrics.buckets_add_up { Metrics.zero with grades = 3; unchecked = 2 }));
  assert_bool "bad usage is a handoff bucket"
    (Metrics.buckets_add_up { Metrics.zero with handoffs = 2; authored = 1; author_bad_usage = 1 });
  assert_bool "lost a handoff" (not (Metrics.buckets_add_up { Metrics.zero with handoffs = 2; authored = 1 }));
  assert_bool "a self-checked pi grade is a grade bucket"
    (Metrics.buckets_add_up { Metrics.zero with grades = 2; checked = 1; self_checked = 1 });
  assert_equal ~printer:string_of_int 1
    (match Metrics.tally_json { Metrics.zero with self_checked = 1 } with
     | `Assoc fs -> (match List.assoc_opt "self_checked" fs with Some (`Int n) -> n | _ -> -1) | _ -> -1)

(* ---------- the harness report (scrape.1) ---------- *)

(* ?task adds the <task-id> key; ~tool:"" leaves out <tool-use-id>,
   the shape of a resumed agent's later report *)
let notification ?(ts = "2026-11-21T21:14:48.003Z") ?(op = "enqueue") ?task id (st, tu, ms) =
  let key k v = if v = "" then "" else Printf.sprintf "<%s>%s</%s>\n" k v k in
  jline [ ("type", `String "queue-operation"); ("operation", `String op); ("timestamp", `String ts);
          ("content", `String (Printf.sprintf
             "<task-notification>\n%s%s<status>completed</status>\n<usage><subagent_tokens>%d</subagent_tokens><tool_uses>%d</tool_uses><duration_ms>%d</duration_ms></usage>\n</task-notification>"
             (key "task-id" (Option.value task ~default:"")) (key "tool-use-id" id) st tu ms)) ]

let case_reports_come_from_enqueue_lines_and_the_last_one_wins _ =
  let quoting = jline [ ("type", `String "assistant"); ("timestamp", `String "2026-11-21T22:00:00.000Z");
                        ("message", `Assoc [ ("id", `String "mx"); ("content", `String
                          "<tool-use-id>toolu_a</tool-use-id><usage><subagent_tokens>1</subagent_tokens><tool_uses>1</tool_uses><duration_ms>1</duration_ms></usage>") ]) ] in
  let text = Gen.text [
      notification "toolu_a" (173523, 52, 1280300);
      notification ~op:"remove" "toolu_b" (9, 9, 9);
      quoting;
      notification "toolu_c" (100, 1, 1000);
      notification ~ts:"2026-11-21T23:00:00.000Z" "toolu_c" (200, 2, 2000);
      "not json \"queue-operation\"" ] in
  let rs = Claude_tx.reports_of_text text in
  assert_equal ~printer:(String.concat ",") [ "toolu_a"; "toolu_c" ] (List.map fst rs);
  let a = List.assoc "toolu_a" rs and c = List.assoc "toolu_c" rs in
  assert_equal (52, 1280300, 173523, "2026-11-21T21:14:48.003Z")
    (a.r_tool_uses, a.r_duration_ms, a.r_subagent_tokens, a.r_at);
  assert_equal ~printer:string_of_int 2 c.r_tool_uses

(* The first stop reports under both keys; a resumed agent's later
   stop reports under its task id alone, and that later one wins. *)
let case_a_resumed_agents_later_report_wins_under_its_task_id _ =
  let rs = Claude_tx.reports_of_text (Gen.text [
      notification ~task:"a1" "toolu_a" (100, 3, 1000);
      notification ~ts:"2026-11-21T23:00:00.000Z" ~task:"a1" "" (150, 5, 9000) ]) in
  assert_equal ~printer:string_of_int 3 (List.assoc "toolu_a" rs).r_tool_uses;
  assert_equal ~printer:string_of_int 5 (List.assoc "a1" rs).r_tool_uses;
  assert_equal ~printer:Fun.id "2026-11-21T23:00:00.000Z" (List.assoc "a1" rs).r_at

let report ?(at = "2026-11-21T21:14:48.003Z") (st, tu, ms) =
  { Claude_tx.r_at = at; r_tool_uses = tu; r_duration_ms = ms; r_subagent_tokens = st }

let case_agrees_allows_a_small_context_undercount_and_nothing_else _ =
  let c = Claude_tx.cost (Claude_tx.parse tx_text) in   (* tools 3, wall 1280.29, context 36014 *)
  let ok label want r = assert_equal ~msg:label ~printer:string_of_bool want (Claude_tx.agrees c r) in
  ok "exact" true (report (36014, 3, 1280300));
  ok "final output logged short, under 1% (seen: at most 0.74%)" true (report (36014 + 360, 3, 1280300));
  ok "wall within a second" true (report (36014, 3, 1281200));
  ok "one tool call off" false (report (36014, 4, 1280300));
  ok "context over the report" false (report (36013, 3, 1280300));
  ok "context more than 1% short" false (report (36014 + 400, 3, 1280300));
  ok "wall off by 2 s" false (report (36014, 3, 1282300))

(* A renamed usage key must never read as 0 tokens and pass the check. *)
let case_a_usage_line_missing_a_count_is_skipped_and_fails_the_check _ =
  let renamed = jline [ ("type", `String "assistant"); ("timestamp", `String "2026-11-21T21:14:40.500Z");
                        ("message", `Assoc [ ("id", `String "m9"); ("model", `String "claude-opus-5-5");
                                             ("content", `List []);
                                             ("usage", `Assoc [ ("input_tokens", `Int 1); ("output_tokenz", `Int 9);
                                                                ("cache_read_input_tokens", `Int 0);
                                                                ("cache_creation_input_tokens", `Int 0) ]) ]) ] in
  let tx = Claude_tx.parse (tx_text ^ Gen.text [ renamed ]) in
  assert_equal ~printer:string_of_int 1 tx.bad_usage;
  assert_equal ~printer:string_of_int 3 tx.skipped_lines;
  assert_equal ~printer:string_of_int 3 (List.length tx.msgs);
  assert_bool "same cost, but it does not check" (not (Claude_tx.checks tx (report (36014, 3, 1280300))));
  assert_bool "the clean transcript checks" (Claude_tx.checks (Claude_tx.parse tx_text) (report (36014, 3, 1280300)))

(* A grader resumed by a follow-up writes after its report: the cut
   at r_at must reproduce the report, the full file keeps the rest. *)
let case_parse_until_cuts_the_transcript_at_the_report _ =
  let resumed = tx_text ^ Gen.text [
      assistant ~ts:"2026-11-21T21:20:00.000Z" ~id:"m4" ~tools:[ "t4" ] (1, 9, 36000, 10) ] in
  let full = Claude_tx.cost (Claude_tx.parse resumed) in
  let cut = Claude_tx.cost (Claude_tx.parse ?until:(Claude_tx.seconds "2026-11-21T21:14:48.003Z") resumed) in
  assert_equal ~printer:string_of_int 4 full.tool_calls;
  assert_equal ~printer:string_of_int 3 cut.tool_calls;
  assert_equal ~printer:string_of_float 1280.29 cut.wall_s;
  assert_bool "cut agrees with its report" (Claude_tx.agrees cut (report (36014, 3, 1280300)))

let case_an_off_shape_model_is_recorded_as_other _ =
  let text = Gen.text [ user "x"; assistant ~model:"sk-ant-api03-secret" ~ts:"2026-11-21T20:53:31.726Z" ~id:"m1" (1, 1, 1, 1) ] in
  assert_equal ~printer:Fun.id "other" (Claude_tx.cost (Claude_tx.parse text)).model;
  assert_equal ~printer:Fun.id "E_METRIC_VALUE" (code (Metrics.validate (sample ~model:"sk-ant-api03-secret" ())));
  assert_equal ~printer:Fun.id "ok" (code (Metrics.validate (sample ~model:"other" ())));
  (* Str's $ matches before a newline: nothing may ride after one *)
  List.iter (fun m ->
      assert_equal ~msg:(String.escaped m) ~printer:Fun.id "E_METRIC_VALUE" (code (Metrics.validate (sample ~model:m ())));
      let t = Gen.text [ user "x"; assistant ~model:m ~ts:"2026-11-21T20:53:31.726Z" ~id:"m1" (1, 1, 1, 1) ] in
      assert_equal ~msg:(String.escaped m) ~printer:Fun.id "other" (Claude_tx.cost (Claude_tx.parse t)).model)
    [ "other\nhunter2-secret"; "claude-a\nx"; "unknown\n" ];
  assert_equal ~printer:Fun.id "E_METRIC_VALUE" (code (Metrics.validate (sample ~at:"2026-11-21T20:53:27Z\nx" ())))

(* ---------- author windows (scrape.2) ---------- *)

(* Two nodes: b was created with a, so b's first window starts at a's
   handoff (skipping a's grade/land casts so pipelined authoring during
   background grading is captured); a's cycle 2 window starts at a's own
   needs_fix grade, not at the owner's resume after the block. *)
let two_nodes = [
  ("a", Gen.edge ~ts:"2026-11-21T10:00:00Z" "create" "" "todo");
  ("b", Gen.edge ~ts:"2026-11-21T10:00:01Z" ~deps:[ "a" ] "create" "" "todo");
  ("a", Gen.edge ~ts:"2026-11-21T11:00:00Z" ~commit:"aaaaaaa1" "handoff" "todo" "handed_off");
  ("a", Gen.edge ~ts:"2026-11-21T11:10:00Z" ~cycle:2 ~verdict:"needs_fix" "grade" "handed_off" "blocked");
  ("a", Gen.edge ~ts:"2026-11-21T12:00:00Z" ~cycle:2 "resume" "blocked" "todo");
  ("a", Gen.edge ~ts:"2026-11-21T12:00:30Z" ~cycle:2 ~commit:"aaaaaaa2" "handoff" "todo" "handed_off");
  ("a", Gen.edge ~ts:"2026-11-21T12:10:00Z" ~cycle:2 ~verdict:"ship" "grade" "handed_off" "approved");
  ("a", Gen.edge ~ts:"2026-11-21T12:10:05Z" ~cycle:2 "land" "approved" "landed");
  ("b", Gen.edge ~ts:"2026-11-21T13:00:00Z" ~commit:"bbbbbbb1" "handoff" "todo" "handed_off") ]
  |> List.map (fun (n, l) -> (n, List.hd (Metrics.edges_of_text l)))

let case_author_spans_start_at_the_previous_quest_edge_but_never_a_resume _ =
  let span n = List.map (fun (s : Metrics.author_span) -> (s.a_cycle, s.a_from, s.a_upto)) (Metrics.author_spans ~node:n two_nodes) in
  let p = function (c, f, u) -> Printf.sprintf "(%d %s %s)" c f u in
  assert_equal ~printer:(fun l -> String.concat " " (List.map p l))
    [ (1, "2026-11-21T10:00:01Z", "2026-11-21T11:00:00Z"); (2, "2026-11-21T11:10:00Z", "2026-11-21T12:00:30Z") ] (span "a");
  assert_equal ~printer:(fun l -> String.concat " " (List.map p l))
    [ (1, "2026-11-21T12:00:30Z", "2026-11-21T13:00:00Z") ] (span "b")

let session_line ?(side = false) ?(tools = []) ~ts ~id (i, o, cr, cw) =
  jline [ ("type", `String "assistant"); ("timestamp", `String ts); ("isSidechain", `Bool side);
          ("sessionId", `String "main1");
          ("message", `Assoc [ ("id", `String id); ("model", `String "claude-opus-5-5");
                               ("content", `List (List.map (fun (tid, cmd) ->
                                    `Assoc [ ("type", `String "tool_use"); ("id", `String tid); ("name", `String "Bash");
                                             ("input", `Assoc [ ("command", `String cmd) ]) ]) tools));
                               ("usage", `Assoc [ ("input_tokens", `Int i); ("output_tokens", `Int o);
                                                  ("cache_read_input_tokens", `Int cr);
                                                  ("cache_creation_input_tokens", `Int cw) ]) ]) ]
let tool_result ~ts tid text =
  jline [ ("type", `String "user"); ("timestamp", `String ts);
          ("message", `Assoc [ ("content", `List [ `Assoc [ ("type", `String "tool_result"); ("tool_use_id", `String tid);
                                                             ("content", `String text) ] ]) ]) ]

let sha = "bbbbbbb1c0ffee00000000000000000000000000"
let main_session = Gen.text [
    session_line ~ts:"2026-11-21T12:30:00.000Z" ~id:"w1" ~tools:[ ("t1", "make check") ] (2, 10, 100, 5);
    session_line ~ts:"2026-11-21T12:30:01.000Z" ~id:"w1" ~tools:[ ("t1", "make check") ] (2, 40, 100, 5);
    session_line ~side:true ~ts:"2026-11-21T12:31:00.000Z" ~id:"sub" (9, 9999, 9999, 9);
    session_line ~ts:"2026-11-21T12:59:59.000Z" ~id:"w2"
      ~tools:[ ("t2", "./bin/bp3 q quest1 u b handoff --commit \"$(git rev-parse HEAD)\" --reason x") ] (1, 5, 200, 0);
    tool_result ~ts:"2026-11-21T13:00:00.200Z" "t2" ("{\"ok\":true,\"state\":\"handed_off\",\"commit\":\"" ^ sha ^ "\"}");
    tool_result ~ts:"2026-11-21T13:00:00.300Z" "t1" "check ok" ]

let case_parse_session_keeps_the_main_thread_and_handoff_results _ =
  let s = Claude_tx.parse_session main_session in
  assert_equal ~printer:Fun.id "main1" s.s_id;
  assert_equal [ "w1"; "w2" ] (List.map (fun (m : Claude_tx.msg) -> m.id) s.s_msgs);
  assert_equal ~printer:string_of_int 40 (List.hd s.s_msgs).usage.output;
  assert_equal [ "t1"; "t2" ] (List.map fst s.s_tools);
  assert_equal [ "t2" ] (List.map fst s.s_results)

(* b's window (two_nodes): from a's land to b's handoff *)
let b_from = Option.get (Claude_tx.seconds "2026-11-21T12:10:05Z")
let b_upto = Option.get (Claude_tx.seconds "2026-11-21T13:00:00Z")

let case_casts_handoff_by_the_result_commit_or_a_command_prefix_inside_the_window _ =
  let s = Claude_tx.parse_session main_session in
  let casts ?(from = b_from) ?(upto = b_upto) s node commit =
    Claude_tx.casts_handoff s ~quest:"quest1" ~node ~commit ~from ~upto in
  assert_bool "result holds the full commit" (casts s "b" sha);
  assert_bool "another node" (not (casts s "a" sha));
  assert_bool "another commit" (not (casts s "b" "cccccccccccccccc"));
  assert_bool "the call ran before the window" (not (casts ~from:(b_upto +. 10.) ~upto:(b_upto +. 100.) s "b" sha));
  let literal = Claude_tx.parse_session (Gen.text [
      session_line ~ts:"2026-11-21T12:59:59.000Z" ~id:"w9" ~tools:[ ("t9", "bp3 q quest1 u b handoff --commit bbbbbbb1") ] (1, 1, 1, 1) ]) in
  assert_bool "command names the commit" (casts literal "b" sha);
  (* measure.1 cycle 2: the node may be a variable the same command sets, as the quest may *)
  let var cmd = Claude_tx.parse_session (Gen.text [
      session_line ~ts:"2026-11-21T12:59:59.000Z" ~id:"w7" ~tools:[ ("t7", cmd) ] (1, 1, 1, 1) ]) in
  assert_bool "n $N set to b" (casts (var "Q=quest1; N=b; bp3 q $Q n $N e handoff --commit bbbbbbb1") "b" sha);
  assert_bool "n \"${N}\" set to b" (casts (var "N=b; bp3 q quest1 n \"${N}\" e handoff --commit bbbbbbb1") "b" sha);
  assert_bool "u $N set to b" (casts (var "N=b; bp3 q quest1 u $N handoff --commit bbbbbbb1") "b" sha);
  assert_bool "N set to another node" (not (casts (var "N=a; bp3 q quest1 n $N e handoff --commit bbbbbbb1") "b" sha));
  assert_bool "N never set" (not (casts (var "bp3 q quest1 n $N e handoff --commit bbbbbbb1") "b" sha));
  (* grader probe (round 1): a later read that greps the same words *)
  let later = Claude_tx.parse_session (Gen.text [
      session_line ~ts:"2026-11-21T14:00:00.000Z" ~id:"r1" ~tools:[ ("r1t", "./bin/bp3 q quest1 n b r | grep handoff") ] (1, 1, 1, 1);
      tool_result ~ts:"2026-11-21T14:00:01.000Z" "r1t" ("{\"edge\":\"handoff\",\"to\":\"handed_off\",\"commit\":\"" ^ sha ^ "\"}") ]) in
  assert_bool "a later read is not the cast" (not (casts later "b" sha));
  (* test-pyramid tier.2: --commit "$SHA" and a result cut to {ok, state} *)
  let cut ok_text = Claude_tx.parse_session (Gen.text [
      session_line ~ts:"2026-11-21T12:59:59.000Z" ~id:"w8" ~tools:[ ("t8", "bp3 q quest1 u b handoff --commit \"$SHA\" | jq -c '{ok, state}'") ] (1, 1, 1, 1);
      tool_result ~ts:"2026-11-21T13:00:00.200Z" "t8" ok_text ]) in
  assert_bool "a successful move, commit cut away" (casts (cut "{\"ok\":true,\"state\":\"handed_off\"}") "b" sha);
  assert_bool "a refusal that names handed_off" (not (casts (cut "{\"ok\":false,\"error\":{\"facts\":{\"state\":\"handed_off\"}}}") "b" sha));
  (* grader probe (round 2): node ids repeat across quests *)
  let other cmd text = Claude_tx.parse_session (Gen.text [
      session_line ~ts:"2026-11-21T12:59:59.000Z" ~id:"w7" ~tools:[ ("t7", cmd) ] (1, 1, 1, 1);
      tool_result ~ts:"2026-11-21T13:00:00.200Z" "t7" text ]) in
  assert_bool "another quest's node with the same id"
    (not (casts (other "bp3 q other-quest n b e handoff --commit \"$SHA\" | jq -c '{ok, state}'"
                   "{\"ok\":true,\"state\":\"handed_off\"}") "b" sha));
  assert_bool "a result that shows another quest"
    (not (casts (other "bp3 q quest1 n b e handoff --commit \"$SHA\""
                   "{\"ok\":true,\"quest\":\"other-quest\",\"node\":\"b\",\"state\":\"handed_off\"}") "b" sha));
  (* test-pyramid tier.2 cycle 1: the result was cut two hex into the commit *)
  let head_c v = other "bp3 q quest1 n b e handoff --commit \"$SHA\" | head -c 120"
      ("{\"ok\":true,\"quest\":\"quest1\",\"node\":\"b\",\"state\":\"handed_off\",\"cycle\":1,\"commit\":\"" ^ v) in
  assert_bool "cut inside our commit" (casts (head_c "bb") "b" sha);
  (* test-pyramid unit.2 cycle 2: cut mid-commit, then the next output line *)
  assert_bool "cut, then another line" (casts (head_c "bbbbbbb1c0\nbbbbbbb") "b" sha);
  assert_bool "cut after one hex is too little" (not (casts (head_c "b") "b" sha));
  (* grader probe C (round 3): a sibling's cast names b in its reason *)
  assert_bool "a sibling's cast that names b"
    (not (casts (other "bp3 q quest1 n a e handoff --commit \"$C\" --reason 'unblocks b' | jq -c '{ok,state}'"
                   "{\"ok\":true,\"state\":\"handed_off\"}") "b" sha));
  (* grader probe F3: another quest's b cast, then a read of ours *)
  assert_bool "another quest's cast plus a read of ours"
    (not (casts (other "bp3 q other-quest n b e handoff --commit \"$S\" | jq -c '{ok,quest,node,state}'; bp3 q quest1 n b r | jq -c '{quest,node,state}'"
                   "{\"ok\":true,\"quest\":\"other-quest\",\"node\":\"b\",\"state\":\"handed_off\"}\n{\"quest\":\"quest1\",\"node\":\"b\",\"state\":\"handed_off\"}") "b" sha));
  (* real casts set the quest in a variable first *)
  assert_bool "Q=quest1 && bp3 q $Q n b e handoff"
    (casts (other "Q=quest1 && ./bin/bp3 q $Q n b e handoff --commit \"$SHA\" | jq -c '{ok, state}'"
              "{\"ok\":true,\"state\":\"handed_off\"}") "b" sha);
  assert_bool "a variable set to another quest"
    (not (casts (other "Q=other-quest && ./bin/bp3 q \"$Q\" n b e handoff | jq -c '{ok, state}'"
                   "{\"ok\":true,\"state\":\"handed_off\"}") "b" sha));
  assert_bool "cut inside another commit" (not (casts (head_c "cc") "b" sha))

(* A queue-operation line quoting "tool_result" and "handed_off" passes
   the cheap filter and has no message: it must read as nothing. *)
let case_a_line_without_a_message_never_stops_the_reader _ =
  let odd = jline [ ("type", `String "queue-operation"); ("operation", `String "enqueue");
                    ("timestamp", `String "2026-11-21T12:40:00.000Z");
                    ("content", `String "a tool_result said handed_off"); ("message", `Null) ] in
  let s = Claude_tx.parse_session (main_session ^ Gen.text [ odd; "[1,2]"; "{\"type\":\"assistant\",\"message\":[1]}" ]) in
  assert_equal [ "w1"; "w2" ] (List.map (fun (m : Claude_tx.msg) -> m.id) s.s_msgs);
  let tx = Claude_tx.parse (tx_text ^ Gen.text [ odd; "{\"type\":\"assistant\",\"message\":null}" ]) in
  assert_equal ~printer:string_of_int 3 (List.length tx.msgs)

let case_assign_counts_each_message_once_and_never_a_subagents _ =
  let s = Claude_tx.parse_session main_session in
  let secs ts = Option.get (Claude_tx.seconds ts) in
  (* both windows hold 12:59:59..13:00:00; w2 belongs to the first *)
  let ws = Claude_tx.assign s [ ("x", secs "2026-11-21T12:00:00Z", secs "2026-11-21T13:00:00Z");
                                ("y", secs "2026-11-21T12:59:59Z", secs "2026-11-21T14:00:00Z") ] in
  let ids = List.map (fun (w : Claude_tx.window_spend) ->
      (w.w_key, List.map (fun (m : Claude_tx.msg) -> m.id) w.w_msgs, w.w_tools, w.w_bad)) ws in
  let show (k, ms, t, b) = Printf.sprintf "%s:%s/%d/%d" k (String.concat "," ms) t b in
  assert_equal ~printer:(fun l -> String.concat " " (List.map show l)) [ ("x", [ "w1"; "w2" ], 2, 0); ("y", [], 0, 0) ] ids;
  let w = List.hd ws in
  let c = Claude_tx.author_cost w.w_msgs w.w_tools in
  assert_equal ~printer:string_of_int 45 c.tokens_out;    (* w1's last snapshot 40 + w2 5; the sidechain 9999 never *)
  assert_equal ~printer:string_of_int 300 c.tokens_cache_read

(* usage.1: a main-thread line whose usage lacks a count is kept as a
   stamp, and fails the first window that holds it, and only that one *)
let usage_less ~ts ~id =
  jline [ ("type", `String "assistant"); ("timestamp", `String ts); ("sessionId", `String "main1");
          ("message", `Assoc [ ("id", `String id); ("model", `String "claude-opus-5-5"); ("content", `List []);
                               ("usage", `Assoc [ ("input_tokens", `Int 1); ("cache_read_input_tokens", `Int 1);
                                                  ("cache_creation_input_tokens", `Int 1) ]) ]) ]

let case_a_usage_less_line_fails_the_first_window_that_holds_it _ =
  let s = Claude_tx.parse_session (main_session ^ Gen.text [
      usage_less ~ts:"2026-11-21T12:59:59.500Z" ~id:"w3";      (* in both windows *)
      usage_less ~ts:"2026-11-21T15:00:00.000Z" ~id:"w4" ]) in (* in neither *)
  assert_equal [ "2026-11-21T12:59:59.500Z"; "2026-11-21T15:00:00.000Z" ] s.s_bad_at;
  assert_equal [ "w1"; "w2" ] (List.map (fun (m : Claude_tx.msg) -> m.id) s.s_msgs);
  let secs ts = Option.get (Claude_tx.seconds ts) in
  let ws = Claude_tx.assign s [ ("x", secs "2026-11-21T12:00:00Z", secs "2026-11-21T13:00:00Z");
                                ("y", secs "2026-11-21T12:59:59Z", secs "2026-11-21T14:00:00Z") ] in
  assert_equal ~printer:(fun l -> String.concat "," (List.map string_of_int l)) [ 1; 0 ]
    (List.map (fun (w : Claude_tx.window_spend) -> w.w_bad) ws)

(* law: across any windows, every usage-less line inside one of them
   is counted exactly once, and one outside all of them never *)
let law_each_usage_less_line_fails_at_most_one_window =
  let stamp o = Printf.sprintf "2026-11-21T12:00:%02dZ" o in
  let gen = QCheck2.Gen.(pair (list_size (int_range 0 12) (int_range 0 59))
                              (list_size (int_range 0 5) (pair (int_range 0 59) (int_range 0 59)))) in
  QCheck2.Test.make ~count:300 ~name:"law_each_usage_less_line_fails_at_most_one_window" gen
    (fun (bad, spans) ->
       let secs o = Option.get (Claude_tx.seconds (stamp o)) in
       let windows = List.mapi (fun i (a, b) -> (string_of_int i, secs (min a b), secs (max a b))) spans in
       let s = { Claude_tx.s_id = "s"; s_msgs = []; s_tools = []; s_bash = []; s_results = [];
                 s_bad_at = List.map stamp bad; s_marks = []; s_results_at = []; s_events = []; s_user_steps = [] } in
       let held o = List.exists (fun (_, f, u) -> secs o >= f && secs o < u +. 1.) windows in
       let total = List.fold_left (fun acc (w : Claude_tx.window_spend) -> acc + w.w_bad) 0 (Claude_tx.assign s windows) in
       total = List.length (List.filter held bad))

(* ---------- the node-cost deriver (derive.1) ---------- *)

let case_cycle_timing_splits_todo_and_handed_off _ =
  let d = Metrics.cycle_dwell (Metrics.edges_of_text rules4) in
  let at c st = List.fold_left (fun acc (c', st', s) -> if c' = c && st' = st then acc + s else acc) 0 d in
  let p (a, b) = Printf.sprintf "(%d, %d)" a b in
  assert_equal ~msg:"cycle 4" ~printer:p (8, 1370) (at 4 "todo", at 4 "handed_off");
  assert_equal ~msg:"cycle 1: create to handoff" ~printer:p (4318, 662) (at 1 "todo", at 1 "handed_off");
  assert_equal ~msg:"the cap block, cycle 3" ~printer:string_of_int 75035 (at 3 "blocked");
  let ss = Metrics.derive_timing ~quest:"q" ~node:"node-a" (Metrics.edges_of_text rules4) in
  assert_equal ~printer:string_of_int 12 (List.length ss);
  let blk3 =
    List.find (fun (s : Metrics.sample) -> s.cycle = 3 && s.metric = "cycle.blocked_s") ss in
  assert_equal ~printer:string_of_float 75035. blk3.value;
  List.iter (fun (s : Metrics.sample) ->
      assert_equal ~msg:"derived samples refuse a write" ~printer:Fun.id "E_METRIC_DERIVED" (code (Metrics.validate s))) ss

let case_blocked_dwell_subtracted_from_author_wall_s _ =
  (* Ticket #133: needs_fix -> block (11884s) -> owner resume -> handoff -> ship:
     author.wall_s excludes the 11884s blocked dwell while timing.blocked_s records 11884. *)
  let edge ts e c to_ commit =
    { Metrics.e_ts = ts; e_edge = e; e_cycle = c; e_commit = commit; e_to = to_; e_decider = ""; e_mechanical = false; e_session_id = None; e_skip_verify = None } in
  let sha1 = "1111111111111111111111111111111111111111" in
  let sha2 = "2222222222222222222222222222222222222222" in
  let edges = [
    edge "2026-12-18T10:00:00Z" "create" 1 "todo" None;
    edge "2026-12-18T10:05:00Z" "handoff" 1 "handed_off" (Some sha1);
    edge "2026-12-18T10:06:00Z" "grade" 2 "todo" None;
    edge "2026-12-18T10:08:00Z" "block" 2 "blocked" None;
    edge "2026-12-18T13:26:04Z" "resume" 3 "todo" None;
    edge "2026-12-18T13:30:04Z" "handoff" 3 "handed_off" (Some sha2);
    edge "2026-12-18T13:32:04Z" "grade" 3 "landed" None;
  ] in
  let ivs = Metrics.blocked_intervals edges in
  assert_equal ~printer:string_of_int 1 (List.length ivs);
  let t_from = Option.get (Tx.seconds "2026-12-18T10:08:00Z") in
  let t_upto = Option.get (Tx.seconds "2026-12-18T13:30:04Z") in
  assert_equal ~printer:string_of_float 240. (Metrics.subtract_blocked_s ~blocked:ivs ~from:t_from ~upto:t_upto);
  let derived = Metrics.derive_timing ~quest:"q-blk" ~node:"nd" edges in
  let blk2 = List.find (fun (s : Metrics.sample) -> s.cycle = 2 && s.metric = "cycle.blocked_s") derived in
  assert_equal ~printer:string_of_float 11884. blk2.value;
  (* author_pass writes author.wall_s = 240 (excluding 11884s blocked dwell) *)
  let jline fields = Yojson.Safe.to_string (`Assoc fields) in
  let cast_line id hms sha =
    jline [ ("type", `String "assistant"); ("timestamp", `String ("2026-12-18T" ^ hms ^ ".000Z"));
            ("isSidechain", `Bool false); ("sessionId", `String "s-blk");
            ("message", `Assoc [ ("id", `String id); ("model", `String "claude-sonnet-4-6"); ("stop_reason", `String "tool_use");
                                 ("content", `List [ `Assoc [ ("type", `String "tool_use"); ("id", `String ("t-" ^ id)); ("name", `String "Bash");
                                                              ("input", `Assoc [ ("command", `String ("bp3 q q-blk n nd e handoff --commit " ^ String.sub sha 0 7)) ]) ] ]);
                                 ("usage", `Assoc [ ("input_tokens", `Int 10); ("output_tokens", `Int 5);
                                                    ("cache_read_input_tokens", `Int 0); ("cache_creation_input_tokens", `Int 0) ]) ]) ] in
  let res_line tid hms =
    jline [ ("type", `String "user"); ("timestamp", `String ("2026-12-18T" ^ hms ^ ".000Z"));
            ("isSidechain", `Bool false);
            ("message", `Assoc [ ("content", `List [ `Assoc [ ("type", `String "tool_result"); ("tool_use_id", `String tid);
                                                              ("content", `String "{\"ok\":true,\"state\":\"handed_off\"}") ] ]) ]) ] in
  let sess = Claude_tx.parse_session (String.concat "\n" [
      cast_line "m1" "10:04:50" sha1; res_line "t-m1" "10:04:55";
      cast_line "m2" "13:29:50" sha2; res_line "t-m2" "13:29:55";
    ]) in
  let all = List.map (fun e -> ("nd", e)) edges in
  let out = Metrics_io.author_pass "q-blk" all [ Metrics_io.Claude_s ("/tmp/s-blk.jsonl", sess) ] in
  let samples, _, tally = Hashtbl.find out "nd" in
  assert_equal ~printer:string_of_int 2 tally.authored;
  let w3 = List.find (fun (s : Metrics.sample) -> s.cycle = 3 && s.metric = "author.wall_s") samples in
  assert_equal ~printer:string_of_float 240. w3.value

let iso t = let g = Unix.gmtime t in
  Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02dZ" (g.tm_year + 1900) (g.tm_mon + 1) g.tm_mday g.tm_hour g.tm_min g.tm_sec

(* A legal FSM walk with growing stamps: the deriver's per-cycle seconds
   add up, state by state, to the dwell bp3 q r reports. *)
let law_cycle_dwell_sums_to_the_rollup_dwell =
  QCheck2.Test.make ~count:300 ~name:"law_cycle_dwell_sums_to_the_rollup_dwell"
    QCheck2.Gen.(pair Gen.fsm_walk (list_size (return 64) (int_range 0 5000)))
    (fun (lines, gaps) ->
      let base = 1795000000. in
      let stamped = List.mapi (fun i l ->
          let t = base +. float_of_int (List.fold_left ( + ) 0 (List.filteri (fun k _ -> k <= i) gaps)) in
          match Yojson.Safe.from_string l with
          | `Assoc fs -> Yojson.Safe.to_string (`Assoc (("ts", `String (iso t)) :: List.remove_assoc "ts" fs))
          | j -> Yojson.Safe.to_string j) lines in
      let text = Gen.text stamped in
      let d = Metrics.cycle_dwell (Metrics.edges_of_text text) in
      let ours st = List.fold_left (fun acc (_, st', s) -> if st' = st then acc + s else acc) 0 d in
      let theirs = (Store.timing_of_text text).t_dwell in
      List.for_all (fun (st, s) -> ours st = s) theirs
      && List.for_all (fun (_, st, _) -> List.mem_assoc st theirs) d)

let law_rollup_ignores_sample_order =
  QCheck2.Test.make ~count:300 ~name:"law_rollup_ignores_sample_order"
    QCheck2.Gen.(pair (list_size (int_range 0 20) gen_sample) (int_range 0 1000))
    (fun (samples, seed) ->
      (* real walls carry milliseconds: a float sum must not depend on order *)
      let samples = List.map (fun (s : Metrics.sample) ->
          if s.metric = "grade.wall_s" then { s with value = s.value /. 1000. } else s) samples in
      let shuffled = List.map snd (List.sort compare
          (List.mapi (fun i s -> ((i * 7919 + seed) mod 1009, s)) samples)) in
      let edges = Metrics.edges_of_text rules4 in
      Metrics.rollup_json (Metrics.rollup ~edges samples) = Metrics.rollup_json (Metrics.rollup ~edges shuffled))

(* node roll-ups add up to the quest's: spend is integer tokens, so the
   sums are exact *)
let law_node_spend_adds_up_to_the_quest =
  QCheck2.Test.make ~count:300 ~name:"law_node_spend_adds_up_to_the_quest"
    (QCheck2.Gen.list_size (QCheck2.Gen.int_range 0 30) gen_sample)
    (fun samples ->
      let nodes = List.sort_uniq compare (List.map (fun (s : Metrics.sample) -> s.node) samples) in
      let spend ss = (Metrics.rollup ~edges:[] ss).r_grade_spend in
      let per_node = List.map (fun n -> spend (List.filter (fun (s : Metrics.sample) -> s.node = n) samples)) nodes in
      List.for_all (fun (k, total) ->
          List.fold_left (fun acc sp -> acc +. List.assoc k sp) 0. per_node = total) (spend samples))

(* a re-scrape appends nothing, so no roll-up moves *)
let law_a_rescrape_changes_no_rollup =
  QCheck2.Test.make ~count:300 ~name:"law_a_rescrape_changes_no_rollup"
    (QCheck2.Gen.list_size (QCheck2.Gen.int_range 0 20) gen_sample)
    (fun samples ->
      let stored, _ = Metrics.dedupe ~existing:[] samples in
      let again, _ = Metrics.dedupe ~existing:stored samples in
      let edges = Metrics.edges_of_text rules4 in
      Metrics.rollup_json (Metrics.rollup ~edges (stored @ again)) = Metrics.rollup_json (Metrics.rollup ~edges stored))

let case_rollup_reports_median_grade_wall_and_spend _ =
  let s m v c = sample ~metric:m ~value:v ~cycle:c () in
  let author m v c = sample ~metric:m ~value:v ~cycle:c ~source:"author-window" () in
  let samples = [ s "grade.wall_s" 100. 1; s "grade.wall_s" 300. 2; s "grade.wall_s" 200. 3;
                  s "grade.tokens_cache_read" 10. 1; s "grade.tokens_cache_read" 5. 2;
                  author "author.tokens_cache_read" 70. 1 ] in
  let j = Metrics.rollup_json (Metrics.rollup ~edges:(Metrics.edges_of_text rules4) samples) in
  let open Yojson.Safe.Util in
  let i k = to_int (member k j) in
  assert_equal ~printer:string_of_int 4 (i "grades");          (* rules.4: four grade edges *)
  assert_equal ~printer:string_of_int 3 (i "grades_measured");
  assert_equal ~printer:string_of_int 4 (i "handoffs");
  assert_equal ~printer:string_of_int 1 (i "handoffs_measured");
  let w k = to_int (member k (member "grade_wall_s" j)) in
  assert_equal ~printer:(fun (a, b, c) -> Printf.sprintf "%d %d %d" a b c) (200, 100, 300) (w "median", w "min", w "max");
  let sp kind k = to_int (member k (member kind (member "spend" j))) in
  assert_equal ~printer:string_of_int 15 (sp "grade" "tokens_cache_read");
  assert_equal ~printer:string_of_int 70 (sp "author" "tokens_cache_read");
  assert_equal (Some 2.5) (Metrics.median [ 1.; 4.; 2.; 3. ])

let pending_tests = []

(* ---------- author time (induct-inline-as-default measure.1) ---------- *)

let jl fields = Yojson.Safe.to_string (`Assoc fields)
let at hms = "2026-11-22T" ^ hms ^ ".000Z"
let a_line ?(stop = "tool_use") ?(tools = []) ~id hms =
  jl [ ("type", `String "assistant"); ("timestamp", `String (at hms)); ("isSidechain", `Bool false);
       ("sessionId", `String "s1");
       ("message", `Assoc [ ("id", `String id); ("model", `String "claude-opus-5-5"); ("stop_reason", `String stop);
                            ("content", `List (List.map (fun t -> `Assoc [ ("type", `String "tool_use"); ("id", `String t);
                                                                          ("name", `String "Bash"); ("input", `Assoc []) ]) tools));
                            ("usage", `Assoc [ ("input_tokens", `Int 1); ("output_tokens", `Int 1);
                                               ("cache_read_input_tokens", `Int 0); ("cache_creation_input_tokens", `Int 0) ]) ]) ]
let r_line ~tool hms =
  jl [ ("type", `String "user"); ("timestamp", `String (at hms)); ("isSidechain", `Bool false);
       ("message", `Assoc [ ("content", `List [ `Assoc [ ("type", `String "tool_result"); ("tool_use_id", `String tool);
                                                         ("content", `String "ok") ] ]) ]) ]
let secs hms = Option.get (Claude_tx.seconds (at hms))

(* The NODE.md trace: tools in parallel, a turn that ended and waited
   for the human, then the handoff cast. *)
let trace_session = Claude_tx.parse_session (String.concat "\n" [
    a_line ~id:"w1" ~tools:[ "t1"; "t2" ] "10:00:05";
    r_line ~tool:"t2" "10:00:20";
    r_line ~tool:"t1" "10:00:35";
    a_line ~id:"w2" ~stop:"end_turn" "10:02:00";
    a_line ~id:"w3" "10:07:00";
    a_line ~id:"w4" ~tools:[ "t3" ] "10:07:10";
    r_line ~tool:"t3" "10:07:40";
    a_line ~id:"w5" ~tools:[ "t9" ] "10:07:05" ])

let times ~from ~upto = Claude_tx.window_times trace_session ~from:(secs from) ~upto:(secs upto)
let triple (w : Claude_tx.window_times) = Printf.sprintf "%g %g %g" w.t_wall w.t_active w.t_tool

let case_author_window_times_follow_the_trace _ =
  assert_equal ~printer:Fun.id "460 155 60" (triple (times ~from:"10:00:00" ~upto:"10:07:40"));
  (* a window opened 2 h before this session's first line: that span is wall, never active *)
  assert_equal ~printer:Fun.id "7660 155 60" (triple (times ~from:"08:00:00" ~upto:"10:07:40"));
  (* an end_turn as the window's last line adds nothing *)
  assert_equal ~printer:Fun.id "150 115 30" (triple (times ~from:"10:00:00" ~upto:"10:02:30"))
  (* t9 (10:07:05) has no result: it adds nothing to the 60 above, a lower bound *)

let case_author_pass_writes_the_window_times _ =
  let cast hms = jl [ ("type", `String "assistant"); ("timestamp", `String (at hms)); ("isSidechain", `Bool false);
                      ("sessionId", `String "s1");
                      ("message", `Assoc [ ("id", `String "w4"); ("model", `String "claude-opus-5-5"); ("stop_reason", `String "tool_use");
                                           ("content", `List [ `Assoc [ ("type", `String "tool_use"); ("id", `String "t3"); ("name", `String "Bash");
                                                                        ("input", `Assoc [ ("command", `String "bp3 q q1 n nd e handoff --commit abc1234") ]) ] ]);
                                           ("usage", `Assoc [ ("input_tokens", `Int 1); ("output_tokens", `Int 1);
                                                              ("cache_read_input_tokens", `Int 0); ("cache_creation_input_tokens", `Int 0) ]) ]) ] in
  let s = Claude_tx.parse_session (String.concat "\n" [
      a_line ~id:"w1" ~tools:[ "t1"; "t2" ] "10:00:05"; r_line ~tool:"t2" "10:00:20"; r_line ~tool:"t1" "10:00:35";
      a_line ~id:"w2" ~stop:"end_turn" "10:02:00"; a_line ~id:"w3" "10:07:00"; cast "10:07:10"; r_line ~tool:"t3" "10:07:40" ]) in
  let edge ts e c = { Metrics.e_ts = "2026-11-22T" ^ ts ^ "Z"; e_edge = e; e_cycle = 1; e_commit = c; e_to = ""; e_decider = ""; e_mechanical = false; e_session_id = None; e_skip_verify = None } in
  let all = [ ("nd", edge "10:00:00" "create" None); ("nd", edge "10:07:40" "handoff" (Some "abc1234def5678abc1234def5678abc1234def56")) ] in
  let out = Metrics_io.author_pass "q1" all [ Metrics_io.Claude_s ("", s) ] in
  let samples, _, (t : Metrics.tally) = Hashtbl.find out "nd" in
  let v m = match List.find_opt (fun (x : Metrics.sample) -> x.metric = m) samples with
    | Some x -> Printf.sprintf "%g" x.value | None -> "-" in
  assert_equal ~printer:string_of_int 1 t.authored;
  assert_equal ~printer:Fun.id "460 155 60" (String.concat " " (List.map v [ "author.wall_s"; "author.active_s"; "author.tool_s" ]))

let case_grade_tool_time_is_the_union_of_paired_calls _ =
  let tx = Claude_tx.parse (String.concat "\n" [
      jl [ ("type", `String "user"); ("timestamp", `String (at "12:00:00"));
           ("message", `Assoc [ ("role", `String "user"); ("content", `String "Grade nd at abc1234.") ]) ];
      a_line ~id:"g1" ~tools:[ "x1"; "x2" ] "12:00:01";
      r_line ~tool:"x2" "12:00:11";
      r_line ~tool:"x1" "12:00:37";
      a_line ~id:"g2" ~tools:[ "x3" ] "12:00:40";
      a_line ~id:"g3" ~stop:"end_turn" "12:01:30" ]) in
  let c = Claude_tx.cost tx in
  assert_equal ~printer:string_of_float 36. c.tool_s;
  assert_equal ~printer:string_of_float 90. c.wall_s

(* Law: for any lines, turn ends and tool calls, 0 <= tool <= active <=
   wall, and tool time never exceeds the calls' summed durations. *)
let law_author_times_are_ordered =
  let open QCheck2.Gen in
  let gen =
    triple (list_size (int_range 0 30) (pair (int_range 0 600) bool))
      (list_size (int_range 0 10) (pair (int_range 0 600) (int_range 0 120)))
      (pair (int_range 0 300) (int_range 0 900)) in
  QCheck2.Test.make ~count:300 ~name:"law_author_times_are_ordered" gen
    (fun (marks, calls, (from, len)) ->
       let base = secs "10:00:00" in
       let iso s = let x = 36000 + s in
         Printf.sprintf "2026-11-22T%02d:%02d:%02d.000Z" (x / 3600) (x mod 3600 / 60) (x mod 60) in
       let s = { Claude_tx.s_id = "s"; s_msgs = []; s_bash = []; s_results = []; s_bad_at = [];
                 s_marks = List.sort compare (List.map (fun (o, e) -> (base +. float_of_int o, e)) marks);
                 s_tools = List.mapi (fun i (o, _) -> (string_of_int i, iso o)) calls;
                 s_results_at = List.mapi (fun i (o, d) -> (string_of_int i, base +. float_of_int (o + d))) calls;
                 s_events = []; s_user_steps = [] } in
       let w = Claude_tx.window_times s ~from:(base +. float_of_int from) ~upto:(base +. float_of_int (from + len)) in
       let summed = float_of_int (List.fold_left (fun acc (_, d) -> acc + d) 0 calls) in
       0. <= w.t_tool && w.t_tool <= w.t_active +. 1e-6 && w.t_active <= w.t_wall +. 1e-6 && w.t_tool <= summed +. 1e-6)

let case_claude_session_tracks_human_user_steps_and_drops_kickoff _ =
  let u_prompt ?(meta = false) ~ts txt =
    let base = [ ("type", `String "user"); ("timestamp", `String ts); ("isSidechain", `Bool false);
                 ("sessionId", `String "s1");
                 ("message", `Assoc [ ("role", `String "user"); ("content", `String txt) ]) ] in
    jl (if meta then ("isMeta", `Bool true) :: base else base) in
  let s = Claude_tx.parse_session (String.concat "\n" [
      u_prompt ~ts:(at "10:00:00") "kickoff prompt";
      a_line ~id:"w1" ~tools:[ "t1" ] "10:00:05";
      r_line ~tool:"t1" "10:00:10";
      u_prompt ~meta:true ~ts:(at "10:00:15") "meta injection";
      u_prompt ~ts:(at "10:00:20") "<task-notification>done</task-notification>";
      u_prompt ~ts:(at "10:01:00") "mid-node steer";
    ]) in
  (* line 1 (kickoff) and line 6 (mid-node steer); tool_result, isMeta, and task-notification excluded *)
  assert_equal ~printer:(fun xs -> String.concat "," (List.map string_of_int xs))
    [ 1; 6 ] (List.map fst s.s_user_steps);
  let ws = Claude_tx.assign s [ ("nd|1", secs "10:00:00", secs "10:02:00") ] in
  assert_equal ~printer:(fun xs -> String.concat "," (List.map string_of_int xs))
    [ 6 ] (List.map fst (List.hd ws).w_user_steps)

let case_claude_clock_skew_post_handoff_user_turn_does_not_leak _ =
  let u_prompt ~ts txt =
    jl [ ("type", `String "user"); ("timestamp", `String ts); ("isSidechain", `Bool false);
         ("sessionId", `String "s2");
         ("message", `Assoc [ ("role", `String "user"); ("content", `String txt) ]) ] in
  let bash_line ~id ~tid ~cmd ts =
    jl [ ("type", `String "assistant"); ("timestamp", `String ts); ("isSidechain", `Bool false);
         ("sessionId", `String "s2");
         ("message", `Assoc [
           ("id", `String id); ("model", `String "claude-opus-4-7");
           ("usage", `Assoc [ ("input_tokens", `Int 10); ("output_tokens", `Int 5);
                              ("cache_read_input_tokens", `Int 0); ("cache_creation_input_tokens", `Int 0) ]);
           ("content", `List [ `Assoc [ ("type", `String "tool_use"); ("id", `String tid);
                                        ("name", `String "Bash");
                                        ("input", `Assoc [ ("command", `String cmd) ]) ] ]) ]) ] in
  let s = Claude_tx.parse_session (String.concat "\n" [
      u_prompt ~ts:(at "10:00:00") "kickoff";
      bash_line ~id:"m1" ~tid:"t1" ~cmd:"bp3 q q1 n n1 e handoff --commit abc1234 --reason ok" (at "10:01:00");
      r_line ~tool:"t1" "10:01:02";
      a_line ~id:"m2" ~tools:[] "10:15:00";
      (* post-check-in user turn whose timestamp skewed backwards into n1's window *)
      u_prompt ~ts:(at "10:00:30") "post check-in reply";
    ]) in
  let ws = Claude_tx.assign s [ ("n1|1", secs "10:00:00", secs "10:01:02") ] in
  assert_equal ~printer:(fun xs -> String.concat "," (List.map string_of_int xs))
    [] (List.map fst (List.hd ws).w_user_steps)

let mk_agy_grader ~conv_id ~prompt ~first_ts ~last_ts ?(tokens_in = 100) ?(tokens_out = 20)
    ?(cache_read = 10) ?(cache_write = 5) ?(tool_calls = 1) ?(tool_err = false)
    ?(tool_span = (0., 1.)) ?(model = "gemini-4-flash") ?(bad_usage = 0) () =
  let msg : Agy_tx.msg = {
    m_step = 1; m_ts = last_ts; m_model = model;
    m_usage = { Tx.input = tokens_in; output = tokens_out;
                cache_read; cache_write };
    m_has_tools = tool_calls > 0;
  } in
  let calls =
    List.init tool_calls (fun i ->
      { Agy_tx.c_step = i + 2; c_ts = last_ts; c_name = "read_file"; c_cmd = "" }) in
  let results = if tool_err then [ (2, "err", true) ] else [] in
  let tool_events =
    if tool_err then
      [ { Tx.te_name = "read_file"; te_cmd_head = ""; te_error = true; te_err_sig = "err";
          te_start = fst tool_span; te_end = snd tool_span; te_step = 2; te_turn = 1 } ]
    else [] in
  let stamps = List.filter_map Tx.seconds [ first_ts; last_ts ] in
  let tx : Agy_tx.tx = {
    conv_id; first_prompt = prompt; first_ts; last_ts; stamps;
    msgs = [ msg ]; calls; results;
    tool_spans = [ tool_span ]; tool_events; s_user_steps = []; marks = [];
    bad_at = []; skipped_lines = 0; bad_usage;
  } in
  Metrics_io.Agy ("/tmp/" ^ conv_id ^ ".jsonl", tx)

let case_extract_grade_role_and_claimants_by_role _ =
  let sha = "abcdef1234567890abcdef1234567890abcdef12" in
  let sp : Metrics.grade_span = {
    g_cycle = 1; g_commit = sha; handed_at = at "10:00:00"; graded_at = at "10:05:00";
  } in
  assert_equal (Some "correctness") (Tx.extract_grade_role "Grade n1 [correctness] at abcdef1 (full SHA ...)\nbody");
  assert_equal (Some "craft") (Tx.extract_grade_role "Grade n1 [craft] at abcdef1 (full SHA ...)\nbody");
  assert_equal (Some "red-chair") (Tx.extract_grade_role "Grade n1 [red-chair] at abcdef1 (full SHA ...)\nbody");
  assert_equal None (Tx.extract_grade_role "Grade n1 at abcdef1 (full SHA ...)\nbody mentions [craft] at abcdef1");
  let g_corr = mk_agy_grader ~conv_id:"c1" ~prompt:"Grade n1 [correctness] at abcdef1 in quest q1, cycle 1."
                 ~first_ts:(at "10:00:10") ~last_ts:(at "10:02:00") () in
  let g_craft = mk_agy_grader ~conv_id:"c2" ~prompt:"Grade n1 [craft] at abcdef1 in quest q1, cycle 1."
                  ~first_ts:(at "10:00:12") ~last_ts:(at "10:01:30") () in
  let g_rc = mk_agy_grader ~conv_id:"c3" ~prompt:"Grade n1 [red-chair] at abcdef1 in quest q1, cycle 1."
               ~first_ts:(at "10:00:15") ~last_ts:(at "10:01:40") () in
  let g_body_mention = mk_agy_grader ~conv_id:"c_noise" ~prompt:"Not a join line\nmentions n1 and abcdef1"
                         ~first_ts:(at "10:00:20") ~last_ts:(at "10:01:00") () in
  (* Line-1 join_line preference drops body-only mention across parallel roles *)
  let by_role = Metrics_io.claimants_by_role [ g_corr; g_craft; g_rc; g_body_mention ] ~node:"n1" sp in
  assert_equal [ ("correctness", 1); ("craft", 1); ("red-chair", 1) ]
    (List.map (fun (r, gs) -> (r, List.length gs)) by_role);
  (* Legacy untagged joins as correctness; two craft claimants trigger same-role grouping (>1) *)
  let g_legacy = mk_agy_grader ~conv_id:"c_leg" ~prompt:"Grade n1 at abcdef1 in quest q1, cycle 1."
                   ~first_ts:(at "10:00:10") ~last_ts:(at "10:01:00") () in
  let g_craft2 = mk_agy_grader ~conv_id:"c2b" ~prompt:"Grade n1 [craft] at abcdef1 in quest q1, cycle 1."
                   ~first_ts:(at "10:00:14") ~last_ts:(at "10:01:50") () in
  let by_role2 = Metrics_io.claimants_by_role [ g_legacy; g_craft; g_craft2 ] ~node:"n1" sp in
  assert_equal [ ("correctness", 1); ("craft", 2) ]
    (List.map (fun (r, gs) -> (r, List.length gs)) by_role2)

let case_aggregate_role_costs_sums_spend_and_maxes_concurrency _ =
  let mk_vr ~role ~run ~at_ts ~model ~wall_s ~active_s ~tool_s ~ctx ~tin ~tout ~cr ~cw ~calls ~errs ~turns : Metrics_io.verified_role =
    let cost : Tx.cost = {
      wall_s; active_s; tool_calls = calls; context_end = ctx;
      tokens_in = tin; tokens_out = tout; tokens_cache_read = cr; tokens_cache_write = cw;
      model; tool_s; tool_errors = errs; turns;
    } in
    let tr : Tx.joined_trace = {
      jt_node = "n1"; jt_cycle = 1; jt_role = "grade"; jt_path = ""; jt_run = run;
      jt_model = model;
      jt_context_end = ctx; jt_turns = turns; jt_tool_errors = errs; jt_events = []; jt_user_steps = [];
    } in
    { vr_role = role; vr_cost = cost; vr_run = run; vr_at = at_ts; vr_prompt = "";
      vr_trace = tr; vr_kind = `Self_checked; vr_skipped_lines = 0 } in
  let v_craft = mk_vr ~role:"craft" ~run:"agy:craft" ~at_ts:(at "10:02:00") ~model:"gemini-4-pro"
                  ~wall_s:40. ~active_s:35. ~tool_s:12. ~ctx:8000 ~tin:200 ~tout:50 ~cr:30 ~cw:10 ~calls:3 ~errs:1 ~turns:2 in
  let v_corr = mk_vr ~role:"correctness" ~run:"agy:corr" ~at_ts:(at "10:03:00") ~model:"gemini-4-flash"
                 ~wall_s:90. ~active_s:80. ~tool_s:25. ~ctx:5000 ~tin:300 ~tout:40 ~cr:20 ~cw:5 ~calls:4 ~errs:0 ~turns:3 in
  let v_rc = mk_vr ~role:"red-chair" ~run:"agy:rc" ~at_ts:(at "10:02:30") ~model:"gemini-4-pro"
               ~wall_s:55. ~active_s:50. ~tool_s:18. ~ctx:12000 ~tin:250 ~tout:60 ~cr:40 ~cw:15 ~calls:2 ~errs:2 ~turns:4 in
  (* correctness is chosen as primary even when listed second *)
  let (cost, run, latest_at) = Metrics_io.aggregate_role_costs v_craft [ v_corr; v_rc ] in
  assert_equal "agy:corr" run;
  assert_equal "gemini-4-flash" cost.model;
  assert_equal (at "10:03:00") latest_at;
  assert_equal 90. cost.wall_s;
  assert_equal 80. cost.active_s;
  assert_equal 25. cost.tool_s;
  assert_equal 12000 cost.context_end;
  assert_equal 750 cost.tokens_in;
  assert_equal 150 cost.tokens_out;
  assert_equal 90 cost.tokens_cache_read;
  assert_equal 30 cost.tokens_cache_write;
  assert_equal 9 cost.tool_calls;
  assert_equal 3 cost.tool_errors;
  assert_equal 9 cost.turns;
  (* When correctness is absent, primary falls back to first *)
  let (cost2, run2, _) = Metrics_io.aggregate_role_costs v_craft [ v_rc ] in
  assert_equal "agy:craft" run2;
  assert_equal "gemini-4-pro" cost2.model;
  assert_equal 55. cost2.wall_s;
  assert_equal 50. cost2.active_s;
  assert_equal 12000 cost2.context_end

let case_grade_pass_multi_role_verbatim_buckets_ambiguity_and_mismatch _ =
  let sha = "abcdef1234567890abcdef1234567890abcdef12" in
  let edge ts e c = { Metrics.e_ts = at ts; e_edge = e; e_cycle = 1; e_commit = c; e_to = ""; e_decider = ""; e_mechanical = false; e_session_id = None; e_skip_verify = None } in
  let edges = [ edge "10:00:00" "handoff" (Some sha); edge "10:05:00" "grade" None ] in
  let bi : Brief.inputs = {
    quest = "q1"; node = "n1"; cycle = 1; commit = sha;
    quest_json = None; context_json = None; docs = [];
    prev = None; resume_baseline = None; others = []; skip_verify = None; gate = Some "make check-full";
    has_receipt = false; has_red_first = false;
    lifecycle = None; lifecycle_note = None; blast_radius = None;
  } in
  let p_corr = Brief.render ~role:Backpack.Correctness bi in
  let p_craft = Brief.render ~role:Backpack.Craft bi in
  let p_rc = Brief.render ~role:Backpack.Red_chair bi in
  let g_corr = mk_agy_grader ~conv_id:"c1" ~prompt:p_corr ~first_ts:(at "10:00:10") ~last_ts:(at "10:01:40")
                 ~tokens_in:300 ~tokens_out:30 ~tool_calls:2 ~tool_span:(10., 30.) () in
  let g_craft = mk_agy_grader ~conv_id:"c2" ~prompt:p_craft ~first_ts:(at "10:00:12") ~last_ts:(at "10:01:00")
                  ~tokens_in:200 ~tokens_out:40 ~tool_calls:3 ~tool_span:(12., 20.) () in
  let g_rc = mk_agy_grader ~conv_id:"c3" ~prompt:p_rc ~first_ts:(at "10:00:15") ~last_ts:(at "10:01:20")
               ~tokens_in:100 ~tokens_out:50 ~tool_calls:1 ~tool_err:true ~tool_span:(15., 25.) () in
  let samples, traces, t =
    Metrics_io.grade_pass_with ~brief_inputs:(fun _ -> bi) "q1" "n1" edges (lazy [ g_corr; g_craft; g_rc ]) in
  assert_equal 1 t.grades;
  assert_equal 1 t.self_checked;
  assert_equal 0 t.ambiguous;
  assert_equal 0 t.mismatched;
  assert_equal 3 t.brief_verbatim;
  assert_equal 0 t.brief_edited;
  assert_equal 3 (List.length traces);
  let metric_val m = (List.find (fun (s : Metrics.sample) -> s.metric = m) samples).value in
  assert_equal 600. (metric_val "grade.tokens_in");
  assert_equal 120. (metric_val "grade.tokens_out");
  assert_equal 90. (metric_val "grade.wall_s");
  assert_equal 6. (metric_val "grade.tool_calls");
  assert_equal 1. (metric_val "grade.tool_errors");
  assert_equal 3. (metric_val "grade.roles");
  assert_equal 15 (List.length samples);
  assert_equal 1. (metric_val "grade.role.correctness");
  assert_equal 1. (metric_val "grade.role.craft");
  assert_equal 1. (metric_val "grade.role.red-chair");
  List.iter (fun s ->
      match Metrics.validate s with
      | Ok () -> ()
      | Error (c, d) -> assert_failure (Printf.sprintf "sample %s invalid: %s %s" s.Metrics.metric c d))
    samples;
  (* Single role bad_usage with no other verified role -> whole span mismatched *)
  let g_bad = mk_agy_grader ~conv_id:"c_bad" ~prompt:p_craft ~first_ts:(at "10:00:12") ~last_ts:(at "10:01:00") ~bad_usage:1 () in
  let s_mis_only, _, t_mis_only =
    Metrics_io.grade_pass_with ~brief_inputs:(fun _ -> bi) "q1" "n1" edges (lazy [ g_bad ]) in
  assert_equal 0 (List.length s_mis_only);
  assert_equal 1 t_mis_only.mismatched;
  assert_equal 0 t_mis_only.self_checked;
  assert_bool "mismatched buckets add up" (Metrics.buckets_add_up t_mis_only);
  assert_equal [ Metrics.mk_role_join ~cycle:1 ~role:"craft" ~status:"mismatched" ~claimants:1
                   ~claimant_status:"mismatched" ~reason:"bad_usage" ~session:"c_bad" () ]
    t_mis_only.role_joins;
  (* Partial verification: correctness verifies while craft fails verify -> correctness written + craft mismatched role_join *)
  let s_part_mis, _, t_part_mis =
    Metrics_io.grade_pass_with ~brief_inputs:(fun _ -> bi) "q1" "n1" edges (lazy [ g_corr; g_bad ]) in
  assert_equal 13 (List.length s_part_mis);
  assert_equal 1 t_part_mis.self_checked;
  assert_equal 0 t_part_mis.mismatched;
  assert_bool "partial mismatch buckets add up" (Metrics.buckets_add_up t_part_mis);
  assert_equal [ Metrics.mk_role_join ~cycle:1 ~role:"craft" ~status:"mismatched" ~claimants:1
                   ~claimant_status:"mismatched" ~reason:"bad_usage" ~session:"c_bad" () ]
    t_part_mis.role_joins;
  (* Duplicate same-role claimant alone -> whole span ambiguous; with verified correctness -> partial recovery + role_join *)
  let g_craft_dup = mk_agy_grader ~conv_id:"c2_dup" ~prompt:p_craft ~first_ts:(at "10:00:16") ~last_ts:(at "10:01:10") () in
  let mk_rc sid =
    { Metrics.rc_session = Some sid; rc_attempt = None; rc_status = "verified";
      rc_reason = None; rc_digest = None; rc_expected_digest = None;
      rc_expected_digest_source = None; rc_observed_digest = None;
      rc_observed_digest_source = None; rc_step = None; rc_tool_call_id = None } in
  let s_amb_only, _, t_amb_only =
    Metrics_io.grade_pass_with ~brief_inputs:(fun _ -> bi) "q1" "n1" edges (lazy [ g_craft; g_craft_dup ]) in
  assert_equal 0 (List.length s_amb_only);
  assert_equal 1 t_amb_only.ambiguous;
  assert_bool "ambiguous-only buckets add up" (Metrics.buckets_add_up t_amb_only);
  assert_equal [ Metrics.mk_role_join ~cycle:1 ~role:"craft" ~status:"ambiguous" ~claimants:2
                   ~claimant_details:[ mk_rc "c2"; mk_rc "c2_dup" ] () ]
    t_amb_only.role_joins;
  let s_part_amb, _, t_part_amb =
    Metrics_io.grade_pass_with ~brief_inputs:(fun _ -> bi) "q1" "n1" edges (lazy [ g_corr; g_craft; g_craft_dup ]) in
  assert_equal 13 (List.length s_part_amb);
  assert_equal 1 t_part_amb.self_checked;
  assert_equal 0 t_part_amb.ambiguous;
  assert_bool "partial ambiguous buckets add up" (Metrics.buckets_add_up t_part_amb);
  assert_equal [ Metrics.mk_role_join ~cycle:1 ~role:"craft" ~status:"ambiguous" ~claimants:2
                   ~claimant_details:[ mk_rc "c2"; mk_rc "c2_dup" ] () ]
    t_part_amb.role_joins;
  (* Mixed harness: unchecked Claude + self_checked Agy -> unchecked; edited brief counted *)
  let claude_tx = Claude_tx.parse (String.concat "\n" [
      jl [ ("type", `String "user"); ("timestamp", `String (at "10:00:10"));
           ("message", `Assoc [ ("role", `String "user"); ("content", `String (p_corr ^ "\nEXTRA EDIT")) ]) ];
      a_line ~id:"m1" ~stop:"end_turn" "10:01:00" ]) in
  let g_claude = Metrics_io.Claude ("/tmp/nonexistent-claude.jsonl", claude_tx) in
  let _, _, t_mix =
    Metrics_io.grade_pass_with ~brief_inputs:(fun _ -> bi) "q1" "n1" edges (lazy [ g_claude; g_craft ]) in
  assert_equal 1 t_mix.unchecked;
  assert_equal 0 t_mix.self_checked;
  assert_equal 1 t_mix.brief_verbatim;
  assert_equal 1 t_mix.brief_edited

let case_role_first_claimants_brief_fallback_partial_unmeasured_and_rescrape_dedupe _ =
  let sha = "abcdef1234567890abcdef1234567890abcdef12" in
  let edge ts e c = { Metrics.e_ts = at ts; e_edge = e; e_cycle = 1; e_commit = c; e_to = ""; e_decider = ""; e_mechanical = false; e_session_id = None; e_skip_verify = None } in
  let edges = [ edge "10:00:00" "handoff" (Some sha); edge "10:05:00" "grade" None ] in
  let sp : Metrics.grade_span = {
    g_cycle = 1; g_commit = sha; handed_at = at "10:00:00"; graded_at = at "10:05:00";
  } in
  let bi : Brief.inputs = {
    quest = "q1"; node = "n1"; cycle = 1; commit = sha;
    quest_json = None; context_json = None; docs = [];
    prev = None; resume_baseline = None; others = []; skip_verify = None; gate = Some "make check-full";
    has_receipt = false; has_red_first = false;
    lifecycle = None; lifecycle_note = None; blast_radius = None;
  } in
  (* 1. correctness joins via line-1 join_line while craft joins via non-join-line brief filename prompt *)
  let g_corr = mk_agy_grader ~conv_id:"c1"
                 ~prompt:"Grade n1 [correctness] at abcdef1 in quest q1, cycle 1."
                 ~first_ts:(at "10:00:10") ~last_ts:(at "10:01:00") ~tokens_in:300 () in
  let g_craft_fn = mk_agy_grader ~conv_id:"c2"
                     ~prompt:"Cold review instructions:\nRead /tmp/bp3-desks/briefs/q1/brief-n1-c1-craft.md for n1 at abcdef1."
                     ~first_ts:(at "10:00:12") ~last_ts:(at "10:01:20") ~tokens_in:200 () in
  let by_role = Metrics_io.claimants_by_role ~quest:"q1" [ g_corr; g_craft_fn ] ~node:"n1" sp in
  assert_equal [ ("correctness", 1); ("craft", 1) ]
    (List.map (fun (r, gs) -> (r, List.length gs)) by_role);
  (* Also recognizes Layout.brief_file_path shape /<node>/c<cycle>-a<attempt>-<role>.md *)
  let g_rc_fn = mk_agy_grader ~conv_id:"c3"
                  ~prompt:"Subagent run:\nBrief: /tmp/bp3-desks/repo/briefs/q1/n1/c1-a1-red-chair.md (n1 at abcdef1)"
                  ~first_ts:(at "10:00:14") ~last_ts:(at "10:01:30") ~tokens_in:100 () in
  let by_role_rc = Metrics_io.claimants_by_role [ g_corr; g_craft_fn; g_rc_fn ] ~node:"n1" sp in
  assert_equal [ ("correctness", 1); ("craft", 1); ("red-chair", 1) ]
    (List.map (fun (r, gs) -> (r, List.length gs)) by_role_rc);
  (* 2. Explicit expected_roles with craft missing -> correctness written + craft unmeasured role_join *)
  let samples_part, _, t_part =
    Metrics_io.grade_pass_with ~expected_roles:[ "correctness"; "craft" ]
      ~brief_inputs:(fun _ -> bi) "q1" "n1" edges (lazy [ g_corr ]) in
  assert_equal 13 (List.length samples_part);
  assert_equal 1 t_part.self_checked;
  assert_bool "partial unmeasured buckets add up" (Metrics.buckets_add_up t_part);
  assert_equal [ Metrics.mk_role_join ~cycle:1 ~role:"craft" ~status:"unmeasured" ~claimants:0
                   ~reason:"missing_transcript" () ]
    t_part.role_joins;
  (match Metrics.tally_json t_part with
   | `Assoc fs ->
       assert_bool "role_joins serialized when non-empty" (List.mem_assoc "role_joins" fs);
       assert_equal 18 (List.length fs)
   | _ -> assert_failure "expected tally_json object");
  (* 3. Omitted expected_roles (SQLite-only / omitted-lane quest) -> 0 spurious craft role_joins *)
  let _, _, t_omit =
    Metrics_io.grade_pass_with ~brief_inputs:(fun _ -> bi) "q1" "n1" edges (lazy [ g_corr ]) in
  assert_equal [] t_omit.role_joins;
  (match Metrics.tally_json t_omit with
   | `Assoc fs ->
       assert_bool "role_joins omitted when empty" (not (List.mem_assoc "role_joins" fs));
       assert_equal 17 (List.length fs)
   | _ -> assert_failure "expected tally_json object");
  (* 4. Partial re-scrape dedupe: same role count under different run_id skips; upgraded roles replaces cycle *)
  let samples_craft_only, _, _ =
    Metrics_io.grade_pass_with ~brief_inputs:(fun _ -> bi) "q1" "n1" edges (lazy [ g_craft_fn ]) in
  let ins_same, skip_same, rep_same =
    Metrics.plan_grade_upsert ~existing:samples_craft_only samples_part in
  assert_equal 0 (List.length ins_same);
  assert_equal 13 skip_same;
  assert_equal [] rep_same;
  let samples_both, _, _ =
    Metrics_io.grade_pass_with ~brief_inputs:(fun _ -> bi) "q1" "n1" edges (lazy [ g_corr; g_craft_fn ]) in
  let ins_up, skip_up, rep_up =
    Metrics.plan_grade_upsert ~existing:samples_craft_only samples_both in
  assert_equal 14 (List.length ins_up);
  assert_equal 0 skip_up;
  assert_equal [ 1 ] rep_up;
  let ins_idem, skip_idem, rep_idem =
    Metrics.plan_grade_upsert ~existing:samples_both samples_both in
  assert_equal 0 (List.length ins_idem);
  assert_equal 14 skip_idem;
  assert_equal [] rep_idem

(* ---------- grade.active_s (2026-11-29-grade-active-seconds metrics.1) ---------- *)

let iso_offset base_s off =
  let t = base_s +. off in
  let whole = floor t in
  let frac_ms = int_of_float (Float.round ((t -. whole) *. 1000.)) in
  let g = Unix.gmtime whole in
  if frac_ms = 0 then
    Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02dZ"
      (g.tm_year + 1900) (g.tm_mon + 1) g.tm_mday g.tm_hour g.tm_min g.tm_sec
  else
    Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ"
      (g.tm_year + 1900) (g.tm_mon + 1) g.tm_mday g.tm_hour g.tm_min g.tm_sec frac_ms

let case_active_seconds_drops_idle_gaps_and_preserves_long_tool_spans _ =
  let f = string_of_float in
  (* Spec trace 1: 144s work + 2048s idle gap + 38s work -> 182.0s *)
  assert_equal ~msg:"stalled grade" ~printer:f 182.
    (Tx.active_seconds ~gap_cap_s:120.
       ~tool_spans:[ (30., 130.); (2192., 2215.) ]
       [ 0.; 30.; 80.; 144.; 2192.; 2230. ]);
  (* Spec trace 2: single 180s paired tool_span (> 120s cap) preserved in full *)
  assert_equal ~msg:"long tool span" ~printer:f 200.
    (Tx.active_seconds ~gap_cap_s:120.
       ~tool_spans:[ (10., 190.) ]
       [ 0.; 10.; 190.; 200. ]);
  (* Exact 120s gap boundary is kept; 120.001s is dropped *)
  assert_equal ~msg:"exact cap kept" ~printer:f 120.
    (Tx.active_seconds ~tool_spans:[] [ 10.; 130. ]);
  assert_equal ~msg:"over cap dropped" ~printer:f 0.
    (Tx.active_seconds ~tool_spans:[] [ 10.; 130.001 ]);
  (* Empty, single, and identical timestamps return 0.0 *)
  assert_equal ~msg:"empty" ~printer:f 0. (Tx.active_seconds ~tool_spans:[] []);
  assert_equal ~msg:"single" ~printer:f 0. (Tx.active_seconds ~tool_spans:[ (10., 20.) ] [ 10. ]);
  assert_equal ~msg:"same ts" ~printer:f 0. (Tx.active_seconds ~tool_spans:[] [ 10.; 10. ]);
  (* Tool span outside [min_ts, max_ts] is clipped to [min_ts, max_ts] *)
  assert_equal ~msg:"clipped tool" ~printer:f 50.
    (Tx.active_seconds ~tool_spans:[ (0., 300.) ] [ 100.; 150. ])

let case_grade_active_s_across_claude_pi_and_agy_stalled_and_steady _ =
  let base = Option.get (Tx.seconds "2026-11-29T02:03:20Z") in
  let ts off = iso_offset base off in
  let f = string_of_float in
  (* --- Claude: stalled (144s + 2048s gap + 38s), long 180s tool, steady --- *)
  let claude_stalled = Gen.text [
      user ~ts:(ts 0.) "Grade nd at abc1234.";
      assistant ~ts:(ts 30.) ~id:"m1" ~tools:[ "t1" ] (10, 20, 0, 0);
      tool_result ~ts:(ts 130.) "t1" "ok";
      assistant ~ts:(ts 144.) ~id:"m2" ~tools:[] (10, 20, 0, 0);
      (* +2048s laptop sleep / API stall *)
      assistant ~ts:(ts 2192.) ~id:"m3" ~tools:[ "t2" ] (10, 20, 0, 0);
      tool_result ~ts:(ts 2215.) "t2" "ok";
      assistant ~ts:(ts 2230.) ~id:"m4" ~tools:[] (10, 20, 0, 0);
    ] in
  let c_cl = Claude_tx.cost (Claude_tx.parse claude_stalled) in
  assert_equal ~msg:"claude stalled wall_s" ~printer:f 2230. c_cl.wall_s;
  assert_equal ~msg:"claude stalled tool_s" ~printer:f 123. c_cl.tool_s;
  assert_equal ~msg:"claude stalled active_s" ~printer:f 182. c_cl.active_s;
  (* Claude agrees continues comparing wall_s against duration_ms *)
  assert_bool "claude agrees uses wall_s"
    (Claude_tx.agrees c_cl { Claude_tx.r_at = ts 2230.; r_tool_uses = 2; r_duration_ms = 2230000; r_subagent_tokens = 30 });
  let claude_long_tool = Gen.text [
      user ~ts:(ts 0.) "Grade nd at abc1234.";
      assistant ~ts:(ts 10.) ~id:"m1" ~tools:[ "t1" ] (10, 20, 0, 0);
      tool_result ~ts:(ts 190.) "t1" "ok";
      assistant ~ts:(ts 200.) ~id:"m2" ~tools:[] (10, 20, 0, 0);
    ] in
  let c_cl_lt = Claude_tx.cost (Claude_tx.parse claude_long_tool) in
  assert_equal ~msg:"claude long tool wall_s" ~printer:f 200. c_cl_lt.wall_s;
  assert_equal ~msg:"claude long tool tool_s" ~printer:f 180. c_cl_lt.tool_s;
  assert_equal ~msg:"claude long tool active_s" ~printer:f 200. c_cl_lt.active_s;
  let claude_steady = Gen.text [
      user ~ts:(ts 0.) "Grade nd at abc1234.";
      assistant ~ts:(ts 60.) ~id:"m1" ~tools:[] (10, 20, 0, 0);
      assistant ~ts:(ts 150.) ~id:"m2" ~tools:[] (10, 20, 0, 0);
    ] in
  let c_cl_st = Claude_tx.cost (Claude_tx.parse claude_steady) in
  assert_equal ~msg:"claude steady active_s = wall_s" ~printer:f 150. c_cl_st.active_s;
  assert_equal ~msg:"claude author_cost active_s = 0" ~printer:f 0. (Claude_tx.author_cost [] 0).active_s;
  (* --- Pi: stalled with pre-user session + system lines, long 180s tool, steady --- *)
  let pi_u = `Assoc [ ("input", `Int 10); ("output", `Int 5); ("cacheRead", `Int 0);
                      ("cacheWrite", `Int 0); ("totalTokens", `Int 15) ] in
  let pi_msg ~id ~ts_s m = jline [ ("type", `String "message"); ("id", `String id);
                                   ("timestamp", `String ts_s); ("message", `Assoc m) ] in
  let pi_ast ~id ~ts_s ?(calls = []) () =
    pi_msg ~id ~ts_s [ ("role", `String "assistant"); ("model", `String "gpt-6.1-sol");
                       ("content", `List (List.map (fun cid ->
                           `Assoc [ ("type", `String "toolCall"); ("id", `String cid);
                                    ("name", `String "bash"); ("arguments", `Assoc []) ]) calls));
                       ("usage", pi_u) ] in
  let pi_res ~id ~ts_s cid =
    pi_msg ~id ~ts_s [ ("role", `String "toolResult"); ("toolCallId", `String cid);
                       ("toolName", `String "bash"); ("content", `List []); ("isError", `Bool false) ] in
  let pi_hdr = jline [ ("type", `String "session"); ("version", `Int 3); ("id", `String "p1");
                       ("timestamp", `String (ts (-10.))); ("cwd", `String "/r") ] in
  let pi_sys = pi_msg ~id:"sys" ~ts_s:(ts (-1.)) [ ("role", `String "system"); ("content", `String "") ] in
  let pi_usr = pi_msg ~id:"u1" ~ts_s:(ts 0.) [ ("role", `String "user"); ("content", `String "Grade nd at abc1234.") ] in
  let pi_stalled = Pi_tx.parse (Gen.text [
      pi_hdr; pi_sys; pi_usr;
      pi_ast ~id:"a1" ~ts_s:(ts 30.) ~calls:[ "t1" ] ();
      pi_res ~id:"r1" ~ts_s:(ts 130.) "t1";
      pi_ast ~id:"a2" ~ts_s:(ts 144.) ();
      pi_ast ~id:"a3" ~ts_s:(ts 2192.) ~calls:[ "t2" ] ();
      pi_res ~id:"r2" ~ts_s:(ts 2215.) "t2";
      pi_ast ~id:"a4" ~ts_s:(ts 2230.) ();
    ]) in
  assert_bool "pi stalled self_checks" (Pi_tx.self_checks pi_stalled);
  let c_pi = Pi_tx.cost pi_stalled in
  assert_equal ~msg:"pi stalled wall_s" ~printer:f 2230. c_pi.wall_s;
  assert_equal ~msg:"pi stalled tool_s" ~printer:f 123. c_pi.tool_s;
  assert_equal ~msg:"pi stalled active_s" ~printer:f 182. c_pi.active_s;
  let pi_long_tool = Pi_tx.parse (Gen.text [
      pi_hdr; pi_sys; pi_usr;
      pi_ast ~id:"a1" ~ts_s:(ts 10.) ~calls:[ "t1" ] ();
      pi_res ~id:"r1" ~ts_s:(ts 190.) "t1";
      pi_ast ~id:"a2" ~ts_s:(ts 200.) ();
    ]) in
  let c_pi_lt = Pi_tx.cost pi_long_tool in
  assert_equal ~msg:"pi long tool wall_s" ~printer:f 200. c_pi_lt.wall_s;
  assert_equal ~msg:"pi long tool tool_s" ~printer:f 180. c_pi_lt.tool_s;
  assert_equal ~msg:"pi long tool active_s" ~printer:f 200. c_pi_lt.active_s;
  let pi_steady = Pi_tx.parse (Gen.text [
      pi_hdr; pi_sys; pi_usr;
      pi_ast ~id:"a1" ~ts_s:(ts 40.) ();
      pi_ast ~id:"a2" ~ts_s:(ts 90.) ();
    ]) in
  let c_pi_st = Pi_tx.cost pi_steady in
  assert_equal ~msg:"pi steady wall_s = active_s (pre-user system excluded)" ~printer:f 90. c_pi_st.wall_s;
  assert_equal ~msg:"pi steady active_s" ~printer:f 90. c_pi_st.active_s;
  (* --- Agy: stalled, long 180s tool, steady --- *)
  let agy_sys ts_s = jline [ ("step_index", `Int 0); ("type", `String "SYSTEM_MESSAGE");
                             ("created_at", `String ts_s); ("content", `String "Grade nd at abc1234.") ] in
  let agy_pl step ts_s calls =
    let tcs = List.map (fun nm -> `Assoc [ ("name", `String nm); ("args", `Assoc []) ]) calls in
    jline [ ("step_index", `Int step); ("type", `String "PLANNER_RESPONSE"); ("created_at", `String ts_s);
            ("model", `String "gemini-4-flash"); ("input_tokens", `Int 100); ("output_tokens", `Int 20);
            ("cache_read_tokens", `Int 10); ("tool_calls", `List tcs) ] in
  let agy_gen step ts_s =
    jline [ ("step_index", `Int step); ("type", `String "GENERIC"); ("status", `String "DONE");
            ("created_at", `String ts_s); ("content", `String "ok") ] in
  let agy_stalled = Agy_tx.parse ~conv_id:"a-stall" (Gen.text [
      agy_sys (ts 0.);
      agy_pl 1 (ts 30.) [ "run_command" ];
      agy_gen 2 (ts 130.);
      agy_pl 3 (ts 144.) [];
      agy_pl 4 (ts 2192.) [ "run_command" ];
      agy_gen 5 (ts 2215.);
      agy_pl 6 (ts 2230.) [];
    ]) in
  assert_bool "agy stalled self_checks" (Agy_tx.self_checks agy_stalled);
  let c_ag = Agy_tx.cost agy_stalled in
  assert_equal ~msg:"agy stalled wall_s" ~printer:f 2230. c_ag.wall_s;
  assert_equal ~msg:"agy stalled tool_s" ~printer:f 123. c_ag.tool_s;
  assert_equal ~msg:"agy stalled active_s" ~printer:f 182. c_ag.active_s;
  let agy_long_tool = Agy_tx.parse ~conv_id:"a-lt" (Gen.text [
      agy_sys (ts 0.);
      agy_pl 1 (ts 10.) [ "run_command" ];
      agy_gen 2 (ts 190.);
      agy_pl 3 (ts 200.) [];
    ]) in
  let c_ag_lt = Agy_tx.cost agy_long_tool in
  assert_equal ~msg:"agy long tool active_s" ~printer:f 200. c_ag_lt.active_s;
  assert_equal ~msg:"agy long tool tool_s" ~printer:f 180. c_ag_lt.tool_s;
  let agy_steady = Agy_tx.parse ~conv_id:"a-steady" (Gen.text [
      agy_sys (ts 0.);
      agy_pl 1 (ts 50.) [];
      agy_pl 2 (ts 100.) [];
    ]) in
  assert_equal ~msg:"agy steady active_s" ~printer:f 100. (Agy_tx.cost agy_steady).active_s;
  assert_equal ~msg:"agy author_cost active_s = 0" ~printer:f 0. (Agy_tx.author_cost [] 0 0).active_s;
  (* Corrupt final timestamp -> wall_s = 0 and active_s = 0 across all three parsers *)
  let cl_corrupt = Claude_tx.cost (Claude_tx.parse (Gen.text [
      user ~ts:(ts 0.) "Grade nd at abc1234.";
      assistant ~ts:(ts 40.) ~id:"m1" ~tools:[] (1, 1, 0, 0);
      assistant ~ts:"not-a-timestamp" ~id:"m2" ~tools:[] (1, 1, 0, 0);
    ])) in
  assert_equal ~msg:"claude corrupt last_ts active_s = 0" ~printer:f 0. cl_corrupt.active_s;
  let pi_corrupt = Pi_tx.cost (Pi_tx.parse (Gen.text [
      pi_hdr; pi_usr; pi_ast ~id:"a1" ~ts_s:(ts 40.) (); pi_ast ~id:"a2" ~ts_s:"not-a-timestamp" ();
    ])) in
  assert_equal ~msg:"pi corrupt last_ts active_s = 0" ~printer:f 0. pi_corrupt.active_s;
  let ag_corrupt = Agy_tx.cost (Agy_tx.parse ~conv_id:"a-bad" (Gen.text [
      agy_sys (ts 0.); agy_pl 1 (ts 40.) []; agy_pl 2 "not-a-timestamp" [];
    ])) in
  assert_equal ~msg:"agy corrupt last_ts active_s = 0" ~printer:f 0. ag_corrupt.active_s

let case_rollup_reports_grade_active_s_stats _ =
  let s m v c = sample ~metric:m ~value:v ~cycle:c () in
  let samples = [
    s "grade.wall_s" 2230. 1; s "grade.active_s" 182. 1;
    s "grade.wall_s" 100. 2; s "grade.active_s" 100. 2;
    s "grade.wall_s" 300. 3; s "grade.active_s" 240. 3;
  ] in
  let j = Metrics.rollup_json (Metrics.rollup ~edges:(Metrics.edges_of_text rules4) samples) in
  let open Yojson.Safe.Util in
  let ga k = to_int (member k (member "grade_active_s" j)) in
  assert_equal ~printer:(fun (a, b, c, d) -> Printf.sprintf "%d %d %d %d" a b c d)
    (182, 100, 240, 522) (ga "median", ga "min", ga "max", ga "sum");
  let legacy_j = Metrics.rollup_json (Metrics.rollup ~edges:[] [ s "grade.wall_s" 100. 1 ]) in
  assert_equal `Null (member "grade_active_s" legacy_j)

(* Law: across 300 random transcripts with mixed short/stall gaps and paired
   tool calls (including >120s tools), 0 <= tool_s <= active_s <= wall_s
   holds across Tx.active_seconds, Claude_tx, Pi_tx, and Agy_tx. *)
let law_grade_active_seconds_bounds_and_tool_preservation =
  let open QCheck2.Gen in
  let gen_step = pair (oneof [ int_range 0 120; int_range 121 600 ]) bool in
  let gen = list_size (int_range 1 12) gen_step in
  QCheck2.Test.make ~count:300 ~name:"law_grade_active_seconds_bounds_and_tool_preservation" gen
    (fun steps ->
      let base = Option.get (Tx.seconds "2026-11-29T00:00:00Z") in
      let ts off = iso_offset base off in
      let _, timed =
        List.fold_left (fun (cur, acc) (dt, is_tool) ->
            let next = cur +. float_of_int dt in
            (next, (cur, next, is_tool) :: acc)) (0., []) steps in
      let segs = List.rev timed in
      let stamps = 0. :: List.map (fun (_, b, _) -> b) segs in
      let tool_spans = List.filter_map (fun (a, b, is_t) -> if is_t && b > a then Some (a, b) else None) segs in
      let last_off = List.fold_left (fun _ (_, b, _) -> b) 0. segs in
      let direct_active = Tx.active_seconds ~tool_spans stamps in
      let direct_tool = Tx.ms (Tx.measure tool_spans) in
      let direct_wall = Tx.ms last_off in
      let cl_lines =
        user ~ts:(ts 0.) "Grade nd at abc1234."
        :: List.concat_map (fun (idx, (a, b, is_t)) ->
            let mid = Printf.sprintf "m%d" idx in
            if is_t then
              let tid = Printf.sprintf "t%d" idx in
              [ assistant ~ts:(ts a) ~id:mid ~tools:[ tid ] (1, 1, 0, 0);
                tool_result ~ts:(ts b) tid "ok" ]
            else
              [ assistant ~ts:(ts b) ~id:mid ~tools:[] (1, 1, 0, 0) ])
          (List.mapi (fun i x -> (i, x)) segs) in
      let c_cl = Claude_tx.cost (Claude_tx.parse (Gen.text cl_lines)) in
      let ag_lines =
        jline [ ("step_index", `Int 0); ("type", `String "SYSTEM_MESSAGE");
                ("created_at", `String (ts 0.)); ("content", `String "Grade nd at abc1234.") ]
        :: List.concat_map (fun (idx, (a, b, is_t)) ->
            let s1 = idx * 2 + 1 and s2 = idx * 2 + 2 in
            let mk_pl step t calls =
              jline [ ("step_index", `Int step); ("type", `String "PLANNER_RESPONSE"); ("created_at", `String t);
                      ("model", `String "gemini-4-flash"); ("input_tokens", `Int 1); ("output_tokens", `Int 1);
                      ("cache_read_tokens", `Int 0); ("tool_calls", `List calls) ] in
            if is_t then
              [ mk_pl s1 (ts a) [ `Assoc [ ("name", `String "run_command"); ("args", `Assoc []) ] ];
                jline [ ("step_index", `Int s2); ("type", `String "GENERIC"); ("status", `String "DONE");
                        ("created_at", `String (ts b)); ("content", `String "ok") ] ]
            else
              [ mk_pl s1 (ts b) [] ])
          (List.mapi (fun i x -> (i, x)) segs) in
      let c_ag = Agy_tx.cost (Agy_tx.parse ~conv_id:"law" (Gen.text ag_lines)) in
      let pi_u = `Assoc [ ("input", `Int 1); ("output", `Int 1); ("cacheRead", `Int 0);
                          ("cacheWrite", `Int 0); ("totalTokens", `Int 2) ] in
      let pi_lines =
        jline [ ("type", `String "session"); ("version", `Int 3); ("id", `String "p");
                ("timestamp", `String (ts (-5.))); ("cwd", `String "/r") ]
        :: jline [ ("type", `String "message"); ("id", `String "u0"); ("timestamp", `String (ts 0.));
                   ("message", `Assoc [ ("role", `String "user"); ("content", `String "Grade nd at abc1234.") ]) ]
        :: List.concat_map (fun (idx, (a, b, is_t)) ->
            let mk_ast id t calls =
              jline [ ("type", `String "message"); ("id", `String id); ("timestamp", `String t);
                      ("message", `Assoc [ ("role", `String "assistant"); ("model", `String "gpt-6.1-sol");
                                           ("content", `List calls); ("usage", pi_u) ]) ] in
            if is_t then
              let cid = Printf.sprintf "c%d" idx in
              [ mk_ast (Printf.sprintf "a%d" idx) (ts a)
                  [ `Assoc [ ("type", `String "toolCall"); ("id", `String cid);
                             ("name", `String "bash"); ("arguments", `Assoc []) ] ];
                jline [ ("type", `String "message"); ("id", `String (Printf.sprintf "r%d" idx));
                        ("timestamp", `String (ts b));
                        ("message", `Assoc [ ("role", `String "toolResult"); ("toolCallId", `String cid);
                                             ("toolName", `String "bash"); ("content", `List []);
                                             ("isError", `Bool false) ]) ] ]
            else
              [ mk_ast (Printf.sprintf "a%d" idx) (ts b) [] ])
          (List.mapi (fun i x -> (i, x)) segs) in
      let c_pi = Pi_tx.cost (Pi_tx.parse (Gen.text pi_lines)) in
      let ordered t a w = 0. <= t && t <= a +. 1e-6 && a <= w +. 1e-6 in
      ordered direct_tool direct_active direct_wall
      && ordered c_cl.tool_s c_cl.active_s c_cl.wall_s
      && ordered c_ag.tool_s c_ag.active_s c_ag.wall_s
      && ordered c_pi.tool_s c_pi.active_s c_pi.wall_s)

(* Law: overlapping parallel tool calls (including >120s spans) plus unpaired
   tool_use before a stall still satisfy 0 <= tool_s <= active_s <= wall_s
   and never drop paired tool time. *)
let law_grade_active_seconds_parallel_overlap_and_unpaired_tools =
  let open QCheck2.Gen in
  let gen_tool = pair (int_range 0 400) (oneof [ int_range 1 120; int_range 121 300 ]) in
  let gen = triple (list_size (int_range 1 6) gen_tool) (int_range 0 400) (int_range 200 1000) in
  QCheck2.Test.make ~count:300 ~name:"law_grade_active_seconds_parallel_overlap_and_unpaired_tools" gen
    (fun (tools, unpaired_at, stall_gap) ->
      let base = Option.get (Tx.seconds "2026-11-29T00:00:00Z") in
      let ts off = iso_offset base (float_of_int off) in
      let max_end =
        List.fold_left (fun acc (s, d) -> max acc (s + d)) unpaired_at tools in
      let post_stall = max_end + stall_gap in
      let events =
        [ (0, user ~ts:(ts 0) "Grade nd at abc1234.") ]
        @ List.concat_map (fun (idx, (s, d)) ->
            let tid = Printf.sprintf "pt%d" idx in
            [ (s, assistant ~ts:(ts s) ~id:(Printf.sprintf "pm%d" idx) ~tools:[ tid ] (1, 1, 0, 0));
              (s + d, tool_result ~ts:(ts (s + d)) tid "ok") ])
          (List.mapi (fun i x -> (i, x)) tools)
        @ [ (unpaired_at, assistant ~ts:(ts unpaired_at) ~id:"mu" ~tools:[ "unpaired" ] (1, 1, 0, 0));
            (post_stall, assistant ~ts:(ts post_stall) ~id:"m_after" ~tools:[] (1, 1, 0, 0));
            (post_stall + 20, assistant ~ts:(ts (post_stall + 20)) ~id:"m_end" ~tools:[] (1, 1, 0, 0)) ]
        |> List.stable_sort (fun (a, _) (b, _) -> Int.compare a b)
        |> List.map snd in
      let c = Claude_tx.cost (Claude_tx.parse (Gen.text events)) in
      0. <= c.tool_s && c.tool_s <= c.active_s +. 1e-6 && c.active_s <= c.wall_s +. 1e-6)

let case_metrics_io_unreadable_transcript_dirs_return_empty _ =
  let base =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "bp3-metrics-unreadable-%d-%d" (Unix.getpid ()) (Random.int 1_000_000)) in
  let missing = base ^ "-nonexistent" in
  Unix.mkdir base 0o700;
  let cleanup () =
    (try Unix.chmod base 0o700 with Unix.Unix_error _ -> ());
    (try Unix.rmdir base with Unix.Unix_error _ -> ()) in
  let check_warn label (files, ws) =
    assert_equal ~msg:(label ^ ": empty files") [] files;
    match ws with
    | [ w ] ->
        assert_equal ~msg:(label ^ ": dir") ~printer:Fun.id base w.Metrics_io.tw_dir;
        assert_bool (label ^ ": errno EACCES or EPERM")
          (w.tw_errno = "EACCES" || w.tw_errno = "EPERM");
        let j = Metrics_io.transcript_warning_to_json w in
        assert_equal (`String Names.w_transcript_unreadable) (Yojson.Safe.Util.member "code" j);
        assert_equal (`String base) (Yojson.Safe.Util.member "dir" j);
        assert_equal (`String w.tw_errno) (Yojson.Safe.Util.member "errno" j)
    | _ ->
        assert_failure (Printf.sprintf "%s: expected 1 warning, got %d" label (List.length ws)) in
  Fun.protect ~finally:cleanup (fun () ->
      Unix.chmod base 0o000;
      check_warn "agy_files" (Metrics_io.agy_files base);
      check_warn "pi_files" (Metrics_io.pi_files base);
      check_warn "main_files" (Metrics_io.main_files base);
      check_warn "subagent_files" (Metrics_io.subagent_files base);
      (* Nonexistent dirs (ENOENT) remain silent *)
      assert_equal ([], []) (Metrics_io.agy_files missing);
      assert_equal ([], []) (Metrics_io.pi_files missing);
      assert_equal ([], []) (Metrics_io.main_files missing);
      assert_equal ([], []) (Metrics_io.subagent_files missing);
      (* resolve_dirs honors explicit lists and reports unreadable explicit dirs without touching $HOME *)
      let (ds, pds, ads, ws) =
        Metrics_io.resolve_dirs ~dirs:[ missing ] ~pi_dirs:[ missing ] ~agy_dirs:[ base ] in
      assert_equal [ missing ] ds;
      assert_equal [ missing ] pds;
      assert_equal [ base ] ads;
      assert_equal 1 (List.length ws);
      assert_equal base (List.hd ws).tw_dir;
      (* dedup_warnings collapses duplicates *)
      let w0 = List.hd ws in
      assert_equal [ w0 ] (Metrics_io.dedup_warnings [ w0; w0 ]))

let case_expected_lane_cycle_coverage_and_plan_grade_upsert_backfill _ =
  (* 1. Mechanical edge parsing + prev_grade_mechanical across cycles *)
  let ledger = Gen.text [
      Gen.edge ~ts:"2026-12-18T10:00:00Z" "create" "" "todo";
      Gen.edge ~ts:"2026-12-18T10:05:00Z" ~commit:"aaaaaaa" "handoff" "todo" "handed_off";
      jline [ ("ts", `String "2026-12-18T10:06:00Z"); ("edge", `String "grade"); ("cycle", `Int 2);
              ("to", `String "todo"); ("verdict", `String "needs_fix"); ("fix_class", `String "mechanical") ];
      Gen.edge ~ts:"2026-12-18T10:10:00Z" ~cycle:2 ~commit:"bbbbbbb" "handoff" "todo" "handed_off";
      jline [ ("ts", `String "2026-12-18T10:11:00Z"); ("edge", `String "grade"); ("cycle", `Int 3);
              ("to", `String "todo"); ("verdict", `String "needs_fix") ];
      Gen.edge ~ts:"2026-12-18T10:15:00Z" ~cycle:3 ~commit:"ccccccc" "handoff" "todo" "handed_off";
      jline [ ("ts", `String "2026-12-18T10:16:00Z"); ("edge", `String "grade"); ("cycle", `Int 3);
              ("to", `String "landed"); ("verdict", `String "ship") ];
    ] in
  let edges = Metrics.edges_of_text ledger in
  assert_equal false (Metrics.prev_grade_mechanical ~edges ~cycle:1);
  assert_equal true (Metrics.prev_grade_mechanical ~edges ~cycle:2);
  assert_equal false (Metrics.prev_grade_mechanical ~edges ~cycle:3);
  (* 2. expected_lane_for_cycle & expected_roles_for_cycle *)
  let graders = Backpack.default_execution_graders in
  assert_equal (Some "standard")
    (Metrics.expected_lane_for_cycle ~explicit_lane:(Some "standard") ~prev_mechanical:false);
  assert_equal (Some "mechanical_delta")
    (Metrics.expected_lane_for_cycle ~explicit_lane:(Some "standard") ~prev_mechanical:true);
  assert_equal None
    (Metrics.expected_lane_for_cycle ~explicit_lane:None ~prev_mechanical:false);
  assert_equal (Some "mechanical_delta")
    (Metrics.expected_lane_for_cycle ~explicit_lane:None ~prev_mechanical:true);
  assert_equal [ "correctness"; "craft" ]
    (Metrics.expected_roles_for_cycle ~graders ~explicit_lane:(Some "standard") ~prev_mechanical:false);
  assert_equal [ "correctness" ]
    (Metrics.expected_roles_for_cycle ~graders ~explicit_lane:(Some "standard") ~prev_mechanical:true);
  assert_equal [ "correctness"; "craft"; "red-chair" ]
    (Metrics.expected_roles_for_cycle ~graders ~explicit_lane:(Some "high-blast-radius") ~prev_mechanical:false);
  assert_equal [ "correctness" ]
    (Metrics.expected_roles_for_cycle ~graders ~explicit_lane:(Some "high-blast-radius") ~prev_mechanical:true);
  assert_equal []
    (Metrics.expected_roles_for_cycle ~graders ~explicit_lane:None ~prev_mechanical:false);
  (* 3. grade.role.* samples validate *)
  List.iter (fun role ->
      let s = sample ~metric:(Metrics.grade_role_metric role) ~value:1. () in
      assert_equal ~msg:role ~printer:Fun.id "ok" (code (Metrics.validate s)))
    [ "correctness"; "craft"; "red-chair" ];
  (* 4. cycle_coverage: partial 1/2, complete mechanical_delta, 0-grade, legacy grade.*-only *)
  let s_part = [
    sample ~cycle:1 ~metric:"grade.wall_s" ~value:40. ();
    sample ~cycle:1 ~metric:"grade.roles" ~value:1. ();
    sample ~cycle:1 ~metric:"grade.role.correctness" ~value:1. ();
  ] in
  let cc_part = Metrics.cycle_coverage ~expected:[ "correctness"; "craft" ] ~samples:s_part ~cycle:1 in
  assert_equal [ "correctness"; "craft" ] cc_part.cc_expected;
  assert_equal [ "correctness" ] cc_part.cc_measured;
  assert_equal [ "craft" ] cc_part.cc_missing;
  assert_equal false cc_part.cc_complete;
  let cc_mech = Metrics.cycle_coverage ~expected:[ "correctness" ] ~samples:s_part ~cycle:1 in
  assert_equal [ "correctness" ] cc_mech.cc_measured;
  assert_equal [] cc_mech.cc_missing;
  assert_equal true cc_mech.cc_complete;
  let cc_zero = Metrics.cycle_coverage ~expected:[ "correctness"; "craft" ] ~samples:[] ~cycle:1 in
  assert_equal [] cc_zero.cc_measured;
  assert_equal [ "correctness"; "craft" ] cc_zero.cc_missing;
  assert_equal false cc_zero.cc_complete;
  let s_legacy_ok = [
    sample ~cycle:1 ~metric:"grade.wall_s" ~value:50. ();
    sample ~cycle:1 ~metric:"grade.roles" ~value:2. ();
  ] in
  let cc_leg_ok = Metrics.cycle_coverage ~expected:[ "correctness"; "craft" ] ~samples:s_legacy_ok ~cycle:1 in
  assert_equal [ "correctness"; "craft" ] cc_leg_ok.cc_measured;
  assert_equal [] cc_leg_ok.cc_missing;
  assert_equal true cc_leg_ok.cc_complete;
  let s_legacy_part = [
    sample ~cycle:1 ~metric:"grade.wall_s" ~value:50. ();
    sample ~cycle:1 ~metric:"grade.roles" ~value:1. ();
  ] in
  let cc_leg_part = Metrics.cycle_coverage ~expected:[ "correctness"; "craft" ] ~samples:s_legacy_part ~cycle:1 in
  assert_equal [] cc_leg_part.cc_measured;
  assert_equal [ "correctness"; "craft" ] cc_leg_part.cc_missing;
  assert_equal false cc_leg_part.cc_complete;
  let cc_json = Metrics.cycle_coverage_to_json cc_part in
  let open Yojson.Safe.Util in
  assert_equal [ `String "craft" ] (to_list (member "missing_roles" cc_json));
  assert_equal (`Bool false) (member "complete" cc_json);
  (* 5. plan_grade_upsert backfill when r_new = r_old and existing lacks grade.role.* *)
  let batch_backfill = [
    sample ~cycle:1 ~run:"pi:r2" ~metric:"grade.wall_s" ~value:50. ();
    sample ~cycle:1 ~run:"pi:r2" ~metric:"grade.roles" ~value:2. ();
    sample ~cycle:1 ~run:"pi:r2" ~metric:"grade.role.correctness" ~value:1. ();
    sample ~cycle:1 ~run:"pi:r2" ~metric:"grade.role.craft" ~value:1. ();
  ] in
  let ins_bf, skip_bf, rep_bf = Metrics.plan_grade_upsert ~existing:s_legacy_ok batch_backfill in
  assert_equal 4 (List.length ins_bf);
  assert_equal 0 skip_bf;
  assert_equal [ 1 ] rep_bf;
  (* Backfill never downgrades r_new < r_old *)
  let ins_down, skip_down, rep_down = Metrics.plan_grade_upsert ~existing:s_legacy_ok s_part in
  assert_equal 0 (List.length ins_down);
  assert_equal 3 skip_down;
  assert_equal [] rep_down;
  (* Once grade.role.* exists, same-role-count re-scrape is skipped *)
  let ins_again, skip_again, rep_again = Metrics.plan_grade_upsert ~existing:batch_backfill batch_backfill in
  assert_equal 0 (List.length ins_again);
  assert_equal 4 skip_again;
  assert_equal [] rep_again

let case_grade_pass_cycle_roster_and_node_view_coverage _ =
  let sha1 = "abcdef1234567890abcdef1234567890abcdef11" in
  let sha2 = "abcdef1234567890abcdef1234567890abcdef22" in
  let mk_e ?(mech = false) ts e c com =
    { Metrics.e_ts = at ts; e_edge = e; e_cycle = c; e_commit = com; e_to = ""; e_decider = ""; e_mechanical = mech; e_session_id = None; e_skip_verify = None } in
  let edges = [
    mk_e "10:00:00" "handoff" 1 (Some sha1);
    mk_e ~mech:true "10:05:00" "grade" 2 None;
    mk_e "10:10:00" "handoff" 2 (Some sha2);
    mk_e "10:15:00" "grade" 2 None;
  ] in
  let bi sp : Brief.inputs = {
    quest = "q1"; node = "n1"; cycle = sp.Metrics.g_cycle; commit = sp.Metrics.g_commit;
    quest_json = None; context_json = None; docs = [];
    prev = None; resume_baseline = None; others = []; skip_verify = None; gate = Some "make check-full";
    has_receipt = false; has_red_first = false;
    lifecycle = None; lifecycle_note = None; blast_radius = None;
  } in
  let g_c1_corr = mk_agy_grader ~conv_id:"c1a" ~prompt:(Printf.sprintf "Grade n1 [correctness] at %s in quest q1, cycle 1." (String.sub sha1 0 7))
                    ~first_ts:(at "10:00:10") ~last_ts:(at "10:01:00") () in
  let g_c2_corr = mk_agy_grader ~conv_id:"c2a" ~prompt:(Printf.sprintf "Grade n1 [correctness] at %s in quest q1, cycle 2." (String.sub sha2 0 7))
                    ~first_ts:(at "10:10:10") ~last_ts:(at "10:11:00") () in
  let graders_cfg = Backpack.default_execution_graders in
  let expected_roles_for_span (sp : Metrics.grade_span) =
    let prev_mechanical = Metrics.prev_grade_mechanical ~edges ~cycle:sp.g_cycle in
    Metrics.expected_roles_for_cycle ~graders:graders_cfg ~explicit_lane:(Some "standard") ~prev_mechanical in
  let samples, _, tally =
    Metrics_io.grade_pass_with ~expected_roles_for_span ~brief_inputs:bi "q1" "n1" edges
      (lazy [ g_c1_corr; g_c2_corr ]) in
  (* c1 expects [correctness; craft] -> craft unmeasured; c2 is mechanical_delta -> 0 spurious craft unmeasured *)
  assert_equal 2 tally.self_checked;
  assert_equal [ Metrics.mk_role_join ~cycle:1 ~role:"craft" ~status:"unmeasured" ~claimants:0
                   ~reason:"missing_transcript" () ]
    tally.role_joins;
  (* node_view filters grade.role.* out of cycles[c].grade and surfaces coverage on all cycles including 0-grade cycle 3 *)
  let cov_by_cycle = [
    (1, Metrics.cycle_coverage ~expected:[ "correctness"; "craft" ] ~samples ~cycle:1);
    (2, Metrics.cycle_coverage ~expected:[ "correctness" ] ~samples ~cycle:2);
    (3, Metrics.cycle_coverage ~expected:[ "correctness"; "craft" ] ~samples ~cycle:3);
  ] in
  let nv = Metrics_io.node_view ~coverage_by_cycle:cov_by_cycle samples in
  let open Yojson.Safe.Util in
  let c1 = member "1" (member "cycles" nv) in
  let c2 = member "2" (member "cycles" nv) in
  let c3 = member "3" (member "cycles" nv) in
  (match member "grade" c1 with
   | `Assoc fs ->
       assert_bool "grade.role.correctness filtered out of cycles.1.grade"
         (not (List.exists (fun (k, _) -> String.starts_with ~prefix:"role." k) fs));
       assert_bool "cycles.1.grade retains wall_s" (List.mem_assoc "wall_s" fs)
   | _ -> assert_failure "expected grade object on cycle 1");
  assert_equal [ `String "craft" ] (to_list (member "missing_roles" (member "coverage" c1)));
  assert_equal (`Bool false) (member "complete" (member "coverage" c1));
  assert_equal [] (to_list (member "missing_roles" (member "coverage" c2)));
  assert_equal (`Bool true) (member "complete" (member "coverage" c2));
  assert_equal `Null (member "grade" c3);
  assert_equal [ `String "correctness"; `String "craft" ]
    (to_list (member "missing_roles" (member "coverage" c3)));
  assert_equal 1 (Metrics_io.count_partial_grades ~samples cov_by_cycle)

let case_mismatch_reasons_delayed_wait_and_empty_verdict_retry _ =
  let sha = "abcdef1234567890abcdef1234567890abcdef12" in
  let other_sha = "9999999234567890abcdef1234567890abcdef99" in
  let edge ts e c =
    { Metrics.e_ts = at ts; e_edge = e; e_cycle = 1; e_commit = c; e_to = ""; e_decider = ""; e_mechanical = false; e_session_id = None; e_skip_verify = None } in
  let edges = [ edge "10:00:00" "handoff" (Some sha); edge "10:10:00" "grade" None ] in
  let bi : Brief.inputs = {
    quest = "q1"; node = "n1"; cycle = 1; commit = sha;
    quest_json = None; context_json = None; docs = [];
    prev = None; resume_baseline = None; others = []; skip_verify = None; gate = Some "make check-full";
    has_receipt = false; has_red_first = false;
    lifecycle = None; lifecycle_note = None; blast_radius = None;
  } in
  let valid_digest, valid_stub_a1 =
    Brief.prompt_stub_of_rendered ~role:Backpack.Craft ~desk:"/tmp/d1"
      ~brief_path:"/tmp/bp3-desks/r/briefs/q1/n1/c1-a1-craft.md"
      ~rendered:(Brief.render ~role:Backpack.Craft ~desk:"/tmp/d1" bi) bi in
  let valid_digest_a2, valid_stub_a2 =
    Brief.prompt_stub_of_rendered ~role:Backpack.Craft ~desk:"/tmp/d2"
      ~brief_path:"/tmp/bp3-desks/r/briefs/q1/n1/c1-a2-craft.md"
      ~rendered:(Brief.render ~role:Backpack.Craft ~desk:"/tmp/d2" bi) bi in
  let bad_digest = "00000000000000000000000000000000" in
  let bad_stub =
    Str.global_replace (Str.regexp_string valid_digest) bad_digest valid_stub_a1 in
  (* 1. extract_attempt_and_digest parses brief stub *)
  assert_equal (Some 1, Some valid_digest) (Metrics_io.extract_attempt_and_digest valid_stub_a1);
  assert_equal (Some 2, Some valid_digest_a2) (Metrics_io.extract_attempt_and_digest valid_stub_a2);
  assert_equal (None, None) (Metrics_io.extract_attempt_and_digest "Grade n1 [craft] at abcdef1.");
  let mk_pi_grader ~sid ~prompt ?(ts0 = "10:00:10") ?(ts1 = "10:01:00") ?(text = Some "VERDICT: ship")
      ?(bad_usage = false) ?(unpaired_tool = false) ?(stall_ts = None) () =
    let u =
      if bad_usage then
        `Assoc [ ("input", `Int 10); ("output", `Int 5); ("cacheRead", `Int 0);
                 ("cacheWrite", `Int 0); ("totalTokens", `Int 999) ]
      else
        `Assoc [ ("input", `Int 10); ("output", `Int 5); ("cacheRead", `Int 0);
                 ("cacheWrite", `Int 0); ("totalTokens", `Int 15) ] in
    let hdr = jline [ ("type", `String "session"); ("version", `Int 3); ("id", `String sid);
                      ("timestamp", `String (at ts0)); ("cwd", `String "/tmp/d") ] in
    let usr = jline [ ("type", `String "message"); ("id", `String "u1"); ("timestamp", `String (at ts0));
                      ("message", `Assoc [ ("role", `String "user"); ("content", `String prompt) ]) ] in
    let body =
      match text, unpaired_tool, bad_usage with
      | None, false, false -> []
      | _, true, _ ->
          [ jline [ ("type", `String "message"); ("id", `String "a1"); ("timestamp", `String (at ts1));
                    ("message", `Assoc [ ("role", `String "assistant"); ("model", `String "gpt-6.1-sol");
                                         ("content", `List (
                                           `Assoc [ ("type", `String "toolCall"); ("id", `String "tc1");
                                                    ("name", `String "bash"); ("arguments", `Assoc []) ]
                                           :: (match text with Some s -> [ `Assoc [ ("type", `String "text"); ("text", `String s) ] ] | None -> [])));
                                         ("usage", u) ]) ] ]
      | _, false, _ ->
          let stall_lines =
            match stall_ts with
            | None -> []
            | Some st ->
                [ jline [ ("type", `String "message"); ("id", `String "as1"); ("timestamp", `String (at st));
                          ("message", `Assoc [ ("role", `String "assistant"); ("model", `String "gpt-6.1-sol");
                                               ("content", `List [ `Assoc [ ("type", `String "text"); ("text", `String "working") ] ]);
                                               ("usage", u) ]) ] ] in
          let content_blocks =
            match text with
            | Some s -> [ `Assoc [ ("type", `String "text"); ("text", `String s) ] ]
            | None -> [] in
          stall_lines @
          [ jline [ ("type", `String "message"); ("id", `String "a1"); ("timestamp", `String (at ts1));
                    ("message", `Assoc [ ("role", `String "assistant"); ("model", `String "gpt-6.1-sol");
                                         ("content", `List content_blocks); ("usage", u) ]) ] ] in
    Metrics_io.Pi ("/tmp/" ^ sid ^ ".jsonl", Pi_tx.parse (Gen.text (hdr :: usr :: body))) in
  let run_with ?(expected = [ "craft" ]) gs =
    Metrics_io.grade_pass_with ~expected_roles:expected ~brief_inputs:(fun _ -> bi) "q1" "n1" edges (lazy gs) in
  (* 2. Every mismatch reason: bad_usage, missing_tool_result, digest_mismatch, report_mismatch, time_window, commit_mismatch, missing_transcript, role_mismatch *)
  let _, _, t_bu = run_with [ mk_pi_grader ~sid:"p-bu" ~prompt:valid_stub_a1 ~bad_usage:true () ] in
  assert_equal 1 t_bu.mismatched;
  let rj_bu = List.hd t_bu.role_joins in
  assert_equal (Some "bad_usage") rj_bu.rj_reason;
  assert_equal (Some 1) rj_bu.rj_attempt;
  assert_equal (Some "p-bu") rj_bu.rj_session;
  assert_equal (Some 3) rj_bu.rj_step;
  assert_equal None rj_bu.rj_tool_call_id;
  let _, _, t_mtr = run_with [ mk_pi_grader ~sid:"p-mtr" ~prompt:valid_stub_a1 ~unpaired_tool:true () ] in
  assert_equal 1 t_mtr.mismatched;
  let rj_mtr = List.hd t_mtr.role_joins in
  assert_equal (Some "missing_tool_result") rj_mtr.rj_reason;
  assert_equal (Some "p-mtr") rj_mtr.rj_session;
  assert_equal (Some 3) rj_mtr.rj_step;
  assert_equal (Some "tc1") rj_mtr.rj_tool_call_id;
  (match Metrics.role_join_to_json rj_mtr with
   | `Assoc fs ->
       assert_equal (Some (`String "p-mtr")) (List.assoc_opt "session_id" fs);
       assert_equal (Some (`Int 3)) (List.assoc_opt "step" fs);
       assert_equal (Some (`String "tc1")) (List.assoc_opt "tool_call_id" fs)
   | _ -> assert_failure "expected role_join JSON for missing_tool_result");
  let _, _, t_dig = run_with [ mk_pi_grader ~sid:"p-dig" ~prompt:bad_stub () ] in
  assert_equal 1 t_dig.mismatched;
  assert_equal (Some "digest_mismatch") (List.hd t_dig.role_joins).rj_reason;
  assert_equal (Some bad_digest) (List.hd t_dig.role_joins).rj_digest;
  assert_equal (Some "p-dig") (List.hd t_dig.role_joins).rj_session;
  let agy_empty = Metrics_io.Agy ("/tmp/ag-e.jsonl",
    Agy_tx.parse ~conv_id:"ag-e" (jline [
      ("step_index", `Int 0); ("type", `String "SYSTEM_MESSAGE");
      ("created_at", `String (at "10:00:10")); ("content", `String valid_stub_a1) ])) in
  let _, _, t_rep = run_with [ agy_empty ] in
  assert_equal 1 t_rep.mismatched;
  assert_equal (Some "report_mismatch") (List.hd t_rep.role_joins).rj_reason;
  assert_equal (Some "ag-e") (List.hd t_rep.role_joins).rj_session;
  let _, _, t_tw = run_with [ mk_pi_grader ~sid:"p-late" ~prompt:valid_stub_a1 ~ts0:"10:00:10" ~ts1:"10:12:00" () ] in
  assert_equal 1 t_tw.owner_graded;
  assert_equal "unmeasured" (List.hd t_tw.role_joins).rj_status;
  assert_equal (Some "time_window") (List.hd t_tw.role_joins).rj_reason;
  assert_equal (Some 1) (List.hd t_tw.role_joins).rj_attempt;
  assert_equal (Some "p-late") (List.hd t_tw.role_joins).rj_session;
  let wrong_commit_prompt = Printf.sprintf "Grade n1 [craft] at %s in quest q1, cycle 1." (String.sub other_sha 0 7) in
  let _, _, t_cm = run_with [ mk_pi_grader ~sid:"p-cm" ~prompt:wrong_commit_prompt () ] in
  assert_equal "unmeasured" (List.hd t_cm.role_joins).rj_status;
  assert_equal (Some "commit_mismatch") (List.hd t_cm.role_joins).rj_reason;
  assert_equal (Some "p-cm") (List.hd t_cm.role_joins).rj_session;
  (* Missing transcript on micro-lane expected=[correctness] emits missing_transcript without session_id/step/tool_call_id *)
  let _, _, t_mt = run_with ~expected:[ "correctness" ] [] in
  assert_equal 1 t_mt.owner_graded;
  let rj_mt = List.hd t_mt.role_joins in
  assert_equal "unmeasured" rj_mt.rj_status;
  assert_equal (Some "missing_transcript") rj_mt.rj_reason;
  assert_equal None rj_mt.rj_session;
  (match Metrics.role_join_to_json rj_mt with
   | `Assoc fs ->
       assert_bool "missing_transcript omits session_id" (not (List.mem_assoc "session_id" fs));
       assert_bool "missing_transcript omits step" (not (List.mem_assoc "step" fs));
       assert_bool "missing_transcript omits tool_call_id" (not (List.mem_assoc "tool_call_id" fs))
   | _ -> assert_failure "expected role_join JSON for missing_transcript");
  (* Unexpected extra-role transcript on micro-lane expected=[correctness] classifies correctness as role_mismatch *)
  let _, _, t_rm = run_with ~expected:[ "correctness" ] [ mk_pi_grader ~sid:"p-wrong-role" ~prompt:valid_stub_a1 () ] in
  let rj_rm = List.find (fun (rj : Metrics.role_join) -> rj.rj_role = "correctness") t_rm.role_joins in
  assert_equal "unmeasured" rj_rm.rj_status;
  assert_equal (Some "role_mismatch") rj_rm.rj_reason;
  assert_equal (Some "p-wrong-role") rj_rm.rj_session;
  (* 3. Delayed Pi wait recovery: long stall inside window finishes before graded_at -> joins cleanly *)
  let s_del, _, t_del = run_with [ mk_pi_grader ~sid:"p-del" ~prompt:valid_stub_a1
    ~ts0:"10:00:10" ~stall_ts:(Some "10:00:20") ~ts1:"10:05:20" () ] in
  assert_equal 1 t_del.self_checked;
  assert_equal [] t_del.role_joins;
  let wall_del = (List.find (fun (s : Metrics.sample) -> s.metric = "grade.wall_s") s_del).value in
  let act_del = (List.find (fun (s : Metrics.sample) -> s.metric = "grade.active_s") s_del).value in
  assert_equal 310. wall_del;
  assert_equal 10. act_del;
  (* 4. Corrupt empty Pi run (bad_usage or unpaired toolCall + zero assistant text) stays mismatched (never isolated as empty_verdict) *)
  let _, _, t_corrupt_empty = run_with [ mk_pi_grader ~sid:"p-ce" ~prompt:valid_stub_a1 ~text:None ~bad_usage:true () ] in
  assert_equal 1 t_corrupt_empty.mismatched;
  assert_equal 1 (List.length t_corrupt_empty.role_joins);
  assert_equal "mismatched" (List.hd t_corrupt_empty.role_joins).rj_status;
  assert_equal (Some "bad_usage") (List.hd t_corrupt_empty.role_joins).rj_reason;
  let _, _, t_corrupt_unpaired = run_with [ mk_pi_grader ~sid:"p-cu" ~prompt:valid_stub_a1 ~text:None ~unpaired_tool:true () ] in
  assert_equal 1 t_corrupt_unpaired.mismatched;
  assert_equal "mismatched" (List.hd t_corrupt_unpaired.role_joins).rj_status;
  assert_equal (Some "missing_tool_result") (List.hd t_corrupt_unpaired.role_joins).rj_reason;
  (* 5. Clean empty-verdict a1 + 1 valid a2 ship -> records empty_verdict for a1 (no reason key in JSON) and joins a2 cleanly *)
  let g_empty_a1 = mk_pi_grader ~sid:"p-e1" ~prompt:valid_stub_a1 ~text:None ~ts0:"10:00:10" ~ts1:"10:00:12" () in
  let g_valid_a2 = mk_pi_grader ~sid:"p-v2" ~prompt:valid_stub_a2 ~text:(Some "VERDICT: ship") ~ts0:"10:01:00" ~ts1:"10:01:30" () in
  let s_retry, _, t_retry = run_with [ g_empty_a1; g_valid_a2 ] in
  assert_equal 1 t_retry.self_checked;
  assert_equal 0 t_retry.ambiguous;
  assert_equal 0 t_retry.mismatched;
  assert_equal 13 (List.length s_retry);
  assert_equal 1 (List.length t_retry.role_joins);
  let rj_ev = List.hd t_retry.role_joins in
  assert_equal "empty_verdict" rj_ev.rj_status;
  assert_equal 1 rj_ev.rj_claimants;
  assert_equal None rj_ev.rj_reason;
  assert_equal (Some 1) rj_ev.rj_attempt;
  (match Metrics.role_join_to_json rj_ev with
   | `Assoc fs ->
       assert_bool "empty_verdict omits redundant reason" (not (List.mem_assoc "reason" fs));
       assert_equal (Some (`Int 1)) (List.assoc_opt "attempt" fs)
   | _ -> assert_failure "expected role_join object");
  (* 6. Two valid substantive ships on the same commit remain ambiguous (claimants = 2) *)
  let g_valid_a1 = mk_pi_grader ~sid:"p-v1" ~prompt:valid_stub_a1 ~text:(Some "VERDICT: ship") ~ts0:"10:00:10" ~ts1:"10:00:30" () in
  let s_dup, _, t_dup = run_with [ g_valid_a1; g_valid_a2 ] in
  assert_equal 0 (List.length s_dup);
  assert_equal 1 t_dup.ambiguous;
  let rj_dup = List.hd t_dup.role_joins in
  assert_equal "ambiguous" rj_dup.rj_status;
  assert_equal 2 rj_dup.rj_claimants;
  assert_equal 2 (List.length rj_dup.rj_claimant_details);
  assert_equal [ (Some "p-v1", Some 1, "verified"); (Some "p-v2", Some 2, "verified") ]
    (List.map (fun (rc : Metrics.role_claimant) -> (rc.rc_session, rc.rc_attempt, rc.rc_status)) rj_dup.rj_claimant_details)

let case_ticket_163_transport_retry_claimants_and_digest_sources _ =
  let sha = "abcdef1234567890abcdef1234567890abcdef12" in
  let edge ts e c =
    { Metrics.e_ts = at ts; e_edge = e; e_cycle = 1; e_commit = c; e_to = "";
      e_decider = ""; e_mechanical = false; e_session_id = None; e_skip_verify = None } in
  let edges = [ edge "10:00:00" "handoff" (Some sha); edge "10:10:00" "grade" None ] in
  let bi : Brief.inputs = {
    quest = "q1"; node = "node-bench-1"; cycle = 1; commit = sha;
    quest_json = None; context_json = None; docs = [];
    prev = None; resume_baseline = None; others = []; skip_verify = None;
    gate = Some "make check-full"; has_receipt = false; has_red_first = false;
    lifecycle = None; lifecycle_note = None; blast_radius = None;
  } in
  let mk_stub ~role ~desk ~attempt =
    let rstr = Backpack.grade_role_to_string role in
    let bp = Printf.sprintf "/tmp/bp3-desks/r/briefs/q1/node-bench-1/c1-a%d-%s.md" attempt rstr in
    Brief.prompt_stub_of_rendered ~role ~desk ~brief_path:bp
      ~rendered:(Brief.render ~role ~desk bi) bi in
  let _, corr_a1 = mk_stub ~role:Backpack.Correctness ~desk:"/tmp/d1" ~attempt:1 in
  let _, corr_a2 = mk_stub ~role:Backpack.Correctness ~desk:"/tmp/d2" ~attempt:2 in
  let craft_dig, craft_a1 = mk_stub ~role:Backpack.Craft ~desk:"/tmp/d1" ~attempt:1 in
  let bad_dig = "7c5c70ab142f861ab46a0d889885eef4" in
  let bad_craft_a1 = Str.global_replace (Str.regexp_string craft_dig) bad_dig craft_a1 in
  let u_ok = `Assoc [ ("input", `Int 10); ("output", `Int 5); ("cacheRead", `Int 0);
                      ("cacheWrite", `Int 0); ("totalTokens", `Int 15) ] in
  let mk_pi ~sid ~prompt ~ts0 msgs =
    let hdr = jline [ ("type", `String "session"); ("version", `Int 3); ("id", `String sid);
                      ("timestamp", `String (at ts0)); ("cwd", `String "/tmp/d") ] in
    let usr = jline [ ("type", `String "message"); ("id", `String "u1"); ("timestamp", `String (at ts0));
                      ("message", `Assoc [ ("role", `String "user"); ("content", `String prompt) ]) ] in
    Metrics_io.Pi ("/tmp/" ^ sid ^ ".jsonl", Pi_tx.parse (Gen.text (hdr :: usr :: msgs))) in
  (* 1. Transport drop on a1 (narration turn + stopReason:error without VERDICT:) + verified retry a2 -> joins a2 cleanly *)
  let g_drop_a1 = mk_pi ~sid:"7b896a87" ~prompt:corr_a1 ~ts0:"10:00:10" [
    jline [ ("type", `String "message"); ("id", `String "a1"); ("timestamp", `String (at "10:00:20"));
            ("message", `Assoc [ ("role", `String "assistant"); ("model", `String "gpt-6.1-sol");
                                 ("content", `List [ `Assoc [ ("type", `String "text"); ("text", `String "Reading brief...") ] ]);
                                 ("stopReason", `String "toolUse"); ("usage", u_ok) ]) ];
    jline [ ("type", `String "message"); ("id", `String "a2"); ("timestamp", `String (at "10:00:35"));
            ("message", `Assoc [ ("role", `String "assistant"); ("model", `String "gpt-6.1-sol");
                                 ("content", `List []); ("stopReason", `String "error");
                                 ("errorMessage", `String "503 Service Unavailable"); ("usage", u_ok) ]) ];
  ] in
  let g_ok_a2 = mk_pi ~sid:"9dbf75e2" ~prompt:corr_a2 ~ts0:"10:01:00" [
    jline [ ("type", `String "message"); ("id", `String "a1"); ("timestamp", `String (at "10:02:00"));
            ("message", `Assoc [ ("role", `String "assistant"); ("model", `String "gpt-6.1-sol");
                                 ("content", `List [ `Assoc [ ("type", `String "text"); ("text", `String "VERDICT: needs_fix\nFINDINGS:\n1. [major] bug") ] ]);
                                 ("stopReason", `String "stop"); ("usage", u_ok) ]) ];
  ] in
  let run_with ~expected gs =
    Metrics_io.grade_pass_with ~expected_roles:expected ~brief_inputs:(fun _ -> bi) "q1" "node-bench-1" edges (lazy gs) in
  let s_rec, _, t_rec = run_with ~expected:[ "correctness" ] [ g_drop_a1; g_ok_a2 ] in
  assert_equal 13 (List.length s_rec);
  assert_equal 1 t_rec.self_checked;
  assert_equal 0 t_rec.ambiguous;
  assert_equal 0 t_rec.mismatched;
  assert_equal 1 (List.length t_rec.role_joins);
  let rj_tf = List.hd t_rec.role_joins in
  assert_equal "transport_failed" rj_tf.rj_status;
  assert_equal (Some "transport_failed") rj_tf.rj_claimant_status;
  assert_equal (Some "transport_error") rj_tf.rj_reason;
  assert_equal (Some 1) rj_tf.rj_attempt;
  assert_equal (Some "7b896a87") rj_tf.rj_session;
  assert_equal (Some 4) rj_tf.rj_step;
  (* 2. Mid-tool disconnect (unpaired toolCall without VERDICT:) + verified retry a2 -> joins a2 cleanly *)
  let g_unpaired_a1 = mk_pi ~sid:"mid-drop" ~prompt:corr_a1 ~ts0:"10:00:10" [
    jline [ ("type", `String "message"); ("id", `String "a1"); ("timestamp", `String (at "10:00:25"));
            ("message", `Assoc [ ("role", `String "assistant"); ("model", `String "gpt-6.1-sol");
                                 ("content", `List [ `Assoc [ ("type", `String "toolCall"); ("id", `String "tc-drop");
                                                              ("name", `String "bash"); ("arguments", `Assoc []) ] ]);
                                 ("usage", u_ok) ]) ];
  ] in
  let s_mt, _, t_mt = run_with ~expected:[ "correctness" ] [ g_unpaired_a1; g_ok_a2 ] in
  assert_equal 13 (List.length s_mt);
  assert_equal 1 t_mt.self_checked;
  assert_equal 0 t_mt.ambiguous;
  assert_equal 0 t_mt.mismatched;
  let rj_mt = List.hd t_mt.role_joins in
  assert_equal "transport_failed" rj_mt.rj_status;
  assert_equal (Some "missing_tool_result") rj_mt.rj_reason;
  assert_equal (Some "tc-drop") rj_mt.rj_tool_call_id;
  (* 3. Solo transport failure (no verified retry) -> fails closed as mismatched *)
  let s_solo, _, t_solo = run_with ~expected:[ "correctness" ] [ g_drop_a1 ] in
  assert_equal 0 (List.length s_solo);
  assert_equal 1 t_solo.mismatched;
  assert_equal "mismatched" (List.hd t_solo.role_joins).rj_status;
  assert_equal (Some "transport_failed") (List.hd t_solo.role_joins).rj_claimant_status;
  assert_equal (Some "transport_error") (List.hd t_solo.role_joins).rj_reason;
  (* 4. Transport failure + mismatched retry -> fails closed *)
  let g_bad_corr_a2 = mk_pi ~sid:"bad-a2" ~prompt:(Str.global_replace (Str.regexp "Digest: [0-9a-f]+") ("Digest: " ^ bad_dig) corr_a2) ~ts0:"10:01:00" [
    jline [ ("type", `String "message"); ("id", `String "a1"); ("timestamp", `String (at "10:02:00"));
            ("message", `Assoc [ ("role", `String "assistant"); ("model", `String "gpt-6.1-sol");
                                 ("content", `List [ `Assoc [ ("type", `String "text"); ("text", `String "VERDICT: ship") ] ]);
                                 ("stopReason", `String "stop"); ("usage", u_ok) ]) ];
  ] in
  let s_fm, _, t_fm = run_with ~expected:[ "correctness" ] [ g_drop_a1; g_bad_corr_a2 ] in
  assert_equal 0 (List.length s_fm);
  assert_equal 1 t_fm.mismatched;
  assert_equal [ "transport_failed"; "mismatched" ] (List.map (fun (r : Metrics.role_join) -> r.rj_status) t_fm.role_joins);
  (* 5. Digest mismatch on craft -> fails closed with expected vs observed digest and sources *)
  let g_bad_craft = mk_pi ~sid:"29a9772b" ~prompt:bad_craft_a1 ~ts0:"10:00:15" [
    jline [ ("type", `String "message"); ("id", `String "a1"); ("timestamp", `String (at "10:01:15"));
            ("message", `Assoc [ ("role", `String "assistant"); ("model", `String "gpt-6.1-sol");
                                 ("content", `List [ `Assoc [ ("type", `String "text"); ("text", `String "VERDICT: ship") ] ]);
                                 ("stopReason", `String "stop"); ("usage", u_ok) ]) ];
  ] in
  let s_dm, _, t_dm = run_with ~expected:[ "craft" ] [ g_bad_craft ] in
  assert_equal 0 (List.length s_dm);
  assert_equal 1 t_dm.mismatched;
  let rj_dm = List.hd t_dm.role_joins in
  assert_equal "mismatched" rj_dm.rj_status;
  assert_equal (Some "mismatched") rj_dm.rj_claimant_status;
  assert_equal (Some "digest_mismatch") rj_dm.rj_reason;
  assert_equal (Some 1) rj_dm.rj_attempt;
  assert_equal (Some bad_dig) rj_dm.rj_observed_digest;
  assert_equal (Some "prompt_stub:c1-a1-craft.md") rj_dm.rj_observed_digest_source;
  assert_equal (Some craft_dig) rj_dm.rj_expected_digest;
  assert_equal (Some "recomputed_brief(commit=abcdef1,role=craft,desk=/tmp/d1)") rj_dm.rj_expected_digest_source;
  let open Yojson.Safe.Util in
  let j_dm = Metrics.role_join_to_json rj_dm in
  assert_equal "mismatched" (j_dm |> member "claimant_status" |> to_string);
  assert_equal bad_dig (j_dm |> member "observed_digest" |> to_string);
  assert_equal "prompt_stub:c1-a1-craft.md" (j_dm |> member "observed_digest_source" |> to_string);
  assert_equal craft_dig (j_dm |> member "expected_digest" |> to_string);
  assert_equal "recomputed_brief(commit=abcdef1,role=craft,desk=/tmp/d1)" (j_dm |> member "expected_digest_source" |> to_string);
  (* 6. Wrapped/CRLF prompt stub still recovers Desk: cleanly without spurious digest_mismatch *)
  let crlf_craft = "\r\n" ^ Str.global_replace (Str.regexp_string "\n") "\r\n" craft_a1 in
  let g_crlf = mk_pi ~sid:"crlf-ok" ~prompt:crlf_craft ~ts0:"10:00:15" [
    jline [ ("type", `String "message"); ("id", `String "a1"); ("timestamp", `String (at "10:01:15"));
            ("message", `Assoc [ ("role", `String "assistant"); ("model", `String "gpt-6.1-sol");
                                 ("content", `List [ `Assoc [ ("type", `String "text"); ("text", `String "VERDICT: ship") ] ]);
                                 ("stopReason", `String "stop"); ("usage", u_ok) ]) ];
  ] in
  let s_crlf, _, t_crlf = run_with ~expected:[ "craft" ] [ g_crlf ] in
  assert_equal 13 (List.length s_crlf);
  assert_equal 1 t_crlf.self_checked;
  assert_equal 0 t_crlf.mismatched;
  assert_equal [] t_crlf.role_joins

(* ---------- In-process Bp3_cli metrics scrape / read matrices (0 forks) ---------- *)

let rec rm_rf_m path =
  if Sys.file_exists path then begin
    let is_link =
      try (Unix.lstat path).Unix.st_kind = Unix.S_LNK
      with Unix.Unix_error _ -> false in
    if is_link || not (Sys.is_directory path) then
      (try Unix.unlink path with Unix.Unix_error _ -> ())
    else begin
      (try Unix.chmod path 0o700 with Unix.Unix_error _ -> ());
      Array.iter (fun e -> rm_rf_m (Filename.concat path e)) (Sys.readdir path);
      (try Unix.rmdir path with Unix.Unix_error _ -> ())
    end
  end

let rec mkdir_p_m path =
  if path = "" || path = "/" || path = "." then ()
  else if Sys.file_exists path then ()
  else begin
    mkdir_p_m (Filename.dirname path);
    try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let write_file_m path content =
  mkdir_p_m (Filename.dirname path);
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () -> output_string oc content)

let with_metrics_cli_env f =
  let base = Filename.temp_file "bp3-metrics-unit-" "" in
  Sys.remove base;
  Unix.mkdir base 0o755;
  let repo = Filename.concat base "repo" in
  let home = Filename.concat base "home" in
  let desks = Filename.concat base "desks" in
  let empty = Filename.concat base "empty" in
  let db = Filename.concat base "bp3.sqlite" in
  mkdir_p_m (Filename.concat repo ".git/refs/heads");
  mkdir_p_m (Filename.concat repo "plans");
  mkdir_p_m home; mkdir_p_m desks; mkdir_p_m empty;
  write_file_m (Filename.concat repo ".git/HEAD") "ref: refs/heads/master\n";
  write_file_m (Filename.concat repo "plans/default.yaml")
    "goal_type: default\nmax_cycles: 10\ngrade:\n  required: true\n";
  let repo_real = Unix.realpath repo in
  let base_env = [
    ("BP3_DB", db); ("BP3_ROOT", repo_real); ("HOME", home); ("BP3_DESKS_DIR", desks);
    ("BP3_HARNESS", "muse-code"); ("BP3_MODEL", "test-model");
    ("BP3_DECIDER", ""); ("BP3_SESSION_ID", ""); ("PI_SESSION_ID", "");
  ] in
  let run ?(extra = []) args =
    Bp3_cli.run_captured ~cwd:repo_real ~env:(extra @ base_env) args in
  let run_json ?(extra = []) ?(want_rc = 0) args =
    let r = run ~extra args in
    assert_equal ~printer:string_of_int
      ~msg:(Printf.sprintf "cmd=%s out=%s err=%s" (String.concat " " args) r.stdout r.stderr)
      want_rc r.exit_code;
    Yojson.Safe.from_string r.stdout in
  let repo_id () =
    Db.with_db ~path:db (fun conn ->
      match Db.query_rows conn "SELECT repo_id FROM repos LIMIT 1;" [] with
      | row :: _ -> Db.data_to_int row.(0)
      | [] -> (Repo_store.upsert_in conn ~root_path:repo_real ~mode:"host" ~ts:"2026-11-23T00:00:00Z" ()).repo_id) in
  let exec_sql sql = Db.with_db ~path:db (fun conn -> Db.exec_sql conn sql) in
  let metric_count quest node =
    Db.with_db ~path:db (fun conn ->
      match Db.query_rows conn "SELECT COUNT(*) FROM metrics WHERE quest = ? AND node = ?;"
              [ Sqlite3.Data.TEXT quest; Sqlite3.Data.TEXT node ] with
      | row :: _ -> Db.data_to_int row.(0)
      | [] -> 0) in
  let seed_handoff ~ts ~quest ~node ~sha =
    let rid = repo_id () in
    Db.with_db ~path:db (fun conn ->
      let nrow = Option.get (Store_db.get_node_in conn ~repo_id:rid ~quest ~node) in
      let ev : Store_db.new_event = {
        ne_ts = ts; ne_edge = "handoff"; ne_from_st = nrow.n_state; ne_to_st = "handed_off";
        ne_cycle = nrow.n_cycle; ne_commit_sha = Some sha; ne_verdict = None;
        ne_reason = "work"; ne_harness = "muse-code"; ne_model = "test-model";
        ne_decider = "agent"; ne_bp3_version = Gitx.bp3_version; ne_run_id = "";
        ne_checkpoint = None; ne_extra = [];
      } in
      match Store_db.append_node_event_in conn ~repo_id:rid ~quest ~node
              ~expect_seq:nrow.n_seq ~next_state:"handed_off" ~next_cycle:nrow.n_cycle
              ~next_last_commit:sha ~event:ev () with
      | Ok _ -> () | Error _ -> assert_failure "seed_handoff") in
  let seed_grade ~ts ~quest ~node ?(verdict = "ship") ?(mechanical = false) () =
    Grade_fixture.seed_grade ~db ~repo_root:repo_real ~quest ~node ~verdict ~mechanical
      ~reason:"ok" ~ts ~harness:"muse-code" ~model:"test-model" () in
  Fun.protect ~finally:(fun () -> rm_rf_m base) (fun () ->
    f ~base ~repo:repo_real ~home ~desks ~empty ~db ~run ~run_json ~exec_sql ~metric_count ~seed_handoff ~seed_grade)

let case_cli_metrics_claude_guard_usage_and_default_dirs _ =
  with_metrics_cli_env (fun ~base ~repo ~home ~desks ~empty ~db:_ ~run ~run_json ~exec_sql ~metric_count ~seed_handoff ~seed_grade ->
    let open Yojson.Safe.Util in
    let claude = Filename.concat base "claude" in
    mkdir_p_m claude;
    ignore (run_json [ "q"; "c"; "q1" ]);
    List.iter (fun nd ->
      ignore (run_json [ "q"; "q1"; "c"; nd ]);
      exec_sql (Printf.sprintf "UPDATE ledger_events SET ts='2026-11-23T10:00:00Z' WHERE quest='q1' AND node='%s' AND edge='create';" nd))
      [ "na"; "nb"; "nc" ];
    let write_claude_tx path node sha sec =
      write_file_m path (String.concat "\n" [
        Printf.sprintf {|{"type":"user","timestamp":"%s.100Z","sessionId":"s1","agentId":"a1","message":{"role":"user","content":"Grade %s at %s."}}|} sec node sha;
        Printf.sprintf {|{"type":"assistant","timestamp":"%s.200Z","message":{"id":"m1","model":"claude-opus-5-5","content":[{"type":"tool_use","id":"t1"}],"usage":{"input_tokens":2,"output_tokens":10,"cache_read_input_tokens":0,"cache_creation_input_tokens":500}}}|} sec;
        Printf.sprintf {|{"type":"assistant","timestamp":"%s.300Z","message":{"id":"m1","model":"claude-opus-5-5","content":[{"type":"tool_use","id":"t2"}],"usage":{"input_tokens":2,"output_tokens":40,"cache_read_input_tokens":0,"cache_creation_input_tokens":500}}}|} sec;
        Printf.sprintf {|{"type":"user","timestamp":"%s.800Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}|} sec;
        Printf.sprintf {|{"type":"assistant","timestamp":"%s.900Z","message":{"id":"m2","model":"claude-opus-5-5","content":[{"type":"tool_use","id":"t3"}],"usage":{"input_tokens":1,"output_tokens":5,"cache_read_input_tokens":500,"cache_creation_input_tokens":20}}}|} sec;
      ] ^ "\n") in
    let write_report tx_path tid ctx tools ms sec =
      write_file_m (Filename.chop_suffix tx_path ".jsonl" ^ ".meta.json")
        (Printf.sprintf {|{"toolUseId":"%s"}|} tid ^ "\n");
      let parent = Filename.dirname (Filename.dirname tx_path) ^ ".jsonl" in
      let prev = if Sys.file_exists parent then Gitx.read_file_or parent "" else "" in
      write_file_m parent (prev ^ Printf.sprintf
        {|{"type":"queue-operation","operation":"enqueue","timestamp":"%s.950Z","content":"<task-notification><tool-use-id>%s</tool-use-id><usage><subagent_tokens>%d</subagent_tokens><tool_uses>%d</tool_uses><duration_ms>%d</duration_ms></usage></task-notification>"}|}
        sec tid ctx tools ms ^ "\n") in
    let sha_a = "1111111111111111111111111111111111111111"
    and sha_b = "2222222222222222222222222222222222222222"
    and sha_c = "3333333333333333333333333333333333333333" in
    seed_handoff ~ts:"2026-11-23T10:01:00Z" ~quest:"q1" ~node:"na" ~sha:sha_a;
    seed_grade ~ts:"2026-11-23T10:02:00Z" ~quest:"q1" ~node:"na" ();
    seed_handoff ~ts:"2026-11-23T10:03:00Z" ~quest:"q1" ~node:"nb" ~sha:sha_b;
    seed_grade ~ts:"2026-11-23T10:04:00Z" ~quest:"q1" ~node:"nb" ();
    seed_handoff ~ts:"2026-11-23T10:05:00Z" ~quest:"q1" ~node:"nc" ~sha:sha_c;
    seed_grade ~ts:"2026-11-23T10:06:00Z" ~quest:"q1" ~node:"nc" ();
    (* Author s1 + negative sessions s3/s4/s5/s6 *)
    let s1_path = Filename.concat claude "s1.jsonl" in
    write_file_m s1_path (String.concat "\n" [
      {|{"type":"assistant","timestamp":"2026-11-23T10:00:30.100Z","isSidechain":false,"sessionId":"s1","message":{"id":"w1","model":"claude-opus-5-5","content":[{"type":"tool_use","id":"tw1","name":"Read","input":{}}],"usage":{"input_tokens":3,"output_tokens":30,"cache_read_input_tokens":1000,"cache_creation_input_tokens":100}}}|};
      {|{"type":"assistant","timestamp":"2026-11-23T10:00:30.200Z","isSidechain":false,"sessionId":"s1","message":{"id":"w1","model":"claude-opus-5-5","content":[],"usage":{"input_tokens":3,"output_tokens":60,"cache_read_input_tokens":1000,"cache_creation_input_tokens":100}}}|};
      {|{"type":"assistant","timestamp":"2026-11-23T10:00:30.300Z","isSidechain":true,"sessionId":"s1","message":{"id":"sub","model":"claude-opus-5-5","content":[],"usage":{"input_tokens":9,"output_tokens":9999,"cache_read_input_tokens":9999,"cache_creation_input_tokens":9}}}|};
      {|{"type":"assistant","timestamp":"2026-11-23T10:00:30.400Z","isSidechain":false,"sessionId":"s1","message":{"id":"w2","model":"claude-opus-5-5","content":[{"type":"tool_use","id":"th1","name":"Bash","input":{"command":"bp3 q q1 u na handoff --commit \"$(git rev-parse HEAD)\" --reason work"}}],"usage":{"input_tokens":1,"output_tokens":5,"cache_read_input_tokens":2000,"cache_creation_input_tokens":10}}}|};
      Printf.sprintf {|{"type":"user","timestamp":"2099-01-01T00:00:00.000Z","isSidechain":false,"message":{"content":[{"type":"tool_result","tool_use_id":"th1","content":"{\"ok\":true,\"state\":\"handed_off\",\"commit\":\"%s\"}"}]}}|} sha_a;
    ] ^ "\n");
    write_file_m (Filename.concat claude "s3.jsonl") (String.concat "\n" [
      {|{"type":"assistant","timestamp":"2026-11-23T10:02:30.500Z","isSidechain":false,"sessionId":"s3","message":{"id":"r0","model":"claude-opus-5-5","content":[],"usage":{"input_tokens":1,"output_tokens":7,"cache_read_input_tokens":1,"cache_creation_input_tokens":1}}}|};
      {|{"type":"assistant","timestamp":"2099-01-01T00:00:00.900Z","isSidechain":false,"sessionId":"s3","message":{"id":"r1","model":"claude-opus-5-5","content":[{"type":"tool_use","id":"tr1","name":"Bash","input":{"command":"./bin/bp3 q q1 n nb r | jq .ledger[] | grep handoff"}}],"usage":{"input_tokens":1,"output_tokens":1,"cache_read_input_tokens":1,"cache_creation_input_tokens":1}}}|};
      Printf.sprintf {|{"type":"user","timestamp":"2099-01-01T00:00:00.950Z","isSidechain":false,"message":{"content":[{"type":"tool_result","tool_use_id":"tr1","content":"{\"edge\":\"handoff\",\"to\":\"handed_off\",\"commit\":\"%s\"}"}]}}|} sha_b;
    ] ^ "\n");
    write_file_m (Filename.concat claude "s4.jsonl") (String.concat "\n" [
      {|{"type":"assistant","timestamp":"2026-11-23T10:02:30.600Z","isSidechain":false,"sessionId":"s4","message":{"id":"o1","model":"claude-opus-5-5","content":[{"type":"tool_use","id":"to1","name":"Bash","input":{"command":"bp3 q some-other-quest n nb e handoff --commit \"$SHA\""}}],"usage":{"input_tokens":1,"output_tokens":3,"cache_read_input_tokens":1,"cache_creation_input_tokens":1}}}|};
      {|{"type":"user","timestamp":"2026-11-23T10:02:30.700Z","isSidechain":false,"message":{"content":[{"type":"tool_result","tool_use_id":"to1","content":"{\"ok\":true,\"state\":\"handed_off\"}"}]}}|} ;
    ] ^ "\n");
    write_file_m (Filename.concat claude "s5.jsonl") (String.concat "\n" [
      {|{"type":"assistant","timestamp":"2026-11-23T10:02:30.650Z","isSidechain":false,"sessionId":"s5","message":{"id":"c1","model":"claude-opus-5-5","content":[{"type":"tool_use","id":"tc1","name":"Bash","input":{"command":"bp3 q q1 n nz e handoff --commit \"$C\" --reason unblocks-nb"}}],"usage":{"input_tokens":1,"output_tokens":3,"cache_read_input_tokens":1,"cache_creation_input_tokens":1}}}|};
      {|{"type":"user","timestamp":"2026-11-23T10:02:30.660Z","isSidechain":false,"message":{"content":[{"type":"tool_result","tool_use_id":"tc1","content":"{\"ok\":true,\"state\":\"handed_off\"}"}]}}|} ;
    ] ^ "\n");
    write_file_m (Filename.concat claude "s6.jsonl") (String.concat "\n" [
      {|{"type":"assistant","timestamp":"2026-11-23T10:02:30.670Z","isSidechain":false,"sessionId":"s6","message":{"id":"f1","model":"claude-opus-5-5","content":[{"type":"tool_use","id":"tf1","name":"Bash","input":{"command":"bp3 q other-quest n nb e handoff --commit \"$S\"; bp3 q q1 n nb r"}}],"usage":{"input_tokens":1,"output_tokens":3,"cache_read_input_tokens":1,"cache_creation_input_tokens":1}}}|};
      {|{"type":"user","timestamp":"2026-11-23T10:02:30.680Z","isSidechain":false,"message":{"content":[{"type":"tool_result","tool_use_id":"tf1","content":"{\"ok\":true,\"quest\":\"other-quest\",\"node\":\"nb\",\"state\":\"handed_off\"}\n{\"quest\":\"q1\",\"node\":\"nb\",\"state\":\"handed_off\"}"}]}}|} ;
    ] ^ "\n");
    let a1_tx = Filename.concat claude "s1/subagents/agent-a1.jsonl" in
    write_claude_tx a1_tx "na" sha_a "2026-11-23T10:01:30";
    write_file_m a1_tx (Gitx.read_file_or a1_tx "" ^ "not json\n");
    write_report a1_tx "toolu_a1" 526 3 800 "2026-11-23T10:01:30";
    write_claude_tx (Filename.concat claude "s2/subagents/agent-c1.jsonl") "nc" sha_c "2026-11-23T10:05:30";
    write_claude_tx (Filename.concat claude "s2/subagents/agent-c2.jsonl") "nc" sha_c "2026-11-23T10:05:30";
    (* Refusals + -h *)
    let e_nf = run_json ~want_rc:2 [ "q"; "nope"; "metrics"; "r" ] in
    assert_equal "E_NOT_FOUND" (e_nf |> member "error" |> member "code" |> to_string);
    let e_uv = run_json ~want_rc:2 [ "q"; "q1"; "metrics"; "nope" ] in
    assert_equal "E_USAGE" (e_uv |> member "error" |> member "code" |> to_string);
    let h = run [ "q"; "q1"; "metrics"; "-h" ] in
    assert_equal 0 h.exit_code;
    assert_bool "-h names metrics scrape" (Tx.contains h.stdout "metrics scrape");
    (* usage.1: usage-less line inside na's window fails exit 1 with author_bad_usage=1 *)
    let bad_cl = Filename.concat base "claude-bad" in
    write_file_m (Filename.concat bad_cl "s1.jsonl") (Gitx.read_file_or s1_path "" ^
      {|{"type":"assistant","timestamp":"2026-11-23T10:00:30.250Z","isSidechain":false,"sessionId":"s1","message":{"id":"w9","model":"claude-opus-5-5","content":[],"usage":{"input_tokens":1,"cache_read_input_tokens":1,"cache_creation_input_tokens":1}}}
|});
    let r_bad = run_json ~want_rc:1 [ "q"; "q1"; "metrics"; "scrape"; "--claude-dir"; bad_cl; "--pi-dir"; empty; "--agy-dir"; empty ] in
    assert_equal 1 (r_bad |> member "nodes" |> member "na" |> member "author_bad_usage" |> to_int);
    assert_equal 0 (r_bad |> member "nodes" |> member "na" |> member "authored" |> to_int);
    (* Clean scrape: na checked + authored = 23 rows, nb owner/author_missing, nc ambiguous *)
    let out = run_json [ "q"; "q1"; "metrics"; "scrape"; "--claude-dir"; claude; "--pi-dir"; empty; "--agy-dir"; empty ] in
    assert_equal 1 (out |> member "nodes" |> member "na" |> member "checked" |> to_int);
    assert_equal 23 (out |> member "nodes" |> member "na" |> member "written" |> to_int);
    assert_equal 1 (out |> member "nodes" |> member "na" |> member "skipped_lines" |> to_int);
    assert_equal 1 (out |> member "nodes" |> member "na" |> member "authored" |> to_int);
    assert_equal 1 (out |> member "nodes" |> member "nb" |> member "owner" |> to_int);
    assert_equal 1 (out |> member "nodes" |> member "nb" |> member "author_missing" |> to_int);
    assert_equal 1 (out |> member "nodes" |> member "nc" |> member "ambiguous" |> to_int);
    assert_equal 23 (metric_count "q1" "na");
    assert_equal 0 (metric_count "q1" "nb");
    assert_equal 0 (metric_count "q1" "nc");
    let v = run_json [ "q"; "q1"; "metrics"; "r" ] in
    let g = v |> member "nodes" |> member "na" |> member "cycles" |> member "1" |> member "grade" in
    let a = v |> member "nodes" |> member "na" |> member "cycles" |> member "1" |> member "author" in
    assert_equal 3 (g |> member "tool_calls" |> to_int);
    assert_equal 45 (g |> member "tokens_out" |> to_int);
    assert_equal 520 (g |> member "tokens_cache_write" |> to_int);
    assert_equal 526 (g |> member "context_end" |> to_int);
    assert_equal "claude:s1/a1" (g |> member "run" |> to_string);
    assert_equal 2 (a |> member "tool_calls" |> to_int);
    assert_equal 65 (a |> member "tokens_out" |> to_int);
    assert_equal 3000 (a |> member "tokens_cache_read" |> to_int);
    assert_equal "claude:s1" (a |> member "run" |> to_string);
    assert_equal 3 (v |> member "rollup" |> member "grades" |> to_int);
    assert_equal 1 (v |> member "rollup" |> member "grades_measured" |> to_int);
    (* Idempotent rescrape *)
    let re = run_json [ "q"; "q1"; "metrics"; "scrape"; "--claude-dir"; claude; "--pi-dir"; empty; "--agy-dir"; empty ] in
    assert_equal 0 (re |> member "nodes" |> member "na" |> member "written" |> to_int);
    assert_equal 23 (re |> member "nodes" |> member "na" |> member "skipped" |> to_int);
    (* q2/nd harness report mismatch -> exit 1 *)
    ignore (run_json [ "q"; "c"; "q2" ]);
    ignore (run_json [ "q"; "q2"; "c"; "nd" ]);
    seed_handoff ~ts:"2026-11-23T11:00:00Z" ~quest:"q2" ~node:"nd" ~sha:sha_a;
    seed_grade ~ts:"2026-11-23T11:01:00Z" ~quest:"q2" ~node:"nd" ();
    let cl2 = Filename.concat base "claude2" in
    let d1_tx = Filename.concat cl2 "s9/subagents/agent-d1.jsonl" in
    write_claude_tx d1_tx "nd" sha_a "2026-11-23T11:00:30";
    write_report d1_tx "toolu_d1" 526 4 800 "2026-11-23T11:00:30";
    let r2 = run_json ~want_rc:1 [ "q"; "q2"; "metrics"; "scrape"; "--claude-dir"; cl2; "--pi-dir"; empty; "--agy-dir"; empty ] in
    assert_equal 1 (r2 |> member "nodes" |> member "nd" |> member "mismatched" |> to_int);
    assert_equal 0 (metric_count "q2" "nd");
    (* guard.1: major-ahead bp3_version='99.0.0' refuses scrape E_VERSION_AHEAD *)
    ignore (run_json [ "q"; "c"; "q-ahead" ]);
    ignore (run_json [ "q"; "q-ahead"; "c"; "na" ]);
    seed_handoff ~ts:"2026-11-23T10:01:00Z" ~quest:"q-ahead" ~node:"na" ~sha:sha_a;
    seed_grade ~ts:"2026-11-23T10:02:00Z" ~quest:"q-ahead" ~node:"na" ();
    exec_sql "UPDATE ledger_events SET bp3_version='99.0.0' WHERE quest='q-ahead';";
    let e_ah = run_json ~want_rc:1 [ "q"; "q-ahead"; "metrics"; "scrape"; "--claude-dir"; claude; "--pi-dir"; empty; "--agy-dir"; empty ] in
    assert_equal "E_VERSION_AHEAD" (e_ah |> member "error" |> member "code" |> to_string);
    assert_equal 0 (metric_count "q-ahead" "na");
    (* Default Claude & Pi project dirs scanning (main + central + legacy home + legacy local only) *)
    let tr_cl s = String.map (fun c -> if c = '/' || c = '.' then '-' else c) s in
    let tr_pi s =
      let s' = if String.length s > 0 && s.[0] = '/' then String.sub s 1 (String.length s - 1) else s in
      "--" ^ String.map (fun c -> if c = '/' || c = ':' || c = '\\' then '-' else c) s' ^ "--" in
    let d_res = run_json [ "harness"; "desk"; "derive"; "q1"; "na"; "R1" ] in
    let d_path = d_res |> member "path" |> to_string in
    let suffix = "/runs/q1/na/R1" in
    let central_bucket = String.sub d_path 0 (String.length d_path - String.length suffix) in
    let repo_key = Filename.basename central_bucket in
    let leg_home = Filename.concat home (".bp3/desks/" ^ repo_key) in
    let projects = Filename.concat home ".claude/projects" in
    let pisess = Filename.concat home ".pi/agent/sessions" in
    let slug_c = tr_cl repo and cent_c = tr_cl central_bucket and legh_c = tr_cl leg_home in
    let other_c = tr_cl (Filename.concat desks "other-deadbeef") in
    List.iter mkdir_p_m [
      Filename.concat projects slug_c;
      Filename.concat projects (cent_c ^ "-quests-q1");
      Filename.concat projects (cent_c ^ "-runs-q1-na-r1");
      Filename.concat projects (legh_c ^ "-quests-q1");
      Filename.concat projects (slug_c ^ "--bp3-worktrees-q1");
      Filename.concat projects (slug_c ^ "-sibling");
      Filename.concat projects (other_c ^ "-quests-q1");
    ];
    let strip_tail s = String.sub s 0 (String.length s - 2) in
    let slug_p = tr_pi repo and cent_p = tr_pi central_bucket and legh_p = tr_pi leg_home in
    let other_p = tr_pi (Filename.concat desks "other-deadbeef") in
    List.iter mkdir_p_m [
      Filename.concat pisess slug_p;
      Filename.concat pisess (strip_tail cent_p ^ "-quests-q1--");
      Filename.concat pisess (strip_tail legh_p ^ "-quests-q1--");
      Filename.concat pisess (strip_tail slug_p ^ "-.bp3-worktrees-q1--");
      Filename.concat pisess (strip_tail slug_p ^ "-sibling--");
      Filename.concat pisess (strip_tail other_p ^ "-quests-q1--");
    ];
    let d_out = run_json [ "q"; "q1"; "metrics"; "scrape"; "--agy-dir"; empty ] in
    let cl_dirs = d_out |> member "dirs" |> to_list |> List.map to_string in
    let pi_dirs = d_out |> member "pi_dirs" |> to_list |> List.map to_string in
    assert_equal 5 (List.length cl_dirs);
    assert_bool "sibling excluded from claude dirs" (List.for_all (fun d -> not (Tx.contains d "sibling") && not (Tx.contains d "other-deadbeef")) cl_dirs);
    assert_equal 4 (List.length pi_dirs);
    assert_bool "sibling excluded from pi dirs" (List.for_all (fun d -> not (Tx.contains d "sibling") && not (Tx.contains d "other-deadbeef")) pi_dirs))

let case_cli_metrics_pi_agy_roles_stalls_and_partial _ =
  with_metrics_cli_env (fun ~base ~repo ~home:_ ~desks:_ ~empty ~db:_ ~run:_ ~run_json ~exec_sql ~metric_count ~seed_handoff ~seed_grade ->
    let open Yojson.Safe.Util in
    let write_pi dir id prompt sec total =
      write_file_m (Filename.concat dir (sec ^ "_" ^ id ^ ".jsonl")) (String.concat "\n" [
        Printf.sprintf {|{"type":"session","version":3,"id":"%s","timestamp":"%s.050Z","cwd":"/r"}|} id sec;
        Yojson.Safe.to_string (`Assoc [
          ("type", `String "message"); ("id", `String "u1"); ("parentId", `Null);
          ("timestamp", `String (sec ^ ".100Z"));
          ("message", `Assoc [ ("role", `String "user"); ("content", `String prompt) ]);
        ]);
        Printf.sprintf {|{"type":"message","id":"a1","parentId":"u1","timestamp":"%s.200Z","message":{"role":"assistant","model":"gpt-6.1-sol","provider":"openai","content":[{"type":"toolCall","id":"c1","name":"bash","arguments":{"command":"make check-full"}}],"usage":{"input":100,"output":10,"cacheRead":0,"cacheWrite":0,"totalTokens":110}}}|} sec;
        Printf.sprintf {|{"type":"message","id":"r1","parentId":"a1","timestamp":"%s.500Z","message":{"role":"toolResult","toolCallId":"c1","toolName":"bash","content":[],"isError":false}}|} sec;
        Printf.sprintf {|{"type":"message","id":"a2","parentId":"r1","timestamp":"%s.800Z","message":{"role":"assistant","model":"gpt-6.1-sol","provider":"openai","content":[{"type":"text","text":"VERDICT: ship"}],"usage":{"input":120,"output":5,"cacheRead":40,"cacheWrite":0,"totalTokens":%d}}}|} sec total;
      ] ^ "\n") in
    (* q3: pi grader join, Claude+Pi ambiguity, bad total, line-1 preference, lone below line 1 *)
    let pi3 = Filename.concat base "pi3" and cl3 = Filename.concat base "cl3" in
    mkdir_p_m pi3; mkdir_p_m cl3;
    ignore (run_json [ "q"; "c"; "q3" ]);
    let shas = [ ("pa", "1111111111111111111111111111111111111111");
                 ("pb", "2222222222222222222222222222222222222222");
                 ("pc", "3333333333333333333333333333333333333333");
                 ("pd", "4444444444444444444444444444444444444444");
                 ("pe", "5555555555555555555555555555555555555555") ] in
    List.iter (fun (nd, sha) ->
      ignore (run_json [ "q"; "q3"; "c"; nd ]);
      seed_handoff ~ts:"2026-11-23T10:00:00Z" ~quest:"q3" ~node:nd ~sha;
      seed_grade ~ts:"2026-11-23T10:01:00Z" ~quest:"q3" ~node:nd ()) shas;
    write_pi pi3 "grade-pa-1" "Grade pa at 1111111." "2026-11-23T10:00:30" 165;
    write_pi pi3 "grade-pb-1" "Grade pb at 2222222." "2026-11-23T10:00:30" 165;
    write_file_m (Filename.concat cl3 "s7/subagents/agent-b1.jsonl")
      {|{"type":"user","timestamp":"2026-11-23T10:00:30.100Z","sessionId":"s7","agentId":"b1","message":{"role":"user","content":"Grade pb at 2222222."}}
{"type":"assistant","timestamp":"2026-11-23T10:00:30.200Z","message":{"id":"m1","model":"claude-opus-5-5","content":[],"usage":{"input_tokens":2,"output_tokens":10,"cache_read_input_tokens":0,"cache_creation_input_tokens":500}}}
|};
    write_pi pi3 "grade-pc-1" "Grade pc at 3333333." "2026-11-23T10:00:30" 166;
    write_pi pi3 "grade-pd-1" "Grade pd at 4444444." "2026-11-23T10:00:30" 165;
    write_pi pi3 "grade-px-1" "Grade px at 9999999 in quest q3, cycle 2.\nOther nodes' commits: 4444444 (pd)." "2026-11-23T10:00:30" 165;
    write_pi pi3 "grade-pe-1" "You are a fresh grader.\nGrade pe at 5555555." "2026-11-23T10:00:30" 165;
    let r3 = run_json ~want_rc:1 [ "q"; "q3"; "metrics"; "scrape"; "--claude-dir"; cl3; "--pi-dir"; pi3; "--agy-dir"; empty ] in
    assert_equal 1 (r3 |> member "nodes" |> member "pa" |> member "self_checked" |> to_int);
    assert_equal 1 (r3 |> member "nodes" |> member "pb" |> member "ambiguous" |> to_int);
    assert_equal 1 (r3 |> member "nodes" |> member "pc" |> member "mismatched" |> to_int);
    assert_equal 1 (r3 |> member "nodes" |> member "pd" |> member "self_checked" |> to_int);
    assert_equal 1 (r3 |> member "nodes" |> member "pe" |> member "self_checked" |> to_int);
    (* q5 (agy.1): transcript_full.jsonl fallback + tool_errors=1 + turns=2 *)
    let agy5 = Filename.concat base "agy5" in
    ignore (run_json [ "q"; "c"; "q5" ]);
    ignore (run_json [ "q"; "q5"; "c"; "aa" ]);
    exec_sql "UPDATE ledger_events SET ts='2026-11-23T10:00:00Z' WHERE quest='q5' AND edge='create';";
    seed_handoff ~ts:"2026-11-23T10:01:00Z" ~quest:"q5" ~node:"aa" ~sha:"5555555555555555555555555555555555555555";
    seed_grade ~ts:"2026-11-23T10:02:00Z" ~quest:"q5" ~node:"aa" ();
    write_file_m (Filename.concat agy5 "conv-auth/.system_generated/logs/transcript.jsonl") (String.concat "\n" [
      {|{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-23T10:00:10Z","content":"implement aa"}|};
      {|{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T10:00:20Z","model":"gemini-4-neon-medium","input_tokens":800,"cache_read_tokens":100,"output_tokens":40,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\"./bin/bp3 q q5 n aa e handoff --commit 5555555 --reason work\""}}]}|};
      {|{"step_index":2,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"2026-11-23T10:00:30Z","content":"{\"ok\":true,\"state\":\"handed_off\"}"}|};
    ] ^ "\n");
    write_file_m (Filename.concat agy5 "conv-grade/.system_generated/logs/transcript.jsonl") (String.concat "\n" [
      {|{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-11-23T10:01:10Z","content":"truncated","truncated_fields":["content"]}|};
      {|{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T10:01:20Z","model":"gemini-4-neon-medium","input_tokens":500,"cache_read_tokens":50,"output_tokens":30,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\"make check-full\""}}]}|};
      {|{"step_index":2,"source":"TOOL","type":"GENERIC","status":"ERROR","created_at":"2026-11-23T10:01:30Z","content":"exit 1"}|};
      {|{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T10:01:40Z","model":"gemini-4-neon-medium","input_tokens":600,"cache_read_tokens":100,"output_tokens":20,"tool_calls":[]}|};
    ] ^ "\n");
    write_file_m (Filename.concat agy5 "conv-grade/.system_generated/logs/transcript_full.jsonl")
      {|{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-11-23T10:01:10Z","content":"<SYSTEM_MESSAGE>\n[Message] timestamp=2026-11-23T10:01:10Z sender=p priority=HIGH content=Grade aa at 5555555.\n</SYSTEM_MESSAGE>"}
|};
    let r5 = run_json [ "q"; "q5"; "metrics"; "scrape"; "--claude-dir"; empty; "--pi-dir"; empty; "--agy-dir"; agy5 ] in
    assert_equal 23 (r5 |> member "nodes" |> member "aa" |> member "written" |> to_int);
    let v5 = run_json [ "q"; "q5"; "metrics"; "r" ] in
    let g5 = v5 |> member "nodes" |> member "aa" |> member "cycles" |> member "1" |> member "grade" in
    assert_equal 1 (g5 |> member "tool_errors" |> to_int);
    assert_equal 2 (g5 |> member "turns" |> to_int);
    (* q6 (roles.1): 3 parallel roles vs same-role ambiguity *)
    let agy6 = Filename.concat base "agy6" in
    ignore (run_json [ "q"; "c"; "q6" ]);
    ignore (run_json [ "q"; "q6"; "c"; "mr" ]);
    ignore (run_json [ "q"; "q6"; "c"; "mrdup" ]);
    seed_handoff ~ts:"2026-11-23T10:00:00Z" ~quest:"q6" ~node:"mr" ~sha:"6666666666666666666666666666666666666666";
    seed_grade ~ts:"2026-11-23T10:01:00Z" ~quest:"q6" ~node:"mr" ();
    seed_handoff ~ts:"2026-11-23T10:02:00Z" ~quest:"q6" ~node:"mrdup" ~sha:"7777777777777777777777777777777777777777";
    seed_grade ~ts:"2026-11-23T10:03:00Z" ~quest:"q6" ~node:"mrdup" ();
    let mk_ag dir role nd sha sec ms_end tin cr tout =
      write_file_m (Filename.concat agy6 (dir ^ "/.system_generated/logs/transcript.jsonl")) (String.concat "\n" [
        Printf.sprintf {|{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"%s.000Z","content":"Grade %s [%s] at %s in quest q6, cycle 1."}|} sec nd role sha;
        Printf.sprintf {|{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"%s.%03dZ","model":"gemini-4-neon-high","input_tokens":%d,"cache_read_tokens":%d,"output_tokens":%d,"tool_calls":[]}|} sec ms_end tin cr tout;
      ] ^ "\n") in
    mk_ag "c-corr" "correctness" "mr" "6666666" "2026-11-23T10:00:10" 400 500 100 30;
    mk_ag "c-craft" "craft" "mr" "6666666" "2026-11-23T10:00:10" 800 700 200 40;
    mk_ag "c-rc" "red-chair" "mr" "6666666" "2026-11-23T10:00:10" 200 300 50 20;
    mk_ag "c-d1" "craft" "mrdup" "7777777" "2026-11-23T10:02:10" 200 100 0 10;
    mk_ag "c-d2" "craft" "mrdup" "7777777" "2026-11-23T10:02:10" 200 100 0 10;
    let r6 = run_json [ "q"; "q6"; "metrics"; "scrape"; "--claude-dir"; empty; "--pi-dir"; empty; "--agy-dir"; agy6 ] in
    assert_equal 1 (r6 |> member "nodes" |> member "mr" |> member "self_checked" |> to_int);
    assert_equal 1 (r6 |> member "nodes" |> member "mrdup" |> member "ambiguous" |> to_int);
    let v6 = run_json [ "q"; "q6"; "metrics"; "r" ] in
    let g6 = v6 |> member "nodes" |> member "mr" |> member "cycles" |> member "1" |> member "grade" in
    assert_equal 1500 (g6 |> member "tokens_in" |> to_int);
    assert_equal 90 (g6 |> member "tokens_out" |> to_int);
    assert_equal 3 (g6 |> member "roles" |> to_int);
    (* q7: stalled grader wall_s=2230 active_s=182 tool_s=123 *)
    let agy7 = Filename.concat base "agy7" in
    ignore (run_json [ "q"; "c"; "q7" ]);
    ignore (run_json [ "q"; "q7"; "c"; "st" ]);
    exec_sql "UPDATE ledger_events SET ts='2026-11-29T02:00:00Z' WHERE quest='q7' AND edge='create';";
    seed_handoff ~ts:"2026-11-29T02:03:00Z" ~quest:"q7" ~node:"st" ~sha:"8888888888888888888888888888888888888888";
    seed_grade ~ts:"2026-11-29T02:41:00Z" ~quest:"q7" ~node:"st" ();
    write_file_m (Filename.concat agy7 "c-stall/.system_generated/logs/transcript.jsonl") (String.concat "\n" [
      {|{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-11-29T02:03:20Z","content":"Grade st at 8888888 in quest q7, cycle 1."}|};
      {|{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-29T02:03:50Z","model":"gemini-4-flash","input_tokens":100,"cache_read_tokens":0,"output_tokens":10,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\"make check-full\""}}]}|};
      {|{"step_index":2,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"2026-11-29T02:05:30Z","content":"ok"}|};
      {|{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-29T02:05:44Z","model":"gemini-4-flash","input_tokens":100,"cache_read_tokens":0,"output_tokens":10,"tool_calls":[]}|};
      {|{"step_index":4,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-29T02:39:52Z","model":"gemini-4-flash","input_tokens":100,"cache_read_tokens":0,"output_tokens":10,"tool_calls":[{"name":"run_command","args":{"CommandLine":"\"git status\""}}]}|};
      {|{"step_index":5,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"2026-11-29T02:40:15Z","content":"ok"}|};
      {|{"step_index":6,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-29T02:40:30Z","model":"gemini-4-flash","input_tokens":100,"cache_read_tokens":0,"output_tokens":10,"tool_calls":[]}|};
    ] ^ "\n");
    ignore (run_json [ "q"; "q7"; "metrics"; "scrape"; "--claude-dir"; empty; "--pi-dir"; empty; "--agy-dir"; agy7 ]);
    let v7 = run_json [ "q"; "q7"; "metrics"; "r" ] in
    let g7 = v7 |> member "nodes" |> member "st" |> member "cycles" |> member "1" |> member "grade" in
    assert_equal 2230. (g7 |> member "wall_s" |> to_number);
    assert_equal 182. (g7 |> member "active_s" |> to_number);
    assert_equal 123. (g7 |> member "tool_s" |> to_number);
    (* q8 (#43): unreadable dirs emit 2 W_TRANSCRIPT_UNREADABLE; ENOENT silent *)
    ignore (run_json [ "q"; "c"; "q8" ]);
    ignore (run_json [ "q"; "q8"; "c"; "n0" ]);
    let u_agy = Filename.concat base "u-agy" and u_pi = Filename.concat base "u-pi" in
    mkdir_p_m u_agy; mkdir_p_m u_pi;
    Unix.chmod u_agy 0o000; Unix.chmod u_pi 0o000;
    Fun.protect ~finally:(fun () ->
      (try Unix.chmod u_agy 0o700 with Unix.Unix_error _ -> ());
      (try Unix.chmod u_pi 0o700 with Unix.Unix_error _ -> ())) (fun () ->
      let r8 = run_json [ "q"; "q8"; "metrics"; "scrape"; "--claude-dir"; empty; "--pi-dir"; u_pi; "--agy-dir"; u_agy ] in
      assert_equal 2 (List.length (r8 |> member "warnings" |> to_list)));
    let r8b = run_json [ "q"; "q8"; "metrics"; "scrape"; "--claude-dir"; empty; "--pi-dir"; Filename.concat base "no-pi"; "--agy-dir"; Filename.concat base "no-agy" ] in
    assert_equal `Null (r8b |> member "warnings");
    (* q9 (#99): partial specialist recovery + upgrade dedupe + 3rd rescrape idempotent *)
    let agy9 = Filename.concat base "agy9" in
    write_file_m (Filename.concat repo "docs/quests/q9/quest.json")
      {|{"version":1,"quest":"q9","status":"proposed","title":"Q9","tldr":"t","bump":"patch","chapters":{"nodes":[{"id":"npart","title":"npart","lane":"standard","intent":"p","output":"p","acceptance":{"objective":"p","prove_by":["make check"],"done_when":"ok"}},{"id":"namb","title":"namb","lane":"standard","intent":"a","output":"a","acceptance":{"objective":"a","prove_by":["make check"],"done_when":"ok"}},{"id":"nomit","title":"nomit","intent":"o","output":"o","acceptance":{"objective":"o","prove_by":["make check"],"done_when":"ok"}}]}}|} ;
    ignore (run_json [ "q"; "c"; "q9" ]);
    List.iter (fun (nd, sha) ->
      ignore (run_json [ "q"; "q9"; "c"; nd ]);
      seed_handoff ~ts:"2026-11-23T10:00:00Z" ~quest:"q9" ~node:nd ~sha;
      seed_grade ~ts:"2026-11-23T10:01:00Z" ~quest:"q9" ~node:nd ())
      [ ("npart", "1111111111111111111111111111111111111111");
        ("namb", "2222222222222222222222222222222222222222");
        ("nomit", "3333333333333333333333333333333333333333") ];
    let mk_a9 dir content tin tout =
      write_file_m (Filename.concat agy9 (dir ^ "/.system_generated/logs/transcript.jsonl")) (String.concat "\n" [
        Yojson.Safe.to_string (`Assoc [ ("step_index", `Int 0); ("source", `String "SYSTEM"); ("type", `String "SYSTEM_MESSAGE"); ("status", `String "DONE"); ("created_at", `String "2026-11-23T10:00:10.000Z"); ("content", `String content) ]);
        Printf.sprintf {|{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T10:00:10.300Z","model":"gemini-4-flash","input_tokens":%d,"cache_read_tokens":0,"output_tokens":%d,"tool_calls":[]}|} tin tout;
      ] ^ "\n") in
    mk_a9 "c-part-corr" "Grade npart [correctness] at 1111111 in quest q9, cycle 1." 300 20;
    mk_a9 "c-amb-corr" "Grade namb [correctness] at 2222222 in quest q9, cycle 1." 250 15;
    mk_a9 "c-amb-cr1" "Grade namb [craft] at 2222222 in quest q9, cycle 1." 100 10;
    mk_a9 "c-amb-cr2" "Grade namb [craft] at 2222222 in quest q9, cycle 1." 100 10;
    mk_a9 "c-omit-corr" "Grade nomit [correctness] at 3333333 in quest q9, cycle 1." 150 10;
    let r9 = run_json [ "q"; "q9"; "metrics"; "scrape"; "--claude-dir"; empty; "--pi-dir"; empty; "--agy-dir"; agy9 ] in
    assert_equal "unmeasured" (r9 |> member "nodes" |> member "npart" |> member "role_joins" |> index 0 |> member "status" |> to_string);
    assert_equal "ambiguous" (r9 |> member "nodes" |> member "namb" |> member "role_joins" |> index 0 |> member "status" |> to_string);
    assert_equal `Null (r9 |> member "nodes" |> member "nomit" |> member "role_joins");
    mk_a9 "c-part-craft" "Static craft pass:\nRead /tmp/briefs/brief-npart-c1-craft.md for npart at 1111111 in quest q9." 200 30;
    let r9b = run_json [ "q"; "q9"; "metrics"; "scrape"; "--claude-dir"; empty; "--pi-dir"; empty; "--agy-dir"; agy9 ] in
    assert_equal `Null (r9b |> member "nodes" |> member "npart" |> member "role_joins");
    assert_equal 14 (metric_count "q9" "npart");
    let v9 = run_json [ "q"; "q9"; "metrics"; "r" ] in
    assert_equal 500 (v9 |> member "nodes" |> member "npart" |> member "cycles" |> member "1" |> member "grade" |> member "tokens_in" |> to_int);
    assert_equal 2 (v9 |> member "nodes" |> member "npart" |> member "cycles" |> member "1" |> member "grade" |> member "roles" |> to_int);
    let r9c = run_json [ "q"; "q9"; "metrics"; "scrape"; "--claude-dir"; empty; "--pi-dir"; empty; "--agy-dir"; agy9 ] in
    assert_equal 0 (r9c |> member "nodes" |> member "npart" |> member "written" |> to_int);
    assert_equal 14 (r9c |> member "nodes" |> member "npart" |> member "skipped" |> to_int);
    (* q11 (#108 & #113): mechanical_delta c2 roster + partial 1/2 coverage *)
    let pi11 = Filename.concat base "pi11" in
    write_file_m (Filename.concat repo "docs/quests/q11/quest.json")
      {|{"version":1,"quest":"q11","status":"proposed","title":"Q11","tldr":"t","bump":"patch","chapters":{"nodes":[{"id":"nm","title":"nm","lane":"standard","intent":"m","output":"m.txt","acceptance":{"objective":"o","prove_by":["make check"],"done_when":"ok"}},{"id":"np","title":"np","lane":"standard","intent":"p","output":"p.txt","acceptance":{"objective":"o","prove_by":["make check"],"done_when":"ok"}},{"id":"n0","title":"n0","lane":"standard","intent":"z","output":"z.txt","acceptance":{"objective":"o","prove_by":["make check"],"done_when":"ok"}}]}}|} ;
    ignore (run_json [ "q"; "c"; "q11" ]);
    List.iter (fun nd -> ignore (run_json [ "q"; "q11"; "c"; nd ])) [ "nm"; "np"; "n0" ];
    seed_handoff ~ts:"2026-11-23T10:00:00Z" ~quest:"q11" ~node:"nm" ~sha:"1111111111111111111111111111111111111111";
    seed_grade ~ts:"2026-11-23T10:01:00Z" ~quest:"q11" ~node:"nm" ~verdict:"needs_fix" ~mechanical:true ();
    seed_handoff ~ts:"2026-11-23T10:02:00Z" ~quest:"q11" ~node:"nm" ~sha:"2222222222222222222222222222222222222222";
    seed_grade ~ts:"2026-11-23T10:03:00Z" ~quest:"q11" ~node:"nm" ();
    seed_handoff ~ts:"2026-11-23T10:00:00Z" ~quest:"q11" ~node:"np" ~sha:"3333333333333333333333333333333333333333";
    seed_grade ~ts:"2026-11-23T10:01:00Z" ~quest:"q11" ~node:"np" ();
    seed_handoff ~ts:"2026-11-23T10:00:00Z" ~quest:"q11" ~node:"n0" ~sha:"4444444444444444444444444444444444444444";
    seed_grade ~ts:"2026-11-23T10:01:00Z" ~quest:"q11" ~node:"n0" ();
    write_pi pi11 "g-nm-c1-corr" "Grade nm [correctness] at 1111111 in quest q11, cycle 1." "2026-11-23T10:00:30" 165;
    write_pi pi11 "g-nm-c1-craft" "Grade nm [craft] at 1111111 in quest q11, cycle 1." "2026-11-23T10:00:30" 165;
    write_pi pi11 "g-nm-c2-corr" "Grade nm [correctness] at 2222222 in quest q11, cycle 2." "2026-11-23T10:02:30" 165;
    write_pi pi11 "g-np-c1-corr" "Grade np [correctness] at 3333333 in quest q11, cycle 1." "2026-11-23T10:00:30" 165;
    let r11 = run_json [ "q"; "q11"; "metrics"; "scrape"; "--claude-dir"; empty; "--pi-dir"; pi11; "--agy-dir"; empty ] in
    assert_equal 2 (r11 |> member "nodes" |> member "nm" |> member "self_checked" |> to_int);
    assert_equal `Null (r11 |> member "nodes" |> member "nm" |> member "role_joins");
    assert_equal "craft" (r11 |> member "nodes" |> member "np" |> member "role_joins" |> index 0 |> member "role" |> to_string);
    let v11 = run_json [ "q"; "q11"; "metrics"; "r" ] in
    assert_equal 1 (v11 |> member "rollup" |> member "partial_grades" |> to_int);
    assert_equal (`Bool true) (v11 |> member "nodes" |> member "nm" |> member "cycles" |> member "2" |> member "coverage" |> member "complete");
    assert_equal `Null (v11 |> member "nodes" |> member "np" |> member "cycles" |> member "1" |> member "grade" |> member "role.correctness");
    assert_equal (`Bool false) (v11 |> member "nodes" |> member "n0" |> member "cycles" |> member "1" |> member "coverage" |> member "complete"))

let case_prepared_brief_digest_and_consumed_child_narrowing _ =
  let sha = "abcdef1234567890abcdef1234567890abcdef12" in
  let edge ts e c =
    { Metrics.e_ts = at ts; e_edge = e; e_cycle = 1; e_commit = c; e_to = "";
      e_decider = ""; e_mechanical = false; e_session_id = None; e_skip_verify = None } in
  let edges = [ edge "10:00:00" "handoff" (Some sha); edge "10:10:00" "grade" None ] in
  let bi : Brief.inputs = {
    quest = "q1"; node = "n1"; cycle = 1; commit = sha;
    quest_json = None; context_json = None; docs = [];
    prev = None; resume_baseline = None; others = []; skip_verify = None;
    gate = Some "make check-full"; has_receipt = false; has_red_first = false;
    lifecycle = None; lifecycle_note = None; blast_radius = None;
  } in
  let prep_d1 = "11111111111111111111111111111111" in
  let prep_d2 = "22222222222222222222222222222222" in
  let craft_d2 = "33333333333333333333333333333333" in
  let ledger_text =
    String.concat "\n" [
      Printf.sprintf
        {|{"edge":"prepare_grade","cycle":1,"binding":{"cycle":1,"attempt":1,"roles":[{"role":"correctness","brief_digest":%S}]}}|}
        prep_d1;
      Printf.sprintf
        {|{"edge":"grade","cycle":1,"evidence":{"binding":{"cycle":1,"attempt":2,"roles":[{"role":"correctness","brief_digest":%S},{"role":"craft","brief_digest":%S}]},"results":[{"child_id":"child-corr-a2","answer":{"role":"correctness"}},{"child_id":"child-craft-a2","answer":{"role":"craft"}}]}}|}
        prep_d2 craft_d2;
    ] in
  let prepared = Metrics_io.prepared_evidence_of_text ledger_text in
  let mk_stub ~role ~attempt ~digest =
    Printf.sprintf
      "Grade n1 [%s] at abcdef1 (full SHA %s) in quest q1, cycle 1.\nBrief file: /tmp/briefs/q1/n1/c1-a%d-%s.md | Desk: /tmp/d%d | Digest: %s\nRead the brief file verbatim.\n"
      role sha attempt role attempt digest in
  let u_ok = `Assoc [ ("input", `Int 10); ("output", `Int 5); ("cacheRead", `Int 0);
                      ("cacheWrite", `Int 0); ("totalTokens", `Int 15) ] in
  let mk_pi ~sid ~prompt ~ts0 ~ts1 =
    let hdr = jline [ ("type", `String "session"); ("version", `Int 3); ("id", `String sid);
                      ("timestamp", `String (at ts0)); ("cwd", `String "/tmp/d") ] in
    let usr = jline [ ("type", `String "message"); ("id", `String "u1"); ("timestamp", `String (at ts0));
                      ("message", `Assoc [ ("role", `String "user"); ("content", `String prompt) ]) ] in
    let ast = jline [ ("type", `String "message"); ("id", `String "a1"); ("timestamp", `String (at ts1));
                      ("message", `Assoc [ ("role", `String "assistant"); ("model", `String "gemini-4-flash");
                                           ("content", `List [ `Assoc [ ("type", `String "text"); ("text", `String "VERDICT: ship") ] ]);
                                           ("stopReason", `String "stop"); ("usage", u_ok) ]) ] in
    Metrics_io.Pi ("/tmp/" ^ sid ^ ".jsonl", Pi_tx.parse (Gen.text [ hdr; usr; ast ])) in
  (* Superseded a1 + consumed a2 -> narrows to consumed child_id and verifies against recorded prepared digests *)
  let g_corr_a1 = mk_pi ~sid:"child-corr-a1" ~prompt:(mk_stub ~role:"correctness" ~attempt:1 ~digest:prep_d1) ~ts0:"10:00:10" ~ts1:"10:00:30" in
  let g_corr_a2 = mk_pi ~sid:"child-corr-a2" ~prompt:(mk_stub ~role:"correctness" ~attempt:2 ~digest:prep_d2) ~ts0:"10:01:00" ~ts1:"10:01:30" in
  let g_craft_a2 = mk_pi ~sid:"child-craft-a2" ~prompt:(mk_stub ~role:"craft" ~attempt:2 ~digest:craft_d2) ~ts0:"10:01:00" ~ts1:"10:01:20" in
  let samples, _, tally =
    Metrics_io.grade_pass_with ~expected_roles:[ "correctness"; "craft" ] ~prepared
      ~brief_inputs:(fun _ -> bi) "q1" "n1" edges (lazy [ g_corr_a1; g_corr_a2; g_craft_a2 ]) in
  assert_equal ~printer:string_of_int 1 tally.self_checked;
  assert_equal ~printer:string_of_int 0 tally.ambiguous;
  assert_equal ~printer:string_of_int 0 tally.mismatched;
  assert_equal ~printer:string_of_int 2 tally.brief_verbatim;
  assert_equal ~printer:string_of_int 0 tally.brief_edited;
  assert_bool "writes grade samples" (List.length samples > 0);
  (* Tampered digest on prepared attempt still fails with recorded_prepared_brief source *)
  let g_bad = mk_pi ~sid:"child-corr-a2" ~prompt:(mk_stub ~role:"correctness" ~attempt:2 ~digest:"deadbeefdeadbeefdeadbeefdeadbeef") ~ts0:"10:01:00" ~ts1:"10:01:30" in
  let _, _, tally_bad =
    Metrics_io.grade_pass_with ~expected_roles:[ "correctness" ] ~prepared
      ~brief_inputs:(fun _ -> bi) "q1" "n1" edges (lazy [ g_bad ]) in
  assert_equal ~printer:string_of_int 1 tally_bad.mismatched;
  let rj = List.hd tally_bad.role_joins in
  assert_equal (Some "digest_mismatch") rj.rj_reason;
  assert_equal (Some prep_d2) rj.rj_expected_digest;
  assert_equal (Some "recorded_prepared_brief(cycle=1,attempt=2,role=correctness)") rj.rj_expected_digest_source

let () =
  run_test_tt_main
    ("metrics" >::: [
       "case_cli_metrics_claude_guard_usage_and_default_dirs" >:: case_cli_metrics_claude_guard_usage_and_default_dirs;
       "case_cli_metrics_pi_agy_roles_stalls_and_partial" >:: case_cli_metrics_pi_agy_roles_stalls_and_partial;
       "case_mismatch_reasons_delayed_wait_and_empty_verdict_retry" >:: case_mismatch_reasons_delayed_wait_and_empty_verdict_retry;
       "case_ticket_163_transport_retry_claimants_and_digest_sources" >:: case_ticket_163_transport_retry_claimants_and_digest_sources;
       "case_prepared_brief_digest_and_consumed_child_narrowing" >:: case_prepared_brief_digest_and_consumed_child_narrowing;
       "case_grade_pass_cycle_roster_and_node_view_coverage" >:: case_grade_pass_cycle_roster_and_node_view_coverage;
       "case_expected_lane_cycle_coverage_and_plan_grade_upsert_backfill" >:: case_expected_lane_cycle_coverage_and_plan_grade_upsert_backfill;
       "case_metrics_io_unreadable_transcript_dirs_return_empty" >:: case_metrics_io_unreadable_transcript_dirs_return_empty;
       "case_registry_names_each_metric_once_with_a_known_owner" >:: case_registry_names_each_metric_once_with_a_known_owner;
       "case_validate_refuses_each_bad_sample_with_its_code" >:: case_validate_refuses_each_bad_sample_with_its_code;
       "case_dedupe_writes_a_repeated_sample_once" >:: case_dedupe_writes_a_repeated_sample_once;
       "case_grade_spans_take_the_cycle_from_the_handoff_not_the_grade_line" >:: case_grade_spans_take_the_cycle_from_the_handoff_not_the_grade_line;
       "case_parse_counts_each_message_once_and_keeps_its_last_snapshot" >:: case_parse_counts_each_message_once_and_keeps_its_last_snapshot;
       "case_cost_sums_fields_separately_and_ignores_synthetic_models" >:: case_cost_sums_fields_separately_and_ignores_synthetic_models;
       "case_seconds_reads_milliseconds_and_whole_seconds" >:: case_seconds_reads_milliseconds_and_whole_seconds;
       "case_a_grade_transcript_names_its_node_and_commit_inside_the_window" >:: case_a_grade_transcript_names_its_node_and_commit_inside_the_window;
       "case_meta_names_the_parent_tool_call" >:: case_meta_names_the_parent_tool_call;
       "case_tally_buckets_add_up_to_the_grades" >:: case_tally_buckets_add_up_to_the_grades;
       "case_reports_come_from_enqueue_lines_and_the_last_one_wins" >:: case_reports_come_from_enqueue_lines_and_the_last_one_wins;
       "case_a_resumed_agents_later_report_wins_under_its_task_id" >:: case_a_resumed_agents_later_report_wins_under_its_task_id;
       "case_author_spans_start_at_the_previous_quest_edge_but_never_a_resume" >:: case_author_spans_start_at_the_previous_quest_edge_but_never_a_resume;
       "case_parse_session_keeps_the_main_thread_and_handoff_results" >:: case_parse_session_keeps_the_main_thread_and_handoff_results;
       "case_casts_handoff_by_the_result_commit_or_a_command_prefix_inside_the_window" >:: case_casts_handoff_by_the_result_commit_or_a_command_prefix_inside_the_window;
       "case_a_line_without_a_message_never_stops_the_reader" >:: case_a_line_without_a_message_never_stops_the_reader;
       "case_cycle_timing_splits_todo_and_handed_off" >:: case_cycle_timing_splits_todo_and_handed_off;
       "case_blocked_dwell_subtracted_from_author_wall_s" >:: case_blocked_dwell_subtracted_from_author_wall_s;
       "case_rollup_reports_median_grade_wall_and_spend" >:: case_rollup_reports_median_grade_wall_and_spend;
       QCheck_ounit.to_ounit2_test law_cycle_dwell_sums_to_the_rollup_dwell;
       QCheck_ounit.to_ounit2_test law_rollup_ignores_sample_order;
       QCheck_ounit.to_ounit2_test law_node_spend_adds_up_to_the_quest;
       QCheck_ounit.to_ounit2_test law_a_rescrape_changes_no_rollup;
       "case_assign_counts_each_message_once_and_never_a_subagents" >:: case_assign_counts_each_message_once_and_never_a_subagents;
       "case_a_usage_less_line_fails_the_first_window_that_holds_it" >:: case_a_usage_less_line_fails_the_first_window_that_holds_it;
       QCheck_ounit.to_ounit2_test law_each_usage_less_line_fails_at_most_one_window;
       "case_a_usage_line_missing_a_count_is_skipped_and_fails_the_check" >:: case_a_usage_line_missing_a_count_is_skipped_and_fails_the_check;
       "case_agrees_allows_a_small_context_undercount_and_nothing_else" >:: case_agrees_allows_a_small_context_undercount_and_nothing_else;
       "case_parse_until_cuts_the_transcript_at_the_report" >:: case_parse_until_cuts_the_transcript_at_the_report;
       "case_an_off_shape_model_is_recorded_as_other" >:: case_an_off_shape_model_is_recorded_as_other;
       QCheck_ounit.to_ounit2_test law_appending_any_batch_twice_writes_it_once;
       QCheck_ounit.to_ounit2_test law_sink_text_round_trips;
       "case_author_window_times_follow_the_trace" >:: case_author_window_times_follow_the_trace;
       "case_grade_tool_time_is_the_union_of_paired_calls" >:: case_grade_tool_time_is_the_union_of_paired_calls;
       "case_author_pass_writes_the_window_times" >:: case_author_pass_writes_the_window_times;
       "case_claude_session_tracks_human_user_steps_and_drops_kickoff" >:: case_claude_session_tracks_human_user_steps_and_drops_kickoff;
       "case_claude_clock_skew_post_handoff_user_turn_does_not_leak" >:: case_claude_clock_skew_post_handoff_user_turn_does_not_leak;
       "case_extract_grade_role_and_claimants_by_role" >:: case_extract_grade_role_and_claimants_by_role;
       "case_aggregate_role_costs_sums_spend_and_maxes_concurrency" >:: case_aggregate_role_costs_sums_spend_and_maxes_concurrency;
       "case_grade_pass_multi_role_verbatim_buckets_ambiguity_and_mismatch" >:: case_grade_pass_multi_role_verbatim_buckets_ambiguity_and_mismatch;
       "case_role_first_claimants_brief_fallback_partial_unmeasured_and_rescrape_dedupe" >:: case_role_first_claimants_brief_fallback_partial_unmeasured_and_rescrape_dedupe;
       "case_active_seconds_drops_idle_gaps_and_preserves_long_tool_spans" >:: case_active_seconds_drops_idle_gaps_and_preserves_long_tool_spans;
       "case_grade_active_s_across_claude_pi_and_agy_stalled_and_steady" >:: case_grade_active_s_across_claude_pi_and_agy_stalled_and_steady;
       "case_rollup_reports_grade_active_s_stats" >:: case_rollup_reports_grade_active_s_stats;
       QCheck_ounit.to_ounit2_test law_author_times_are_ordered;
       QCheck_ounit.to_ounit2_test law_grade_active_seconds_bounds_and_tool_preservation;
       QCheck_ounit.to_ounit2_test law_grade_active_seconds_parallel_overlap_and_unpaired_tools;
     ] @ pending_tests)
