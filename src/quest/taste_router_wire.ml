(* Reconstruct only the approved projection; no provider stream becomes a verdict. *)
open Gitx

type query = Counts | Comparison of string

let argv = function
  | Counts -> ["taste"; "status"; "--format"; "json"]
  | Comparison local -> ["taste"; "compare"; local; "--format"; "json"]

let number name =
  let open Json_decode in
  field name (int ~field:name)
  |> with_check (fun n -> n >= 0 && n <= 2147483647) (fun _ -> name)

let token name =
  let open Json_decode in
  field name (string ~field:name)
  |> with_check (fun s ->
      String.length s > 0 && String.length s <= 128 &&
      String.for_all (function
        | 'a'..'z' | 'A'..'Z' | '0'..'9' | '-' | '_' | '.' | ':' -> true
        | _ -> false) s) (fun _ -> name)

let rec counts names =
  let open Json_decode in
  match names with
  | [] -> succeed []
  | name :: rest ->
      let+ n = number name and+ tail = counts rest in (name,n) :: tail

let fields ns = List.map (fun (k,n) -> k, `Int n) ns
let status_keys = ["flags";"samples";"routine";"confirmed";"pending";"gaps"]

let status =
  let open Json_decode in
  let enum name options = token name |> with_check (fun s -> List.mem s options) (fun _ -> name) in
  strict_object ~scope:"status" ~allowed:["unit";"counts";"authorization";"execution";"freshness"]
    (let+ unit = enum "unit" ["items"]
     and+ ns = field "counts" (strict_object ~scope:"counts" ~allowed:status_keys (counts status_keys))
     and+ auth = enum "authorization" ["enabled";"disabled";"mixed"]
     and+ execution = enum "execution" ["idle";"waiting";"running";"failed";"mixed"]
     and+ freshness = enum "freshness" ["absent";"stale";"ready";"mixed"] in
     `Assoc ["unit", json_str unit; "counts", `Assoc (fields ns);
             "authorization", json_str auth; "execution", json_str execution;
             "freshness", json_str freshness])

let comparison local =
  let open Json_decode in
  let outcomes = ["excluded";"pending";"abstained";"improved";"regressed";
                  "still_passing";"still_failing"] in
  let allowed = ["taste";"version";"dataset";"baseline";"candidate";"total"] @ outcomes in
  strict_object ~scope:"compare" ~allowed (
    let* taste, version, dataset, baseline, candidate, total, ns =
      let+ taste = token "taste" |> with_check ((=) local) (fun _ -> "wrong taste")
      and+ version = number "version" and+ dataset = token "dataset"
      and+ baseline = token "baseline" and+ candidate = token "candidate"
      and+ total = number "total" and+ ns = counts outcomes in
      taste, version, dataset, baseline, candidate, total, ns in
    if List.fold_left (fun sum (_, n) -> sum + n) 0 ns <> total then fail "wrong total"
    else succeed (`Assoc (["taste", json_str taste; "version", `Int version;
                           "dataset", json_str dataset; "baseline", json_str baseline;
                           "candidate", json_str candidate; "total", `Int total] @ fields ns)))

let envelope query =
  let open Json_decode in
  let* version, ok =
    let+ () = check_no_dup_keys ~scope:"" and+ v = number "version"
    and+ ok = field "ok" (bool ~field:"ok") in v, ok in
  if version <> 1 then succeed `Unsupported
  else if ok then
    let data = match query with Counts -> status | Comparison local -> comparison local in
    let+ report = strict_object ~scope:"" ~allowed:["version";"ok";"data"] (field "data" data) in
    `Report report
  else
    let error = strict_object ~scope:"error" ~allowed:["code"] (token "code") in
    let+ code = strict_object ~scope:"" ~allowed:["version";"ok";"error"] (field "error" error) in
    `Refusal code

let matches exit code =
  let open Names in
  match exit with
  | 1 -> List.mem code [e_provider_failed;e_timeout;e_invalid_response;e_protocol_version;e_no_test_cases]
  | 2 -> List.mem code [e_usage;e_not_found;e_unbound_provider;e_unknown_taste;e_not_interactive]
  | _ -> false

let failure code = cli_error code (`Assoc []) "Check the installed Taste provider." 1

let decode query exit raw =
  match exit with
  | Unix.WEXITED ((0 | 1 | 2) as n) ->
      (match Taste_router_json.decode (envelope query) raw with
       | Ok `Unsupported -> failure Names.e_protocol_version
       | Ok (`Report report) when n = 0 -> Ok report
       | Ok (`Refusal code) when matches n code ->
           cli_error code (`Assoc []) "Provider refused this request." n
       | _ -> failure Names.e_invalid_response)
  | _ -> failure Names.e_provider_failed
