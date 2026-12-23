type reference = {
  stamp : Store.stamp;
  boundary : string;
  permitted : bool;
  answer : string list option;
}
type proposal = { boundary : string; topics : string list Store.prediction }
type frozen = { reference : reference; before : proposal option; after : proposal option }
type outcome = Excluded | Pending | Boundary_miss | No_prediction | Abstained
             | Scored of Evals.change
type report = {
  current : string;
  candidate : string;
  total : int;
  excluded : int;
  pending : int;
  boundary_misses : int;
  no_prediction : int;
  abstained : int;
  improved : int;
  regressed : int;
  still_passing : int;
  still_failing : int;
  outcomes : (Store.stamp * outcome) list;
}
type error = No_test_cases | Invalid_snapshot

module Topic_set = struct
  type prediction = string list
  type answer = prediction
  type difference = Different
  let differences got expected =
    if List.sort String.compare got = List.sort String.compare expected
    then [] else [Different]
end
module Sets = Evals.Make(Topic_set)

let valid_set vocabulary labels =
  labels <> [] && List.for_all (fun s -> Sql.valid s && List.mem s vocabulary) labels
  && List.length (List.sort_uniq String.compare labels) = List.length labels
  && (not (List.mem "unknown" labels) || labels = ["unknown"])

let score ~vocabulary ~current ~candidate {reference=r;before;after} : (outcome,error) result =
  let open Evals in
  let valid = valid_set vocabulary in
  let wrong_span (p:proposal) = p.boundary <> r.boundary in
  if not r.permitted then Ok Excluded
  else if not (Sql.valid r.boundary) then Error Invalid_snapshot
  else match r.answer,before,after with
  | None,_,_ -> Ok Pending
  | Some labels,_,_ when not (valid labels) -> Error Invalid_snapshot
  | _,_,_ when List.exists wrong_span (List.filter_map Fun.id [before;after]) ->
      Ok Boundary_miss
  | _,None,_ | _,_,None -> Ok No_prediction
  | _,Some {topics=Abstain;_},_ | _,_,Some {topics=Abstain;_} -> Ok Abstained
  | Some _,Some {topics=Proposed x;_},Some {topics=Proposed y;_} ->
      if not (valid x && valid y) then Error Invalid_snapshot else
      let run version prediction =
        {case_id=Case_id r.stamp.item_id; run_id=Run_id version;prediction},
        Revision r.stamp.revision in
      Sets.compare ~before:(run current x) ~after:(run candidate y) ~answer:r.answer
      |> Result.map (fun change -> Scored change)
      |> Result.map_error (fun _ -> Invalid_snapshot)

let count report (_,outcome) =
  let r = report in
  match outcome with
  | Excluded -> {r with excluded=r.excluded+1}
  | Pending | Scored Unreviewed -> {r with pending=r.pending+1}
  | Boundary_miss -> {r with boundary_misses=r.boundary_misses+1}
  | No_prediction -> {r with no_prediction=r.no_prediction+1}
  | Abstained -> {r with abstained=r.abstained+1}
  | Scored Improved -> {r with improved=r.improved+1}
  | Scored Regressed -> {r with regressed=r.regressed+1}
  | Scored Still_passing -> {r with still_passing=r.still_passing+1}
  | Scored Still_failing -> {r with still_failing=r.still_failing+1}

let topics ~vocabulary ~current ~candidate rows =
  let key row = row.reference.stamp.item_id in
  let ordered = List.sort (fun x y -> String.compare (key x) (key y)) rows in
  if not (Sql.valid current && Sql.valid candidate) || current = candidate then
    Error Invalid_snapshot
  else if not (List.exists (fun x -> x.reference.permitted) rows) then Error No_test_cases
  else
    let rec collect previous acc = function
      | [] -> Ok (List.rev acc)
      | row::rest ->
          if not (Sql.valid (key row)) || previous = Some (key row) then Error Invalid_snapshot
          else
            let ( let* ) = Result.bind in
            let* outcome = score ~vocabulary ~current ~candidate row in
            collect (Some (key row)) ((row.reference.stamp,outcome)::acc) rest in
    let ( let* ) = Result.bind in
    let* outcomes = collect None [] ordered in
    let empty = {current;candidate;total=List.length rows;excluded=0;pending=0;
      boundary_misses=0;no_prediction=0;abstained=0;improved=0;regressed=0;
      still_passing=0;still_failing=0;outcomes} in
    Ok (List.fold_left count empty outcomes)
