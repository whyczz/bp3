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
    (Log.strip_tag_heading ~tag:"v1.0.0" "Plain subject")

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
  (* 1. for-each-ref *)
  let tag_raw =
    "v0.48.1\x001797187020\x00430c430\x00# v0.48.1 \xe2\x80\x94 Fix bounce\n\
     v0.48.0\x001797181000\x001112223\x00Release note\n" in
  let tags = Log.parse_for_each_ref tag_raw in
  assert_equal ~printer:string_of_int 2 (List.length tags);
  assert_equal ~printer:Fun.id "v0.48.1" (List.hd tags).rt_tag;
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
              rt_subject = "# v0.48.1 \xe2\x80\x94 Fix bounce" };
            { rt_tag = "v0.48.2"; rt_ts_s = 1797188020; rt_sha = "9999999";
              rt_subject = "Hotfix" };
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

let () =
  run_test_tt_main
    ("log"
     >::: [
            "case_kinds_and_tense_normalization" >:: case_kinds_and_tense_normalization;
            "case_duration_and_window_validation" >:: case_duration_and_window_validation;
            "case_strip_tag_heading" >:: case_strip_tag_heading;
            "case_author_filter_fail_closed" >:: case_author_filter_fail_closed;
            "case_git_plumbing_parsers" >:: case_git_plumbing_parsers;
            "case_link_assemble_and_render" >:: case_link_assemble_and_render;
            QCheck_ounit.to_ounit2_test law_utc_epoch_iso_roundtrip;
            QCheck_ounit.to_ounit2_test law_offset_normalization_ordering;
            QCheck_ounit.to_ounit2_test law_sort_idempotent_and_limit_newest;
          ])
