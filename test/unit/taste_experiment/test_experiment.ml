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
  ok (cancel u prior);
  let partial = ok (run t (fresh::a)) in
  ok (cancel u partial);
  let next = ok (run u (fresh::late::a)) in
  ok (consume u next);
  ok (consume t (ok (run t (fresh::late::a))));
  ok (cancel t next);
  assert (run u (fresh::a) = Error (Wait No_fresh_holdout));
  ok (consume t s);
  let replacement = {input="c";context="";key="new"} in
  assert (replace_expected b ~event:"M2:1" ~boundary:1 test.stamp [replacement] = Ok 2);
  let edited = granted b (List.hd (snd (ok (projection b ~event:"M2:1")))) ["events"] 16 in
  assert (run u (edited::a) = Error (Wait No_fresh_holdout));
  assert (consume u s = Error Stale_evidence);
  let last = row b "M4" 25 in
  assert (reserve u ~cutoff:20 (edited::last::a) = Error (Wait No_fresh_holdout))

let () = fixture freeze
