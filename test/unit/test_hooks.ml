(* Hook edges (test-pyramid unit.4): run-id parsing, the edge a
   command attempts, presets, refusal codes, lint detection, and the
   registry binding's JSON round trip. Tables of (input, expected),
   one row per case. Not here: load_registry / save_registry and the
   stale sweep inside handle () read and write the registry file (the
   fixture tier, hooks.sh); the stale predicate itself is
   Clock.stale (test_clock.ml). *)
open OUnit2

let table name rows f printer =
  List.iter (fun (input, want) -> assert_equal ~msg:(name ^ ": " ^ input) ~printer want (f input)) rows

let opt = function Some s -> "Some " ^ s | None -> "None"

let case_parse_edge_cycle_reads_the_edge_from_field_2_and_the_cycle_from_the_last_field _ =
  table "parse_edge_cycle" [
    ("20261118T120000Z-handoff-pi-none-c2", ("handoff", 2));
    ("20261118T110640.123a7f3Z-grade-muse-code-opus-c3", ("grade", 3));
    ("20261118T120000Z-verify-pi-m", ("verify", 1));
    ("20261118T120000Z-land-pi-m-cx", ("land", 1));
    ("bare", ("", 1)) ]
    Hooks.parse_edge_cycle (fun (e, c) -> Printf.sprintf "(%s, %d)" e c)

let case_attempted_edge_finds_the_edge_after_the_u_or_update_verb _ =
  table "attempted_edge" [
    ("bp3 q quest1 u node-1 handoff --commit abc", Some "handoff");
    ("BP3_Q_BIN=x ./bin/bp3 q g update n grade --verdict ship", Some "grade");
    ("bp3   q  g  u  n   land", Some "land");
    ("bp3 q g r n", None);
    ("bp3 q g u n", None) ]
    Hooks.attempted_edge opt

let case_extract_preset_reads_a_key_value_up_to_a_space_or_quote _ =
  table "extract_preset" [
    ("BP3_MODEL=opus-5 bp3 q g u n handoff", Some "opus-5");
    ("env 'BP3_MODEL=haiku' x", Some "haiku");
    ("BP3_MODEL=sonnet\tbp3 q", Some "sonnet");
    ("BP3_MODEL= bp3", None);
    ("bp3 q g u n handoff", None) ]
    (fun c -> Hooks.extract_preset c "BP3_MODEL") opt

let case_payload_strings_reads_the_six_output_keys_in_order_and_nothing_else _ =
  let j = Yojson.Safe.from_string {|{"tool_input": "IN", "tool_response": "1", "tool_output": "2", "output": "3",
                                     "response": "4", "result": "5", "error": "6", "other": "X"}|} in
  assert_equal ~printer:(String.concat ",") [ "1"; "2"; "3"; "4"; "5"; "6" ] (Hooks.payload_strings j);
  let nested = Hooks.payload_strings (Yojson.Safe.from_string {|{"output": ["a", {"k": ["b", 7]}], "result": {"x": "c"}}|}) in
  assert_equal ~printer:(String.concat ",") [ "a"; "b"; "c" ] (List.sort compare nested)

let case_refusal_code_finds_an_error_code_anywhere_in_the_tool_output _ =
  let j s = Yojson.Safe.from_string s in
  table "refusal_code" [
    ({|{"tool_response": "{\"ok\":false,\"error\":{\"code\":\"E_DEPTH\"}}"}|}, Some "E_DEPTH");
    ({|{"tool_output": ["noise", {"text": "\"code\" : \"E_LINK_SPENT\""}]}|}, Some "E_LINK_SPENT");
    ({|{"error": "\"code\":\"e_lower\""}|}, None);
    ({|{"result": "\"code\":\"E_lower\""}|}, None);
    ({|{"response": "\"code\":\"EXISTS\""}|}, None);
    ({|{"output": "\"code\":\"E_DIRTY_TREE\""}|}, Some "E_DIRTY_TREE");
    ({|{"tool_input": {"command": "\"code\":\"E_NOT_OUTPUT\""}}|}, None) ]
    (fun s -> Hooks.refusal_code (j s)) opt

let case_command_of_reads_tool_input_command_and_nothing_else _ =
  let j s = Yojson.Safe.from_string s in
  table "command_of" [
    ({|{"tool_input": {"command": "make check"}}|}, "make check");
    ({|{"tool_input": "make check"}|}, "");
    ({|{"command": "make check"}|}, "") ]
    (fun s -> Hooks.command_of (j s)) Fun.id

let case_lint_check_of_names_the_check_a_command_runs _ =
  table "lint_check_of" [
    ("make check", Some "make check");
    ("SDKROOT=x make lint", Some "make lint");
    ("shellcheck bin/bp3", Some "shellcheck");
    ("bash ./test/g.sh", Some "g.sh");
    ("cat test/notes.md", None);
    ("ls", None) ]
    Hooks.lint_check_of opt

let char_binding_of_json_reads_a_pre_rename_graph_key_as_the_quest _ =
  let b = Hooks.binding_of_json "S1" (Yojson.Safe.from_string {|{"graph": "old-q", "node": "n"}|}) in
  assert_equal ~printer:Fun.id "old-q" b.Hooks.quest

let case_binding_to_json_writes_the_registry_keys_the_engine_reads_back _ =
  let b = { Hooks.quest = "q"; node = "n"; run_id = "R"; session_id = "S"; started_ts = "t0"; started_epoch = 1.;
            last_seen_ts = "t1"; last_seen_epoch = 2.; settled = true; unsettled = false; emitted = [ "e" ];
            in_tok = 3; out_tok = 4; cached_tok = 5; reasoning_tok = 6; llm_calls = 7 } in
  let (sid, j) = Hooks.binding_to_json b in
  assert_equal ~printer:Fun.id "S" sid;
  assert_equal ~printer:Fun.id
    {|{"quest":"q","node":"n","run_id":"R","started_ts":"t0","started_epoch":1.0,"last_seen_ts":"t1","last_seen_epoch":2.0,"settled":true,"unsettled":false,"emitted":["e"],"input_tokens":3,"output_tokens":4,"cached_tokens":5,"reasoning_tokens":6,"llm_calls":7}|}
    (Yojson.Safe.to_string j)

let case_binding_of_json_falls_back_to_started_epoch_when_last_seen_is_missing _ =
  let b = Hooks.binding_of_json "S1" (Yojson.Safe.from_string {|{"quest": "q", "started_epoch": 1795000000}|}) in
  assert_equal ~printer:string_of_float 1_795_000_000. b.Hooks.last_seen_epoch

let case_payload_cwd_prefers_cwd_then_workspace_paths_then_fallback _ =
  let j s = Yojson.Safe.from_string s in
  table "payload_cwd" [
    ({|{"cwd": "/repo/a", "workspacePaths": ["/repo/b"]}|}, "/repo/a");
    ({|{"workspacePaths": ["/repo/b", "/repo/c"]}|}, "/repo/b");
    ({|{"cwd": "", "workspacePaths": ["", "/repo/c"]}|}, "/repo/c");
    ({|{"workspacePaths": []}|}, "/fallback");
    ({|{}|}, "/fallback") ]
    (fun s -> Hooks.payload_cwd ~fallback:"/fallback" (j s)) Fun.id

let case_legacy_skills_warning_shape_and_verdict_attachment _ =
  let w = Hooks.legacy_skills_warning [ ".agents/skills/quest/SKILL.md"; ".claude/skills/quest/SKILL.md" ] in
  assert_equal ~printer:Fun.id Names.w_local_skills_legacy (Util.get_str w "code" "");
  let msg = Util.get_str w "message" "" in
  assert_bool "message mentions prune-local" (Util.contains_sub msg "bp3 skills prune-local");
  assert_bool "message mentions count 2" (Util.contains_sub msg "2 legacy");
  (match Yojson.Safe.Util.member "files" w with
   | `List [ `String a; `String b ] ->
       assert_equal ~printer:Fun.id ".agents/skills/quest/SKILL.md" a;
       assert_equal ~printer:Fun.id ".claude/skills/quest/SKILL.md" b
   | _ -> assert_failure "expected 2 files in warning");
  let plain = Hooks.no_write "not a bp3 repo" in
  assert_equal `Null (Yojson.Safe.Util.member "warnings" plain);
  let with_w = Hooks.no_write ~warnings:[ w ] "not a bp3 repo" in
  (match Yojson.Safe.Util.member "warnings" with_w with
   | `List [ _ ] -> ()
   | _ -> assert_failure "expected 1 warning in verdict")

let session_action_printer = function
  | None -> "None"
  | Some Hooks.Session_bind_sole_active_map -> "BindSoleActiveMap"
  | Some (Hooks.Session_clear_quest q) -> "ClearQuest(" ^ q ^ ")"
  | Some (Hooks.Session_clear_map m) -> "ClearMap(" ^ m ^ ")"
  | Some (Hooks.Session_clear_draft d) -> "ClearDraft(" ^ d ^ ")"
  | Some (Hooks.Session_bind { target_kind; quest; map; mode; desk; red_ink_path }) ->
      let o = function Some s -> s | None -> "null" in
      Printf.sprintf "Bind(%s,q=%s,m=%s,%s,desk=%s,rp=%s)"
        target_kind (o quest) (o map) mode (o desk) (o red_ink_path)

let case_extract_session_action_matches_explicit_quest_commands_and_red_ink_edits _ =
  let qbind ?map q =
    Some (Hooks.Session_bind {
      target_kind = "quest"; quest = Some q; map; mode = "induct";
      desk = None; red_ink_path = None;
    }) in
  let mbind ?desk m =
    Some (Hooks.Session_bind {
      target_kind = "map"; quest = None; map = Some m; mode = "map";
      desk; red_ink_path = None;
    }) in
  let qred ?desk q rp =
    Some (Hooks.Session_bind {
      target_kind = "quest"; quest = Some q; map = None; mode = "red-ink";
      desk; red_ink_path = Some rp;
    }) in
  let mred ?desk m rp =
    Some (Hooks.Session_bind {
      target_kind = "map"; quest = None; map = Some m; mode = "red-ink";
      desk; red_ink_path = Some rp;
    }) in
  let cases = [
    ("bp3 harness desk prepare --quest q1", "", qbind "q1");
    ("bp3 harness d prepare --quest q1 --base map/demo", "", qbind ~map:"demo" "q1");
    ("bp3 harness desk prepare --quest q1 --base=map/demo-2", "", qbind ~map:"demo-2" "q1");
    ("bp3 harness desk prepare --quest q1 --base map/demo && bp3 q q1 r", "", qbind ~map:"demo" "q1");
    ("bp3 harness desk prepare --quest q1 --base map/demo && bp3 q q2 r", "", qbind "q2");
    ("./bin/bp3 worktree prepare --quest=q-alpha --base master", "", qbind "q-alpha");
    ("./bin/bp3 q q1 n node-1 e handoff --commit abc", "", qbind "q1");
    ("./bin/bp3 q c q1 --type default", "", qbind "q1");
    ("./bin/bp3 q r q1", "", qbind "q1");
    ("cd /tmp/desk && ./bin/bp3 q q-compound metrics r", "", qbind "q-compound");
    ("./bin/bp3 q r", "", None);
    ("./bin/bp3 q hooks", "", None);
    ("./bin/bp3 warden q1", "", None);
    ("BP3_DECIDER=human ./bin/bp3 release q1", "", Some (Hooks.Session_clear_quest "q1"));
    ("BP3_DECIDER=human bp3 release --bump minor --reason 'ship' q1 --no-gh", "", Some (Hooks.Session_clear_quest "q1"));
    ("bp3 release q1 --dry-run", "", None);
    ("BP3_DECIDER=human bp3 release --commit abc1234", "", None);
    ("BP3_DECIDER=human bp3 release --map demo --no-gh", "", Some (Hooks.Session_clear_map "demo"));
    ("BP3_DECIDER=human bp3 release --map=demo --no-gh", "", Some (Hooks.Session_clear_map "demo"));
    ("bp3 release --map demo --dry-run", "", None);
    ("bp3 harness desk prepare --map demo", "", mbind "demo");
    ("bp3 harness d prepare --map=demo-2", "", mbind "demo-2");
    ("bp3 harness desk release --map demo", "", Some (Hooks.Session_clear_map "demo"));
    ("bp3 harness desk land --draft red-ink-q1", "", Some (Hooks.Session_clear_draft "red-ink-q1"));
    ("bp3 harness d release --draft=red-ink-q1 --force", "", Some (Hooks.Session_clear_draft "red-ink-q1"));
    ("bp3 map r demo", "", mbind "demo");
    ("bp3 map read --format json --fast demo", "", mbind "demo");
    ("bp3 map wave --branch map/demo demo", "", mbind "demo");
    ("bp3 map check demo", "", mbind "demo");
    ("bp3 map check --file docs/maps/demo/map.red-ink.json demo", "", mbind "demo");
    ("bp3 map check --file docs/maps/demo/map.red-ink.json", "", Some Hooks.Session_bind_sole_active_map);
    ("bp3 map diagram demo --format ascii", "", mbind "demo");
    ("bp3 map r", "", Some Hooks.Session_bind_sole_active_map);
    ("bp3 map wave --format json", "", Some Hooks.Session_bind_sole_active_map);
    ("bp3 map list", "", None);
    ("bp3 map ls --format table", "", None);
    ("", "/desks/drafts/red-ink-q1/docs/quests/q1/quest.red-ink.json",
     qred ~desk:"/desks/drafts/red-ink-q1" "q1" "docs/quests/q1/quest.red-ink.json");
    ("", "docs/quests/q-beta/quest.2b-reviewed.json",
     qred "q-beta" "docs/quests/q-beta/quest.2b-reviewed.json");
    ("", "/desks/drafts/red-ink-m1/docs/maps/m1/map.red-ink.json",
     mred ~desk:"/desks/drafts/red-ink-m1" "m1" "docs/maps/m1/map.red-ink.json");
    ("", "/repo/docs/maps/m1/map.json", mbind ~desk:"/repo" "m1");
    ("", "/repo/docs/quests/q1/quest.json", None);
    ("", "/repo/my_docs/quests/q1/quest.red-ink.json", None);
    ("cp docs/quests/q1/quest.json docs/quests/q1/quest.red-ink.json", "",
     qred "q1" "docs/quests/q1/quest.red-ink.json");
    ("cd /desks/drafts/red-ink-q1 && cp -p docs/quests/q1/quest.json docs/quests/q1/quest.red-ink.json", "",
     qred ~desk:"/desks/drafts/red-ink-q1" "q1" "docs/quests/q1/quest.red-ink.json");
    ("", "/desks/drafts/red-ink-q1/docs/quests/q1/quest.2b-reviewed.json",
     qred ~desk:"/desks/drafts/red-ink-q1" "q1" "docs/quests/q1/quest.2b-reviewed.json");
    ("cd /desks/drafts/red-ink-m1 && /bin/cp docs/maps/m1/map.json docs/maps/m1/map.2b-reviewed.json", "",
     mred ~desk:"/desks/drafts/red-ink-m1" "m1" "docs/maps/m1/map.2b-reviewed.json");
    ("cp README.md docs/quests/q1/quest.json", "", None);
  ] in
  List.iter (fun (command, file_path, want) ->
    assert_equal ~msg:(command ^ " | " ^ file_path) ~printer:session_action_printer
      want (Hooks.extract_session_action ~command ~file_path)) cases

let case_file_path_of_reads_claude_and_agy_file_arguments _ =
  let j s = Yojson.Safe.from_string s in
  table "file_path_of" [
    ({|{"tool_input": {"file_path": "/a/QUEST.red-ink.md"}}|}, "/a/QUEST.red-ink.md");
    ({|{"tool_input": {"path": "/b/QUEST.2b-reviewed.md"}}|}, "/b/QUEST.2b-reviewed.md");
    ({|{"toolCall": {"name": "edit_file", "args": {"Path": "/c/QUEST.red-ink.md"}}}|}, "/c/QUEST.red-ink.md");
    ({|{"toolCall": {"name": "write_file", "args": {"TargetFile": "/d/QUEST.red-ink.md"}}}|}, "/d/QUEST.red-ink.md");
    ({|{"toolCall": {"name": "write_file", "args": {"AbsolutePath": "/e/QUEST.red-ink.md"}}}|}, "/e/QUEST.red-ink.md");
    ({|{"tool_input": {"command": "ls"}}|}, "") ]
    (fun s -> Hooks.file_path_of (j s)) Fun.id

let law_session_to_statusline_json_round_trips =
  let open QCheck2.Gen in
  let slug = string_size ~gen:(oneof [ char_range 'a' 'z'; char_range '0' '9'; return '-' ]) (int_range 1 16) in
  let opt_slug = oneof [ return None; map Option.some slug ] in
  let opt_path = oneof [ return None; map (fun s -> Some ("/desks/" ^ s)) slug ] in
  let gen_sts =
    map (fun (sid, tk, q, m, mode, desk, rpath, ts) ->
      { Hooks.sts_session_id = sid;
        sts_target_kind = tk;
        sts_quest = q;
        sts_map = m;
        sts_mode = mode;
        sts_desk = desk;
        sts_red_ink_path = rpath;
        sts_updated_ts = ts })
      (tup8 slug
         (oneof_list [ "quest"; "map" ])
         opt_slug
         opt_slug
         (oneof_list [ "induct"; "red-ink"; "map" ])
         opt_path
         opt_path
         (int_range 0 2_000_000_000)) in
  QCheck2.Test.make ~count:300 ~name:"law_session_to_statusline_json_round_trips" gen_sts
    (fun r ->
      let text = Yojson.Safe.to_string (Hooks.session_to_statusline_to_json r) in
      Hooks.session_to_statusline_of_json (Yojson.Safe.from_string text) = Some r)

let law_sanitize_session_id_prevents_path_traversal =
  let gen_sid =
    let open QCheck2.Gen in
    oneof [
      string_size ~gen:(oneof_list [ 'a'; 'Z'; '0'; '.'; '_'; '-'; '/'; '\\'; ' '; ':' ]) (int_range 0 140);
      map (fun s -> "../" ^ s) (string_size ~gen:(char_range 'a' 'z') (int_range 0 10));
      map (fun s -> "." ^ s) (string_size ~gen:(char_range 'a' 'z') (int_range 0 10));
      string_size ~gen:(oneof [ char_range 'a' 'z'; char_range '0' '9'; return '-' ]) (int_range 1 64);
    ] in
  QCheck2.Test.make ~count:500 ~name:"law_sanitize_session_id_prevents_path_traversal"
    ~print:Fun.id gen_sid
    (fun raw ->
      let allowed c =
        (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
        || (c >= '0' && c <= '9') || c = '.' || c = '_' || c = '-' in
      let all_allowed s =
        let n = String.length s in
        let rec go i = i >= n || (allowed s.[i] && go (i + 1)) in
        go 0 in
      match Hooks.sanitize_session_id raw with
      | Some s ->
          s = raw
          && String.length s >= 1 && String.length s <= 128
          && s.[0] <> '.'
          && not (String.contains s '/')
          && not (String.contains s '\\')
          && not (Util.contains_sub s "..")
          && all_allowed s
      | None ->
          String.length raw = 0
          || String.length raw > 128
          || raw.[0] = '.'
          || Util.contains_sub raw ".."
          || not (all_allowed raw))

let gen_binding =
  let open QCheck2.Gen in
  let s = string_size ~gen:printable (int_range 0 12) in
  let nat_tok = int_range 0 1_000_000 in
  let epoch = float_range 1. 4.0e9 in
  map (fun ((quest, node, run_id, sid, started_ts, last_seen_ts), (started, last, settled, unsettled, emitted), (i, o, c, r, l)) ->
      { Hooks.quest = (if quest = "" then "q" else quest); node; run_id; session_id = sid; started_ts;
        started_epoch = started; last_seen_ts; last_seen_epoch = last; settled; unsettled; emitted;
        in_tok = i; out_tok = o; cached_tok = c; reasoning_tok = r; llm_calls = l })
    (triple (tup6 s s s s s s) (tup5 epoch epoch bool bool (list_size (int_range 0 3) s))
       (tup5 nat_tok nat_tok nat_tok nat_tok nat_tok))

let law_binding_json_round_trips =
  QCheck2.Test.make ~count:300 ~name:"law_binding_json_round_trips" gen_binding
    (fun b ->
      let (sid, j) = Hooks.binding_to_json b in
      let text = Yojson.Safe.to_string j in
      sid = b.Hooks.session_id && Hooks.binding_of_json sid (Yojson.Safe.from_string text) = b)

let law_parse_edge_cycle_reads_the_cycle_from_any_generated_run_id =
  QCheck2.Test.make ~count:300 ~name:"law_parse_edge_cycle_reads_the_cycle_from_any_generated_run_id"
    ~print:(fun (e, r, c, ts) -> Printf.sprintf "%s-%s-%s-c%d" ts e r c)
    QCheck2.Gen.(quad (string_size ~gen:(char_range 'a' 'z') (int_range 1 8))
                   (* middle fields may hold dashes, digits, even a c<digits> field *)
                   (map (String.concat "-") (list_size (int_range 0 4)
                      (oneof [ string_size ~gen:(oneof [ char_range 'a' 'z'; char_range '0' '9' ]) (int_range 0 6);
                               map (fun n -> "c" ^ string_of_int n) (int_range 0 99) ])))
                   (oneof [ int_range 0 9; int_range 0 9999 ])
                   (oneof_list [ "20261118T000000Z"; "20261118T110640.123a7f3Z" ]))
    (fun (edge, rest, cycle, ts) ->
      Hooks.parse_edge_cycle (Printf.sprintf "%s-%s-%s-c%d" ts edge rest cycle) = (edge, cycle))

let case_extract_quest_phase_tracks_init_red_ink_induct_and_fin _ =
  let check (cmd, fp, want) =
    let got = Hooks.extract_quest_phase ~command:cmd ~file_path:fp in
    let pr = function None -> "None" | Some (q, p) -> Printf.sprintf "Some(%s,%s)" q p in
    assert_equal ~msg:(cmd ^ "|" ^ fp) ~printer:pr want got in
  List.iter check [
    ("", "/repo/docs/quests/q1/quest.json", Some ("q1", "init"));
    ("", "/repo/docs/quests/q1/log.json", None);
    ("", "/repo/docs/quests/q1/nodes/n1/metrics.jsonl", Some ("q1", "init"));
    ("", "/repo/docs/quests/q1/quest.red-ink.json", Some ("q1", "red-ink"));
    ("", "/repo/docs/quests/q1/quest.2b-reviewed.json", Some ("q1", "red-ink"));
    ("", "/repo/docs/quests/q1/feedback.json", Some ("q1", "fin"));
    ("", "/repo/docs/quests/q1/demo/demo.sh", Some ("q1", "fin"));
    ("./bin/bp3 q q1 n n1 e handoff --commit abc", "", Some ("q1", "induct"));
    ("./bin/bp3 harness desk prepare --quest q1", "", Some ("q1", "induct"));
    ("./bin/bp3 warden q1 --format json", "", Some ("q1", "fin"));
    ("./bin/bp3 warden --format json q1", "", Some ("q1", "fin"));
    ("./bin/bp3 warden --no-sessions --format=table q1", "", Some ("q1", "fin"));
    ("./bin/bp3 warden --session latest --format json", "", None);
    ("./bin/bp3 warden human-log q1", "", None);
    ("./bin/bp3 release q1 --dry-run", "", Some ("q1", "fin"));
    ("ls -la", "/repo/README.md", None);
  ];
  assert_bool "same phase skipped"
    (Hooks.should_skip_quest_phase ~last_sid:"s1" ~last_phase:"fin" ~sid:"s1" ~phase:"fin" ~readonly:false);
  assert_bool "readonly q r does not downgrade fin -> induct"
    (Hooks.should_skip_quest_phase ~last_sid:"s1" ~last_phase:"fin" ~sid:"s1" ~phase:"induct" ~readonly:true);
  assert_bool "write edge after fin is not skipped"
    (not (Hooks.should_skip_quest_phase ~last_sid:"s1" ~last_phase:"fin" ~sid:"s1" ~phase:"induct" ~readonly:false));
  assert_bool "readonly q r still advances red-ink -> induct"
    (not (Hooks.should_skip_quest_phase ~last_sid:"s1" ~last_phase:"red-ink" ~sid:"s1" ~phase:"induct" ~readonly:true))

(* ---------- In-process Bp3_cli `q hooks` stdin & registry matrices (0 forks) ---------- *)

let rec rm_rf_h path =
  if Sys.file_exists path then begin
    let is_link =
      try (Unix.lstat path).Unix.st_kind = Unix.S_LNK
      with Unix.Unix_error _ -> false in
    if is_link || not (Sys.is_directory path) then
      (try Unix.unlink path with Unix.Unix_error _ -> ())
    else begin
      Array.iter (fun e -> rm_rf_h (Filename.concat path e)) (Sys.readdir path);
      (try Unix.rmdir path with Unix.Unix_error _ -> ())
    end
  end

let rec mkdir_p_h path =
  if path = "" || path = "/" || path = "." then ()
  else if Sys.file_exists path then ()
  else begin
    mkdir_p_h (Filename.dirname path);
    try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let write_file_h path content =
  mkdir_p_h (Filename.dirname path);
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () -> output_string oc content)

let case_cli_hooks_full_stdin_and_session_matrix _ =
  let open Yojson.Safe.Util in
  let base = Filename.temp_file "bp3-hooks-unit-" "" in
  Sys.remove base; Unix.mkdir base 0o755;
  Fun.protect ~finally:(fun () -> rm_rf_h base) (fun () ->
    let repo = Filename.concat base "repo" and home = Filename.concat base "home"
    and db = Filename.concat base "bp3.sqlite" in
    mkdir_p_h (Filename.concat repo ".git/refs/heads");
    mkdir_p_h (Filename.concat repo "plans");
    mkdir_p_h (Filename.concat repo "bin");
    mkdir_p_h (Filename.concat repo "docs/quests");
    mkdir_p_h home;
    write_file_h (Filename.concat repo ".git/HEAD") "ref: refs/heads/master\n";
    write_file_h (Filename.concat repo "bin/bp3") "#!/usr/bin/env bash\n";
    write_file_h (Filename.concat repo "plans/default.yaml")
      "goal_type: default\nmax_cycles: 1\ngrade:\n  required: true\n";
    let repo_real = Unix.realpath repo in
    let base_env = [
      ("BP3_DB", db); ("BP3_ROOT", repo_real); ("HOME", home);
      ("BP3_HARNESS", "muse-code"); ("BP3_MODEL", "test-model");
    ] in
    let run_cli ?(cwd = repo_real) ?(env = base_env) ?stdin args =
      let r = Bp3_cli.run_captured ~cwd ~env ?stdin args in
      assert_equal ~printer:string_of_int
        ~msg:(Printf.sprintf "cmd=%s out=%s err=%s" (String.concat " " args) r.stdout r.stderr)
        0 r.exit_code;
      Yojson.Safe.from_string r.stdout in
    let hook ?(cwd = repo_real) ?(env = base_env) payload =
      run_cli ~cwd ~env ~stdin:payload [ "q"; "hooks" ] in
    let ledger_events quest node =
      Db.with_db ~path:db (fun conn ->
        Db.query_rows conn "SELECT extra_json, edge FROM ledger_events WHERE quest = ? AND node = ? ORDER BY id;"
          [ Sqlite3.Data.TEXT quest; Sqlite3.Data.TEXT node ]
        |> List.map (fun row -> (Db.data_to_str row.(0), Db.data_to_str row.(1)))) in
    let count_event quest node ev_name =
      List.length (List.filter (fun (ex, _) -> Tx.contains ex ("\"event\":\"" ^ ev_name ^ "\"")) (ledger_events quest node)) in
    ignore (run_cli [ "q"; "c"; "demo" ]);
    ignore (run_cli [ "q"; "demo"; "c"; "parser-fix" ]);
    ignore (run_cli [ "q"; "demo"; "c"; "parallel-node" ]);
    let before = List.length (ledger_events "demo" "parser-fix") in
    (* Garbage, foreign dir, unbound, reentrant, missing run folder *)
    let g_out = hook "not json at all" in
    assert_equal (`Bool true) (g_out |> member "ok");
    assert_equal `Null (g_out |> member "event_line");
    assert_equal before (List.length (ledger_events "demo" "parser-fix"));
    let foreign = Filename.concat base "foreign" in mkdir_p_h foreign;
    let f_out = hook (Printf.sprintf {|{"hook_event_name":"SessionStart","session_id":"SX","cwd":"%s"}|} foreign) in
    assert_equal `Null (f_out |> member "event_line");
    let u_out = hook (Printf.sprintf {|{"hook_event_name":"PostLLMCall","session_id":"S-unbound","cwd":"%s","usage":{"input_tokens":5,"output_tokens":1,"cached_tokens":0,"reasoning_tokens":0}}|} repo_real) in
    assert_equal "no binding witnessed for session" (u_out |> member "reason" |> to_string);
    let run1 = "20260101T000000Z-handoff-muse-code-test-model-c1" in
    mkdir_p_h (Filename.concat repo_real ("docs/quests/demo/nodes/parser-fix/runs/" ^ run1));
    let re_out = hook (Printf.sprintf {|{"hook_event_name":"PreToolUse","session_id":"S-re","cwd":"%s","tool_input":{"command":"BP3_RUN_ID=%s BP3_QUEST=demo BP3_NODE=parser-fix ./bin/bp3 q hooks"}}|} repo_real run1) in
    assert_equal "reentrant" (re_out |> member "reason" |> to_string);
    let gone_out = hook (Printf.sprintf {|{"hook_event_name":"PreToolUse","session_id":"S-gone","cwd":"%s","tool_input":{"command":"BP3_RUN_ID=20260101T000000Z-handoff-muse-code-test-model-c9 BP3_QUEST=demo BP3_NODE=parser-fix echo hi"}}|} repo_real) in
    assert_equal `Null (gone_out |> member "event_line");
    (* Bound run: run_started, first-wins, usage tally, refused dedupe, lint pass/fail, settle dedupe *)
    let b_out = hook (Printf.sprintf {|{"hook_event_name":"PreToolUse","session_id":"S1","cwd":"%s","tool_input":{"command":"BP3_RUN_ID=%s BP3_QUEST=demo BP3_NODE=parser-fix BP3_HARNESS=muse-code BP3_MODEL=test-model ./bin/bp3 q demo r parser-fix"}}|} repo_real run1) in
    assert_equal "run_started" (b_out |> member "event_line" |> member "event" |> to_string);
    let c_out = hook (Printf.sprintf {|{"hook_event_name":"PreToolUse","session_id":"S1","cwd":"%s","tool_input":{"command":"BP3_RUN_ID=20260101T000000Z-grade-muse-code-test-model-c1 BP3_QUEST=demo BP3_NODE=parallel-node echo hi"}}|} repo_real) in
    assert_equal "already bound" (c_out |> member "reason" |> to_string);
    let mid = List.length (ledger_events "demo" "parser-fix") in
    ignore (hook (Printf.sprintf {|{"hook_event_name":"PostLLMCall","session_id":"S1","cwd":"%s","usage":{"input_tokens":100,"output_tokens":10,"cached_tokens":3,"reasoning_tokens":2}}|} repo_real));
    ignore (hook (Printf.sprintf {|{"hook_event_name":"PostLLMCall","session_id":"S1","cwd":"%s","usage":{"input_tokens":50,"output_tokens":5,"cached_tokens":1,"reasoning_tokens":1}}|} repo_real));
    assert_equal mid (List.length (ledger_events "demo" "parser-fix"));
    let ref_p = Yojson.Safe.to_string (`Assoc [
      ("hook_event_name", `String "PostToolUse"); ("session_id", `String "S1"); ("cwd", `String repo_real);
      ("tool_input", `Assoc [ ("command", `String ("BP3_RUN_ID=" ^ run1 ^ " BP3_QUEST=demo BP3_NODE=parser-fix ./bin/bp3 q demo u parser-fix handoff --commit abc --reason work")) ]);
      ("tool_response", `String {|{"ok":false,"error":{"code":"E_DIRTY_TREE","facts":{},"guidance":"clean it"}}|});
    ]) in
    let r1 = hook ref_p in
    assert_equal "refused" (r1 |> member "event_line" |> member "event" |> to_string);
    assert_equal `Null ((hook ref_p) |> member "event_line");
    assert_equal 1 (count_event "demo" "parser-fix" "refused");
    let lp = hook (Printf.sprintf {|{"hook_event_name":"PostToolUse","session_id":"S1","cwd":"%s","tool_input":{"command":"make check"},"tool_response":"ok"}|} repo_real) in
    assert_equal "pass" (lp |> member "event_line" |> member "result" |> to_string);
    let lf = hook (Printf.sprintf {|{"hook_event_name":"PostToolUseFailure","session_id":"S1","cwd":"%s","tool_input":{"command":"make check"},"error":"exit 1"}|} repo_real) in
    assert_equal "fail" (lf |> member "event_line" |> member "result" |> to_string);
    let e1 = hook (Printf.sprintf {|{"hook_event_name":"SessionEnd","session_id":"S1","cwd":"%s"}|} repo_real) in
    assert_equal "run_settled" (e1 |> member "event_line" |> member "event" |> to_string);
    assert_equal `Null ((hook (Printf.sprintf {|{"hook_event_name":"SessionEnd","session_id":"S1","cwd":"%s"}|} repo_real)) |> member "event_line");
    assert_equal 1 (count_event "demo" "parser-fix" "usage_recorded");
    assert_bool "usage summed 150/15/4/3"
      (List.exists (fun (ex, _) -> Tx.contains ex "\"input_tokens\":150" && Tx.contains ex "\"output_tokens\":15" && Tx.contains ex "\"cached_tokens\":4" && Tx.contains ex "\"reasoning_tokens\":3")
         (ledger_events "demo" "parser-fix"));
    (* Stale sweep + live parallel runs + distinct parallel runs (SubagentStop) *)
    let reg_path = Filename.concat repo_real ".git/bp3-run-registry.json" in
    let age_sid sid =
      let j = Yojson.Safe.from_file reg_path in
      let sessions = match j |> member "sessions" with
        | `Assoc fs -> `Assoc (List.map (fun (k, v) ->
            if k <> sid then (k, v)
            else match v with
              | `Assoc bfs -> (k, `Assoc (List.map (fun (bk, bv) ->
                  if bk = "last_seen_epoch" then (bk, `Float ((to_number bv) -. 7200.)) else (bk, bv)) bfs))
              | other -> (k, other)) fs)
        | other -> other in
      let j' = match j with `Assoc fs -> `Assoc (List.map (fun (k, v) -> if k = "sessions" then (k, sessions) else (k, v)) fs) | x -> x in
      write_file_h reg_path (Yojson.Safe.to_string j') in
    let run2 = "20260101T010000Z-handoff-muse-code-test-model-c1" in
    mkdir_p_h (Filename.concat repo_real ("docs/quests/demo/nodes/parser-fix/runs/" ^ run2));
    ignore (hook (Printf.sprintf {|{"hook_event_name":"PreToolUse","session_id":"S2","cwd":"%s","tool_input":{"command":"BP3_RUN_ID=%s BP3_QUEST=demo BP3_NODE=parser-fix echo work"}}|} repo_real run2));
    age_sid "S2";
    let sw = hook (Printf.sprintf {|{"hook_event_name":"SessionStart","session_id":"S3","cwd":"%s"}|} repo_real) in
    assert_equal "run_unsettled" (sw |> member "event_line" |> member "event" |> to_string);
    assert_equal `Null ((hook (Printf.sprintf {|{"hook_event_name":"SessionStart","session_id":"S3","cwd":"%s"}|} repo_real)) |> member "event_line");
    (* Parallel live S6 + S7: fresh sweep does nothing, aging S6 sweeps only S6 *)
    let run5 = "20260101T030000Z-handoff-muse-code-test-model-c1"
    and run6 = "20260101T030000Z-grade-muse-code-test-model-c1" in
    mkdir_p_h (Filename.concat repo_real ("docs/quests/demo/nodes/parser-fix/runs/" ^ run5));
    mkdir_p_h (Filename.concat repo_real ("docs/quests/demo/nodes/parallel-node/runs/" ^ run6));
    ignore (hook (Printf.sprintf {|{"hook_event_name":"PreToolUse","session_id":"S6","cwd":"%s","tool_input":{"command":"BP3_RUN_ID=%s BP3_QUEST=demo BP3_NODE=parser-fix echo a"}}|} repo_real run5));
    ignore (hook (Printf.sprintf {|{"hook_event_name":"PreToolUse","session_id":"S7","cwd":"%s","tool_input":{"command":"BP3_RUN_ID=%s BP3_QUEST=demo BP3_NODE=parallel-node echo b"}}|} repo_real run6));
    assert_equal `Null ((hook (Printf.sprintf {|{"hook_event_name":"SessionStart","session_id":"S8","cwd":"%s"}|} repo_real)) |> member "event_line");
    age_sid "S6";
    let sw6 = hook (Printf.sprintf {|{"hook_event_name":"SessionStart","session_id":"S8","cwd":"%s"}|} repo_real) in
    assert_equal run5 (sw6 |> member "event_line" |> member "run_id" |> to_string);
    assert_equal 0 (count_event "demo" "parallel-node" "run_unsettled");
    (* SubagentStop settles S7 cleanly *)
    let ss7 = hook (Printf.sprintf {|{"hook_event_name":"SubagentStop","session_id":"S7","cwd":"%s"}|} repo_real) in
    assert_equal "run_settled" (ss7 |> member "event_line" |> member "event" |> to_string);
    (* agy camelCase replies + global host re-root + workspacePaths + non-bp3 dormant *)
    let run_agy = "20260101T040000Z-handoff-agy-gemini-4-neon-c1" in
    mkdir_p_h (Filename.concat repo_real ("docs/quests/demo/nodes/parser-fix/runs/" ^ run_agy));
    assert_equal (`Assoc []) (hook (Printf.sprintf {|{"hookEventName":"SessionStart","conversationId":"CONV1","cwd":"%s"}|} repo_real));
    assert_equal "allow" ((hook (Printf.sprintf {|{"hookEventName":"PreToolUse","conversationId":"CONV1","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"BP3_RUN_ID=%s BP3_QUEST=demo BP3_NODE=parser-fix echo hi"}}}|} repo_real run_agy)) |> member "decision" |> to_string);
    assert_equal (`Assoc []) (hook (Printf.sprintf {|{"hookEventName":"PostToolUse","conversationId":"CONV1","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"make check"}}}|} repo_real));
    assert_equal (`Assoc []) (hook (Printf.sprintf {|{"hookEventName":"Stop","conversationId":"CONV1","cwd":"%s"}|} repo_real));
    let host = Filename.concat base "host-bp3" and non_bp3 = Filename.concat base "non-bp3" in
    mkdir_p_h (Filename.concat host ".git/refs/heads");
    mkdir_p_h (Filename.concat host "plans");
    write_file_h (Filename.concat host ".git/HEAD") "ref: refs/heads/master\n";
    write_file_h (Filename.concat host "backpack.json") {|{"version":1,"repo":"host-bp3","lifecycle":"alpha"}|};
    write_file_h (Filename.concat host "plans/default.yaml") "goal_type: default\nmax_cycles: 1\ngrade:\n  required: true\n";
    mkdir_p_h (Filename.concat non_bp3 ".git/refs/heads");
    write_file_h (Filename.concat non_bp3 ".git/HEAD") "ref: refs/heads/master\n";
    let host_real = Unix.realpath host and non_real = Unix.realpath non_bp3 in
    let host_env = [ ("BP3_DB", db); ("BP3_ROOT", host_real); ("HOME", home) ] in
    ignore (run_cli ~cwd:host_real ~env:host_env [ "q"; "c"; "qhost" ]);
    ignore (run_cli ~cwd:host_real ~env:host_env [ "q"; "qhost"; "c"; "nhost" ]);
    ignore (run_cli ~cwd:host_real ~env:host_env [ "q"; "c"; "qadhoc" ]);
    let run_host = "20260101T040000Z-handoff-muse-code-test-model-c1" in
    let run_ws = "20260101T050000Z-handoff-agy-gemini-c1" in
    mkdir_p_h (Filename.concat host_real ("docs/quests/qhost/nodes/nhost/runs/" ^ run_host));
    mkdir_p_h (Filename.concat host_real ("docs/quests/qhost/nodes/nhost/runs/" ^ run_ws));
    let glob_env = [ ("BP3_DB", db); ("BP3_ROOT", ""); ("HOME", home) ] in
    let h_pre = hook ~cwd:"/tmp" ~env:glob_env
      (Printf.sprintf {|{"hook_event_name":"PreToolUse","session_id":"SH1","cwd":"%s","tool_input":{"command":"BP3_RUN_ID=%s BP3_QUEST=qhost BP3_NODE=nhost echo work"}}|} host_real run_host) in
    assert_equal run_host (h_pre |> member "event_line" |> member "run_id" |> to_string);
    let h_lint = hook ~cwd:"/tmp" ~env:glob_env
      (Printf.sprintf {|{"hook_event_name":"PostToolUse","session_id":"SH1","cwd":"%s","tool_input":{"command":"make check"},"tool_response":"ok"}|} host_real) in
    assert_equal "pass" (h_lint |> member "event_line" |> member "result" |> to_string);
    let h_end = hook ~cwd:"/tmp" ~env:glob_env
      (Printf.sprintf {|{"hook_event_name":"SessionEnd","session_id":"SH1","cwd":"%s"}|} host_real) in
    assert_equal "run_settled" (h_end |> member "event_line" |> member "event" |> to_string);
    let ws_pre = hook ~cwd:"/tmp" ~env:glob_env
      (Printf.sprintf {|{"hookEventName":"PreToolUse","conversationId":"CONV-WS","workspacePaths":["%s"],"toolCall":{"name":"run_command","args":{"CommandLine":"BP3_RUN_ID=%s BP3_QUEST=qhost BP3_NODE=nhost echo ws"}}}|} host_real run_ws) in
    assert_equal "allow" (ws_pre |> member "decision" |> to_string);
    assert_equal 2 (count_event "qhost" "nhost" "run_started");
    ignore (hook ~cwd:"/tmp" ~env:glob_env (Printf.sprintf {|{"hookEventName":"PostToolUse","conversationId":"CONV-ADHOC","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"bp3 q qadhoc r"}}}|} host_real));
    let qs_cnt = Db.with_db ~path:db (fun conn ->
      Db.data_to_int (List.hd (Db.query_rows conn "SELECT COUNT(*) FROM quest_sessions WHERE quest='qadhoc' AND session_id='CONV-ADHOC';" [])).(0)) in
    assert_equal 1 qs_cnt;
    let non_out = hook ~cwd:"/tmp" ~env:glob_env (Printf.sprintf {|{"hook_event_name":"SessionStart","session_id":"SN1","cwd":"%s"}|} non_real) in
    assert_equal "not a bp3 repo" (non_out |> member "reason" |> to_string);
    assert_bool "non-bp3 git repo created no registry" (not (Sys.file_exists (Filename.concat non_real ".git/bp3-run-registry.json")));
    (* session-to-statusline isolation, release clear rules, traversal, 24h GC, map-backed, map-only, durable quest_sessions *)
    let sess_dir = Filename.concat repo_real ".git/bp3/session-to-statusline" in
    ignore (hook (Printf.sprintf {|{"hookEventName":"PreToolUse","conversationId":"conv-A","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"bp3 harness desk prepare --quest q-alpha"}}}|} repo_real));
    ignore (hook (Printf.sprintf {|{"hookEventName":"PostToolUse","conversationId":"conv-B","cwd":"%s","toolCall":{"name":"edit_file","args":{"Path":"%s/docs/quests/q-beta/quest.red-ink.json"}}}|} repo_real repo_real));
    assert_bool "conv-A & conv-B written" (Sys.file_exists (Filename.concat sess_dir "conv-A.json") && Sys.file_exists (Filename.concat sess_dir "conv-B.json"));
    ignore (hook (Printf.sprintf {|{"hookEventName":"PostToolUse","conversationId":"conv-A","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"BP3_DECIDER=human bp3 release q-alpha --dry-run"}}}|} repo_real));
    ignore (hook (Printf.sprintf {|{"hookEventName":"PostToolUseFailure","conversationId":"conv-A","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"BP3_DECIDER=human bp3 release q-alpha"}},"error":"exit 1"}|} repo_real));
    ignore (hook (Printf.sprintf {|{"hookEventName":"PreToolUse","conversationId":"conv-A","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"BP3_DECIDER=human bp3 release q-alpha"}}}|} repo_real));
    assert_bool "dry-run/fail/pre keep conv-A" (Sys.file_exists (Filename.concat sess_dir "conv-A.json"));
    ignore (hook (Printf.sprintf {|{"hookEventName":"PostToolUse","conversationId":"conv-A","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"BP3_DECIDER=human bp3 release q-alpha"}}}|} repo_real));
    assert_bool "post release clears conv-A only" (not (Sys.file_exists (Filename.concat sess_dir "conv-A.json")) && Sys.file_exists (Filename.concat sess_dir "conv-B.json"));
    ignore (hook (Printf.sprintf {|{"hookEventName":"PostToolUse","conversationId":"../escape","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"bp3 q q-alpha r"}}}|} repo_real));
    assert_bool "traversal blocked" (not (Sys.file_exists (Filename.concat repo_real ".git/bp3/escape.json")));
    write_file_h (Filename.concat sess_dir "stale-old.json")
      {|{"session_id":"stale-old","target_kind":"quest","quest":"old-q","map":null,"mode":"induct","desk":null,"red_ink_path":null,"updated_ts":1000}|};
    ignore (hook (Printf.sprintf {|{"hookEventName":"SessionStart","conversationId":"conv-C","cwd":"%s"}|} repo_real));
    assert_bool "stale pruned, fresh kept" (not (Sys.file_exists (Filename.concat sess_dir "stale-old.json")) && Sys.file_exists (Filename.concat sess_dir "conv-B.json"));
    (* Map-backed quest preserves parent map & drops on switch; zero-arg map r + release --map *)
    ignore (hook (Printf.sprintf {|{"hookEventName":"PostToolUse","conversationId":"conv-QM","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"bp3 harness desk prepare --quest q-alpha --base map/demo-map"}}}|} repo_real));
    ignore (hook (Printf.sprintf {|{"hookEventName":"PostToolUse","conversationId":"conv-QM","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"bp3 q q-alpha n n1 e handoff --commit abc --reason ok"}}}|} repo_real));
    assert_equal "demo-map" (Yojson.Safe.from_file (Filename.concat sess_dir "conv-QM.json") |> member "map" |> to_string);
    ignore (hook (Printf.sprintf {|{"hookEventName":"PostToolUse","conversationId":"conv-QM","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"bp3 q q-other r"}}}|} repo_real));
    assert_equal `Null (Yojson.Safe.from_file (Filename.concat sess_dir "conv-QM.json") |> member "map");
    write_file_h (Filename.concat repo_real "docs/maps/demo-map/map.json")
      {|{"version":1,"id":"demo-map","status":"proposed","title":"Demo","tldr":"t","context":"c","tracks":[{"id":"t1","title":"T1"}],"quests":[]}|};
    ignore (Grade_fixture.init_git_repo ~repo_name:"hook-fx" repo_real);
    ignore (run_cli [ "map"; "start"; "demo-map" ]);
    ignore (hook (Printf.sprintf {|{"hookEventName":"PostToolUse","conversationId":"conv-M1","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"bp3 map r"}}}|} repo_real));
    assert_equal "demo-map" (Yojson.Safe.from_file (Filename.concat sess_dir "conv-M1.json") |> member "map" |> to_string);
    ignore (hook (Printf.sprintf {|{"hookEventName":"PostToolUse","conversationId":"conv-M1","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"BP3_DECIDER=human bp3 release --map demo-map --no-gh"}}}|} repo_real));
    assert_bool "release --map cleared conv-M1" (not (Sys.file_exists (Filename.concat sess_dir "conv-M1.json")));
    (* Durable SQLite quest_sessions dedupe + fin protection + nonexistent quest ignored *)
    let qb_phases () = Db.with_db ~path:db (fun conn ->
      Db.data_to_str (List.hd (Db.query_rows conn "SELECT phases_json FROM quest_sessions WHERE quest='q-beta' AND session_id='conv-B';" [])).(0)
      |> Yojson.Safe.from_string |> to_list |> List.length) in
    assert_equal 1 (qb_phases ());
    ignore (hook (Printf.sprintf {|{"hookEventName":"PostToolUse","conversationId":"conv-B","cwd":"%s","toolCall":{"name":"edit_file","args":{"Path":"%s/docs/quests/q-beta/quest.red-ink.json"}}}|} repo_real repo_real));
    assert_equal 1 (qb_phases ());
    ignore (hook (Printf.sprintf {|{"hookEventName":"PostToolUse","conversationId":"conv-B","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"bp3 q q-beta r"}}}|} repo_real));
    assert_equal 2 (qb_phases ());
    ignore (hook (Printf.sprintf {|{"hookEventName":"PostToolUse","conversationId":"conv-B","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"bp3 warden q-beta --format json"}}}|} repo_real));
    assert_equal 3 (qb_phases ());
    ignore (hook (Printf.sprintf {|{"hookEventName":"PostToolUse","conversationId":"conv-B","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"bp3 q q-beta r"}}}|} repo_real));
    assert_equal 3 (qb_phases ());
    ignore (hook (Printf.sprintf {|{"hookEventName":"PostToolUse","conversationId":"conv-B","cwd":"%s","toolCall":{"name":"run_command","args":{"CommandLine":"bp3 q c five-kinds"}}}|} repo_real));
    let ghost_cnt = Db.with_db ~path:db (fun conn ->
      Db.data_to_int (List.hd (Db.query_rows conn "SELECT COUNT(*) FROM quest_sessions WHERE quest='five-kinds';" [])).(0)) in
    assert_equal 0 ghost_cnt;
    assert_bool "no legacy sessions/ or quest-sessions/"
      (not (Sys.file_exists (Filename.concat repo_real ".git/bp3/sessions"))
       && not (Sys.file_exists (Filename.concat repo_real ".git/bp3/quest-sessions")));
    (* Map-only repo (docs/maps/, no docs/quests/) *)
    let mo = Filename.concat base "map-only" in
    mkdir_p_h (Filename.concat mo ".git/refs/heads");
    write_file_h (Filename.concat mo ".git/HEAD") "ref: refs/heads/master\n";
    write_file_h (Filename.concat mo "docs/maps/only-map/map.json")
      {|{"version":1,"id":"only-map","status":"active","title":"Only","tldr":"t","context":"c","tracks":[],"quests":[]}|};
    let mo_real = Unix.realpath mo in
    ignore (hook ~cwd:mo_real ~env:glob_env (Printf.sprintf {|{"hookEventName":"PostToolUse","conversationId":"mo-1","cwd":"%s","toolCall":{"name":"write_file","args":{"Path":"%s/docs/maps/only-map/map.red-ink.json"}}}|} mo_real mo_real));
    assert_equal "only-map" (Yojson.Safe.from_file (Filename.concat mo_real ".git/bp3/session-to-statusline/mo-1.json") |> member "map" |> to_string))

let case_hooks_leading_cwd_flag_matrix _ =
  (* extract_bp3_action parses -C <dir>, -C=<dir>, and sequential -C identically *)
  let check_action cmd expected =
    match Hooks.extract_session_action ~command:cmd ~file_path:"" with
    | Some (Hooks.Session_bind b) ->
        assert_equal ~msg:cmd (Some expected) b.quest
    | _ -> assert_failure ("expected Session_bind for: " ^ cmd)
  in
  check_action "bp3 -C /tmp/desk q r my-quest" "my-quest";
  check_action "bp3 -C=/tmp/desk q my-quest n node-1 e handoff" "my-quest";
  check_action "./bin/bp3 -C /tmp -C desk q c my-quest" "my-quest";
  let check_map_action cmd expected =
    match Hooks.extract_session_action ~command:cmd ~file_path:"" with
    | Some (Hooks.Session_bind b) ->
        assert_equal ~msg:cmd "map" b.target_kind;
        assert_equal ~msg:cmd (Some expected) b.map
    | _ -> assert_failure ("expected map Session_bind for: " ^ cmd)
  in
  check_map_action "bp3 -C=/tmp/desk map r my-map" "my-map";
  check_map_action "bp3 -C /tmp/desk map wave my-map" "my-map";
  (* extract_quest_phase parses -C prefixes across q, red-ink, warden, release *)
  assert_equal (Some ("my-quest", "induct"))
    (Hooks.extract_quest_phase ~command:"bp3 -C /tmp/desk q r my-quest" ~file_path:"");
  assert_equal (Some ("my-quest", "red-ink"))
    (Hooks.extract_quest_phase ~command:"bp3 -C=/tmp/desk red-ink tick my-quest" ~file_path:"");
  assert_equal (Some ("my-quest", "fin"))
    (Hooks.extract_quest_phase ~command:"bp3 -C /a -C b warden my-quest --format json" ~file_path:"");
  (* Reentrant bp3 -C <dir> q hooks is detected as reentrant no-write *)
  let base = Filename.temp_file "bp3-hooks-cwd-" "" in
  Sys.remove base;
  Unix.mkdir base 0o700;
  Fun.protect ~finally:(fun () -> rm_rf_h base) (fun () ->
    let repo = Filename.concat base "repo" in
    mkdir_p_h (Filename.concat repo ".git/refs/heads");
    write_file_h (Filename.concat repo ".git/HEAD") "ref: refs/heads/master\n";
    write_file_h (Filename.concat repo "backpack.json")
      {|{"version":1,"repo":"t","lifecycle":"alpha","release":{"target":"master"}}|};
    let repo_real = Unix.realpath repo in
    let env = [ ("BP3_DB", Filename.concat base "bp3.sqlite") ] in
    let payload = Printf.sprintf
      {|{"harness":"pi","event":"tool_execution_end","session_id":"s-reent","cwd":"%s","tool_name":"bash","tool_input":{"command":"bp3 -C %s q hooks"}}|}
      repo_real repo_real in
    let r = Bp3_cli.run_captured ~cwd:repo_real ~env ~stdin:payload [ "q"; "hooks" ] in
    assert_equal 0 r.exit_code;
    assert_equal "reentrant"
      (Yojson.Safe.from_string r.stdout |> Yojson.Safe.Util.member "reason" |> Yojson.Safe.Util.to_string))

let () =
  run_test_tt_main
    ("hooks" >::: [
       "case_cli_hooks_full_stdin_and_session_matrix" >:: case_cli_hooks_full_stdin_and_session_matrix;
       "case_hooks_leading_cwd_flag_matrix" >:: case_hooks_leading_cwd_flag_matrix;
       "case_parse_edge_cycle_reads_the_edge_from_field_2_and_the_cycle_from_the_last_field" >:: case_parse_edge_cycle_reads_the_edge_from_field_2_and_the_cycle_from_the_last_field;
       "case_attempted_edge_finds_the_edge_after_the_u_or_update_verb" >:: case_attempted_edge_finds_the_edge_after_the_u_or_update_verb;
       "case_extract_preset_reads_a_key_value_up_to_a_space_or_quote" >:: case_extract_preset_reads_a_key_value_up_to_a_space_or_quote;
       "case_payload_strings_reads_the_six_output_keys_in_order_and_nothing_else" >:: case_payload_strings_reads_the_six_output_keys_in_order_and_nothing_else;
       "case_refusal_code_finds_an_error_code_anywhere_in_the_tool_output" >:: case_refusal_code_finds_an_error_code_anywhere_in_the_tool_output;
       "case_command_of_reads_tool_input_command_and_nothing_else" >:: case_command_of_reads_tool_input_command_and_nothing_else;
       "case_lint_check_of_names_the_check_a_command_runs" >:: case_lint_check_of_names_the_check_a_command_runs;
       "char_binding_of_json_reads_a_pre_rename_graph_key_as_the_quest" >:: char_binding_of_json_reads_a_pre_rename_graph_key_as_the_quest;
       "case_binding_to_json_writes_the_registry_keys_the_engine_reads_back" >:: case_binding_to_json_writes_the_registry_keys_the_engine_reads_back;
       "case_binding_of_json_falls_back_to_started_epoch_when_last_seen_is_missing" >:: case_binding_of_json_falls_back_to_started_epoch_when_last_seen_is_missing;
       "case_payload_cwd_prefers_cwd_then_workspace_paths_then_fallback" >:: case_payload_cwd_prefers_cwd_then_workspace_paths_then_fallback;
       "case_legacy_skills_warning_shape_and_verdict_attachment" >:: case_legacy_skills_warning_shape_and_verdict_attachment;
       "case_extract_session_action_matches_explicit_quest_commands_and_red_ink_edits" >:: case_extract_session_action_matches_explicit_quest_commands_and_red_ink_edits;
       "case_file_path_of_reads_claude_and_agy_file_arguments" >:: case_file_path_of_reads_claude_and_agy_file_arguments;
       "case_extract_quest_phase_tracks_init_red_ink_induct_and_fin" >:: case_extract_quest_phase_tracks_init_red_ink_induct_and_fin;
       QCheck_ounit.to_ounit2_test law_binding_json_round_trips;
       QCheck_ounit.to_ounit2_test law_session_to_statusline_json_round_trips;
       QCheck_ounit.to_ounit2_test law_parse_edge_cycle_reads_the_cycle_from_any_generated_run_id;
       QCheck_ounit.to_ounit2_test law_sanitize_session_id_prevents_path_traversal;
     ])
