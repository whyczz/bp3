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

let check_no_dup_keys ~scope ~errs fs =
  let seen = Hashtbl.create (List.length fs) in
  List.iter (fun (k, _) ->
    let full = if scope = "" then k else scope ^ "." ^ k in
    if Hashtbl.mem seen k then errs := ("duplicate key " ^ full) :: !errs
    else Hashtbl.add seen k ()) fs

let assoc_opt k fs = List.assoc_opt k fs

let parse_req_non_empty ~label ~errs fs key =
  match assoc_opt key fs with
  | Some (`String s) when String.trim s <> "" -> String.trim s
  | _ ->
      errs := (label ^ "." ^ key ^ " must be a non-empty string") :: !errs;
      ""

let parse_opt_non_empty ~label ~errs fs key =
  match assoc_opt key fs with
  | None | Some `Null -> None
  | Some (`String s) when String.trim s <> "" -> Some (String.trim s)
  | _ ->
      errs := (label ^ "." ^ key ^ " must be a non-empty string or null") :: !errs;
      None

let parse_opt_string_list ~label ~errs fs key =
  match assoc_opt key fs with
  | None | Some `Null -> []
  | Some (`List xs) ->
      let out = ref [] in
      List.iteri (fun i item ->
        match item with
        | `String s when String.trim s <> "" -> out := String.trim s :: !out
        | _ ->
            errs :=
              (Printf.sprintf "%s.%s[%d] must be a non-empty string" label key i) :: !errs) xs;
      List.rev !out
  | Some _ ->
      errs := (label ^ "." ^ key ^ " must be an array of strings") :: !errs;
      []

let parse_term idx ~errs = function
  | `Assoc fs ->
      let label = Printf.sprintf "terms[%d]" idx in
      check_no_dup_keys ~scope:label ~errs fs;
      List.iter (fun (k, _) ->
        if k <> "name" && k <> "definition" && k <> "code_ref" && k <> "aliases" then
          errs := (Printf.sprintf "unknown key %s.%s" label k) :: !errs) fs;
      let t_name = parse_req_non_empty ~label ~errs fs "name" in
      let t_definition = parse_req_non_empty ~label ~errs fs "definition" in
      let t_code_ref = parse_opt_non_empty ~label ~errs fs "code_ref" in
      let t_aliases = parse_opt_string_list ~label ~errs fs "aliases" in
      Some { t_name; t_definition; t_code_ref; t_aliases }
  | _ ->
      errs := (Printf.sprintf "terms[%d] must be an object" idx) :: !errs;
      None

let parse_namespace idx ~errs = function
  | `Assoc fs ->
      let label = Printf.sprintf "namespaces[%d]" idx in
      check_no_dup_keys ~scope:label ~errs fs;
      List.iter (fun (k, _) ->
        if k <> "name" && k <> "path" && k <> "owns" then
          errs := (Printf.sprintf "unknown key %s.%s" label k) :: !errs) fs;
      let ns_name = parse_req_non_empty ~label ~errs fs "name" in
      let ns_path = parse_req_non_empty ~label ~errs fs "path" in
      let ns_owns = parse_req_non_empty ~label ~errs fs "owns" in
      Some { ns_name; ns_path; ns_owns }
  | _ ->
      errs := (Printf.sprintf "namespaces[%d] must be an object" idx) :: !errs;
      None

let parse_invariant idx ~errs = function
  | `Assoc fs ->
      let label = Printf.sprintf "invariants[%d]" idx in
      check_no_dup_keys ~scope:label ~errs fs;
      List.iter (fun (k, _) ->
        if k <> "id" && k <> "rule" && k <> "enforced_by" then
          errs := (Printf.sprintf "unknown key %s.%s" label k) :: !errs) fs;
      let inv_id = parse_req_non_empty ~label ~errs fs "id" in
      if inv_id <> "" && not (Store.valid_slug inv_id) then
        errs := (label ^ ".id is not a valid slug: " ^ inv_id) :: !errs;
      let inv_rule = parse_req_non_empty ~label ~errs fs "rule" in
      let inv_enforced_by = parse_opt_non_empty ~label ~errs fs "enforced_by" in
      Some { inv_id; inv_rule; inv_enforced_by }
  | _ ->
      errs := (Printf.sprintf "invariants[%d] must be an object" idx) :: !errs;
      None

let check_unique ~kind ~errs names =
  let seen = Hashtbl.create (List.length names) in
  List.iter (fun s ->
    if s <> "" then begin
      if Hashtbl.mem seen s then
        errs := (Printf.sprintf "duplicate %s: %s" kind s) :: !errs
      else Hashtbl.add seen s ()
    end) names

let parse_json ?expected_repo = function
  | `Assoc fs ->
      let errs = ref [] in
      check_no_dup_keys ~scope:"" ~errs fs;
      List.iter (fun (k, _) ->
        match k with
        | "version" | "repo" | "summary" | "terms" | "namespaces" | "invariants" -> ()
        | "lifecycle" | "lifecycle_note" ->
            errs := (k ^ " must live in " ^ Layout.manifest_file ^ ", not " ^ Layout.concepts_file) :: !errs
        | _ -> errs := ("unknown key " ^ k) :: !errs) fs;
      let version = match assoc_opt "version" fs with
        | Some (`Int 1) -> 1
        | Some (`Int v) ->
            errs := (Printf.sprintf "unsupported version %d (expected 1)" v) :: !errs;
            v
        | _ -> errs := "version must be integer 1" :: !errs; 0 in
      let repo = match assoc_opt "repo" fs with
        | Some (`String s) ->
            let t = String.trim s in
            if t = "" || has_whitespace t then
              (errs := "repo must be a non-empty slug without spaces" :: !errs; "")
            else t
        | _ -> errs := "repo must be a non-empty slug without spaces" :: !errs; "" in
      (match expected_repo with
       | Some exp when repo <> "" && repo <> exp ->
           errs :=
             (Printf.sprintf "concepts.repo (%s) does not match %s repo (%s)"
                repo Layout.manifest_file exp) :: !errs
       | _ -> ());
      let summary = match assoc_opt "summary" fs with
        | Some (`String s) when String.trim s <> "" -> String.trim s
        | _ -> errs := "summary must be a non-empty string" :: !errs; "" in
      let terms = match assoc_opt "terms" fs with
        | Some (`List []) -> errs := "terms must be a non-empty array" :: !errs; []
        | Some (`List xs) -> List.mapi (fun i x -> parse_term i ~errs x) xs |> List.filter_map Fun.id
        | _ -> errs := "terms must be a non-empty array" :: !errs; [] in
      let namespaces = match assoc_opt "namespaces" fs with
        | None | Some `Null -> []
        | Some (`List xs) -> List.mapi (fun i x -> parse_namespace i ~errs x) xs |> List.filter_map Fun.id
        | Some _ -> errs := "namespaces must be an array" :: !errs; [] in
      let invariants = match assoc_opt "invariants" fs with
        | None | Some `Null -> []
        | Some (`List xs) -> List.mapi (fun i x -> parse_invariant i ~errs x) xs |> List.filter_map Fun.id
        | Some _ -> errs := "invariants must be an array" :: !errs; [] in
      check_unique ~kind:"term name" ~errs (List.map (fun t -> t.t_name) terms);
      check_unique ~kind:"namespace name" ~errs (List.map (fun n -> n.ns_name) namespaces);
      check_unique ~kind:"invariant id" ~errs (List.map (fun i -> i.inv_id) invariants);
      if !errs <> [] then Error (List.rev !errs)
      else Ok { version; repo; summary; terms; namespaces; invariants }
  | _ -> Error [ Layout.concepts_file ^ " root must be a JSON object" ]

let parse_string ?expected_repo raw =
  try parse_json ?expected_repo (Yojson.Safe.from_string raw)
  with Yojson.Json_error msg -> Error [ "malformed JSON: " ^ msg ]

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
