(* Exact-byte SHA-256 (FIPS 180-4, sections 4–6). No text normalization. *)
let sha256 bytes =
  let open Int32 in
  let rotate x n = logor (shift_right_logical x n) (shift_left x (32 - n)) in
  let xor3 x y z = logxor x (logxor y z) in
  let big0 x = xor3 (rotate x 2) (rotate x 13) (rotate x 22) in
  let big1 x = xor3 (rotate x 6) (rotate x 11) (rotate x 25) in
  let small0 x = xor3 (rotate x 7) (rotate x 18) (shift_right_logical x 3) in
  let small1 x = xor3 (rotate x 17) (rotate x 19) (shift_right_logical x 10) in
  let choose x y z = logxor (logand x y) (logand (lognot x) z) in
  let majority x y z = xor3 (logand x y) (logand x z) (logand y z) in
  let ( +! ) = add in
  let k = [|
    0x428a2f98l; 0x71374491l; 0xb5c0fbcfl; 0xe9b5dba5l;
    0x3956c25bl; 0x59f111f1l; 0x923f82a4l; 0xab1c5ed5l;
    0xd807aa98l; 0x12835b01l; 0x243185bel; 0x550c7dc3l;
    0x72be5d74l; 0x80deb1fel; 0x9bdc06a7l; 0xc19bf174l;
    0xe49b69c1l; 0xefbe4786l; 0x0fc19dc6l; 0x240ca1ccl;
    0x2de92c6fl; 0x4a7484aal; 0x5cb0a9dcl; 0x76f988dal;
    0x983e5152l; 0xa831c66dl; 0xb00327c8l; 0xbf597fc7l;
    0xc6e00bf3l; 0xd5a79147l; 0x06ca6351l; 0x14292967l;
    0x27b70a85l; 0x2e1b2138l; 0x4d2c6dfcl; 0x53380d13l;
    0x650a7354l; 0x766a0abbl; 0x81c2c92el; 0x92722c85l;
    0xa2bfe8a1l; 0xa81a664bl; 0xc24b8b70l; 0xc76c51a3l;
    0xd192e819l; 0xd6990624l; 0xf40e3585l; 0x106aa070l;
    0x19a4c116l; 0x1e376c08l; 0x2748774cl; 0x34b0bcb5l;
    0x391c0cb3l; 0x4ed8aa4al; 0x5b9cca4fl; 0x682e6ff3l;
    0x748f82eel; 0x78a5636fl; 0x84c87814l; 0x8cc70208l;
    0x90befffal; 0xa4506cebl; 0xbef9a3f7l; 0xc67178f2l |] in
  let state = [| 0x6a09e667l; 0xbb67ae85l; 0x3c6ef372l; 0xa54ff53al;
                 0x510e527fl; 0x9b05688cl; 0x1f83d9abl; 0x5be0cd19l |] in
  let len = String.length bytes in
  let size = (len + 9 + 63) / 64 * 64 in
  let padded = Bytes.make size '\000' in
  Bytes.blit_string bytes 0 padded 0 len;
  Bytes.set padded len '\x80';
  Bytes.set_int64_be padded (size - 8) (Int64.shift_left (Int64.of_int len) 3);
  let w = Array.make 64 0l in
  let rec round i a b c d e f g h =
    if i = 64 then
      Array.iteri (fun j x -> state.(j) <- state.(j) +! x) [|a;b;c;d;e;f;g;h|]
    else
      let t1 = h +! big1 e +! choose e f g +! k.(i) +! w.(i) in
      let t2 = big0 a +! majority a b c in
      round (i + 1) (t1 +! t2) a b c (d +! t1) e f g in
  for block = 0 to size / 64 - 1 do
    for i = 0 to 15 do w.(i) <- Bytes.get_int32_be padded (block * 64 + i * 4) done;
    for i = 16 to 63 do
      w.(i) <- small1 w.(i-2) +! w.(i-7) +! small0 w.(i-15) +! w.(i-16)
    done;
    round 0 state.(0) state.(1) state.(2) state.(3) state.(4) state.(5) state.(6) state.(7)
  done;
  Array.to_list state |> List.map (Printf.sprintf "%08lx") |> String.concat ""

(* ---------- complete snapshots ---------- *)

type phase = Cold | Warm | Mixed | Saturation | Recovery
type load = { volume : int; concurrency : int; mix : (string * int) list }
type workload = {
  operation : string; fixture : string; environment : string; phase : phase; load : load;
}
type metric_name =
  | Latency | Cpu | Recovery_time | Peak_rss | Buffers | Logical_scans
  | Physical_reads | Throughput
type comparison = Absolute | Amplification
type metric = { name : metric_name; comparison : comparison }
type direction = At_most | At_least
type check = {
  check_id : string; workload : workload; metric : metric; direction : direction;
  limit : float; repeats : int; max_spread : float; contributors : (string * string) list;
}
type component = { component_id : string; facets : string list; checks : check list }
type snapshot = { version : int; components : component list }

let raw_unit = function
  | Latency | Cpu | Recovery_time -> "ms"
  | Peak_rss -> "bytes"
  | Buffers | Logical_scans | Physical_reads -> "count"
  | Throughput -> "ops/s"

let compared_unit m =
  match m.comparison with Absolute -> raw_unit m.name | Amplification -> "x"

open Json_decode

let exact field pred =
  string ~field |> with_check pred (fun s -> field ^ " invalid: " ^ s)

let identifier field =
  exact field (fun s -> Store.valid_slug s && not (List.mem "" (String.split_on_char '-' s)))

let valid_digest s =
  String.length s = 64 &&
  String.for_all (function '0'..'9' | 'a'..'f' -> true | _ -> false) s

let enum name cases =
  let* s = field name (string ~field:name) in
  match List.assoc_opt s cases with
  | Some x -> succeed x
  | None -> fail (name ^ " invalid: " ^ s)

let bounded name low high =
  field name (int ~field:name)
  |> with_check (fun n -> low <= n && n <= high)
       (fun _ -> Printf.sprintf "%s outside %d..%d" name low high)

(* Canonical order makes set comparisons independent of declaration order. *)
let unique_list name key item =
  let+ xs = (fun j ->
    Result.bind (list_items ~field:name (fun _ -> item) j)
      (check_unique ~kind:name key)) in
  List.sort (fun a b -> compare (key a) (key b)) xs

let nonempty name = with_check ((<>) []) (fun _ -> name ^ " must not be empty")
let pair_key (a,b) = a ^ "/" ^ b

let decode_mix =
  strict_object ~scope:"mix" ~allowed:["operation";"weight"]
    (let+ op = field "operation" (identifier "operation")
     and+ weight = bounded "weight" 1 100 in op, weight)

let decode_load =
  strict_object ~scope:"load" ~allowed:["volume";"concurrency";"mix"]
    (let+ volume = bounded "volume" 1 2147483647
     and+ concurrency = bounded "concurrency" 1 2147483647
     and+ mix = field "mix" (unique_list "mix" fst decode_mix) in
     {volume; concurrency; mix})
  |> with_check (fun l ->
       List.fold_left (fun n (_,w) -> n + w) 0 l.mix = 100 &&
       List.for_all (fun (_,w) ->
         Int64.(rem (mul (of_int l.volume) (of_int w)) 100L = 0L)) l.mix)
       (fun _ -> "mix must total 100 and yield whole operation counts")

let decode_workload =
  strict_object ~scope:"workload"
    ~allowed:["operation";"fixture";"environment";"phase";"load"]
    (let+ operation = field "operation" (identifier "operation")
     and+ fixture = field "fixture" (exact "fixture" valid_digest)
     and+ environment = field "environment" (exact "environment" valid_digest)
     and+ phase = enum "phase" ["cold",Cold; "warm",Warm; "mixed",Mixed;
                                 "saturation",Saturation; "recovery",Recovery]
     and+ load = field "load" decode_load in
     {operation; fixture; environment; phase; load})
  |> with_check (fun w -> List.mem_assoc w.operation w.load.mix &&
       (w.phase <> Mixed || (w.load.concurrency >= 2 && List.length w.load.mix >= 2)))
       (fun _ -> "mix requires primary operation and, when mixed, concurrent competition")

let decode_metric =
  strict_object ~scope:"metric" ~allowed:["name";"comparison"]
    (let+ name = enum "name"
       ["latency",Latency; "cpu",Cpu; "recovery_time",Recovery_time;
        "peak_rss",Peak_rss; "buffers",Buffers; "logical_scans",Logical_scans;
        "physical_reads",Physical_reads; "throughput",Throughput]
     and+ comparison = enum "comparison" ["absolute",Absolute; "amplification",Amplification] in
     {name; comparison})

let budget metric name =
  match compared_unit metric with
  | "bytes" | "count" -> map float_of_int (bounded name 0 9007199254740991)
  | _ ->
      field name (function
        | `Int n -> Ok (float_of_int n)
        | `Float f -> Ok f
        | `Intlit s -> Ok (float_of_string s)
        | _ -> Error [name ^ " must be a number"])
      |> with_check (fun f -> Float.is_finite f && f >= 0.)
           (fun _ -> name ^ " must be finite and nonnegative")

let decode_contributor =
  let slug name = field name (exact name (fun s ->
    Store.valid_slug s && not (List.mem s Store.reserved_slugs))) in
  strict_object ~scope:"contributor" ~allowed:["quest";"node"]
    (let+ q = slug "quest" and+ n = slug "node" in q,n)

let decode_check =
  let policy =
    let* metric = field "metric" decode_metric in
    let+ limit = budget metric "limit" and+ max_spread = budget metric "max_spread" in
    metric,limit,max_spread in
  strict_object ~scope:"check"
    ~allowed:["id";"workload";"metric";"direction";"limit";"repeats";"max_spread";"contributors"]
    (let+ check_id = field "id" (identifier "id")
     and+ workload = field "workload" decode_workload
     and+ metric,limit,max_spread = policy
     and+ direction = enum "direction" ["at_most",At_most; "at_least",At_least]
     and+ repeats = bounded "repeats" 2 10000
     and+ contributors = field "contributors"
       (unique_list "contributors" pair_key decode_contributor |> nonempty "contributors") in
     {check_id; workload; metric; direction; limit; repeats; max_spread; contributors})

let decode_component =
  strict_object ~scope:"component" ~allowed:["id";"facets";"checks"]
    (let+ component_id = field "id" (identifier "id")
     and+ facets = field "facets" (unique_list "facets" Fun.id (identifier "facet"))
     and+ checks = field "checks" (unique_list "checks" (fun c -> c.check_id) decode_check) in
     {component_id; facets; checks})

let decode_snapshot =
  run_string (strict_object ~scope:"snapshot" ~allowed:["version";"components"]
    (let+ version = bounded "version" 1 2147483647
     and+ components = field "components"
       (unique_list "components" (fun c -> c.component_id) decode_component
        |> nonempty "components") in
     {version; components}))

(* ---------- Book declarations ---------- *)

type radius = Low | Medium | High | Critical
type pin = { path : string; sha256 : string }
type declaration = {
  pin : pin option;
  component_refs : string list;
  check_refs : (string * string) list;
}

let version_of_path path =
  let prefix = "blueprints/blueprint.v" and suffix = ".json" in
  let start = String.length prefix in
  let len = String.length path - start - String.length suffix in
  if len <= 0 || len > 10 || not (String.starts_with ~prefix path && String.ends_with ~suffix path)
  then None
  else
    let digits = String.sub path start len in
    match int_of_string_opt digits with
    | Some n when n > 0 && n <= 2147483647 && string_of_int n = digits -> Some n
    | _ -> None

let decode_pin =
  strict_object ~scope:"pin" ~allowed:["path";"sha256"]
    (let+ path = field "path" (exact "path" (fun p -> Option.is_some (version_of_path p)))
     and+ sha256 = field "sha256" (exact "sha256" valid_digest) in
     {path; sha256})

(* Unlike legacy opt_field, null is not omission. *)
let optional name dec j =
  match assoc_opt name j with None -> Ok None | Some v -> Result.map Option.some (dec v)

let radius name =
  optional name (function
    | `String "low" -> Ok Low | `String "medium" -> Ok Medium
    | `String "high" -> Ok High | `String "critical" -> Ok Critical
    | _ -> Error [name ^ " must be low, medium, high or critical"])

let decode_ref =
  strict_object ~scope:"reference" ~allowed:["component";"check"]
    (let+ component = field "component" (identifier "component")
     and+ check = field "check" (identifier "check") in component,check)

let decode_declaration : declaration Json_decode.t =
  let refs name key dec =
    map (Option.value ~default:[]) (optional name (unique_list name key dec)) in
  strict_object ~scope:"blueprint" ~allowed:["pin";"components";"checks"]
    (let+ pin = optional "pin" decode_pin
     and+ component_refs = refs "components" Fun.id (identifier "component")
     and+ check_refs = refs "checks" pair_key decode_ref in
     {pin; component_refs; check_refs})

(* ---------- Selected revision, never a worktree fallback ---------- *)

type blob = { revision : string; repo_path : string; mode : string; bytes : string }

module Verified : sig
  type t = private { quest : string; revision : string; pin : pin; snapshot : snapshot }
  val verify : quest:string -> revision:string -> pin:pin -> blob:blob option ->
    (t, string list) result
end = struct
  type t = { quest : string; revision : string; pin : pin; snapshot : snapshot }

  let verify ~quest ~revision ~pin ~(blob : blob option) =
    let path = "docs/quests/" ^ quest ^ "/" ^ pin.path in
    let error code = Error [code ^ ": " ^ path] in
    let full_sha = (String.length revision = 40 || String.length revision = 64) &&
      String.for_all (function '0'..'9' | 'a'..'f' -> true | _ -> false) revision in
    match blob with
    | None -> error "missing_blob"
    | Some b when not (Store.valid_slug quest && full_sha) ||
        revision <> b.revision || b.repo_path <> path ||
        not (List.mem b.mode ["100644";"100755"]) -> error "wrong_source"
    | Some b when sha256 b.bytes <> pin.sha256 -> error "digest_mismatch"
    | Some b ->
        match decode_snapshot b.bytes with
        | Error es -> Error (("invalid_snapshot: " ^ path) :: es)
        | Ok snapshot when version_of_path pin.path <> Some snapshot.version ->
            error "invalid_snapshot"
        | Ok snapshot -> Ok {quest; revision; pin; snapshot}
end

let verify = Verified.verify

type node_scope = {
  node_id : string;
  components_used : string list;
  checks_used : (string * string) list;
  correctness_radius : radius option;
  perf_radius : radius option;
}

let missing_axes n =
  ["correctness_radius",n.correctness_radius; "perf_radius",n.perf_radius]
  |> List.filter_map (function name,None -> Some name | _,Some _ -> None)

type resolved = { verified : Verified.t; scopes : node_scope list }
type binding = Unpinned | Pinned of resolved
type obligation = {
  key : string * string * string;
  definition : check;
  referrers : string list;
}

let definitions (v : Verified.t) =
  List.concat_map (fun c ->
    List.map (fun d -> (c.component_id,d.check_id),d) c.checks) v.snapshot.components

let resolve (verified : Verified.t) scopes =
  let defs = definitions verified in
  let unknown name = "unknown_ref: " ^ name in
  let gaps n =
    let missing = List.map (fun axis -> n.node_id ^ ": missing " ^ axis) (missing_axes n) in
    let components = List.filter_map (fun id ->
      if List.exists (fun c -> c.component_id = id) verified.snapshot.components then None
      else Some (unknown id)) n.components_used in
    let checks = List.filter_map (fun pair ->
      if List.mem_assoc pair defs then None else Some (unknown (pair_key pair))) n.checks_used in
    missing @ components @ checks in
  let dangling = List.concat_map (fun (pair,d) ->
    List.filter_map (fun (q,id) ->
      if q = verified.quest && not (List.exists (fun n -> n.node_id = id) scopes)
      then Some (unknown (pair_key pair ^ " contributor " ^ id)) else None)
      d.contributors) defs in
  match dangling @ List.concat_map gaps scopes with
  | [] -> Ok {verified; scopes=List.sort (fun a b -> compare a.node_id b.node_id) scopes}
  | es -> Error es

let obligations ?node r =
  let selected = List.filter (fun n ->
    match node with None -> true | Some id -> n.node_id = id) r.scopes in
  match node,selected with
  | Some id,[] -> Error ["unknown_ref: " ^ id]
  | _ ->
      Ok (definitions r.verified |> List.filter_map (fun ((component,check) as pair,definition) ->
        let referrers = List.filter_map (fun n ->
          if List.mem pair n.checks_used then Some n.node_id else None) selected in
        if referrers = [] then None
        else Some {key=(r.verified.quest,component,check); definition; referrers}))

(* ---------- Integrity is not approval ---------- *)

type scope = Component of string | Check of (string * string) | Node of string
type review = { review_required : bool; changed_scopes : scope list }

let changed_scopes approved proposed =
  let entries project = function
    | Unpinned -> []
    | Pinned r -> project r in
  let changes project =
    let before = entries project approved and after = entries project proposed in
    List.map fst (before @ after)
    |> List.sort_uniq compare
    |> List.filter (fun key -> List.assoc_opt key before <> List.assoc_opt key after) in
  let components r = List.map (fun c -> Component c.component_id,c.facets)
      r.verified.snapshot.components in
  let checks r = List.map (fun (pair,d) -> Check pair,d) (definitions r.verified) in
  let nodes r = List.map (fun n -> Node n.node_id,n) r.scopes in
  changes components @ changes checks @ changes nodes

let compare_review ~approved ~proposed =
  let delta ~new_pin =
    let changed_scopes = changed_scopes approved proposed in
    Ok {review_required=new_pin || changed_scopes <> []; changed_scopes} in
  match approved,proposed with
  | Unpinned,Unpinned -> delta ~new_pin:false
  | Unpinned,Pinned _ | Pinned _,Unpinned -> delta ~new_pin:true
  | Pinned a,Pinned b ->
      let prior = a.verified and candidate = b.verified in
      let version = candidate.snapshot.version in
      let new_pin = prior.pin <> candidate.pin in
      if prior.quest <> candidate.quest then Error ["wrong_source: " ^ candidate.quest]
      else if new_pin && version <= prior.snapshot.version then
        Error ["replacement requires a higher version: " ^ candidate.pin.path]
      else delta ~new_pin
