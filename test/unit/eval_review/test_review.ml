open OUnit2
open Bp3.Taste.Evals
open Bp3.Taste.Review

let evidence = { prompt = "pick"; preferred = "lift"; rejected = Some "plan" }
let editor = {
  accept = (fun p -> Ok p);
  start = (fun o -> o.run.prediction);
  edit_key = (fun d -> function
    | Enter -> Submit d | Char 'l' -> Continue "lift" | Char 'c' -> Cancel
    | _ -> Invalid "choose l");
  preview = (fun o preferred format ->
    let rejected = if format = Dpo then Some o.run.prediction else None in
    Ok { evidence with preferred; rejected });
}

let item id =
  let run = { case_id = Case_id id; run_id = Run_id "1"; prediction = "plan" } in
  { observation = { run; answer = None; revision = Revision 0 }; grant = None }

let first = item "1"
let stamp s = stamp_of s.observation
let step = step ~editor
let key c = Key (Char c)
let keys s chars = String.fold_left (fun s c -> step s (key c)) s chars
let begin_load = step initial Begin
let loaded s item = step s (Reply (Loaded (Ok item)))
let ready = loaded begin_load (Some first)
let browse item = Ready (item, Browse)
let waiting req = Waiting (req, None)
let advance s = waiting (Load (Advance (stamp s).case_id))
let reload s = waiting (Load (Reload (stamp s).case_id))
let check_phase expected state = assert_equal expected state.phase
let zero = initial.summary

let case_local _ =
  check_phase (waiting (Load First)) begin_load;
  check_phase Finished (loaded begin_load None);
  check_phase (browse first) (keys ready "w!y");
  check_phase (browse first) (keys ready "ec");
  check_phase (browse first) (step (keys ready "el") (Key Esc));
  let invalid = keys ready "ex" in
  assert_equal (Some "choose l") invalid.warning;
  check_phase (Ready (first, Edit "plan")) invalid;
  let bad = { editor with accept = (fun _ -> Error "cannot accept") } in
  let refused = Bp3.Taste.Review.step ~editor:bad ready (key 'a') in
  check_phase (browse first) refused;
  assert_equal (Some "cannot accept") refused.warning;
  let grant = step (keys ready "el") (Key Enter) in
  check_phase (Ready (first, Grant "lift")) grant;
  let disabled = { editor with preview = (fun _ _ _ -> Error "ambiguous") } in
  let denied = Bp3.Taste.Review.step ~editor:disabled grant (key 's') in
  check_phase grant.phase denied;
  assert_equal (Some "ambiguous") denied.warning;
  assert_equal (keys grant "g") (step grant (Key Enter));
  check_phase (Ready (first, Grant "plan")) (keys ready "ad");
  List.iter (fun (choice, permission) ->
    let decision = Save ("lift", permission) in
    let confirm = step grant (key choice) in
    check_phase (Ready (first, Confirm decision)) confirm;
    List.iter (fun k -> check_phase (browse first) (step confirm (Key k)))
      [Esc; Enter; Char 'n'];
    check_phase Finished (step confirm Eof);
    check_phase (Waiting (Save_expected (stamp first, decision), Some first))
      (keys confirm "y");
    if Option.is_some permission then
      List.iter (fun changed ->
        let stale = Bp3.Taste.Review.step ~editor:changed confirm (key 'y') in
        check_phase (reload first) stale;
        assert_equal (Some "Stale") stale.warning;
        assert_equal zero stale.summary)
        [disabled; { editor with preview = (fun o a f ->
           Result.map (fun p -> { p with prompt = "changed" }) (editor.preview o a f)) }])
    ['g', None; 's', Some (Sft, { evidence with rejected = None });
     'd', Some (Dpo, evidence)]

let reply s response = step s (Reply response)

let case_protocol _ =
  let save = keys ready "agy" and replay = keys ready "r" in
  List.iter (fun s -> assert_equal s (keys s "y?sqajr")) [begin_load; save; replay];
  List.iter (fun (s, response) -> check_phase (Failed Protocol_error) (reply s response))
    [initial, Saved (Ok ()); ready, Loaded (Ok None); save, Replayed (Ok ());
     replay, Loaded (Ok None); begin_load, Saved (Ok ()); step ready Eof, Saved (Ok ())];
  let after = reply replay (Replayed (Ok ())) in
  check_phase (Failed Protocol_error) (loaded after None);
  check_phase (Failed Protocol_error) (loaded after (Some (item "2")));
  check_phase (browse first) (loaded (keys ready "j") None);
  check_phase Finished (loaded (keys ready "s") None);
  let graded = reply save (Saved (Ok ())) in
  check_phase (advance first) graded;
  check_phase Finished (loaded graded None);
  assert_equal { zero with grades = 1 } graded.summary

let errors = [Stale; Busy; Missing; Invalid_answer; Unavailable]

let case_errors _ =
  List.iter (fun error ->
    List.iter (fun (s, response, summary) ->
      let calls = ref 0 in
      let fail () = incr calls; Error error in
      let host = { load = (fun _ -> assert_failure "unexpected load");
                   save_expected = (fun _ _ -> fail ()); replay_expected = (fun _ -> fail ()) } in
      let req = match s.phase with Waiting (r, _) -> r | _ -> assert_failure "no request" in
      let recovered = reply s (respond ~host req) in
      assert_equal 1 !calls;
      assert_equal zero recovered.summary;
      (match error with
       | Stale -> check_phase (reload first) recovered
       | Missing -> check_phase (advance first) recovered
       | Busy | Invalid_answer ->
           check_phase (browse first) recovered;
           assert_bool "warning" (Option.is_some recovered.warning);
           check_phase (browse first) (keys recovered "y")
       | _ -> check_phase (Failed error) recovered);
      let ack = reply s response in
      let failed = reply ack (Loaded (Error error)) in
      assert_equal summary failed.summary;
      if error = Missing && summary.replays = 1 then (
        check_phase (advance first) failed;
        check_phase Finished (loaded failed None))
      else check_phase (Failed error) failed)
      [keys ready "agy", Saved (Ok ()), { zero with grades = 1 };
       keys ready "r", Replayed (Ok ()), { zero with replays = 1 }]) errors

(* Each version contains the complete live selection and all earlier runs. *)
let reviewed s answer format =
  let Revision n = s.observation.revision in
  let observation = { s.observation with answer = Some answer; revision = Revision (n+1) } in
  let grant = Option.map (fun format -> { stamp = stamp_of observation; format }) format in
  { observation; grant }

let replayed s id =
  let run = { s.observation.run with run_id = Run_id id } in
  { observation = { s.observation with run }; grant = None }

let store selection =
  let db = ref (selection, []) in
  let commit expected f =
    let current, history = !db in
    if stamp current <> expected then Error Stale
    else (db := f current history; Ok ())
  in
  let save_expected expected decision =
    commit expected (fun current history ->
      let answer, permission = match decision with
        | Save (answer, p) -> answer, Option.map fst p
        | Withdraw -> Option.get current.observation.answer, None
      in
      reviewed current answer permission, history)
  in
  let replay_expected expected =
    commit expected (fun current history ->
      let fresh = string_of_int (List.length history + 2) in
      replayed current fresh, current.observation.run :: history)
  in
  db, { load = (fun _ -> Ok (Some (fst !db))); save_expected; replay_expected }

let dispatch host req prior s =
  check_phase (Waiting (req, prior)) s;
  reply s (respond ~host req)

let case_competing_writers _ =
  let granted = reviewed first "custom" (Some Sft) in
  let db, host = store granted in
  let original = loaded begin_load (Some granted) in
  let decision = keys original "ag" in
  let withdraw = keys original "w" in
  check_phase (Ready (granted, Confirm Withdraw)) withdraw;
  let won = dispatch host (Save_expected (stamp granted, Withdraw)) (Some granted)
    (keys withdraw "y") in
  let cleared = reviewed granted "custom" None in
  assert_equal (cleared, []) !db;
  check_phase (reload granted) won;
  assert_equal { zero with withdrawals = 1 } won.summary;
  let lost = dispatch host (Save_expected (stamp granted, Save ("plan", None)))
    (Some granted) (keys decision "y") in
  check_phase (reload granted) lost;
  assert_equal zero lost.summary;
  assert_equal (cleared, []) !db;
  let draft = keys (loaded lost (Some cleared)) "el" in
  assert_equal (Ok ()) (host.replay_expected (stamp cleared));
  let expected = replayed cleared "2", [cleared.observation.run] in
  assert_equal expected !db;
  let old = keys (step draft (Key Enter)) "dy" in
  let req = Save_expected (stamp cleared, Save ("lift", Some (Dpo, evidence))) in
  check_phase (reload cleared) (dispatch host req (Some cleared) old);
  assert_equal expected !db

let case_replay_grant _ =
  let granted = reviewed first "custom" (Some Dpo) in
  let db, host = store granted in
  let original = loaded begin_load (Some granted) in
  let ack = dispatch host (Replay_expected (stamp granted)) (Some granted)
    (keys original "r") in
  let run = { case_id = Case_id "1"; run_id = Run_id "2"; prediction = "plan" } in
  let fresh = { observation = { run; answer = Some "custom"; revision = Revision 1 };
                grant = None } in
  let history = [granted.observation.run] in
  assert_equal (fresh, history) !db;
  assert_equal { zero with replays = 1 } ack.summary;
  let reload = dispatch host (Load (Reload run.case_id)) None in
  let current = reload ack in
  check_phase (browse fresh) (keys current "w");
  let save = Save ("lift", Some (Dpo, evidence)) in
  let edit = step (keys current "el") (Key Enter) in
  let saved = dispatch host (Save_expected (stamp fresh, save)) (Some fresh)
    (keys edit "dy") in
  check_phase (advance fresh) saved;
  let renewed = reviewed fresh "lift" (Some Dpo) in
  assert_equal (renewed, history) !db;
  let next = dispatch host (Load First) None begin_load in
  let withdrawn = dispatch host (Save_expected (stamp renewed, Withdraw)) (Some renewed)
    (keys next "wy") in
  let cleared = reviewed renewed "lift" None in
  assert_equal (cleared, history) !db;
  check_phase (browse cleared) (reload withdrawn)

let case_queue _ =
  let middle = item "2" and last = item "3" in
  let db, host = store last in
  let move nav result prior s =
    dispatch { host with load = (fun actual -> assert_equal nav actual; Ok result) }
      (Load nav) prior s
  in
  let a = move First (Some first) None begin_load in
  let a = move (Move_previous (Case_id "1")) None (Some first) (keys a "k") in
  check_phase (browse first) a;
  let b = move (Move_next (Case_id "1")) (Some middle) (Some first) (keys a "j") in
  let c = move (Advance (Case_id "2")) (Some last) None (keys b "s") in
  let c = move (Move_next (Case_id "3")) None (Some last) (keys c "j") in
  check_phase (browse last) c;
  let pending = keys c "asy" in
  let preview = { prompt = "pick"; preferred = "plan"; rejected = None } in
  let req = Save_expected (stamp last, Save ("plan", Some (Sft, preview))) in
  let ack = dispatch host req (Some last) pending in
  let granted = reviewed last "plan" (Some Sft) in
  assert_equal (granted, []) !db;
  let stale = dispatch host req (Some last) pending in
  assert_equal (granted, []) !db;
  let reload = dispatch host (Load (Reload (Case_id "3"))) None in
  let current = reload stale in
  let cleared = reviewed granted "plan" None in
  let withdrawn = dispatch host (Save_expected (stamp granted, Withdraw)) (Some granted)
    (keys current "wy") in
  assert_equal (cleared, []) !db;
  let replay s current id history =
    let next = dispatch host (Replay_expected (stamp current)) (Some current) (keys s "r") in
    let fresh = replayed cleared id in
    assert_equal (fresh, history) !db;
    reload next
  in
  let second = replay (reload withdrawn) cleared "2" [last.observation.run] in
  let r2 = replayed cleared "2" in
  let third = replay second r2 "3" [r2.observation.run; last.observation.run] in
  let done_ = move (Advance (Case_id "3")) None None (keys third "s") in
  check_phase Finished done_;
  assert_equal { skips = 2; replays = 2; withdrawals = 1; grades = 0 } done_.summary;
  check_phase Finished (loaded ack None)

let () =
  run_test_tt_main ("review" >::: [
    "local staging" >:: case_local;
    "request protocol" >:: case_protocol;
    "write and load errors" >:: case_errors;
    "competing writers" >:: case_competing_writers;
    "replay clears a live grant" >:: case_replay_grant;
    "three cases" >:: case_queue;
  ])
