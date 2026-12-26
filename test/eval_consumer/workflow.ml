(* Disposable host, not Cap capture code. The only Cap operation here is
   pure mailbox preview; no inference, operational store or delivery link. *)
open Bp3.Taste
open Store

let file = "workflow.sqlite"
let original = ["squat";"remove adapter;defer feature";"unfiled"]
let corrected = ["squat";"remove adapter;";"defer feature";"unfiled"]
let ok = Result.get_ok
let rows b = ok (projection b ~event:Memo.source.event)
let expect b boundary inputs =
  let revision,xs = rows b in
  assert (revision = boundary && List.map (fun x -> x.item) xs = Memo.project inputs);
  assert (List.for_all (fun x -> x.source=Memo.source && x.grant=None) xs);
  assert (List.length (List.sort_uniq compare (List.map (fun x -> x.stamp.item_id) xs))
          = List.length inputs);
  xs

let guess b x =
  let label = if x.item.input="squat" then "lifts" else "bp3" in
  ok (replay_expected b x.stamp ~predictor:"fixed-1" (Proposed [label]))

let assess b =
  let work = Option.get (ok (next b ~authorized:true)) in
  let wire = Memo.next_json b in
  let task = ok (Agent.decode ~authorized:true Memo.shape ~valid:(fun _ -> true) wire)
    |> Option.get in
  assert (task = Memo.assignment work);
  let _,(input,(_,(_, (proposal,())))) = task.payload in
  assert (Option.is_some proposal);
  let disposition,reason =
    if String.contains input ';' && not (String.ends_with ~suffix:";" input)
    then Cannot_judge,"two decisions"
    else Routine,"one thought" in
  let advice = {displayed=task.stamp;judge="script-1";policy="split-1";disposition;
                reason;suggestion=None} in
  let submit () = suggest b ~authorized:true ~valid_edit:Memo.valid ~at:42
    ~assignment_id:task.assignment_id ~submission_id:task.assignment_id advice in
  let receipt = ok (submit ()) in
  assert (submit () = Ok receipt && receipt.disposition=disposition)

let confirm b x label =
  ok (Memo.save b (ok (Memo.load b x.stamp)) x.stamp (Relabel label))

let create b =
  ok (activate b ~at:1 ~authorized:true);
  assert (record b Memo.source (Memo.project original) = Ok Created);
  let initial = expect b 1 original in
  List.iter (guess b) initial;
  List.iter (fun _ -> assess b) initial;
  assert (next b ~authorized:true=Ok None);
  confirm b (List.hd (snd (rows b))) "lifts";
  let before = snd (rows b) in
  let sibling = List.hd before and disputed = List.nth before 1 in
  let digest = ok (Memo.inbox b) in
  let group = match digest.attention with [g] -> g | _ -> failwith "expected one flag" in
  assert (group.focus.target=disputed.stamp && group.focus.disposition=Cannot_judge);
  let keys = ref [Review.Char 's';Char '1';Char '5';Enter;Char 'y';Char 'q'] in
  let read () = let key = List.hd !keys in keys:=List.tl !keys;Some key in
  ok (Attention.run digest ~load:(Memo.load b) ~save:(Memo.save b)
        ~display:ignore ~read ~columns:40);
  let split = expect b 2 corrected in
  assert (List.hd split = sibling && List.nth split 3 = List.nth before 2);
  List.iter (fun i ->
    let child = List.nth split i in
    assert (child.runs=[] && child.assessments=[] && child.answer=None);
    guess b child) [1;2];
  assess b; assess b;
  let current = snd (rows b) in
  confirm b (List.nth current 1) "bp3";
  confirm b (List.nth current 2) "bp3";
  confirm b (List.nth current 3) "unknown";
  assert (List.hd (snd (rows b))=sibling);
  print_endline "memo: captured=1 initial=3 flagged=1 split=2 sibling=unchanged"

let counts () =
  let db = Sqlite3.db_open ~mode:`READONLY file in
  let count table =
    let s = Sqlite3.prepare db ("SELECT count(*) FROM " ^ table) in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.finalize s)) (fun () ->
      assert (Sqlite3.step s = ROW); Sqlite3.column_int s 0) in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db)) (fun () ->
    List.map count ["events";"items";"current_items";"runs";"assignments";"open_work";
                    "assessments";"receipts";"reviews"])

let frozen x =
  let open Compare in
  let boundary = x.item.key in
  let fixed = match x.runs with
    | [{predictor="fixed-1";prediction;_}] -> prediction
    | _ -> failwith "missing or duplicate prediction" in
  let candidate = if x.item.input="unfiled" then Proposed ["unknown"] else fixed in
  {reference={stamp=x.stamp;boundary;permitted=true;answer=x.answer};
   before=Some {boundary;topics=fixed};after=Some {boundary;topics=candidate}}

let preview x =
  let labels = Option.get x.answer in
  let boxes : Classifier.mailbox list =
    [{address="gym";receives=["lifts"]};{address="project";receives=["bp3"]}] in
  let fields = Classifier.preview boxes {topics=labels;tags=[]} in
  let routes = List.assoc "routes" fields and unmatched = List.assoc "unmatched" fields in
  let route address = `List [`Assoc ["address",`String address;
    "topics",`List (List.map (fun s -> `String s) labels)]] in
  match labels with
  | ["lifts"] -> assert (routes=route "gym" && unmatched=`List [])
  | ["bp3"] -> assert (routes=route "project" && unmatched=`List [])
  | ["unknown"] -> assert (routes=`List [] && unmatched=`List [`String "unknown"])
  | _ -> failwith "unexpected reviewed topic set"

let restart b =
  assert (record b Memo.source (Memo.project original)=Ok Identical);
  let xs = expect b 2 corrected in
  assert (List.map (fun x -> x.answer) xs =
    List.map (fun s -> Some [s]) ["lifts";"bp3";"bp3";"unknown"]);
  assert (List.for_all (fun x -> x.stamp.revision=1 && List.length x.assessments=1) xs);
  assert (counts () = [1;5;4;5;10;0;5;5;4]);
  let snapshot () = In_channel.with_open_bin file In_channel.input_all in
  let before = snapshot () in
  let compare () = Compare.topics ~vocabulary:Memo.draft.vocabulary.labels
    ~current:"fixed-1" ~candidate:"candidate-1" (List.map frozen xs) in
  let report = ok (compare ()) in
  assert (compare ()=Ok report && report.total=4 && report.improved=1 && report.still_passing=3);
  List.iter preview xs;
  assert (snapshot ()=before && rows b=(2,xs));
  print_endline "restart: events=1 items=5 current=4 runs=5 receipts=5 reviews=4 open=0";
  print_endline "offline: fixed-1 vs candidate-1 total=4 improved=1 still_passing=3 unchanged_store=true";
  print_endline "Classifier.preview: lifts->gym bp3->project bp3->project unknown->unmatched deliveries=0";
  print_endline "memo-workflow=ok"

let () = match Array.to_list Sys.argv with
  | [_;"create"] -> Memo.with_store ~file create
  | [_;"restart"] -> Memo.with_store ~file restart
  | _ -> exit 2
