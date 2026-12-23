open Sql
open Sqlite3.Data

type selection = { stamp : Store.stamp; available_at : int option }
type wait = Disabled | Insufficient_families | No_fresh_holdout | Retries_exhausted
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

(* Creation order is not attempt order: an older job can resume
   after another report. Never advance a published job on replay. *)
let started t key =
  execute t {|
    UPDATE experiments SET failed=0,attempted=(
      SELECT max(attempted)+1 FROM experiments WHERE name=? AND version=?)
    WHERE snapshot=? AND NOT EXISTS (
      SELECT 1 FROM reports WHERE snapshot=experiments.snapshot)|} (scope t @ [text key])

let freeze ~scheduled t ~cutoff cohort =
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
    let* () = if scheduled && existing<>[] then Ok () else started t key in
    let+ () = if existing<>[] then Ok () else
      let* _ = traverse (claim t key) (families members split.test) in
      let+ _ = members |> List.filter (fun m -> List.mem (item m) (split.train @ split.test))
        |> traverse (fun m ->
          execute t "INSERT INTO experiment_items VALUES(?,?,?,?)"
            [text key;text (item m);text m.family;int (Bool.to_int (List.mem (item m) split.train))]) in
      () in
    {key;epoch;selection;members;split})

let reserve t ~cutoff cohort = freeze ~scheduled:false t ~cutoff cohort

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

type report = {
  snapshot_id : string;
  training_items : int;
  training_families : int;
  test_families : int;
  fixed : Compare.report;
  lookup : Compare.report;
  cost : int option;
}

type candidate = {
  snapshot : snapshot;
  model : Topic_model.t;
  labels : string list;
  guesses : (string * string list Store.prediction) list;
  report : report;
}
let report c = c.report
let guesses c = c.guesses
let same_model a b = a.labels=b.labels && Topic_model.Words.equal (=) a.model b.model

(* The caller owns a consistent read transaction following stamp checks.
   No previews, excluded inputs or unrelated history enter memory. *)
let payload t key =
  let* data = query t {|
    SELECT i.input,r.answer FROM items i JOIN reviews r ON i.id=r.item
    WHERE i.id=? AND r.purpose='local' ORDER BY r.revision DESC LIMIT 1|} [text key] in
  match data with
  | [[|TEXT raw; TEXT answer|]] ->
      let* input = Value.decode Text raw |> Result.map_error database in
      let* topics = Value.decode (List Text) answer |> Result.map_error database in
      if Compare.valid_set t.labels topics then Ok (input,topics) else Error Invalid_selection
  | _ -> Error Stale_evidence

let load t s ids =
  transaction_with ~error:database ~read_only:true t.db (fun () ->
    let* consumed = check t s in
    if not consumed then Error Invalid_selection else
    traverse (fun key -> let+ pair = payload t key in key,pair) ids)

let benchmark labels s examples model tests =
  let open Topic_model in
  let predict_one (key,(input,answer)) =
    let words = tokens input in
    key,(answer,fixed labels words,lookup examples words,predict labels model words) in
  let results = List.map predict_one tests in
  let paired current baseline =
    let row m : Compare.frozen =
      let stamp = m.selected.stamp and boundary = item m in
      let proposal topics = Some {Compare.boundary;topics} in
      match List.assoc_opt boundary results with
      | Some (answer,rule,prior,guess) ->
          {reference={stamp;boundary;permitted=true;answer=Some answer};
           before=proposal (baseline rule prior);after=proposal guess}
      | None ->
          let permitted = List.mem boundary s.split.pending in
          {reference={stamp;boundary;permitted;answer=None};before=None;after=None} in
    Compare.topics ~vocabulary:labels ~current ~candidate:version (List.map row s.members)
    |> Result.map_error (fun _ -> Invalid_selection) in
  let* fixed = paired rule (fun rule _ -> rule) in
  let+ lookup = paired nearest (fun _ prior -> prior) in
  let count ids = List.length (families s.members ids) in
  let report = {snapshot_id=s.key;training_items=List.length examples;
                training_families=count s.split.train;test_families=count s.split.test;
                fixed;lookup;cost=None} in
  let guesses = List.map (fun (key,(_,_,_,guess)) -> key,guess) results in
  {snapshot=s;model;labels;guesses;report}

(* Commit the train-only parameters before opening the answer set. A
   restart can repeat pure scoring but does not refit a completed model. *)
let trained t s examples =
  let* cached = transaction_with ~error:database ~read_only:true t.db (fun () ->
    let* _ = check t s in
    query t {|
      SELECT coalesce(r.parameters,e.checkpoint) FROM experiments e
      LEFT JOIN reports r USING(snapshot) WHERE e.snapshot=?|} [text s.key]) in
  match cached with
  | [[|TEXT ""|]] -> Error Stale_evidence
  | [[|TEXT raw|]] -> Topic_model.decode t.labels raw |> Result.map_error database
  | [[|NULL|]] ->
      let model = Topic_model.fit t.labels examples in
      let parameters = Topic_model.encode model in
      let+ () = transaction t.db (fun () ->
        let* _ = check t s in
        execute t {|
          UPDATE experiments SET checkpoint=? WHERE snapshot=? AND checkpoint IS NULL
          AND NOT EXISTS (SELECT 1 FROM reports WHERE snapshot=experiments.snapshot)|}
          [text parameters;text s.key]) in
      model
  | _ -> Error (Database Storage)

let fit t s =
  let* () = consume t s in
  let* train = load t s s.split.train in
  let examples = List.map (fun (_,(input,answer)) -> Topic_model.tokens input,answer) train in
  let* model = trained t s examples in
  let* tests = load t s s.split.test in
  benchmark t.labels s examples model tests

let summary r =
  let counts (p:Compare.report) =
    `List [`String p.current;`Int p.total;`Int p.excluded;`Int p.pending;`Int p.abstained;
           `Int p.improved;`Int p.regressed;`Int p.still_passing;`Int p.still_failing] in
  Yojson.Safe.to_string (`List [`Int r.training_items;`Int r.training_families;
    `Int r.test_families;counts r.fixed;counts r.lookup;`Null])

let publish t c =
  let parameters = Topic_model.encode c.model and totals = summary c.report in
  let s = c.snapshot in
  transaction t.db (fun () ->
    let* consumed = check t s in
    if not consumed || c.labels<>t.labels then Error Invalid_selection else
    let args = List.map text [s.key;Topic_model.version;parameters;totals] in
    let* prior = query t "SELECT snapshot,algorithm,parameters,summary FROM reports WHERE snapshot=?"
        [text s.key] in
    match prior with
    | [] -> execute t "INSERT INTO reports(snapshot,algorithm,parameters,summary) VALUES(?,?,?,?)" args
    | [row] when Array.to_list row=args -> Ok ()
    | _ -> Error Invalid_selection)

type decision = Declined | Owner_selected of string

let promote t s decision =
  if decision<>Owner_selected s.key then Error Invalid_selection else
  transaction t.db (fun () ->
    let* consumed = check t s in
    let* stored = query t "SELECT algorithm FROM reports WHERE snapshot=?" [text s.key] in
    if not consumed || stored<>[[|text Topic_model.version|]] then Error Invalid_selection else
    execute t {|
      INSERT INTO live_topics VALUES(?,?,?)
      ON CONFLICT(name,version) DO UPDATE SET snapshot=excluded.snapshot|}
      (scope t @ [text s.key]))

(* Reconstruct only the immutable stamp request. Compare the entire
   manifest, including origin and boundary, with the current projection. *)
let decode_manifest raw =
  let open Json_decode in
  let at i decoder = function
    | `List fields -> (match List.nth_opt fields i with
        | Some v -> decoder v | None -> Error ["missing manifest field"])
    | _ -> Error ["expected manifest row"] in
  let number field = int ~field |> with_check (fun n -> n>=0) (fun _ -> field) in
  let optional field = function
    | `Null -> Ok None | x -> Result.map Option.some (number field x) in
  let row _ =
    let+ () = (function `List xs when List.length xs=10 -> Ok () | _ -> Error ["row size"])
    and+ item_id = at 0 (non_empty_string ~field:"item")
    and+ evidence = at 1 (number "evidence")
    and+ revision = at 2 (number "review")
    and+ run_id = at 3 (optional "run")
    and+ _ = at 4 (non_empty_string ~field:"family")
    and+ _ = at 5 (optional "origin")
    and+ _ = at 6 (number "position")
    and+ _ = at 7 (number "boundary")
    and+ available_at = at 8 (optional "available")
    and+ _ = at 9 (bool ~field:"granted") in
    {stamp={Store.item_id;evidence;revision;run_id};available_at} in
  let decode =
    let+ () = (function `List [`String "local:chronological-topics-v1";_;_] -> Ok ()
                       | _ -> Error ["manifest version"])
    and+ cutoff = at 1 (number "cutoff")
    and+ cohort = at 2 (list_items ~field:"members" row
      |> with_check (fun xs -> xs<>[] && List.length xs<=256) (fun _ -> "cohort size")) in
    cutoff,cohort in
  run_string decode raw |> Result.map_error (fun _ -> Database Storage)

let restore t key =
  let* job = query t {|
    SELECT epoch,selection FROM experiments WHERE name=? AND version=? AND snapshot=?|}
    (scope t @ [text key]) in
  let* active = authority t in
  match job with
  | [[|INT epoch;TEXT selection|]] ->
      let epoch = Int64.to_int epoch in
      if active<>Some epoch then Error Revoked_authority else
      let* cutoff,cohort = decode_manifest selection in
      let* members = traverse (inspect t) cohort in
      if selection<>manifest cutoff members then Error Stale_evidence
      else Ok {key;epoch;selection;members;split=partition cutoff members}
  | _ -> Error Invalid_selection

let current t key =
  match restore t key with
  | Ok _ -> Ok true
  | Error (Stale_evidence | Revoked_authority) -> Ok false
  | Error _ as e -> e

type counts = {
  baseline : string; total : int; excluded : int; pending : int; abstained : int;
  improved : int; regressed : int; still_passing : int; still_failing : int;
}
type result_summary = {
  key : string; algorithm : string; trained : int; earlier : int; later : int;
  comparisons : counts list; measured_cost : int option;
}
type execution = Idle | Waiting_for_evidence | Running of string | Failed of string
type freshness = Absent | Stale of result_summary | Ready of result_summary
type facts = { enabled : bool; execution : execution; latest : freshness }

let read_summary key algorithm raw =
  let counts = function
    | `List [`String baseline;`Int total;`Int excluded;`Int pending;`Int abstained;
             `Int improved;`Int regressed;`Int still_passing;`Int still_failing] ->
        Ok {baseline;total;excluded;pending;abstained;improved;regressed;still_passing;still_failing}
    | _ -> Error (Database Storage) in
  match Yojson.Safe.from_string raw with
  | `List [`Int trained;`Int earlier;`Int later;fixed;lookup;`Null] ->
      let+ comparisons = traverse counts [fixed;lookup] in
      {key;algorithm;trained;earlier;later;comparisons;measured_cost=None}
  | _ | exception Yojson.Json_error _ -> Error (Database Storage)

let failed t (s:snapshot) =
  transaction t.db (fun () ->
    let* _ = check t s in
    execute t {|
      UPDATE experiments SET failed=1 WHERE snapshot=?
      AND NOT EXISTS (SELECT 1 FROM reports WHERE snapshot=experiments.snapshot)|} [text s.key])

let execution t enabled =
  let* jobs = query t {|
    SELECT e.snapshot,e.failed,r.snapshot FROM experiments e LEFT JOIN reports r USING(snapshot)
    WHERE e.name=? AND e.version=? ORDER BY e.attempted DESC LIMIT 1|} (scope t) in
  match jobs with
  | [] -> Ok (None,if enabled then Waiting_for_evidence else Idle)
  | [[|TEXT key;INT failed;NULL|]] ->
      let+ valid = current t key in
      let state = if failed=1L then Failed key else if valid then Running key
        else if enabled then Waiting_for_evidence else Idle in
      Some key,state
  | [[|TEXT key;_;TEXT _|]] -> Ok (Some key,Idle)
  | _ -> Error (Database Storage)

let latest t newest =
  let* reports = query t {|
    SELECT r.snapshot,r.algorithm,r.summary FROM reports r JOIN experiments e USING(snapshot)
    WHERE e.name=? AND e.version=? ORDER BY e.attempted DESC LIMIT 1|} (scope t) in
  match reports with
  | [] -> Ok Absent
  | [[|TEXT key;TEXT algorithm;TEXT raw|]] ->
      let* result = read_summary key algorithm raw in
      let+ valid = current t key in
      if valid && newest=Some key then Ready result else Stale result
  | _ -> Error (Database Storage)

let status t =
  transaction_with ~error:database ~read_only:true t.db (fun () ->
    let* active = authority t in
    let enabled = Option.is_some active in
    let* newest,execution = execution t enabled in
    let+ latest = latest t newest in
    {enabled;execution;latest})

let allow_fixed t ~allowed =
  transaction t.db (fun () ->
    if allowed then execute t "INSERT OR REPLACE INTO fixed_rules VALUES(?,?,?)"
      (scope t @ [text Topic_model.rule])
    else execute t "DELETE FROM fixed_rules WHERE name=? AND version=?" (scope t))

let fallback t words =
  let+ rules = query t "SELECT rule FROM fixed_rules WHERE name=? AND version=?" (scope t) in
  if rules=[[|text Topic_model.rule|]] then Topic_model.fixed t.labels words else Store.Abstain

let predict t input =
  let words = Topic_model.tokens input in
  transaction_with ~error:database ~read_only:true t.db (fun () ->
    let* live = query t "SELECT snapshot FROM live_topics WHERE name=? AND version=?" (scope t) in
    match live with
    | [] -> fallback t words
    | [[|TEXT key|]] ->
        let* valid = current t key in
        if not valid then fallback t words else
        let* data = query t "SELECT parameters FROM reports WHERE snapshot=? AND algorithm=?"
            [text key;text Topic_model.version] in
        (match data with
         | [[|TEXT raw|]] when raw<>"" ->
             let+ model = Topic_model.decode t.labels raw |> Result.map_error database in
             Topic_model.predict t.labels model words
         | _ -> fallback t words)
    | _ -> Error (Database Storage))

type progress = Published of string | Unchanged of string | In_progress of string | Interrupted_job of string
type delivery = Acknowledged | Already_delivered | Retry | Suppressed

type work = Skip of progress | Exhausted | Compute of snapshot

let acquire t key ~retry =
  transaction t.db (fun () ->
    let* s = restore t key in
    let* state = query t {|
      SELECT e.attempts,e.failed,r.snapshot FROM experiments e LEFT JOIN reports r USING(snapshot)
      WHERE e.snapshot=?|} [text key] in
    match state with
    | [[|_;_;TEXT _|]] -> Ok (Skip (Unchanged key))
    | [[|INT n;INT failed;NULL|]] when n>0L && not retry ->
        Ok (Skip (if failed=1L then Interrupted_job key else In_progress key))
    | [[|INT n;_;NULL|]] when n>=3L ->
        let+ () = execute t "UPDATE experiments SET failed=1 WHERE snapshot=?" [text key] in
        Exhausted
    | [[|INT _;_;NULL|]] ->
        let* () = started t key in
        let+ () = execute t "UPDATE experiments SET attempts=attempts+1 WHERE snapshot=?" [text key] in
        Compute s
    | _ -> Error (Database Storage))

let run t key ~retry =
  let* work = acquire t key ~retry in
  match work with
  | Skip progress -> Ok progress
  | Exhausted -> Error (Wait Retries_exhausted)
  | Compute s ->
      match Result.bind (fit t s) (publish t) with
      | Ok () -> Ok (Published key)
      | Error reason ->
          let* () = failed t s in
          Error reason

let after_review t ~cutoff cohort =
  let* s = freeze ~scheduled:true t ~cutoff cohort in
  run t s.key ~retry:false

let resume t key = run t key ~retry:true

(* Snapshot identity is the notification identity. Default delivered=0 is
   part of the report insert. Never hold the writer lock over host code. *)
let dispatch t key ~sink =
  let* pending = transaction_with ~error:database ~read_only:true t.db (fun () ->
    let* active = authority t in
    let* newest,_ = execution t (Option.is_some active) in
    let* result = latest t newest in
    match result with
    | Ready r when r.key=key ->
        let* receipt = query t "SELECT delivered FROM reports WHERE snapshot=?" [text key] in
        (match receipt with
         | [[|INT 0L|]] -> Ok (Either.Right r)
         | [[|INT 1L|]] -> Ok (Either.Left Already_delivered)
         | _ -> Error (Database Storage))
    | _ -> Ok (Either.Left Suppressed)) in
  match pending with
  | Either.Left state -> Ok state
  | Either.Right r ->
      if not (sink r) then Ok Retry else
      transaction t.db (fun () ->
        let* valid = current t key in
        if not valid then Ok Suppressed else
        let+ () = execute t "UPDATE reports SET delivered=1 WHERE snapshot=?" [text key] in
        Acknowledged)
