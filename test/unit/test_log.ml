(* Unit & QCheck2 property tests for src/log/ (bp3_log). *)
open OUnit2

let base_query ~from_s ~to_s =
  let window =
    match Log.make_window ~from_s ~to_s with
    | Ok w -> w
    | Error m -> failwith m in
  {
    Log.window;
    repos = [];
    kinds = [];
    milestones = false;
    branches = Log.All_local;
    mine = false;
    authors = [];
    limit = None;
    fmt = "json";
  }

let case_kinds_and_tense_normalization _ =
  assert_equal ~printer:string_of_int 7 (List.length Log.all_kinds);
  assert_equal ~printer:string_of_int 6 (List.length Log.milestone_kinds);
  List.iter
    (fun k ->
      let s = Log.kind_to_string k in
      assert_equal (Some k) (Log.kind_of_string s))
    Log.all_kinds;
  assert_equal None (Log.kind_of_string "release,commit");
  assert_equal None (Log.kind_of_string "quest_landed");
  assert_equal (Some "started") (Log.normalize_red_ink_event "start");
  assert_equal (Some "finished") (Log.normalize_red_ink_event "finish");
  assert_equal (Some "canceled") (Log.normalize_red_ink_event "cancel");
  assert_equal None (Log.normalize_red_ink_event "tick");
  assert_equal (Some "started") (Log.normalize_map_event "start");
  assert_equal (Some "wave_passed") (Log.normalize_map_event "wave_pass");
  assert_equal (Some "promoted") (Log.normalize_map_event "promote");
  assert_equal (Some "canceled") (Log.normalize_map_event "cancel");
  assert_equal None (Log.normalize_map_event "quest_merged")

let case_duration_and_window_validation _ =
  assert_equal (Ok (7 * 86400)) (Log.parse_duration_s "7d");
  assert_equal (Ok (12 * 3600)) (Log.parse_duration_s "12h");
  assert_bool "0d refused" (Result.is_error (Log.parse_duration_s "0d"));
  assert_bool "366d refused" (Result.is_error (Log.parse_duration_s "366d"));
  assert_bool "8761h refused" (Result.is_error (Log.parse_duration_s "8761h"));
  assert_bool "bad unit refused" (Result.is_error (Log.parse_duration_s "5w"));
  let now_s = 1797187200 in (* 2026-12-13T18:40:00Z *)
  assert_bool "last + from refused"
    (Result.is_error
       (Log.resolve_window ~now_s ~last:(Some "7d") ~from_raw:(Some "2026-12-06") ~to_raw:None));
  assert_bool "to without from refused"
    (Result.is_error
       (Log.resolve_window ~now_s ~last:None ~from_raw:None ~to_raw:(Some "2026-12-13")));
  assert_bool "from > to refused"
    (Result.is_error
       (Log.resolve_window ~now_s ~last:None ~from_raw:(Some "2026-12-14") ~to_raw:(Some "2026-12-13")));
  match
    Log.resolve_window ~now_s ~last:None
      ~from_raw:(Some "2026-12-12T06:00:00-05:00")
      ~to_raw:(Some "2026-12-13T06:00:00-05:00")
  with
  | Error m -> assert_failure ("unexpected error: " ^ m)
  | Ok w ->
      assert_equal ~printer:Fun.id "2026-12-12T11:00:00Z" w.from_iso;
      assert_equal ~printer:Fun.id "2026-12-13T11:00:00Z" w.to_iso;
      assert_equal ~printer:string_of_int 86400 (w.to_s - w.from_s)

let case_strip_tag_heading _ =
  assert_equal ~printer:Fun.id "Fix vacuous bounce"
    (Log.strip_tag_heading ~tag:"v0.48.1" "# v0.48.1 \xe2\x80\x94 Fix vacuous bounce");
  assert_equal ~printer:Fun.id "Initial release"
    (Log.strip_tag_heading ~tag:"v0.1.0" "v0.1.0 - Initial release");
  assert_equal ~printer:Fun.id "v0.2.0"
    (Log.strip_tag_heading ~tag:"v0.2.0" "# v0.2.0");
  assert_equal ~printer:Fun.id "Plain subject"
    (Log.strip_tag_heading ~tag:"v1.0.0" "Plain subject");
  assert_equal ~printer:Fun.id "v0.48.10 \xe2\x80\x94 Next release"
    (Log.strip_tag_heading ~tag:"v0.48.1" "# v0.48.10 \xe2\x80\x94 Next release");
  assert_equal ~printer:Fun.id "v0.48.1-rc1"
    (Log.strip_tag_heading ~tag:"v0.48.1" "# v0.48.1-rc1");
  assert_equal ~printer:Fun.id "Hotfix"
    (Log.strip_tag_heading ~tag:"v0.48.1" "v0.48.1: Hotfix")

let case_author_filter_fail_closed _ =
  assert_bool "Unfiltered matches any"
    (Log.match_author Log.Unfiltered ~email:"bob@example.com" ~name:"Bob");
  assert_bool "Match [] fails closed"
    (not (Log.match_author (Log.Match []) ~email:"bob@example.com" ~name:"Bob"));
  assert_bool "Match exact email case-insensitive"
    (Log.match_author (Log.Match [ "Alice@Example.COM" ]) ~email:"alice@example.com" ~name:"Alice");
  assert_bool "Match exact name case-insensitive"
    (Log.match_author (Log.Match [ "alice" ]) ~email:"other@example.com" ~name:"Alice");
  assert_bool "No substring false positive"
    (not (Log.match_author (Log.Match [ "ali" ]) ~email:"alice@example.com" ~name:"Alice"))

let case_git_plumbing_parsers _ =
  (* 1. for-each-ref: %x1e-framed multi-line tag bodies with Approver trailer + legacy tags *)
  let tag_raw =
    "\x1ev0.48.1\x001797187020\x00430c430\x00# v0.48.1 \xe2\x80\x94 Fix bounce\x00# v0.48.1 \xe2\x80\x94 Fix bounce\n\nSummary.\n\nApprover: policy:auto_land\nTicket: #174\n\
     \x1ev0.48.0\x001797181000\x001112223\x00Release note\x00Release note\n" in
  let tags = Log.parse_for_each_ref tag_raw in
  assert_equal ~printer:string_of_int 2 (List.length tags);
  let t1 = List.nth tags 0 in
  let t2 = List.nth tags 1 in
  assert_equal ~printer:Fun.id "v0.48.1" t1.rt_tag;
  assert_equal (Some "policy:auto_land") t1.rt_approver;
  assert_equal None t2.rt_approver;
  let ev1 = Log.event_of_tag ~repo:"bp3" ~quest_opt:None t1 in
  let ev2 = Log.event_of_tag ~repo:"bp3" ~quest_opt:None t2 in
  assert_equal (Some (`String "policy:auto_land")) (List.assoc_opt "approver" ev1.ev_meta);
  assert_equal None (List.assoc_opt "approver" ev2.ev_meta);
  (* Legacy newline-delimited 4-field input still parses with rt_approver = None *)
  let legacy_tags = Log.parse_for_each_ref "v0.47.0\x001797100000\x00abc1234\x00Legacy tag\n" in
  assert_equal ~printer:string_of_int 1 (List.length legacy_tags);
  assert_equal None (List.hd legacy_tags).rt_approver;
  (* 2. git log --numstat with pipes/quotes and binary `- -` *)
  let log_raw =
    "\x1eaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\x001797187000\x001797187100\x00alice@example.com\x00Alice\x00feat: pipe | \"quote\" & tab\x00HEAD -> master\n\
     12\t4\tsrc/log/log.ml\n\
     -\t-\tassets/logo.png\n\
     \x1ebbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\x001797186000\x001797186000\x00bob@example.com\x00Bob\x00chore: clean\x00\n\
     3\t1\tREADME.md\n" in
  let commits = Log.parse_git_log_numstat log_raw in
  assert_equal ~printer:string_of_int 2 (List.length commits);
  let c1 = List.hd commits in
  assert_equal ~printer:Fun.id "feat: pipe | \"quote\" & tab" c1.rc_subject;
  assert_equal ~printer:string_of_int 2 c1.rc_files;
  assert_equal ~printer:string_of_int 12 c1.rc_ins;
  assert_equal ~printer:string_of_int 4 c1.rc_dels;
  assert_equal ~printer:string_of_int 1 c1.rc_binary;
  (* 3. scoped quests earliest-ts dedup *)
  let scoped_raw =
    "\x1e2222222\x001797180000\ndocs/quests/2026-12-13-bp3-log/quest.json\n\
     \x1e1111111\x001797170000\ndocs/quests/2026-12-13-bp3-log/quest.json\ndocs/quests/other/notes.md\n" in
  let scoped = Log.parse_scoped_quests_log scoped_raw in
  assert_equal [ ("2026-12-13-bp3-log", 1797170000, "1111111") ] scoped

let case_link_assemble_and_render _ =
  let rel_map = Hashtbl.create 4 in
  Hashtbl.replace rel_map ("bp3", "v0.48.1") "2026-12-13-warden";
  let sha_map = Hashtbl.create 4 in
  let sha = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" in
  Hashtbl.replace sha_map ("bp3", sha) "2026-12-13-warden";
  let q = base_query ~from_s:1797100000 ~to_s:1797200000 in
  let repos =
    [ { Log.rs_name = "bp3"; rs_root = "/tmp/bp3"; rs_mode = "self";
        rs_scanned = true; rs_author_filter = [ "alice@example.com" ] } ] in
  let git_by_repo =
    [
      {
        Log.rg_repo = "bp3";
        rg_author_filter = Log.Match [ "alice@example.com" ];
        rg_tags =
          [
            { rt_tag = "v0.48.1"; rt_ts_s = 1797187020; rt_sha = "430c430";
              rt_subject = "# v0.48.1 \xe2\x80\x94 Fix bounce";
              rt_approver = Some "policy:auto_land" };
            { rt_tag = "v0.48.2"; rt_ts_s = 1797188020; rt_sha = "9999999";
              rt_subject = "Hotfix"; rt_approver = None };
          ];
        rg_scoped =
          [ { rq_slug = "2026-12-13-bp3-log"; rq_ts_s = 1797150000;
              rq_commit_sha = "1234567"; rq_title = Some "Cross-Repo Log"; rq_status = Some "proposed" } ];
        rg_commits =
          [
            { rc_sha = sha; rc_author_ts_s = 1797180000; rc_commit_ts_s = 1797189000;
              rc_author_email = "alice@example.com"; rc_author_name = "Alice";
              rc_subject = "feat: fix"; rc_refs = "master";
              rc_files = 1; rc_ins = 5; rc_dels = 2; rc_binary = 0 };
            { rc_sha = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"; rc_author_ts_s = 1797181000; rc_commit_ts_s = 1797181000;
              rc_author_email = "other@example.com"; rc_author_name = "Other";
              rc_subject = "excluded"; rc_refs = "master";
              rc_files = 1; rc_ins = 1; rc_dels = 0; rc_binary = 0 };
          ];
      };
    ] in
  let rep =
    Log.link_and_assemble ~query:q ~repos ~sqlite_events:[]
      ~release_quest_map:rel_map ~commit_quest_map:sha_map ~git_by_repo ~warnings:[] in
  assert_equal ~printer:string_of_int 4 (List.length rep.rep_events);
  assert_bool "not truncated" (not rep.rep_truncated);
  let j = Log.to_json rep in
  assert_bool "ok true" Yojson.Safe.Util.(j |> member "ok" |> to_bool);
  let rel1 =
    List.find (fun (e : Log.event) -> e.ev_ref = "v0.48.1") rep.rep_events in
  assert_equal ~printer:Fun.id "Fix bounce" rel1.ev_title;
  assert_equal (`String "2026-12-13-warden") (List.assoc "quest" rel1.ev_meta);
  let rel2 =
    List.find (fun (e : Log.event) -> e.ev_ref = "v0.48.2") rep.rep_events in
  assert_equal `Null (List.assoc "quest" rel2.ev_meta);
  let c1 =
    List.find (fun (e : Log.event) -> e.ev_kind = Log.Commit) rep.rep_events in
  assert_equal (`String "2026-12-13-warden") (List.assoc "quest" c1.ev_meta);
  let tbl = Log.to_table rep in
  assert_bool "table header" (String.starts_with ~prefix:"TS" tbl);
  assert_bool "table mentions quest:scoped" (Util.contains_sub tbl "quest:scoped")

let law_utc_epoch_iso_roundtrip =
  let open QCheck2.Gen in
  QCheck2.Test.make ~count:300 ~name:"law_utc_epoch_iso_roundtrip"
    (int_range 946684800 2208988800) (* 2000-01-01 .. 2040-01-01 *)
    (fun ts_s ->
      let iso = Db.format_utc_iso ts_s in
      Util.epoch_int_of_iso_or_date ~end_of_day:false iso = Some ts_s)

let law_offset_normalization_ordering =
  let open QCheck2.Gen in
  QCheck2.Test.make ~count:200 ~name:"law_offset_normalization_ordering"
    (pair (int_range 1700000000 1850000000) (int_range (-11) 11))
    (fun (utc_s, off_h) ->
      let local_s = utc_s + off_h * 3600 in
      let base = Db.format_utc_iso local_s in
      let prefix = String.sub base 0 19 in
      let sign = if off_h >= 0 then '+' else '-' in
      let iso_off = Printf.sprintf "%s%c%02d:00" prefix sign (abs off_h) in
      Util.epoch_int_of_iso_or_date ~end_of_day:false iso_off = Some utc_s)

let law_sort_idempotent_and_limit_newest =
  let open QCheck2.Gen in
  let ev_gen =
    let* ts_s = int_range 1797100000 1797199999 in
    let* id_n = int_range 1 500 in
    let* repo = oneof_list [ "bp3"; "esc3"; "dewey" ] in
    return
      {
        Log.ev_id = Printf.sprintf "bp3:commit:%s:%06d" repo id_n;
        ev_ts = Db.format_utc_iso ts_s;
        ev_ts_s = ts_s;
        ev_repo = repo;
        ev_kind = Log.Commit;
        ev_ref = Printf.sprintf "%06d" id_n;
        ev_title = "msg";
        ev_meta = [];
      } in
  QCheck2.Test.make ~count:200 ~name:"law_sort_idempotent_and_limit_newest"
    (pair (list_size (int_range 0 25) ev_gen) (int_range 1 15))
    (fun (evs, lim) ->
      let q_all = base_query ~from_s:1797100000 ~to_s:1797199999 in
      let q_lim = { q_all with limit = Some lim } in
      let empty_rel = Hashtbl.create 1 and empty_sha = Hashtbl.create 1 in
      let rep_all =
        Log.link_and_assemble ~query:q_all ~repos:[] ~sqlite_events:evs
          ~release_quest_map:empty_rel ~commit_quest_map:empty_sha ~git_by_repo:[] ~warnings:[] in
      let rep_again =
        Log.link_and_assemble ~query:q_all ~repos:[] ~sqlite_events:rep_all.rep_events
          ~release_quest_map:empty_rel ~commit_quest_map:empty_sha ~git_by_repo:[] ~warnings:[] in
      let rep_lim =
        Log.link_and_assemble ~query:q_lim ~repos:[] ~sqlite_events:evs
          ~release_quest_map:empty_rel ~commit_quest_map:empty_sha ~git_by_repo:[] ~warnings:[] in
      let idempotent = rep_all.rep_events = rep_again.rep_events in
      let total = List.length rep_all.rep_events in
      let lim_len_ok = List.length rep_lim.rep_events = min total lim in
      let trunc_ok = rep_lim.rep_truncated = (total > lim) in
      let is_suffix =
        let drop = total - List.length rep_lim.rep_events in
        let rec drop_k k xs =
          if k <= 0 then xs else match xs with [] -> [] | _ :: tl -> drop_k (k - 1) tl in
        drop_k drop rep_all.rep_events = rep_lim.rep_events in
      idempotent && lim_len_ok && trunc_ok && is_suffix)

let with_temp_dir f =
  let d = Filename.temp_dir "bp3-test-log." "" in
  let rec rm_rf p =
    match Unix.lstat p with
    | { Unix.st_kind = Unix.S_DIR; _ } ->
        Array.iter
          (fun e -> rm_rf (Filename.concat p e))
          (try Sys.readdir p with Sys_error _ -> [||]);
        (try Unix.rmdir p with Unix.Unix_error _ -> ())
    | _ -> (try Unix.unlink p with Unix.Unix_error _ -> ())
    | exception Unix.Unix_error _ -> () in
  Fun.protect ~finally:(fun () -> rm_rf d) (fun () -> f d)

let run_git_ok ?(env = []) dir args =
  let overrides =
    [ ("GIT_CONFIG_NOSYSTEM", "1"); ("GIT_CONFIG_GLOBAL", "/dev/null") ] @ env in
  match
    Gitx.run_argv_timeout ~overrides ~stderr_mode:`Separate ~cap_mode:`Unbounded
      ~timeout_s:10.0 ("git" :: "-C" :: dir :: args)
  with
  | `Ok (0, out, _) -> String.trim out
  | `Ok (c, out, err) ->
      assert_failure
        (Printf.sprintf "git %s failed (%d): %s %s" (String.concat " " args) c out err)
  | _ -> assert_failure ("git failed: " ^ String.concat " " args)

let write_text path content =
  Util.mkdir_p (Filename.dirname path);
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () -> output_string oc content)

let case_io_absent_v4_corrupt_and_unknown_repo _ =
  with_temp_dir (fun d ->
      let q = base_query ~from_s:1797000000 ~to_s:1797200000 in
      (* 1. Absent DB -> W_DB_ABSENT, file not created *)
      let absent = Filename.concat d "absent.sqlite" in
      (match Log_io.run ~db_path:absent q with
       | Error e -> assert_failure ("expected Ok on absent DB, got " ^ e.ce_code)
       | Ok rep ->
           assert_equal [] rep.rep_events;
           assert_equal [ "W_DB_ABSENT" ] (List.map (fun (w : Log.warning) -> w.w_code) rep.rep_warnings);
           assert_bool "absent DB not created" (not (Sys.file_exists absent)));
      (* 2. Schema v4 DB -> Error E_DB_ERROR exit 1 *)
      let v4 = Filename.concat d "v4.sqlite" in
      let raw = Sqlite3.db_open v4 in
      Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close raw)) (fun () ->
          ignore (Sqlite3.exec raw "PRAGMA user_version = 4;"));
      (match Log_io.run ~db_path:v4 q with
       | Ok _ -> assert_failure "expected E_DB_ERROR on v4 DB"
       | Error e ->
           assert_equal ~printer:Fun.id "E_DB_ERROR" e.ce_code;
           assert_equal ~printer:string_of_int 1 e.ce_exit);
      (* 3. Corrupt DB -> Error E_DB_ERROR exit 1 *)
      let corrupt = Filename.concat d "corrupt.sqlite" in
      write_text corrupt "not-a-sqlite-file";
      (match Log_io.run ~db_path:corrupt q with
       | Ok _ -> assert_failure "expected E_DB_ERROR on corrupt DB"
       | Error e ->
           assert_equal ~printer:Fun.id "E_DB_ERROR" e.ce_code;
           assert_equal ~printer:string_of_int 1 e.ce_exit);
      (* 4. Unknown --repo -> Error E_NOT_FOUND exit 2 *)
      let v5 = Filename.concat d "v5.sqlite" in
      ignore (Db.info ~path:v5 ());
      match Log_io.run ~db_path:v5 { q with repos = [ "no-such-repo" ] } with
      | Ok _ -> assert_failure "expected E_NOT_FOUND on unknown repo"
      | Error e ->
          assert_equal ~printer:Fun.id "E_NOT_FOUND" e.ce_code;
          assert_equal ~printer:string_of_int 2 e.ce_exit)

let case_io_real_git_sqlite_linking_branches_and_warnings _ =
  with_temp_dir (fun d ->
      let db_path = Filename.concat d "bp3.sqlite" in
      let alpha_dir = Filename.concat d "alpha" in
      let unborn_dir = Filename.concat d "unborn" in
      let missing_dir = Filename.concat d "gone" in
      Unix.mkdir alpha_dir 0o755;
      Unix.mkdir unborn_dir 0o755;
      ignore (run_git_ok alpha_dir [ "init"; "-b"; "master" ]);
      ignore (run_git_ok alpha_dir [ "config"; "user.name"; "Alice" ]);
      ignore (run_git_ok alpha_dir [ "config"; "user.email"; "alice@example.com" ]);
      ignore (run_git_ok unborn_dir [ "init"; "-b"; "master" ]);
      (* Commit 1 on master: backdated author date INSIDE window, committer date AFTER window! *)
      write_text (Filename.concat alpha_dir "docs/quests/2026-12-12-alpha-q/quest.json")
        {|{"version":1,"quest":"2026-12-12-alpha-q","title":"Alpha Quest Title","status":"proposed"}|};
      ignore (run_git_ok alpha_dir [ "add"; "." ]);
      ignore
        (run_git_ok
           ~env:[ ("GIT_AUTHOR_DATE", "2026-12-12T12:00:00Z");
                  ("GIT_COMMITTER_DATE", "2026-12-20T12:00:00Z") ]
           alpha_dir [ "commit"; "-m"; "docs(quest): scope alpha-q" ]);
      let sha1 = run_git_ok alpha_dir [ "rev-parse"; "HEAD" ] in
      (* Annotated tag v0.1.0 linked to alpha-q + standalone tag v0.1.1 *)
      ignore
        (run_git_ok
           ~env:[ ("GIT_COMMITTER_DATE", "2026-12-12T15:00:00Z") ]
           alpha_dir [ "tag"; "-a"; "--cleanup=verbatim"; "v0.1.0"; "-m"; "# v0.1.0 \xe2\x80\x94 Alpha Quest Title" ]);
      ignore
        (run_git_ok
           ~env:[ ("GIT_COMMITTER_DATE", "2026-12-12T16:00:00Z") ]
           alpha_dir [ "tag"; "-a"; "v0.1.1"; "-m"; "Standalone hotfix" ]);
      (* Commit 2 on feature branch quest/wip by Bob *)
      ignore (run_git_ok alpha_dir [ "checkout"; "-b"; "quest/wip" ]);
      write_text (Filename.concat alpha_dir "wip.txt") "hello\n";
      ignore (run_git_ok alpha_dir [ "add"; "wip.txt" ]);
      ignore
        (run_git_ok
           ~env:[ ("GIT_AUTHOR_NAME", "Bob"); ("GIT_AUTHOR_EMAIL", "bob@example.com");
                  ("GIT_AUTHOR_DATE", "2026-12-12T17:00:00Z");
                  ("GIT_COMMITTER_DATE", "2026-12-12T17:00:00Z") ]
           alpha_dir [ "commit"; "-m"; "feat: wip branch commit" ]);
      ignore (run_git_ok alpha_dir [ "checkout"; "master" ]);
      (* Populate SQLite v5 DB *)
      Db.with_db ~path:db_path (fun db ->
          let add_repo name path =
            Db.exec_params db
              "INSERT INTO repos (name, root_path, mode, added_at, last_seen_at) VALUES (?, ?, 'host', '2026-12-12T00:00:00Z', '2026-12-12T00:00:00Z');"
              [ Sqlite3.Data.TEXT name; Sqlite3.Data.TEXT path ];
            Db.query_int db "SELECT repo_id FROM repos WHERE name = ?;" [ Sqlite3.Data.TEXT name ] in
          let rid_alpha = add_repo "alpha" alpha_dir in
          ignore (add_repo "unborn" unborn_dir);
          ignore (add_repo "missing" missing_dir);
          Db.exec_params db
            "INSERT INTO quests (repo_id, slug, map_slug, goal_type, status, depends_on_json, started_at, landed_at, release_tag, created_at) \
             VALUES (?, '2026-12-12-alpha-q', NULL, 'default', 'landed', '[]', '2026-12-12T13:00:00Z', '2026-12-12T15:00:00Z', 'v0.1.0', '2026-12-12T13:00:00Z');"
            [ Sqlite3.Data.INT (Int64.of_int rid_alpha) ];
          Db.exec_params db
            "INSERT INTO ledger_events (repo_id, quest, node, seq, ts, edge, from_st, to_st, cycle, commit_sha, verdict, reason, harness, model, decider, bp3_version) \
             VALUES (?, '2026-12-12-alpha-q', 'n1', 1, '2026-12-12T12:30:00Z', 'handoff', 'todo', 'handed_off', 1, ?, NULL, 'done', 'agy', 'flash', 'agent', '0.48.1');"
            [ Sqlite3.Data.INT (Int64.of_int rid_alpha); Sqlite3.Data.TEXT sha1 ];
          Db.exec_params db
            "INSERT INTO red_ink_events (repo_id, target_kind, target_slug, seq, kind, slice, payload_json, artifact_sha256, ts) \
             VALUES (?, 'quest', '2026-12-12-alpha-q', 1, 'finish', 'settled', '{}', 'abc', '2026-12-12T12:45:00Z');"
            [ Sqlite3.Data.INT (Int64.of_int rid_alpha) ];
          Db.exec_params db
            "INSERT INTO map_events (repo_id, map_slug, ts, edge, wave, quest, commit_sha, decider, reason) \
             VALUES (?, 'm1', '2026-12-12T14:00:00Z', 'wave_pass', 1, NULL, NULL, 'human', 'ok');"
            [ Sqlite3.Data.INT (Int64.of_int rid_alpha) ];
          Db.exec_params db
            "INSERT INTO deployments (repo_id, target, kind, ref_tag, commit_sha, status, exit_code, triggered_by, detail, created_at) \
             VALUES (?, 'local_tool', 'local_tool', 'v0.1.0', ?, 'ok', 0, 'release', '', '2026-12-12T15:01:00Z');"
            [ Sqlite3.Data.INT (Int64.of_int rid_alpha); Sqlite3.Data.TEXT sha1 ];
          (* Tickets: one valid for alpha, one unregistered to_repo, one NULL resolved_at *)
          Db.exec_params db
            "INSERT INTO tickets (from_repo, to_repo, kind, title, body, status, resolved_at, created_at) \
             VALUES ('bp3', 'alpha', 'feature', 'Add alpha log', '', 'done', '2026-12-12T15:05:00Z', '2026-12-12T10:00:00Z');" [];
          Db.exec_params db
            "INSERT INTO tickets (from_repo, to_repo, kind, title, body, status, resolved_at, created_at) \
             VALUES ('bp3', 'unregistered', 'bug', 'Ignore me', '', 'done', '2026-12-12T15:06:00Z', '2026-12-12T10:00:00Z');" [];
          Db.exec_params db
            "INSERT INTO tickets (from_repo, to_repo, kind, title, body, status, resolved_at, created_at) \
             VALUES ('bp3', 'alpha', 'bug', 'Still open', '', 'open', NULL, '2026-12-12T10:00:00Z');" []);
      let from_s = Option.get (Util.epoch_int_of_iso_or_date ~end_of_day:false "2026-12-12") in
      let to_s = Option.get (Util.epoch_int_of_iso_or_date ~end_of_day:true "2026-12-12") in
      let q_all = base_query ~from_s ~to_s in
      (* Run unfiltered All_local *)
      (match Log_io.run ~db_path q_all with
       | Error e -> assert_failure ("unexpected error: " ^ e.ce_code ^ " " ^ e.ce_guidance)
       | Ok rep ->
           (* Missing repo warns once; unborn repo produces 0 warnings *)
           assert_equal [ "W_REPO_UNAVAILABLE" ]
             (List.map (fun (w : Log.warning) -> w.w_code) rep.rep_warnings);
           let find_ev pred = List.find_opt pred rep.rep_events in
           (* Backdated GIT_AUTHOR_DATE commit (committer date 2026-12-20 > to_s) MUST appear! *)
           assert_bool "backdated author-date commit captured"
             (find_ev (fun e -> e.ev_kind = Log.Commit && e.ev_ref = Log.short_sha sha1) <> None);
           (* Feature branch commit appears under All_local *)
           assert_bool "quest/wip commit captured under All_local"
             (find_ev (fun e -> e.ev_kind = Log.Commit && e.ev_title = "feat: wip branch commit") <> None);
           (* Quest-backed release v0.1.0 linked; v0.1.1 null *)
           let r1 = Option.get (find_ev (fun e -> e.ev_kind = Log.Release && e.ev_ref = "v0.1.0")) in
           assert_equal (`String "2026-12-12-alpha-q") (List.assoc "quest" r1.ev_meta);
           assert_equal ~printer:Fun.id "Alpha Quest Title" r1.ev_title;
           let r2 = Option.get (find_ev (fun e -> e.ev_kind = Log.Release && e.ev_ref = "v0.1.1")) in
           assert_equal `Null (List.assoc "quest" r2.ev_meta);
           (* Scoped quest + SQLite started/landed enriched with title *)
           let q_land =
             Option.get (find_ev (fun e -> e.ev_id = "bp3:quest:alpha:2026-12-12-alpha-q:landed")) in
           assert_equal ~printer:Fun.id "Alpha Quest Title" q_land.ev_title;
           assert_bool "scoped quest captured"
             (find_ev (fun e -> e.ev_id = "bp3:quest:alpha:2026-12-12-alpha-q:scoped") <> None);
           (* Past-tense red_ink & map *)
           let ri = Option.get (find_ev (fun e -> e.ev_kind = Log.Red_ink)) in
           assert_equal (`String "finished") (List.assoc "event" ri.ev_meta);
           let mp = Option.get (find_ev (fun e -> e.ev_kind = Log.Map)) in
           assert_equal (`String "wave_passed") (List.assoc "event" mp.ev_meta);
           (* Tickets strictly scoped to registered alpha & non-null resolved_at *)
           let tks = List.filter (fun (e : Log.event) -> e.ev_kind = Log.Ticket) rep.rep_events in
           assert_equal ~printer:string_of_int 1 (List.length tks);
           assert_equal ~printer:Fun.id "alpha" (List.hd tks).ev_repo);
      (* Run --branches default + --mine: excludes Bob's wip commit and keeps Alice's master commit *)
      (match Log_io.run ~db_path { q_all with branches = Log.Default_only; mine = true; repos = [ "alpha" ] } with
       | Error e -> assert_failure ("unexpected error: " ^ e.ce_code)
       | Ok rep ->
           let commits = List.filter (fun (e : Log.event) -> e.ev_kind = Log.Commit) rep.rep_events in
           assert_equal ~printer:string_of_int 1 (List.length commits);
           assert_equal ~printer:Fun.id (Log.short_sha sha1) (List.hd commits).ev_ref);
      (* Run --mine on a repo with unset git user identity -> fail closed W_IDENTITY_UNSET + 0 commits *)
      let noid_dir = Filename.concat d "noid" in
      Unix.mkdir noid_dir 0o755;
      ignore (run_git_ok noid_dir [ "init"; "-b"; "master" ]);
      write_text (Filename.concat noid_dir "a.txt") "x\n";
      ignore (run_git_ok noid_dir [ "add"; "a.txt" ]);
      ignore
        (run_git_ok
           ~env:[ ("GIT_AUTHOR_NAME", "Anon"); ("GIT_AUTHOR_EMAIL", "anon@example.com");
                  ("GIT_COMMITTER_NAME", "Anon"); ("GIT_COMMITTER_EMAIL", "anon@example.com");
                  ("GIT_AUTHOR_DATE", "2026-12-12T12:00:00Z");
                  ("GIT_COMMITTER_DATE", "2026-12-12T12:00:00Z") ]
           noid_dir [ "commit"; "-m"; "should not leak" ]);
      Db.with_db ~path:db_path (fun db ->
          Db.exec_params db
            "INSERT INTO repos (name, root_path, mode, added_at, last_seen_at) VALUES ('noid', ?, 'host', '2026-12-12T00:00:00Z', '2026-12-12T00:00:00Z');"
            [ Sqlite3.Data.TEXT noid_dir ]);
      match
        Log_io.run ~db_path
          ~git_env:[ ("GIT_CONFIG_GLOBAL", "/dev/null"); ("GIT_CONFIG_NOSYSTEM", "1") ]
          { q_all with mine = true; repos = [ "noid" ]; kinds = [ Log.Commit ] }
      with
      | Error e -> assert_failure ("unexpected error: " ^ e.ce_code)
      | Ok rep ->
          assert_equal [] rep.rep_events;
          assert_equal [ "W_IDENTITY_UNSET" ]
            (List.map (fun (w : Log.warning) -> w.w_code) rep.rep_warnings))

let case_cli_parse_args_trim_format _ =
  match Log_cli.parse_args ~now_s:1797187200 [ "--format"; " table " ] with
  | Ok q -> assert_equal ~printer:Fun.id "table" q.fmt
  | Error e -> assert_failure ("unexpected error: " ^ e.ce_code)

let case_parse_git_config_regexp _ =
  assert_equal [ "a@b.com"; "Alice Smith" ]
    (Log_io.parse_git_config_regexp "user.name Global\nuser.email a@b.com\nuser.name Alice Smith\n");
  assert_equal [ "only@x.io" ] (Log_io.parse_git_config_regexp "user.email only@x.io\n");
  assert_equal [] (Log_io.parse_git_config_regexp "")

let () =
  run_test_tt_main
    ("log"
     >::: [
            "case_kinds_and_tense_normalization" >:: case_kinds_and_tense_normalization;
            "case_duration_and_window_validation" >:: case_duration_and_window_validation;
            "case_strip_tag_heading" >:: case_strip_tag_heading;
            "case_author_filter_fail_closed" >:: case_author_filter_fail_closed;
            "case_git_plumbing_parsers" >:: case_git_plumbing_parsers;
            "case_parse_git_config_regexp" >:: case_parse_git_config_regexp;
            "case_link_assemble_and_render" >:: case_link_assemble_and_render;
            "case_cli_parse_args_trim_format" >:: case_cli_parse_args_trim_format;
            "case_io_absent_v4_corrupt_and_unknown_repo" >:: case_io_absent_v4_corrupt_and_unknown_repo;
            "case_io_real_git_sqlite_linking_branches_and_warnings"
            >:: case_io_real_git_sqlite_linking_branches_and_warnings;
            QCheck_ounit.to_ounit2_test law_utc_epoch_iso_roundtrip;
            QCheck_ounit.to_ounit2_test law_offset_normalization_ordering;
            QCheck_ounit.to_ounit2_test law_sort_idempotent_and_limit_newest;
          ])
