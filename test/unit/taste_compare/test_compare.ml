open Bp3.Taste
open Agent

let ok = Result.get_ok
let stamp : Store.stamp = {item_id="i";evidence=1;revision=0;run_id=None}
let assignment payload = Some {assignment_id="work";taste_version=2;stamp;payload}
let valid _ = true

let round_trip shape x =
  let raw = ok (render ~authorized:true shape ~valid x) in
  assert (decode ~authorized:true shape ~valid raw = Ok x);
  assert (decode ~authorized:false shape ~valid raw = Error Forbidden);
  raw

let () =
  let open Descriptor in
  let work = Record ("work",Field ("title",Text,End)) in
  let raw = round_trip work (assignment ("Dune",())) in
  assert (not (String.contains raw '['));
  let message = Record ("child",Field ("span",Text,Field ("vocabulary",List Text,
    Field ("proposal",Optional (List Text),End)))) in
  List.iter (fun p -> ignore (round_trip message
    (assignment ("0:12",(["bp3";"unknown"],(p,())))))) [None;Some ["bp3"]];
  assert (round_trip Text None = {|{"ok":true,"data":{"item":null}}|});
  assert (render ~authorized:false Text ~valid:(fun _ -> assert false)
    (assignment "private") = Error Forbidden);
  assert (render ~authorized:true Text ~valid (assignment (String.make limit 'x'))
    = Error Invalid_suggestion);
  let req = request ~authorized:true Text ~valid:((=) "film") in
  let bad raw e = assert (req raw = Error e) in
  bad {|{"version":2}|} Protocol_version;
  List.iter (fun raw -> bad raw Invalid_suggestion)
    ["?";"{}";{|{"version":1,"version":2}|};{|{"version":1,}|}];
  assert (failure Protocol_version = (1,"E_PROTOCOL_VERSION"));
  assert (failure Invalid_suggestion = (2,"E_INVALID_SUGGESTION"));
  assert (request ~authorized:false Text ~valid "{}" = Error Forbidden)

open Store

let draft : Descriptor.t = {
  name="dewey.category";version=1;purpose="test";event="registered";
  projection="work";review="label";input=Shape Text;context=Shape Text;
  proposal=Shape Text;answer=Shape Text;exclusions=[];
  vocabulary={version=1;labels=["book";"film"]}
}
let bindings : (string,string,string,string) Preview.bindings = {
  events=[draft.event];projection=draft.projection;review=draft.review;
  input=Text;context=Text;proposal=Text;answer=Text;vocabulary=draft.vocabulary
}
let source = {event="registered";family="work";source_version=1;position=Some 1}
let item = {key="whole";input="Dune";context="fixture"}
let with_path f =
  let path = Filename.temp_file "taste-agent" ".sqlite" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Sys.remove path) (fun () -> f path)
let at path f =
  let db = ok (open_profile ~path ~host:"dewey" ~profile:"fixture") in
  Fun.protect ~finally:(fun () -> close db) (fun () ->
    ok (define db draft);
    f (ok (bind db draft bindings)))
let get b = Option.get (ok (next b ~authorized:true))

let count path table =
  let db = Sqlite3.db_open ~mode:`READONLY path in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db)) (fun () ->
    let s = Sqlite3.prepare db ("SELECT count(*) FROM " ^ table) in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.finalize s)) (fun () ->
      assert (Sqlite3.step s = ROW); Sqlite3.column_int s 0))

let () = with_path (fun path ->
  let first = at path (fun b ->
    assert (record b source [item] = Ok Excluded);
    ok (activate b ~at:1 ~authorized:true);
    assert (record b source [item] = Ok Created);
    assert (count path "assignments" = 1);
    assert (next b ~authorized:false = Error Forbidden);
    let initial = get b in
    assert (initial.evidence_item=item && initial.prediction_run=None);
    at path (fun other -> assert (get other = initial && get b = initial));
    initial) in
  at path (fun b ->
    assert (record b source [item] = Ok Identical);
    assert (get b = first && count path "assignments" = 1);
    assert (failure Grader_unavailable = (1,"E_GRADER_UNAVAILABLE"));
    ok (replay_expected b first.displayed ~predictor:"rule" (Proposed "book"));
    let second = get b in
    assert (first.assignment_id <> second.assignment_id);
    assert (second.displayed.run_id = Some (Option.get second.prediction_run).id);
    assert (count path "assignments" = 2 && count path "open_work" = 1);
    assert (replay_expected b first.displayed ~predictor:"rule" Abstain = Error Stale);
    assert (record b {source with event="later";position=Some 2} [item] = Ok Created);
    assert (get b = second);
    ignore (ok (replace_expected b ~event:source.event ~boundary:1 second.displayed
      [{item with key="changed"}]));
    assert ((get b).evidence_item = item && count path "open_work" = 2);
    ok (delete_family b ~family:"work");
    assert (next b ~authorized:true = Ok None && count path "assignments" = 0)))

let () = with_path (fun path -> at path (fun b ->
  ok (activate b ~at:1 ~authorized:true);
  assert (record b source [item] = Ok Created);
  let first = get b in
  ok (replay_expected b first.displayed ~predictor:"fixed" (Proposed "book"));
  let preview : Review.preview = {prompt="Dune";preferred="film";rejected=None} in
  let approved = ok (save_expected b (get b).displayed ~valid_answer:valid
    ~preview:(fun _ _ _ _ -> Some preview)
    (Save ("film",Some {purpose=Local_training;preview}))) in
  assert (record b {source with event="next";position=Some 2} [item] = Ok Created);
  let snapshot () = ok (examples b),get b,In_channel.with_open_bin path In_channel.input_all in
  let live = snapshot () in
  let open Compare in
  let row ?(permitted=true) ?(answer=Some ["bp3"]) id before after =
    let stamp = {approved with item_id=id} in
    {reference={stamp;boundary="0:4";permitted;answer};before;after} in
  let p ?(boundary="0:4") labels = Some {boundary;topics=Proposed labels} in
  let yes = p ["bp3"] and no = p ["lifts"] in
  let rows = [
    row "fix" no yes; row "regress" yes no; row "wrong" no no;
    row "missing" None yes; row "abstain" yes (Some {boundary="0:4";topics=Abstain});
    row ~permitted:false "excluded" yes yes;
    row ~answer:None "pending" yes yes;
    row "split" (p ~boundary:"0:8" ["bp3"]) yes;
    row ~answer:(Some ["unknown"]) "unknown" (p ["unknown"]) (p ["unknown"]);
    row ~answer:(Some ["bp3";"lifts"]) "set" (p ["lifts";"bp3"]) (p ["bp3";"lifts"])
  ] in
  let compare = topics ~vocabulary:["bp3";"lifts";"unknown"] ~current:"rule" ~candidate:"lookup" in
  let r = ok (compare rows) in
  assert (compare (List.rev rows) = Ok r);
  assert (r.total=10 && r.excluded=1 && r.pending=1 && r.abstained=1 &&
    r.no_prediction=1 && r.boundary_misses=1 && r.improved=1 && r.regressed=1 &&
    r.still_failing=1 && r.still_passing=2 && List.length r.outcomes=r.total);
  assert (compare (List.hd rows :: rows) = Error Invalid_snapshot);
  assert (compare [row "bad" yes (p ["unknown";"bp3"])] = Error Invalid_snapshot);
  assert (compare [row "bad" None (p ["bp3";"bp3"])] = Error Invalid_snapshot);
  assert (compare [] = Error No_test_cases);
  assert (snapshot () = live)))

let advice displayed : string assessment = {
  displayed;judge="fixture-1";policy="triage-1";disposition=Cannot_judge;
  reason="ambiguous";suggestion=Some "book"
}

let submit b (w:(_,_,_) work) ?(authorized=true) ?(at=42) ?(change=Fun.id) id =
  suggest b ~authorized ~at ~valid_edit:((=) "book")
    ~assignment_id:w.assignment_id ~submission_id:id (change (advice w.displayed))

let capture path = at path (fun b ->
  ok (activate b ~at:1 ~authorized:true);
  assert (record b source [item] = Ok Created);
  get b)

let () = with_path (fun path ->
  let w = capture path in
  let original = at path (fun b ->
    assert (submit b w ~change:(fun a -> {a with suggestion=Some "bad"}) "id" = Error Invalid);
    assert (get b = w);
    ok (submit b w "id")) in
  at path (fun b ->
    assert (submit b w ~at:99 "id" = Ok original);
    assert (submit b w ~authorized:false "id" = Error Forbidden);
    assert (submit b w ~change:(fun a -> {a with reason="changed"}) "id" = Error Conflict);
    assert (submit b w ~change:(fun a -> {a with displayed={a.displayed with evidence=2}}) "id"
            = Error Conflict);
    assert (submit b w "other" = Error Stale && next b ~authorized:true = Ok None);
    assert (count path "receipts" = 1 && count path "assessments" = 1);
    let x = List.hd (ok (examples b)) in
    assert (x.answer=None && x.grant=None && x.assessments=[advice w.displayed]);
    ok (replay_expected b w.displayed ~predictor:"rule" Abstain);
    assert ((get b).assignment_id <> w.assignment_id && count path "open_work" = 1);
    assert (submit b w "id" = Ok original);
    ok (delete_family b ~family:source.family);
    assert (submit b w "id" = Error Stale && count path "receipts" = 0)))

(* Open independent handles before releasing both writers. The child
   exits without passing its receipt back to the host. *)
let race other change losing = with_path (fun path ->
  let w = capture path in
  let ready,signal = Unix.pipe () and wait,start = Unix.pipe () in
  let send fd = assert (Unix.write_substring fd "!" 0 1 = 1) in
  let receive fd = assert (Unix.read fd (Bytes.create 1) 0 1 = 1) in
  let code = function Ok _ -> 0 | Error e when Some e = losing -> 1 | _ -> 2 in
  match Unix.fork () with
  | 0 ->
      Unix.close ready; Unix.close start;
      let result = at path (fun b ->
        send signal; receive wait; code (submit b w ~change other)) in
      Unix._exit result
  | pid ->
      Unix.close signal; Unix.close wait;
      receive ready; Unix.close ready;
      let parent = at path (fun b -> send start; code (submit b w "id")) in
      Unix.close start;
      let child = match snd (Unix.waitpid [] pid) with WEXITED n -> n | _ -> 2 in
      assert (List.sort Int.compare [parent;child] = [0; if losing=None then 0 else 1]);
      assert (count path "assessments" = 1 && count path "receipts" = 1);
      at path (fun b -> assert (next b ~authorized:true = Ok None)))

let () =
  race "id" Fun.id None;
  race "id" (fun a -> {a with policy="different"}) (Some Conflict);
  race "other" Fun.id (Some Stale)

let () =
  let open Compare in
  let case ?(permitted=true) evidence answer =
    {evidence;proposal=Some {boundary="s";topics=Proposed ["unknown"]};
     reviewed={stamp={stamp with item_id=evidence};boundary="s";permitted;answer}} in
  let inputs = [case "early" (Some ["unknown"]);case "late" (Some ["bp3"]);
                case ~permitted:false "excluded" None] in
  let trace stage step cost = {stage;step;elapsed_ms=Some 1;cost} in
  let judge version assess : string judge = {version;assess=(fun evidence proposal ->
    assert (evidence<>"excluded" && proposal=(List.hd inputs).proposal);
    assess evidence)} in
  let simple = judge "single" (fun _ ->
    {decision=Some Store.Routine;reason="sure";path=[]}) in
  let cascade = judge "cascade" (function
    | "early" -> {decision=Some Uncertain;reason="check";
                  path=[trace "fast" Flagged (Some 0)]}
    | _ -> {decision=Some Cannot_judge;reason="interpret";
            path=[trace "fast" Deferred None;trace "slow" Flagged (Some 4)]}) in
  let run = judges ~vocabulary:["bp3";"unknown"] ~baseline:simple in
  let r = ok (run ~alternative:cascade inputs) in
  assert (r.excluded_cases=1 && r.known_correct=1 && r.known_errors=1 && r.unverified=0);
  assert (r.baseline.missed=1 && r.baseline.stages=[] && r.baseline.verified=2);
  assert (r.alternative.missed=0 && r.alternative.unnecessary=1 &&
          r.disagreements=2 && r.regressions=1 && r.alternative.owner_groups=2);
  let fast = List.assoc "fast" r.alternative.stages
  and slow = List.assoc "slow" r.alternative.stages in
  assert (fast.reached=2 && fast.flagged=1 && fast.deferred=1 &&
          fast.cost=None && fast.elapsed_ms=Some 2 && slow.cost=Some 4 && slow.reached=1);
  let unavailable = judge "offline" (fun _ ->
    {decision=None;reason="outage";path=[trace "local" Failed None]}) in
  let u = ok (run ~alternative:unavailable [case "pending" None]) in
  assert (u.unverified=1 && u.baseline.missed=0 && u.baseline.verified=0 &&
          u.alternative.unavailable=1 && u.disagreements=0 &&
          (List.assoc "local" u.alternative.stages).failed=1);
  let malformed = judge "bad" (fun _ ->
    {decision=Some Store.Routine;reason="bad";path=[trace "local" Deferred None]}) in
  assert (run ~alternative:malformed inputs = Error Invalid_snapshot)

let () =
  let open Attention in
  let sample i disposition reason =
    let displayed = {stamp with item_id=string_of_int i} in
    {(advice displayed) with disposition;reason},i in
  let week = List.init 700 (fun i -> sample i Routine "routine") in
  let observations = week @ [sample 3 Uncertain "label";sample 4 Cannot_judge "split";
    sample 6 Cannot_judge "split";sample 7 Flagged "other"] in
  let project as_of = digest ~as_of ~max_age:20 ~limit:2 ~samples:3 ~seed:7 observations in
  let d = project 700 in
  assert (List.length d.attention=2 && List.length d.spots=3 && project 700=d);
  assert ((project 800).spots=[] && (project 800).attention=d.attention);
  assert (List.for_all (fun g -> g.focus.at>=680 && g.focus.disposition=Routine) d.spots);
  let g = List.hd d.attention in
  assert (g.focus.disposition=Cannot_judge && g.count=2);
  let row stamp = {stamp;original="remove and defer";proposal="bp3";suggestion="split";answer="pending"} in
  let card target = {parent="M";boundary=1;rows=[row stamp;row target]} in
  List.iter (fun columns ->
    let text = render ~columns g (card g.focus.target) Browse in
    assert (String.contains text '>' && String.contains text 'M');
    assert (String.split_on_char '\n' text |> List.for_all (fun s -> String.length s<=columns)))
    [18;110];
  assert (step (Editing (Relabel "")) (Char 'q')=Stay (Editing (Relabel "q")));
  assert (step (Editing (Split "4")) Esc=Stay Browse);
  assert (step (Confirm Merge_next) Esc=Stay Browse);
  let visit keys save =
    let keys = ref keys in
    let read () = match !keys with [] -> None | k::rest -> keys:=rest; Some k in
    run d ~load:(fun stamp -> Ok (card stamp)) ~save ~read ~display:ignore ~columns:20 in
  assert (visit [Char 'x';Char 't';Char 'e';Char 'x';Esc;Char 'q']
    (fun _ _ _ -> assert false) = Ok ());
  assert (visit [Char 's';Char '4';Enter;Char 'y']
    (fun _ target change ->
      assert (target=g.focus.target && change=Split "4"); Error Stale) = Error Stale);
  assert (visit [Char 'm';Char 'y']
    (fun _ _ change -> assert (change=Merge_next);Ok ()) = Ok ());
  assert (visit [Char 'e';Char 'a';Enter;Char 'y']
    (fun _ _ change -> assert (change=Relabel "a");Ok ()) = Ok ())

let () = List.iter (fun adjacent ->
  with_path (fun path -> at path (fun b ->
    ok (activate b ~at:1 ~authorized:true);
    let child key = {item with key;input=key} in
    assert (record b source (List.map child ["a";"b";"c"]) = Ok Created);
    let flag disposition reason =
      let w = get b in
      ignore (ok (submit b w ~change:(fun a -> {a with disposition;reason}) reason));
      w.displayed in
    let a = flag Cannot_judge "merge" in
    ignore (flag adjacent "next");
    let c = flag Flagged "remaining" in
    let open Attention in
    let digest = digest ~as_of:42 ~max_age:10 ~limit:3 ~samples:1 ~seed:1 (ok (triage b)) in
    let seen = ref [] in
    let load stamp =
      seen := stamp::!seen;
      let boundary,xs = ok (projection b ~event:source.event) in
      let rows = List.map (fun (x:(_,_,_,_) example) ->
        {stamp=x.stamp;original=x.item.input;proposal="";suggestion="";answer=""}) xs in
      Ok {parent="work";boundary;rows} in
    let save card target action =
      assert (action=Merge_next && target=a);
      replace_expected ~also:(List.nth card.rows 1).stamp b ~event:source.event
        ~boundary:card.boundary target [child "ab";child "c"] |> Result.map ignore in
    let keys = ref [Review.Char 'm';Char 'y';Char 't';Char 'q'] in
    let read () = let k = List.hd !keys in keys:=List.tl !keys;Some k in
    let result = run digest ~load ~save ~display:ignore ~read ~columns:80 in
    assert (List.map (fun x -> x.item.input) (ok (examples b)) = ["ab";"c"]);
    assert (result=Ok () && List.rev !seen=[a;c])))) [Uncertain;Routine]
