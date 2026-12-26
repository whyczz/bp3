open Bp3.Taste
open Store
open Experiment

let ok = Result.get_ok
let draft : Descriptor.t = {
  name="cap.topics"; version=1; purpose="fixture"; event="committed";
  projection="message"; review="topics"; input=Shape Text; context=Shape Text;
  proposal=Shape (List Text); answer=Shape (List Text);
  vocabulary={version=1;labels=["trade";"events";"unknown"]}; exclusions=[]
}
let connect path =
  let db = ok (open_profile ~path ~host:"cap" ~profile:"fixture") in
  ok (define db draft);
  let bound = ok (bind db draft {events=[draft.event]; projection=draft.projection;
    review=draft.review;input=Text;context=Text;proposal=List Text;answer=List Text;
    vocabulary=draft.vocabulary}) in
  db,bound

let fixture f =
  let path = Filename.temp_file "synthetic" ".sqlite" in
  let a,x = connect path and b,y = connect path in
  Fun.protect ~finally:(fun () -> close a; close b; Sys.remove path) (fun () ->
    ok (activate x ~at:1 ~authorized:true);
    f path x y)

let preview item answer : Review.preview =
  {prompt=item.input; preferred=String.concat "," answer; rejected=None}
let review b stamp decision =
  ok (save_expected b stamp ~valid_answer:(fun _ -> true)
    ~preview:(fun item _ answer _ -> Some (preview item answer)) decision)

let capture ?(version=1) b family pos texts =
  let event = family ^ ":" ^ string_of_int version in
  let source = {family;event;source_version=version;position=Some pos} in
  let items = List.mapi (fun i input -> {input;context="";key=string_of_int i}) texts in
  assert (record b source items = Ok Created);
  assert (record b source items = Ok Identical);
  snd (ok (projection b ~event))

let granted b x answer at =
  let grant = {purpose=Local_training;preview=preview x.item answer} in
  {stamp=review b x.stamp (Save (answer,Some grant));available_at=Some at}

let row b family pos =
  granted b (List.hd (capture b family pos ["setup"])) ["trade"] pos

let freeze _ b other =
  let t = local b and u = local other in
  let a = List.map (fun x -> granted b x ["trade"] 2) (capture b "M1" 1 ["a";"b"]) in
  let test = row b "M2" 12 and fresh = row b "A" 15 in
  let late = granted b (List.hd (capture ~version:2 b "M1" 11 ["ab"])) ["trade"] 12 in
  let missing = granted b (List.hd (capture ~version:2 b "M3" 14 ["?"])) ["trade"] 14 in
  let cohort = late::missing::test::a in
  let run t = reserve t ~cutoff:10 in
  assert (run t cohort = Error (Wait Disabled));
  ok (authorize t ~enabled:true);
  assert (run t a = Error (Wait Insufficient_families));
  assert (run t [{test with available_at=None};List.hd a] = Error (Wait Insufficient_families));
  let stale = {test with stamp={test.stamp with revision=3}} in
  assert (run t (stale::a) = Error Stale_evidence);
  let s = ok (run t cohort) in
  let expect xs = List.map (fun x -> x.stamp.item_id) xs |> List.sort String.compare in
  assert (split s = {train=expect a;test=expect [test];excluded=expect [late;missing];pending=[]});
  let rng = Random.State.make [|42|] in
  for _ = 1 to 32 do
    let shuffled = List.map (fun x -> Random.State.bits rng,x) (test::cohort)
      |> List.sort compare |> List.map snd in
    assert (id (ok (run u shuffled)) = id s)
  done;
  assert (run u (fresh::test::a) = Error (Wait No_fresh_holdout));
  (* A sorts before M2: the failed transaction must roll its first claim back. *)
  let early = row b "E" 1 in
  let prior = ok (run t [early;fresh]) in
  let later = row b "L" 6 in
  let held = row b "H" 20 in
  ignore (ok (run t [later;held]));
  assert (reserve u ~cutoff:2 [early;later] = Error (Wait No_fresh_holdout));
  ok (cancel u (id prior));
  let partial = ok (run t (fresh::a)) in
  ok (cancel u (id partial));
  let next = ok (run u (fresh::late::a)) in
  ok (consume u next);
  ok (consume t (ok (run t (fresh::late::a))));
  ok (cancel t (id next));
  assert (run u (fresh::a) = Error (Wait No_fresh_holdout));
  ok (consume t s);
  let replacement = {input="c";context="";key="new"} in
  assert (replace_expected b ~event:"M2:1" ~boundary:1 test.stamp [replacement] = Ok 2);
  let edited = granted b (List.hd (snd (ok (projection b ~event:"M2:1")))) ["events"] 16 in
  assert (run u (edited::a) = Error (Wait No_fresh_holdout));
  assert (consume u s = Error Stale_evidence);
  let last = row b "M4" 25 in
  assert (reserve u ~cutoff:20 (edited::last::a) = Error (Wait No_fresh_holdout))

let reopen path f =
  let db,b = connect path in
  Fun.protect ~finally:(fun () -> close db) (fun () -> f b (local b))

let recovery consumed =
  let path = Filename.temp_file "restart" ".sqlite" in
  Fun.protect ~finally:(fun () -> Sys.remove path) (fun () ->
    let train,test,key = reopen path (fun b t ->
      ok (activate b ~at:1 ~authorized:true);
      ok (authorize t ~enabled:true);
      let train = row b "train" 1 and test = row b "test" 15 in
      let s = ok (reserve t ~cutoff:10 [train;test]) in
      if consumed then ok (consume t s);
      train,test,id s) in
    reopen path (fun b t ->
      let current = List.find (fun x -> x.source.family="test") (ok (examples b)) in
      let revised = granted b current ["events"] 16 in
      assert (reserve t ~cutoff:10 [train;test] = Error Stale_evidence);
      assert (reservations t = Ok (if consumed then [] else [key]));
      ok (cancel t key);
      let attempt = reserve t ~cutoff:10 [train;revised] in
      if consumed then assert (attempt=Error (Wait No_fresh_holdout))
      else assert (id (ok attempt) <> key)))

(* Open independent connections, then release both writers at one barrier. *)
let attempt t cutoff cohort =
  match reserve t ~cutoff cohort with
  | Ok _ -> 0
  | Error (Database Busy | Wait No_fresh_holdout) -> 1
  | Error _ -> failwith "unexpected contention result"

let send fd = assert (Unix.write_substring fd "!" 0 1 = 1); Unix.close fd
let wait fd = assert (Unix.read fd (Bytes.create 1) 0 1 = 1); Unix.close fd

(* macOS SQLite cannot safely open a connection between fork and exec. *)
let () =
  match Sys.argv with
  | [|_; "contend"; path|] ->
      exit (reopen path (fun b t ->
        let cohort = ok (examples b) |> List.map (fun (x:(_,_,_,_) example) ->
          {stamp=x.stamp;available_at=x.source.position}) in
        assert (List.length cohort=2);
        send Unix.stdout; wait Unix.stdin; attempt t 8 cohort))
  | _ -> ()

let contend path b _ =
  let t = local b in
  ok (authorize t ~enabled:true);
  let train = row b "early" 1 and held = row b "later" 15 in
  let ready,signal = Unix.pipe ~cloexec:true () and start,go = Unix.pipe ~cloexec:true () in
  let exe = Sys.executable_name in
  let child = Unix.create_process exe [|exe;"contend";path|] start signal Unix.stderr in
  Unix.close signal; Unix.close start; wait ready; send go;
  let result = attempt t 10 [train;held] in
  assert (snd (Unix.waitpid [] child) = Unix.WEXITED (1-result));
  assert (List.length (ok (reservations t)) = 1)

let benchmark changed =
  let path = Filename.temp_file "topics" ".sqlite" in
  Fun.protect ~finally:(fun () -> Sys.remove path) (fun () ->
    reopen path (fun b t ->
      ok (activate b ~at:1 ~authorized:true);
      ok (authorize t ~enabled:true);
      let example family at input =
        List.hd (capture b family at [input]) in
      let sample family at input label =
        granted b (example family at input) [label] at in
      let train = List.init 3 (fun i ->
        sample ("trade" ^ string_of_int i) (i+1) "trade setup" "trade") in
      let negative = sample "negative" 5 "trade conference" "events" in
      let pending = example "pending" 12 "private" in
      let excluded = example "excluded" 13 "private" in
      let stamp = review b excluded.stamp (Save (["trade"],None)) in
      let tests = [
        sample "setup" 14 "SETUP!" "trade";
        sample "fix" 15 "trade conference" (if changed then "events" else "trade");
        sample "loss" 16 "trade conference" "events";
        sample "miss" 17 "trade conference" "unknown";
        sample "same" 18 "conference" "events";
        sample "new" 19 "unrelated" "unknown"] in
      let cohort = {stamp=pending.stamp;available_at=Some 12}::{stamp;available_at=Some 13}
        ::negative::train @ tests in
      let s = ok (reserve t ~cutoff:10 cohort) in
      let c = ok (fit t s) in
      assert (fit t s = Ok c);
      let r = report c in
      assert (r.snapshot_id=id s && r.cost=None && r.training_items=4 &&
              r.training_families=4 && r.test_families=6);
      let check (p:Compare.report) =
        assert (p.total=List.length cohort && p.excluded=5 && p.pending=1);
        assert (p.total=p.excluded+p.pending+p.abstained+p.improved+p.regressed+
                        p.still_passing+p.still_failing);
        assert (p.regressed=(if changed then 2 else 1));
        assert (p.still_passing=1 && p.still_failing=1) in
      check r.fixed; check r.lookup;
      assert (r.fixed.improved=(if changed then 1 else 2) && r.fixed.abstained=1);
      assert (r.lookup.improved=(if changed then 0 else 1) && r.lookup.abstained=2);
      assert (List.length (guesses c)=6);
      let ordered = List.map (fun x -> List.assoc x.stamp.item_id (guesses c)) tests in
      assert (ordered=[Proposed ["trade"];Proposed ["trade"];Proposed ["trade"];
                       Proposed ["trade"];Proposed ["events"];Abstain]);
      c,ordered))

let prepared b =
  let train = row b "train" 1 and test = row b "test" 15 in
  let t = local b in
  ok (authorize t ~enabled:true);
  let s = ok (reserve t ~cutoff:10 [train;test]) in
  train,test,s,ok (fit t s)

let receipts path =
  let db = Sqlite3.db_open ~mode:`READONLY path in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db)) (fun () ->
    let all table =
      let stmt = Sqlite3.prepare db ("SELECT snapshot FROM " ^ table) in
      Fun.protect ~finally:(fun () -> ignore (Sqlite3.finalize stmt)) (fun () ->
        let rc,ids = Sqlite3.fold stmt ~init:[]
            ~f:(fun xs row -> Sqlite3.Data.to_string_exn row.(0)::xs) in
        Sqlite3.Rc.check rc; ids) in
    all "reports",all "live_topics")

(* Each barrier returns only after the independent writer has committed. *)
let race before_publish change expected path b other =
  let train,test,s,c = prepared b in
  let t = local b in
  let decision = Owner_selected (id s) in
  let barrier () = change other train test in
  if before_publish then (
    barrier ();
    assert (publish t c=Error expected);
    assert (receipts path=([],[])))
  else (
    ok (publish t c);
    barrier ();
    assert (promote t s decision=Error expected);
    assert (receipts path=([id s],[])))

let selection path b other =
  let _,_,s,c = prepared b in
  let t = local b and u = local other in
  let decision = Owner_selected (id s) in
  assert (promote t s decision=Error Invalid_selection);
  assert (receipts path=([],[]));
  ok (publish t c);
  ok (publish u c);
  assert (promote u s Declined=Error Invalid_selection);
  assert (promote t s (Owner_selected "different")=Error Invalid_selection);
  assert (receipts path=([id s],[]));
  ok (promote u s decision);
  assert (receipts path=([id s],[id s]))

let facts path b other =
  let t = local b and u = local other in
  let observe () =
    let bytes () = In_channel.with_open_bin path In_channel.input_all in
    let before = bytes () in
    let value = ok (status t) in
    assert (status u=Ok value && bytes ()=before);
    value in
  assert (observe ()={enabled=false;execution=Idle;latest=Absent});
  ok (authorize t ~enabled:true);
  assert (observe ()={enabled=true;execution=Waiting_for_evidence;latest=Absent});
  let train,_,s,c = prepared b in
  assert (observe ()={enabled=true;execution=Running (id s);latest=Absent});
  ok (failed t s);
  assert (observe ()={enabled=true;execution=Failed (id s);latest=Absent});
  ok (publish u c);
  ok (failed t s);
  let result = match observe () with
    | {enabled=true;execution=Idle;latest=Ready r} -> r
    | _ -> failwith "published result not ready" in
  assert (result.key=id s && result.earlier=1 && result.later=1 && result.trained=1);
  assert (List.map (fun x -> x.total) result.comparisons=[2;2]);
  let fresh = row b "fresh" 17 in
  let next = ok (reserve u ~cutoff:10 [train;fresh]) in
  assert (observe ()={enabled=true;execution=Running (id next);latest=Stale result});
  ok (failed t next);
  assert (observe ()={enabled=true;execution=Failed (id next);latest=Stale result});
  assert (id (ok (reserve t ~cutoff:10 [fresh;train]))=id next);
  assert (observe ()={enabled=true;execution=Running (id next);latest=Stale result});
  ok (cancel t (id next));
  assert ((observe ()).latest=Ready result);
  ignore (review other train.stamp Withdraw);
  assert ((observe ()).latest=Stale result);
  ok (authorize u ~enabled:false);
  assert (observe ()={enabled=false;execution=Idle;latest=Stale result})

let live path b other =
  let train,_,s,c = prepared b in
  let t = local b and u = local other in
  let ask t = ok (predict t "setup") in
  ok (publish t c);
  assert (ask t=Abstain);
  ok (promote t s (Owner_selected (id s)));
  let second = ok (reserve u ~cutoff:10 [row other "early" 2;row other "late" 18]) in
  ok (publish u (ok (fit u second)));
  assert (ask t=Proposed ["trade"]);
  ignore (review other train.stamp Withdraw);
  assert (snd (receipts path)=[] && ask t=Abstain);
  reopen path (fun _ fresh -> assert (ask fresh=Abstain));
  let revised = List.find (fun x -> x.source.family="train") (ok (examples other)) in
  ignore (granted other revised ["trade"] 2);
  assert (publish t c=Error Stale_evidence);
  assert (promote t s (Owner_selected (id s))=Error Stale_evidence);
  ok (allow_fixed u ~allowed:true);
  assert (ask t=Proposed ["unknown"]);
  ok (promote t second (Owner_selected (id second)));
  assert (ask u=Proposed ["trade"]);
  ok (authorize u ~enabled:false);
  ok (authorize u ~enabled:true);
  assert (snd (receipts path)=[] && ask t=Proposed ["unknown"]);
  ok (allow_fixed t ~allowed:false);
  assert (ask u=Abstain)

let invalidate change path b other =
  let train,_,s,c = prepared b in
  let t = local b in
  ok (publish t c);
  ok (promote t s (Owner_selected (id s)));
  change other train.stamp;
  assert (snd (receipts path)=[] && predict t "setup"=Ok Abstain)

let older_retry _ b other =
  let train,test,a,_ = prepared b in
  let t = local b and u = local other in
  ok (failed t a);
  let later = row other "later" 21 in
  let second = ok (reserve u ~cutoff:10 [train;later]) in
  ok (publish u (ok (fit u second)));
  ignore (review other later.stamp Withdraw);
  let resumed = ok (reserve t ~cutoff:10 [train;test]) in
  assert (id resumed=id a);
  let observe handle =
    match ok (status handle) with
    | {enabled=true;execution=Running job;latest=Stale prior} ->
        assert (job=id a && prior.key=id second)
    | _ -> failwith "older retry hidden by later report" in
  observe t; observe u;
  let c = ok (fit u resumed) in
  observe t;
  ok (publish t c);
  assert ((ok (status u)).execution=Idle)

let malformed path b _ =
  ignore (prepared b);
  let db = Sqlite3.db_open path in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db)) (fun () ->
    Sqlite3.Rc.check (Sqlite3.exec db {|
      UPDATE experiments SET selection='["local:chronological-topics-v1",10,
        [["missing",1,1,null,"m",1,1,1,1,true],["broken"]]]'|}));
  assert (status (local b)=Error (Database Storage))

exception Interrupted

let schedule path b other =
  let t = local b and u = local other in
  let train = row b "source" 2 and test = row b "later" 17 in
  let cohort = [train;test] in
  let run t = after_review t ~cutoff:10 cohort in
  assert (run t=Error (Wait Disabled));
  ok (authorize u ~enabled:true);
  assert (after_review t ~cutoff:10 [train]=Error (Wait Insufficient_families));
  assert (reservations t=Ok [] && receipts path=([],[]));
  (* Kill the first attempt between scoring and publication. The checkpoint
     survives; reject any fresh fit or extra report on replay. *)
  let sql stmt =
    let db = Sqlite3.db_open path in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db))
      (fun () -> Sqlite3.Rc.check (Sqlite3.exec db stmt)) in
  sql {|
    CREATE TRIGGER interrupt BEFORE INSERT ON reports BEGIN
      SELECT raise(ABORT,'interrupted');
    END|};
  assert (run t=Error (Database Conflict));
  let key = match (ok (status u)).execution with Failed key -> key | _ -> failwith "failure" in
  assert (run u=Ok (Interrupted_job key));
  assert (receipts path=([],[]));
  sql {|
    DROP TRIGGER interrupt;
    CREATE TRIGGER no_refit BEFORE UPDATE OF checkpoint ON experiments
    WHEN new.checkpoint IS NOT NULL AND new.checkpoint<>'' BEGIN
      SELECT raise(ABORT,'unexpected fit');
    END|};
  reopen path (fun _ fresh -> assert (resume fresh key=Ok (Published key)));
  assert (run u=Ok (Unchanged key));
  assert (resume t key=Ok (Unchanged key));
  assert (receipts path=([key],[]));
  let sink = Hashtbl.create 1 in
  let deliver r =
    assert (r.key=key);
    Hashtbl.replace sink r.key r.comparisons; true in
  assert (dispatch t key ~sink:(fun _ -> false)=Ok Retry);
  (match dispatch t key ~sink:(fun r ->
       (* This independent review would block under a dispatch write lock. *)
       ignore (row other "unrelated" 22);
       ignore (deliver r); raise Interrupted) with
   | exception Interrupted -> ()
   | _ -> failwith "missing crash");
  reopen path (fun _ fresh -> assert (dispatch fresh key ~sink:deliver=Ok Acknowledged));
  assert (Hashtbl.length sink=1 && receipts path=([key],[]));
  assert (dispatch u key ~sink:(fun _ -> assert false)=Ok Already_delivered)

let out_of_order path b other =
  let train,_,_,a = prepared b in
  let t = local b and u = local other in
  let earlier = (report a).snapshot_id in
  let newer = match ok (after_review u ~cutoff:10 [train;row other "newer" 24]) with
    | Published key -> key | _ -> failwith "expected newer report" in
  assert (dispatch u newer ~sink:(fun _ -> false)=Ok Retry);
  ok (publish t a);
  reopen path (fun _ fresh ->
    (match (ok (status fresh)).latest with
     | Ready r -> assert (r.key=newer)
     | _ -> failwith "late publication displaced the newer job");
    assert (resume fresh newer=Ok (Unchanged newer));
    assert (dispatch fresh earlier ~sink:(fun _ -> assert false)=Ok Suppressed);
    assert (dispatch fresh newer ~sink:(fun r -> r.key=newer)=Ok Acknowledged);
    assert (dispatch t newer ~sink:(fun _ -> assert false)=Ok Already_delivered))

let notified path b other =
  let t = local b in
  let train = row b "early" 3 and test = row other "recent" 16 in
  ok (authorize t ~enabled:true);
  let key = match ok (after_review t ~cutoff:10 [train;test]) with
    | Published key -> key | _ -> failwith "expected report" in
  assert (receipts path=([key],[]) && predict t "setup"=Ok Abstain);
  assert (dispatch t key ~sink:(fun _ -> false)=Ok Retry);
  ignore (review other test.stamp Withdraw);
  assert (dispatch t key ~sink:(fun _ -> assert false)=Ok Suppressed);
  assert (resume t key=Error Stale_evidence)

let bounded path b _ =
  let t = local b in
  ok (authorize t ~enabled:true);
  let bad = granted b (List.hd (capture b "bad" 1 ["invalid"])) ["not-a-topic"] 1 in
  let test = row b "later" 14 in
  assert (after_review t ~cutoff:10 [bad;test]=Error Invalid_selection);
  let key = match (ok (status t)).execution with Failed k -> k | _ -> failwith "failed" in
  assert (resume t key=Error Invalid_selection);
  assert (resume t key=Error Invalid_selection);
  assert (resume t key=Error (Wait Retries_exhausted));
  assert (receipts path=([],[]))

let () =
  fixture schedule;
  fixture out_of_order;
  fixture notified;
  fixture bounded;
  fixture older_retry;
  fixture malformed;
  fixture live;
  fixture (invalidate (fun b _ -> ok (delete_family b ~family:"test")));
  fixture (invalidate (fun b stamp -> ok (replay_expected b stamp ~predictor:"again" Abstain)));
  fixture (invalidate (fun b stamp ->
    ignore (ok (replace_expected b ~event:"train:1" ~boundary:1 stamp
      [{input="new";key="split";context=""}]))));
  fixture facts;
  fixture selection;
  List.iter (fun before ->
    let withdraw b x = ignore (review b x.stamp Withdraw) in
    fixture (race before (fun b train _ -> withdraw b train) Stale_evidence);
    fixture (race before (fun b _ test -> withdraw b test) Stale_evidence);
    fixture (race before (fun b _ _ -> ok (authorize (local b) ~enabled:false)) Revoked_authority);
    fixture (race before (fun b train _ ->
      ok (replay_expected b train.stamp ~predictor:"new" Abstain)) Stale_evidence)
  ) [true;false];
  let initial,before = benchmark false and altered,after = benchmark true in
  assert (same_model initial altered && before=after);
  fixture freeze;
  recovery false;
  recovery true;
  fixture contend
