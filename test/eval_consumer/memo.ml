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
let with_bound ~file f =
  let ( let* ) = Result.bind in
  let path = Filename.concat (Sys.getcwd ()) file in
  let* db = open_profile ~path ~host:"cap" ~profile:"synthetic" in
  Fun.protect ~finally:(fun () -> close db) (fun () ->
    let* () = define db draft in
    let* b = bind db draft bindings in
    f b)

let with_store ~file f = ok (with_bound ~file (fun b -> Ok (f b)))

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

let project texts =
  let child lo input =
    let hi = lo + String.length input in
    hi,{key=Printf.sprintf "%d:%d" lo hi;input;context=source.family} in
  snd (List.fold_left_map child 0 texts)

let load b target =
  let row x =
    let proposal = match List.rev x.runs with
      | [] -> "none" | {prediction=Abstain;_}::_ -> "abstained"
      | {prediction=Proposed labels;_}::_ -> String.concat "," labels in
    let answer = Option.fold ~none:"pending" ~some:(String.concat ",") x.answer in
    let suggestion = x.assessments |> List.rev
      |> List.find_opt (fun (a:_ assessment) -> a.displayed=x.stamp)
      |> Option.map (fun a -> a.suggestion)
      |> Option.join |> Option.fold ~none:"none" ~some:(String.concat ",") in
    {Attention.stamp=x.stamp;original=x.item.input;proposal;suggestion;answer} in
  let ( let* ) = Result.bind in
  let* boundary,xs = projection b ~event:source.event in
  if not (List.exists (fun x -> x.stamp=target) xs) then Error Stale
  else Ok {Attention.parent=source.family;boundary;rows=List.map row xs}

let save b (card:Attention.card) stamp change =
  let rec cut prefix = function
    | [] -> Error Stale
    | (r:Attention.row)::tail when r.stamp<>stamp -> cut (r.original::prefix) tail
    | r::tail ->
        let replace ?also changed rest =
          let original (x:Attention.row) = x.original in
          let texts = List.rev_append prefix (changed @ List.map original rest) in
          if String.concat "" texts <> String.concat "" (List.map original card.rows)
          then Error Invalid else
          replace_expected ?also b ~event:source.event ~boundary:card.boundary stamp (project texts)
          |> Result.map ignore in
        match change with
        | Attention.Relabel text ->
            save_expected b stamp ~valid_answer:valid ~preview:(fun _ _ _ _ -> None)
              (Save (String.split_on_char ',' text,None)) |> Result.map ignore
        | Merge_next ->
            (match tail with
             | [] -> Error Invalid
             | next::rest -> replace ~also:next.stamp [r.original ^ next.original] rest)
        | Split offset ->
            let len = String.length r.original in
            (match int_of_string_opt offset with
             | Some n when n>0 && n<len ->
                 replace [String.sub r.original 0 n;String.sub r.original n (len-n)] tail
             | _ -> Error Invalid) in
  cut [] card.rows

let inbox b =
  triage b |> Result.map (Attention.digest ~as_of:42 ~max_age:7 ~limit:3 ~samples:1 ~seed:42)

let rehearse () = with_store ~file:"review.sqlite" (fun b ->
  ok (activate b ~authorized:true ~at:1);
  let initial = project ["squat";"remove";"defer"] in
  assert (record b source initial = Ok Created);
  let rows () = snd (ok (projection b ~event:source.event)) in
  let first = List.hd (rows ()) in
  let second () = (List.nth (rows ()) 1).stamp in
  let stale = ok (load b (second ())) in
  let edit change =
    let target = second () in
    ok (save b (ok (load b target)) target change) in
  edit (Relabel "bp3");
  assert (save b stale (List.nth stale.rows 1).stamp Merge_next = Error Stale);
  edit Merge_next;
  assert (List.length (rows ())=2 && (List.nth (rows ()) 1).answer=None);
  edit (Split "6");
  let xs = rows () in
  assert (List.hd xs=first && List.map (fun x -> x.item) xs=initial);
  assert (List.for_all (fun x -> x.answer=None && x.grant=None) xs);
  print_endline "review: stale refused; merge -> split; sibling unchanged")
