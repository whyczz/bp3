(* Decode the header first. The caller must match each identity before
   interpreting its children, especially the numeric tokens. *)
open Json_decode

type envelope = {
  binding : string; revision : string; baseline : string; series : Yojson.Safe.t list;
}
type series = {
  key : Workload.key; definition_digest : string; unit : string; pairs : Yojson.Safe.t list;
}
type value = Count of int | Measure of float
type side = {
  fixture : string; environment : string; phase : Blueprint.phase; operation : string;
  concurrency : int; offered : (string * int) list; value : value;
}
type pair = { index : int; baseline : side; candidate : side }

let identity name =
  field name (string ~field:name)
  |> with_check (fun s -> String.trim s <> "") (fun _ -> name ^ " must not be blank")

let commit name =
  identity name |> with_check (fun s ->
    (String.length s = 40 || String.length s = 64) &&
    String.for_all (function '0'..'9' | 'a'..'f' -> true | _ -> false) s)
    (fun _ -> name ^ " must be a full commit ID")

let raw_list name = field name (list_items ~field:name (fun _ -> value))

let decode =
  run_string (strict_object ~scope:"envelope" ~allowed:["binding";"revision";"baseline";"series"]
    (let+ binding = identity "binding" and+ revision = commit "revision"
     and+ baseline = commit "baseline" and+ series = raw_list "series" in
     {binding; revision; baseline; series}))

let series_key : Workload.key t =
  let+ quest = identity "quest" and+ component = identity "component"
  and+ check = identity "check" in quest,component,check

let decode_series : series t =
  strict_object ~scope:"series"
    ~allowed:["quest";"component";"check";"definition_digest";"unit";"pairs"]
    (let+ key = series_key and+ definition_digest = identity "definition_digest"
     and+ unit = identity "unit" and+ pairs = raw_list "pairs" in
     {key; definition_digest; unit; pairs})

let decode_value (metric : Blueprint.metric) =
  match Blueprint.raw_unit metric.name with
  | "count" | "bytes" -> map (fun n -> Count n) (Blueprint.bounded "value" 0 9007199254740991)
  | _ ->
      (* The raw observation has the same numeric domain as an absolute budget. *)
      map (fun f -> Measure f) (Blueprint.budget {metric with comparison=Absolute} "value")

let decode_offered i =
  strict_object ~scope:(Printf.sprintf "offered[%d]" i) ~allowed:["operation";"count"]
    (let+ operation = identity "operation" and+ count = Blueprint.bounded "count" 0 2147483647 in
     operation,count)
  |> map_error (Printf.sprintf "offered[%d]: %s" i)

let decode_side metric name =
  let open Blueprint in
  field name (strict_object ~scope:name
    ~allowed:["fixture";"environment";"phase";"operation";"concurrency";"offered";"value"]
    (let+ fixture = identity "fixture" and+ environment = identity "environment"
     and+ phase = enum "phase" ["cold",Cold; "warm",Warm; "mixed",Mixed;
                                 "saturation",Saturation; "recovery",Recovery]
     and+ operation = identity "operation" and+ concurrency = bounded "concurrency" 1 2147483647
     and+ offered = field "offered" (list_items ~field:"offered" decode_offered)
     and+ value = decode_value metric in
     {fixture; environment; phase; operation; concurrency; offered; value}))
  |> map_error (fun e -> name ^ ": " ^ e)

let pair_index : int t = field "index" (int ~field:"index")

let decode_pair metric =
  strict_object ~scope:"pair" ~allowed:["index";"baseline";"candidate"]
    (let+ index = pair_index and+ baseline = decode_side metric "baseline"
     and+ candidate = decode_side metric "candidate" in
     {index; baseline; candidate})

(* ---------- Attempt and scope ---------- *)

type expected = { binding : string; revision : string; baseline : string option }
type reason = Commit_mismatch | Invalid of string
type defect = { path : string; reason : reason }
type matched = { obligation : Workload.obligation; observations : (string * pair) list }
type submission = { checks : matched list; invalid_proof : defect list }

let not_applicable s = s.checks = [] && s.invalid_proof = []
let missing m = List.length m.observations < m.obligation.definition.repeats
let invalid path msg = {path; reason=Invalid msg}
let diagnostics path = List.map (invalid path)

(* Group by identity before decoding bodies. Even a malformed duplicate
   disqualifies its otherwise valid twin. Paths always refer to input order. *)
let unambiguous fields identity = function
  | `Assoc entries as raw ->
      let keys = List.filter (fun (k,_) -> List.mem k fields) entries in
      Result.bind (check_no_dup_keys ~scope:"identity" (`Assoc keys)) (fun () -> identity raw)
  | raw -> identity raw

let unique_items prefix identity items =
  let entries, bad = items
    |> List.mapi (fun i raw ->
         let path = Printf.sprintf "%s[%d]" prefix i in
         match identity raw with
         | Ok key -> Ok (key,(path,raw))
         | Error es -> Error (diagnostics path es))
    |> List.partition_map (function Ok x -> Either.Left x | Error es -> Either.Right es) in
  let rec group acc errors = function
    | [] -> List.rev acc, errors
    | (key,item) :: rest ->
        let rec same copies = function
          | (k,x) :: xs when k = key -> same (x::copies) xs
          | xs -> copies,xs in
        match same [] rest with
        | [],xs -> group ((key,item)::acc) errors xs
        | copies,xs ->
            let mark errors (path,_) = invalid path "duplicate identity" :: errors in
            group acc (List.fold_left mark errors (item::copies)) xs in
  group [] (List.concat bad) (List.sort (fun (k,_) (l,_) -> compare k l) entries)

(* The verified mix totals 100 and yields whole counts. Exact sorted list
   equality also bounds the total by volume and rules out extra operations,
   including duplicates with zero count, without summing untrusted inputs. *)
let profile_errors (w : Blueprint.workload) name (s : side) =
  let offered = List.map (fun (operation,weight) ->
    operation,Int64.(to_int (div (mul (of_int w.load.volume) (of_int weight)) 100L)))
    w.load.mix in
  [ "fixture",s.fixture = w.fixture; "environment",s.environment = w.environment;
    "phase",s.phase = w.phase; "operation",s.operation = w.operation;
    "concurrency",s.concurrency = w.load.concurrency;
    "offered",List.sort compare s.offered = offered ]
  |> List.filter_map (fun (field,matches) ->
       if matches then None else Some (name ^ "." ^ field ^ " mismatch"))

let comparable_pair (d : Blueprint.check) raw =
  Result.bind (decode_pair d.metric raw) (fun p ->
    match profile_errors d.workload "baseline" p.baseline @
          profile_errors d.workload "candidate" p.candidate with
    | [] -> Ok p
    | es -> Error es)

let match_pairs (d : Blueprint.check) path pairs =
  let entries, errors = unique_items (path ^ ".pairs") (unambiguous ["index"] pair_index) pairs in
  List.fold_left (fun (good,errors) (i,(path,raw)) ->
    if i < 1 || i > d.repeats then good,invalid path "index outside repeats" :: errors
    else match comparable_pair d raw with
      | Error es -> good,diagnostics path es @ errors
      | Ok p -> (path,p)::good,errors) ([],errors) entries
  |> fun (good,errors) -> List.rev good,errors

let match_series (o : Workload.obligation) (path,raw) =
  match decode_series raw with
  | Error es -> [],diagnostics path es
  | Ok s when s.definition_digest <> o.definition_digest ->
      [],[invalid path "definition_digest mismatch"]
  | Ok s when s.unit <> Blueprint.raw_unit o.definition.metric.name ->
      [],[invalid path "raw unit mismatch"]
  | Ok s -> match_pairs o.definition path s.pairs

let bound_series (expected : expected) = function
  | None -> [],[]
  | Some raw ->
      match decode raw with
      | Error es -> [],diagnostics "envelope" es
      | Ok env ->
          let defects = List.filter_map Fun.id [
            (if expected.binding = env.binding then None else Some (invalid "binding" "wrong attempt"));
            (if expected.revision = env.revision then None
             else Some {path="revision"; reason=Commit_mismatch});
            (if expected.baseline = Some env.baseline then None
             else Some (invalid "baseline" "not the approved reference"))] in
          if defects = [] then env.series,[] else [],defects

let match_attempt ~expected ~(required : Workload.obligation list) raw =
  let series,outer = bound_series expected raw in
  let entries,bad = unique_items "series"
    (unambiguous ["quest";"component";"check"] series_key) series in
  let unexpected = entries |> List.filter_map (fun (key,(path,_)) ->
    if List.exists (fun (o : Workload.obligation) -> o.key = key) required then None
    else Some (invalid path "unexpected series")) in
  let checks,errors = required |> List.map (fun (obligation : Workload.obligation) ->
    let observations,errors = match List.assoc_opt obligation.key entries with
      | None -> [],[]
      | Some item -> match_series obligation item in
    {obligation;observations},errors) |> List.split in
  {checks; invalid_proof=outer @ bad @ unexpected @ List.concat errors}

(* ---------- Per-repeat comparison ---------- *)

type comparison = { compared : value; breached : bool }

let as_float = function Count n -> float_of_int n | Measure n -> n

let valid_value (metric : Blueprint.metric) v =
  match Blueprint.raw_unit metric.name,v with
  | ("count" | "bytes"), Count n -> n >= 0 && n <= 9007199254740991
  | ("count" | "bytes"), Measure _ | _, Count _ -> false
  | _, Measure f -> Float.is_finite f && f >= 0.

let compare_pair (d : Blueprint.check) (p : pair) =
  let open Syntax.Result_syntax in
  let a = p.baseline.value and b = p.candidate.value in
  let* compared =
    if not (valid_value d.metric a && valid_value d.metric b) then
      Error ["invalid raw measure"]
    else match d.metric.comparison with
      | Absolute -> Ok b
      | Amplification ->
          let base = as_float a and candidate = as_float b in
          if base = 0. then Error ["zero amplification baseline"]
          else
            let ratio = candidate /. base in
            if not (Float.is_finite ratio) || (candidate > 0. && ratio = 0.) then
              Error ["amplification outside numeric range"]
            else Ok (Measure ratio) in
  let order = match compared with
    | Count n -> Int.compare n (int_of_float d.limit)
    | Measure f -> Float.compare f d.limit in
  let breached = match d.direction with At_most -> order > 0 | At_least -> order < 0 in
  Ok {compared;breached}

(* ---------- Complete report, not a grade ---------- *)

type status = Passing | Missing | Noisy | Failing
type sample = { repeat : int; baseline : value; candidate : value; compared : value }
type check_result = {
  key : Workload.key; samples : sample list; breaches : int list;
  spread : float option; variance : float option; reasons : status list;
}
type report = { results : check_result list; invalid_proof : defect list }

let satisfied r =
  r.invalid_proof = [] && List.for_all (fun c -> c.reasons = [Passing]) r.results

(* Center before computing the mean: adjacent large integer counts can
   have a half-integral mean that binary64 cannot represent unshifted. *)
let dispersion samples =
  match samples with
  | [] -> None,None
  | first::_ ->
      let origin = as_float first.compared in
      let values = List.map (fun s -> as_float s.compared) samples in
      let low,high = List.fold_left (fun (lo,hi) x -> min lo x,max hi x) (origin,origin) values in
      let offsets = List.map (fun x -> x -. origin) values in
      let n = float_of_int (List.length offsets) in
      let mean = List.fold_left (+.) 0. offsets /. n in
      let variance = List.fold_left (fun sum x ->
        let delta = x -. mean in sum +. delta *. delta) 0. offsets /. n in
      Some (high -. low), (if Float.is_finite variance then Some variance else None)

let evaluate_check m =
  let d = m.obligation.definition in
  let collect (samples,breaches,errors) (path,(p : pair)) =
    match compare_pair d p with
    | Error es -> samples,breaches,diagnostics path es @ errors
    | Ok {compared;breached} ->
        let sample = {repeat=p.index;baseline=p.baseline.value;
                      candidate=p.candidate.value;compared} in
        sample::samples,(if breached then p.index::breaches else breaches),errors in
  let samples,breaches,errors = List.fold_left collect ([],[],[]) m.observations in
  let samples = List.rev samples and breaches = List.rev breaches in
  let spread,variance = dispersion samples in
  let invalid_stats = samples <> [] && variance = None in
  let errors =
    if invalid_stats then
      let q,c,id = m.obligation.key in
      invalid (String.concat "/" [q;c;id]) "nonfinite variance" :: errors
    else errors in
  let reasons = [
    Missing,List.length samples < d.repeats;
    Noisy,Option.fold ~none:false ~some:(fun s -> s > d.max_spread) spread;
    Failing,breaches <> []]
    |> List.filter_map (fun (status,applies) -> if applies then Some status else None) in
  let reasons = if reasons = [] && not invalid_stats then [Passing] else reasons in
  {key=m.obligation.key;samples;breaches;spread;variance;reasons},errors

let evaluate ~approved ~expected raw =
  let open Syntax.Result_syntax in
  let+ required = Workload.required ~approved in
  let submission = match_attempt ~expected ~required raw in
  let results,errors = List.map evaluate_check submission.checks |> List.split in
  {results;invalid_proof=submission.invalid_proof @ List.concat errors}
