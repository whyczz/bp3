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
  let proposals = List.filter_map Fun.id [before;after] in
  let well_formed (p:proposal) = Sql.valid p.boundary &&
    match p.topics with Abstain -> true | Proposed labels -> valid labels in
  if not r.permitted then Ok Excluded
  else if not (Sql.valid r.boundary && List.for_all well_formed proposals) then Error Invalid_snapshot
  else match r.answer,before,after with
  | None,_,_ -> Ok Pending
  | Some labels,_,_ when not (valid labels) -> Error Invalid_snapshot
  | _,_,_ when List.exists wrong_span proposals ->
      Ok Boundary_miss
  | _,None,_ | _,_,None -> Ok No_prediction
  | _,Some {topics=Abstain;_},_ | _,_,Some {topics=Abstain;_} -> Ok Abstained
  | Some _,Some {topics=Proposed x;_},Some {topics=Proposed y;_} ->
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

type step = Routine | Deferred | Flagged | Failed
type trace = { stage : string; step : step; elapsed_ms : int option; cost : int option }
type judgment = { decision : Store.disposition option; reason : string; path : trace list }
type 'i judge = { version : string; assess : 'i -> proposal option -> judgment }
type 'i case = { evidence : 'i; proposal : proposal option; reviewed : reference }
type totals = {
  reached : int; routine : int; deferred : int; flagged : int; failed : int;
  elapsed_ms : int option; cost : int option;
}
type funnel = {
  version : string;
  stages : (string * totals) list;
  results : (Store.stamp * judgment) list;
  verified : int; missed : int; unnecessary : int; unavailable : int; owner_groups : int;
}
type comparison = {
  baseline : funnel; alternative : funnel;
  excluded_cases : int; known_correct : int; known_errors : int;
  unverified : int; disagreements : int; regressions : int;
}

let terminal = function
  | None -> Failed
  | Some Store.Routine -> Routine
  | Some _ -> Flagged

let valid_judgment j =
  let measured = Option.fold ~none:true ~some:((<=) 0) in
  let rec check seen = function
    | [] -> true
    | t::rest ->
        Sql.valid t.stage && not (List.mem t.stage seen) &&
        measured t.elapsed_ms && measured t.cost &&
        (if rest = [] then t.step = terminal j.decision
         else t.step = Deferred && check (t.stage::seen) rest) in
  Sql.valid j.reason && check [] j.path

let add x y = match x,y with Some a,Some b when a <= max_int-b -> Some (a+b) | _ -> None

let observe stages t =
  let zero = {reached=0;routine=0;deferred=0;flagged=0;failed=0;elapsed_ms=Some 0;cost=Some 0} in
  let n = Option.value ~default:zero (List.assoc_opt t.stage stages) in
  let inc step = Bool.to_int (t.step=step) in
  let updated = {reached=n.reached+1;routine=n.routine+inc Routine;
    deferred=n.deferred+inc Deferred;flagged=n.flagged+inc Flagged;failed=n.failed+inc Failed;
    elapsed_ms=add n.elapsed_ms t.elapsed_ms;cost=add n.cost t.cost} in
  (t.stage,updated) :: List.remove_assoc t.stage stages

type check = Correct | Miss | Extra | Unknown | Unavailable
let check truth j = match truth,terminal j.decision with
  | _,Failed -> Unavailable
  | None,_ -> Unknown
  | Some false,Routine -> Miss
  | Some true,Flagged -> Extra
  | _ -> Correct

let summarize version results =
  let initial = {version;stages=[];results=[];verified=0;missed=0;unnecessary=0;
                 unavailable=0;owner_groups=0} in
  let fold f (stamp,truth,j) =
    let outcome = check truth j in
    {f with results=(stamp,j)::f.results;
            stages=List.fold_left observe f.stages j.path;
            verified=f.verified+Bool.to_int (List.mem outcome [Correct;Miss;Extra]);
            missed=f.missed+Bool.to_int (outcome=Miss);
            unnecessary=f.unnecessary+Bool.to_int (outcome=Extra);
            unavailable=f.unavailable+Bool.to_int (outcome=Unavailable)} in
  let f = List.fold_left fold initial results in
  let groups = results |> List.filter_map (fun (_,_,j) ->
    if terminal j.decision=Flagged then Some (j.decision,j.reason) else None)
    |> List.sort_uniq compare in
  {f with results=List.rev f.results; stages=List.sort compare f.stages;
          owner_groups=List.length groups}

let judges ~vocabulary ~(baseline:_ judge) ~(alternative:_ judge) cases =
  let ( let* ) = Result.bind in
  let freeze c = {reference=c.reviewed;before=c.proposal;after=c.proposal} in
  let* snapshot = topics ~vocabulary ~current:baseline.version ~candidate:alternative.version
    (List.map freeze cases) in
  let ordered = List.sort (fun a b ->
    String.compare a.reviewed.stamp.item_id b.reviewed.stamp.item_id) cases in
  let rec evaluate left right disagreements regressions = function
    | [] ->
        Ok {baseline=summarize baseline.version (List.rev left);
            alternative=summarize alternative.version (List.rev right);
            excluded_cases=snapshot.excluded;known_correct=snapshot.still_passing;
            known_errors=snapshot.still_failing+snapshot.boundary_misses;
            unverified=snapshot.pending+snapshot.abstained+snapshot.no_prediction;
            disagreements;regressions}
    | (_,(_,Excluded))::rest -> evaluate left right disagreements regressions rest
    | (c,(stamp,outcome))::rest ->
        let truth = match outcome with
          | Scored Still_passing -> Some true
          | Scored Still_failing | Boundary_miss -> Some false
          | _ -> None in
        let a = baseline.assess c.evidence c.proposal in
        let b = alternative.assess c.evidence c.proposal in
        if not (valid_judgment a && valid_judgment b) then Error Invalid_snapshot else
        let changed = a.decision<>None && b.decision<>None && a.decision<>b.decision in
        let worse = check truth a=Correct && List.mem (check truth b) [Miss;Extra] in
        evaluate ((stamp,truth,a)::left) ((stamp,truth,b)::right)
          (disagreements+Bool.to_int changed) (regressions+Bool.to_int worse) rest in
  evaluate [] [] 0 0 (List.combine ordered snapshot.outcomes)
