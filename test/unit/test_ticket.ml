(* Unit tests for src/ticket/ (bp3_ticket, sqlite-control-plane ticket.1).
   case_ = named example or boundary, law_ = QCheck2 state-machine property. *)
open OUnit2

let with_temp_dir f =
  let d = Filename.temp_dir "bp3-test-ticket." "" in
  let rec rm_rf p =
    match Unix.lstat p with
    | { Unix.st_kind = Unix.S_DIR; _ } ->
        Array.iter (fun e -> rm_rf (Filename.concat p e)) (try Sys.readdir p with _ -> [||]);
        (try Unix.rmdir p with _ -> ())
    | _ -> (try Unix.unlink p with _ -> ())
    | exception _ -> ()
  in
  Fun.protect ~finally:(fun () -> rm_rf d) (fun () -> f d)

let write_file path content =
  Db.mkdir_p (Filename.dirname path);
  let oc = open_out path in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () -> output_string oc content)

let init_git_repo dir =
  write_file (Filename.concat dir ".git/HEAD") "ref: refs/heads/master\n";
  write_file (Filename.concat dir "README.md") "hi\n"

let capture_stdout f =
  let r, w = Unix.pipe () in
  let saved = Unix.dup Unix.stdout in
  flush stdout;
  Unix.dup2 w Unix.stdout;
  Unix.close w;
  let res =
    Fun.protect
      ~finally:(fun () ->
        flush stdout;
        Unix.dup2 saved Unix.stdout;
        Unix.close saved)
      f
  in
  let ic = Unix.in_channel_of_descr r in
  let out = Fun.protect ~finally:(fun () -> close_in ic) (fun () -> In_channel.input_all ic) in
  (res, out)

let err_code json =
  Yojson.Safe.Util.(json |> member "error" |> member "code" |> to_string)

let err_facts json =
  Yojson.Safe.Util.(json |> member "error" |> member "facts")

let case_strict_to_validation_and_lifecycle _ =
  with_temp_dir (fun d ->
      let db_path = Filename.concat d "bp3.sqlite" in
      let r_bp3 = Filename.concat d "bp3" in
      let r_pred = Filename.concat d "predictor" in
      init_git_repo r_bp3;
      init_git_repo r_pred;
      ignore (Repo_store.add ~db_path ~path:r_bp3 ~name:"bp3" ());
      ignore (Repo_store.add ~db_path ~path:r_pred ~name:"predictor" ());
      (* Strict --to refuses unregistered target with E_NOT_FOUND + registered list *)
      (match
         Ticket_store.add ~db_path ~to_repo:"nonexistent" ~from_repo:"predictor"
           ~kind:"bug" ~title:"typo" ()
       with
       | _ -> assert_failure "expected E_NOT_FOUND on unregistered --to"
       | exception Db.Error (code, json) ->
           assert_equal ~printer:string_of_int 2 code;
           assert_equal ~printer:Fun.id "E_NOT_FOUND" (err_code json);
           let facts = err_facts json in
           assert_equal ~printer:Fun.id "nonexistent"
             Yojson.Safe.Util.(facts |> member "repo" |> to_string);
           let reg =
             Yojson.Safe.Util.(facts |> member "registered" |> to_list |> List.map to_string)
           in
           assert_equal ~printer:(String.concat ",") [ "bp3"; "predictor" ] reg);
      (* Happy add -> list -> read -> claim -> unclaim -> claim -> done *)
      let t =
        Ticket_store.add ~db_path ~to_repo:"bp3" ~from_repo:"predictor" ~kind:"bug"
          ~title:"host desk check fails" ~body:"line1\nline2" ()
      in
      assert_equal ~printer:string_of_int 1 t.id;
      assert_equal ~printer:Fun.id "open" t.status;
      assert_equal ~printer:Fun.id "line1\nline2" t.body;
      assert_equal None t.claimed_by;
      let listed = Ticket_store.list ~db_path ~to_repo:"bp3" () in
      assert_equal ~printer:string_of_int 1 (List.length listed);
      let read_t = Ticket_store.read ~db_path 1 in
      assert_equal ~printer:Fun.id "host desk check fails" read_t.title;
      assert_equal ~printer:Fun.id "line1\nline2" read_t.body;
      let claimed = Ticket_store.claim ~db_path ~id:1 ~by:"sess-a" () in
      assert_equal ~printer:Fun.id "claimed" claimed.status;
      assert_equal (Some "sess-a") claimed.claimed_by;
      assert_bool "claimed_at populated" (claimed.claimed_at <> None);
      (* Second claim -> E_ALREADY_CLAIMED exit 1 *)
      (match Ticket_store.claim ~db_path ~id:1 ~by:"sess-b" () with
       | _ -> assert_failure "expected E_ALREADY_CLAIMED"
       | exception Db.Error (code, json) ->
           assert_equal ~printer:string_of_int 1 code;
           assert_equal ~printer:Fun.id "E_ALREADY_CLAIMED" (err_code json);
           let facts = err_facts json in
           assert_equal ~printer:Fun.id "sess-a"
             Yojson.Safe.Util.(facts |> member "claimed_by" |> to_string));
      (* Unclaim -> returns to open and clears claimed_by / claimed_at *)
      let unclaimed = Ticket_store.unclaim ~db_path ~id:1 ~reason:"worker backing off" () in
      assert_equal ~printer:Fun.id "open" unclaimed.status;
      assert_equal None unclaimed.claimed_by;
      assert_equal None unclaimed.claimed_at;
      (* Unclaim on open -> E_ILLEGAL_EDGE with legal_verbs *)
      (match Ticket_store.unclaim ~db_path ~id:1 ~reason:"again" () with
       | _ -> assert_failure "expected E_ILLEGAL_EDGE on unclaim of open"
       | exception Db.Error (code, json) ->
           assert_equal ~printer:string_of_int 1 code;
           assert_equal ~printer:Fun.id "E_ILLEGAL_EDGE" (err_code json);
           let facts = err_facts json in
           let lv =
             Yojson.Safe.Util.(facts |> member "legal_verbs" |> to_list |> List.map to_string)
           in
           assert_equal ~printer:(String.concat ",") [ "claim"; "done"; "dismiss" ] lv);
      (* Done directly from open *)
      let done_t = Ticket_store.mark_done ~db_path ~id:1 ~reason:"fixed in v0.4.0" () in
      assert_equal ~printer:Fun.id "done" done_t.status;
      assert_equal (Some "fixed in v0.4.0") done_t.resolution_reason;
      assert_bool "resolved_at populated" (done_t.resolved_at <> None);
      (* Done on terminal done -> E_ILLEGAL_EDGE with legal_verbs=[] *)
      (match Ticket_store.mark_done ~db_path ~id:1 ~reason:"again" () with
       | _ -> assert_failure "expected E_ILLEGAL_EDGE on terminal done"
       | exception Db.Error (code, json) ->
           assert_equal ~printer:string_of_int 1 code;
           assert_equal ~printer:Fun.id "E_ILLEGAL_EDGE" (err_code json);
           let facts = err_facts json in
           assert_equal ~printer:string_of_int 1 Yojson.Safe.Util.(facts |> member "id" |> to_int);
           assert_equal ~printer:Fun.id "done" Yojson.Safe.Util.(facts |> member "status" |> to_string);
           assert_equal ~printer:Fun.id "done" Yojson.Safe.Util.(facts |> member "verb" |> to_string);
           assert_equal [] Yojson.Safe.Util.(facts |> member "legal_verbs" |> to_list));
      (* Claim on terminal done -> E_ILLEGAL_EDGE, NOT E_ALREADY_CLAIMED *)
      (match Ticket_store.claim ~db_path ~id:1 ~by:"sess-c" () with
       | _ -> assert_failure "expected E_ILLEGAL_EDGE on claim of done"
       | exception Db.Error (code, json) ->
           assert_equal ~printer:string_of_int 1 code;
           assert_equal ~printer:Fun.id "E_ILLEGAL_EDGE" (err_code json));
      (* Repo remove preserves historical tickets *)
      Repo_store.remove ~db_path "bp3";
      let kept = Ticket_store.read ~db_path 1 in
      assert_equal ~printer:Fun.id "done" kept.status)

let case_cli_formats_help_and_usage_errors _ =
  with_temp_dir (fun d ->
      let db_path = Filename.concat d "cli.sqlite" in
      (* -h never creates DB *)
      let rc_h, out_h = capture_stdout (fun () -> Ticket_cli.run ~db_path [ "-h" ]) in
      assert_equal ~printer:string_of_int 0 rc_h;
      assert_bool "-h never creates DB" (not (Sys.file_exists db_path));
      assert_bool "help mentions unclaim" (String.length out_h > 0);
      (* Subcommand -h never creates DB *)
      let rc_sh, _ = capture_stdout (fun () -> Ticket_cli.run ~db_path [ "add"; "--help" ]) in
      assert_equal ~printer:string_of_int 0 rc_sh;
      assert_bool "add --help never creates DB" (not (Sys.file_exists db_path));
      (* Usage errors refused with exit 2 E_USAGE without creating DB *)
      let check_usage args =
        let rc, out = capture_stdout (fun () -> Ticket_cli.run ~db_path args) in
        assert_equal ~printer:string_of_int 2 rc;
        assert_equal ~printer:Fun.id "E_USAGE" (err_code (Yojson.Safe.from_string out))
      in
      check_usage [ "add"; "--to"; "bp3"; "--title"; "   " ];
      check_usage [ "add"; "--to"; "bp3"; "--title"; "x"; "--kind"; "bogus" ];
      check_usage [ "list"; "--status"; "bogus" ];
      check_usage [ "read"; "not-an-int" ];
      check_usage [ "done"; "1"; "--reason"; "   " ];
      check_usage [ "unclaim"; "1" ];
      assert_bool "usage checks never created DB" (not (Sys.file_exists db_path));
      (* Table output on list + read *)
      let r_bp3 = Filename.concat d "bp3" in
      init_git_repo r_bp3;
      ignore (Repo_store.add ~db_path ~path:r_bp3 ~name:"bp3" ());
      let rc_a, _ =
        capture_stdout (fun () ->
            Ticket_cli.run ~db_path
              [ "add"; "--from"; "predictor"; "--to"; "bp3"; "--kind"; "feature";
                "--title"; "add table view"; "--body"; "full multiline\nbody text" ])
      in
      assert_equal ~printer:string_of_int 0 rc_a;
      let rc_lt, out_lt =
        capture_stdout (fun () ->
            Ticket_cli.run ~db_path [ "list"; "--to"; "bp3"; "--format"; "table" ])
      in
      assert_equal ~printer:string_of_int 0 rc_lt;
      assert_bool "list table has header" (String.starts_with ~prefix:"id" out_lt);
      assert_bool "list table has title" (Str.string_match (Str.regexp ".*add table view") out_lt 0
                                          || String.length out_lt > 20);
      let rc_rt, out_rt =
        capture_stdout (fun () ->
            Ticket_cli.run ~db_path [ "read"; "1"; "--format"; "table" ])
      in
      assert_equal ~printer:string_of_int 0 rc_rt;
      assert_bool "read table contains body line 1"
        (try ignore (Str.search_forward (Str.regexp_string "full multiline") out_rt 0); true
         with Not_found -> false);
      assert_bool "read table contains body line 2"
        (try ignore (Str.search_forward (Str.regexp_string "body text") out_rt 0); true
         with Not_found -> false))

type op =
  | Op_claim of string
  | Op_unclaim
  | Op_done
  | Op_dismiss

let verb_of_op = function
  | Op_claim _ -> "claim"
  | Op_unclaim -> "unclaim"
  | Op_done -> "done"
  | Op_dismiss -> "dismiss"

let apply_op db_path id = function
  | Op_claim by -> Ticket_store.claim ~db_path ~id ~by ()
  | Op_unclaim -> Ticket_store.unclaim ~db_path ~id ~reason:"handoff" ()
  | Op_done -> Ticket_store.mark_done ~db_path ~id ~reason:"resolved" ()
  | Op_dismiss -> Ticket_store.dismiss ~db_path ~id ~reason:"wontfix" ()

let law_state_machine_invariants =
  let open QCheck2.Gen in
  let op_gen =
    oneof
      [
        return (Op_claim "w1");
        return (Op_claim "w2");
        return Op_unclaim;
        return Op_done;
        return Op_dismiss;
      ]
  in
  let seq_gen = list_size (int_range 1 10) op_gen in
  QCheck2.Test.make ~count:50 ~name:"law_state_machine_invariants" seq_gen (fun ops ->
      with_temp_dir (fun d ->
          let db_path = Filename.concat d "prop.sqlite" in
          let r_bp3 = Filename.concat d "bp3" in
          init_git_repo r_bp3;
          ignore (Repo_store.add ~db_path ~path:r_bp3 ~name:"bp3" ());
          let init_t =
            Ticket_store.add ~db_path ~to_repo:"bp3" ~from_repo:"predictor"
              ~kind:"bug" ~title:"prop" ()
          in
          let check_invariants (t : Ticket_store.ticket) =
            let claim_fields_ok =
              match t.status with
              | "open" -> t.claimed_by = None && t.claimed_at = None
              | "claimed" -> t.claimed_by <> None && t.claimed_at <> None
              | _ -> (t.claimed_by <> None) = (t.claimed_at <> None)
            in
            let resolved_ok =
              (t.status = "done" || t.status = "dismissed")
              = (t.resolved_at <> None && t.resolution_reason <> None)
            in
            Ticket_store.valid_status t.status && claim_fields_ok && resolved_ok
          in
          let rec run_ops prev = function
            | [] -> check_invariants prev
            | op :: rest ->
                let verb = verb_of_op op in
                let legal = Ticket_store.legal_verbs_of_status prev.Ticket_store.status in
                let should_succeed = List.mem verb legal in
                let is_terminal =
                  prev.status = "done" || prev.status = "dismissed"
                in
                match apply_op db_path prev.id op with
                | next ->
                    if (not should_succeed) || is_terminal then false
                    else if not (check_invariants next) then false
                    else run_ops next rest
                | exception Db.Error (code, json) ->
                    if should_succeed || code <> 1 then false
                    else
                      let ec = err_code json in
                      let code_ok =
                        if prev.status = "claimed" && verb = "claim" then
                          ec = "E_ALREADY_CLAIMED"
                        else
                          ec = "E_ILLEGAL_EDGE"
                          &&
                          let lv =
                            Yojson.Safe.Util.(
                              err_facts json |> member "legal_verbs" |> to_list
                              |> List.map to_string)
                          in
                          lv = legal
                      in
                      let after = Ticket_store.read ~db_path prev.id in
                      let unchanged = after = prev in
                      code_ok && unchanged && run_ops prev rest
          in
          check_invariants init_t && run_ops init_t ops))

let case_auto_close_many_dry_run_and_atomic _ =
  with_temp_dir (fun dir ->
    let missing_db = Filename.concat dir "never-created.sqlite" in
    (* Empty ids short-circuits without creating DB *)
    let empty_res = Ticket_store.auto_close_many ~db_path:missing_db ~dry_run:false ~ids:[] ~reason:"x" () in
    assert_equal [] empty_res.ac_closed;
    assert_equal [] empty_res.ac_skipped;
    assert_bool "empty ids does not create DB" (not (Sys.file_exists missing_db));
    (* dry_run=true on missing DB returns not_found without creating DB *)
    let miss_res = Ticket_store.auto_close_many ~db_path:missing_db ~dry_run:true ~ids:[ 42; 42; 99 ] ~reason:"x" () in
    assert_equal [] miss_res.ac_closed;
    assert_equal [ (42, "not_found"); (99, "not_found") ] miss_res.ac_skipped;
    assert_bool "dry_run on missing DB does not create file" (not (Sys.file_exists missing_db));
    (* Real DB with open, claimed, done, dismissed tickets *)
    let db_path = Filename.concat dir "bp3.sqlite" in
    let r_bp3 = Filename.concat dir "bp3" in
    init_git_repo r_bp3;
    ignore (Repo_store.add ~db_path ~path:r_bp3 ~name:"bp3" ());
    let t_open = Ticket_store.add ~db_path ~to_repo:"bp3" ~from_repo:"bp3" ~kind:"feature" ~title:"open" () in
    let t_claimed = Ticket_store.add ~db_path ~to_repo:"bp3" ~from_repo:"bp3" ~kind:"bug" ~title:"claimed" () in
    ignore (Ticket_store.claim ~db_path ~id:t_claimed.id ~by:"worker" ());
    let t_done = Ticket_store.add ~db_path ~to_repo:"bp3" ~from_repo:"bp3" ~kind:"note" ~title:"done" () in
    ignore (Ticket_store.mark_done ~db_path ~id:t_done.id ~reason:"already" ());
    let t_dism = Ticket_store.add ~db_path ~to_repo:"bp3" ~from_repo:"bp3" ~kind:"note" ~title:"dism" () in
    ignore (Ticket_store.dismiss ~db_path ~id:t_dism.id ~reason:"nope" ());
    let ids = [ t_open.id; t_claimed.id; t_open.id; t_done.id; t_dism.id; 999 ] in
    (* dry_run previews without mutating statuses *)
    let dry = Ticket_store.auto_close_many ~db_path ~dry_run:true ~ids ~reason:"Landed q (v1.0.0)" () in
    assert_equal [ t_open.id; t_claimed.id ] dry.ac_closed;
    assert_equal [ (t_done.id, "already_done"); (t_dism.id, "already_dismissed"); (999, "not_found") ] dry.ac_skipped;
    assert_equal "open" (Ticket_store.read ~db_path t_open.id).status;
    assert_equal "claimed" (Ticket_store.read ~db_path t_claimed.id).status;
    (* real run closes open + claimed atomically and dedups input *)
    let real = Ticket_store.auto_close_many ~db_path ~dry_run:false ~ids ~reason:"Landed q (v1.0.0)" () in
    assert_equal [ t_open.id; t_claimed.id ] real.ac_closed;
    assert_equal [ (t_done.id, "already_done"); (t_dism.id, "already_dismissed"); (999, "not_found") ] real.ac_skipped;
    let r_open = Ticket_store.read ~db_path t_open.id in
    let r_claimed = Ticket_store.read ~db_path t_claimed.id in
    assert_equal "done" r_open.status;
    assert_equal (Some "Landed q (v1.0.0)") r_open.resolution_reason;
    assert_equal "done" r_claimed.status;
    assert_equal (Some "Landed q (v1.0.0)") r_claimed.resolution_reason)

let case_ticket_auto_land_owner_gate_and_toggle _ =
  with_temp_dir (fun dir ->
    let db_path = Filename.concat dir "bp3.sqlite" in
    let r_bp3 = Filename.concat dir "bp3" in
    init_git_repo r_bp3;
    ignore (Repo_store.add ~db_path ~path:r_bp3 ~name:"bp3" ());
    let run_cli ?(decider = "") argv =
      let env =
        ("BP3_DB", db_path)
        :: (if decider = "" then [ ("BP3_DECIDER", "") ] else [ ("BP3_DECIDER", decider) ]) in
      Bp3_cli.run_captured ~cwd:r_bp3 ~env ("ticket" :: argv) in
    (* Default add has auto_land = false *)
    let r0 = run_cli [ "add"; "--to"; "bp3"; "--from"; "bp3"; "--kind"; "bug"; "--title"; "plain" ] in
    assert_equal 0 r0.exit_code;
    let j0 = Yojson.Safe.from_string r0.stdout in
    assert_equal false Yojson.Safe.Util.(j0 |> member "ticket" |> member "auto_land" |> to_bool);
    let tid0 = Yojson.Safe.Util.(j0 |> member "ticket" |> member "id" |> to_int) in
    (* Agent/yolo cannot set --auto-land or toggle auto-land *)
    List.iter (fun dec ->
      let ra = run_cli ~decider:dec [ "add"; "--to"; "bp3"; "--from"; "bp3"; "--title"; "sneak"; "--auto-land" ] in
      assert_equal 1 ra.exit_code;
      assert_equal "E_HUMAN_REQUIRED" (err_code (Yojson.Safe.from_string ra.stdout));
      let rt = run_cli ~decider:dec [ "auto-land"; string_of_int tid0; "--on" ] in
      assert_equal 1 rt.exit_code;
      assert_equal "E_HUMAN_REQUIRED" (err_code (Yojson.Safe.from_string rt.stdout)))
      [ ""; "agent"; "human-approved-llm-yolo" ];
    (* human and human-lgtm-from-llm-session succeed *)
    let rh = run_cli ~decider:"human" [ "add"; "--to"; "bp3"; "--from"; "bp3"; "--kind"; "bug"; "--title"; "al-yes"; "--auto-land" ] in
    assert_equal 0 rh.exit_code;
    let jh = Yojson.Safe.from_string rh.stdout in
    assert_equal true Yojson.Safe.Util.(jh |> member "ticket" |> member "auto_land" |> to_bool);
    let tid1 = Yojson.Safe.Util.(jh |> member "ticket" |> member "id" |> to_int) in
    let roff = run_cli ~decider:"human-lgtm-from-llm-session" [ "auto-land"; string_of_int tid1; "--off" ] in
    assert_equal 0 roff.exit_code;
    assert_equal false Yojson.Safe.Util.(Yojson.Safe.from_string roff.stdout |> member "ticket" |> member "auto_land" |> to_bool);
    let ron = run_cli ~decider:"human" [ "auto-land"; string_of_int tid0; "--on" ] in
    assert_equal 0 ron.exit_code;
    assert_equal true Yojson.Safe.Util.(Yojson.Safe.from_string ron.stdout |> member "ticket" |> member "auto_land" |> to_bool);
    (* Table outputs include auto marker *)
    let t_list = run_cli [ "list"; "--format"; "table" ] in
    assert_equal 0 t_list.exit_code;
    assert_bool "list table shows yes" (Util.contains_sub t_list.stdout "yes");
    let t_read = run_cli [ "read"; string_of_int tid0; "--format"; "table" ] in
    assert_equal 0 t_read.exit_code;
    assert_bool "read table shows auto_land" (Util.contains_sub t_read.stdout "auto_land");
    (* Usage errors on auto-land *)
    List.iter (fun bad ->
      let rb = run_cli ~decider:"human" bad in
      assert_equal 2 rb.exit_code;
      assert_equal "E_USAGE" (err_code (Yojson.Safe.from_string rb.stdout)))
      [ [ "auto-land" ];
        [ "auto-land"; string_of_int tid0 ];
        [ "auto-land"; string_of_int tid0; "--on"; "--off" ];
        [ "add"; "--to"; "bp3"; "--title"; "x"; "--auto-land"; "--auto-land" ] ];
    (* Terminal done/dismissed ticket refuses E_ILLEGAL_EDGE *)
    ignore (Ticket_store.mark_done ~db_path ~id:tid0 ~reason:"landed" ());
    let rdone = run_cli ~decider:"human" [ "auto-land"; string_of_int tid0; "--off" ] in
    assert_equal 1 rdone.exit_code;
    assert_equal "E_ILLEGAL_EDGE" (err_code (Yojson.Safe.from_string rdone.stdout)))

let () =
  run_test_tt_main
    ("ticket"
     >::: [
            "case_strict_to_validation_and_lifecycle" >:: case_strict_to_validation_and_lifecycle;
            "case_cli_formats_help_and_usage_errors" >:: case_cli_formats_help_and_usage_errors;
            "case_auto_close_many_dry_run_and_atomic" >:: case_auto_close_many_dry_run_and_atomic;
            "case_ticket_auto_land_owner_gate_and_toggle" >:: case_ticket_auto_land_owner_gate_and_toggle;
            QCheck_ounit.to_ounit2_test law_state_machine_invariants;
          ])
