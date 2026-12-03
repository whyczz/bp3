(* concepts — pure OCaml schema-v1 parser, validator, and serializer for
   optional committed docs/concepts.json (lifecycle-and-concepts concepts.1).
   Single source of truth: lifecycle lives ONLY in backpack.json and is
   explicitly forbidden inside docs/concepts.json so the two never drift. *)

type term = {
  t_name : string;
  t_definition : string;
  t_code_ref : string option;
  t_aliases : string list;
}

type namespace = {
  ns_name : string;
  ns_path : string;
  ns_owns : string;
}

type invariant = {
  inv_id : string;
  inv_rule : string;
  inv_enforced_by : string option;
}

type t = {
  version : int;
  repo : string;
  summary : string;
  terms : term list;
  namespaces : namespace list;
  invariants : invariant list;
}

let has_whitespace s =
  let n = String.length s in
  let rec go i =
    if i >= n then false
    else match s.[i] with
      | ' ' | '\t' | '\n' | '\r' -> true
      | _ -> go (i + 1) in
  go 0

let decode_opt_non_empty ~label key =
  let open Json_decode in
  opt_field key (function
    | `String s when String.trim s <> "" -> Ok (String.trim s)
    | _ -> Error [ label ^ "." ^ key ^ " must be a non-empty string or null" ])

let decode_req_non_empty ~label key =
  let open Json_decode in
  let f = label ^ "." ^ key in
  fun j ->
    match assoc_opt key j with
    | Some (`String s) when String.trim s <> "" -> Ok (String.trim s)
    | _ -> Error [ f ^ " must be a non-empty string" ]

let decode_term idx : term Json_decode.t =
  let open Json_decode in
  let scope = Printf.sprintf "terms[%d]" idx in
  strict_object ~scope ~allowed:[ "name"; "definition"; "code_ref"; "aliases" ]
    (let+ t_name = decode_req_non_empty ~label:scope "name"
     and+ t_definition = decode_req_non_empty ~label:scope "definition"
     and+ t_code_ref = decode_opt_non_empty ~label:scope "code_ref"
     and+ t_aliases =
       opt_field_default "aliases" [] (string_list ~field:(scope ^ ".aliases") ~allow_empty:true) in
     { t_name; t_definition; t_code_ref; t_aliases })

let decode_namespace idx : namespace Json_decode.t =
  let open Json_decode in
  let scope = Printf.sprintf "namespaces[%d]" idx in
  strict_object ~scope ~allowed:[ "name"; "path"; "owns" ]
    (let+ ns_name = decode_req_non_empty ~label:scope "name"
     and+ ns_path = decode_req_non_empty ~label:scope "path"
     and+ ns_owns = decode_req_non_empty ~label:scope "owns" in
     { ns_name; ns_path; ns_owns })

let decode_invariant idx : invariant Json_decode.t =
  let open Json_decode in
  let scope = Printf.sprintf "invariants[%d]" idx in
  let decode_id =
    decode_req_non_empty ~label:scope "id"
    |> with_check Store.valid_slug (fun s -> scope ^ ".id is not a valid slug: " ^ s) in
  strict_object ~scope ~allowed:[ "id"; "rule"; "enforced_by" ]
    (let+ inv_id = decode_id
     and+ inv_rule = decode_req_non_empty ~label:scope "rule"
     and+ inv_enforced_by = decode_opt_non_empty ~label:scope "enforced_by" in
     { inv_id; inv_rule; inv_enforced_by })

let check_root_keys = function
  | `Assoc fs ->
      let bad =
        List.filter_map (fun (k, _) ->
          match k with
          | "version" | "repo" | "summary" | "terms" | "namespaces" | "invariants" -> None
          | "lifecycle" | "lifecycle_note" ->
              Some (k ^ " must live in " ^ Layout.manifest_file ^ ", not " ^ Layout.concepts_file)
          | _ -> Some ("unknown key " ^ k)) fs in
      if bad = [] then Ok () else Error bad
  | _ -> Error [ Layout.concepts_file ^ " root must be a JSON object" ]

let decode_doc ?expected_repo : t Json_decode.t =
  let open Json_decode in
  let decode_version j =
    match assoc_opt "version" j with
    | Some (`Int 1) -> Ok 1
    | Some (`Int v) -> Error [ Printf.sprintf "unsupported version %d (expected 1)" v ]
    | _ -> Error [ "version must be integer 1" ] in
  let decode_repo j =
    match assoc_opt "repo" j with
    | Some (`String s) ->
        let t = String.trim s in
        if t = "" || has_whitespace t then
          Error [ "repo must be a non-empty slug without spaces" ]
        else
          (match expected_repo with
           | Some exp when t <> exp ->
               Error [ Printf.sprintf "concepts.repo (%s) does not match %s repo (%s)"
                         t Layout.manifest_file exp ]
           | _ -> Ok t)
    | _ -> Error [ "repo must be a non-empty slug without spaces" ] in
  let decode_summary j =
    match assoc_opt "summary" j with
    | Some (`String s) when String.trim s <> "" -> Ok (String.trim s)
    | _ -> Error [ "summary must be a non-empty string" ] in
  let decode_terms j =
    match assoc_opt "terms" j with
    | Some (`List _ as l) ->
        (match non_empty_list ~field:"terms" decode_term l with
         | Ok xs -> check_unique ~kind:"term name" (fun t -> t.t_name) xs
         | Error _ as e -> e)
    | _ -> Error [ "terms must be a non-empty array" ] in
  let decode_namespaces =
    opt_field_default "namespaces" [] (fun l ->
      match list_items ~field:"namespaces" decode_namespace l with
      | Ok xs -> check_unique ~kind:"namespace name" (fun n -> n.ns_name) xs
      | Error _ as e -> e) in
  let decode_invariants =
    opt_field_default "invariants" [] (fun l ->
      match list_items ~field:"invariants" decode_invariant l with
      | Ok xs -> check_unique ~kind:"invariant id" (fun i -> i.inv_id) xs
      | Error _ as e -> e) in
  function
  | `Assoc _ as root ->
      (let+ () = check_no_dup_keys ~scope:""
       and+ () = check_root_keys
       and+ version = decode_version
       and+ repo = decode_repo
       and+ summary = decode_summary
       and+ terms = decode_terms
       and+ namespaces = decode_namespaces
       and+ invariants = decode_invariants in
       { version; repo; summary; terms; namespaces; invariants }) root
  | _ -> Error [ Layout.concepts_file ^ " root must be a JSON object" ]

let parse_json ?expected_repo j = Json_decode.run (decode_doc ?expected_repo) j

let parse_string ?expected_repo raw = Json_decode.run_string (decode_doc ?expected_repo) raw

let opt_str = function Some s -> `String s | None -> `Null

let term_to_json t =
  `Assoc [
    ("name", `String t.t_name);
    ("definition", `String t.t_definition);
    ("code_ref", opt_str t.t_code_ref);
    ("aliases", `List (List.map (fun s -> `String s) t.t_aliases));
  ]

let namespace_to_json ns =
  `Assoc [
    ("name", `String ns.ns_name);
    ("path", `String ns.ns_path);
    ("owns", `String ns.ns_owns);
  ]

let invariant_to_json inv =
  `Assoc [
    ("id", `String inv.inv_id);
    ("rule", `String inv.inv_rule);
    ("enforced_by", opt_str inv.inv_enforced_by);
  ]

let to_json c =
  `Assoc [
    ("version", `Int c.version);
    ("repo", `String c.repo);
    ("summary", `String c.summary);
    ("terms", `List (List.map term_to_json c.terms));
    ("namespaces", `List (List.map namespace_to_json c.namespaces));
    ("invariants", `List (List.map invariant_to_json c.invariants));
  ]

let load_opt ?expected_repo repo_root =
  let path = Filename.concat repo_root Layout.concepts_file in
  if not (Sys.file_exists path) then Ok None
  else
    try
      let ic = open_in_bin path in
      let text = Fun.protect ~finally:(fun () -> close_in ic)
        (fun () -> really_input_string ic (in_channel_length ic)) in
      match parse_string ?expected_repo text with
      | Ok doc -> Ok (Some doc)
      | Error errs -> Error errs
    with Sys_error msg -> Error [ msg ]
