(* quest_spec — pure parser, validator, topological sorter, brief renderer,
   lifecycle/blast_radius gate, status helpers/rewriter,
   nested Quest Chapters, and Research/Explore JSON diff guard for declarative
   quest.json v1 specs (Ticket #12, Ticket #16, Ticket #18). *)

type prove_by = {
  pb_cmds : string list;
  pb_checks : string list;
  pb_legacy : bool;
}

type acceptance = {
  objective : string;
  prove_by : prove_by;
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

type sota_ref = {
  sr_source : string;
  sr_takeaway : string;
}

type preflight_research =
  | Preflight_full of {
      pf_summary : string;
      pf_files_read : string list;
      pf_sota_refs : sota_ref list;
      pf_constraints_challenged : string list;
    }
  | Preflight_waived of {
      pf_reason : string;
      pf_from_map : string option;
    }

type shape_chapter = {
  sh_problem : string option;
  sh_goal : string option;
  sh_demo : string list;
  sh_success_picture : string list;
  sh_preflight_research : preflight_research option;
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
  ds_blueprint : Blueprint.declaration option;
  ds_correctness_radius : Blueprint.radius option;
  ds_perf_radius : Blueprint.radius option;
  ds_summary : string option;
  ds_data_models : string list;
  ds_state_machine : string list;
  ds_functions : string list;
  ds_layout : string list;
  ds_names : string list;
  ds_concepts : string list;
  ds_pseudocode : string list;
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

type node_chapters = {
  nc_contract : contract_chapter option;
  nc_design : design_chapter option;
  nc_decisions : decision_entry list;
}

type node_spec = {
  id : string;
  node : string;
  title : string;
  tldr : string option;
  kind : Store.node_kind;
  lane : string;
  lane_explicit : bool;
  depends_on : string list;
  intent : string;
  output : string;
  acceptance : acceptance;
  target : string option;
  max_iterations : int option;
  notes : string list;
  chapters : node_chapters option;
}

type chapters = {
  ch_nodes : node_spec list;
  ch_shape : shape_chapter option;
  ch_scope : scope_chapter option;
  ch_contract : contract_chapter option;
  ch_design : design_chapter option;
  ch_decisions : decision_entry list;
  ch_red_chair : red_chair_chapter option;
}

type prerequisite_probe = Tool_list | Tool_health of string
type prerequisite = { probe : prerequisite_probe; remediation : string }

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
  closes_tickets : int list;
  auto_land : bool;
  prerequisites : prerequisite list;
  chapters : chapters;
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
         and+ br_surfaces = string_list_field ~allow_empty:false "surfaces"
         and+ br_backwards_compat = req_non_empty_string ~scope:"blast_radius" "backwards_compat"
         and+ br_rollback =
           opt_field "rollback" (function
             | `String s when String.trim s <> "" -> Ok (String.trim s)
             | _ -> Error [ "blast_radius.rollback must be a non-empty string or null" ]) in
         { br_surfaces; br_backwards_compat; br_rollback }) b
    | _ -> Error [ "blast_radius must be an object or null" ])

(* ---------- Chapters decoders ---------- *)

let decode_sota_ref idx : sota_ref Json_decode.t =
  let open Json_decode in
  let prefix = Printf.sprintf "chapters.shape.preflight_research.sota_refs[%d]" idx in
  strict_object ~scope:prefix ~allowed:[ "source"; "takeaway" ]
    (let+ sr_source = req_non_empty_string ~scope:prefix "source"
     and+ sr_takeaway = req_non_empty_string ~scope:prefix "takeaway" in
     { sr_source; sr_takeaway })

let decode_preflight_research : preflight_research Json_decode.t =
  let open Json_decode in
  let scope = "chapters.shape.preflight_research" in
  function
  | `Assoc _ as obj ->
      (match assoc_opt "mode" obj with
       | Some (`String "full") ->
           strict_object ~scope
             ~allowed:[ "mode"; "summary"; "files_read"; "sota_refs"; "constraints_challenged" ]
             (let+ pf_summary = req_non_empty_string ~scope "summary"
              and+ pf_files_read =
                string_list_field ~missing:(scope ^ ".files_read must be a non-empty array of strings")
                  ~allow_empty:false "files_read"
              and+ pf_sota_refs =
                field ~scope "sota_refs"
                  (non_empty_list ~field:(scope ^ ".sota_refs") decode_sota_ref)
              and+ pf_constraints_challenged =
                string_list_field ~allow_empty:true "constraints_challenged" in
              Preflight_full { pf_summary; pf_files_read; pf_sota_refs; pf_constraints_challenged })
             obj
       | Some (`String "waived") ->
           strict_object ~scope ~allowed:[ "mode"; "reason"; "from_map" ]
             (let+ pf_reason = req_non_empty_string ~scope "reason"
              and+ pf_from_map =
                opt_field "from_map" (non_empty_string ~field:(scope ^ ".from_map")) in
              Preflight_waived { pf_reason; pf_from_map })
             obj
       | Some (`String m) ->
           Error [ scope ^ ".mode invalid: " ^ m ^ " (expected full|waived)" ]
       | _ ->
           Error [ scope ^ ".mode must be full or waived" ])
  | _ -> Error [ scope ^ " must be an object or null" ]

let decode_shape_chapter : shape_chapter Json_decode.t =
  let open Json_decode in
  object_ ~scope:"chapters.shape"
    (let+ sh_problem = decode_optional_str ~field:"problem"
     and+ sh_goal = decode_optional_str ~field:"goal"
     and+ sh_demo = decode_raw_lines_field ~field:"demo"
     and+ sh_success_picture = string_list_field ~allow_empty:true "success_picture"
     and+ sh_preflight_research = opt_field "preflight_research" decode_preflight_research in
     { sh_problem; sh_goal; sh_demo; sh_success_picture; sh_preflight_research })

let decode_scope_chapter : scope_chapter Json_decode.t =
  let open Json_decode in
  object_ ~scope:"chapters.scope"
    (let+ sc_in = string_list_field ~allow_empty:true "in"
     and+ sc_out = string_list_field ~allow_empty:true "out" in
     { sc_in; sc_out })

let decode_contract_chapter : contract_chapter Json_decode.t =
  let open Json_decode in
  object_ ~scope:"chapters.contract"
    (let+ ct_inputs = string_list_field ~allow_empty:true "inputs"
     and+ ct_outputs = string_list_field ~allow_empty:true "outputs"
     and+ ct_error_codes = string_list_field ~allow_empty:true "error_codes" in
     { ct_inputs; ct_outputs; ct_error_codes })

let decode_diagram_spec idx : diagram_spec Json_decode.t =
  let open Json_decode in
  let prefix = Printf.sprintf "chapters.design.diagrams[%d]" idx in
  object_ ~scope:prefix
    (let+ dg_title = req_non_empty_string ~scope:prefix "title"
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
    (let+ alt_option = req_non_empty_string ~scope:prefix "option"
     and+ alt_why_rejected = req_non_empty_string ~scope:prefix "why_rejected" in
     { alt_option; alt_why_rejected })

let decode_failure_mode_spec idx : failure_mode_spec Json_decode.t =
  let open Json_decode in
  let prefix = Printf.sprintf "chapters.design.failure_modes[%d]" idx in
  object_ ~scope:prefix
    (let+ fm_scenario = req_non_empty_string ~scope:prefix "scenario"
     and+ fm_mitigation = req_non_empty_string ~scope:prefix "mitigation" in
     { fm_scenario; fm_mitigation })

let decode_obj_list ~field:name item_dec : 'a list Json_decode.t =
  let open Json_decode in
  opt_field_default name [] (list_items ~field:name item_dec)

let decode_design_chapter : design_chapter Json_decode.t =
  let open Json_decode in
  object_ ~scope:"chapters.design"
    (let+ () = check_no_dup_keys ~scope:"chapters.design"
     and+ ds_blueprint = Blueprint.optional "blueprint" Blueprint.decode_declaration
     and+ ds_correctness_radius = Blueprint.radius "correctness_radius"
     and+ ds_perf_radius = Blueprint.radius "perf_radius"
     and+ ds_summary = decode_optional_str ~field:"summary"
     and+ ds_data_models = string_list_field ~allow_empty:true "data_models"
     and+ ds_state_machine = string_list_field ~allow_empty:true "state_machine"
     and+ ds_functions = string_list_field ~allow_empty:true "functions"
     and+ ds_layout = decode_raw_lines_field ~field:"layout"
     and+ ds_names = decode_raw_lines_field ~field:"names"
     and+ ds_concepts = decode_raw_lines_field ~field:"concepts"
     and+ ds_pseudocode = decode_raw_lines_field ~field:"pseudocode"
     and+ ds_diagrams = decode_obj_list ~field:"diagrams" decode_diagram_spec
     and+ ds_alternatives = decode_obj_list ~field:"alternatives_considered" decode_alternative_spec
     and+ ds_failure_modes = decode_obj_list ~field:"failure_modes" decode_failure_mode_spec in
     { ds_summary; ds_data_models; ds_state_machine; ds_functions;
       ds_layout; ds_names; ds_concepts; ds_pseudocode;
       ds_diagrams; ds_alternatives; ds_failure_modes;
       ds_blueprint; ds_correctness_radius; ds_perf_radius })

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
    (let+ dc_topic = req_non_empty_string ~scope:prefix "topic"
     and+ dc_before = opt_trimmed "before"
     and+ dc_after = req_non_empty_string ~scope:prefix "after"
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
    (let+ rc_id = req_non_empty_string ~scope:prefix "id"
     and+ rc_rule_id = decode_rule_id
     and+ rc_layer = decode_enum "layer" ~valid:valid_rc_layers ~missing_msg:"must be deterministic|llm"
     and+ rc_severity = decode_enum "severity" ~valid:valid_rc_severities ~missing_msg:"must be critical|major|minor"
     and+ rc_claim = req_non_empty_string ~scope:prefix "claim"
     and+ rc_evidence = req_non_empty_string ~scope:prefix "evidence"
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
    (let+ oq_question = req_non_empty_string ~scope:prefix "question"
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
     and+ rc_context_citations = string_list_field ~allow_empty:true "context_citations" in
     { rc_findings; rc_open_questions; rc_context_citations })

let decode_node_chapters ~label : node_chapters option Json_decode.t =
  let open Json_decode in
  let scope = label ^ ".chapters" in
  let check_node_chapter_keys = function
    | `Assoc fs ->
        let bad =
          List.filter_map (fun (k, _) ->
            if k = "nodes" then
              Some (label ^ ": nested chapters.nodes inside a node is forbidden; keep the execution DAG flat")
            else if List.mem k [ "contract"; "design"; "decisions" ] then None
            else Some ("unknown key " ^ scope ^ "." ^ k)) fs in
        if bad = [] then Ok () else Error bad
    | _ -> Error [ scope ^ " must be an object or null" ] in
  opt_field "chapters" (function
    | `Assoc _ as c ->
        (let+ () = check_no_dup_keys ~scope
         and+ () = check_node_chapter_keys
         and+ nc_contract = opt_field "contract" decode_contract_chapter
         and+ nc_design = opt_field "design" decode_design_chapter
         and+ nc_decisions = decode_obj_list ~field:"decisions" decode_decision_entry in
         { nc_contract; nc_design; nc_decisions }) c
    | _ -> Error [ scope ^ " must be an object or null" ])

let decode_prove_by ~scope : prove_by Json_decode.t =
  let open Json_decode in
  let pb_scope = scope ^ ".prove_by" in
  let decode_obj =
    strict_object ~scope:pb_scope ~allowed:[ "cmds"; "checks" ]
      (let+ pb_cmds =
         opt_field_default "cmds" []
           (string_list ~trim:false ~field:(pb_scope ^ ".cmds") ~allow_empty:true)
       and+ pb_checks =
         opt_field_default "checks" []
           (string_list ~trim:false ~field:(pb_scope ^ ".checks") ~allow_empty:true) in
       { pb_cmds; pb_checks; pb_legacy = false })
    |> with_check
         (fun pb -> pb.pb_cmds <> [] || pb.pb_checks <> [])
         (fun _ -> pb_scope ^ " must declare at least one entry in cmds or checks") in
  fun obj ->
    match assoc_opt "prove_by" obj with
    | None | Some `Null -> Error [ pb_scope ^ " is required" ]
    | Some (`List _ as l) ->
        Result.map (fun pb_cmds -> { pb_cmds; pb_checks = []; pb_legacy = true })
          (string_list ~trim:false ~field:"prove_by" ~allow_empty:false l)
    | Some (`Assoc _ as p) -> decode_obj p
    | Some _ -> Error [ pb_scope ^ " must be an object {cmds, checks} or legacy array of strings" ]

let decode_acceptance ~prefix : acceptance Json_decode.t =
  let open Json_decode in
  let scope = prefix ^ ".acceptance" in
  fun obj ->
    match assoc_opt "acceptance" obj with
    | Some (`Assoc _ as a) ->
        (let+ objective = req_non_empty_string ~scope "objective"
         and+ prove_by = decode_prove_by ~scope
         and+ done_when = req_non_empty_string ~scope "done_when"
         and+ trace = decode_raw_lines_field ~field:"trace" in
         { objective; prove_by; done_when; trace }) a
    | _ -> Error [ scope ^ " must be an object" ]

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
        opt_field_default "lane" ("standard", false) (function
          | `String l when List.mem l valid_lanes -> Ok (l, true)
          | `String l -> Error [ label ^ " has invalid lane: " ^ l ]
          | _ -> Error [ label ^ ".lane must be a string" ]) in
      let decode_deps obj =
        match string_list_field ~allow_empty:true "depends_on" obj with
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
      let check_no_legacy_node_design obj =
        if assoc_opt "design" obj <> None || assoc_opt "pseudocode" obj <> None then
          Error [ label ^ ": node.design and node.pseudocode moved into node.chapters.design" ]
        else Ok () in
      let decode_node_tldr =
        opt_field "tldr" (function
          | `String s -> Ok s
          | _ -> Error [ label ^ ".tldr must be a string" ]) in
      (let* (id, node, title, tldr, kind, (lane, lane_explicit), depends_on, intent, output, target, max_iterations, (), notes, chapters, acceptance) =
         let+ () = check_no_dup_keys ~scope:label
         and+ id = decode_id
         and+ node = decode_node_num
         and+ title = req_non_empty_string ~scope:label "title"
         and+ tldr = decode_node_tldr
         and+ kind = decode_kind
         and+ lane_pair = decode_lane
         and+ depends_on = decode_deps
         and+ intent = req_non_empty_string ~scope:label "intent"
         and+ output = req_non_empty_string ~scope:label "output"
         and+ target = decode_target
         and+ max_iterations = decode_max_iter
         and+ () = check_no_legacy_node_design
         and+ notes = string_list_field ~allow_empty:true "notes"
         and+ chapters = decode_node_chapters ~label
         and+ acceptance = decode_acceptance ~prefix:label in
         (id, node, title, tldr, kind, lane_pair, depends_on, intent, output, target, max_iterations, (), notes, chapters, acceptance) in
       fun _ ->
         Result.map
           (fun () ->
             { id; node; title; tldr; kind; lane; lane_explicit; depends_on; intent; output;
               acceptance; target; max_iterations; notes; chapters })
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

let decode_nodes_array ~field = function
  | `List _ as l ->
      (match Json_decode.non_empty_list ~field decode_node l with
       | Ok ns -> validate_nodes_graph ns
       | Error _ as e -> e)
  | _ -> Error [ field ^ " must be a non-empty array" ]

let node_design (n : node_spec) = Option.bind n.chapters (fun c -> c.nc_design)
let declaration design = Option.bind design (fun d -> d.ds_blueprint)
let quest_pin chapters =
  Option.bind (declaration chapters.ch_design) (fun b -> b.pin)

let check_placement chapters =
  let pinned = Option.is_some (quest_pin chapters) in
  let errors =
    List.filter_map (fun n ->
      match declaration (node_design n) with
      | Some {pin=Some _; _} -> Some (n.id ^ ": local blueprint pin forbidden")
      | Some _ when not pinned -> Some (n.id ^ ": blueprint requires a quest pin")
      | _ -> None) chapters.ch_nodes in
  let errors =
    if not pinned && Option.is_some (declaration chapters.ch_design)
    then "quest blueprint requires a pin" :: errors else errors in
  match errors with [] -> Ok chapters | _ -> Error errors

let decode_chapters : chapters Json_decode.t =
  let open Json_decode in
  let decode_ch_nodes obj =
    match assoc_opt "nodes" obj with
    | Some v -> decode_nodes_array ~field:"chapters.nodes" v
    | None -> Error [ "chapters.nodes must be a non-empty array" ] in
  fun j ->
    match assoc_opt "chapters" j with
    | Some (`Assoc _ as c) ->
        (strict_object ~scope:"chapters"
           ~allowed:[ "nodes"; "shape"; "scope"; "contract"; "design"; "decisions"; "red_chair" ]
           (let+ ch_nodes = decode_ch_nodes
            and+ ch_shape = opt_field "shape" decode_shape_chapter
            and+ ch_scope = opt_field "scope" decode_scope_chapter
            and+ ch_contract = opt_field "contract" decode_contract_chapter
            and+ ch_design = opt_field "design" decode_design_chapter
            and+ ch_decisions = decode_obj_list ~field:"decisions" decode_decision_entry
            and+ ch_red_chair = opt_field "red_chair" decode_red_chair_chapter in
            { ch_nodes; ch_shape; ch_scope; ch_contract; ch_design; ch_decisions; ch_red_chair })) c
    | None -> Error [ "chapters must be an object containing chapters.nodes" ]
    | Some _ -> Error [ "chapters must be a JSON object" ]

(* Only these read operations can be requested by a book. Never pass through argv. *)
let decode_prerequisites : prerequisite list Json_decode.t =
  let open Json_decode in
  let item idx =
    let scope = Printf.sprintf "prerequisites[%d]" idx in
    let decode_probe = function
      | `List [ `String "bp3"; `String "tool"; `String "list"; `String "--format"; `String "json" ] ->
          Ok Tool_list
      | `List [ `String name; `String "health" ] when Store.valid_slug name ->
          Ok (Tool_health name)
      | _ -> Error [ scope ^ ".argv must be bp3 tool list --format json or <registered-tool> health" ] in
    strict_object ~scope ~allowed:[ "argv"; "remediation" ]
      (let+ probe = field ~scope "argv" decode_probe
       and+ remediation =
         with_check (String.for_all (fun c -> Char.code c >= 32 && c <> '\127'))
           (fun _ -> scope ^ ".remediation must be a single line")
           (req_non_empty_string ~scope "remediation") in
       { probe; remediation }) in
  fun root ->
    match assoc_opt "prerequisites" root with
    | None -> Ok []
    | Some (`List xs) when List.length xs > 8 ->
        Error [ "prerequisites accepts at most 8 checks" ]
    | Some j -> list_items ~field:"prerequisites" item j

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
    match string_list_field ~allow_empty:true "depends_on" j with
    | Error _ as e -> e
    | Ok xs ->
        let deps = dedup xs in
        let bad =
          List.filter_map (fun d ->
            match Dep_ref.parse d with
            | Ok _ -> None
            | Error msg -> Some ("quest depends_on: " ^ msg)) deps in
        if bad = [] then Ok deps else Error bad in
  let check_no_top_nodes j =
    match assoc_opt "nodes" j with
    | None -> Ok ()
    | Some _ ->
        Error [ "nodes must live inside chapters.nodes, not at the top level of quest.json (run scripts/migrate-md-to-json)" ] in
  function
  | `Assoc _ as root ->
      (let+ () = check_no_dup_keys ~scope:""
       and+ version = decode_version
       and+ quest = decode_quest
       and+ status = decode_optional_status
       and+ date = decode_optional_date
       and+ title = req_non_empty_string ~scope:"" "title"
       and+ tldr = req_non_empty_string ~scope:"" "tldr"
       and+ goal_type = decode_goal_type
       and+ bump = decode_bump
       and+ home_repo = decode_home_repo
       and+ lifecycle = decode_optional_lifecycle
       and+ blast_radius = decode_optional_blast_radius
       and+ depends_on = decode_quest_deps
       and+ closes_tickets =
         opt_field_default "closes_tickets" [] (pos_unique_ints ~field:"closes_tickets")
       and+ auto_land = opt_field_default "auto_land" false (bool ~field:"auto_land")
       and+ prerequisites = decode_prerequisites
       and+ () = check_no_dup_keys ~scope:""
       and+ () = check_no_top_nodes
       and+ chapters = (fun j -> Result.bind (decode_chapters j) check_placement) in
       { version; quest; status; date; title; tldr; goal_type; bump; home_repo;
         lifecycle; blast_radius; depends_on; closes_tickets; auto_land; prerequisites; chapters }) root
  | _ -> Error [ "quest.json root must be a JSON object" ]

let nodes spec = spec.chapters.ch_nodes

let blueprint_scopes spec =
  let defaults = spec.chapters.ch_design in
  let project n =
    let local = node_design n in
    let rating axis =
      match Option.bind local axis with None -> Option.bind defaults axis | some -> some in
    let declarations = List.filter_map declaration [defaults; local] in
    let checks_used = List.concat_map (fun b -> b.Blueprint.check_refs) declarations
      |> List.sort_uniq compare in
    let components_used =
      List.map fst checks_used @ List.concat_map (fun b -> b.Blueprint.component_refs) declarations
      |> List.sort_uniq compare in
    { Blueprint.node_id=n.id; components_used; checks_used;
      correctness_radius=rating (fun d -> d.ds_correctness_radius);
      perf_radius=rating (fun d -> d.ds_perf_radius) } in
  List.map project (nodes spec)

let resolve_blueprint ~quest ~revision ~blob spec =
  let open Syntax.Result_syntax in
  if spec.quest <> quest then Error ["wrong_source: docs/quests/" ^ quest ^ "/quest.json"]
  else
    let* chapters = check_placement spec.chapters in
    match quest_pin chapters with
    | None -> Ok Blueprint.Unpinned
    | Some pin ->
        let* verified = Blueprint.verify ~quest ~revision ~pin ~blob in
        let+ resolved = Blueprint.resolve verified (blueprint_scopes spec) in
        Blueprint.Pinned resolved

let parse_json j = Json_decode.run decode_spec j

let parse_string raw = Json_decode.run_string decode_spec raw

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

let resolve_status_json = function
  | Some raw -> extract_status_from_raw raw
  | None -> None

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

let strip_chapter_key key = function
  | `Assoc fs ->
      let fs' =
        List.map (fun (k, v) ->
          if k = "chapters" then
            match v with
            | `Assoc cfs -> (k, `Assoc (List.filter (fun (ck, _) -> ck <> key) cfs))
            | other -> (k, other)
          else (k, v)) fs in
      canonicalize_json (`Assoc fs')
  | other -> canonicalize_json other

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
  match List.find_opt (fun n -> Store.canon_node_id n.id = want) spec.chapters.ch_nodes with
  | Some _ as hit -> hit
  | None ->
      List.find_opt
        (fun n -> n.node <> "" && Store.canon_node_id n.node = want)
        spec.chapters.ch_nodes

(* True iff [node_id] (or short [n.node] alias) resolves to a Code node with
   zero transitive downstream Code dependents in [spec]. *)
let is_tail_code_node spec node_id =
  match find_node spec node_id with
  | None -> false
  | Some target when target.kind <> Store.Code -> false
  | Some target ->
      let ns = nodes spec in
      let ncount = List.length ns in
      let kind_by_id = Hashtbl.create ncount in
      let dependents = Hashtbl.create ncount in
      List.iter (fun (n : node_spec) ->
        let nid = Store.canon_node_id n.id in
        Hashtbl.replace kind_by_id nid n.kind;
        List.iter (fun d ->
          let dc = Store.canon_node_id d in
          let prev = Option.value ~default:[] (Hashtbl.find_opt dependents dc) in
          Hashtbl.replace dependents dc (nid :: prev))
          n.depends_on)
        ns;
      let target_id = Store.canon_node_id target.id in
      let visited = Hashtbl.create ncount in
      Hashtbl.replace visited target_id ();
      let rec has_downstream_code = function
        | [] -> false
        | cur :: rest ->
            let nexts = Option.value ~default:[] (Hashtbl.find_opt dependents cur) in
            let rec push acc = function
              | [] -> has_downstream_code acc
              | nxt :: tl ->
                  if Hashtbl.mem visited nxt then push acc tl
                  else begin
                    Hashtbl.replace visited nxt ();
                    match Hashtbl.find_opt kind_by_id nxt with
                    | Some Store.Code -> true
                    | _ -> push (nxt :: acc) tl
                  end in
            push rest nexts in
      not (has_downstream_code [ target_id ])

let render_acceptance n =
  let a = n.acceptance in
  let trace_part =
    match a.trace with
    | [] -> ""
    | lines ->
        "Design trace:\n\n```text\n" ^ String.concat "\n" lines ^ "\n```\n\n" in
  let pb = a.prove_by in
  let prove_lines =
    (if pb.pb_cmds = [] then []
     else [ "- **prove by (cmds):** " ^ String.concat "; " pb.pb_cmds ])
    @ (if pb.pb_checks = [] then []
       else [ "- **prove by (checks):** " ^ String.concat "; " pb.pb_checks ]) in
  let body =
    [ "- **objective:** " ^ a.objective ]
    @ prove_lines
    @ [ "- **done when:** " ^ a.done_when ] in
  Printf.sprintf "%sRunnable goal block:\n%s" trace_part (String.concat "\n" body)

(* Owner-settled Research/Explore JSON diff guard (2026-11-27, extended 2026-12-02):
   when a Research or Explore node modifies docs/quests/<quest>/quest.json,
   permit edits ONLY to non-self `todo` node entries. Refuses quest-level
   header/status/chapters/unknown-key edits, adding/removing nodes, malformed
   specs, or edits to own or non-todo nodes. *)
let json_diff_violations ~quest ~self_node ~node_state_of ~before_json ~after_json =
  let qpath = Store.quest_json_path quest in
  let chapters_without_nodes c = { c with ch_nodes = [] } in
  match before_json, after_json with
  | Some b_raw, Some a_raw ->
      let raw_header_same =
        try
          let bj = Yojson.Safe.from_string b_raw in
          let aj = Yojson.Safe.from_string a_raw in
          Yojson.Safe.equal (strip_chapter_key "nodes" bj) (strip_chapter_key "nodes" aj)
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
               && b.closes_tickets = a.closes_tickets
               && b.auto_land = a.auto_land
               && b.prerequisites = a.prerequisites
               && chapters_without_nodes b.chapters = chapters_without_nodes a.chapters in
             if not header_same then Error [ qpath ]
             else
               let b_nodes = nodes b and a_nodes = nodes a in
               let to_map ns =
                 let tbl = Hashtbl.create (List.length ns) in
                 List.iter (fun n -> Hashtbl.replace tbl (Store.canon_node_id n.id) n) ns;
                 tbl in
               let bm = to_map b_nodes and am = to_map a_nodes in
               let all_ids =
                 dedup (List.map (fun n -> Store.canon_node_id n.id) (b_nodes @ a_nodes)) in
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
