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
