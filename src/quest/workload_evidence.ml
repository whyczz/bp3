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
