(* Synthetic committed event only. Never open a host database. *)
open Bp3.Taste
open Store

let valid labels =
  labels <> [] && (labels = ["unknown"] ||
    (List.for_all (fun t -> List.mem t ["bp3";"lifts"]) labels &&
     List.length labels = List.length (List.sort_uniq String.compare labels)))

let draft : Descriptor.t = {
  name="cap.topics";version=1;purpose="label messages";event="committed";
  projection="message";review="topics";input=Shape Text;context=Shape Text;
  proposal=Shape (List Text);answer=Shape (List Text);exclusions=[];
  vocabulary={version=1;labels=["bp3";"lifts";"unknown"]}
}
let bindings : (string,string,string list,string list) Preview.bindings = {
  events=[draft.event];projection=draft.projection;review=draft.review;
  input=Text;context=Text;proposal=List Text;answer=List Text;vocabulary=draft.vocabulary
}
let source = {event="fixture-1";family="M";source_version=1;position=Some 1}
let ok = Result.get_ok
let with_store ~file f =
  let path = Filename.concat (Sys.getcwd ()) file in
  let db = ok (open_profile ~path ~host:"cap" ~profile:"synthetic") in
  Fun.protect ~finally:(fun () -> close db) (fun () ->
    ok (define db draft);
    f (ok (bind db draft bindings)))

let shape = Descriptor.(Record ("memo",Field ("span",Text,Field ("text",Text,
  Field ("parent",Text,Field ("vocabulary",List Text,
  Field ("proposal",Optional (List Text),End)))))))
let assignment (w:(_,_,_) work) =
  let i = w.evidence_item in
  let proposal = match w.prediction_run with
    | Some {prediction=Proposed labels;_} -> Some labels
    | _ -> None in
  {Agent.assignment_id=w.assignment_id;taste_version=w.taste_version;stamp=w.displayed;
   payload=(i.key,(i.input,(i.context,(draft.vocabulary.labels,(proposal,())))))}

let next_json b =
  let work = Option.map assignment (ok (next b ~authorized:true)) in
  ok (Agent.render ~authorized:true shape ~valid:(fun _ -> true) work)
