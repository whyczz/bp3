open Sql
open Sqlite3.Data

type selection = { stamp : Store.stamp; available_at : int option }
type wait = Disabled | Insufficient_families | No_fresh_holdout
type error = Wait of wait | Stale_evidence | Revoked_authority | Invalid_selection
           | Database of Store.error
type split = {
  train : string list;
  test : string list;
  excluded : string list;
  pending : string list;
}

type member = {
  selected : selection;
  family : string;
  original : int option;
  position : int;
  boundary : int;
  granted : bool;
}
type snapshot = {
  key : string;
  epoch : int;
  selection : string;
  members : member list;
  split : split;
}

let id s = s.key
let split s = s.split
let scope t = [text t.name; int t.version]
let database e = Database (e : Store.error)
let transaction db f = transaction_with ~error:database db f
let query t sql args = rows t.db sql args |> Result.map_error database
let execute t sql args = write t.db sql args |> Result.map_error database

let authorize t ~enabled =
  transaction t.db (fun () ->
    execute t {|
      INSERT INTO learning VALUES(?,?,1,?)
      ON CONFLICT(name,version) DO UPDATE SET epoch=epoch+1,enabled=excluded.enabled
      WHERE enabled<>excluded.enabled|} (scope t @ [int (Bool.to_int enabled)]))

let authority t =
  let* state = query t "SELECT epoch FROM learning WHERE name=? AND version=? AND enabled=1"
      (scope t) in
  match state with
  | [] -> Ok None
  | [[|INT epoch|]] -> Ok (Some (Int64.to_int epoch))
  | _ -> Error (Database Storage)

(* No input, answer or preview columns. A new run never inherits a grant. *)
let inspect t selected =
  let s = selected.stamp in
  let* data = query t {|
    SELECT e.family,e.position,i.boundary,
      (SELECT min(position) FROM events o WHERE o.name=e.name AND o.version=e.version
        AND o.family=e.family AND o.source_version=1),
      i.evidence,coalesce(r.revision,0),(SELECT max(id) FROM runs WHERE item=i.id),
      r.purpose,r.run_id
    FROM current_items i JOIN events e ON e.id=i.event_id
    LEFT JOIN reviews r ON r.item=i.id AND r.revision=(
      SELECT max(revision) FROM reviews WHERE item=i.id)
    WHERE e.name=? AND e.version=? AND i.id=?|} (scope t @ [text s.item_id]) in
  match data with
  | [[|TEXT family; INT pos; INT boundary; origin; evidence; revision; run; purpose; approved|]]
      when evidence=int s.evidence && revision=int s.revision &&
           run=Option.fold ~none:NULL ~some:int s.run_id ->
      let original = match origin with INT n when n<=pos -> Some (Int64.to_int n) | _ -> None in
      let position = Int64.to_int pos in
      if Option.fold ~none:false ~some:(fun at -> at < position) selected.available_at
      then Error Invalid_selection
      else Ok {selected;family;original;position;boundary=Int64.to_int boundary;
               granted=purpose=text "local" && approved=run}
  | _ -> Error Stale_evidence

let item m = m.selected.stamp.item_id

let partition cutoff members =
  let add m r =
    let key = item m in
    let exclude () = {r with excluded=key::r.excluded} in
    match m.original,m.selected.available_at with
    | Some start,Some at when start <= cutoff && at <= cutoff && m.granted ->
        {r with train=key::r.train}
    | Some start,Some _ when start > cutoff ->
        if m.granted then {r with test=key::r.test}
        else if m.selected.stamp.revision=0 then {r with pending=key::r.pending}
        else exclude ()
    | _ -> exclude ()
  in
  List.fold_right add members {train=[];test=[];excluded=[];pending=[]}

(* The random receipt is unique within this verified profile. Equality
   across attempts uses the complete canonical manifest, not a short hash. *)
let manifest cutoff members =
  let number = function Some n -> `Int n | None -> `Null in
  let row m =
    let s = m.selected.stamp in
    `List [`String s.item_id;`Int s.evidence;`Int s.revision;number s.run_id;
           `String m.family;number m.original;`Int m.position;`Int m.boundary;
           number m.selected.available_at;`Bool m.granted] in
  Yojson.Safe.to_string (`List [`String "local:chronological-topics-v1";`Int cutoff;
                              `List (List.map row members)])

let families members ids =
  List.filter_map (fun m -> if List.mem (item m) ids then Some m.family else None) members
  |> List.sort_uniq String.compare

let claim t key family =
  let* trained = query t {|
    SELECT 1 FROM experiment_items i JOIN experiments e USING(snapshot)
    WHERE e.name=? AND i.family=? AND i.training=1 LIMIT 1|} [text t.name;text family] in
  if trained<>[] then Error (Wait No_fresh_holdout) else
  match execute t "INSERT INTO holdouts VALUES(?,?,?)" [text t.name;text family;text key] with
  | Error (Database Conflict) -> Error (Wait No_fresh_holdout)
  | result -> result

let reserve t ~cutoff cohort =
  if cutoff < 0 || List.length cohort > 256 then Error Invalid_selection else
  transaction t.db (fun () ->
    let* active = authority t in
    let* epoch = match active with None -> Error (Wait Disabled) | Some e -> Ok e in
    let unique = List.sort_uniq Stdlib.compare cohort in
    let ids = List.map (fun row -> row.stamp.item_id) unique in
    if List.length (List.sort_uniq String.compare ids) <> List.length ids
    then Error Invalid_selection else
    let* members = traverse (inspect t) unique in
    let split = partition cutoff members in
    if split.train=[] || split.test=[] then Error (Wait Insufficient_families) else
    let selection = manifest cutoff members in
    let args = scope t @ [int epoch;text selection] in
    let* existing = query t {|
      SELECT snapshot FROM experiments WHERE name=? AND version=? AND epoch=? AND selection=?|}
      args in
    let* key = match existing with
      | [[|TEXT key|]] -> Ok key
      | [] ->
          let* () = execute t {|
            INSERT INTO experiments(name,version,epoch,selection) VALUES(?,?,?,?)|} args in
          let* row = query t "SELECT snapshot FROM experiments WHERE rowid=last_insert_rowid()" [] in
          (match row with [[|TEXT key|]] -> Ok key | _ -> Error (Database Storage))
      | _ -> Error (Database Storage) in
    let* _ = traverse (fun family ->
      let* prior = query t "SELECT 1 FROM holdouts WHERE name=? AND family=?"
          [text t.name;text family] in
      if prior=[] then Ok () else Error (Wait No_fresh_holdout))
      (families members split.train) in
    let+ () = if existing<>[] then Ok () else
      let* _ = traverse (claim t key) (families members split.test) in
      let+ _ = members |> List.filter (fun m -> List.mem (item m) (split.train @ split.test))
        |> traverse (fun m ->
          execute t "INSERT INTO experiment_items VALUES(?,?,?,?)"
            [text key;text (item m);text m.family;int (Bool.to_int (List.mem (item m) split.train))]) in
      () in
    {key;epoch;selection;members;split})

let check t s =
  let* active = authority t in
  if active <> Some s.epoch then Error Revoked_authority else
  let* job = query t {|
    SELECT consumed FROM experiments
    WHERE name=? AND version=? AND epoch=? AND selection=? AND snapshot=?|}
    (scope t @ [int s.epoch;text s.selection;text s.key]) in
  match job with
  | [[|INT consumed|]] ->
      let* current = traverse (fun m -> inspect t m.selected) s.members in
      if current=s.members then Ok (consumed=1L) else Error Stale_evidence
  | _ -> Error Invalid_selection

let consume t s =
  transaction t.db (fun () ->
    let* consumed = check t s in
    if consumed then Ok () else
    execute t "UPDATE experiments SET consumed=1 WHERE snapshot=?" [text s.key])

let reservations t =
  let* pending = query t {|
    SELECT snapshot FROM experiments WHERE name=? AND version=? AND consumed=0 ORDER BY rowid|}
    (scope t) in
  traverse (function [|TEXT key|] -> Ok key | _ -> Error (Database Storage)) pending

let cancel t key =
  transaction t.db (fun () ->
    execute t {|
      DELETE FROM experiments WHERE name=? AND version=? AND snapshot=? AND consumed=0|}
      (scope t @ [text key]))
