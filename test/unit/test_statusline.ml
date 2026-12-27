(* Zero-fork in-process OUnit2 suite for native OCaml `bp3 harness statusline`
   (Statusline pure renderer + Statusline_io read-only snapshot collector + Bp3_cli door).
   Covers idle, quest progress bar, focus node states, active map, red-ink badge/breaker,
   session binding/isolation/traversal, width compaction tiers 0..4, malformed stdin fail-open,
   never-creating bp3.sqlite, and Pi `--format json` snapshot parity. *)
open OUnit2
open Yojson.Safe.Util

let rec rm_rf path =
  if Sys.file_exists path then
    let st = try Some (Unix.lstat path) with Unix.Unix_error _ -> None in
    match st with
    | None -> ()
    | Some { Unix.st_kind = Unix.S_DIR; _ } ->
        (try Unix.chmod path 0o700 with Unix.Unix_error _ -> ());
        (try Array.iter (fun n -> rm_rf (Filename.concat path n)) (Sys.readdir path)
         with Sys_error _ -> ());
        (try Unix.rmdir path with Unix.Unix_error _ -> ())
    | Some _ -> (try Unix.unlink path with Unix.Unix_error _ -> ())

let write_file path content =
  Db.mkdir_p (Filename.dirname path);
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () -> output_string oc content)

let with_tmp prefix f =
  let dir = Filename.temp_dir prefix "" in
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> f (Unix.realpath dir))

let init_fake_repo dir =
  Db.mkdir_p (Filename.concat dir ".git/refs/heads");
  Db.mkdir_p (Filename.concat dir "plans");
  write_file (Filename.concat dir ".git/HEAD") "ref: refs/heads/master\n";
  write_file (Filename.concat dir ".git/refs/heads/master")
    "0123456789abcdef0123456789abcdef01234567\n";
  write_file (Filename.concat dir "plans/default.yaml")
    "goal_type: default\nmax_cycles: 1\ngrade:\n  required: true\n"

let seed_handoff ~db ~repo_root ~quest ~node ~sha =
  Db.with_db ~path:db (fun conn ->
    let repo_id = Repo_store.resolve_repo_id_for_write_in conn ~db_path:db repo_root in
    let nrow = Option.get (Store_db.get_node_in conn ~repo_id ~quest ~node) in
    let ev : Store_db.new_event = {
      ne_ts = "2026-12-23T00:00:00Z"; ne_edge = "handoff"; ne_from_st = nrow.n_state;
      ne_to_st = "handed_off"; ne_cycle = nrow.n_cycle; ne_commit_sha = Some sha;
      ne_verdict = None; ne_reason = "work"; ne_harness = "agy"; ne_model = "test";
      ne_decider = "agent"; ne_bp3_version = "0.2.0"; ne_run_id = "";
      ne_checkpoint = None; ne_extra = [];
    } in
    match Store_db.append_node_event_in conn ~repo_id ~quest ~node
      ~expect_seq:nrow.n_seq ~next_state:"handed_off" ~next_cycle:nrow.n_cycle
      ~next_last_commit:sha ~event:ev () with
    | Ok _ -> () | Error _ -> assert_failure "seed_handoff")

let seed_block ~db ~repo_root ~quest ~node ~reason =
  Db.with_db ~path:db (fun conn ->
    let repo_id = Repo_store.resolve_repo_id_for_write_in conn ~db_path:db repo_root in
    let nrow = Option.get (Store_db.get_node_in conn ~repo_id ~quest ~node) in
    let ev : Store_db.new_event = {
      ne_ts = "2026-12-23T00:00:00Z"; ne_edge = "block"; ne_from_st = nrow.n_state;
      ne_to_st = "blocked"; ne_cycle = nrow.n_cycle; ne_commit_sha = None;
      ne_verdict = None; ne_reason = reason; ne_harness = "agy"; ne_model = "test";
      ne_decider = "agent"; ne_bp3_version = "0.2.0"; ne_run_id = "";
      ne_checkpoint = None; ne_extra = [];
    } in
    match Store_db.append_node_event_in conn ~repo_id ~quest ~node
      ~expect_seq:nrow.n_seq ~next_state:"blocked" ~next_cycle:nrow.n_cycle ~event:ev () with
    | Ok _ -> () | Error _ -> assert_failure "seed_block")

(* ---------- 1. Pure formatting, parsing, and width compaction ---------- *)

let case_pure_helpers_and_parsers _ =
  assert_equal "0" (Statusline.fmt_tokens 0);
  assert_equal "999" (Statusline.fmt_tokens 999);
  assert_equal "1k" (Statusline.fmt_tokens 1000);
  assert_equal "262k" (Statusline.fmt_tokens 262144);
  assert_equal "1.0M" (Statusline.fmt_tokens 1048576);
  assert_equal "[░░░░░░░░]" (Statusline.fmt_bar ~done_n:0 ~total:2 ());
  assert_equal "[████░░░░]" (Statusline.fmt_bar ~done_n:1 ~total:2 ());
  assert_equal "[████████]" (Statusline.fmt_bar ~done_n:2 ~total:2 ());
  assert_equal "[███░░░░░]" (Statusline.fmt_bar ~done_n:1 ~total:3 ());
  assert_equal "zero-fork" (Statusline.strip_date_prefix "2026-12-23-zero-fork");
  assert_equal "demo-q" (Statusline.strip_date_prefix "demo-q");
  assert_equal "ho" (Statusline.compact_state_tag "handed_off");
  assert_equal "blk" (Statusline.compact_state_tag "blocked");
  assert_equal "todo" (Statusline.compact_state_tag "todo");
  assert_equal "45s" (Statusline.fmt_wall 45);
  assert_equal "12m" (Statusline.fmt_wall 720);
  assert_equal "2h05m" (Statusline.fmt_wall 7500);
  assert_equal (Some "sess-A")
    (Statusline.extract_sid_from_transcript "/Users/t/.gemini/antigravity-cli/brain/sess-A/.system_generated/logs/transcript.jsonl");
  assert_equal (Some "my-conv")
    (Statusline.extract_sid_from_transcript "/tmp/my-conv.jsonl");
  assert_bool "valid sid" (Statusline.valid_sid "sess-A_1.2");
  assert_bool "reject traversal sid" (not (Statusline.valid_sid "../evil"));
  assert_bool "reject leading dot sid" (not (Statusline.valid_sid ".hidden"));
  assert_bool "safe rel path" (Statusline.safe_rel_path "docs/quests/q/quest.red-ink.json");
  assert_bool "reject traversal path" (not (Statusline.safe_rel_path "../../etc/hosts"));
  assert_bool "reject abs path" (not (Statusline.safe_rel_path "/etc/hosts"));
  assert_equal 58 (Statusline.resolve_max_cols ~json_width:60 ());
  assert_equal 60 (Statusline.resolve_max_cols ~env_width:"60" ~json_width:100 ());
  assert_equal 0 (Statusline.resolve_max_cols ~env_width:"0" ~json_width:60 ());
  let p = Statusline.parse_stdin_payload
    {|{"cwd":"/repo","conversationId":"C1","terminal_width":60,"context_window":{"context_window_size":1048576,"used_percentage":25.0,"total_input_tokens":200000,"total_output_tokens":60000}}|} in
  assert_equal (Some "/repo") p.cwd;
  assert_equal (Some "C1") p.sid;
  assert_equal (Some 60) p.terminal_width;
  let cw = Option.get p.ctx in
  assert_equal (Some 25) cw.used_pct;
  assert_equal 262144 cw.used_tokens;
  (* Malformed stdin fails open *)
  let bad = Statusline.parse_stdin_payload "{broken" in
  assert_equal None bad.cwd;
  assert_equal None bad.ctx

let case_width_truncation_tiers _ =
  let long_q = "2026-12-02-jsonify-md-files-and-dry-with-pipelines" in
  let ctx = Some Statusline.{ used_pct = Some 25; window_size = 1048576; used_tokens = 262144; total_tokens = 260000 } in
  let qs : Statusline.quest_summary = {
    qs_slug = long_q; qs_state = "active"; qs_total = 2; qs_landed = 1;
    qs_focus = Some { nf_node = "node-chapters-1-chapter-pipeline-brief-check"; nf_state = "handed_off"; nf_cycle = 1 };
    qs_created_epoch = Some 1000; qs_parent_map = None;
  } in
  let render max_cols =
    Statusline.render_ansi {
      project_name = "repo"; mode = Quest_live qs; active_quest_count = 1;
      ctx; max_cols; now_epoch = 1120; no_color = true;
    } in
  let w200 = render 200 in
  assert_bool "w200 <= 200" (Statusline.utf8_len w200 <= 200);
  assert_bool "w200 full bar" (Util.contains_sub w200 ("bp3(repo): " ^ long_q ^ " [████░░░░] 1/2 (50%)"));
  assert_bool "w200 full node" (Util.contains_sub w200 "chapters-1-chapter-pipeline-brief-check (handed_off c1)");
  let w58 = render 58 in
  assert_bool ("w58 <= 58: " ^ w58) (Statusline.utf8_len w58 <= 58);
  assert_bool "w58 drops bar" (not (String.contains w58 '['));
  assert_bool "w58 keeps 1/2, ho c1, ctx 25%"
    (Util.contains_sub w58 "1/2" && Util.contains_sub w58 "(ho c1)" && Util.contains_sub w58 "ctx 25%" && Util.contains_sub w58 "…");
  let w42 = render 42 in
  assert_bool ("w42 <= 42: " ^ w42) (Statusline.utf8_len w42 <= 42);
  assert_bool "w42 keeps 1/2 + ctx 25%" (Util.contains_sub w42 "1/2" && Util.contains_sub w42 "ctx 25%");
  let w28 = render 28 in
  assert_bool ("w28 <= 28: " ^ w28) (Statusline.utf8_len w28 <= 28);
  assert_bool "w28 keeps 1/2" (Util.contains_sub w28 "1/2");
  (* Narrow red-ink mode keeps [red-ink] + ctx 25% *)
  let ri45 = Statusline.render_ansi {
    project_name = "repo";
    mode = Red_ink { ri_kind = "quest"; ri_slug = long_q; ri_slice = Some "shape"; ri_turns = Some 3; ri_breaker = Some "clear" };
    active_quest_count = 1; ctx; max_cols = 45; now_epoch = 1120; no_color = true;
  } in
  assert_bool ("ri45 <= 45: " ^ ri45) (Statusline.utf8_len ri45 <= 45);
  assert_bool "ri45 badge + ctx" (Util.contains_sub ri45 "[red-ink]" && Util.contains_sub ri45 "ctx 25%");
  (* Wide red-ink with active slice/turns/breaker *)
  let ri_pause = Statusline.render_ansi {
    project_name = "repo";
    mode = Red_ink { ri_kind = "quest"; ri_slug = "demo"; ri_slice = Some "shape"; ri_turns = Some 8; ri_breaker = Some "pause_and_reflect" };
    active_quest_count = 1; ctx; max_cols = 0; now_epoch = 1120; no_color = true;
  } in
  assert_bool "ri pause badge" (Util.contains_sub ri_pause "[red-ink shape t8 PAUSE]");
  (* Narrow map mode drops bar -> numbers + detail + compact ctx *)
  let ms : Statusline.map_summary = {
    ms_slug = "2026-12-02-multi-track-long-roadmap-feature-chain"; ms_status = "active";
    ms_total = 1; ms_done = 0; ms_landed = 0; ms_in_map = 0; ms_blocked = 0;
    ms_active = 0; ms_to_merge = 0; ms_ready = 1; ms_waves_remaining = 1;
  } in
  let mw58 = Statusline.render_ansi {
    project_name = "map-only"; mode = Map_live ms; active_quest_count = 0;
    ctx = Some { used_pct = Some 10; window_size = 1000000; used_tokens = 100000; total_tokens = 100000 };
    max_cols = 58; now_epoch = 1120; no_color = true;
  } in
  assert_bool ("mw58 <= 58: " ^ mw58) (Statusline.utf8_len mw58 <= 58);
  assert_bool "mw58 fields"
    (Util.contains_sub mw58 "bp3(map-only): map:" && Util.contains_sub mw58 "0/1"
     && Util.contains_sub mw58 "W1: 1 ready" && Util.contains_sub mw58 "ctx 10%");
  (* Narrow idle compacts ctx *)
  let id28 = Statusline.render_ansi {
    project_name = "repo"; mode = Idle; active_quest_count = 0;
    ctx; max_cols = 28; now_epoch = 1120; no_color = true;
  } in
  assert_bool ("id28 <= 28: " ^ id28) (Statusline.utf8_len id28 <= 28);
  assert_equal "bp3(repo): idle | ctx 25%" id28

(* ---------- 2. Zero-fork ANSI CLI + session isolation + map + red-ink + fail-open ---------- *)

let case_ansi_cli_full_matrix _ =
  with_tmp "bp3-st-ansi-" (fun base ->
    let repo = Filename.concat base "repo" in
    let db = Filename.concat base "bp3.sqlite" in
    let home = Filename.concat base "home" in
    init_fake_repo repo;
    Db.mkdir_p home;
    let base_env = [
      ("BP3_DB", db); ("BP3_ROOT", repo); ("HOME", home);
      ("NO_COLOR", "1"); ("BP3_STATUSLINE_WIDTH", "0");
      ("AGY_CONVERSATION_ID", ""); ("CLAUDE_SESSION_ID", "");
      ("BP3_HARNESS", "agy"); ("BP3_MODEL", "test");
    ] in
    let sl ?(extra = []) ?stdin args =
      Bp3_cli.run_captured ~cwd:repo ~env:(extra @ base_env) ?stdin ("harness" :: "statusline" :: args) in
    (* Never creates bp3.sqlite when reading an uninitialized repo! *)
    write_file (Filename.concat repo "docs/quests/demo-q/quest.json")
      {|{"version":1,"quest":"demo-q","status":"proposed","title":"Demo","tldr":"t","bump":"minor","chapters":{"nodes":[]}}|} ;
    let r_nodb = sl ~stdin:(Printf.sprintf {|{"cwd":"%s","session_id":"fresh-idle"}|} repo) [] in
    assert_equal 0 r_nodb.exit_code;
    assert_bool "idle without creating DB"
      (Util.contains_sub r_nodb.stdout "bp3(repo): idle" && not (Sys.file_exists db));
    (* Help + bad flag refusal *)
    let r_h = sl [ "--help" ] in
    assert_equal 0 r_h.exit_code;
    assert_bool "help mentions statusline" (Util.contains_sub r_h.stdout "bp3 harness statusline");
    let r_bad = sl [ "--format"; "bogus" ] in
    assert_equal 2 r_bad.exit_code;
    assert_equal "E_USAGE" (Yojson.Safe.from_string r_bad.stdout |> member "error" |> member "code" |> to_string);
    (* Active quest with 1 landed + 1 handed_off node *)
    write_file (Filename.concat repo "docs/quests/demo-q/quest.json")
      {|{"version":1,"quest":"demo-q","status":"active","title":"Demo","tldr":"t","bump":"minor","chapters":{"nodes":[]}}|} ;
    ignore (Bp3_cli.run_captured ~cwd:repo ~env:base_env [ "q"; "c"; "demo-q" ]);
    ignore (Bp3_cli.run_captured ~cwd:repo ~env:base_env [ "q"; "demo-q"; "c"; "node-1-first" ]);
    ignore (Bp3_cli.run_captured ~cwd:repo ~env:base_env [ "q"; "demo-q"; "c"; "node-2-second" ]);
    let sha = "1111111111111111111111111111111111111111" in
    seed_handoff ~db ~repo_root:repo ~quest:"demo-q" ~node:"node-1-first" ~sha;
    Grade_fixture.seed_grade ~db ~repo_root:repo ~quest:"demo-q" ~node:"node-1-first" ~verdict:"ship" ~reason:"ok" ();
    seed_handoff ~db ~repo_root:repo ~quest:"demo-q" ~node:"node-2-second" ~sha;
    let pay = Printf.sprintf {|{"cwd":"%s","context_window":{"context_window_size":1048576,"used_percentage":25.0,"total_input_tokens":200000,"total_output_tokens":60000}}|} repo in
    let out1 = (sl ~stdin:pay []).stdout in
    assert_bool ("quest progress: " ^ out1)
      (Util.contains_sub out1 "bp3(repo): demo-q [████░░░░] 1/2 (50%)"
       && Util.contains_sub out1 "2-second (handed_off c1)"
       && Util.contains_sub out1 "ctx 262k/1.0M (25%)");
    (* Local quest.red-ink.json takes precedence for session-less caller *)
    let ri_file = Filename.concat repo "docs/quests/demo-q/quest.red-ink.json" in
    write_file ri_file "{}";
    let out_ri = (sl ~stdin:pay []).stdout in
    assert_bool ("red-ink: " ^ out_ri)
      (Util.contains_sub out_ri "bp3(repo): demo-q [red-ink]" && Util.contains_sub out_ri "ctx 262k/1.0M (25%)");
    Sys.remove ri_file;
    (* Multiple active quests -> WARN *)
    write_file (Filename.concat repo "docs/quests/second-q/quest.json")
      {|{"version":1,"quest":"second-q","status":"active","title":"S","tldr":"t","bump":"minor","chapters":{"nodes":[]}}|} ;
    let out_w = (sl ~stdin:pay []).stdout in
    assert_bool ("multi-active warn: " ^ out_w) (Util.contains_sub out_w "WARN: 2 active quests");
    rm_rf (Filename.concat repo "docs/quests/second-q");
    (* Non-bp3 dir -> ctx only, exit 0; malformed stdin -> fail open exit 0 *)
    let plain = Filename.concat base "plain" in
    Db.mkdir_p plain;
    let r_plain = sl ~stdin:(Printf.sprintf {|{"cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":88.0}}|} plain) [] in
    assert_equal 0 r_plain.exit_code;
    assert_equal "ctx 880k/1.0M (88%)" (String.trim r_plain.stdout);
    let r_broken = sl ~stdin:"{broken" [] in
    assert_equal 0 r_broken.exit_code;
    (* Session isolation: sess-A induct, sess-B red-ink, unbound sess-C idle, traversal idle, legacy sessions/ ignored *)
    write_file (Filename.concat repo "docs/quests/demo-q/quest.json")
      {|{"version":1,"quest":"demo-q","status":"proposed","title":"Demo","tldr":"t","bump":"minor","chapters":{"nodes":[]}}|} ;
    write_file (Filename.concat repo "docs/quests/q-beta/quest.red-ink.json") "{}";
    write_file (Filename.concat repo "docs/quests/stale-q/quest.2b-reviewed.json") "{}";
    let sdir = Filename.concat repo ".git/bp3/session-to-statusline" in
    write_file (Filename.concat sdir "sess-A.json")
      {|{"session_id":"sess-A","target_kind":"quest","quest":"demo-q","map":null,"mode":"induct","desk":null,"red_ink_path":null,"updated_ts":1795640000}|} ;
    write_file (Filename.concat sdir "sess-B.json")
      {|{"session_id":"sess-B","target_kind":"quest","quest":"q-beta","map":null,"mode":"red-ink","desk":null,"red_ink_path":"docs/quests/q-beta/quest.red-ink.json","updated_ts":1795640000}|} ;
    write_file (Filename.concat sdir "sess-QM.json")
      {|{"session_id":"sess-QM","target_kind":"quest","quest":"demo-q","map":"demo-map","mode":"induct","desk":null,"red_ink_path":null,"updated_ts":1795640000}|} ;
    write_file (Filename.concat sdir "sess-trav.json")
      (Printf.sprintf {|{"session_id":"sess-trav","target_kind":"quest","quest":"q-beta","map":null,"mode":"red-ink","desk":"%s","red_ink_path":"../../etc/hosts","updated_ts":1795640000}|} repo);
    write_file (Filename.concat sdir "sess-gone.json")
      (Printf.sprintf {|{"session_id":"sess-gone","target_kind":"quest","quest":"q-beta","map":null,"mode":"red-ink","desk":"%s/no-such-desk","red_ink_path":"docs/quests/q-beta/quest.red-ink.json","updated_ts":1795640000}|} base);
    write_file (Filename.concat repo ".git/bp3/sessions/sess-legacy.json")
      {|{"session_id":"sess-legacy","quest":"demo-q","mode":"induct"}|} ;
    let run_sid sid = (sl ~stdin:(Printf.sprintf {|{"session_id":"%s","cwd":"%s","context_window":{"context_window_size":1000000,"used_percentage":20.0}}|} sid repo) []).stdout in
    assert_bool "sess-A" (Util.contains_sub (run_sid "sess-A") "bp3(repo): demo-q [████░░░░] 1/2 (50%)");
    assert_bool "sess-B" (Util.contains_sub (run_sid "sess-B") "bp3(repo): q-beta [red-ink]");
    assert_bool "sess-C idle" (Util.contains_sub (run_sid "sess-C") "bp3(repo): idle");
    assert_bool "../evil idle" (Util.contains_sub (run_sid "../evil") "bp3(repo): idle");
    assert_bool "traversal red_ink_path idle" (Util.contains_sub (run_sid "sess-trav") "bp3(repo): idle");
    assert_bool "missing desk fails closed" (Util.contains_sub (run_sid "sess-gone") "bp3(repo): idle");
    assert_bool "legacy sessions/ ignored" (Util.contains_sub (run_sid "sess-legacy") "bp3(repo): idle");
    assert_bool "map breadcrumb" (Util.contains_sub (run_sid "sess-QM") "bp3(repo): map:demo-map > demo-q [████░░░░] 1/2 (50%)");
    (* transcript_path fallback resolves sess-A *)
    let tx_out = (sl ~stdin:(Printf.sprintf {|{"transcript_path":"/x/brain/sess-A/.system_generated/logs/transcript.jsonl","cwd":"%s"}|} repo) []).stdout in
    assert_bool "transcript_path" (Util.contains_sub tx_out "bp3(repo): demo-q [████░░░░] 1/2 (50%)");
    (* backpack.json#repo overrides directory basename *)
    write_file (Filename.concat repo "backpack.json") {|{"version":1,"repo":"predictor","lifecycle":"alpha"}|};
    assert_bool "backpack repo name" (Util.contains_sub (run_sid "sess-C") "bp3(predictor): idle");
    (* Canceling quest via bp3 q d drops bound session immediately to idle *)
    ignore (Bp3_cli.run_captured ~cwd:repo ~env:base_env [ "q"; "d"; "demo-q"; "--reason"; "abort" ]);
    assert_bool "canceled quest idle" (Util.contains_sub (run_sid "sess-A") "bp3(predictor): idle");
    (* Map progress bar + blocked + landed invalidation *)
    write_file (Filename.concat repo "docs/quests/mq1/quest.json") {|{"version":1,"quest":"mq1","status":"proposed","title":"M1","tldr":"t","bump":"patch","chapters":{"nodes":[]}}|};
    write_file (Filename.concat repo "docs/quests/mq2/quest.json") {|{"version":1,"quest":"mq2","status":"proposed","title":"M2","tldr":"t","bump":"patch","chapters":{"nodes":[]}}|};
    write_file (Filename.concat repo "docs/quests/mq3/quest.json") {|{"version":1,"quest":"mq3","status":"proposed","title":"M3","tldr":"t","bump":"patch","chapters":{"nodes":[]}}|};
    write_file (Filename.concat repo "docs/maps/demo-map/map.json")
      {|{"version":1,"id":"demo-map","title":"Demo Map","tldr":"t","context":"c","status":"active","tracks":[{"id":"core","title":"Core"}],"quests":[{"slug":"mq1","track":"core","summary":"1","depends_on":[],"owns":["a"]},{"slug":"mq2","track":"core","summary":"2","depends_on":[],"owns":["b"]},{"slug":"mq3","track":"core","summary":"3","depends_on":["mq1"],"owns":["c"]}]}|} ;
    write_file (Filename.concat repo ".git/refs/heads/map/demo-map") (sha ^ "\n");
    ignore (Bp3_cli.run_captured ~cwd:repo ~env:base_env [ "q"; "c"; "mq1" ]);
    ignore (Bp3_cli.run_captured ~cwd:repo ~env:base_env [ "q"; "mq1"; "c"; "n1"; "--kind"; "direct" ]);
    seed_handoff ~db ~repo_root:repo ~quest:"mq1" ~node:"n1" ~sha;
    Db.with_db ~path:db (fun conn ->
      Db.exec_params conn "UPDATE nodes SET state='landed' WHERE quest='mq1' AND node='n1';" []);
    ignore (Bp3_cli.run_captured ~cwd:repo ~env:base_env [ "q"; "c"; "mq2" ]);
    ignore (Bp3_cli.run_captured ~cwd:repo ~env:base_env [ "q"; "mq2"; "c"; "n1" ]);
    write_file (Filename.concat sdir "ms1.json")
      {|{"session_id":"ms1","target_kind":"map","quest":null,"map":"demo-map","mode":"map","desk":null,"red_ink_path":null,"updated_ts":1796100000}|} ;
    let m_out = run_sid "ms1" in
    assert_bool ("map progress: " ^ m_out)
      (Util.contains_sub m_out "bp3(predictor): map:demo-map [███░░░░░] 1/3 (33%) | W1: 1 active, 1 in-map | ctx 200k/1.0M (20%)");
    seed_block ~db ~repo_root:repo ~quest:"mq2" ~node:"n1" ~reason:"wait";
    let m_blk = run_sid "ms1" in
    assert_bool ("map blocked: " ^ m_blk)
      (Util.contains_sub m_blk "bp3(predictor): map:demo-map [███░░░░░] 1/3 (33%) | W1: 1 blocked, 1 in-map");
    write_file (Filename.concat repo "docs/maps/demo-map/map.json")
      {|{"version":1,"id":"demo-map","title":"Demo Map","tldr":"t","context":"c","status":"landed","tracks":[{"id":"core","title":"Core"}],"quests":[{"slug":"mq1","track":"core","summary":"1","depends_on":[],"owns":["a"]}]}|} ;
    assert_bool "landed map idle" (Util.contains_sub (run_sid "ms1") "bp3(predictor): idle"))

(* ---------- 3. Pi single-call `--format json` snapshot parity ---------- *)

let case_json_snapshot_for_pi _ =
  with_tmp "bp3-st-json-" (fun base ->
    let repo = Filename.concat base "repo" in
    let db = Filename.concat base "bp3.sqlite" in
    let home = Filename.concat base "home" in
    let desk_dir = Filename.concat base "desks/quests/q-live" in
    ignore (Grade_fixture.init_git_repo ~repo_name:"pi-proj" repo);
    Db.mkdir_p home;
    Db.mkdir_p desk_dir;
    write_file (Filename.concat repo "backpack.json") {|{"version":1,"repo":"pi-proj","lifecycle":"alpha"}|};
    write_file (Filename.concat repo "src/core.ml") "let x = 1\n";
    write_file (Filename.concat repo "docs/quests/q-live/quest.json")
      {|{"version":1,"quest":"q-live","status":"proposed","title":"Live","tldr":"Test Pi json.","bump":"minor","lifecycle":"alpha","chapters":{"shape":{"problem":"p","goal":"g","demo":["d"],"success_picture":["s"],"preflight_research":{"mode":"full","summary":"s","files_read":["src/core.ml"],"sota_refs":[{"source":"u","takeaway":"t"}]}},"scope":{"in":["a"],"out":["b"]},"design":{"layout":["src/core.ml"],"names":["a.1"],"concepts":["c"],"alternatives_considered":[{"option":"o","why_rejected":"r"}]},"nodes":[{"id":"n1","node":"a.1","title":"t","tldr":"Test node tldr for check.","kind":"code","lane":"standard","intent":"i","output":"src/core.ml","acceptance":{"objective":"o","prove_by":["make check"],"done_when":"ok"}}]}}|} ;
    write_file (Filename.concat repo "docs/maps/m-live/map.json")
      {|{"version":1,"id":"m-live","title":"Live Map","tldr":"t","context":"c","status":"proposed","lifecycle":"alpha","tracks":[{"id":"core","title":"Core"}],"quests":[{"slug":"q-live","track":"core","summary":"Live","owns":["src/core.ml"]}]}|} ;
    ignore (Grade_fixture.git_commit_all repo "commit map");
    let env = [
      ("BP3_DB", db); ("BP3_ROOT", repo); ("HOME", home);
      ("BP3_HARNESS", "pi"); ("BP3_MODEL", "test");
    ] in
    (* Never creates DB before any write *)
    let j0 = Bp3_cli.run_captured ~cwd:repo ~env [ "harness"; "statusline"; "--format"; "json"; "--cwd"; repo ] in
    assert_equal 0 j0.exit_code;
    assert_bool "json did not create DB" (not (Sys.file_exists db));
    let p0 = Yojson.Safe.from_string j0.stdout in
    assert_equal (true, repo, "pi-proj", true, [], `Null, `Null, `Null)
      (p0 |> member "ok" |> to_bool,
       p0 |> member "repo_root" |> to_string,
       p0 |> member "repo_name" |> to_string,
       p0 |> member "has_backpack" |> to_bool,
       p0 |> member "desks" |> to_list,
       p0 |> member "quest",
       p0 |> member "map",
       p0 |> member "red_ink");
    (* Populate quest, desk row, active map, and open red-ink session *)
    ignore (Bp3_cli.run_captured ~cwd:repo ~env [ "q"; "c"; "q-live" ]);
    ignore (Bp3_cli.run_captured ~cwd:repo ~env [ "q"; "q-live"; "c"; "n1" ]);
    ignore (Bp3_cli.run_captured ~cwd:repo ~env [ "map"; "start"; "m-live" ]);
    ignore (Bp3_cli.run_captured ~cwd:repo ~env [ "red-ink"; "start"; "--quest"; "q-live" ]);
    ignore (Bp3_cli.run_captured ~cwd:repo ~env [ "red-ink"; "tick"; "q-live" ]);
    Db.with_db ~path:db (fun conn ->
      let rid = Repo_store.resolve_repo_id_for_write_in conn ~db_path:db repo in
      Db.exec_params conn
        "INSERT INTO desks (repo_id, run_id, kind, quest, node, path, ref_name, detached, created_ts) \
         VALUES (?, 'quest-q-live', 'quest', 'q-live', '(quest)', ?, 'quest/q-live', 0, 1796100000);"
        [ Sqlite3.Data.INT (Int64.of_int rid); Sqlite3.Data.TEXT desk_dir ]);
    let j1 = Bp3_cli.run_captured ~cwd:repo ~env [ "harness"; "statusline"; "--format"; "json" ] in
    assert_equal 0 j1.exit_code;
    let p1 = Yojson.Safe.from_string j1.stdout in
    assert_equal true (p1 |> member "ok" |> to_bool);
    assert_equal repo (p1 |> member "repo_root" |> to_string);
    assert_equal "pi-proj" (p1 |> member "repo_name" |> to_string);
    assert_equal 1 (List.length (p1 |> member "desks" |> to_list));
    assert_equal "q-live" (p1 |> member "quest" |> member "quest" |> to_string);
    assert_equal [ "n1" ] (p1 |> member "quest" |> member "ready" |> to_list |> List.map to_string);
    let n1 = List.hd (p1 |> member "quest" |> member "nodes" |> to_list) in
    assert_equal ("n1", "todo") (n1 |> member "node" |> to_string, n1 |> member "state" |> to_string);
    assert_bool "legal_edges populated" (List.mem "handoff" (n1 |> member "legal_edges" |> to_list |> List.map to_string));
    assert_equal ("m-live", "active", 1)
      (p1 |> member "map" |> member "map" |> member "id" |> to_string,
       p1 |> member "map" |> member "map" |> member "status" |> to_string,
       p1 |> member "map" |> member "wave" |> to_int);
    assert_equal ("q-live", "shape", 1, "clear")
      (p1 |> member "red_ink" |> member "target_slug" |> to_string,
       p1 |> member "red_ink" |> member "current_slice" |> to_string,
       p1 |> member "red_ink" |> member "turns_in_slice" |> to_int,
       p1 |> member "red_ink" |> member "breaker_state" |> to_string);
    (* 5 ticks -> warn; 2 pivots -> pause_and_reflect + ANSI PAUSE badge; resume -> clear; 2x back -> pause_and_reflect *)
    for _ = 2 to 5 do
      ignore (Bp3_cli.run_captured ~cwd:repo ~env [ "red-ink"; "tick"; "q-live" ])
    done;
    let p_warn = Yojson.Safe.from_string (Bp3_cli.run_captured ~cwd:repo ~env [ "harness"; "statusline"; "--format"; "json" ]).stdout in
    assert_equal (5, "warn")
      (p_warn |> member "red_ink" |> member "turns_in_slice" |> to_int,
       p_warn |> member "red_ink" |> member "breaker_state" |> to_string);
    ignore (Bp3_cli.run_captured ~cwd:repo ~env [ "red-ink"; "finish"; "q-live"; "--cancel" ]);
    ignore (Bp3_cli.run_captured ~cwd:repo ~env [ "red-ink"; "start"; "--quest"; "q-live" ]);
    ignore (Bp3_cli.run_captured ~cwd:repo ~env [ "red-ink"; "tick"; "q-live"; "--pivot"; "pivot 1" ]);
    ignore (Bp3_cli.run_captured ~cwd:repo ~env [ "red-ink"; "tick"; "q-live"; "--pivot"; "pivot 2" ]);
    let p_piv = Yojson.Safe.from_string (Bp3_cli.run_captured ~cwd:repo ~env [ "harness"; "statusline"; "--format"; "json" ]).stdout in
    assert_equal (2, "pause_and_reflect")
      (p_piv |> member "red_ink" |> member "turns_in_slice" |> to_int,
       p_piv |> member "red_ink" |> member "breaker_state" |> to_string);
    let ansi_piv = (Bp3_cli.run_captured ~cwd:repo ~env:(("NO_COLOR", "1") :: ("BP3_STATUSLINE_WIDTH", "0") :: env)
      ~stdin:(Printf.sprintf {|{"cwd":"%s"}|} repo) [ "harness"; "statusline" ]).stdout in
    assert_bool ("pivot PAUSE badge: " ^ ansi_piv) (Util.contains_sub ansi_piv "[red-ink shape t2 PAUSE]");
    ignore (Bp3_cli.run_captured ~cwd:repo ~env [ "red-ink"; "resume"; "q-live"; "--diagnosis"; "ok"; "--owner-quote"; "continue" ]);
    ignore (Bp3_cli.run_captured ~cwd:repo ~env [ "red-ink"; "advance"; "q-live"; "--owner-quote"; "lgtm shape" ]);
    ignore (Bp3_cli.run_captured ~cwd:repo ~env [ "red-ink"; "back"; "q-live"; "--to"; "shape"; "--reason"; "osc1" ]);
    ignore (Bp3_cli.run_captured ~cwd:repo ~env [ "red-ink"; "advance"; "q-live"; "--owner-quote"; "lgtm shape 2" ]);
    ignore (Bp3_cli.run_captured ~cwd:repo ~env [ "red-ink"; "back"; "q-live"; "--to"; "shape"; "--reason"; "osc2" ]);
    let p_osc = Yojson.Safe.from_string (Bp3_cli.run_captured ~cwd:repo ~env [ "harness"; "statusline"; "--format"; "json" ]).stdout in
    assert_equal "pause_and_reflect" (p_osc |> member "red_ink" |> member "breaker_state" |> to_string);
    (* Multiple concurrent open red-ink sessions -> red_ink: null matching bp3 red-ink status E_CONFLICT *)
    ignore (Bp3_cli.run_captured ~cwd:repo ~env [ "red-ink"; "start"; "--map"; "m-live"; "--map-only" ]);
    let p_multi = Yojson.Safe.from_string (Bp3_cli.run_captured ~cwd:repo ~env [ "harness"; "statusline"; "--format"; "json" ]).stdout in
    assert_equal `Null (p_multi |> member "red_ink");
    (* Outside git repo returns ok:false, exit 0 *)
    let nogit = Filename.concat base "nogit" in
    Db.mkdir_p nogit;
    let j_no = Bp3_cli.run_captured ~cwd:nogit ~env [ "harness"; "statusline"; "--format"; "json"; "--cwd"; nogit ] in
    assert_equal 0 j_no.exit_code;
    assert_equal false (Yojson.Safe.from_string j_no.stdout |> member "ok" |> to_bool))

let () =
  run_test_tt_main
    ("statusline" >::: [
       "case_pure_helpers_and_parsers" >:: case_pure_helpers_and_parsers;
       "case_width_truncation_tiers" >:: case_width_truncation_tiers;
       "case_ansi_cli_full_matrix" >:: case_ansi_cli_full_matrix;
       "case_json_snapshot_for_pi" >:: case_json_snapshot_for_pi;
     ])
