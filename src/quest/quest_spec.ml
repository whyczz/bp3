(* quest_spec — pure parser, validator, topological sorter, brief renderer,
   markdown scaffolder, lifecycle/blast_radius gate, status helpers/rewriter,
   nested Quest Chapters, and Research/Explore JSON diff guard for declarative
   quest.json v1 specs (Ticket #12, Ticket #16, Ticket #18). *)

type acceptance = {
  objective : string;
  prove_by : string list;
  done_when : string;
  trace : string list;
}

type blast_radius = {
  br_surfaces : string list;
  br_backwards_compat : string;
  br_rollback : string option;
}

type lifecycle_source = Quest_src | Map_src | Repo_src

let lifecycle_source_to_string = function
  | Quest_src -> "quest"
  | Map_src -> "map"
  | Repo_src -> "repo"

(* ---------- Nested Quest Chapters (quest.json "chapters": { ... }) ---------- *)

type shape_chapter = {
  sh_problem : string option;
  sh_goal : string option;
  sh_success_picture : string list;
}

type scope_chapter = {
  sc_in : string list;
  sc_out : string list;
}

type contract_chapter = {
  ct_inputs : string list;
  ct_outputs : string list;
  ct_error_codes : string list;
}

type diagram_spec = {
  dg_title : string;
  dg_format : string;  (* "ascii" | "mermaid" *)
  dg_lines : string list;
}

type alternative_spec = {
  alt_option : string;
  alt_why_rejected : string;
}

type failure_mode_spec = {
  fm_scenario : string;
  fm_mitigation : string;
}

type design_chapter = {
  ds_data_models : string list;
  ds_state_machine : string list;
  ds_functions : string list;
  ds_diagrams : diagram_spec list;
  ds_alternatives : alternative_spec list;
  ds_failure_modes : failure_mode_spec list;
}

type decision_entry = {
  dc_topic : string;
  dc_before : string;
  dc_after : string;
  dc_owner_words : string;
  dc_date : string;
}

type red_chair_finding = {
  rc_id : string;
  rc_rule_id : string;
  rc_layer : string;        (* "deterministic" | "llm" *)
  rc_severity : string;     (* "critical" | "major" | "minor" *)
  rc_claim : string;
  rc_evidence : string;
  rc_disposition : string;  (* "open" | "settled" | "followup_node" | "deferred" *)
  rc_resolution : string option;
}

type open_question = {
  oq_question : string;
  oq_owner : string;
}

type red_chair_chapter = {
  rc_findings : red_chair_finding list;
  rc_open_questions : open_question list;
  rc_context_citations : string list;
}

type chapters = {
  ch_shape : shape_chapter option;
  ch_scope : scope_chapter option;
  ch_contract : contract_chapter option;
  ch_design : design_chapter option;
  ch_decisions : decision_entry list;
  ch_red_chair : red_chair_chapter option;
}

type node_spec = {
  id : string;
  node : string;
  title : string;
  kind : Store.node_kind;
  lane : string;
  depends_on : string list;
  intent : string;
  output : string;
  acceptance : acceptance;
  target : string option;
  max_iterations : int option;
  design : string option;
  pseudocode : string list;
  notes : string list;
}

type t = {
  version : int;
  quest : string;
  status : string option;
  date : string option;
  title : string;
  tldr : string;
  goal_type : string;
  bump : string;
  home_repo : string;
  lifecycle : Backpack.lifecycle option;
  blast_radius : blast_radius option;
  depends_on : string list;
  chapters : chapters option;
  nodes : node_spec list;
}

let valid_bumps = [ "major"; "minor"; "patch"; "none" ]
let valid_lanes = [ "micro"; "standard"; "high-blast-radius" ]
let valid_statuses = [ "proposed"; "active"; "landed"; "canceled" ]
let valid_diagram_formats = [ "ascii"; "mermaid" ]
let valid_rc_layers = [ "deterministic"; "llm" ]
let valid_rc_severities = [ "critical"; "major"; "minor" ]
let valid_rc_dispositions = [ "open"; "settled"; "followup_node"; "deferred" ]

let valid_status s = List.mem s valid_statuses

let valid_date_yyyy_mm_dd s =
  String.length s = 10
  && s.[4] = '-' && s.[7] = '-'
  && let is_digit c = c >= '0' && c <= '9' in
     is_digit s.[0] && is_digit s.[1] && is_digit s.[2] && is_digit s.[3]
     && is_digit s.[5] && is_digit s.[6] && is_digit s.[8] && is_digit s.[9]
     && let m = int_of_string (String.sub s 5 2) in
        let d = int_of_string (String.sub s 8 2) in
        m >= 1 && m <= 12 && d >= 1 && d <= 31

let dedup xs =
  List.fold_right (fun x acc -> if List.mem x acc then acc else x :: acc) xs []

let decode_string_list_field ~field:name ~allow_empty : string list Json_decode.t =
  let open Json_decode in
  fun obj ->
    match assoc_opt name obj with
    | None | Some `Null ->
        if allow_empty then Ok []
        else Error [ name ^ " is required" ]
    | Some v -> string_list ~field:name ~allow_empty v

let decode_raw_lines_field ~field:name : string list Json_decode.t =
  let open Json_decode in
  opt_field_default name []
    (function
      | `List _ as l ->
          list_items ~field:name
            (fun idx -> function
              | `String s -> Ok s
              | _ -> Error [ Printf.sprintf "%s[%d] must be a string" name idx ])
            l
      | _ -> Error [ name ^ " must be an array of strings" ])

let decode_optional_str ~field:name : string option Json_decode.t =
  let open Json_decode in
  opt_field name (non_empty_string ~field:name)

let decode_req_non_empty ~label key : string Json_decode.t =
  let open Json_decode in
  let full = if label = "" then key else label ^ "." ^ key in
  fun j ->
    match assoc_opt key j with
    | Some (`String s) when String.trim s <> "" -> Ok (String.trim s)
    | _ -> Error [ full ^ " must be a non-empty string" ]

let decode_optional_status : string option Json_decode.t =
  let open Json_decode in
  opt_field "status" (function
    | `String s ->
        let t = String.trim s in
        if valid_status t then Ok t
        else Error [ "invalid status: " ^ s ^ " (expected proposed|active|landed|canceled)" ]
    | _ -> Error [ "status must be a string (proposed|active|landed|canceled)" ])

let decode_optional_date : string option Json_decode.t =
  let open Json_decode in
  opt_field "date" (function
    | `String s ->
        let t = String.trim s in
        if valid_date_yyyy_mm_dd t then Ok t
        else Error [ "invalid date: " ^ s ^ " (expected YYYY-MM-DD)" ]
    | _ -> Error [ "date must be a YYYY-MM-DD string" ])

let decode_optional_lifecycle : Backpack.lifecycle option Json_decode.t =
  let open Json_decode in
  opt_field "lifecycle" (function
    | `String s ->
        (match Backpack.lifecycle_of_string (String.trim s) with
         | Some lc -> Ok lc
         | None -> Error [ "invalid lifecycle: " ^ s ^ " (expected alpha|beta|prod)" ])
    | _ -> Error [ "lifecycle must be a string (alpha|beta|prod)" ])

let decode_optional_blast_radius : blast_radius option Json_decode.t =
  let open Json_decode in
  opt_field "blast_radius" (function
    | `Assoc _ as b ->
        (let+ () = check_allowed_keys ~scope:"blast_radius" ~allowed:[ "surfaces"; "backwards_compat"; "rollback" ]
         and+ br_surfaces = decode_string_list_field ~field:"surfaces" ~allow_empty:false
         and+ br_backwards_compat = decode_req_non_empty ~label:"blast_radius" "backwards_compat"
         and+ br_rollback =
           opt_field "rollback" (function
             | `String s when String.trim s <> "" -> Ok (String.trim s)
             | _ -> Error [ "blast_radius.rollback must be a non-empty string or null" ]) in
         { br_surfaces; br_backwards_compat; br_rollback }) b
    | _ -> Error [ "blast_radius must be an object or null" ])

(* ---------- Chapters decoders ---------- *)

let decode_shape_chapter : shape_chapter Json_decode.t =
  let open Json_decode in
  object_ ~scope:"chapters.shape"
    (let+ sh_problem = decode_optional_str ~field:"problem"
     and+ sh_goal = decode_optional_str ~field:"goal"
     and+ sh_success_picture = decode_string_list_field ~field:"success_picture" ~allow_empty:true in
     { sh_problem; sh_goal; sh_success_picture })

let decode_scope_chapter : scope_chapter Json_decode.t =
  let open Json_decode in
  object_ ~scope:"chapters.scope"
    (let+ sc_in = decode_string_list_field ~field:"in" ~allow_empty:true
     and+ sc_out = decode_string_list_field ~field:"out" ~allow_empty:true in
     { sc_in; sc_out })

let decode_contract_chapter : contract_chapter Json_decode.t =
  let open Json_decode in
  object_ ~scope:"chapters.contract"
    (let+ ct_inputs = decode_string_list_field ~field:"inputs" ~allow_empty:true
     and+ ct_outputs = decode_string_list_field ~field:"outputs" ~allow_empty:true
     and+ ct_error_codes = decode_string_list_field ~field:"error_codes" ~allow_empty:true in
     { ct_inputs; ct_outputs; ct_error_codes })

let decode_diagram_spec idx : diagram_spec Json_decode.t =
  let open Json_decode in
  let prefix = Printf.sprintf "chapters.design.diagrams[%d]" idx in
  object_ ~scope:prefix
    (let+ dg_title = decode_req_non_empty ~label:prefix "title"
     and+ dg_format =
       (fun j ->
         match assoc_opt "format" j with
         | Some (`String f) when String.trim f <> "" ->
             let t = String.trim f in
             if List.mem t valid_diagram_formats then Ok t
             else Error [ prefix ^ ".format invalid: " ^ t ^ " (expected ascii|mermaid)" ]
         | _ -> Ok "ascii")
     and+ dg_lines =
       decode_raw_lines_field ~field:"lines"
       |> with_check (fun ls -> ls <> []) (fun _ -> prefix ^ ".lines must be a non-empty array") in
     { dg_title; dg_format; dg_lines })

let decode_alternative_spec idx : alternative_spec Json_decode.t =
  let open Json_decode in
  let prefix = Printf.sprintf "chapters.design.alternatives_considered[%d]" idx in
  object_ ~scope:prefix
    (let+ alt_option = decode_req_non_empty ~label:prefix "option"
     and+ alt_why_rejected = decode_req_non_empty ~label:prefix "why_rejected" in
     { alt_option; alt_why_rejected })

let decode_failure_mode_spec idx : failure_mode_spec Json_decode.t =
  let open Json_decode in
  let prefix = Printf.sprintf "chapters.design.failure_modes[%d]" idx in
  object_ ~scope:prefix
    (let+ fm_scenario = decode_req_non_empty ~label:prefix "scenario"
     and+ fm_mitigation = decode_req_non_empty ~label:prefix "mitigation" in
     { fm_scenario; fm_mitigation })

let decode_obj_list ~field:name item_dec : 'a list Json_decode.t =
  let open Json_decode in
  opt_field_default name [] (list_items ~field:name item_dec)

let decode_design_chapter : design_chapter Json_decode.t =
  let open Json_decode in
  object_ ~scope:"chapters.design"
    (let+ ds_data_models = decode_string_list_field ~field:"data_models" ~allow_empty:true
     and+ ds_state_machine = decode_string_list_field ~field:"state_machine" ~allow_empty:true
     and+ ds_functions = decode_string_list_field ~field:"functions" ~allow_empty:true
     and+ ds_diagrams = decode_obj_list ~field:"diagrams" decode_diagram_spec
     and+ ds_alternatives = decode_obj_list ~field:"alternatives_considered" decode_alternative_spec
     and+ ds_failure_modes = decode_obj_list ~field:"failure_modes" decode_failure_mode_spec in
     { ds_data_models; ds_state_machine; ds_functions;
       ds_diagrams; ds_alternatives; ds_failure_modes })

let decode_decision_entry idx : decision_entry Json_decode.t =
  let open Json_decode in
  let prefix = Printf.sprintf "chapters.decisions[%d]" idx in
  let opt_trimmed name =
    opt_field_default name "" (function
      | `String s -> Ok (String.trim s)
      | _ -> Error [ prefix ^ "." ^ name ^ " must be a string" ]) in
  let decode_date =
    opt_field_default "date" "" (function
      | `String s ->
          let t = String.trim s in
          if t = "" || valid_date_yyyy_mm_dd t then Ok t
          else Error [ prefix ^ ".date invalid: " ^ s ]
      | _ -> Error [ prefix ^ ".date must be a YYYY-MM-DD string" ]) in
  object_ ~scope:prefix
    (let+ dc_topic = decode_req_non_empty ~label:prefix "topic"
     and+ dc_before = opt_trimmed "before"
     and+ dc_after = decode_req_non_empty ~label:prefix "after"
     and+ dc_owner_words = opt_trimmed "owner_words"
     and+ dc_date = decode_date in
     { dc_topic; dc_before; dc_after; dc_owner_words; dc_date })

let decode_rc_finding idx : red_chair_finding Json_decode.t =
  let open Json_decode in
  let prefix = Printf.sprintf "chapters.red_chair.findings[%d]" idx in
  let decode_enum key ~valid ~missing_msg =
    fun j ->
      match assoc_opt key j with
      | Some (`String s) when String.trim s <> "" ->
          let t = String.trim s in
          if List.mem t valid then Ok t
          else Error [ prefix ^ "." ^ key ^ " invalid: " ^ t ]
      | _ -> Error [ prefix ^ "." ^ key ^ " " ^ missing_msg ] in
  let decode_rule_id j =
    match assoc_opt "rule_id" j with
    | Some (`String s) when String.trim s <> "" -> Ok (String.trim s)
    | _ ->
        (match assoc_opt "chapter" j with
         | Some (`String s) when String.trim s <> "" -> Ok (String.trim s)
         | _ -> Error [ prefix ^ ".rule_id must be a non-empty string" ]) in
  object_ ~scope:prefix
    (let+ rc_id = decode_req_non_empty ~label:prefix "id"
     and+ rc_rule_id = decode_rule_id
     and+ rc_layer = decode_enum "layer" ~valid:valid_rc_layers ~missing_msg:"must be deterministic|llm"
     and+ rc_severity = decode_enum "severity" ~valid:valid_rc_severities ~missing_msg:"must be critical|major|minor"
     and+ rc_claim = decode_req_non_empty ~label:prefix "claim"
     and+ rc_evidence = decode_req_non_empty ~label:prefix "evidence"
     and+ rc_disposition =
       decode_enum "disposition" ~valid:valid_rc_dispositions
         ~missing_msg:"must be open|settled|followup_node|deferred"
     and+ rc_resolution = decode_optional_str ~field:"resolution" in
     { rc_id; rc_rule_id; rc_layer; rc_severity; rc_claim;
       rc_evidence; rc_disposition; rc_resolution })

let decode_open_question idx : open_question Json_decode.t =
  let open Json_decode in
  let prefix = Printf.sprintf "chapters.red_chair.open_questions[%d]" idx in
  object_ ~scope:prefix
    (let+ oq_question = decode_req_non_empty ~label:prefix "question"
     and+ oq_owner =
       (fun j ->
         match assoc_opt "owner" j with
         | Some (`String s) when String.trim s <> "" -> Ok (String.trim s)
         | _ -> Ok "owner") in
     { oq_question; oq_owner })

let decode_red_chair_chapter : red_chair_chapter Json_decode.t =
  let open Json_decode in
  object_ ~scope:"chapters.red_chair"
    (let+ rc_findings = decode_obj_list ~field:"findings" decode_rc_finding
     and+ rc_open_questions = decode_obj_list ~field:"open_questions" decode_open_question
     and+ rc_context_citations = decode_string_list_field ~field:"context_citations" ~allow_empty:true in
     { rc_findings; rc_open_questions; rc_context_citations })

let decode_optional_chapters : chapters option Json_decode.t =
  let open Json_decode in
  opt_field "chapters" (function
    | `Assoc _ as c ->
        (let+ ch_shape = opt_field "shape" decode_shape_chapter
         and+ ch_scope = opt_field "scope" decode_scope_chapter
         and+ ch_contract = opt_field "contract" decode_contract_chapter
         and+ ch_design = opt_field "design" decode_design_chapter
         and+ ch_decisions = decode_obj_list ~field:"decisions" decode_decision_entry
         and+ ch_red_chair = opt_field "red_chair" decode_red_chair_chapter in
         { ch_shape; ch_scope; ch_contract; ch_design; ch_decisions; ch_red_chair }) c
    | _ -> Error [ "chapters must be an object or null" ])

let decode_acceptance ~prefix : acceptance Json_decode.t =
  let open Json_decode in
  fun obj ->
    match assoc_opt "acceptance" obj with
    | Some (`Assoc _ as a) ->
        (let+ objective = decode_req_non_empty ~label:(prefix ^ ".acceptance") "objective"
         and+ prove_by = decode_string_list_field ~field:"prove_by" ~allow_empty:false
         and+ done_when = decode_req_non_empty ~label:(prefix ^ ".acceptance") "done_when"
         and+ trace = decode_raw_lines_field ~field:"trace" in
         { objective; prove_by; done_when; trace }) a
    | _ -> Error [ prefix ^ ".acceptance must be an object" ]

let decode_node idx : node_spec Json_decode.t =
  let open Json_decode in
  let prefix = Printf.sprintf "nodes[%d]" idx in
  function
  | `Assoc _ as j ->
      let raw_id =
        match assoc_opt "id" j with
        | Some (`String s) when String.trim s <> "" -> String.trim s
        | _ -> "" in
      let label = if raw_id <> "" then "node " ^ raw_id else prefix in
      let decode_id _ =
        if raw_id = "" then Error [ prefix ^ ".id must be a non-empty string" ]
        else if not (Store.valid_slug raw_id) then Error [ prefix ^ ".id is not a valid slug: " ^ raw_id ]
        else if List.mem raw_id Store.reserved_slugs then Error [ prefix ^ ".id uses reserved slug: " ^ raw_id ]
        else Ok raw_id in
      let decode_node_num =
        opt_field_default "node" raw_id (function
          | `String s when String.trim s <> "" -> Ok (String.trim s)
          | _ -> Error [ label ^ ".node must be a non-empty string" ]) in
      let decode_kind =
        opt_field_default "kind" Store.Code (function
          | `String k ->
              (match Store.node_kind_of_string k with
               | Some nk -> Ok nk
               | None -> Error [ label ^ " has invalid kind: " ^ k ])
          | _ -> Error [ label ^ ".kind must be a string" ]) in
      let decode_lane =
        opt_field_default "lane" "standard" (function
          | `String l when List.mem l valid_lanes -> Ok l
          | `String l -> Error [ label ^ " has invalid lane: " ^ l ]
          | _ -> Error [ label ^ ".lane must be a string" ]) in
      let decode_deps obj =
        match decode_string_list_field ~field:"depends_on" ~allow_empty:true obj with
        | Error _ as e -> e
        | Ok xs ->
            let deps = xs |> List.map Store.canon_node_id |> dedup in
            let bad =
              List.filter_map (fun d ->
                if Store.valid_slug d then None else Some (label ^ " has invalid dep slug: " ^ d)) deps in
            if bad = [] then Ok deps else Error bad in
      let decode_target =
        opt_field "target" (function
          | `String s when String.trim s <> "" -> Ok (String.trim s)
          | _ -> Error [ label ^ ".target must be a non-empty string" ]) in
      let decode_max_iter =
        opt_field "max_iterations" (function
          | `Int n when n >= 1 -> Ok n
          | _ -> Error [ label ^ ".max_iterations must be a positive integer" ]) in
      let check_explore kind target =
        if kind = Store.Explore && target = None then
          Error [ label ^ " (explore) requires non-empty target" ]
        else Ok () in
      (let* (id, node, title, kind, lane, depends_on, intent, output, target, max_iterations, design, pseudocode, notes, acceptance) =
         let+ id = decode_id
         and+ node = decode_node_num
         and+ title = decode_req_non_empty ~label "title"
         and+ kind = decode_kind
         and+ lane = decode_lane
         and+ depends_on = decode_deps
         and+ intent = decode_req_non_empty ~label "intent"
         and+ output = decode_req_non_empty ~label "output"
         and+ target = decode_target
         and+ max_iterations = decode_max_iter
         and+ design = decode_optional_str ~field:"design"
         and+ pseudocode = decode_raw_lines_field ~field:"pseudocode"
         and+ notes = decode_string_list_field ~field:"notes" ~allow_empty:true
         and+ acceptance = decode_acceptance ~prefix:label in
         (id, node, title, kind, lane, depends_on, intent, output, target, max_iterations, design, pseudocode, notes, acceptance) in
       fun _ ->
         Result.map
           (fun () ->
             { id; node; title; kind; lane; depends_on; intent; output;
               acceptance; target; max_iterations; design; pseudocode; notes })
           (check_explore kind target)) j
  | _ -> Error [ prefix ^ " must be an object" ]

let validate_nodes_graph (nodes : node_spec list) =
  let seen = Hashtbl.create (List.length nodes) in
  let dup_errs =
    List.filter_map (fun (n : node_spec) ->
      if n.id = "" then None
      else
        let c = Store.canon_node_id n.id in
        if Hashtbl.mem seen c then Some ("duplicate node id: " ^ n.id)
        else (Hashtbl.add seen c (); None)) nodes in
  let unknown_errs =
    List.concat_map (fun (n : node_spec) ->
      List.filter_map (fun d ->
        if Hashtbl.mem seen (Store.canon_node_id d) then None
        else Some (Printf.sprintf "node %s depends on unknown node %s" n.id d)) n.depends_on) nodes in
  match dup_errs @ unknown_errs with
  | (_ :: _) as es -> Error es
  | [] ->
      let dgraph = List.map (fun (n : node_spec) -> (Store.canon_node_id n.id, n.depends_on)) nodes in
      let rec check_cycles = function
        | [] -> Ok nodes
        | (n : node_spec) :: rest ->
            (match Store.dep_cycle_through dgraph (Store.canon_node_id n.id) with
             | Some cyc -> Error [ "dependency cycle: " ^ String.concat " -> " cyc ]
             | None -> check_cycles rest) in
      check_cycles nodes

let decode_spec : t Json_decode.t =
  let open Json_decode in
  let decode_version j =
    match assoc_opt "version" j with
    | Some (`Int 1) -> Ok 1
    | Some (`Int v) -> Error [ Printf.sprintf "unsupported spec version: %d (expected 1)" v ]
    | _ -> Error [ "version must be integer 1" ] in
  let decode_quest j =
    match assoc_opt "quest" j with
    | Some (`String s) when String.trim s <> "" ->
        let t = String.trim s in
        if not (Store.valid_slug t) then Error [ "quest is not a valid slug: " ^ t ]
        else if List.mem t Store.reserved_slugs then Error [ "quest uses reserved slug: " ^ t ]
        else Ok t
    | _ -> Error [ "quest must be a non-empty string" ] in
  let decode_goal_type =
    opt_field_default "goal_type" "default" (function
      | `String s when String.trim s <> "" -> Ok (String.trim s)
      | _ -> Error [ "goal_type must be a non-empty string" ]) in
  let decode_bump j =
    match assoc_opt "bump" j with
    | Some (`String s) when String.trim s <> "" ->
        let b = String.trim s in
        if List.mem b valid_bumps then Ok b
        else Error [ "invalid bump: " ^ b ^ " (expected major|minor|patch|none)" ]
    | _ -> Error [ "bump must be one of major, minor, patch, none" ] in
  let decode_home_repo =
    opt_field_default "home_repo" "" (function
      | `String s -> Ok (String.trim s)
      | _ -> Error [ "home_repo must be a string" ]) in
  let decode_quest_deps j =
    match decode_string_list_field ~field:"depends_on" ~allow_empty:true j with
    | Error _ as e -> e
    | Ok xs ->
        let deps = dedup xs in
        let bad =
          List.filter_map (fun d ->
            if Store.valid_slug d then None else Some ("quest depends_on has invalid slug: " ^ d)) deps in
        if bad = [] then Ok deps else Error bad in
  let decode_nodes j =
    match assoc_opt "nodes" j with
    | Some (`List _ as l) ->
        (match non_empty_list ~field:"nodes" decode_node l with
         | Ok ns -> validate_nodes_graph ns
         | Error _ as e -> e)
    | _ -> Error [ "nodes must be a non-empty array" ] in
  function
  | `Assoc _ as root ->
      (let+ version = decode_version
       and+ quest = decode_quest
       and+ status = decode_optional_status
       and+ date = decode_optional_date
       and+ title = decode_req_non_empty ~label:"" "title"
       and+ tldr = decode_req_non_empty ~label:"" "tldr"
       and+ goal_type = decode_goal_type
       and+ bump = decode_bump
       and+ home_repo = decode_home_repo
       and+ lifecycle = decode_optional_lifecycle
       and+ blast_radius = decode_optional_blast_radius
       and+ depends_on = decode_quest_deps
       and+ chapters = decode_optional_chapters
       and+ nodes = decode_nodes in
       { version; quest; status; date; title; tldr; goal_type; bump; home_repo;
         lifecycle; blast_radius; depends_on; chapters; nodes }) root
  | _ -> Error [ "quest.json root must be a JSON object" ]

let parse_json j = Json_decode.run decode_spec j

let parse_string raw =
  try parse_json (Yojson.Safe.from_string raw)
  with Yojson.Json_error msg -> Error [ "malformed JSON: " ^ msg ]

(* ---------- Pure status extraction, resolution, rewriting & diffing ---------- *)

let extract_status_from_raw raw =
  try
    match Yojson.Safe.from_string raw with
    | `Assoc fs ->
        (match List.assoc_opt "status" fs with
         | Some (`String s) ->
             let t = String.trim s in
             if valid_status t then Some t else None
         | _ -> None)
    | _ -> None
  with Yojson.Json_error _ -> None

let extract_md_frontmatter_status text =
  let lines = String.split_on_char '\n' text in
  match lines with
  | first :: rest when String.trim first = "---" ->
      let rec go = function
        | [] -> None
        | l :: _ when String.trim l = "---" -> None
        | l :: r ->
            (match String.index_opt l ':' with
             | Some i when String.trim (String.sub l 0 i) = "status" ->
                 let v = String.trim (String.sub l (i + 1) (String.length l - i - 1)) in
                 if v = "" then None else Some v
             | _ -> go r) in
      go rest
  | _ -> None

(* Strict precedence: quest.json .status (when present & valid) > QUEST.md frontmatter status.
   Falls through when an older hybrid quest.json omits "status". *)
let resolve_status ~quest_json_raw ~quest_md_raw =
  let from_json =
    match quest_json_raw with
    | Some raw -> extract_status_from_raw raw
    | None -> None in
  match from_json with
  | Some _ as hit -> hit
  | None ->
      (match quest_md_raw with
       | Some md -> extract_md_frontmatter_status md
       | None -> None)

(* Key-preserving top-level "status" rewrite (parallel to Quest_map.rewrite_map_status_json). *)
let rewrite_quest_status_json ~new_status raw =
  if not (valid_status new_status) then
    Error ("invalid status: " ^ new_status ^ " (expected proposed|active|landed|canceled)")
  else
    try
      match Yojson.Safe.from_string raw with
      | `Assoc fs ->
          let replaced = ref false in
          let fs' =
            List.map (fun (k, v) ->
              if k = "status" then (replaced := true; (k, `String new_status))
              else (k, v)) fs in
          let fs'' =
            if !replaced then fs'
            else
              let rec insert acc = function
                | [] -> List.rev (("status", `String new_status) :: acc)
                | (("quest", _) as hd) :: tl ->
                    List.rev_append acc (hd :: ("status", `String new_status) :: tl)
                | hd :: tl -> insert (hd :: acc) tl in
              insert [] fs' in
          Ok (Yojson.Safe.pretty_to_string (`Assoc fs'') ^ "\n")
      | _ -> Error "quest.json root must be a JSON object"
    with Yojson.Json_error msg -> Error ("invalid JSON: " ^ msg)

let rec canonicalize_json = function
  | `Assoc fs ->
      let sorted =
        List.map (fun (k, v) -> (k, canonicalize_json v)) fs
        |> List.sort (fun (a, _) (b, _) -> String.compare a b) in
      `Assoc sorted
  | `List xs -> `List (List.map canonicalize_json xs)
  | other -> other

let strip_top_key key = function
  | `Assoc fs ->
      canonicalize_json (`Assoc (List.filter (fun (k, _) -> k <> key) fs))
  | other -> canonicalize_json other

(* True iff both are valid JSON objects, top-level "status" changed,
   and every other key/value (nodes, chapters, bump, unknown keys) is identical. *)
let is_status_only_json_diff ~before ~after =
  try
    match Yojson.Safe.from_string before, Yojson.Safe.from_string after with
    | (`Assoc bf as bj), (`Assoc af as aj) ->
        let bst = List.assoc_opt "status" bf in
        let ast = List.assoc_opt "status" af in
        bst <> ast
        && Yojson.Safe.equal (strip_top_key "status" bj) (strip_top_key "status" aj)
    | _ -> false
  with Yojson.Json_error _ -> false

(* ---------- Scoped lifecycle resolution & stage-gated blast_radius ---------- *)

(* Extract (map_id, is_active, map_lifecycle) from a map.json string if it is
   non-canceled and lists [quest] in its quests[] array. Pure, zero bp3_map dep. *)
let enclosing_map_entry_of_json ~quest raw =
  let non_empty_field k obj =
    match Json_decode.assoc_opt k obj with
    | Some (`String s) when String.trim s <> "" -> Some (String.trim s)
    | _ -> None in
  try
    let j = Yojson.Safe.from_string raw in
    match Json_decode.assoc_opt "status" j with
    | Some (`String "canceled") -> None
    | Some (`String st) ->
        let is_active = (st = "active") in
        let map_id = Option.value (non_empty_field "id" j) ~default:"" in
        let has_quest = match Json_decode.assoc_opt "quests" j with
          | Some (`List qs) ->
              List.exists (fun q -> non_empty_field "slug" q = Some quest) qs
          | _ -> false in
        if not has_quest then None
        else
          let lc = match Json_decode.assoc_opt "lifecycle" j with
            | Some (`String s) -> Backpack.lifecycle_of_string (String.trim s)
            | _ -> None in
          Some (map_id, is_active, lc)
    | _ -> None
  with Yojson.Json_error _ -> None

(* Strict precedence: quest.lifecycle > enclosing map.lifecycle > repo.lifecycle.
   Zero silent defaults: returns Ok None when unresolved, or Error (`Ambiguous ids)
   when multiple non-canceled maps containing this quest declare conflicting lifecycles. *)
let resolve_lifecycle ~quest_lc ~map_lcs ~repo_lc =
  match quest_lc with
  | Some lc -> Ok (Some (lc, Quest_src))
  | None ->
      let active_maps = List.filter (fun (_, act, _) -> act) map_lcs in
      let pool = if active_maps <> [] then active_maps else map_lcs in
      let with_lc =
        List.filter_map (fun (id, _, lc_opt) ->
          match lc_opt with Some lc -> Some (id, lc) | None -> None) pool in
      let distinct_lcs =
        List.fold_left (fun acc (_, lc) -> if List.mem lc acc then acc else lc :: acc) [] with_lc in
      (match distinct_lcs with
       | _ :: _ :: _ ->
           let ids = List.map fst with_lc |> List.sort_uniq String.compare in
           Error (`Ambiguous ids)
       | [ lc ] -> Ok (Some (lc, Map_src))
       | [] ->
           (match repo_lc with
            | Some lc -> Ok (Some (lc, Repo_src))
            | None -> Ok None))

let validate_for_lifecycle ~effective_lifecycle (spec : t) =
  let check_br ~require_rollback br =
    let es =
      List.filter_map Fun.id
        [
          (if br.br_surfaces = [] then Some "blast_radius.surfaces must be non-empty" else None);
          (if String.trim br.br_backwards_compat = "" then Some "blast_radius.backwards_compat must be non-empty" else None);
          (if require_rollback then
             match br.br_rollback with
             | Some r when String.trim r <> "" -> None
             | _ -> Some "blast_radius.rollback is required for lifecycle prod"
           else None);
        ] in
    if es = [] then Ok () else Error (`Invalid es) in
  match effective_lifecycle with
  | None -> Error `Missing_lifecycle
  | Some Backpack.Alpha -> Ok ()
  | Some Backpack.Beta ->
      (match spec.blast_radius with
       | None -> Error (`Invalid [ "blast_radius is required for lifecycle beta" ])
       | Some br -> check_br ~require_rollback:false br)
  | Some Backpack.Prod ->
      (match spec.blast_radius with
       | None -> Error (`Invalid [ "blast_radius is required for lifecycle prod" ])
       | Some br -> check_br ~require_rollback:true br)

let render_blast_radius br =
  let base =
    Printf.sprintf "surfaces=%s; backwards_compat=%s"
      (String.concat ", " br.br_surfaces) br.br_backwards_compat in
  match br.br_rollback with
  | Some r when String.trim r <> "" -> base ^ "; rollback=" ^ r
  | _ -> base

(* Deterministic topological order preserving input order among ready nodes. *)
let topo_sort (nodes : node_spec list) =
  let rec loop (placed : node_spec list) (remaining : node_spec list) =
    match remaining with
    | [] -> Ok (List.rev placed)
    | _ ->
        let placed_ids = List.map (fun (n : node_spec) -> Store.canon_node_id n.id) placed in
        let ready, blocked =
          List.partition (fun (n : node_spec) ->
            List.for_all (fun d -> List.mem (Store.canon_node_id d) placed_ids) n.depends_on) remaining in
        match ready with
        | [] ->
            let ids = List.map (fun (n : node_spec) -> n.id) blocked in
            Error [ "dependency cycle involving: " ^ String.concat ", " ids ]
        | _ -> loop (List.rev_append ready placed) blocked in
  loop [] nodes

let find_node spec node_id =
  let want = Store.canon_node_id node_id in
  List.find_opt (fun n -> Store.canon_node_id n.id = want) spec.nodes

let render_acceptance n =
  let a = n.acceptance in
  let trace_part =
    match a.trace with
    | [] -> ""
    | lines ->
        "Design trace:\n\n```text\n" ^ String.concat "\n" lines ^ "\n```\n\n" in
  let prove = String.concat "; " a.prove_by in
  Printf.sprintf "%sRunnable goal block:\n- **objective:** %s\n- **prove by:** %s\n- **done when:** %s"
    trace_part a.objective prove a.done_when

(* Owner-settled Research/Explore JSON diff guard (2026-11-27, extended 2026-12-02):
   when a Research or Explore node modifies docs/quests/<quest>/quest.json,
   permit edits ONLY to non-self `todo` node entries. Refuses quest-level
   header/status/chapters/unknown-key edits, adding/removing nodes, malformed
   specs, or edits to own or non-todo nodes. *)
let json_diff_violations ~quest ~self_node ~node_state_of ~before_json ~after_json =
  let qpath = Store.quest_json_path quest in
  match before_json, after_json with
  | Some b_raw, Some a_raw ->
      let raw_header_same =
        try
          let bj = Yojson.Safe.from_string b_raw in
          let aj = Yojson.Safe.from_string a_raw in
          Yojson.Safe.equal (strip_top_key "nodes" bj) (strip_top_key "nodes" aj)
        with Yojson.Json_error _ -> false in
      if not raw_header_same then Error [ qpath ]
      else
        (match parse_string b_raw, parse_string a_raw with
         | Ok b, Ok a ->
             let header_same =
               b.version = a.version && b.quest = a.quest && b.status = a.status
               && b.date = a.date && b.title = a.title && b.tldr = a.tldr
               && b.goal_type = a.goal_type && b.bump = a.bump
               && b.home_repo = a.home_repo && b.lifecycle = a.lifecycle
               && b.blast_radius = a.blast_radius && b.depends_on = a.depends_on
               && b.chapters = a.chapters in
             if not header_same then Error [ qpath ]
             else
               let to_map ns =
                 let tbl = Hashtbl.create (List.length ns) in
                 List.iter (fun n -> Hashtbl.replace tbl (Store.canon_node_id n.id) n) ns;
                 tbl in
               let bm = to_map b.nodes and am = to_map a.nodes in
               let all_ids =
                 dedup (List.map (fun n -> Store.canon_node_id n.id) (b.nodes @ a.nodes)) in
               let self_canon = Store.canon_node_id self_node in
               let ok_node id =
                 match Hashtbl.find_opt bm id, Hashtbl.find_opt am id with
                 | Some nb, Some na ->
                     if nb = na then true
                     else id <> self_canon && node_state_of id = Some "todo"
                 | _ -> false (* adding or deleting nodes in quest.json is refused *) in
               if List.for_all ok_node all_ids then Ok ()
               else Error [ qpath ]
         | _ -> Error [ qpath ])
  | _ -> Error [ qpath ]

let render_node_md (spec : t) (n : node_spec) =
  let deps_str = match n.depends_on with [] -> "none" | ds -> String.concat ", " ds in
  let target_row = match n.target with
    | Some t -> Printf.sprintf "| Target | %s |\n" t
    | None -> "" in
  let max_iter_row = match n.max_iterations with
    | Some m -> Printf.sprintf "| Max iterations | %d |\n" m
    | None -> "" in
  Printf.sprintf
    "---\nnode: %s\n---\n\n<!-- GENERATED view from docs/quests/%s/quest.json (single source of truth). -->\n\n# %s - %s\n\nTL;DR\n%s\n\n## Acceptance gates\n\n%s\n\n## Tables\n\n| Field | Value |\n|---|---|\n| Intent | %s |\n| Kind | `%s` |\n| Lane | `%s` |\n| Output | %s |\n%s%s| Depends on | %s |\n"
    n.node spec.quest n.node n.title n.intent
    (render_acceptance n)
    n.intent (Store.node_kind_to_string n.kind) n.lane n.output
    target_row max_iter_row deps_str

let render_quest_md (spec : t) =
  let status_str = Option.value spec.status ~default:"proposed" in
  let date_line = match spec.date with Some d -> "date: " ^ d ^ "\n" | None -> "" in
  let repo_line = if spec.home_repo = "" then "" else "home_repo: " ^ spec.home_repo ^ "\n" in
  let lc_line = match spec.lifecycle with
    | Some lc -> "lifecycle: " ^ Backpack.lifecycle_to_string lc ^ "\n"
    | None -> "" in
  let br_section = match spec.lifecycle, spec.blast_radius with
    | Some Backpack.Alpha, None -> "\n## Blast radius\n\nSkipped (lifecycle: alpha).\n"
    | _, Some br -> "\n## Blast radius\n\n" ^ render_blast_radius br ^ "\n"
    | _, None -> "" in
  let rows =
    List.map (fun (n : node_spec) ->
      Printf.sprintf "| [%s - %s](nodes/%s/NODE.md) | `%s` | %s |"
        n.node n.title n.id (Store.node_kind_to_string n.kind) n.intent) spec.nodes
    |> String.concat "\n" in
  Printf.sprintf
    "---\nstatus: %s\n%s%sgoal_type: %s\nbump: %s\n%s---\n\n<!-- GENERATED view from docs/quests/%s/quest.json (single source of truth). -->\n\n# %s\n\nTL;DR\n%s\n%s\n## Nodes\n\n| Node | Kind | Intent |\n|---|---|---|\n%s\n"
    status_str date_line repo_line spec.goal_type spec.bump lc_line spec.quest spec.title spec.tldr br_section rows
