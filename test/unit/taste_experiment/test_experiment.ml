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
let contend path b _ =
  let t = local b in
  ok (authorize t ~enabled:true);
  let train = row b "early" 1 and held = row b "later" 15 in
  let attempt t cutoff =
    match reserve t ~cutoff [train;held] with
    | Ok _ -> 0
    | Error (Database Busy | Wait No_fresh_holdout) -> 1
    | Error _ -> failwith "unexpected contention result" in
  let ready,signal = Unix.pipe () and start,go = Unix.pipe () in
  let send fd = assert (Unix.write_substring fd "!" 0 1 = 1); Unix.close fd in
  let wait fd = assert (Unix.read fd (Bytes.create 1) 0 1 = 1); Unix.close fd in
  match Unix.fork () with
  | 0 ->
      Unix.close ready; Unix.close go;
      Unix._exit (reopen path (fun _ u -> send signal; wait start; attempt u 8))
  | child ->
      Unix.close signal; Unix.close start; wait ready; send go;
      let result = attempt t 10 in
      assert (snd (Unix.waitpid [] child) = Unix.WEXITED (1-result));
      assert (List.length (ok (reservations t)) = 1)

let () =
  fixture freeze;
  recovery false;
  recovery true;
  fixture contend
