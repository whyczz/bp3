(* Zero-fork in-process CLI/SQLite/FSM test matrices migrated from
   test/{ready,blocked,diagram,scratchpad,red-ink,pass}.sh via Bp3_cli.run_captured.
   Every test runs in-process on pure-FS .git/HEAD stubs with zero git/bp3/jq subprocesses. *)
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

let rec mkdir_p path =
  if path = "" || path = "/" || path = "." then ()
  else if not (Sys.file_exists path) then begin
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let write_file path content =
  mkdir_p (Filename.dirname path);
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () -> output_string oc content)

let read_file path =
  let ic = open_in_bin path in
  Fun.protect ~finally:(fun () -> close_in ic) (fun () ->
    really_input_string ic (in_channel_length ic))

let with_tmp prefix f =
  let dir = Filename.temp_file prefix "" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> f (Unix.realpath dir))

let init_fake_repo ?(max_cycles = 1) dir =
  mkdir_p (Filename.concat dir ".git/refs/heads");
  mkdir_p (Filename.concat dir "plans");
  write_file (Filename.concat dir ".git/HEAD") "ref: refs/heads/master\n";
  write_file (Filename.concat dir ".git/refs/heads/master")
    "0123456789abcdef0123456789abcdef01234567\n";
  write_file (Filename.concat dir "plans/default.yaml")
    (Printf.sprintf "goal_type: default\nmax_cycles: %d\ngrade:\n  required: true\n" max_cycles);
  write_file (Filename.concat dir "plans/manual.yaml")
    (Printf.sprintf "goal_type: manual\nmax_cycles: %d\ngrade:\n  required: true\nland: manual\n" max_cycles)

let parse_json label raw =
  try Yojson.Safe.from_string raw
  with Yojson.Json_error msg ->
    assert_failure (Printf.sprintf "%s: invalid JSON (%s): %s" label msg raw)

let cli_ok ~cwd ~env ?stdin args =
  let run a = Bp3_cli.run_captured ~cwd ~env ?stdin a in
  let r = Grade_fixture.run_grade ~run args in
  if r.exit_code <> 0 then
    assert_failure (Printf.sprintf "cli [%s] exit=%d stdout=%s stderr=%s"
      (String.concat " " args) r.exit_code r.stdout r.stderr);
  r

let cli_json ~cwd ~env ?stdin args =
  let r = cli_ok ~cwd ~env ?stdin args in
  parse_json (String.concat " " args) r.stdout

let cli_err ~cwd ~env ?stdin ~want_rc args =
  let r = Bp3_cli.run_captured ~cwd ~env ?stdin args in
  assert_equal ~printer:string_of_int ~msg:(String.concat " " args ^ " stderr=" ^ r.stderr ^ " stdout=" ^ r.stdout)
    want_rc r.exit_code;
  let body = if String.trim r.stdout <> "" then r.stdout else r.stderr in
  parse_json (String.concat " " args) body

let seed_event ~db ~repo_root ~quest ~node ~edge ~from_st ~to_st ~cycle
    ?(commit = None) ?(verdict = None) ?(reason = "seed") ?(ts = "2026-01-01T00:00:00Z")
    ?(checkpoint = None) ?(extra = []) () =
  Db.with_db ~path:db (fun conn ->
    let repo_id = Repo_store.resolve_repo_id_for_write_in conn ~db_path:db repo_root in
    let nrow = Option.get (Store_db.get_node_in conn ~repo_id ~quest ~node) in
    let ev : Store_db.new_event = {
      ne_ts = ts; ne_edge = edge; ne_from_st = from_st; ne_to_st = to_st;
      ne_cycle = cycle; ne_commit_sha = commit; ne_verdict = verdict;
      ne_reason = reason; ne_harness = "muse-code"; ne_model = "test-model";
      ne_decider = "agent"; ne_bp3_version = "0.2.0"; ne_run_id = "";
      ne_checkpoint = checkpoint; ne_extra = extra;
    } in
    let res = match commit with
      | Some c -> Store_db.append_node_event_in conn ~repo_id ~quest ~node
          ~expect_seq:nrow.n_seq ~next_state:to_st ~next_cycle:cycle ~next_last_commit:c ~event:ev ()
      | None -> Store_db.append_node_event_in conn ~repo_id ~quest ~node
          ~expect_seq:nrow.n_seq ~next_state:to_st ~next_cycle:cycle ~event:ev () in
    match res with Ok _ -> () | Error _ -> assert_failure "seed_event failed")

let ledger_count ~db ~quest ~node =
  Db.with_db ~path:db (fun conn ->
    Db.query_int conn
      "SELECT COUNT(*) FROM ledger_events WHERE quest = ? AND node = ?;"
      [ Sqlite3.Data.TEXT quest; Sqlite3.Data.TEXT node ])

let last_ledger_row ~db ~quest ~node =
  Db.with_db ~path:db (fun conn ->
    match Db.query_rows conn
      "SELECT edge, from_st, to_st, cycle, extra_json FROM ledger_events \
       WHERE quest = ? AND node = ? ORDER BY id DESC LIMIT 1;"
      [ Sqlite3.Data.TEXT quest; Sqlite3.Data.TEXT node ] with
    | row :: _ ->
        (Db.data_to_str row.(0), Db.data_to_str row.(1), Db.data_to_str row.(2),
         Db.data_to_int row.(3), Yojson.Safe.from_string (Db.data_to_str row.(4)))
    | [] -> assert_failure ("no ledger rows for " ^ quest ^ "/" ^ node))

(* ---------- 1. ready.sh matrix ---------- *)
let case_ready_doors_matrix _ =
  with_tmp "bp3-cli-ready-" (fun base ->
    let repo = Filename.concat base "repo" in
    let db = Filename.concat base "bp3.sqlite" in
    let home = Filename.concat base "home" in
    ignore (Grade_fixture.init_git_repo ~max_cycles:1 ~repo_name:"ready-fx" repo);
    mkdir_p home;
    let env = [
      ("BP3_DB", db); ("BP3_ROOT", repo); ("HOME", home);
      ("BP3_DESKS_DIR", Filename.concat base "desks");
      ("BP3_HARNESS", "muse-code"); ("BP3_MODEL", "test-model"); ("BP3_DECIDER", "");
    ] in
    let qj args = cli_json ~cwd:repo ~env ("q" :: args) in
    let qerr ~want_rc args = cli_err ~cwd:repo ~env ~want_rc ("q" :: args) in
    (* Diamond: deps declared, waves, ready, setup=[] compat *)
    ignore (qj [ "c"; "sched" ]);
    write_file (Filename.concat repo "a.txt") "a\n";
    let sha_a = Grade_fixture.git_commit_all repo "a" in
    write_file (Filename.concat repo "b.txt") "b\n";
    let sha_b = Grade_fixture.git_commit_all repo "b" in
    ignore (qj [ "sched"; "c"; "na" ]);
    ignore (qj [ "sched"; "c"; "nb" ]);
    ignore (qj [ "sched"; "c"; "nd" ]);
    let nc = qj [ "sched"; "c"; "nc"; "--depends-on"; "na,nb" ] in
    assert_equal [ "na"; "nb" ] (nc |> member "deps" |> to_list |> List.map to_string);
    let ncr = qj [ "sched"; "r"; "nc" ] in
    assert_equal [ "na"; "nb" ] (ncr |> member "deps" |> to_list |> List.map to_string);
    assert_equal "todo" (ncr |> member "state" |> to_string);
    let roll = qj [ "r"; "sched" ] in
    assert_equal [ [ "na"; "nb"; "nd" ]; [ "nc" ] ]
      (roll |> member "ready_set_waves" |> to_list |> List.map (fun w -> to_list w |> List.map to_string));
    assert_equal [ "na"; "nb"; "nd" ] (roll |> member "ready" |> to_list |> List.map to_string);
    assert_equal [] (roll |> member "starved" |> to_list);
    assert_equal [] (roll |> member "setup" |> to_list);
    assert_bool "no W_SETUP_SLOW"
      (match roll |> member "warnings" with
       | `Null -> true
       | `List xs -> not (List.exists (function
           | `String s -> s = "W_SETUP_SLOW"
           | `Assoc _ as o -> Util.get_str o "code" "" = "W_SETUP_SLOW"
           | _ -> false) xs)
       | _ -> true);
    (* Land na & nb via CLI handoff + CLI grade (auto-lands) -> nc & nd become ready *)
    ignore (qj [ "sched"; "u"; "na"; "handoff"; "--commit"; sha_a; "--reason"; "work" ]);
    ignore (qj [ "sched"; "u"; "nb"; "handoff"; "--commit"; sha_b; "--reason"; "work" ]);
    assert_equal "landed" (qj [ "sched"; "u"; "na"; "grade"; "--verdict"; "ship"; "--reason"; "ok" ] |> member "state" |> to_string);
    assert_equal "landed" (qj [ "sched"; "u"; "nb"; "grade"; "--verdict"; "ship"; "--reason"; "ok" ] |> member "state" |> to_string);
    let roll2 = qj [ "r"; "sched" ] in
    assert_equal [ "nc"; "nd" ] (roll2 |> member "ready" |> to_list |> List.map to_string);
    assert_equal [ [ "nc"; "nd" ] ]
      (roll2 |> member "ready_set_waves" |> to_list |> List.map (fun w -> to_list w |> List.map to_string));
    (* Cycle refused at write time (chain, self, unknown dep) *)
    ignore (qj [ "sched"; "c"; "nx" ]);
    ignore (qj [ "sched"; "dep"; "nx"; "--depends-on"; "nc"; "--reason"; "chain" ]);
    let before_nc = ledger_count ~db ~quest:"sched" ~node:"nc" in
    let cyc = qerr ~want_rc:1 [ "sched"; "dep"; "nc"; "--depends-on"; "nx"; "--reason"; "loop" ] in
    assert_equal "E_DEP_CYCLE" (cyc |> member "error" |> member "code" |> to_string);
    let cyc_nodes = cyc |> member "error" |> member "facts" |> member "cycle" |> to_list |> List.map to_string in
    assert_bool "cycle names nc and nx" (List.mem "nc" cyc_nodes && List.mem "nx" cyc_nodes);
    assert_equal before_nc (ledger_count ~db ~quest:"sched" ~node:"nc");
    let self_cyc = qerr ~want_rc:1 [ "sched"; "dep"; "na"; "--depends-on"; "na"; "--reason"; "self" ] in
    assert_equal "E_DEP_CYCLE" (self_cyc |> member "error" |> member "code" |> to_string);
    let unk = qerr ~want_rc:2 [ "sched"; "c"; "ghost"; "--depends-on"; "nope" ] in
    assert_equal "E_NOT_FOUND" (unk |> member "error" |> member "code" |> to_string);
    (* Mutable-but-logged dep edits: todo and mid-flight handed_off *)
    let d_ed = qj [ "sched"; "dep"; "nd"; "--depends-on"; "na"; "--reason"; "nd waits for na" ] in
    assert_equal [ "na" ] (d_ed |> member "deps" |> to_list |> List.map to_string);
    let (e1, f1, t1, _c1, ex1) = last_ledger_row ~db ~quest:"sched" ~node:"nd" in
    assert_equal ("dep", "todo", "todo") (e1, f1, t1);
    assert_equal [ "na" ] (ex1 |> member "depends_on" |> to_list |> List.map to_string);
    seed_event ~db ~repo_root:repo ~quest:"sched" ~node:"nd" ~edge:"handoff" ~from_st:"todo" ~to_st:"handed_off" ~cycle:1 ~commit:(Some sha_a) ();
    let d_mf = qj [ "sched"; "dep"; "nd"; "--depends-on"; "nb"; "--reason"; "mid-flight swap" ] in
    assert_equal "handed_off" (d_mf |> member "state" |> to_string);
    assert_equal [ "nb" ] (d_mf |> member "deps" |> to_list |> List.map to_string);
    let (e2, f2, t2, c2, ex2) = last_ledger_row ~db ~quest:"sched" ~node:"nd" in
    assert_equal ("dep", "handed_off", "handed_off", 1) (e2, f2, t2, c2);
    assert_equal [ "nb" ] (ex2 |> member "depends_on" |> to_list |> List.map to_string);
    (* Blocked blast radius: starved dependents, independents ready *)
    ignore (qj [ "c"; "blast" ]);
    ignore (qj [ "blast"; "c"; "bx" ]);
    ignore (qj [ "blast"; "c"; "bw" ]);
    ignore (qj [ "blast"; "c"; "by"; "--depends-on"; "bx" ]);
    ignore (qj [ "blast"; "c"; "bz"; "--depends-on"; "by" ]);
    seed_event ~db ~repo_root:repo ~quest:"blast" ~node:"bx" ~edge:"block" ~from_st:"todo" ~to_st:"blocked" ~cycle:1 ~reason:"choose storage" ();
    let br = qj [ "r"; "blast" ] in
    assert_equal [ "bw" ] (br |> member "ready" |> to_list |> List.map to_string);
    let st0 = List.hd (br |> member "starved" |> to_list) in
    assert_equal "bx" (st0 |> member "blocked" |> to_string);
    assert_equal [ "by"; "bz" ] (st0 |> member "starved" |> to_list |> List.map to_string);
    assert_equal 1 (List.length (List.filter (fun x -> x |> member "node" |> to_string = "bx") (br |> member "inbox" |> to_list)));
    (* Derived timing from ledger timestamps + read-only *)
    ignore (qj [ "c"; "timing" ]);
    ignore (qj [ "timing"; "c"; "tm" ]);
    Db.with_db ~path:db (fun conn ->
      Db.exec_params conn "DELETE FROM ledger_events WHERE quest = 'timing' AND node = 'tm';" [];
      Db.exec_params conn "UPDATE nodes SET seq = 0, state = 'todo', cycle = 1 WHERE quest = 'timing' AND node = 'tm';" []);
    seed_event ~db ~repo_root:repo ~quest:"timing" ~node:"tm" ~edge:"create" ~from_st:"" ~to_st:"todo" ~cycle:1 ~ts:"2026-01-01T00:00:00Z" ~extra:[("node_type", `String "default")] ();
    seed_event ~db ~repo_root:repo ~quest:"timing" ~node:"tm" ~edge:"handoff" ~from_st:"todo" ~to_st:"handed_off" ~cycle:1 ~commit:(Some sha_a) ~ts:"2026-01-01T00:10:00Z" ();
    seed_event ~db ~repo_root:repo ~quest:"timing" ~node:"tm" ~edge:"grade" ~from_st:"handed_off" ~to_st:"handed_off" ~cycle:1 ~commit:(Some sha_a) ~verdict:(Some "ship") ~ts:"2026-01-01T00:20:00Z" ();
    seed_event ~db ~repo_root:repo ~quest:"timing" ~node:"tm" ~edge:"verify" ~from_st:"handed_off" ~to_st:"approved" ~cycle:1 ~commit:(Some sha_a) ~verdict:(Some "pass") ~ts:"2026-01-01T00:30:00Z" ();
    seed_event ~db ~repo_root:repo ~quest:"timing" ~node:"tm" ~edge:"land" ~from_st:"approved" ~to_st:"landed" ~cycle:1 ~commit:(Some sha_a) ~ts:"2026-01-01T00:51:00Z" ();
    let tm = qj [ "timing"; "r"; "tm" ] in
    assert_equal "landed" (tm |> member "state" |> to_string);
    assert_equal 600 (tm |> member "timing" |> member "wait_s" |> to_int);
    assert_equal 2460 (tm |> member "timing" |> member "wall_s" |> to_int);
    assert_equal 600 (tm |> member "timing" |> member "dwell_s" |> member "todo" |> to_int);
    assert_equal 1200 (tm |> member "timing" |> member "dwell_s" |> member "handed_off" |> to_int);
    assert_equal 1260 (tm |> member "timing" |> member "dwell_s" |> member "approved" |> to_int);
    assert_equal 1 (tm |> member "timing" |> member "cycles" |> to_int);
    let before_tm = ledger_count ~db ~quest:"timing" ~node:"tm" in
    let tr = qj [ "r"; "timing" ] in
    assert_equal 2460 (List.hd (tr |> member "nodes" |> to_list) |> member "timing" |> member "wall_s" |> to_int);
    assert_equal before_tm (ledger_count ~db ~quest:"timing" ~node:"tm");
    (* Serial land (land: manual) *)
    ignore (qj [ "c"; "serial"; "--type"; "manual" ]);
    ignore (qj [ "serial"; "c"; "sl-a" ]);
    ignore (qj [ "serial"; "c"; "sl-b" ]);
    ignore (qj [ "serial"; "u"; "sl-a"; "handoff"; "--commit"; sha_b; "--reason"; "work" ]);
    ignore (qj [ "serial"; "u"; "sl-b"; "handoff"; "--commit"; sha_b; "--reason"; "work" ]);
    assert_equal "approved" (qj [ "serial"; "u"; "sl-a"; "grade"; "--verdict"; "ship"; "--reason"; "ok" ] |> member "state" |> to_string);
    assert_equal "approved" (qj [ "serial"; "u"; "sl-b"; "grade"; "--verdict"; "ship"; "--reason"; "ok" ] |> member "state" |> to_string);
    assert_equal "landed" (qj [ "serial"; "u"; "sl-a"; "land"; "--reason"; "first" ] |> member "state" |> to_string);
    assert_equal "approved" (qj [ "serial"; "r"; "sl-b" ] |> member "state" |> to_string);
    assert_equal "landed" (qj [ "serial"; "u"; "sl-b"; "land"; "--reason"; "second" ] |> member "state" |> to_string);
    (* Help doors *)
    let dh = (cli_ok ~cwd:repo ~env [ "q"; "sched"; "dep"; "-h" ]).stdout in
    assert_bool "dep -h names --depends-on and E_DEP_CYCLE"
      (Util.contains_sub dh "--depends-on" && Util.contains_sub dh "E_DEP_CYCLE");
    let nh = (cli_ok ~cwd:repo ~env [ "q"; "sched"; "-h" ]).stdout in
    assert_bool "node -h names dep and --depends-on"
      (Util.contains_sub nh "dep" && Util.contains_sub nh "--depends-on");
    (* Quest-level deps + cross-repo deps (<repo>:<slug>) with human-gate approve *)
    let sib = Filename.concat base "exp-sib" in
    ignore (Grade_fixture.init_git_repo ~repo_name:"exp-sib" sib);
    write_file (Filename.concat sib "docs/quests/sib-landed/quest.json")
      {|{"version":1,"quest":"sib-landed","status":"landed","title":"Landed","tldr":"Landed","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    write_file (Filename.concat sib "docs/quests/sib-wip/quest.json")
      {|{"version":1,"quest":"sib-wip","status":"proposed","title":"WIP","tldr":"WIP","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    write_file (Filename.concat sib "docs/maps/sib-map-landed/map.json")
      {|{"version":1,"id":"sib-map-landed","title":"Sib Map","tldr":"Sib Map","context":"c","status":"landed","tracks":[{"id":"t","title":"T"}],"quests":[{"slug":"sq1","track":"t","summary":"s","owns":["a"]}]}|} ;
    ignore (cli_json ~cwd:repo ~env [ "repo"; "add"; sib; "--name"; "exp-sib" ]);
    ignore (qj [ "c"; "qx-cli"; "--depends-on"; "exp-sib:sib-landed" ]);
    assert_equal "E_USAGE" (qerr ~want_rc:2 [ "c"; "qx-bad"; "--depends-on"; "bad:ref:extra" ] |> member "error" |> member "code" |> to_string);
    write_file (Filename.concat repo "docs/quests/qx-ok/quest.json")
      {|{"version":1,"quest":"qx-ok","status":"proposed","title":"OK","tldr":"OK","bump":"patch","lifecycle":"alpha","depends_on":["exp-sib:sib-landed","exp-sib:sib-map-landed"],"chapters":{"nodes":[{"id":"g1","title":"G1","kind":"human-gate","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    write_file (Filename.concat repo "docs/quests/qx-wait/quest.json")
      {|{"version":1,"quest":"qx-wait","status":"proposed","title":"Wait","tldr":"Wait","bump":"patch","lifecycle":"alpha","depends_on":["exp-sib:sib-wip"],"chapters":{"nodes":[{"id":"g1","title":"G1","kind":"human-gate","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    ignore (Grade_fixture.git_commit_all repo "add qx books");
    ignore (qj [ "c"; "--file"; "docs/quests/qx-ok/quest.json" ]);
    ignore (qj [ "c"; "--file"; "docs/quests/qx-wait/quest.json" ]);
    let human_env = ("BP3_DECIDER", "human") :: List.remove_assoc "BP3_DECIDER" env in
    assert_equal "landed" (cli_json ~cwd:repo ~env:human_env [ "q"; "qx-ok"; "approve"; "g1"; "--reason"; "ok" ] |> member "state" |> to_string);
    let blocked_app = cli_err ~cwd:repo ~env:human_env ~want_rc:1 [ "q"; "qx-wait"; "approve"; "g1"; "--reason"; "too early" ] in
    assert_equal "E_DEPENDENCY" (blocked_app |> member "error" |> member "code" |> to_string);
    assert_equal [ "exp-sib:sib-wip" ] (blocked_app |> member "error" |> member "facts" |> member "blocked_by" |> to_list |> List.map to_string);
    write_file (Filename.concat sib "docs/quests/sib-wip/quest.json")
      {|{"version":1,"quest":"sib-wip","status":"landed","title":"WIP","tldr":"WIP","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"N1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ;
    assert_equal "landed" (cli_json ~cwd:repo ~env:human_env [ "q"; "qx-wait"; "approve"; "g1"; "--reason"; "unblocked" ] |> member "state" |> to_string))

(* ---------- 2. blocked.sh matrix ---------- *)
let case_blocked_doors_matrix _ =
  with_tmp "bp3-cli-blocked-" (fun base ->
    let repo = Filename.concat base "repo" in
    let db = Filename.concat base "bp3.sqlite" in
    let home = Filename.concat base "home" in
    let sha1 = Grade_fixture.init_git_repo ~max_cycles:1 ~repo_name:"blk-fx" repo in
    mkdir_p home;
    let env = [
      ("BP3_DB", db); ("BP3_ROOT", repo); ("HOME", home);
      ("BP3_DESKS_DIR", Filename.concat base "desks");
      ("BP3_HARNESS", "muse-code"); ("BP3_MODEL", "test-model"); ("BP3_DECIDER", "");
    ] in
    let human_env = ("BP3_DECIDER", "human") :: List.remove_assoc "BP3_DECIDER" env in
    let qj ?(e = env) args = cli_json ~cwd:repo ~env:e ("q" :: args) in
    let qerr ?(e = env) ~want_rc args = cli_err ~cwd:repo ~env:e ~want_rc ("q" :: args) in
    ignore (qj [ "c"; "demo" ]);
    ignore (qj [ "demo"; "c"; "cap-node" ]);
    ignore (qj [ "demo"; "u"; "cap-node"; "handoff"; "--commit"; sha1; "--reason"; "work" ]);
    (* Cap escalation blocks node and puts decision point on node read + inbox *)
    let g = qj [ "demo"; "u"; "cap-node"; "grade"; "--verdict"; "needs_fix"; "--reason"; "choose storage shape" ] in
    assert_equal "blocked" (g |> member "state" |> to_string);
    assert_equal true (g |> member "human_action_required" |> to_bool);
    let r = qj [ "demo"; "r"; "cap-node" ] in
    assert_equal "blocked" (r |> member "state" |> to_string);
    assert_equal "choose storage shape" (r |> member "blocked" |> member "reason" |> to_string);
    assert_bool "since iso" (String.starts_with ~prefix:"20" (r |> member "blocked" |> member "since" |> to_string));
    assert_equal [ "resume"; "delete" ] (r |> member "legal_edges" |> to_list |> List.map to_string);
    let roll = qj [ "r"; "demo" ] in
    let inbox_cap = List.filter (fun x -> x |> member "node" |> to_string = "cap-node") (roll |> member "inbox" |> to_list) in
    assert_equal 1 (List.length inbox_cap);
    assert_equal "choose storage shape" (List.hd inbox_cap |> member "reason" |> to_string);
    (* Stale edge while blocked refuses E_ILLEGAL_EDGE with current state + guidance and writes nothing *)
    let before_cap = ledger_count ~db ~quest:"demo" ~node:"cap-node" in
    let stale = qerr ~want_rc:1 [ "demo"; "u"; "cap-node"; "grade"; "--verdict"; "ship"; "--reason"; "stale" ] in
    assert_equal "E_ILLEGAL_EDGE" (stale |> member "error" |> member "code" |> to_string);
    assert_equal "blocked" (stale |> member "error" |> member "facts" |> member "state" |> to_string);
    assert_equal [ "resume"; "delete" ] (stale |> member "error" |> member "facts" |> member "legal_edges" |> to_list |> List.map to_string);
    assert_bool "guidance non-empty" (String.length (stale |> member "error" |> member "guidance" |> to_string) > 0);
    assert_equal before_cap (ledger_count ~db ~quest:"demo" ~node:"cap-node");
    (* Resume requires human; human resume revives cleanly to todo cycle 2 *)
    let no_h = qerr ~want_rc:1 [ "demo"; "u"; "cap-node"; "resume"; "--reason"; "agent" ] in
    assert_equal "E_HUMAN_REQUIRED" (no_h |> member "error" |> member "code" |> to_string);
    let no_hc = qerr ~want_rc:1 [ "demo"; "u"; "cap-node"; "resume"; "--commit"; sha1; "--reason"; "agent" ] in
    assert_equal "E_HUMAN_REQUIRED" (no_hc |> member "error" |> member "code" |> to_string);
    let res = qj ~e:human_env [ "demo"; "u"; "cap-node"; "resume"; "--reason"; "use localStorage" ] in
    assert_equal "todo" (res |> member "state" |> to_string);
    assert_equal 2 (res |> member "cycle" |> to_int);
    let r2 = qj [ "demo"; "r"; "cap-node" ] in
    assert_equal "todo" (r2 |> member "state" |> to_string);
    assert_equal `Null (r2 |> member "blocked");
    assert_bool "handoff legal" (List.mem "handoff" (r2 |> member "legal_edges" |> to_list |> List.map to_string));
    (* Clean block carries null checkpoint *)
    ignore (qj [ "demo"; "c"; "clean-node" ]);
    seed_event ~db ~repo_root:repo ~quest:"demo" ~node:"clean-node" ~edge:"block" ~from_st:"todo" ~to_st:"blocked" ~cycle:1 ~reason:"pick a name" ();
    let rc = qj [ "demo"; "r"; "clean-node" ] in
    assert_equal "pick a name" (rc |> member "blocked" |> member "reason" |> to_string);
    assert_equal `Null (rc |> member "blocked" |> member "checkpoint");
    (* Siblings continue while dependents starve *)
    ignore (qj [ "c"; "blast" ]);
    ignore (qj [ "blast"; "c"; "bx" ]);
    ignore (qj [ "blast"; "c"; "by"; "--depends-on"; "bx" ]);
    ignore (qj [ "blast"; "c"; "bw" ]);
    seed_event ~db ~repo_root:repo ~quest:"blast" ~node:"bx" ~edge:"block" ~from_st:"todo" ~to_st:"blocked" ~cycle:1 ~reason:"decide" ();
    let br = qj [ "r"; "blast" ] in
    assert_equal [ "bw" ] (br |> member "ready" |> to_list |> List.map to_string);
    assert_equal [ "by" ] (List.hd (br |> member "starved" |> to_list) |> member "starved" |> to_list |> List.map to_string))

(* ---------- 3. diagram.sh matrix ---------- *)
let case_diagram_doors_matrix _ =
  with_tmp "bp3-cli-diagram-" (fun base ->
    let repo = Filename.concat base "repo" in
    let db = Filename.concat base "bp3.sqlite" in
    let home = Filename.concat base "home" in
    let sha_a = Grade_fixture.init_git_repo ~max_cycles:1 ~repo_name:"diag-fx" repo in
    mkdir_p home;
    let env = [
      ("BP3_DB", db); ("BP3_ROOT", repo); ("HOME", home);
      ("BP3_DESKS_DIR", Filename.concat base "desks");
      ("BP3_HARNESS", "muse-code"); ("BP3_MODEL", "test-model");
    ] in
    ignore (cli_json ~cwd:repo ~env [ "q"; "c"; "quest1" ]);
    ignore (cli_json ~cwd:repo ~env [ "q"; "quest1"; "c"; "na" ]);
    ignore (cli_json ~cwd:repo ~env [ "q"; "quest1"; "c"; "nb" ]);
    ignore (cli_json ~cwd:repo ~env [ "q"; "quest1"; "c"; "nc"; "--depends-on"; "na,nb" ]);
    ignore (cli_json ~cwd:repo ~env [ "q"; "quest1"; "u"; "na"; "handoff"; "--commit"; sha_a; "--reason"; "work" ]);
    ignore (cli_json ~cwd:repo ~env [ "q"; "quest1"; "u"; "na"; "grade"; "--verdict"; "ship"; "--reason"; "ok" ]);
    let ascii = (cli_ok ~cwd:repo ~env [ "q"; "quest1"; "diagram"; "--format"; "ascii" ]).stdout in
    let mermaid = (cli_ok ~cwd:repo ~env [ "q"; "quest1"; "diagram"; "--format"; "mermaid" ]).stdout in
    assert_bool "ascii label" (Util.contains_sub ascii "generated from live state at 20");
    assert_bool "mermaid label" (Util.contains_sub mermaid "generated from live state at 20");
    assert_bool "ascii na landed" (Util.contains_sub ascii "  na (landed, cycle 1, node_fin)");
    assert_bool "ascii nb todo" (Util.contains_sub ascii "  nb (todo, cycle 1)");
    assert_bool "ascii wave 1" (Util.contains_sub ascii "  wave 1: nb");
    assert_bool "mermaid na landed" (Util.contains_sub mermaid {|na["na (landed, cycle 1, node_fin)"]|});
    assert_bool "mermaid nb->nc" (Util.contains_sub mermaid "nb -->|dep| nc");
    assert_bool "mermaid na->nc" (Util.contains_sub mermaid "na -->|dep| nc");
    assert_bool "mermaid wave 1" (Util.contains_sub mermaid "wave 1");
    let count_lines s needle =
      String.split_on_char '\n' s |> List.filter (fun l -> Util.contains_sub l needle) |> List.length in
    List.iter (fun txt ->
      assert_equal 1 (count_lines txt "na (landed");
      assert_equal 1 (count_lines txt "nc (todo");
      assert_bool "at least 2 dep lines" (count_lines txt "dep" >= 2)) [ ascii; mermaid ];
    let dj = cli_json ~cwd:repo ~env [ "q"; "quest1"; "diagram"; "--format"; "json" ] in
    assert_equal true (dj |> member "ok" |> to_bool);
    assert_equal "json" (dj |> member "format" |> to_string);
    assert_bool "generated_at iso" (String.starts_with ~prefix:"20" (dj |> member "generated_at" |> to_string));
    assert_equal [ [ "nb" ]; [ "nc" ] ]
      (dj |> member "ready_set_waves" |> to_list |> List.map (fun w -> to_list w |> List.map to_string));
    assert_equal 2 (List.length (dj |> member "deps" |> to_list));
    assert_bool "json ascii" (Util.contains_sub (dj |> member "diagram_ascii" |> to_string) "na (landed, cycle 1, node_fin)");
    assert_bool "json mermaid" (Util.contains_sub (dj |> member "diagram_mermaid" |> to_string) "graph LR");
    (* Moving nb to blocked changes both formats + starved lines; reads stay read-only *)
    seed_event ~db ~repo_root:repo ~quest:"quest1" ~node:"nb" ~edge:"block" ~from_st:"todo" ~to_st:"blocked" ~cycle:1 ~reason:"choose storage" ();
    let cnt_before = ledger_count ~db ~quest:"quest1" ~node:"nb" in
    let ascii2 = (cli_ok ~cwd:repo ~env [ "q"; "quest1"; "diagram"; "--format"; "ascii" ]).stdout in
    let mermaid2 = (cli_ok ~cwd:repo ~env [ "q"; "quest1"; "diagram"; "--format"; "mermaid" ]).stdout in
    ignore (cli_ok ~cwd:repo ~env [ "q"; "quest1"; "diagram"; "--format"; "json" ]);
    assert_equal cnt_before (ledger_count ~db ~quest:"quest1" ~node:"nb");
    assert_bool "ascii2 blocked" (Util.contains_sub ascii2 "  nb (blocked, cycle 1)");
    assert_bool "ascii2 starves" (Util.contains_sub ascii2 "  nb starves: nc");
    assert_bool "mermaid2 blocked" (Util.contains_sub mermaid2 "nb (blocked, cycle 1)");
    assert_bool "mermaid2 starves" (Util.contains_sub mermaid2 "nb starves: nc");
    assert_bool "ascii changed" (ascii <> ascii2);
    (* Strict argv + help doors *)
    assert_equal "E_USAGE" (cli_err ~cwd:repo ~env ~want_rc:2 [ "q"; "quest1"; "diagram"; "--format"; "svg" ] |> member "error" |> member "code" |> to_string);
    assert_equal "E_USAGE" (cli_err ~cwd:repo ~env ~want_rc:2 [ "q"; "quest1"; "diagram"; "extra" ] |> member "error" |> member "code" |> to_string);
    assert_equal "E_NOT_FOUND" (cli_err ~cwd:repo ~env ~want_rc:2 [ "q"; "nope"; "diagram"; "--format"; "ascii" ] |> member "error" |> member "code" |> to_string);
    let dh = (cli_ok ~cwd:repo ~env [ "q"; "quest1"; "diagram"; "-h" ]).stdout in
    assert_bool "diagram -h" (Util.contains_sub dh "--format ascii|mermaid|json" && Util.contains_sub dh "generated");
    assert_bool "node -h diagram" (Util.contains_sub (cli_ok ~cwd:repo ~env [ "q"; "quest1"; "-h" ]).stdout "diagram");
    assert_bool "q -h diagram" (Util.contains_sub (cli_ok ~cwd:repo ~env [ "q"; "-h" ]).stdout "diagram"))

(* ---------- 4. scratchpad.sh matrix ---------- *)
let case_scratchpad_doors_matrix _ =
  with_tmp "bp3-cli-sp-" (fun base ->
    let repo = Filename.concat base "repo" in
    let db = Filename.concat base "bp3.sqlite" in
    let home = Filename.concat base "home" in
    init_fake_repo repo;
    mkdir_p home;
    let env = [
      ("BP3_DB", db); ("BP3_ROOT", repo); ("HOME", home);
      ("BP3_HARNESS", "agy"); ("BP3_MODEL", "gemini-3-pro");
    ] in
    let sp ?stdin args = cli_json ~cwd:repo ~env ?stdin ("q" :: args) in
    let sperr ~want_rc args = cli_err ~cwd:repo ~env ~want_rc ("q" :: args) in
    (* Help & empty quest read *)
    let h = (cli_ok ~cwd:repo ~env [ "q"; "q-empty"; "scratchpad"; "--help" ]).stdout in
    assert_bool "scratchpad help" (Util.contains_sub h "bp3 q <quest> scratchpad");
    let emp = sp [ "q-empty"; "scratchpad"; "read" ] in
    assert_equal 0 (emp |> member "count" |> to_int);
    assert_equal 0 (emp |> member "active_count" |> to_int);
    assert_bool "no .git/bp3/scratchpad" (not (Sys.file_exists (Filename.concat repo ".git/bp3/scratchpad")));
    (* Happy path: add, keyed upsert, --json @- stdin, inline --json, filters, md, resolve --key/--id *)
    let a1 = sp [ "q1"; "scratchpad"; "add"; "--node"; "node-a-1"; "--kind"; "gotcha"; "--key"; "mac-sym"; "--refs"; "src/a.ml,src/b.ml"; "--body"; "watch out v1" ] in
    assert_equal "sp-1" (a1 |> member "entry" |> member "id" |> to_string);
    assert_equal [ "src/a.ml"; "src/b.ml" ] (a1 |> member "entry" |> member "refs" |> to_list |> List.map to_string);
    let a2 = sp [ "q1"; "scratchpad"; "add"; "--node"; "node-a-1"; "--kind"; "gotcha"; "--key"; "mac-sym"; "--ref"; "src/c.ml"; "--body"; "watch out v2" ] in
    assert_equal "sp-2" (a2 |> member "entry" |> member "id" |> to_string);
    assert_equal "watch out v2" (a2 |> member "entry" |> member "body" |> to_string);
    let a3 = sp ~stdin:{|{"kind":"handoff","node":"node-b-1","body":"next step from stdin","refs":["Makefile"]}|}
      [ "q1"; "scratchpad"; "add"; "--json"; "@-" ] in
    assert_equal "sp-3" (a3 |> member "entry" |> member "id" |> to_string);
    assert_equal "handoff" (a3 |> member "entry" |> member "kind" |> to_string);
    let a4 = sp [ "q1"; "scratchpad"; "add"; "--json"; {|{"kind":"todo","body":"inline todo"}|} ] in
    assert_equal "sp-4" (a4 |> member "entry" |> member "id" |> to_string);
    let r_all = sp [ "q1"; "scratchpad"; "read" ] in
    assert_equal [ "sp-2"; "sp-3"; "sp-4" ] (r_all |> member "entries" |> to_list |> List.map (fun e -> e |> member "id" |> to_string));
    assert_equal "watch out v2" (List.hd (sp [ "q1"; "scratchpad"; "read"; "--node"; "node-a-1" ] |> member "entries" |> to_list) |> member "body" |> to_string);
    assert_equal "sp-3" (List.hd (sp [ "q1"; "scratchpad"; "read"; "--kind"; "handoff" ] |> member "entries" |> to_list) |> member "id" |> to_string);
    let md = (cli_ok ~cwd:repo ~env [ "q"; "q1"; "scratchpad"; "read"; "--active"; "--format"; "md" ]).stdout in
    assert_bool "md content"
      (Util.contains_sub md "# Scratchpad: q1" && Util.contains_sub md "[gotcha]"
       && Util.contains_sub md "watch out v2" && Util.contains_sub md "Makefile");
    let rk = sp [ "q1"; "scratchpad"; "resolve"; "--key"; "mac-sym"; "--reason"; "fixed in hooks.ml" ] in
    assert_equal false (rk |> member "entry" |> member "active" |> to_bool);
    assert_equal "fixed in hooks.ml" (rk |> member "entry" |> member "resolution" |> to_string);
    let rid = sp [ "q1"; "scratchpad"; "resolve"; "--id"; "sp-4"; "--reason"; "completed" ] in
    assert_equal "sp-4" (rid |> member "entry" |> member "resolves_id" |> to_string);
    let r_act = sp [ "q1"; "scratchpad"; "read"; "--active" ] in
    assert_equal 1 (r_act |> member "count" |> to_int);
    assert_equal "sp-3" (List.hd (r_act |> member "entries" |> to_list) |> member "id" |> to_string);
    (* All 6 refusal paths *)
    assert_equal "E_USAGE" (sperr ~want_rc:2 [ "../evil"; "scratchpad"; "add"; "--body"; "nope" ] |> member "error" |> member "code" |> to_string);
    assert_equal "E_USAGE" (sperr ~want_rc:2 [ "q1"; "scratchpad"; "add"; "--kind"; "bogus"; "--body"; "nope" ] |> member "error" |> member "code" |> to_string);
    assert_equal "E_USAGE" (sperr ~want_rc:2 [ "q1"; "scratchpad"; "add"; "--kind"; "fact" ] |> member "error" |> member "code" |> to_string);
    assert_equal "E_USAGE" (sperr ~want_rc:2 [ "q1"; "scratchpad"; "add"; "--body"; "a"; "--json"; {|{"body":"b"}|} ] |> member "error" |> member "code" |> to_string);
    assert_equal "E_NOT_FOUND" (sperr ~want_rc:2 [ "q1"; "scratchpad"; "resolve"; "--key"; "nonexistent" ] |> member "error" |> member "code" |> to_string);
    assert_equal "E_USAGE" (sperr ~want_rc:2 [ "q1"; "scratchpad"; "resolve"; "--key"; "mac-sym"; "--id"; "sp-3" ] |> member "error" |> member "code" |> to_string))

(* ---------- 5. red-ink.sh matrix (sections 1-10) ---------- *)
let case_red_ink_doors_matrix _ =
  with_tmp "bp3-cli-ri-" (fun base ->
    let repo = Filename.concat base "repo" in
    let db = Filename.concat base "bp3.sqlite" in
    let home = Filename.concat base "home" in
    ignore (Grade_fixture.init_git_repo ~repo_name:"ri-test" repo);
    mkdir_p home;
    write_file (Filename.concat repo "src/core.ml") "let x = 1\n";
    write_file (Filename.concat repo "backpack.json")
      {|{"version":1,"repo":"ri-test","lifecycle":"alpha","execution":{"gate":"make check"},"release":{"target":"master"}}|} ;
    let mk_quest_json slug status = Printf.sprintf
      {|{"version":1,"quest":"%s","status":"%s","title":"Demo Red-Ink Quest","tldr":"Exercise bp3 red-ink FSM lifecycle.","bump":"minor","lifecycle":"alpha","chapters":{"shape":{"problem":"Prose willpower drifts.","goal":"Enforce slice transitions in OCaml.","demo":["$ bp3 red-ink start --quest demo","-> ok:true"],"success_picture":["Zero skipped LGTM gates."],"preflight_research":{"mode":"full","summary":"Audited core files and SOTA.","files_read":["src/core.ml"],"sota_refs":[{"source":"https://example.com/sota","takeaway":"CLI state beats prose."}]}},"scope":{"in":["fsm"],"out":["gui"]},"design":{"layout":["src/core.ml"],"names":["core.1"],"concepts":["event fold"],"alternatives_considered":[{"option":"json file","why_rejected":"dirty tree"}]},"nodes":[{"id":"node-core-1-fsm","node":"core.1","title":"core-fsm","tldr":"Implement pure core FSM logic and unit tests.","kind":"code","lane":"standard","intent":"Build core FSM.","output":"src/core.ml","acceptance":{"objective":"Ship core","prove_by":{"cmds":["make check"]},"done_when":"green"}}]}}|}
      slug status in
    write_file (Filename.concat repo "docs/quests/demo/quest.json") (mk_quest_json "demo" "proposed");
    write_file (Filename.concat repo "docs/quests/q-prop/quest.json") (mk_quest_json "q-prop" "proposed");
    write_file (Filename.concat repo "docs/quests/q-landed/quest.json") (mk_quest_json "q-landed" "landed");
    write_file (Filename.concat repo "docs/maps/m-demo/map.json")
      {|{"version":1,"id":"m-demo","title":"Demo Recursive Map","tldr":"Test recursive map red-ink slice expansion.","context":"Map context.","status":"proposed","lifecycle":"alpha","tracks":[{"id":"core","title":"Core"}],"quests":[{"slug":"q-landed","track":"core","summary":"Already landed","owns":["src/old/**"]},{"slug":"q-prop","track":"core","summary":"Proposed quest","depends_on":["q-landed"],"owns":["src/core.ml"]},{"slug":"q-ice","track":"core","summary":"Icebox","owns":[],"icebox":["docs/icebox/q-ice.json"],"trigger":"later"}]}|} ;
    write_file (Filename.concat repo "docs/icebox/q-ice.json") {|{"slug":"q-ice","title":"Ice","status":"icebox"}|};
    let env = [
      ("BP3_DB", db); ("BP3_ROOT", repo); ("HOME", home);
      ("BP3_SESSION_ID", ""); ("PI_SESSION_ID", "");
    ] in
    let ri ?(e = env) args = cli_json ~cwd:repo ~env:e ("red-ink" :: args) in
    let ri_err ?(e = env) ~want_rc args = cli_err ~cwd:repo ~env:e ~want_rc ("red-ink" :: args) in
    (* 1. Start + baseline_metrics + duplicate conflict + omit-target status *)
    let st0 = ri [ "start"; "--quest"; "demo" ] in
    assert_equal "shape" (st0 |> member "current_slice" |> to_string);
    assert_equal "CONTINUE" (st0 |> member "action" |> to_string);
    assert_equal [] (st0 |> member "downstream_dependents" |> to_list);
    let copy_path = Filename.concat repo "docs/quests/demo/quest.red-ink.json" in
    assert_bool "working copy created" (Sys.file_exists copy_path);
    let bm = Db.with_db ~path:db (fun conn ->
      Db.data_to_str (List.hd (Db.query_rows conn
        "SELECT payload_json FROM red_ink_events WHERE target_slug='demo' AND kind='start' LIMIT 1;" [])).(0)
      |> Yojson.Safe.from_string) in
    assert_bool "baseline_metrics positive"
      (bm |> member "baseline_metrics" |> member "active_items" |> to_int > 0
       && bm |> member "baseline_metrics" |> member "compact_bytes" |> to_int > 0);
    assert_equal "E_CONFLICT" (ri_err ~want_rc:1 [ "start"; "--quest"; "demo" ] |> member "error" |> member "code" |> to_string);
    assert_equal "demo" (ri [ "status" ] |> member "target_slug" |> to_string);
    assert_bool "status table" (Util.contains_sub (cli_ok ~cwd:repo ~env [ "red-ink"; "status"; "--format"; "table" ]).stdout "current_slice");
    (* 2. Empty quote refused *)
    assert_equal "E_ILLEGAL_EDGE" (ri_err ~want_rc:1 [ "advance"; "demo"; "--owner-quote"; "" ] |> member "error" |> member "code" |> to_string);
    (* 3. Edit Slice 1 -> 4 ticks CONTINUE, tick 5 WARN, tick 8 PAUSE_AND_REFLECT, resume, advance --owner-lgtm, back *)
    let edited = read_file copy_path |> Str.global_replace (Str.regexp_string "Prose willpower drifts.") "Updated problem in Slice 1" in
    write_file copy_path edited;
    for _ = 1 to 4 do
      let t = ri [ "tick"; "demo" ] in
      assert_equal 0 (t |> member "pivots_in_slice" |> to_int);
      assert_equal "CONTINUE" (t |> member "action" |> to_string)
    done;
    let t5 = ri [ "tick"; "demo" ] in
    assert_equal (5, "WARN_SLOW_SLICE") (t5 |> member "turns_in_slice" |> to_int, t5 |> member "action" |> to_string);
    ignore (ri [ "tick"; "demo" ]); ignore (ri [ "tick"; "demo" ]);
    let t8 = ri [ "tick"; "demo" ] in
    assert_equal (8, "pause_and_reflect", "PAUSE_AND_REFLECT")
      (t8 |> member "turns_in_slice" |> to_int, t8 |> member "breaker_state" |> to_string, t8 |> member "action" |> to_string);
    assert_equal "E_ILLEGAL_EDGE" (ri_err ~want_rc:1 [ "advance"; "demo"; "--owner-quote"; "lgtm" ] |> member "error" |> member "code" |> to_string);
    let res = ri [ "resume"; "demo"; "--diagnosis"; "re-aligned"; "--owner-quote"; "continue" ] in
    assert_equal ("clear", 0) (res |> member "breaker_state" |> to_string, res |> member "turns_in_slice" |> to_int);
    let adv = ri [ "advance"; "demo"; "--owner-lgtm"; "lgtm shape" ] in
    assert_equal "output" (adv |> member "current_slice" |> to_string);
    assert_equal 1 (List.length (adv |> member "lgtm_history" |> to_list));
    let bk = ri [ "back"; "demo"; "--to"; "shape"; "--reason"; "revisit" ] in
    assert_equal ("shape", 1) (bk |> member "current_slice" |> to_string, bk |> member "back_count" |> to_int);
    (* 4. Broken copy fails q check --file (matching digest) and finish E_INVALID_SPEC without deleting copy; restore & adopt *)
    let good_copy = read_file copy_path in
    let broken_copy = Str.global_replace (Str.regexp_string "Implement pure core FSM logic and unit tests.") "" good_copy in
    write_file copy_path broken_copy;
    let bad_sha = ri [ "status"; "demo" ] |> member "artifact_sha256" |> to_string in
    let qck = cli_err ~cwd:repo ~env ~want_rc:1 [ "q"; "check"; "demo"; "--file"; "docs/quests/demo/quest.red-ink.json"; "--format"; "json" ] in
    assert_equal bad_sha (qck |> member "digest" |> to_string);
    assert_bool "missing_node_tldr finding"
      (List.exists (fun f -> f |> member "rule_id" |> to_string = "chapter.missing_node_tldr") (qck |> member "findings" |> to_list));
    assert_equal "E_INVALID_SPEC" (ri_err ~want_rc:1 [ "finish"; "demo" ] |> member "error" |> member "code" |> to_string);
    assert_bool "broken copy preserved" (Sys.file_exists copy_path);
    write_file copy_path good_copy;
    let fin = ri [ "finish"; "demo" ] in
    assert_equal ("settled", true) (fin |> member "current_slice" |> to_string, fin |> member "finished" |> to_bool);
    assert_bool "working copy adopted" (not (Sys.file_exists copy_path));
    assert_bool "quest.json updated" (Util.contains_sub (read_file (Filename.concat repo "docs/quests/demo/quest.json")) "Updated problem in Slice 1");
    (* 5. Recursive map mode *)
    let m0 = ri [ "start"; "--map"; "m-demo" ] in
    let mslices = m0 |> member "slices" |> to_list |> List.map to_string in
    assert_bool "expands q-prop only"
      (List.mem "plan:q-prop" mslices && not (List.mem "plan:q-landed" mslices) && not (List.mem "plan:q-ice" mslices));
    assert_bool "map + q-prop copies exist, q-landed untouched"
      (Sys.file_exists (Filename.concat repo "docs/maps/m-demo/map.red-ink.json")
       && Sys.file_exists (Filename.concat repo "docs/quests/q-prop/quest.red-ink.json")
       && not (Sys.file_exists (Filename.concat repo "docs/quests/q-landed/quest.red-ink.json")));
    let mcopy = Filename.concat repo "docs/maps/m-demo/map.red-ink.json" in
    write_file mcopy (Str.global_replace (Str.regexp_string "Test recursive map red-ink slice expansion.") "Updated recursive map tldr." (read_file mcopy));
    assert_equal true (ri [ "finish"; "m-demo" ] |> member "finished" |> to_bool);
    assert_bool "map adopted"
      (not (Sys.file_exists mcopy) && Util.contains_sub (read_file (Filename.concat repo "docs/maps/m-demo/map.json")) "Updated recursive map tldr.");
    (* 6. --map-only & --cancel *)
    let m2 = ri [ "start"; "--map"; "m-demo"; "--map-only" ] in
    assert_equal "map-only" (m2 |> member "scope" |> to_string);
    assert_bool "no q-prop copy" (not (Sys.file_exists (Filename.concat repo "docs/quests/q-prop/quest.red-ink.json")));
    assert_equal true (ri [ "finish"; "m-demo"; "--cancel" ] |> member "canceled" |> to_bool);
    assert_bool "cancel deleted copy" (not (Sys.file_exists mcopy));
    (* 7. Derived downstream_dependents skipping disk-canceled, SQLite-canceled, malformed *)
    write_file (Filename.concat repo "docs/maps/m-canceled/map.json")
      {|{"version":1,"id":"m-canceled","title":"C","tldr":"c","context":"c","status":"canceled","lifecycle":"alpha","tracks":[{"id":"core","title":"Core"}],"quests":[{"slug":"q-landed","track":"core","summary":"B","owns":["src/old/**"]},{"slug":"q-ghost","track":"core","summary":"G","depends_on":["q-landed"],"owns":["src/ghost/**"]}]}|} ;
    write_file (Filename.concat repo "docs/maps/m-sql-cancel/map.json")
      {|{"version":1,"id":"m-sql-cancel","title":"S","tldr":"s","context":"s","status":"proposed","lifecycle":"alpha","tracks":[{"id":"core","title":"Core"}],"quests":[{"slug":"q-landed","track":"core","summary":"B","owns":["src/old/**"]},{"slug":"q-sql-ghost","track":"core","summary":"G","depends_on":["q-landed"],"owns":["src/sg/**"]}]}|} ;
    ignore (Grade_fixture.git_commit_all repo "add m-sql-cancel");
    ignore (cli_json ~cwd:repo ~env [ "map"; "start"; "m-sql-cancel" ]);
    ignore (cli_json ~cwd:repo ~env [ "map"; "cancel"; "m-sql-cancel"; "--reason"; "test" ]);
    write_file (Filename.concat repo "docs/maps/m-broken/map.json") "{not valid json";
    let qdep = ri [ "start"; "--quest"; "q-landed" ] in
    assert_equal [ "m-demo:q-prop" ] (qdep |> member "downstream_dependents" |> to_list |> List.map to_string);
    ignore (ri [ "finish"; "q-landed"; "--cancel" ]);
    (* 8. Ticket #91 live W_UNRECORDED_ROUNDS on status & advance (0 synthetic ticks), cold & closed suppressed *)
    let iso_of t =
      let tm = Unix.gmtime t in
      Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02dZ"
        (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday
        tm.Unix.tm_hour tm.Unix.tm_min tm.Unix.tm_sec in
    let live_env = ("BP3_SESSION_ID", "conv-ri-live") :: List.remove_assoc "BP3_SESSION_ID" env in
    ignore (ri ~e:live_env [ "start"; "--quest"; "demo" ]);
    let t_now = Unix.time () in
    let tx_path sid = Filename.concat home (".gemini/antigravity-cli/brain/" ^ sid ^ "/.system_generated/logs/transcript.jsonl") in
    write_file (tx_path "conv-ri-live")
      (String.concat "\n" (List.init 4 (fun i ->
        Printf.sprintf {|{"step_index":%d,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"%s","content":"<USER_REQUEST>\nturn %d\n</USER_REQUEST>"}|}
          (i + 1) (iso_of (t_now +. float_of_int ((i + 1) * 5))) (i + 1))) ^ "\n");
    let st_w = ri [ "status"; "demo" ] in
    let w0 = List.hd (st_w |> member "warnings" |> to_list) in
    assert_equal ("W_UNRECORDED_ROUNDS", "shape", 4)
      (w0 |> member "code" |> to_string, w0 |> member "slice" |> to_string, w0 |> member "count" |> to_int);
    assert_equal [ 1; 2; 3; 4 ] (w0 |> member "step_refs" |> to_list |> List.map to_int);
    assert_bool "table warning" (Util.contains_sub (cli_ok ~cwd:repo ~env [ "red-ink"; "status"; "demo"; "--format"; "table" ]).stdout "warning: W_UNRECORDED_ROUNDS:");
    let tick_cnt () = Db.with_db ~path:db (fun conn ->
      Db.query_int conn "SELECT COUNT(*) FROM red_ink_events WHERE target_slug='demo' AND kind='tick';" []) in
    let tb = tick_cnt () in
    let adv_w = ri [ "advance"; "demo"; "--owner-quote"; "lgtm shape" ] in
    assert_equal "output" (adv_w |> member "current_slice" |> to_string);
    assert_equal "W_UNRECORDED_ROUNDS" (List.hd (adv_w |> member "warnings" |> to_list) |> member "code" |> to_string);
    assert_equal tb (tick_cnt ());
    write_file (tx_path "conv-ri-cold")
      (Printf.sprintf {|{"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"%s","content":"<USER_REQUEST>\nGrade node-1 [correctness] at abc1234 (full SHA abc1234567890) in quest demo, cycle 1.\n</USER_REQUEST>"}|} (iso_of (t_now +. 5.))
       ^ "\n" ^ String.concat "\n" (List.init 3 (fun i ->
         Printf.sprintf {|{"step_index":%d,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"%s","content":"<USER_REQUEST>\nextra %d\n</USER_REQUEST>"}|}
           (i + 2) (iso_of (t_now +. float_of_int ((i + 2) * 5))) (i + 1))) ^ "\n");
    let cold_env = ("BP3_SESSION_ID", "conv-ri-cold") :: List.remove_assoc "BP3_SESSION_ID" env in
    assert_equal `Null (ri ~e:cold_env [ "status"; "demo" ] |> member "warnings");
    ignore (ri [ "finish"; "demo"; "--cancel" ]);
    assert_equal `Null (ri ~e:live_env [ "status"; "demo" ] |> member "warnings");
    (* 9. Ticket #96 live artifact_sha256 + graph_digest + --format handoff *)
    let sm0 = ri [ "start"; "--map"; "m-demo" ] in
    let sha_m0 = sm0 |> member "artifact_sha256" |> to_string in
    let dg_m0 = sm0 |> member "graph_digest" |> to_string in
    let ck_m0 = cli_json ~cwd:repo ~env [ "map"; "check"; "m-demo"; "--file"; "docs/maps/m-demo/map.red-ink.json" ] in
    assert_equal 32 (String.length sha_m0);
    assert_equal (ck_m0 |> member "graph_digest" |> to_string) dg_m0;
    assert_equal `Null (sm0 |> member "handoff");
    let m_j = Yojson.Safe.from_file mcopy in
    let m_j' = match m_j with
      | `Assoc fs -> `Assoc (List.map (fun (k, v) ->
          if k <> "quests" then (k, v)
          else match v with
            | `List qs -> (k, `List (qs @ [ Yojson.Safe.from_string {|{"slug":"q-extra","track":"core","summary":"Extra","depends_on":["q-prop"],"owns":["src/extra/**"]}|} ]))
            | other -> (k, other)) fs)
      | other -> other in
    write_file mcopy (Yojson.Safe.to_string m_j');
    let sm1 = ri [ "status"; "m-demo" ] in
    let sha_m1 = sm1 |> member "artifact_sha256" |> to_string in
    let dg_m1 = sm1 |> member "graph_digest" |> to_string in
    let ck_m1 = cli_json ~cwd:repo ~env [ "map"; "check"; "m-demo"; "--file"; "docs/maps/m-demo/map.red-ink.json" ] in
    assert_bool "sha updated" (sha_m1 <> sha_m0);
    assert_bool "graph_digest updated" (dg_m1 <> dg_m0);
    assert_equal (ck_m1 |> member "graph_digest" |> to_string) dg_m1;
    let ho = (cli_ok ~cwd:repo ~env [ "red-ink"; "status"; "m-demo"; "--format"; "handoff" ]).stdout in
    assert_bool "handoff fields"
      (Util.contains_sub ho "red-ink handoff: map:m-demo"
       && Util.contains_sub ho ("artifact_sha256: " ^ sha_m1)
       && Util.contains_sub ho ("graph_digest: " ^ dg_m1)
       && Util.contains_sub ho "resume: bp3 red-ink status m-demo");
    let tbl = (cli_ok ~cwd:repo ~env [ "red-ink"; "status"; "m-demo"; "--format"; "table" ]).stdout in
    assert_bool "table omits handoff prose" (not (Util.contains_sub tbl "red-ink handoff:"));
    assert_equal "E_USAGE" (ri_err ~want_rc:2 [ "status"; "m-demo"; "--format"; "bogus" ] |> member "error" |> member "code" |> to_string);
    ignore (ri [ "finish"; "m-demo"; "--cancel" ]);
    let ho_cl = String.trim (cli_ok ~cwd:repo ~env [ "red-ink"; "status"; "m-demo"; "--format"; "handoff" ]).stdout in
    assert_equal 1 (List.length (String.split_on_char '\n' ho_cl));
    assert_bool "closed handoff" (Util.contains_sub ho_cl "red-ink map:m-demo [canceled]");
    (* 10. Ticket #115 session_id precedence: BP3_SESSION_ID -> PI_SESSION_ID -> quest_sessions *)
    Db.with_db ~path:db (fun conn ->
      let rid = Db.query_int conn "SELECT repo_id FROM repos LIMIT 1;" [] in
      Db.exec_params conn
        "INSERT INTO quest_sessions (repo_id, quest, session_id, harness, first_seen_at, last_seen_at, phases_json) \
         VALUES (?, 'demo', 'sess-qs-fallback-3', 'pi', '2026-12-18T09:00:00Z', '2026-12-18T09:05:00Z', '[{\"phase\":\"red-ink\",\"ts\":1797584400}]');"
        [ Sqlite3.Data.INT (Int64.of_int rid) ]);
    let with_sids bp3_s pi_s =
      ("BP3_SESSION_ID", bp3_s) :: ("PI_SESSION_ID", pi_s)
      :: List.filter (fun (k, _) -> k <> "BP3_SESSION_ID" && k <> "PI_SESSION_ID") env in
    ignore (ri ~e:(with_sids "sess-bp3-1" "") [ "start"; "--quest"; "demo" ]);
    ignore (ri ~e:(with_sids "" "sess-pi-2") [ "tick"; "demo" ]);
    ignore (ri ~e:(with_sids "" "") [ "advance"; "demo"; "--owner-quote"; "lgtm shape" ]);
    ignore (ri ~e:(with_sids "sess-bp3-4" "") [ "finish"; "demo" ]);
    let sids = Db.with_db ~path:db (fun conn ->
      Db.query_rows conn
        "SELECT json_extract(payload_json, '$.session_id') FROM red_ink_events \
         WHERE target_slug='demo' AND seq >= (SELECT MAX(seq) FROM red_ink_events WHERE target_slug='demo' AND kind='start') \
         ORDER BY seq ASC;" []
      |> List.map (fun r -> Db.data_to_str r.(0))) in
    assert_equal [ "sess-bp3-1"; "sess-pi-2"; "sess-qs-fallback-3"; "sess-bp3-4" ] sids)

(* ---------- 6. pass.sh matrix (sections 1-8) ---------- *)
let case_pass_doors_matrix _ =
  with_tmp "bp3-cli-pass-" (fun base ->
    let repo = Filename.concat base "repo" in
    let db = Filename.concat base "bp3.sqlite" in
    let desks = Filename.concat base "desks" in
    let home = Filename.concat base "home" in
    init_fake_repo repo;
    mkdir_p home;
    write_file (Filename.concat repo "a.txt") "base\n";
    let env = [
      ("BP3_DB", db); ("BP3_ROOT", repo); ("BP3_DESKS_DIR", desks); ("HOME", home);
    ] in
    let pj args = cli_json ~cwd:repo ~env ("pass" :: args) in
    let perr ~want_rc args = cli_err ~cwd:repo ~env ~want_rc ("pass" :: args) in
    (* 1. Zero-config defaults *)
    let ls = pj [ "list" ] in
    assert_equal [ "codebase-spirit"; "external-sota"; "simplifier" ]
      (ls |> member "planning" |> member "entry" |> to_list |> List.map (fun p -> p |> member "id" |> to_string));
    assert_equal [ "red-chair"; "simplifier" ]
      (ls |> member "planning" |> member "exit" |> to_list |> List.map (fun p -> p |> member "id" |> to_string));
    let tbl = (cli_ok ~cwd:repo ~env [ "pass"; "list"; "--format"; "table" ]).stdout in
    assert_bool "table header + simplifier" (Util.contains_sub tbl "STAGE" && Util.contains_sub tbl "simplifier");
    (* 2. Entry render with --intent (no backpack.json) *)
    let ent = pj [ "render"; "quest"; "--stage"; "entry"; "--intent"; "Add SQLite cache" ] in
    let ps = ent |> member "passes" |> to_list in
    assert_equal 3 (List.length ps);
    assert_equal `Null (ent |> member "target");
    let bp0 = List.nth ps 0 |> member "brief_path" |> to_string in
    let bp2 = List.nth ps 2 |> member "brief_path" |> to_string in
    assert_bool "briefs under desks/briefs/passes"
      (String.starts_with ~prefix:desks bp0 && Util.contains_sub bp0 "/briefs/passes/");
    let b0_txt = read_file bp0 and b2_txt = read_file bp2 in
    assert_bool "intent in brief" (Util.contains_sub b0_txt "Add SQLite cache");
    assert_bool "no Lifecycle when backpack absent" (not (Util.contains_sub b0_txt "Lifecycle:"));
    assert_bool "simplifier cuts"
      (Util.contains_sub b2_txt "simplifier.cut" && Util.contains_sub b2_txt "0 cuts found — every piece load-bearing");
    (* 3. Exit render on quest Book *)
    write_file (Filename.concat repo "backpack.json")
      {|{"version":1,"repo":"pass-fx","lifecycle":"alpha","lifecycle_note":"Wright Brothers","execution":{"gate":"make check"}}|} ;
    write_file (Filename.concat repo "docs/quests/demo-q/quest.json")
      {|{"version":1,"quest":"demo-q","status":"proposed","title":"Demo Quest","tldr":"Exercise bp3 pass render.","bump":"minor","chapters":{"shape":{"problem":"p","goal":"g","preflight_research":{"mode":"full","summary":"Audited files and SOTA.","files_read":["a.txt"]}},"red_chair":{"findings":[{"id":"rc-1","rule_id":"simplifier.cut","severity":"major","claim":"Cut dead flag"}]},"nodes":[]}}|} ;
    let ex = pj [ "render"; "quest"; "--stage"; "exit"; "--quest"; "demo-q" ] in
    assert_equal "quest:demo-q" (ex |> member "target" |> to_string);
    let ex_simp = List.nth (ex |> member "passes" |> to_list) 1 |> member "brief_path" |> to_string |> read_file in
    assert_bool "lifecycle + heading"
      (Util.contains_sub ex_simp "Lifecycle: alpha (source: repo)" && Util.contains_sub ex_simp "Deletion-First Cut List");
    (* 4. red-ink Entry auto-skip + --force *)
    let ri_e = pj [ "render"; "red-ink"; "--stage"; "entry"; "--quest"; "demo-q" ] in
    let rps = ri_e |> member "passes" |> to_list in
    assert_bool "all skipped" (List.for_all (fun p -> p |> member "skipped" |> to_bool && p |> member "brief_path" = `Null) rps);
    assert_equal "preflight_research already populated" (List.nth rps 0 |> member "skip_reason" |> to_string);
    assert_equal "simplifier findings already recorded" (List.nth rps 2 |> member "skip_reason" |> to_string);
    let ri_f = pj [ "render"; "red-ink"; "--stage"; "entry"; "--quest"; "demo-q"; "--force" ] in
    assert_bool "force renders all" (List.for_all (fun p -> not (p |> member "skipped" |> to_bool)) (ri_f |> member "passes" |> to_list));
    (* 5. Map Book render preferring map.red-ink.json *)
    write_file (Filename.concat repo "docs/maps/demo-m/map.json")
      {|{"version":1,"map":"demo-m","status":"proposed","lifecycle":"beta","title":"Demo Map","quests":[]}|} ;
    write_file (Filename.concat repo "docs/maps/demo-m/map.red-ink.json")
      {|{"version":1,"map":"demo-m","status":"proposed","lifecycle":"prod","title":"Working Copy Map","quests":[]}|} ;
    let mp = pj [ "render"; "map"; "--stage"; "exit"; "--map"; "demo-m" ] in
    assert_equal "map:demo-m" (mp |> member "target" |> to_string);
    let mrc = List.hd (mp |> member "passes" |> to_list) |> member "brief_path" |> to_string |> read_file in
    assert_bool "prefers red-ink copy + map lifecycle"
      (Util.contains_sub mrc "docs/maps/demo-m/map.red-ink.json" && Util.contains_sub mrc "Lifecycle: prod (source: map)");
    (* 6. Custom prompt_file lenses + missing prompt_file -> E_NOT_FOUND *)
    write_file (Filename.concat repo "docs/passes/quant-risk.md") "Check tail slippage and VaR invariants.\n";
    write_file (Filename.concat repo "docs/passes/sec-audit.md") "Audit capability boundaries and secret handling.\n";
    write_file (Filename.concat repo "backpack.json")
      {|{"version":1,"repo":"pass-fx","lifecycle":"alpha","planning":{"passes":{"entry":[{"id":"quant-risk","model":"pro","prompt_file":"docs/passes/quant-risk.md"},{"id":"sec-audit","prompt_file":"docs/passes/sec-audit.md"}]}}}|} ;
    let cust = pj [ "render"; "quest"; "--stage"; "entry"; "--intent"; "Order router" ] in
    let cps = cust |> member "passes" |> to_list in
    assert_equal 2 (List.length cps);
    assert_equal "pro" (List.nth cps 0 |> member "model" |> to_string);
    assert_equal `Null (List.nth cps 1 |> member "model");
    assert_bool "custom 0" (Util.contains_sub (List.nth cps 0 |> member "brief_path" |> to_string |> read_file) "Check tail slippage");
    assert_bool "custom 1" (Util.contains_sub (List.nth cps 1 |> member "brief_path" |> to_string |> read_file) "Audit capability boundaries");
    Sys.remove (Filename.concat repo "docs/passes/sec-audit.md");
    assert_equal "E_NOT_FOUND" (perr ~want_rc:2 [ "render"; "quest"; "--stage"; "entry"; "--intent"; "Order router" ] |> member "error" |> member "code" |> to_string);
    (* 7. Refusals *)
    write_file (Filename.concat repo "backpack.json") {|{"version":1,"repo":"pass-fx","lifecycle":"alpha"}|};
    assert_equal "E_USAGE" (perr ~want_rc:2 [ "render"; "quest"; "--stage"; "exit"; "--quest"; "demo-q"; "--map"; "demo-m" ] |> member "error" |> member "code" |> to_string);
    assert_equal "E_USAGE" (perr ~want_rc:2 [ "render"; "quest"; "--stage"; "exit"; "--quest"; "demo-q"; "--intent"; "nope" ] |> member "error" |> member "code" |> to_string);
    assert_equal "E_USAGE" (perr ~want_rc:2 [ "render"; "quest"; "--stage"; "exit" ] |> member "error" |> member "code" |> to_string);
    assert_equal "E_USAGE" (perr ~want_rc:2 [ "render"; "red-ink"; "--stage"; "entry" ] |> member "error" |> member "code" |> to_string);
    assert_equal "E_NOT_FOUND" (perr ~want_rc:2 [ "render"; "quest"; "--stage"; "exit"; "--quest"; "no-such-quest" ] |> member "error" |> member "code" |> to_string);
    write_file (Filename.concat repo "backpack.json") {|{"version":1,"repo":"pass-fx","lifecycle":"alpha","grade":{"gate":"make check"}}|};
    let leg = perr ~want_rc:1 [ "list" ] in
    assert_equal "E_INVALID_CONFIG" (leg |> member "error" |> member "code" |> to_string);
    assert_bool "names execution" (Util.contains_sub (leg |> member "error" |> member "facts" |> member "detail" |> to_string) "execution");
    (* 8. Single & multi-domain posture + uses_tools + omission *)
    write_file (Filename.concat repo "backpack.json")
      {|{"version":1,"repo":"pass-fx","lifecycle":"alpha","domain":"llm-tool","uses_tools":["dewey","margin"]}|} ;
    let d0 = List.hd (pj [ "render"; "quest"; "--stage"; "entry"; "--intent"; "Add verb" ] |> member "passes" |> to_list) |> member "brief_path" |> to_string |> read_file in
    assert_bool "llm-tool + uses_tools"
      (Util.contains_sub d0 "Domain: llm-tool — Dewey 4-class HTTP JSON stdout envelope"
       && Util.contains_sub d0 "Uses tools: dewey, margin");
    write_file (Filename.concat repo "backpack.json")
      {|{"version":1,"repo":"pass-fx","lifecycle":"alpha","domains":["llm-tool","web-automation","rich-web-ui"]}|} ;
    let m0 = List.hd (pj [ "render"; "quest"; "--stage"; "entry"; "--intent"; "Add discord" ] |> member "passes" |> to_list) |> member "brief_path" |> to_string |> read_file in
    assert_bool "multi-domain postures"
      (Util.contains_sub m0 "Domain: llm-tool — Dewey 4-class HTTP JSON stdout envelope"
       && Util.contains_sub m0 "Domain: web-automation — API-first"
       && Util.contains_sub m0 "Domain: rich-web-ui — Pure OCaml HTTP/JSON");
    write_file (Filename.concat repo "backpack.json") {|{"version":1,"repo":"pass-fx","lifecycle":"alpha"}|};
    let nd = List.hd (pj [ "render"; "quest"; "--stage"; "entry"; "--intent"; "Add verb" ] |> member "passes" |> to_list) |> member "brief_path" |> to_string |> read_file in
    assert_bool "omits Domain & Uses tools"
      (not (Util.contains_sub nd "Domain:") && not (Util.contains_sub nd "Uses tools:")))

(* ---------- 7. Ticket #158 geometric per-node review cycle cap doubling ---------- *)
let case_geometric_cycle_cap_cli_matrix _ =
  with_tmp "bp3-cli-cap-" (fun base ->
    let repo = Filename.concat base "repo" in
    let db = Filename.concat base "bp3.sqlite" in
    let home = Filename.concat base "home" in
    ignore (Grade_fixture.init_git_repo ~max_cycles:10 ~repo_name:"cap-fx" repo);
    write_file (Filename.concat repo "plans/small.yaml")
      "goal_type: small\nmax_cycles: 3\ngrade:\n  required: true\nland: auto\n";
    let base_sha = Grade_fixture.git_commit_all repo "add small plan" in
    mkdir_p home;
    let env = [
      ("BP3_DB", db); ("BP3_ROOT", repo); ("HOME", home);
      ("BP3_DESKS_DIR", Filename.concat base "desks");
      ("BP3_HARNESS", "muse-code"); ("BP3_MODEL", "test-model"); ("BP3_DECIDER", "");
    ] in
    let human_env = ("BP3_DECIDER", "human") :: List.remove_assoc "BP3_DECIDER" env in
    let qj ?(e = env) args = cli_json ~cwd:repo ~env:e ("q" :: args) in
    let qerr ?(e = env) ~want_rc args = cli_err ~cwd:repo ~env:e ~want_rc ("q" :: args) in
    let sha _i = base_sha in
    let handoff_and_fail ~quest ~node ~cycle ?(mechanical = false) reason =
      ignore (qj [ quest; "u"; node; "handoff"; "--commit"; sha cycle; "--reason"; "work" ]);
      let mflags = if mechanical then [ "--mechanical" ] else [] in
      qj ([ quest; "u"; node; "grade"; "--verdict"; "needs_fix"; "--reason"; reason ] @ mflags) in
    let handoff_and_seed_fail ~quest ~node ~cycle ~max_cycles reason =
      ignore (qj [ quest; "u"; node; "handoff"; "--commit"; sha cycle; "--reason"; "work" ]);
      Grade_fixture.seed_grade ~db ~repo_root:repo ~quest ~node
        ~verdict:"needs_fix" ~reason ~max_cycles ();
      qj [ quest; "n"; node; "r" ] in
    (* 1. Base 10 -> 20 -> 40 with independent sibling, restart replay, rejected/duplicate resumes, ship landing *)
    ignore (qj [ "c"; "q10" ]);
    ignore (qj [ "q10"; "c"; "na" ]);
    ignore (qj [ "q10"; "c"; "nb" ]);
    for c = 1 to 9 do
      let g = handoff_and_seed_fail ~quest:"q10" ~node:"na" ~cycle:c ~max_cycles:10 (Printf.sprintf "fix %d" c) in
      assert_equal "todo" (g |> member "state" |> to_string);
      assert_equal (c + 1) (g |> member "cycle" |> to_int);
      assert_equal 10 (g |> member "cycle_cap" |> to_int);
      assert_equal 10 (g |> member "next_escalation_cycle" |> to_int)
    done;
    let g10 = handoff_and_fail ~quest:"q10" ~node:"na" ~cycle:10 "cap 10 hit" in
    assert_equal "blocked" (g10 |> member "state" |> to_string);
    assert_equal true (g10 |> member "human_action_required" |> to_bool);
    assert_equal "cycle_cap" (g10 |> member "block_kind" |> to_string);
    assert_equal 10 (g10 |> member "cycle_cap" |> to_int);
    assert_equal 20 (g10 |> member "next_escalation_cycle" |> to_int);
    (* Status + blocked diagnostics (JSON, table, tree) *)
    let r10 = qj [ "q10"; "n"; "na"; "r" ] in
    assert_equal 10 (r10 |> member "cycle" |> to_int);
    assert_equal 10 (r10 |> member "cycle_cap" |> to_int);
    assert_equal 20 (r10 |> member "next_escalation_cycle" |> to_int);
    assert_equal "cycle_cap" (r10 |> member "blocked" |> member "kind" |> to_string);
    assert_equal 10 (r10 |> member "blocked" |> member "cycle_cap" |> to_int);
    assert_equal 20 (r10 |> member "blocked" |> member "next_escalation_cycle" |> to_int);
    assert_equal 10 (List.length (r10 |> member "grades" |> to_list));
    let tbl10 = (cli_ok ~cwd:repo ~env [ "q"; "q10"; "n"; "na"; "r"; "--format"; "table" ]).stdout in
    assert_bool "table shows cycle 10/10 and next escalation 20"
      (Util.contains_sub tbl10 "cycle 10/10" && Util.contains_sub tbl10 "next escalation: cycle 20");
    let roll10 = qj [ "r"; "q10" ] in
    let inbox0 = List.hd (roll10 |> member "inbox" |> to_list) in
    assert_equal "cycle_cap" (inbox0 |> member "kind" |> to_string);
    assert_equal 10 (inbox0 |> member "cycle" |> to_int);
    assert_equal 10 (inbox0 |> member "cycle_cap" |> to_int);
    assert_equal 20 (inbox0 |> member "next_escalation_cycle" |> to_int);
    (* Rejected non-human resume must not double cap *)
    let no_h = qerr ~want_rc:1 [ "q10"; "u"; "na"; "resume"; "--reason"; "agent try" ] in
    assert_equal "E_HUMAN_REQUIRED" (no_h |> member "error" |> member "code" |> to_string);
    assert_equal 10 (qj [ "q10"; "r"; "na" ] |> member "cycle_cap" |> to_int);
    (* 1st human resume doubles cap 10 -> 20, moves to cycle 11 *)
    let res1 = qj ~e:human_env [ "q10"; "u"; "na"; "resume"; "--reason"; "keep fixing" ] in
    assert_equal "todo" (res1 |> member "state" |> to_string);
    assert_equal 11 (res1 |> member "cycle" |> to_int);
    assert_equal 20 (res1 |> member "cycle_cap" |> to_int);
    assert_equal 20 (res1 |> member "next_escalation_cycle" |> to_int);
    (* Duplicate resume while todo refuses and never doubles cap *)
    let dup = qerr ~e:human_env ~want_rc:1 [ "q10"; "u"; "na"; "resume"; "--reason"; "dup" ] in
    assert_equal "E_ILLEGAL_EDGE" (dup |> member "error" |> member "code" |> to_string);
    (* Restart / fresh DB handle replay preserves effective cap 20 *)
    Store.close_cached_db ();
    let r11 = qj [ "q10"; "r"; "na" ] in
    assert_equal 11 (r11 |> member "cycle" |> to_int);
    assert_equal 20 (r11 |> member "cycle_cap" |> to_int);
    assert_equal 20 (r11 |> member "next_escalation_cycle" |> to_int);
    (* Independent sibling nb still has base cap 10 *)
    let rnb = qj [ "q10"; "r"; "nb" ] in
    assert_equal 10 (rnb |> member "cycle_cap" |> to_int);
    assert_equal 10 (rnb |> member "next_escalation_cycle" |> to_int);
    (* Cycles 11..19 needs_fix do NOT block; cycle 20 escalates to cap 20 -> next 40 *)
    for c = 11 to 19 do
      let g = handoff_and_seed_fail ~quest:"q10" ~node:"na" ~cycle:c ~max_cycles:20 (Printf.sprintf "fix %d" c) in
      assert_equal "todo" (g |> member "state" |> to_string);
      assert_equal (c + 1) (g |> member "cycle" |> to_int);
      assert_equal 20 (g |> member "cycle_cap" |> to_int)
    done;
    let g20 = handoff_and_fail ~quest:"q10" ~node:"na" ~cycle:20 "cap 20 hit" in
    assert_equal "blocked" (g20 |> member "state" |> to_string);
    assert_equal 20 (g20 |> member "cycle" |> to_int);
    assert_equal 20 (g20 |> member "cycle_cap" |> to_int);
    assert_equal 40 (g20 |> member "next_escalation_cycle" |> to_int);
    (* 2nd human resume doubles cap 20 -> 40, moves to cycle 21; ship lands normally *)
    let res2 = qj ~e:human_env [ "q10"; "u"; "na"; "resume"; "--reason"; "second stretch" ] in
    assert_equal 21 (res2 |> member "cycle" |> to_int);
    assert_equal 40 (res2 |> member "cycle_cap" |> to_int);
    assert_equal 40 (res2 |> member "next_escalation_cycle" |> to_int);
    ignore (qj [ "q10"; "u"; "na"; "handoff"; "--commit"; sha 21; "--reason"; "work" ]);
    let ship = qj [ "q10"; "u"; "na"; "grade"; "--verdict"; "ship"; "--reason"; "clean" ] in
    assert_equal "landed" (ship |> member "state" |> to_string);
    let rland = qj [ "q10"; "n"; "na"; "r" ] in
    assert_equal 21 (rland |> member "cycle" |> to_int);
    assert_equal 40 (rland |> member "cycle_cap" |> to_int);
    assert_equal `Null (rland |> member "next_escalation_cycle");
    assert_equal 21 (List.length (rland |> member "grades" |> to_list));
    (* 2. Nondefault base 3 -> 6 -> 12, unrelated manual blocks never double, mechanical needs_fix never blocks/doubles *)
    ignore (qj [ "c"; "q3"; "--type"; "small" ]);
    ignore (qj [ "q3"; "c"; "n3" ]);
    let mb = qj [ "q3"; "u"; "n3"; "block"; "--reason"; "owner question" ] in
    assert_equal "manual" (mb |> member "block_kind" |> to_string);
    assert_equal 3 (mb |> member "cycle_cap" |> to_int);
    assert_equal 3 (mb |> member "next_escalation_cycle" |> to_int);
    let mr = qj ~e:human_env [ "q3"; "u"; "n3"; "resume"; "--reason"; "answered" ] in
    assert_equal 1 (mr |> member "cycle" |> to_int);
    assert_equal 3 (mr |> member "cycle_cap" |> to_int);
    assert_equal 3 (mr |> member "next_escalation_cycle" |> to_int);
    (* Cycles 1, 2 fail -> todo; cycle 3 mechanical -> todo cycle 4 (no cap block/no double); cycle 4 fail -> cap block (3 -> next 6) *)
    assert_equal "todo" (handoff_and_seed_fail ~quest:"q3" ~node:"n3" ~cycle:1 ~max_cycles:3 "f1" |> member "state" |> to_string);
    assert_equal "todo" (handoff_and_seed_fail ~quest:"q3" ~node:"n3" ~cycle:2 ~max_cycles:3 "f2" |> member "state" |> to_string);
    let gm = handoff_and_fail ~quest:"q3" ~node:"n3" ~cycle:3 ~mechanical:true "typo" in
    assert_equal "todo" (gm |> member "state" |> to_string);
    assert_equal 4 (gm |> member "cycle" |> to_int);
    assert_equal 3 (gm |> member "cycle_cap" |> to_int);
    let g4 = handoff_and_fail ~quest:"q3" ~node:"n3" ~cycle:4 "real issue" in
    assert_equal "blocked" (g4 |> member "state" |> to_string);
    assert_equal 3 (g4 |> member "cycle_cap" |> to_int);
    assert_equal 6 (g4 |> member "next_escalation_cycle" |> to_int);
    let r3_1 = qj ~e:human_env [ "q3"; "u"; "n3"; "resume"; "--reason"; "go to 6" ] in
    assert_equal 5 (r3_1 |> member "cycle" |> to_int);
    assert_equal 6 (r3_1 |> member "cycle_cap" |> to_int);
    assert_equal "todo" (handoff_and_seed_fail ~quest:"q3" ~node:"n3" ~cycle:5 ~max_cycles:6 "f5" |> member "state" |> to_string);
    let g6 = handoff_and_fail ~quest:"q3" ~node:"n3" ~cycle:6 "f6" in
    assert_equal "blocked" (g6 |> member "state" |> to_string);
    assert_equal 6 (g6 |> member "cycle_cap" |> to_int);
    assert_equal 12 (g6 |> member "next_escalation_cycle" |> to_int);
    let r3_2 = qj ~e:human_env [ "q3"; "u"; "n3"; "resume"; "--reason"; "go to 12" ] in
    assert_equal 7 (r3_2 |> member "cycle" |> to_int);
    assert_equal 12 (r3_2 |> member "cycle_cap" |> to_int))

let case_global_cwd_flag_matrix _ =
  with_tmp "bp3-cwd-" (fun base ->
    let db = Filename.concat base "bp3.sqlite" in
    let repo_a = Filename.concat base "repo-a" in
    let repo_b = Filename.concat base "repo-b" in
    let nested = Filename.concat repo_b "sub/deep" in
    let wrong = Filename.concat base "wrong-root" in
    let setup_repo dir name =
      mkdir_p (Filename.concat dir ".git/refs/heads");
      write_file (Filename.concat dir ".git/HEAD") "ref: refs/heads/master\n";
      write_file (Filename.concat dir "backpack.json")
        (Printf.sprintf {|{"version":1,"repo":"%s","lifecycle":"alpha","release":{"target":"master"}}|} name);
      write_file (Filename.concat dir "plans/default.yaml")
        "version: 1\ntype: default\nmax_cycles: 3\nland: auto\n"
    in
    setup_repo repo_a "repo-a";
    setup_repo repo_b "repo-b";
    mkdir_p nested;
    write_file (Filename.concat repo_b "docs/maps/beta-map/map.json")
      {|{"version":1,"id":"beta-map","status":"proposed","title":"Beta Map","tldr":"t","context":"c","tracks":[{"id":"t1","title":"T1","owns":["src/"]}],"quests":[]}|};
    setup_repo wrong "wrong-root";
    let reg_file = Filename.concat base "not-a-dir.txt" in
    write_file reg_file "hi\n";
    let base_env = [ ("BP3_DB", db); ("BP3_HARNESS", "pi"); ("BP3_MODEL", "m") ] in
    let orig_cwd = Sys.getcwd () in
    let orig_root = Gitx.current_root () in
    (* 1. Create a quest in repo_b via -C <dir> from repo_a *)
    let r_c = Bp3_cli.run_captured ~cwd:repo_a ~env:base_env [ "-C"; repo_b; "q"; "c"; "beta-q" ] in
    assert_equal ~msg:("create via -C: " ^ r_c.stdout ^ r_c.stderr) 0 r_c.exit_code;
    (* 2. Read via -C=<dir> from repo_a and confirm repo_b quest + map are visible *)
    let r_eq = Bp3_cli.run_captured ~cwd:repo_a ~env:base_env [ "-C=" ^ repo_b; "q"; "r"; "beta-q"; "--format"; "json" ] in
    assert_equal ~msg:("read via -C=: " ^ r_eq.stdout) 0 r_eq.exit_code;
    assert_equal "beta-q" (Yojson.Safe.from_string r_eq.stdout |> member "quest" |> to_string);
    let r_map = Bp3_cli.run_captured ~cwd:repo_a ~env:base_env [ "-C"; repo_b; "map"; "list"; "--format"; "json" ] in
    assert_equal ~msg:("map list via -C: " ^ r_map.stdout) 0 r_map.exit_code;
    assert_bool "beta-map listed via -C" (Util.contains_sub r_map.stdout "beta-map");
    let r_map_eq = Bp3_cli.run_captured ~cwd:repo_a ~env:base_env [ "-C=" ^ repo_b; "map"; "r"; "beta-map"; "--format"; "json" ] in
    assert_equal ~msg:("map r via -C=: " ^ r_map_eq.stdout) 0 r_map_eq.exit_code;
    assert_equal "beta-map"
      (Yojson.Safe.from_string r_map_eq.stdout |> member "map" |> member "id" |> to_string);
    (* 2b. Unlinked initial cwd helper never raises Sys_error *)
    let vanished = Filename.concat base "vanished" in
    mkdir_p vanished;
    Fun.protect ~finally:(fun () -> Unix.chdir orig_cwd) (fun () ->
      Unix.chdir vanished;
      Unix.rmdir vanished;
      assert_equal "" (Gitx.safe_getcwd ()));
    (* 3. Sequential repeatable -C resolving left-to-right (like git -C) *)
    let r_seq = Bp3_cli.run_captured ~cwd:repo_a ~env:base_env
        [ "-C"; base; "-C"; "repo-b"; "-C"; "sub"; "config"; "--format"; "json" ] in
    assert_equal ~msg:("sequential -C: " ^ r_seq.stdout) 0 r_seq.exit_code;
    assert_equal "repo-b"
      (Yojson.Safe.from_string r_seq.stdout |> member "repo_config" |> member "repo" |> to_string);
    (* 4. Explicit -C overrides ambient BP3_ROOT *)
    let r_ovr = Bp3_cli.run_captured ~cwd:repo_a
        ~env:(("BP3_ROOT", wrong) :: base_env)
        [ "-C"; repo_b; "config"; "--format"; "json" ] in
    assert_equal ~msg:("override BP3_ROOT: " ^ r_ovr.stdout) 0 r_ovr.exit_code;
    assert_equal "repo-b"
      (Yojson.Safe.from_string r_ovr.stdout |> member "repo_config" |> member "repo" |> to_string);
    (* 5. Invalid -C usage -> exit 2 + JSON E_USAGE *)
    List.iter (fun argv ->
      let r = Bp3_cli.run_captured ~cwd:repo_a ~env:base_env argv in
      assert_equal ~msg:("usage exit: " ^ r.stdout) 2 r.exit_code;
      let j = Yojson.Safe.from_string r.stdout in
      assert_equal false (j |> member "ok" |> to_bool);
      assert_equal "E_USAGE" (j |> member "error" |> member "code" |> to_string))
      [ [ "-C" ]; [ "-C"; ""; "config" ]; [ "-C="; "config" ] ];
    (* 6. Missing path and regular file path -> exit 2 + JSON E_NOT_FOUND *)
    List.iter (fun bad ->
      let r = Bp3_cli.run_captured ~cwd:repo_a ~env:base_env [ "-C"; bad; "config" ] in
      assert_equal ~msg:("not_found exit: " ^ r.stdout) 2 r.exit_code;
      let j = Yojson.Safe.from_string r.stdout in
      assert_equal false (j |> member "ok" |> to_bool);
      assert_equal "E_NOT_FOUND" (j |> member "error" |> member "code" |> to_string))
      [ Filename.concat base "no-such-dir"; reg_file ];
    (* 7. Caller cwd & Gitx root restored cleanly after success and error *)
    assert_equal (Unix.realpath orig_cwd) (Unix.realpath (Sys.getcwd ()));
    assert_equal orig_root (Gitx.current_root ()))

let () =
  run_test_tt_main
    ("cli_doors" >::: [
       "case_ready_doors_matrix" >:: case_ready_doors_matrix;
       "case_blocked_doors_matrix" >:: case_blocked_doors_matrix;
       "case_diagram_doors_matrix" >:: case_diagram_doors_matrix;
       "case_scratchpad_doors_matrix" >:: case_scratchpad_doors_matrix;
       "case_red_ink_doors_matrix" >:: case_red_ink_doors_matrix;
       "case_pass_doors_matrix" >:: case_pass_doors_matrix;
       "case_geometric_cycle_cap_cli_matrix" >:: case_geometric_cycle_cap_cli_matrix;
       "case_global_cwd_flag_matrix" >:: case_global_cwd_flag_matrix;
     ])
