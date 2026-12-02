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

let assoc_opt k = function
  | `Assoc fs -> List.assoc_opt k fs
  | _ -> None

let non_empty_str = function
  | Some (`String s) ->
      let t = String.trim s in
      if t = "" then None else Some t
  | _ -> None

let dedup xs =
  List.fold_right (fun x acc -> if List.mem x acc then acc else x :: acc) xs []

let parse_string_list ~field ~allow_empty ~errs obj =
  match assoc_opt field obj with
  | None | Some `Null ->
      if allow_empty then []
      else (errs := (field ^ " is required") :: !errs; [])
  | Some (`List xs) ->
      let out = ref [] in
      List.iteri (fun idx item ->
        match item with
        | `String s when String.trim s <> "" -> out := String.trim s :: !out
        | _ -> errs := (Printf.sprintf "%s[%d] must be a non-empty string" field idx) :: !errs) xs;
      let res = List.rev !out in
      if (not allow_empty) && res = [] then
        errs := (field ^ " must be a non-empty array") :: !errs;
      res
  | Some _ ->
      errs := (field ^ " must be an array of strings") :: !errs;
      []

let parse_raw_lines ~field ~errs obj =
  match assoc_opt field obj with
  | None | Some `Null -> []
  | Some (`List xs) ->
      let out = ref [] in
      List.iteri (fun idx item ->
        match item with
        | `String s -> out := s :: !out
        | _ -> errs := (Printf.sprintf "%s[%d] must be a string" field idx) :: !errs) xs;
      List.rev !out
  | Some _ ->
      errs := (field ^ " must be an array of strings") :: !errs;
      []

let parse_optional_str ~field ~errs obj =
  match assoc_opt field obj with
  | None | Some `Null -> None
  | Some (`String s) when String.trim s <> "" -> Some (String.trim s)
  | Some _ ->
      errs := (field ^ " must be a non-empty string") :: !errs;
      None

let parse_optional_trace ~errs obj =
  parse_raw_lines ~field:"trace" ~errs obj

let parse_optional_status ~errs obj =
  match assoc_opt "status" obj with
  | None | Some `Null -> None
  | Some (`String s) ->
      let t = String.trim s in
      if valid_status t then Some t
      else (
        errs := ("invalid status: " ^ s ^ " (expected proposed|active|landed|canceled)") :: !errs;
        None)
  | Some _ ->
      errs := "status must be a string (proposed|active|landed|canceled)" :: !errs;
      None

let parse_optional_date ~errs obj =
  match assoc_opt "date" obj with
  | None | Some `Null -> None
  | Some (`String s) ->
      let t = String.trim s in
      if valid_date_yyyy_mm_dd t then Some t
      else (
        errs := ("invalid date: " ^ s ^ " (expected YYYY-MM-DD)") :: !errs;
        None)
  | Some _ ->
      errs := "date must be a YYYY-MM-DD string" :: !errs;
      None

let parse_optional_lifecycle ~errs obj =
  match assoc_opt "lifecycle" obj with
  | None | Some `Null -> None
  | Some (`String s) ->
      (match Backpack.lifecycle_of_string (String.trim s) with
       | Some lc -> Some lc
       | None ->
           errs := ("invalid lifecycle: " ^ s ^ " (expected alpha|beta|prod)") :: !errs;
           None)
  | Some _ ->
      errs := "lifecycle must be a string (alpha|beta|prod)" :: !errs;
      None

let parse_optional_blast_radius ~errs obj =
  match assoc_opt "blast_radius" obj with
  | None | Some `Null -> None
  | Some (`Assoc fs as b) ->
      List.iter (fun (k, _) ->
        if k <> "surfaces" && k <> "backwards_compat" && k <> "rollback" then
          errs := ("unknown key blast_radius." ^ k) :: !errs) fs;
      let br_surfaces = parse_string_list ~field:"surfaces" ~allow_empty:false ~errs b in
      let br_backwards_compat = match non_empty_str (assoc_opt "backwards_compat" b) with
        | Some s -> s
        | None ->
            errs := "blast_radius.backwards_compat must be a non-empty string" :: !errs;
            "" in
      let br_rollback = match assoc_opt "rollback" b with
        | None | Some `Null -> None
        | Some (`String s) when String.trim s <> "" -> Some (String.trim s)
        | Some _ ->
            errs := "blast_radius.rollback must be a non-empty string or null" :: !errs;
            None in
      Some { br_surfaces; br_backwards_compat; br_rollback }
  | Some _ ->
      errs := "blast_radius must be an object or null" :: !errs;
      None

(* ---------- Chapters parsers ---------- *)

let parse_shape_chapter ~errs = function
  | `Assoc _ as o ->
      let sh_problem = parse_optional_str ~field:"problem" ~errs o in
      let sh_goal = parse_optional_str ~field:"goal" ~errs o in
      let sh_success_picture = parse_string_list ~field:"success_picture" ~allow_empty:true ~errs o in
      Some { sh_problem; sh_goal; sh_success_picture }
  | _ ->
      errs := "chapters.shape must be an object" :: !errs;
      None

let parse_scope_chapter ~errs = function
  | `Assoc _ as o ->
      let sc_in = parse_string_list ~field:"in" ~allow_empty:true ~errs o in
      let sc_out = parse_string_list ~field:"out" ~allow_empty:true ~errs o in
      Some { sc_in; sc_out }
  | _ ->
      errs := "chapters.scope must be an object" :: !errs;
      None

let parse_contract_chapter ~errs = function
  | `Assoc _ as o ->
      let ct_inputs = parse_string_list ~field:"inputs" ~allow_empty:true ~errs o in
      let ct_outputs = parse_string_list ~field:"outputs" ~allow_empty:true ~errs o in
      let ct_error_codes = parse_string_list ~field:"error_codes" ~allow_empty:true ~errs o in
      Some { ct_inputs; ct_outputs; ct_error_codes }
  | _ ->
      errs := "chapters.contract must be an object" :: !errs;
      None

let parse_diagram_spec idx ~errs j =
  let prefix = Printf.sprintf "chapters.design.diagrams[%d]" idx in
  match j with
  | `Assoc _ ->
      let dg_title = match non_empty_str (assoc_opt "title" j) with
        | Some s -> s
        | None -> errs := (prefix ^ ".title must be a non-empty string") :: !errs; "" in
      let dg_format = match non_empty_str (assoc_opt "format" j) with
        | Some f when List.mem f valid_diagram_formats -> f
        | Some f -> errs := (prefix ^ ".format invalid: " ^ f ^ " (expected ascii|mermaid)") :: !errs; f
        | None -> "ascii" in
      let dg_lines = parse_raw_lines ~field:"lines" ~errs j in
      if dg_lines = [] then
        errs := (prefix ^ ".lines must be a non-empty array") :: !errs;
      Some { dg_title; dg_format; dg_lines }
  | _ ->
      errs := (prefix ^ " must be an object") :: !errs;
      None

let parse_alternative_spec idx ~errs j =
  let prefix = Printf.sprintf "chapters.design.alternatives_considered[%d]" idx in
  match j with
  | `Assoc _ ->
      let alt_option = match non_empty_str (assoc_opt "option" j) with
        | Some s -> s
        | None -> errs := (prefix ^ ".option must be a non-empty string") :: !errs; "" in
      let alt_why_rejected = match non_empty_str (assoc_opt "why_rejected" j) with
        | Some s -> s
        | None -> errs := (prefix ^ ".why_rejected must be a non-empty string") :: !errs; "" in
      Some { alt_option; alt_why_rejected }
  | _ ->
      errs := (prefix ^ " must be an object") :: !errs;
      None

let parse_failure_mode_spec idx ~errs j =
  let prefix = Printf.sprintf "chapters.design.failure_modes[%d]" idx in
  match j with
  | `Assoc _ ->
      let fm_scenario = match non_empty_str (assoc_opt "scenario" j) with
        | Some s -> s
        | None -> errs := (prefix ^ ".scenario must be a non-empty string") :: !errs; "" in
      let fm_mitigation = match non_empty_str (assoc_opt "mitigation" j) with
        | Some s -> s
        | None -> errs := (prefix ^ ".mitigation must be a non-empty string") :: !errs; "" in
      Some { fm_scenario; fm_mitigation }
  | _ ->
      errs := (prefix ^ " must be an object") :: !errs;
      None

let parse_obj_list ~field ~errs parse_one obj =
  match assoc_opt field obj with
  | None | Some `Null -> []
  | Some (`List xs) ->
      List.mapi (fun i x -> parse_one i ~errs x) xs |> List.filter_map Fun.id
  | Some _ ->
      errs := (field ^ " must be an array") :: !errs;
      []

let parse_design_chapter ~errs = function
  | `Assoc _ as o ->
      let ds_data_models = parse_string_list ~field:"data_models" ~allow_empty:true ~errs o in
      let ds_state_machine = parse_string_list ~field:"state_machine" ~allow_empty:true ~errs o in
      let ds_functions = parse_string_list ~field:"functions" ~allow_empty:true ~errs o in
      let ds_diagrams = parse_obj_list ~field:"diagrams" ~errs parse_diagram_spec o in
      let ds_alternatives = parse_obj_list ~field:"alternatives_considered" ~errs parse_alternative_spec o in
      let ds_failure_modes = parse_obj_list ~field:"failure_modes" ~errs parse_failure_mode_spec o in
      Some { ds_data_models; ds_state_machine; ds_functions;
             ds_diagrams; ds_alternatives; ds_failure_modes }
  | _ ->
      errs := "chapters.design must be an object" :: !errs;
      None

let parse_decision_entry idx ~errs j =
  let prefix = Printf.sprintf "chapters.decisions[%d]" idx in
  match j with
  | `Assoc _ ->
      let dc_topic = match non_empty_str (assoc_opt "topic" j) with
        | Some s -> s
        | None -> errs := (prefix ^ ".topic must be a non-empty string") :: !errs; "" in
      let dc_before = match assoc_opt "before" j with
        | Some (`String s) -> String.trim s
        | None | Some `Null -> ""
        | Some _ -> errs := (prefix ^ ".before must be a string") :: !errs; "" in
      let dc_after = match non_empty_str (assoc_opt "after" j) with
        | Some s -> s
        | None -> errs := (prefix ^ ".after must be a non-empty string") :: !errs; "" in
      let dc_owner_words = match assoc_opt "owner_words" j with
        | Some (`String s) -> String.trim s
        | None | Some `Null -> ""
        | Some _ -> errs := (prefix ^ ".owner_words must be a string") :: !errs; "" in
      let dc_date = match assoc_opt "date" j with
        | None | Some `Null -> ""
        | Some (`String s) ->
            let t = String.trim s in
            if t = "" || valid_date_yyyy_mm_dd t then t
            else (errs := (prefix ^ ".date invalid: " ^ s) :: !errs; t)
        | Some _ -> errs := (prefix ^ ".date must be a YYYY-MM-DD string") :: !errs; "" in
      Some { dc_topic; dc_before; dc_after; dc_owner_words; dc_date }
  | _ ->
      errs := (prefix ^ " must be an object") :: !errs;
      None

let parse_rc_finding idx ~errs j =
  let prefix = Printf.sprintf "chapters.red_chair.findings[%d]" idx in
  match j with
  | `Assoc _ ->
      let rc_id = match non_empty_str (assoc_opt "id" j) with
        | Some s -> s
        | None -> errs := (prefix ^ ".id must be a non-empty string") :: !errs; "" in
      let rc_rule_id = match non_empty_str (assoc_opt "rule_id" j) with
        | Some s -> s
        | None ->
            (match non_empty_str (assoc_opt "chapter" j) with
             | Some s -> s
             | None -> errs := (prefix ^ ".rule_id must be a non-empty string") :: !errs; "") in
      let rc_layer = match non_empty_str (assoc_opt "layer" j) with
        | Some s when List.mem s valid_rc_layers -> s
        | Some s -> errs := (prefix ^ ".layer invalid: " ^ s) :: !errs; s
        | None -> errs := (prefix ^ ".layer must be deterministic|llm") :: !errs; "" in
      let rc_severity = match non_empty_str (assoc_opt "severity" j) with
        | Some s when List.mem s valid_rc_severities -> s
        | Some s -> errs := (prefix ^ ".severity invalid: " ^ s) :: !errs; s
        | None -> errs := (prefix ^ ".severity must be critical|major|minor") :: !errs; "" in
      let rc_claim = match non_empty_str (assoc_opt "claim" j) with
        | Some s -> s
        | None -> errs := (prefix ^ ".claim must be a non-empty string") :: !errs; "" in
      let rc_evidence = match non_empty_str (assoc_opt "evidence" j) with
        | Some s -> s
        | None -> errs := (prefix ^ ".evidence must be a non-empty string") :: !errs; "" in
      let rc_disposition = match non_empty_str (assoc_opt "disposition" j) with
        | Some s when List.mem s valid_rc_dispositions -> s
        | Some s -> errs := (prefix ^ ".disposition invalid: " ^ s) :: !errs; s
        | None -> errs := (prefix ^ ".disposition must be open|settled|followup_node|deferred") :: !errs; "" in
      let rc_resolution = parse_optional_str ~field:"resolution" ~errs j in
      Some { rc_id; rc_rule_id; rc_layer; rc_severity; rc_claim;
             rc_evidence; rc_disposition; rc_resolution }
  | _ ->
      errs := (prefix ^ " must be an object") :: !errs;
      None

let parse_open_question idx ~errs j =
  let prefix = Printf.sprintf "chapters.red_chair.open_questions[%d]" idx in
  match j with
  | `Assoc _ ->
      let oq_question = match non_empty_str (assoc_opt "question" j) with
        | Some s -> s
        | None -> errs := (prefix ^ ".question must be a non-empty string") :: !errs; "" in
      let oq_owner = match non_empty_str (assoc_opt "owner" j) with
        | Some s -> s
        | None -> "owner" in
      Some { oq_question; oq_owner }
  | _ ->
      errs := (prefix ^ " must be an object") :: !errs;
      None

let parse_red_chair_chapter ~errs = function
  | `Assoc _ as o ->
      let rc_findings = parse_obj_list ~field:"findings" ~errs parse_rc_finding o in
      let rc_open_questions = parse_obj_list ~field:"open_questions" ~errs parse_open_question o in
      let rc_context_citations = parse_string_list ~field:"context_citations" ~allow_empty:true ~errs o in
      Some { rc_findings; rc_open_questions; rc_context_citations }
  | _ ->
      errs := "chapters.red_chair must be an object" :: !errs;
      None

let parse_optional_chapters ~errs obj =
  match assoc_opt "chapters" obj with
  | None | Some `Null -> None
  | Some (`Assoc _ as c) ->
      let ch_shape = match assoc_opt "shape" c with
        | None | Some `Null -> None
        | Some x -> parse_shape_chapter ~errs x in
      let ch_scope = match assoc_opt "scope" c with
        | None | Some `Null -> None
        | Some x -> parse_scope_chapter ~errs x in
      let ch_contract = match assoc_opt "contract" c with
        | None | Some `Null -> None
        | Some x -> parse_contract_chapter ~errs x in
      let ch_design = match assoc_opt "design" c with
        | None | Some `Null -> None
        | Some x -> parse_design_chapter ~errs x in
      let ch_decisions = parse_obj_list ~field:"decisions" ~errs parse_decision_entry c in
      let ch_red_chair = match assoc_opt "red_chair" c with
        | None | Some `Null -> None
        | Some x -> parse_red_chair_chapter ~errs x in
      Some { ch_shape; ch_scope; ch_contract; ch_design; ch_decisions; ch_red_chair }
  | Some _ ->
      errs := "chapters must be an object or null" :: !errs;
      None

let parse_acceptance ~prefix ~errs obj =
  match assoc_opt "acceptance" obj with
  | Some (`Assoc _ as a) ->
      let objective = match non_empty_str (assoc_opt "objective" a) with
        | Some s -> s
        | None -> errs := (prefix ^ ".acceptance.objective must be a non-empty string") :: !errs; "" in
      let prove_by = parse_string_list ~field:"prove_by" ~allow_empty:false ~errs a in
      let done_when = match non_empty_str (assoc_opt "done_when" a) with
        | Some s -> s
        | None -> errs := (prefix ^ ".acceptance.done_when must be a non-empty string") :: !errs; "" in
      let trace = parse_optional_trace ~errs a in
      { objective; prove_by; done_when; trace }
  | _ ->
      errs := (prefix ^ ".acceptance must be an object") :: !errs;
      { objective = ""; prove_by = []; done_when = ""; trace = [] }

let parse_node idx ~errs j =
  let prefix = Printf.sprintf "nodes[%d]" idx in
  match j with
  | `Assoc _ ->
      let id = match non_empty_str (assoc_opt "id" j) with
        | Some s ->
            if not (Store.valid_slug s) then
              errs := (prefix ^ ".id is not a valid slug: " ^ s) :: !errs
            else if List.mem s Store.reserved_slugs then
              errs := (prefix ^ ".id uses reserved slug: " ^ s) :: !errs;
            s
        | None -> errs := (prefix ^ ".id must be a non-empty string") :: !errs; "" in
      let label = if id <> "" then "node " ^ id else prefix in
      let node = match assoc_opt "node" j with
        | None | Some `Null -> id
        | Some (`String s) when String.trim s <> "" -> String.trim s
        | Some _ -> errs := (label ^ ".node must be a non-empty string") :: !errs; id in
      let title = match non_empty_str (assoc_opt "title" j) with
        | Some s -> s
        | None -> errs := (label ^ ".title must be a non-empty string") :: !errs; "" in
      let kind = match assoc_opt "kind" j with
        | None | Some `Null -> Store.Code
        | Some (`String k) ->
            (match Store.node_kind_of_string k with
             | Some nk -> nk
             | None ->
                 errs := (label ^ " has invalid kind: " ^ k) :: !errs;
                 Store.Code)
        | Some _ ->
            errs := (label ^ ".kind must be a string") :: !errs;
            Store.Code in
      let lane = match assoc_opt "lane" j with
        | None | Some `Null -> "standard"
        | Some (`String l) when List.mem l valid_lanes -> l
        | Some (`String l) ->
            errs := (label ^ " has invalid lane: " ^ l) :: !errs;
            "standard"
        | Some _ ->
            errs := (label ^ ".lane must be a string") :: !errs;
            "standard" in
      let depends_on =
        parse_string_list ~field:"depends_on" ~allow_empty:true ~errs j
        |> List.map Store.canon_node_id |> dedup in
      List.iter (fun d ->
        if not (Store.valid_slug d) then
          errs := (label ^ " has invalid dep slug: " ^ d) :: !errs) depends_on;
      let intent = match non_empty_str (assoc_opt "intent" j) with
        | Some s -> s
        | None -> errs := (label ^ ".intent must be a non-empty string") :: !errs; "" in
      let output = match non_empty_str (assoc_opt "output" j) with
        | Some s -> s
        | None -> errs := (label ^ ".output must be a non-empty string") :: !errs; "" in
      let target = match assoc_opt "target" j with
        | None | Some `Null -> None
        | Some (`String s) when String.trim s <> "" -> Some (String.trim s)
        | Some _ ->
            errs := (label ^ ".target must be a non-empty string") :: !errs;
            None in
      if kind = Store.Explore && target = None then
        errs := (label ^ " (explore) requires non-empty target") :: !errs;
      let max_iterations = match assoc_opt "max_iterations" j with
        | None | Some `Null -> None
        | Some (`Int n) when n >= 1 -> Some n
        | Some _ ->
            errs := (label ^ ".max_iterations must be a positive integer") :: !errs;
            None in
      let design = parse_optional_str ~field:"design" ~errs j in
      let pseudocode = parse_raw_lines ~field:"pseudocode" ~errs j in
      let notes = parse_string_list ~field:"notes" ~allow_empty:true ~errs j in
      let acceptance = parse_acceptance ~prefix:label ~errs j in
      Some { id; node; title; kind; lane; depends_on; intent; output;
             acceptance; target; max_iterations; design; pseudocode; notes }
  | _ ->
      errs := (prefix ^ " must be an object") :: !errs;
      None

let parse_json j =
  match j with
  | `Assoc _ ->
      let errs = ref [] in
      let version = match assoc_opt "version" j with
        | Some (`Int 1) -> 1
        | Some (`Int v) ->
            errs := (Printf.sprintf "unsupported spec version: %d (expected 1)" v) :: !errs;
            v
        | _ -> errs := "version must be integer 1" :: !errs; 0 in
      let quest = match non_empty_str (assoc_opt "quest" j) with
        | Some s ->
            if not (Store.valid_slug s) then
              errs := ("quest is not a valid slug: " ^ s) :: !errs
            else if List.mem s Store.reserved_slugs then
              errs := ("quest uses reserved slug: " ^ s) :: !errs;
            s
        | None -> errs := "quest must be a non-empty string" :: !errs; "" in
      let status = parse_optional_status ~errs j in
      let date = parse_optional_date ~errs j in
      let title = match non_empty_str (assoc_opt "title" j) with
        | Some s -> s
        | None -> errs := "title must be a non-empty string" :: !errs; "" in
      let tldr = match non_empty_str (assoc_opt "tldr" j) with
        | Some s -> s
        | None -> errs := "tldr must be a non-empty string" :: !errs; "" in
      let goal_type = match assoc_opt "goal_type" j with
        | None | Some `Null -> "default"
        | Some (`String s) when String.trim s <> "" -> String.trim s
        | Some _ -> errs := "goal_type must be a non-empty string" :: !errs; "default" in
      let bump = match non_empty_str (assoc_opt "bump" j) with
        | Some b when List.mem b valid_bumps -> b
        | Some b -> errs := ("invalid bump: " ^ b ^ " (expected major|minor|patch|none)") :: !errs; b
        | None -> errs := "bump must be one of major, minor, patch, none" :: !errs; "" in
      let home_repo = match assoc_opt "home_repo" j with
        | None | Some `Null -> ""
        | Some (`String s) -> String.trim s
        | Some _ -> errs := "home_repo must be a string" :: !errs; "" in
      let lifecycle = parse_optional_lifecycle ~errs j in
      let blast_radius = parse_optional_blast_radius ~errs j in
      let depends_on =
        parse_string_list ~field:"depends_on" ~allow_empty:true ~errs j |> dedup in
      List.iter (fun d ->
        if not (Store.valid_slug d) then
          errs := ("quest depends_on has invalid slug: " ^ d) :: !errs) depends_on;
      let chapters = parse_optional_chapters ~errs j in
      let nodes = match assoc_opt "nodes" j with
        | Some (`List ([])) ->
            errs := "nodes must be a non-empty array" :: !errs; []
        | Some (`List xs) ->
            List.mapi (fun i x -> parse_node i ~errs x) xs
            |> List.filter_map Fun.id
        | _ -> errs := "nodes must be a non-empty array" :: !errs; [] in
      (* Duplicate IDs *)
      let seen = Hashtbl.create 16 in
      List.iter (fun n ->
        if n.id <> "" then begin
          let c = Store.canon_node_id n.id in
          if Hashtbl.mem seen c then
            errs := ("duplicate node id: " ^ n.id) :: !errs
          else Hashtbl.add seen c ()
        end) nodes;
      (* Unknown deps *)
      List.iter (fun n ->
        List.iter (fun d ->
          if not (Hashtbl.mem seen (Store.canon_node_id d)) then
            errs := (Printf.sprintf "node %s depends on unknown node %s" n.id d) :: !errs)
          n.depends_on) nodes;
      (* Cycles via Store.dep_cycle_through *)
      if !errs = [] then begin
        let dgraph = List.map (fun (n : node_spec) -> (Store.canon_node_id n.id, n.depends_on)) nodes in
        let rec check_cycles = function
          | [] -> ()
          | (n : node_spec) :: rest ->
              (match Store.dep_cycle_through dgraph (Store.canon_node_id n.id) with
               | Some cyc ->
                   errs := ("dependency cycle: " ^ String.concat " -> " cyc) :: !errs
               | None -> check_cycles rest) in
        check_cycles nodes
      end;
      if !errs <> [] then Error (List.rev !errs)
      else Ok { version; quest; status; date; title; tldr; goal_type; bump; home_repo;
                lifecycle; blast_radius; depends_on; chapters; nodes }
  | _ -> Error [ "quest.json root must be a JSON object" ]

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
  try
    let j = Yojson.Safe.from_string raw in
    match assoc_opt "status" j with
    | Some (`String "canceled") -> None
    | Some (`String st) ->
        let is_active = (st = "active") in
        let map_id = match non_empty_str (assoc_opt "id" j) with Some s -> s | None -> "" in
        let has_quest = match assoc_opt "quests" j with
          | Some (`List qs) ->
              List.exists (fun q ->
                match non_empty_str (assoc_opt "slug" q) with
                | Some s -> s = quest
                | None -> false) qs
          | _ -> false in
        if not has_quest then None
        else
          let lc = match assoc_opt "lifecycle" j with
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
  match effective_lifecycle with
  | None -> Error `Missing_lifecycle
  | Some Backpack.Alpha -> Ok ()
  | Some Backpack.Beta ->
      (match spec.blast_radius with
       | None -> Error (`Invalid [ "blast_radius is required for lifecycle beta" ])
       | Some br ->
           let errs = ref [] in
           if br.br_surfaces = [] then
             errs := "blast_radius.surfaces must be non-empty" :: !errs;
           if String.trim br.br_backwards_compat = "" then
             errs := "blast_radius.backwards_compat must be non-empty" :: !errs;
           if !errs = [] then Ok () else Error (`Invalid (List.rev !errs)))
  | Some Backpack.Prod ->
      (match spec.blast_radius with
       | None -> Error (`Invalid [ "blast_radius is required for lifecycle prod" ])
       | Some br ->
           let errs = ref [] in
           if br.br_surfaces = [] then
             errs := "blast_radius.surfaces must be non-empty" :: !errs;
           if String.trim br.br_backwards_compat = "" then
             errs := "blast_radius.backwards_compat must be non-empty" :: !errs;
           (match br.br_rollback with
            | Some r when String.trim r <> "" -> ()
            | _ -> errs := "blast_radius.rollback is required for lifecycle prod" :: !errs);
           if !errs = [] then Ok () else Error (`Invalid (List.rev !errs)))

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
