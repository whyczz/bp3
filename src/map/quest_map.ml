(* quest_map — pure parser, validator, wave/starved evaluator, path-glob
   overlap detector (with overlap_files), checker, Wave 1 launch planner,
   status rewriter, and ASCII/Mermaid/table renderers for
   docs/maps/<slug>/map.json v1 (quest-maps map.1, Ticket #15). Zero I/O. *)

type quest_status =
  | Landed
  | Landed_in_map
  | Ready_to_promote
  | Active
  | Blocked
  | Proposed
  | Planned
  | Icebox
  | Canceled

type map_status =
  | Map_proposed
  | Map_active
  | Map_landed
  | Map_canceled

type track_spec = {
  tr_id : string;
  tr_title : string;
  tr_context : string;
}

type map_quest_spec = {
  q_slug : string;
  q_label : string option;
  q_track : string;
  q_summary : string;
  q_depends_on : string list;
  q_owns : string list;
  q_manual : bool;
  q_icebox : string list;
  q_trigger : string option;
}

type diagram_format =
  | Diagram_ascii
  | Diagram_mermaid

type map_diagram = {
  md_title : string;
  md_format : diagram_format;
  md_lines : string list;
}

type shared_context = {
  sc_prose : string;
  sc_diagrams : map_diagram list;
  sc_metadata : (string * Yojson.Safe.t) list;
}

type map_chapters = {
  mc_shape : Quest_spec.shape_chapter option;
  mc_contract : Quest_spec.contract_chapter option;
  mc_design : Quest_spec.design_chapter option;
  mc_decisions : Quest_spec.decision_entry list;
  mc_red_chair : Quest_spec.red_chair_chapter option;
}

type t = {
  version : int;
  id : string;
  title : string;
  tldr : string;
  context : string;
  refs : string list;
  shared_context : shared_context option;
  chapters : map_chapters option;
  status : map_status;
  lifecycle : Backpack.lifecycle option;
  overlap_files : string list;
  tracks : track_spec list;
  quests : map_quest_spec list;
}

type node_counts = {
  nc_total : int;
  nc_landed : int;
  nc_active : int;
  nc_blocked : int;
}

type map_event = {
  me_id : int;
  me_ts : string;
  me_edge : string;
  me_wave : int option;
  me_quest : string option;
  me_commit_sha : string option;
  me_decider : string option;
  me_reason : string;
}

type event_fold = {
  ef_unlocked : string list;
  ef_started : string list;
  ef_merged : (string * string) list;
  ef_passed_waves : (int * string) list;
  ef_last_status : map_status option;
  ef_current_wave : int option;
}

type desk_merge_state = {
  dm_desk : string;
  dm_head : string option;
  dm_merge_head : string;
  dm_unmerged_files : string list;
}

type live_facts = {
  lf_quest_states : (string * quest_status) list;
  lf_external_states : (string * quest_status Dep_ref.resolution) list;
  lf_node_counts : (string * node_counts) list;
  lf_has_quest_json : (string * bool) list;
  lf_quest_specs : (string * Quest_spec.t) list;
  lf_repo_lifecycle : Backpack.lifecycle option;
  lf_missing_icebox : (string * string list) list;
  lf_promoted_icebox : (string * string list) list;
  lf_map_branch : string option;
  lf_runtime_status : map_status option;
  lf_current_wave : int option;
  lf_map_events : map_event list;
  lf_merge_verified : (string * bool) list;
  lf_desk_merge : desk_merge_state option;
}

let empty_facts = {
  lf_quest_states = [];
  lf_external_states = [];
  lf_node_counts = [];
  lf_has_quest_json = [];
  lf_quest_specs = [];
  lf_repo_lifecycle = None;
  lf_missing_icebox = [];
  lf_promoted_icebox = [];
  lf_map_branch = None;
  lf_runtime_status = None;
  lf_current_wave = None;
  lf_map_events = [];
  lf_merge_verified = [];
  lf_desk_merge = None;
}

type live_quest = {
  lq_spec : map_quest_spec;
  lq_status : quest_status;
  lq_node_counts : node_counts option;
  lq_has_quest_json : bool;
  lq_effective_lifecycle : (Backpack.lifecycle * Quest_spec.lifecycle_source) option;
}

type eval_result = {
  ev_spec : t;
  ev_map_branch : string option;
  ev_effective_lifecycle : (Backpack.lifecycle * Quest_spec.lifecycle_source) option;
  ev_current_wave : int;
  ev_unlocked_quests : string list;
  ev_passed_waves : (int * string) list;
  ev_map_events : map_event list;
  ev_quests : live_quest list;
  ev_waves : string list list;
  ev_ready : string list;
  ev_in_flight : string list;
  ev_ready_to_promote : string list;
  ev_landed_in_map : string list;
  ev_starved : (string * string list) list;
  ev_icebox : live_quest list;
  ev_landed : string list;
  ev_canceled : string list;
}

type diag_level = Err | Warn

type diag = {
  d_level : diag_level;
  d_code : string;
  d_message : string;
  d_facts : (string * Yojson.Safe.t) list;
}

type check_result = {
  ck_ok : bool;
  ck_errors : diag list;
  ck_warnings : diag list;
  ck_waves : string list list;
}

type wave_launch_item = {
  wl_slug : string;
  wl_label : string option;
  wl_track : string;
  wl_owns : string list;
  wl_has_quest_json : bool;
  wl_effective_lifecycle : (Backpack.lifecycle * Quest_spec.lifecycle_source) option;
  wl_desk_cmd : string;
}

type wave_plan_result = {
  wp_ok : bool;
  wp_map_id : string;
  wp_map_branch : string option;
  wp_effective_lifecycle : (Backpack.lifecycle * Quest_spec.lifecycle_source) option;
  wp_wave : int;
  wp_members : string list;
  wp_unrecorded : string list;
  wp_ready_for_gate : bool;
  wp_merge_in_progress : desk_merge_state option;
  wp_launchable : wave_launch_item list;
  wp_manual_ready : wave_launch_item list;
  wp_in_flight : string list;
  wp_needs_framing : string list;
  wp_waiting_promotion : string list;
  wp_landed_in_map : string list;
  wp_next_wave_preview : string list;
  wp_errors : diag list;
  wp_warnings : diag list;
}

let reserved_map_verbs =
  [ "list"; "ls"; "r"; "read"; "diagram"; "check"; "wave";
    "start"; "unlock"; "merged"; "wave-pass"; "cancel" ]

let is_reserved_slug s =
  List.mem s Store.reserved_slugs || List.mem s reserved_map_verbs

(* ---------- string conversions ---------- *)

let quest_status_to_string = function
  | Landed -> "landed"
  | Landed_in_map -> "landed_in_map"
  | Ready_to_promote -> "ready_to_promote"
  | Active -> "active"
  | Blocked -> "blocked"
  | Proposed -> "proposed"
  | Planned -> "planned"
  | Icebox -> "icebox"
  | Canceled -> "canceled"

let map_status_to_string = function
  | Map_proposed -> "proposed"
  | Map_active -> "active"
  | Map_landed -> "landed"
  | Map_canceled -> "canceled"

let map_status_of_string = function
  | "proposed" -> Some Map_proposed
  | "active" -> Some Map_active
  | "landed" -> Some Map_landed
  | "canceled" -> Some Map_canceled
  | _ -> None

let diagram_format_to_string = function
  | Diagram_ascii -> "ascii"
  | Diagram_mermaid -> "mermaid"

let diagram_format_of_string = function
  | "ascii" -> Some Diagram_ascii
  | "mermaid" -> Some Diagram_mermaid
  | _ -> None

let is_dep_satisfied = function
  | Landed | Landed_in_map -> true
  | _ -> false

let is_ext_dep_satisfied = function
  | Dep_ref.Resolved st -> is_dep_satisfied st
  | Dep_ref.Missing_repo _ | Dep_ref.Missing_repo_path _
  | Dep_ref.Unknown_target | Dep_ref.Ambiguous_target -> false

let is_runnable = function
  | Active | Ready_to_promote | Proposed | Planned -> true
  | Landed | Landed_in_map | Blocked | Icebox | Canceled -> false

let reconcile_stacked_status ~all_ancestors_of ~map_branch ~target_branch
    ~rollup ~landed_commits ~promoted ~fm_status : quest_status =
  match fm_status with
  | Some "canceled" -> Canceled
  | Some "landed" -> Landed
  | _ ->
      if promoted then Landed
      else
        match rollup with
        | "deleted" -> Canceled
        | "blocked" -> Blocked
        | "landed" ->
            (match target_branch with
             | Some tb when landed_commits <> [] && all_ancestors_of landed_commits tb ->
                 Landed
             | _ ->
                 (match map_branch with
                  | Some mb when all_ancestors_of landed_commits mb ->
                      Landed_in_map
                  | _ ->
                      (match fm_status with
                       | Some ("active" | "proposed") -> Ready_to_promote
                       | _ -> Landed)))
        | _ -> Active

(* ---------- JSON helpers ---------- *)

let dedup xs =
  let rec go seen acc = function
    | [] -> List.rev acc
    | x :: rest ->
        if List.mem x seen then go seen acc rest
        else go (x :: seen) (x :: acc) rest in
  go [] [] xs

let decode_opt_string ~field:name : string option Json_decode.t =
  let open Json_decode in
  fun obj ->
    match assoc_opt name obj with
    | None | Some `Null -> Ok None
    | Some (`String s) ->
        let t = String.trim s in
        Ok (if t = "" then None else Some t)
    | Some _ -> Error [ name ^ " must be a string or null" ]

let decode_opt_bool ~field:name ~default : bool Json_decode.t =
  let open Json_decode in
  opt_field_default name default (bool ~field:name)

let check_no_braces_res ~field:name globs =
  let bad =
    List.filter_map (fun g ->
      if String.contains g '{' || String.contains g '}' then
        Some (Printf.sprintf "%s does not support brace expansion ({a,b}); expand into flat entries: %s"
                name g)
      else None) globs in
  if bad = [] then Ok globs else Error bad

let check_allowed_fields ~prefix ~allowed = function
  | `Assoc fs ->
      let bad =
        List.filter_map (fun (k, _) ->
          if List.mem k allowed then None
          else Some (Printf.sprintf "%s has unknown field: %s" prefix k)) fs in
      if bad = [] then Ok () else Error bad
  | _ -> Error [ prefix ^ " must be an object" ]

(* ---------- parser ---------- *)

let decode_track idx : track_spec Json_decode.t =
  let open Json_decode in
  let prefix = Printf.sprintf "tracks[%d]" idx in
  let decode_id j =
    match assoc_opt "id" j with
    | Some (`String s) when String.trim s <> "" ->
        let t = String.trim s in
        if Store.valid_slug t then Ok t
        else Error [ prefix ^ ".id is not a valid slug: " ^ t ]
    | _ -> Error [ prefix ^ ".id must be a non-empty string" ] in
  let decode_context =
    opt_field_default "context" "" (function
      | `String s -> Ok (String.trim s)
      | _ -> Error [ prefix ^ ".context must be a string" ]) in
  object_ ~scope:prefix
    (let+ tr_id = decode_id
     and+ tr_title = req_non_empty_string ~scope:prefix "title"
     and+ tr_context = decode_context in
     { tr_id; tr_title; tr_context })

let decode_quest idx : map_quest_spec Json_decode.t =
  let open Json_decode in
  let prefix = Printf.sprintf "quests[%d]" idx in
  function
  | `Assoc _ as j ->
      let raw_slug =
        match assoc_opt "slug" j with
        | Some (`String s) when String.trim s <> "" -> String.trim s
        | _ -> "" in
      let label_prefix = if raw_slug <> "" then "quest " ^ raw_slug else prefix in
      let decode_slug _ =
        if raw_slug = "" then Error [ prefix ^ ".slug must be a non-empty string" ]
        else if not (Store.valid_slug raw_slug) then Error [ prefix ^ ".slug is not a valid slug: " ^ raw_slug ]
        else if is_reserved_slug raw_slug then Error [ prefix ^ ".slug uses reserved slug: " ^ raw_slug ]
        else Ok raw_slug in
      let decode_deps obj =
        match string_list_field ~allow_empty:true "depends_on" obj with
        | Error _ as e -> e
        | Ok xs ->
            let ds = dedup xs in
            let self_err =
              if raw_slug <> "" && List.mem raw_slug ds then
                [ label_prefix ^ " cannot depend on itself" ]
              else [] in
            let bad =
              List.filter_map (fun d ->
                match Dep_ref.parse d with
                | Ok _ -> None
                | Error msg -> Some (label_prefix ^ ".depends_on: " ^ msg)) ds in
            let errs = self_err @ bad in
            if errs = [] then Ok ds else Error errs in
      let decode_owns obj =
        match string_list_field ~allow_empty:true "owns" obj with
        | Error _ as e -> e
        | Ok xs -> check_no_braces_res ~field:(label_prefix ^ ".owns") (dedup xs) in
      (let+ q_slug = decode_slug
       and+ q_label = decode_opt_string ~field:"label"
       and+ q_track = req_non_empty_string ~scope:label_prefix "track"
       and+ q_summary = req_non_empty_string ~scope:label_prefix "summary"
       and+ q_depends_on = decode_deps
       and+ q_owns = decode_owns
       and+ q_manual = decode_opt_bool ~field:"manual" ~default:false
       and+ q_icebox = map dedup (string_list_field ~allow_empty:true "icebox")
       and+ q_trigger = decode_opt_string ~field:"trigger" in
       { q_slug; q_label; q_track; q_summary; q_depends_on; q_owns; q_manual; q_icebox; q_trigger }) j
  | _ -> Error [ prefix ^ " must be an object" ]

let decode_diagram_lines ~field:name : string list Json_decode.t =
  let open Json_decode in
  fun j ->
    match assoc_opt "lines" j with
    | Some (`List (_ :: _) as l) ->
        (match list_items ~field:name
                 (fun idx -> function
                   | `String s -> Ok s
                   | _ -> Error [ Printf.sprintf "%s[%d] must be a string" name idx ]) l with
         | Ok lines ->
             if List.exists (fun s -> String.trim s <> "") lines then Ok lines
             else Error [ name ^ " must contain at least one non-whitespace line" ]
         | Error _ as e -> e)
    | _ -> Error [ name ^ " must be a non-empty array of strings" ]

let decode_map_diagram idx : map_diagram Json_decode.t =
  let open Json_decode in
  let prefix = Printf.sprintf "shared_context.diagrams[%d]" idx in
  let decode_format j =
    match assoc_opt "format" j with
    | Some (`String s) when String.trim s <> "" ->
        let t = String.trim s in
        (match diagram_format_of_string t with
         | Some f -> Ok f
         | None -> Error [ Printf.sprintf "%s.format must be ascii or mermaid, got: %s" prefix t ])
    | _ -> Error [ prefix ^ ".format must be ascii or mermaid" ] in
  object_ ~scope:prefix
    (let+ () = check_allowed_fields ~prefix ~allowed:[ "title"; "format"; "lines" ]
     and+ md_title = req_non_empty_string ~scope:prefix "title"
     and+ md_format = decode_format
     and+ md_lines = decode_diagram_lines ~field:(prefix ^ ".lines") in
     { md_title; md_format; md_lines })

let decode_shared_context : shared_context option Json_decode.t =
  let open Json_decode in
  opt_field "shared_context" (function
    | `Assoc _ as sc_j ->
        let decode_prose =
          opt_field_default "prose" "" (function
            | `String s -> Ok (String.trim s)
            | _ -> Error [ "shared_context.prose must be a string or null" ]) in
        let decode_diagrams =
          opt_field_default "diagrams" []
            (list_items ~field:"shared_context.diagrams" decode_map_diagram) in
        let decode_metadata =
          opt_field_default "metadata" [] (function
            | `Assoc mfs -> Ok mfs
            | _ -> Error [ "shared_context.metadata must be an object or null" ]) in
        (let+ () = check_allowed_fields ~prefix:"shared_context" ~allowed:[ "prose"; "diagrams"; "metadata" ]
         and+ sc_prose = decode_prose
         and+ sc_diagrams = decode_diagrams
         and+ sc_metadata = decode_metadata in
         { sc_prose; sc_diagrams; sc_metadata }) sc_j
    | _ -> Error [ "shared_context must be an object or null" ])

let decode_map_chapters : map_chapters option Json_decode.t =
  let open Json_decode in
  opt_field "chapters" (function
    | `Assoc _ as ch_j ->
        strict_object ~scope:"chapters"
          ~allowed:[ "shape"; "contract"; "design"; "decisions"; "red_chair" ]
          (let+ mc_shape = opt_field "shape" Quest_spec.decode_shape_chapter
           and+ mc_contract = opt_field "contract" Quest_spec.decode_contract_chapter
           and+ mc_design = opt_field "design" Quest_spec.decode_design_chapter
           and+ mc_decisions =
             opt_field_default "decisions" []
               (list_items ~field:"chapters.decisions" Quest_spec.decode_decision_entry)
           and+ mc_red_chair = opt_field "red_chair" Quest_spec.decode_red_chair_chapter in
           { mc_shape; mc_contract; mc_design; mc_decisions; mc_red_chair })
          ch_j
    | _ -> Error [ "chapters must be an object or null" ])

let decode_map : t Json_decode.t =
  let open Json_decode in
  let decode_version j =
    match assoc_opt "version" j with
    | Some (`Int 1) -> Ok 1
    | Some (`Int n) -> Error [ Printf.sprintf "unsupported map version %d (expected 1)" n ]
    | _ -> Error [ "version must be integer 1" ] in
  let decode_id j =
    match assoc_opt "id" j with
    | Some (`String s) when String.trim s <> "" ->
        let t = String.trim s in
        if not (Store.valid_slug t) then Error [ "id is not a valid slug: " ^ t ]
        else if is_reserved_slug t then Error [ "id uses reserved slug: " ^ t ]
        else Ok t
    | _ -> Error [ "id must be a non-empty string" ] in
  let decode_status j =
    match assoc_opt "status" j with
    | Some (`String s) when String.trim s <> "" ->
        let t = String.trim s in
        (match map_status_of_string t with
         | Some st -> Ok st
         | None -> Error [ "status must be proposed, active, landed, or canceled, got: " ^ t ])
    | _ -> Error [ "status must be proposed, active, landed, or canceled" ] in
  let decode_lifecycle =
    opt_field "lifecycle" (function
      | `String s ->
          (match Backpack.lifecycle_of_string (String.trim s) with
           | Some lc -> Ok lc
           | None -> Error [ "invalid lifecycle: " ^ s ^ " (expected alpha|beta|prod)" ])
      | _ -> Error [ "lifecycle must be a string (alpha|beta|prod)" ]) in
  let decode_overlap j =
    match string_list_field ~allow_empty:true "overlap_files" j with
    | Error _ as e -> e
    | Ok xs -> check_no_braces_res ~field:"overlap_files" (dedup xs) in
  let decode_tracks j =
    match assoc_opt "tracks" j with
    | Some (`List _ as l) ->
        (match non_empty_list ~field:"tracks" decode_track l with
         | Ok trs -> check_unique ~kind:"track id" (fun tr -> tr.tr_id) trs
         | Error _ as e -> e)
    | _ -> Error [ "tracks must be a non-empty array" ] in
  let decode_quests j =
    match assoc_opt "quests" j with
    | Some (`List _ as l) ->
        (match list_items ~field:"quests" decode_quest l with
         | Ok qs -> check_unique ~kind:"quest slug" (fun q -> q.q_slug) qs
         | Error _ as e -> e)
    | _ -> Error [ "quests must be an array" ] in
  function
  | `Assoc _ as root ->
      (let+ version = decode_version
       and+ id = decode_id
       and+ title = req_non_empty_string ~scope:"" "title"
       and+ tldr = req_non_empty_string ~scope:"" "tldr"
       and+ context = req_non_empty_string ~scope:"" "context"
       and+ refs = map dedup (string_list_field ~allow_empty:true "refs")
       and+ shared_context = decode_shared_context
       and+ chapters = decode_map_chapters
       and+ status = decode_status
       and+ lifecycle = decode_lifecycle
       and+ overlap_files = decode_overlap
       and+ tracks = decode_tracks
       and+ quests = decode_quests in
       { version; id; title; tldr; context; refs; shared_context; chapters; status; lifecycle; overlap_files; tracks; quests }) root
  | _ -> Error [ "map.json root must be a JSON object" ]

let parse_json j = Json_decode.run decode_map j

let parse_string text =
  try parse_json (Yojson.Safe.from_string text)
  with Yojson.Json_error msg -> Error [ "invalid JSON: " ^ msg ]

(* Purely rewrite root "status" in a map.json string while preserving all other fields. *)
let rewrite_map_status_json ~new_status text =
  try
    match Yojson.Safe.from_string text with
    | `Assoc fs ->
        let st_str = map_status_to_string new_status in
        let replaced = ref false in
        let fs' = List.map (fun (k, v) ->
          if k = "status" then (replaced := true; (k, `String st_str))
          else (k, v)) fs in
        let fs'' = if !replaced then fs' else fs' @ [ ("status", `String st_str) ] in
        Ok (Yojson.Safe.pretty_to_string (`Assoc fs'') ^ "\n")
    | _ -> Error "map.json root must be a JSON object"
  with Yojson.Json_error msg -> Error ("invalid JSON: " ^ msg)

(* ---------- path glob engine ---------- *)

let normalize_glob_str g =
  let s = String.trim g in
  let rec strip_dot_slash x =
    if String.starts_with ~prefix:"./" x then
      strip_dot_slash (String.sub x 2 (String.length x - 2))
    else x in
  let s = strip_dot_slash s in
  let s =
    if s <> "" && s.[String.length s - 1] = '/' then s ^ "**" else s in
  let segs = String.split_on_char '/' s |> List.filter (fun p -> p <> "" && p <> ".") in
  String.concat "/" segs

let normalize_glob g =
  let s = normalize_glob_str g in
  if s = "" then [] else String.split_on_char '/' s

let has_wildcard s =
  String.contains s '*' || String.contains s '?'

let seg_matches ~pattern text =
  let np = String.length pattern and nt = String.length text in
  let memo = Array.make_matrix (np + 1) (nt + 1) (-1) in
  let rec go i j =
    if memo.(i).(j) <> -1 then memo.(i).(j) = 1
    else
      let res =
        if i = np && j = nt then true
        else if i < np && pattern.[i] = '*' then
          go (i + 1) j || (j < nt && go i (j + 1))
        else if i < np && j < nt && (pattern.[i] = '?' || pattern.[i] = text.[j]) then
          go (i + 1) (j + 1)
        else false in
      memo.(i).(j) <- (if res then 1 else 0);
      res in
  go 0 0

let glob_matches ~pattern path =
  let ps = Array.of_list (normalize_glob pattern) in
  let ts = Array.of_list (normalize_glob path) in
  let np = Array.length ps and nt = Array.length ts in
  if np = 0 || nt = 0 then false
  else
    let memo = Array.make_matrix (np + 1) (nt + 1) (-1) in
    let rec go i j =
      if memo.(i).(j) <> -1 then memo.(i).(j) = 1
      else
        let res =
          if i = np && j = nt then true
          else if i < np && ps.(i) = "**" then
            go (i + 1) j || (j < nt && go i (j + 1))
          else if i < np && j < nt && seg_matches ~pattern:ps.(i) ts.(j) then
            go (i + 1) (j + 1)
          else false in
        memo.(i).(j) <- (if res then 1 else 0);
        res in
    go 0 0

(* Does there exist a non-empty path segment matching both single-segment patterns p1 and p2? *)
let seg_overlap p1 p2 =
  let n1 = String.length p1 and n2 = String.length p2 in
  if n1 = 0 || n2 = 0 then false
  else
    let memo = Array.init (n1 + 1) (fun _ -> Array.make_matrix (n2 + 1) 2 (-1)) in
    let rec go i j m =
      let mi = if m then 1 else 0 in
      if memo.(i).(j).(mi) <> -1 then memo.(i).(j).(mi) = 1
      else
        let res =
          if i = n1 && j = n2 then m
          else if i < n1 && p1.[i] = '*' then
            go (i + 1) j m
            || (j < n2 && p2.[j] = '*' &&
                (go (i + 1) j true || go i (j + 1) true || go (i + 1) (j + 1) true))
            || (j < n2 && p2.[j] <> '*' && go i (j + 1) true)
          else if j < n2 && p2.[j] = '*' then
            go i (j + 1) m
            || (i < n1 && go (i + 1) j true)
          else if i < n1 && j < n2 then
            (p1.[i] = '?' || p2.[j] = '?' || p1.[i] = p2.[j]) && go (i + 1) (j + 1) true
          else false in
        memo.(i).(j).(mi) <- (if res then 1 else 0);
        res in
    go 0 0 false

(* Does there exist a non-empty repo-relative path matching both path globs g1 and g2? *)
let globs_overlap g1 g2 =
  let a1 = Array.of_list (normalize_glob g1) in
  let a2 = Array.of_list (normalize_glob g2) in
  let m1 = Array.length a1 and m2 = Array.length a2 in
  if m1 = 0 || m2 = 0 then false
  else
    let memo = Array.init (m1 + 1) (fun _ -> Array.make_matrix (m2 + 1) 2 (-1)) in
    let rec go i j m =
      let mi = if m then 1 else 0 in
      if memo.(i).(j).(mi) <> -1 then memo.(i).(j).(mi) = 1
      else
        let res =
          if i = m1 && j = m2 then m
          else if i < m1 && a1.(i) = "**" then
            go (i + 1) j m
            || (j < m2 && a2.(j) = "**" &&
                (go (i + 1) j true || go i (j + 1) true || go (i + 1) (j + 1) true))
            || (j < m2 && a2.(j) <> "**" && go i (j + 1) true)
          else if j < m2 && a2.(j) = "**" then
            go i (j + 1) m
            || (i < m1 && go (i + 1) j true)
          else if i < m1 && j < m2 then
            seg_overlap a1.(i) a2.(j) && go (i + 1) (j + 1) true
          else false in
        memo.(i).(j).(mi) <- (if res then 1 else 0);
        res in
    go 0 0 false

let is_overlap_file ~overlap_files g =
  let norm_g = normalize_glob_str g in
  if norm_g = "" then false
  else
    let wc = has_wildcard norm_g in
    List.exists (fun h ->
      let norm_h = normalize_glob_str h in
      norm_h <> "" &&
      (norm_g = norm_h || ((not wc) && glob_matches ~pattern:norm_h norm_g)))
      overlap_files

(* ---------- cycle detection ---------- *)

let find_cycle spec =
  let internal = Hashtbl.create (List.length spec.quests + 1) in
  List.iter (fun q -> Hashtbl.replace internal q.q_slug q.q_depends_on) spec.quests;
  let state = Hashtbl.create (List.length spec.quests + 1) in
  let rec dfs path u =
    match Hashtbl.find_opt state u with
    | Some 2 -> None
    | Some 1 ->
        let rec drop_until = function
          | [] -> [ u ]
          | x :: xs when x = u -> u :: xs @ [ u ]
          | _ :: xs -> drop_until xs in
        Some (drop_until (List.rev path))
    | _ ->
        Hashtbl.replace state u 1;
        let deps = match Hashtbl.find_opt internal u with Some ds -> ds | None -> [] in
        let rec go_deps = function
          | [] ->
              Hashtbl.replace state u 2;
              None
          | d :: rest ->
              if Hashtbl.mem internal d then
                (match dfs (u :: path) d with
                 | Some cyc -> Some cyc
                 | None -> go_deps rest)
              else go_deps rest in
        go_deps deps in
  List.fold_left (fun acc q ->
    match acc with Some _ -> acc | None -> dfs [] q.q_slug) None spec.quests

(* ---------- live evaluation ---------- *)

let default_status_of_spec q =
  if q.q_icebox <> [] then Icebox else Planned

let fold_map_events (events : map_event list) : event_fold =
  let empty = {
    ef_unlocked = [];
    ef_started = [];
    ef_merged = [];
    ef_passed_waves = [];
    ef_last_status = None;
    ef_current_wave = None;
  } in
  let add_unique x xs = if List.mem x xs then xs else xs @ [ x ] in
  let set_assoc k v xs = (k, v) :: List.remove_assoc k xs in
  let res =
    List.fold_left (fun acc ev ->
      match ev.me_edge with
      | "start" ->
          let w = Option.value ev.me_wave ~default:1 in
          { acc with
            ef_last_status = Some Map_active;
            ef_current_wave = Some (max w (Option.value acc.ef_current_wave ~default:1)) }
      | "wave_start" ->
          let w = Option.value ev.me_wave ~default:1 in
          { acc with
            ef_current_wave = Some (max w (Option.value acc.ef_current_wave ~default:1)) }
      | "quest_started" ->
          (match ev.me_quest with
           | Some q -> { acc with ef_started = add_unique q acc.ef_started }
           | None -> acc)
      | "quest_unlocked" ->
          (match ev.me_quest with
           | Some q -> { acc with ef_unlocked = add_unique q acc.ef_unlocked }
           | None -> acc)
      | "quest_merged" ->
          (match ev.me_quest, ev.me_commit_sha with
           | Some q, Some sha when sha <> "" ->
               { acc with ef_merged = set_assoc q sha acc.ef_merged }
           | _ -> acc)
      | "wave_pass" ->
          let w = Option.value ev.me_wave ~default:1 in
          let sha = Option.value ev.me_commit_sha ~default:"" in
          let next_w = max (Option.value acc.ef_current_wave ~default:1) (w + 1) in
          { acc with
            ef_passed_waves = set_assoc w sha acc.ef_passed_waves;
            ef_current_wave = Some next_w }
      | "promote" ->
          { acc with ef_last_status = Some Map_landed }
      | "cancel" ->
          { acc with ef_last_status = Some Map_canceled }
      | _ -> acc) empty events in
  { res with
    ef_merged = List.rev res.ef_merged;
    ef_passed_waves = List.sort (fun (a, _) (b, _) -> compare a b) res.ef_passed_waves }

let downstream_dependents ~quest (spec : t) =
  spec.quests
  |> List.filter_map (fun (q : map_quest_spec) ->
       if List.mem quest q.q_depends_on then Some q.q_slug else None)
  |> List.sort_uniq String.compare

let evaluate spec facts =
  let ef = fold_map_events facts.lf_map_events in
  let eff_map_status =
    match facts.lf_runtime_status, ef.ef_last_status with
    | Some st, _ -> st
    | None, Some st -> st
    | None, None -> spec.status in
  let eff_spec = { spec with status = eff_map_status } in
  let current_wave =
    match facts.lf_current_wave, ef.ef_current_wave with
    | Some w, Some ew -> max w ew
    | Some w, None -> max 1 w
    | None, Some ew -> max 1 ew
    | None, None -> 1 in
  let map_eff_lc =
    match eff_spec.lifecycle with
    | Some lc -> Some (lc, Quest_spec.Map_src)
    | None ->
        (match facts.lf_repo_lifecycle with
         | Some lc -> Some (lc, Quest_spec.Repo_src)
         | None -> None) in
  let live_quests =
    List.map (fun q ->
      let base_st = match List.assoc_opt q.q_slug facts.lf_quest_states with
        | Some s -> s
        | None -> default_status_of_spec q in
      let st =
        if base_st = Landed || base_st = Canceled then base_st
        else
          match List.assoc_opt q.q_slug ef.ef_merged with
          | Some sha ->
              (match List.assoc_opt sha facts.lf_merge_verified with
               | Some true -> Landed_in_map
               | Some false -> Ready_to_promote
               | None -> if facts.lf_map_branch <> None then Ready_to_promote else base_st)
          | None ->
              if base_st = Proposed && List.mem q.q_slug ef.ef_started then Active
              else base_st in
      let nc = List.assoc_opt q.q_slug facts.lf_node_counts in
      let has_qj = match List.assoc_opt q.q_slug facts.lf_has_quest_json with
        | Some b -> b
        | None -> false in
      let quest_lc =
        match List.assoc_opt q.q_slug facts.lf_quest_specs with
        | Some qs -> qs.Quest_spec.lifecycle
        | None -> None in
      let lq_eff_lc =
        match quest_lc with
        | Some lc -> Some (lc, Quest_spec.Quest_src)
        | None -> map_eff_lc in
      { lq_spec = q; lq_status = st; lq_node_counts = nc;
        lq_has_quest_json = has_qj; lq_effective_lifecycle = lq_eff_lc })
      eff_spec.quests in
  let status_of slug =
    match List.find_opt (fun lq -> lq.lq_spec.q_slug = slug) live_quests with
    | Some lq -> Some lq.lq_status
    | None ->
        (match List.assoc_opt slug facts.lf_external_states with
         | Some (Dep_ref.Resolved st) -> Some st
         | _ -> None) in
  let satisfied0 =
    List.filter_map (fun lq ->
      if is_dep_satisfied lq.lq_status then Some lq.lq_spec.q_slug else None) live_quests
    @ List.filter_map (fun (slug, res) ->
        if is_ext_dep_satisfied res then Some slug else None) facts.lf_external_states in
  let pool = List.filter (fun lq -> is_runnable lq.lq_status) live_quests in
  let rec compute_waves finished acc =
    let layer =
      List.filter (fun lq ->
        not (List.mem lq.lq_spec.q_slug finished)
        && List.for_all (fun d -> List.mem d finished) lq.lq_spec.q_depends_on)
        pool in
    match layer with
    | [] -> List.rev acc
    | _ ->
        let ids = List.sort String.compare (List.map (fun lq -> lq.lq_spec.q_slug) layer) in
        compute_waves (finished @ ids) (ids :: acc) in
  let waves = compute_waves satisfied0 [] in
  let wave1 = match waves with w :: _ -> w | [] -> [] in
  let ready =
    List.filter (fun slug ->
      match status_of slug with Some (Proposed | Planned) -> true | _ -> false)
      wave1 in
  let in_flight =
    List.filter_map (fun lq ->
      match lq.lq_status with
      | Active | Blocked | Ready_to_promote -> Some lq.lq_spec.q_slug
      | _ -> None)
      live_quests in
  let ready_to_promote =
    List.filter_map (fun lq ->
      if lq.lq_status = Ready_to_promote then Some lq.lq_spec.q_slug else None)
      live_quests in
  let landed_in_map =
    List.filter_map (fun lq ->
      if lq.lq_status = Landed_in_map then Some lq.lq_spec.q_slug else None)
      live_quests in
  let landed =
    List.filter_map (fun lq ->
      if lq.lq_status = Landed then Some lq.lq_spec.q_slug else None)
      live_quests in
  let canceled =
    List.filter_map (fun lq ->
      if lq.lq_status = Canceled then Some lq.lq_spec.q_slug else None)
      live_quests in
  let icebox =
    List.filter (fun lq -> lq.lq_status = Icebox) live_quests in
  let dependents d =
    List.filter_map (fun lq ->
      if List.mem d lq.lq_spec.q_depends_on then Some lq.lq_spec.q_slug else None)
      live_quests in
  let starved =
    List.filter_map (fun lq ->
      if lq.lq_status <> Blocked then None
      else
        let b = lq.lq_spec.q_slug in
        let seen = ref [ b ] and frontier = ref [ b ] in
        while !frontier <> [] do
          let next = List.concat_map dependents !frontier in
          frontier := dedup (List.filter (fun x -> not (List.mem x !seen)) next);
          seen := !seen @ !frontier
        done;
        let waiting =
          !seen
          |> List.filter (fun id ->
               id <> b &&
               (match status_of id with
                | Some st -> is_runnable st
                | None -> false))
          |> List.sort_uniq String.compare in
        if waiting = [] then None else Some (b, waiting))
      live_quests in
  {
    ev_spec = eff_spec;
    ev_map_branch = facts.lf_map_branch;
    ev_effective_lifecycle = map_eff_lc;
    ev_current_wave = current_wave;
    ev_unlocked_quests = ef.ef_unlocked;
    ev_passed_waves = ef.ef_passed_waves;
    ev_map_events = facts.lf_map_events;
    ev_quests = live_quests;
    ev_waves = waves;
    ev_ready = ready;
    ev_in_flight = in_flight;
    ev_ready_to_promote = ready_to_promote;
    ev_landed_in_map = landed_in_map;
    ev_starved = starved;
    ev_icebox = icebox;
    ev_landed = landed;
    ev_canceled = canceled;
  }

let apply_map_events spec events facts =
  evaluate spec { facts with lf_map_events = events }

(* ---------- check ---------- *)

let rec pairs = function
  | [] -> []
  | a :: rest -> List.map (fun b -> (a, b)) rest @ pairs rest

let quests_owns_overlap ~overlap_files (qa : map_quest_spec) (qb : map_quest_spec) =
  let (qa, qb) = if qa.q_slug <= qb.q_slug then (qa, qb) else (qb, qa) in
  let ga_list = List.filter (fun g -> not (is_overlap_file ~overlap_files g)) qa.q_owns in
  let gb_list = List.filter (fun g -> not (is_overlap_file ~overlap_files g)) qb.q_owns in
  List.concat_map (fun ga ->
    List.filter_map (fun gb ->
      if globs_overlap ga gb then Some (qa.q_slug, qb.q_slug, ga, gb) else None)
      gb_list) ga_list
  |> dedup

let valid_parallel_wave_group ~active_quests (spec : t) (facts : live_facts) (ev : eval_result) : string list option =
  if ev.ev_spec.status <> Map_active then None
  else
    let by_slug = List.map (fun lq -> (lq.lq_spec.q_slug, lq)) ev.ev_quests in
    let active_in_map =
      active_quests
      |> List.filter (fun s -> List.mem_assoc s by_slug)
      |> List.sort_uniq String.compare in
    if List.length active_in_map < 2 then None
    else
      let in_flight =
        List.filter (fun s ->
            not (List.mem s ev.ev_landed_in_map)
            && not (List.mem s ev.ev_landed)) active_in_map in
      if List.length in_flight <= 1 then Some active_in_map
      else
        let wave1 = match ev.ev_waves with w :: _ -> w | [] -> [] in
        let satisfied =
          List.filter_map (fun lq ->
            if is_dep_satisfied lq.lq_status then Some lq.lq_spec.q_slug else None) ev.ev_quests
          @ List.filter_map (fun (slug, res) ->
              if is_ext_dep_satisfied res then Some slug else None) facts.lf_external_states in
        let in_flight_ok =
          List.for_all (fun slug ->
            match List.assoc_opt slug by_slug with
            | None -> false
            | Some lq ->
                let in_wave =
                  List.mem slug wave1
                  || (lq.lq_status = Blocked
                      && List.for_all (fun d -> List.mem d satisfied) lq.lq_spec.q_depends_on) in
                in_wave && lq.lq_spec.q_owns <> [])
            in_flight in
        if not in_flight_ok then None
        else
          let has_overlap =
            pairs in_flight
            |> List.exists (fun (a, b) ->
                 match List.assoc_opt a by_slug, List.assoc_opt b by_slug with
                 | Some lqa, Some lqb ->
                     quests_owns_overlap ~overlap_files:spec.overlap_files lqa.lq_spec lqb.lq_spec <> []
                 | _ -> true) in
          if has_overlap then None else Some active_in_map

let check spec facts =
  let ev = evaluate spec facts in
  let mk_err code msg f = { d_level = Err; d_code = code; d_message = msg; d_facts = f } in
  let mk_warn code msg f = { d_level = Warn; d_code = code; d_message = msg; d_facts = f } in
  let track_ids = List.map (fun tr -> tr.tr_id) spec.tracks in
  let quest_map = List.map (fun lq -> (lq.lq_spec.q_slug, lq)) ev.ev_quests in
  let track_errs =
    List.filter_map (fun q ->
      if List.mem q.q_track track_ids then None
      else
        Some (mk_err "E_UNKNOWN_TRACK"
                (Printf.sprintf "quest %s references unknown track %s" q.q_slug q.q_track)
                [ ("quest", `String q.q_slug); ("track", `String q.q_track) ]))
      spec.quests in
  let dep_diags =
    List.concat_map (fun lq ->
      let q = lq.lq_spec in
      List.filter_map (fun dep ->
        match List.assoc_opt dep quest_map with
        | Some dep_lq ->
            if lq.lq_status <> Canceled && dep_lq.lq_status = Canceled then
              Some (mk_warn "W_DEPENDENCY_CANCELED"
                      (Printf.sprintf "quest %s depends on canceled quest %s" q.q_slug dep)
                      [ ("quest", `String q.q_slug); ("dependency", `String dep) ])
            else None
        | None ->
            (match List.assoc_opt dep facts.lf_external_states with
             | Some (Dep_ref.Resolved Canceled) when lq.lq_status <> Canceled ->
                 Some (mk_warn "W_DEPENDENCY_CANCELED"
                         (Printf.sprintf "quest %s depends on canceled external quest %s" q.q_slug dep)
                         [ ("quest", `String q.q_slug); ("dependency", `String dep) ])
             | Some (Dep_ref.Resolved st) ->
                 let is_xrepo =
                   match Dep_ref.parse dep with
                   | Ok r -> Dep_ref.is_cross_repo r
                   | Error _ -> false in
                 if lq.lq_status <> Canceled && is_xrepo && not (is_dep_satisfied st) then
                   Some (mk_warn "W_EXTERNAL_UNLANDED"
                           (Printf.sprintf "quest %s depends on unlanded cross-repo target %s (%s)"
                              q.q_slug dep (quest_status_to_string st))
                           [ ("quest", `String q.q_slug); ("dependency", `String dep);
                             ("status", `String (quest_status_to_string st)) ])
                 else None
             | Some (Dep_ref.Missing_repo repo) ->
                 Some (mk_err "E_MISSING_REPO"
                         (Printf.sprintf "quest %s depends on unregistered repo %s (via %s); register with bp3 repo add"
                            q.q_slug repo dep)
                         [ ("quest", `String q.q_slug); ("dependency", `String dep); ("repo", `String repo) ])
             | Some (Dep_ref.Missing_repo_path { repo; root_path }) ->
                 Some (mk_err "E_MISSING_REPO_PATH"
                         (Printf.sprintf "quest %s depends on repo %s whose registered path does not exist: %s"
                            q.q_slug repo root_path)
                         [ ("quest", `String q.q_slug); ("dependency", `String dep);
                           ("repo", `String repo); ("root_path", `String root_path) ])
             | Some Dep_ref.Ambiguous_target ->
                 Some (mk_err "E_AMBIGUOUS_DEP"
                         (Printf.sprintf "quest %s dependency %s matches both a quest and a map in the target repo"
                            q.q_slug dep)
                         [ ("quest", `String q.q_slug); ("dependency", `String dep) ])
             | Some Dep_ref.Unknown_target | None ->
                 Some (mk_err "E_UNKNOWN_DEP"
                         (Printf.sprintf "quest %s depends on unknown quest %s" q.q_slug dep)
                         [ ("quest", `String q.q_slug); ("dependency", `String dep) ])))
        q.q_depends_on)
      ev.ev_quests in
  let cycle_errs =
    match find_cycle spec with
    | Some cyc ->
        [ mk_err "E_CYCLE"
            ("dependency cycle: " ^ String.concat " -> " cyc)
            [ ("cycle", `List (List.map (fun s -> `String s) cyc)) ] ]
    | None -> [] in
  let icebox_diags =
    List.concat_map (fun lq ->
      let q = lq.lq_spec in
      let missing_errs =
        if lq.lq_status <> Icebox then []
        else
          Option.value (List.assoc_opt q.q_slug facts.lf_missing_icebox) ~default:[]
          |> List.map (fun p ->
               mk_err "E_MISSING_ICEBOX"
                 (Printf.sprintf "icebox quest %s references missing file %s" q.q_slug p)
                 [ ("quest", `String q.q_slug); ("path", `String p) ]) in
      let promoted_warns =
        if q.q_icebox = [] then []
        else
          let promoted_files = Option.value (List.assoc_opt q.q_slug facts.lf_promoted_icebox) ~default:[] in
          if lq.lq_status <> Icebox || promoted_files <> [] then
            [ mk_warn "W_ICEBOX_PROMOTED"
                (Printf.sprintf "quest %s still lists icebox path(s) after promotion/framing" q.q_slug)
                [ ("quest", `String q.q_slug);
                  ("status", `String (quest_status_to_string lq.lq_status));
                  ("icebox", `List (List.map (fun p -> `String p) q.q_icebox)) ] ]
          else [] in
      missing_errs @ promoted_warns)
      ev.ev_quests in
  let overlap_files = spec.overlap_files in
  let wave_diags =
    ev.ev_waves
    |> List.mapi (fun idx wave ->
         let wave_num = idx + 1 in
         if List.length wave < 2 then []
         else
           let empty_warns =
             List.filter_map (fun slug ->
               match List.assoc_opt slug quest_map with
               | Some lq when lq.lq_spec.q_owns = [] ->
                   Some (mk_warn "W_EMPTY_OWNS"
                           (Printf.sprintf "wave %d parallel quest %s has empty owns[]" wave_num slug)
                           [ ("wave", `Int wave_num); ("quest", `String slug) ])
               | _ -> None) wave in
           let overlap_errs =
             pairs wave
             |> List.concat_map (fun (a, b) ->
                  match List.assoc_opt a quest_map, List.assoc_opt b quest_map with
                  | Some lqa, Some lqb ->
                      quests_owns_overlap ~overlap_files lqa.lq_spec lqb.lq_spec
                      |> List.map (fun (sa, sb, ga, gb) ->
                           mk_err "E_OWNS_OVERLAP"
                             (Printf.sprintf "wave %d owns overlap between %s (%s) and %s (%s)"
                                wave_num sa ga sb gb)
                             [ ("wave", `Int wave_num);
                               ("quest_a", `String sa); ("quest_b", `String sb);
                               ("glob_a", `String ga); ("glob_b", `String gb) ])
                  | _ -> []) in
           empty_warns @ overlap_errs)
    |> List.concat in
  let lifecycle_errs =
    List.filter_map (fun lq ->
      let q = lq.lq_spec in
      if not (is_runnable lq.lq_status) then None
      else
        match List.assoc_opt q.q_slug facts.lf_quest_specs with
        | None -> None
        | Some qspec ->
            (match Quest_spec.validate_for_lifecycle
                     ~effective_lifecycle:(Option.map fst lq.lq_effective_lifecycle) qspec with
             | Ok () -> None
             | Error `Missing_lifecycle ->
                 Some (mk_err Names.e_lifecycle_missing
                         (Printf.sprintf "quest %s has no explicit lifecycle in quest.json, map.json, or %s"
                            q.q_slug Layout.manifest_file)
                         [ ("quest", `String q.q_slug) ])
             | Error (`Invalid es) ->
                 Some (mk_err Names.e_invalid_spec
                         (Printf.sprintf "quest %s failed lifecycle validation: %s"
                            q.q_slug (String.concat "; " es))
                         [ ("quest", `String q.q_slug);
                           ("errors", `List (List.map (fun s -> `String s) es)) ])))
      ev.ev_quests in
  let merge_drift_warns =
    let ef = fold_map_events facts.lf_map_events in
    List.filter_map (fun (q_slug, sha) ->
      match List.assoc_opt q_slug quest_map with
      | Some lq when lq.lq_status = Landed || lq.lq_status = Canceled -> None
      | Some _ ->
          if facts.lf_map_branch <> None
             && List.assoc_opt sha facts.lf_merge_verified <> Some true then
            Some (mk_warn "W_MAP_MERGE_DRIFT"
                    (Printf.sprintf "recorded quest_merged commit %s for %s is not an ancestor of %s; downgraded to ready_to_promote"
                       sha q_slug (Option.value facts.lf_map_branch ~default:"(none)"))
                    [ ("quest", `String q_slug);
                      ("commit_sha", `String sha);
                      ("map_branch", match facts.lf_map_branch with Some b -> `String b | None -> `Null) ])
          else None
      | None -> None) ef.ef_merged in
  let chapter_diags =
    match spec.chapters with
    | None -> []
    | Some ch ->
        let rc_errs =
          match ch.mc_red_chair with
          | None -> []
          | Some rc ->
              let unresolved =
                List.filter_map (fun (f : Quest_spec.red_chair_finding) ->
                  if f.rc_disposition = "open" && (f.rc_severity = "critical" || f.rc_severity = "major") then
                    Some
                      (mk_err "E_MAP_RED_CHAIR_OPEN"
                         (Printf.sprintf "map chapters.red_chair has open %s finding %s: %s"
                            f.rc_severity f.rc_id f.rc_claim)
                         [ ("finding_id", `String f.rc_id);
                           ("severity", `String f.rc_severity) ])
                  else None) rc.rc_findings in
              let open_qs =
                List.map (fun (oq : Quest_spec.open_question) ->
                  mk_err "E_MAP_OPEN_QUESTION"
                    (Printf.sprintf "map chapters.red_chair has unresolved open question (owner: %s): %s"
                       oq.oq_owner oq.oq_question)
                    [ ("owner", `String oq.oq_owner) ]) rc.rc_open_questions in
              unresolved @ open_qs in
        let dup_meta_warns =
          match spec.shared_context with
          | None -> []
          | Some sc ->
              let moved_keys = [ "contract"; "design"; "decisions" ] in
              List.filter_map (fun k ->
                if List.mem_assoc k sc.sc_metadata then
                  Some
                    (mk_warn "W_MAP_METADATA_DUPLICATE"
                       (Printf.sprintf
                          "shared_context.metadata still contains %S alongside typed chapters; remove the duplicate key."
                          k)
                       [ ("key", `String k) ])
                else None) moved_keys in
        rc_errs @ dup_meta_warns in
  let pass_drift =
    if facts.lf_runtime_status <> Some Map_active then []
    else List.filter_map (fun (wave, sha) ->
      if List.assoc_opt sha facts.lf_merge_verified = Some false then
        Some (mk_err Names.e_stale_world "Passed wave commit missing from integration history."
                [ "wave", `Int wave; "commit", `String sha ])
      else None) ev.ev_passed_waves in
  let all = pass_drift @ track_errs @ dep_diags @ cycle_errs @ icebox_diags @ wave_diags @ lifecycle_errs @ merge_drift_warns @ chapter_diags in
  let errors = List.filter (fun d -> d.d_level = Err) all in
  let warnings = List.filter (fun d -> d.d_level = Warn) all in
  { ck_ok = (errors = []); ck_errors = errors; ck_warnings = warnings; ck_waves = ev.ev_waves }

(* A verified Git merge changes DAG readiness immediately, but its successors
   must wait for the integration gate. Reconstruct the unpassed layer even
   between git merge and the corresponding quest_merged event. *)
let wave_frontier ev facts =
  let recorded wave slug =
    List.exists (fun e ->
      e.me_edge = "quest_merged" && e.me_quest = Some slug
      && (match e.me_wave with Some w -> wave w | None -> false)
      && (match e.me_commit_sha with
          | Some sha -> List.assoc_opt sha facts.lf_merge_verified = Some true
          | None -> false)) ev.ev_map_events in
  let active = facts.lf_runtime_status = Some Map_active in
  let passed slug =
    not active || recorded (fun w -> List.mem_assoc w ev.ev_passed_waves) slug in
  let completed =
    ev.ev_landed @ List.filter passed ev.ev_landed_in_map
    @ List.filter_map (fun (slug, st) ->
        if is_ext_dep_satisfied st then Some slug else None) facts.lf_external_states in
  let layer done_ =
    ev.ev_quests |> List.filter_map (fun lq ->
      let q = lq.lq_spec in
      if not (List.mem q.q_slug done_)
         && lq.lq_status <> Icebox && lq.lq_status <> Canceled
         && List.for_all (fun d -> List.mem d done_) q.q_depends_on
      then Some q.q_slug else None)
    |> List.sort String.compare in
  let members = layer completed in
  let integrated q = List.mem q ev.ev_landed_in_map in
  let recorded_now = recorded (( = ) ev.ev_current_wave) in
  let unrecorded = List.filter (fun q -> integrated q && not (recorded_now q)) members in
  let ready =
    active && facts.lf_desk_merge = None && members <> [] && unrecorded = []
    && List.for_all (fun q ->
         integrated q && List.assoc_opt q facts.lf_quest_states = Some Landed_in_map) members
    && List.for_all (fun e ->
         e.me_wave <> Some ev.ev_current_wave
         || e.me_edge <> "quest_merged"
         || (match e.me_quest with Some q -> List.mem q members | None -> false)) ev.ev_map_events
    && List.for_all (fun lq ->
         not (List.mem lq.lq_spec.q_slug members) || not lq.lq_spec.q_manual
         || List.mem lq.lq_spec.q_slug ev.ev_unlocked_quests) ev.ev_quests in
  members, layer (members @ completed), unrecorded, ready

let desk_cmd_for ~map_branch slug =
  match map_branch with
  | Some br -> Printf.sprintf "bp3 harness desk prepare --quest %s --base %s" slug br
  | None -> Printf.sprintf "bp3 harness desk prepare --quest %s" slug

let wave_plan spec facts =
  let ev = evaluate spec facts in
  let ck = check spec facts in
  if not ck.ck_ok then
    {
      wp_ok = false;
      wp_map_id = spec.id;
      wp_map_branch = ev.ev_map_branch;
      wp_effective_lifecycle = ev.ev_effective_lifecycle;
      wp_wave = ev.ev_current_wave;
      wp_members = []; wp_unrecorded = []; wp_ready_for_gate = false;
      wp_merge_in_progress = facts.lf_desk_merge;
      wp_launchable = [];
      wp_manual_ready = [];
      wp_in_flight = ev.ev_in_flight;
      wp_needs_framing = [];
      wp_waiting_promotion = ev.ev_ready_to_promote;
      wp_landed_in_map = ev.ev_landed_in_map;
      wp_next_wave_preview = [];
      wp_errors = ck.ck_errors;
      wp_warnings = ck.ck_warnings;
    }
  else
    let by_slug = List.map (fun lq -> (lq.lq_spec.q_slug, lq)) ev.ev_quests in
    let w1, w2, unrecorded, ready = wave_frontier ev facts in
    let is_unlocked slug = List.mem slug ev.ev_unlocked_quests in
    let mk_item lq =
      {
        wl_slug = lq.lq_spec.q_slug;
        wl_label = lq.lq_spec.q_label;
        wl_track = lq.lq_spec.q_track;
        wl_owns = lq.lq_spec.q_owns;
        wl_has_quest_json = lq.lq_has_quest_json;
        wl_effective_lifecycle = lq.lq_effective_lifecycle;
        wl_desk_cmd = desk_cmd_for ~map_branch:ev.ev_map_branch lq.lq_spec.q_slug;
      } in
    let launchable =
      List.filter_map (fun s ->
        match List.assoc_opt s by_slug with
        | Some lq when lq.lq_status = Proposed && (not lq.lq_spec.q_manual || is_unlocked s) ->
            Some (mk_item lq)
        | _ -> None)
        w1 in
    let manual_ready =
      List.filter_map (fun s ->
        match List.assoc_opt s by_slug with
        | Some lq when lq.lq_spec.q_manual && not (is_unlocked s) ->
            Some (mk_item lq)
        | _ -> None)
        w1 in
    let in_wave s = List.mem s w1 in
    let w1_in_flight = List.filter in_wave ev.ev_in_flight |> List.sort String.compare in
    let needs_framing =
      List.filter (fun s ->
        match List.assoc_opt s by_slug with
        | Some lq -> lq.lq_status = Planned
        | None -> false)
        w1 in
    {
      wp_ok = true;
      wp_map_id = spec.id;
      wp_map_branch = ev.ev_map_branch;
      wp_effective_lifecycle = ev.ev_effective_lifecycle;
      wp_wave = ev.ev_current_wave;
      wp_members = w1;
      wp_unrecorded = unrecorded;
      wp_ready_for_gate = ready;
      wp_merge_in_progress = facts.lf_desk_merge;
      wp_launchable = launchable;
      wp_manual_ready = manual_ready;
      wp_in_flight = w1_in_flight;
      wp_needs_framing = needs_framing;
      wp_waiting_promotion = List.filter in_wave ev.ev_ready_to_promote;
      wp_landed_in_map = ev.ev_landed_in_map;
      wp_next_wave_preview = w2;
      wp_errors = [];
      wp_warnings = ck.ck_warnings;
    }

(* ---------- JSON serializers ---------- *)

let opt_str_json = function Some s -> `String s | None -> `Null

let eff_lc_fields = function
  | Some (lc, src) ->
      [ ("effective_lifecycle", `String (Backpack.lifecycle_to_string lc));
        ("lifecycle_source", `String (Quest_spec.lifecycle_source_to_string src)) ]
  | None ->
      [ ("effective_lifecycle", `Null);
        ("lifecycle_source", `Null) ]

let eff_lc_tag = function
  | Some (lc, src) ->
      Printf.sprintf " lifecycle:%s(%s)"
        (Backpack.lifecycle_to_string lc)
        (Quest_spec.lifecycle_source_to_string src)
  | None -> ""

let diag_json d =
  `Assoc [
    ("level", `String (match d.d_level with Err -> "error" | Warn -> "warning"));
    ("code", `String d.d_code);
    ("message", `String d.d_message);
    ("facts", `Assoc d.d_facts);
  ]

let node_counts_json = function
  | None -> `Null
  | Some nc ->
      `Assoc [
        ("total", `Int nc.nc_total);
        ("landed", `Int nc.nc_landed);
        ("active", `Int nc.nc_active);
        ("blocked", `Int nc.nc_blocked);
      ]

let live_quest_json lq =
  let q = lq.lq_spec in
  `Assoc ([
    ("slug", `String q.q_slug);
    ("label", opt_str_json q.q_label);
    ("track", `String q.q_track);
    ("summary", `String q.q_summary);
    ("status", `String (quest_status_to_string lq.lq_status));
    ("manual", `Bool q.q_manual);
    ("depends_on", `List (List.map (fun s -> `String s) q.q_depends_on));
    ("owns", `List (List.map (fun s -> `String s) q.q_owns));
    ("icebox", `List (List.map (fun s -> `String s) q.q_icebox));
    ("trigger", opt_str_json q.q_trigger);
    ("has_quest_json", `Bool lq.lq_has_quest_json);
    ("node_counts", node_counts_json lq.lq_node_counts);
  ] @ eff_lc_fields lq.lq_effective_lifecycle)

let map_diagram_json d =
  `Assoc [
    ("title", `String d.md_title);
    ("format", `String (diagram_format_to_string d.md_format));
    ("lines", `List (List.map (fun l -> `String l) d.md_lines));
  ]

let shared_context_json = function
  | None -> `Null
  | Some sc ->
      `Assoc [
        ("prose", `String sc.sc_prose);
        ("diagrams", `List (List.map map_diagram_json sc.sc_diagrams));
        ("metadata", `Assoc sc.sc_metadata);
      ]

let shared_diagrams_json spec =
  match spec.shared_context with
  | None -> `List []
  | Some sc -> `List (List.map map_diagram_json sc.sc_diagrams)

let skip_verify_prefix = "[skip-verify] "

let map_event_json (e : map_event) =
  let sv_fields =
    if e.me_edge = "wave_pass" then
      match Util.strip_prefix ~prefix:skip_verify_prefix e.me_reason with
      | Some raw_reason ->
          [
            ("full_suite_verify", `String "skipped");
            ("skip_verify_reason", `String (String.trim raw_reason));
            ("skip_verify_auth", opt_str_json e.me_decider);
          ]
      | None -> []
    else [] in
  `Assoc ([
    ("id", `Int e.me_id);
    ("ts", `String e.me_ts);
    ("edge", `String e.me_edge);
    ("wave", match e.me_wave with Some w -> `Int w | None -> `Null);
    ("quest", opt_str_json e.me_quest);
    ("commit_sha", opt_str_json e.me_commit_sha);
    ("decider", opt_str_json e.me_decider);
    ("reason", `String e.me_reason);
  ] @ sv_fields)

let graph_digest (spec : t) : string =
  let sorted_strs xs = List.sort String.compare xs |> List.map (fun s -> `String s) in
  let tracks =
    spec.tracks
    |> List.map (fun tr -> tr.tr_id)
    |> List.sort String.compare
    |> List.map (fun id -> `String id) in
  let quests =
    spec.quests
    |> List.sort (fun a b -> String.compare a.q_slug b.q_slug)
    |> List.map (fun q ->
         `Assoc [
           ("depends_on", `List (sorted_strs q.q_depends_on));
           ("icebox", `List (sorted_strs q.q_icebox));
           ("manual", `Bool q.q_manual);
           ("owns", `List (sorted_strs q.q_owns));
           ("slug", `String q.q_slug);
           ("track", `String q.q_track);
         ]) in
  let canonical =
    Yojson.Safe.to_string
      (`Assoc [
        ("id", `String spec.id);
        ("overlap_files", `List (sorted_strs spec.overlap_files));
        ("quests", `List quests);
        ("tracks", `List tracks);
      ]) in
  Digest.to_hex (Digest.string canonical)

(* The track, not a title or caller flag, selects integrated review. *)
let integration_terminal spec =
  let terminals = List.filter (fun q -> q.q_track = "integration") spec.quests in
  match List.exists (fun t -> t.tr_id = "integration") spec.tracks, terminals with
  | false, [] -> Ok None
  | true, [sink] when find_cycle spec = None ->
      let rec visit seen = function
        | [] -> seen
        | slug :: rest when List.mem slug seen -> visit seen rest
        | slug :: rest ->
            match List.find_opt (fun q -> q.q_slug = slug) spec.quests with
            | None -> visit seen rest
            | Some q -> visit (slug :: seen) (q.q_depends_on @ rest) in
      if List.length (visit [] [sink.q_slug]) = List.length spec.quests then Ok (Some sink.q_slug)
      else Error "integration terminal must depend on every contributor"
  | _ -> Error "integration requires one terminal in an acyclic map"

(* Only an independently read Book can establish that no pin is required.
   The caller obtains landed identities from checked contributor ancestry. *)
type book_snapshot = { book : Blueprint.blob; blueprint : Blueprint.blob option }
type combined = {
  bindings : (string * Blueprint.binding) list;
  definitions : (Workload.key * string) list;
  reference : string;
  source : string;
}

let resolve_snapshot quest revision snapshot =
  let open Syntax.Result_syntax in
  let b = snapshot.book in
  if b.revision <> revision || b.repo_path <> Store.quest_json_path quest ||
     b.mode <> "100644" then Error ["wrong Book source: " ^ quest]
  else
    let* spec = Quest_spec.parse_string b.bytes in
    if Option.is_some (Quest_spec.quest_pin spec.chapters) <> Option.is_some snapshot.blueprint
    then Error ["missing or unexpected blueprint: " ^ quest]
    else
      let+ binding = Quest_spec.resolve_blueprint ~quest ~revision ~blob:snapshot.blueprint spec in
      binding, List.map (fun (n:Blueprint.node_scope) -> quest,n.node_id)
        (Quest_spec.blueprint_scopes spec)

let combined_contract ~members ~landed ~reference ~source books =
  let open Syntax.Result_syntax in
  let add acc (quest, before, after) =
    let* bindings, nodes = acc in
    let* binding, ids = resolve_snapshot quest reference before in
    let* _ = resolve_snapshot quest source after in
    if before.book.bytes <> after.book.bytes then Error ["changed Book: " ^ quest]
    else Ok ((quest,binding)::bindings, ids @ nodes) in
  let owners = List.map (fun (q,_,_) -> q) books in
  if List.sort String.compare owners <> List.sort_uniq String.compare members then
    Error ["missing, duplicate or unexpected combined Book"]
  else
    let* bindings, nodes = List.fold_left add (Ok ([],[])) books in
    let* checks = Workload.required ~approved:bindings in
    let present id = List.mem id nodes && List.mem id landed in
    if List.for_all (fun (o:Workload.obligation) ->
        List.for_all present o.definition.contributors) checks then
      let definitions = List.map (fun (o:Workload.obligation) -> o.key,o.definition_digest) checks in
      Ok {bindings;definitions;reference;source}
    else Error ["unverified workload contributor"]

let combined_checks contract ~binding raw =
  let open Syntax.Result_syntax in
  let expected = Workload_evidence.{binding; revision=contract.source; baseline=Some contract.reference} in
  let+ report = Workload_evidence.evaluate ~approved:contract.bindings ~expected (Some raw) in
  Workload_evidence.satisfied report

type landing = Revision of string | Approval of string option

let revisions nodes = List.filter_map (function
  | _,Revision sha -> Some sha | _,Approval _ -> None) nodes

type contribution = {
  owner : string; wave : int; event_id : int; merge : string;
  parents : string list; tip : string option; nodes : (string * landing) list;
}

(* A reviewed Book opts a specific code node into a correction by naming it
   in notes. The link selects the entire original contract, not a copy. *)
let correction_scope ~fix ~deps (spec:Quest_spec.t) =
  let named (n:Quest_spec.node_spec) = List.mem ("correction:"^fix) n.notes in
  match List.filter named spec.chapters.ch_nodes with
  | [n] when n.kind=Store.Code && n.lane="standard" && deps=[n.id] &&
             Quest_spec.find_node spec fix=None -> Ok n
  | _ -> Error "Reframe the Book: require a unique correction:<node> on the original standard code node"

let supersede ~owner ~prior ~base ~first ~tip ~merge ~event_id ~fix rows =
  match List.find_opt (fun c -> c.owner=owner) rows with
  | Some c when c.merge=prior && base=first && first<>tip && event_id>c.event_id ->
      let next = {c with merge;event_id;tip=Some tip;parents=[first;tip];
                        nodes=(fix,Revision tip)::c.nodes} in
      Ok (List.map (fun row -> if row.owner=owner then next else row) rows)
  | _ -> Error "Correction does not supersede the current contribution"

type wave_proof = {
  opened : int; completed : int; number : int; checked : string; topology : string;
}

(* Compute the fixed schedule from the approved DAG, not the live ready set. *)
let schedule ~external_states spec =
  let rec step wave assigned remaining =
    match remaining with
    | [] -> Ok assigned
    | _ ->
        let satisfied dep = List.mem_assoc dep assigned ||
          (not (List.exists (fun q -> q.q_slug = dep) spec.quests) &&
           Option.fold ~none:false ~some:is_ext_dep_satisfied (List.assoc_opt dep external_states)) in
        let ready, rest = List.partition (fun q -> List.for_all satisfied q.q_depends_on) remaining in
        if ready = [] then Error "cyclic contributor graph or unmet external dependency"
        else step (wave+1) (List.map (fun q -> q.q_slug,wave) ready @ assigned) rest in
  step 1 [] spec.quests

let assembled ~external_states ~spec ~through ~base ~head rows =
  let open Syntax.Result_syntax in
  let* waves = schedule ~external_states spec in
  let expected = List.filter (fun (_,w) -> w <= through) waves in
  let actual = List.map (fun c -> c.owner,c.wave) rows in
  let rec serial previous last_wave last_id = function
    | [] -> if previous = head then Ok () else Error "assembled tip changed"
    | c::rest ->
        let commits = revisions c.nodes in
        let valid = match c.tip, c.parents with
          | None, [] -> commits = [] && c.merge = previous
          | Some tip, [first;second] ->
              first = previous && second = tip && first <> second
          | _ -> false in
        if not valid || c.nodes = [] || c.event_id <= last_id || c.wave < last_wave
        then Error ("invalid serial contribution: " ^ c.owner)
        else serial c.merge c.wave c.event_id rest in
  if through < 1 || not (List.exists (fun (_,w) -> w=through) waves)
     || List.sort compare expected <> List.sort compare actual
  then Error "incomplete, duplicate or misattributed contributors"
  else serial base 0 0 rows

let terminal_eligibility ~external_states ~spec ~terminal ~wave ~base ~head ~active ~unlocked ~proof rows =
  let open Syntax.Result_syntax in
  let* sink = integration_terminal spec in
  let* waves = schedule ~external_states spec in
  let manual = List.exists (fun q -> q.q_slug=terminal && q.q_manual) spec.quests in
  if not active || sink <> Some terminal || List.assoc_opt terminal waves <> Some wave ||
     (manual && not unlocked) then Error "terminal membership, wave or unlock mismatch"
  else if wave = 1 then
    if rows = [] && head = base then Ok () else Error "unexpected initial integration base"
  else
    let* () = assembled ~external_states ~spec ~through:(wave-1) ~base ~head rows in
    match proof with
    | Some p when p.number = wave-1 && p.checked = head && p.topology = graph_digest spec &&
                  p.completed > p.opened && List.for_all (fun c -> c.event_id < p.opened) rows -> Ok ()
    | _ -> Error "missing or stale preceding wave evidence"

(* Final challenge shares the specialist answer and committed source proof.
   Unlike a node grade, it never requests a correctness run. *)
let final_challenge ~desk ~blob (a:Grade_evidence.challenge) =
  let open Grade_evidence in
  let anchored = match a.proof with Source s -> matches_source ~blob s | Run _ -> false in
  if a.role<>Backpack.Red_chair || a.binding<>desk || not anchored ||
     not (List.for_all (valid_rule a.role) a.findings)
  then Error "Expected red-chair challenge with a committed anchor on the reviewed desk"
  else Ok (a.verdict="ship" && List.for_all (fun f -> f.severity="minor") a.findings)

let rollup_json ?source ~path ev (ck : check_result) =
  let s = ev.ev_spec in
  let src = Option.value source ~default:("checkout:" ^ path) in
  `Assoc ([
    ("ok", `Bool true);
    ("map", `Assoc ([
      ("id", `String s.id);
      ("version", `Int s.version);
      ("title", `String s.title);
      ("tldr", `String s.tldr);
      ("context", `String s.context);
      ("refs", `List (List.map (fun r -> `String r) s.refs));
      ("shared_context", shared_context_json s.shared_context);
      ("has_chapters", `Bool (s.chapters <> None));
      ("status", `String (map_status_to_string s.status));
      ("lifecycle", opt_str_json (Option.map Backpack.lifecycle_to_string s.lifecycle));
      ("path", `String path);
      ("source", `String src);
      ("graph_digest", `String (graph_digest s));
      ("map_branch", opt_str_json ev.ev_map_branch);
      ("current_wave", `Int ev.ev_current_wave);
      ("overlap_files", `List (List.map (fun h -> `String h) s.overlap_files));
    ] @ eff_lc_fields ev.ev_effective_lifecycle));
  ] @ eff_lc_fields ev.ev_effective_lifecycle @ [
    ("tracks", `List (List.map (fun tr ->
      `Assoc [
        ("id", `String tr.tr_id);
        ("title", `String tr.tr_title);
        ("context", `String tr.tr_context);
      ]) s.tracks));
    ("quests", `List (List.map live_quest_json ev.ev_quests));
    ("waves", `List (List.map (fun w -> `List (List.map (fun x -> `String x) w)) ev.ev_waves));
    ("ready", `List (List.map (fun x -> `String x) ev.ev_ready));
    ("in_flight", `List (List.map (fun x -> `String x) ev.ev_in_flight));
    ("ready_to_promote", `List (List.map (fun x -> `String x) ev.ev_ready_to_promote));
    ("landed_in_map", `List (List.map (fun x -> `String x) ev.ev_landed_in_map));
    ("landed", `List (List.map (fun x -> `String x) ev.ev_landed));
    ("canceled", `List (List.map (fun x -> `String x) ev.ev_canceled));
    ("unlocked_quests", `List (List.map (fun x -> `String x) ev.ev_unlocked_quests));
    ("passed_waves", `List (List.map (fun (w, sha) ->
      `Assoc [ ("wave", `Int w); ("commit_sha", `String sha) ]) ev.ev_passed_waves));
    ("map_events", `List (List.map map_event_json ev.ev_map_events));
    ("starved", `List (List.map (fun (b, ws) ->
      `Assoc [
        ("blocked", `String b);
        ("starved", `List (List.map (fun x -> `String x) ws));
      ]) ev.ev_starved));
    ("icebox", `List (List.map (fun lq ->
      `Assoc [
        ("slug", `String lq.lq_spec.q_slug);
        ("label", opt_str_json lq.lq_spec.q_label);
        ("track", `String lq.lq_spec.q_track);
        ("icebox", `List (List.map (fun p -> `String p) lq.lq_spec.q_icebox));
        ("trigger", opt_str_json lq.lq_spec.q_trigger);
      ]) ev.ev_icebox));
    ("warnings", `List (List.map diag_json ck.ck_warnings));
  ])

let check_json ?source ?graph_digest ~map_id ck =
  let extra =
    (match source with Some s -> [ ("source", `String s) ] | None -> [])
    @ (match graph_digest with Some d -> [ ("graph_digest", `String d) ] | None -> []) in
  `Assoc ([
    ("ok", `Bool ck.ck_ok);
    ("map", `String map_id);
  ] @ extra @ [
    ("errors", `List (List.map diag_json ck.ck_errors));
    ("warnings", `List (List.map diag_json ck.ck_warnings));
    ("waves", `List (List.map (fun w -> `List (List.map (fun x -> `String x) w)) ck.ck_waves));
  ])

let wave_item_json it =
  `Assoc ([
    ("slug", `String it.wl_slug);
    ("label", opt_str_json it.wl_label);
    ("track", `String it.wl_track);
    ("owns", `List (List.map (fun g -> `String g) it.wl_owns));
    ("has_quest_json", `Bool it.wl_has_quest_json);
    ("desk_cmd", `String it.wl_desk_cmd);
  ] @ eff_lc_fields it.wl_effective_lifecycle)

let desk_merge_json = function
  | None -> `Null
  | Some dm ->
      `Assoc [
        ("desk", `String dm.dm_desk);
        ("head", opt_str_json dm.dm_head);
        ("merge_head", `String dm.dm_merge_head);
        ("unmerged_files", `List (List.map (fun s -> `String s) dm.dm_unmerged_files));
      ]

let wave_plan_json ?source ?graph_digest wp =
  let extra =
    (match source with Some s -> [ ("source", `String s) ] | None -> [])
    @ (match graph_digest with Some d -> [ ("graph_digest", `String d) ] | None -> []) in
  `Assoc ([
    ("ok", `Bool wp.wp_ok);
    ("map", `String wp.wp_map_id);
  ] @ extra @ [
    ("map_branch", opt_str_json wp.wp_map_branch);
    ("wave", `Int wp.wp_wave);
    ("members", `List (List.map (fun s -> `String s) wp.wp_members));
    ("unrecorded", `List (List.map (fun s -> `String s) wp.wp_unrecorded));
    ("ready_for_gate", `Bool wp.wp_ready_for_gate);
    ("merge_in_progress", desk_merge_json wp.wp_merge_in_progress);
  ] @ eff_lc_fields wp.wp_effective_lifecycle @ [
    ("launchable", `List (List.map wave_item_json wp.wp_launchable));
    ("manual_ready", `List (List.map wave_item_json wp.wp_manual_ready));
    ("in_flight", `List (List.map (fun s -> `String s) wp.wp_in_flight));
    ("needs_framing", `List (List.map (fun s -> `String s) wp.wp_needs_framing));
    ("waiting_promotion", `List (List.map (fun s -> `String s) wp.wp_waiting_promotion));
    ("landed_in_map", `List (List.map (fun s -> `String s) wp.wp_landed_in_map));
    ("next_wave_preview", `List (List.map (fun s -> `String s) wp.wp_next_wave_preview));
    ("errors", `List (List.map diag_json wp.wp_errors));
    ("warnings", `List (List.map diag_json wp.wp_warnings));
  ])

(* ---------- human renderers (ASCII, Mermaid, tables) ---------- *)

let quest_display_name lq =
  match lq.lq_spec.q_label with
  | Some lbl -> Printf.sprintf "%s %s" lbl lq.lq_spec.q_slug
  | None -> lq.lq_spec.q_slug

let render_ascii ~generated_at ev =
  let s = ev.ev_spec in
  let b = Buffer.create 512 in
  Printf.bprintf b "map %s diagram (generated from live state at %s)\n" s.id generated_at;
  Printf.bprintf b "title: %s [%s]%s%s\n" s.title (map_status_to_string s.status)
    (eff_lc_tag ev.ev_effective_lifecycle)
    (match ev.ev_map_branch with Some br -> " branch: " ^ br | None -> "");
  Buffer.add_string b "tracks:\n";
  List.iter (fun tr ->
    Printf.bprintf b "  [%s] %s\n" tr.tr_id tr.tr_title;
    let qs = List.filter (fun lq -> lq.lq_spec.q_track = tr.tr_id) ev.ev_quests in
    List.iter (fun lq ->
      let manual_tag = if lq.lq_spec.q_manual then ", manual" else "" in
      Printf.bprintf b "    - %s (%s%s)\n"
        (quest_display_name lq) (quest_status_to_string lq.lq_status) manual_tag)
      qs)
    s.tracks;
  Buffer.add_string b "deps:\n";
  let deps =
    List.concat_map (fun lq ->
      List.map (fun d -> (d, lq.lq_spec.q_slug)) lq.lq_spec.q_depends_on)
      ev.ev_quests in
  (match deps with
   | [] -> Buffer.add_string b "  (none)\n"
   | _ -> List.iter (fun (d, q) ->
       Printf.bprintf b "  %s \xe2\x94\x80dep\xe2\x94\x80\xe2\x96\xba %s\n" d q) deps);
  Buffer.add_string b "waves:\n";
  (match ev.ev_waves with
   | [] -> Buffer.add_string b "  (none)\n"
   | _ -> List.iteri (fun i w ->
       Printf.bprintf b "  wave %d: %s\n" (i + 1) (String.concat ", " w)) ev.ev_waves);
  Buffer.add_string b "starved:\n";
  (match ev.ev_starved with
   | [] -> Buffer.add_string b "  (none)\n"
   | _ -> List.iter (fun (bl, ws) ->
       Printf.bprintf b "  %s starves: %s\n" bl (String.concat ", " ws)) ev.ev_starved);
  Buffer.add_string b "icebox:\n";
  (match ev.ev_icebox with
   | [] -> Buffer.add_string b "  (none)\n"
   | _ -> List.iter (fun lq ->
       let trig = match lq.lq_spec.q_trigger with Some t -> t | None -> "-" in
       Printf.bprintf b "  %s (trigger: %s)\n" (quest_display_name lq) trig) ev.ev_icebox);
  (match s.shared_context with
   | Some sc when sc.sc_diagrams <> [] ->
       Buffer.add_string b "shared_diagrams:\n";
       List.iter (fun d ->
         Printf.bprintf b "  [%s] %s\n" (diagram_format_to_string d.md_format) d.md_title;
         List.iter (fun l ->
           if l = "" then Buffer.add_char b '\n'
           else Printf.bprintf b "    %s\n" l) d.md_lines)
         sc.sc_diagrams
   | _ -> ());
  Buffer.contents b

let mermaid_id s =
  String.map (fun c ->
    if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
       || (c >= '0' && c <= '9') || c = '_' then c else '_') s

let mermaid_escape s =
  let b = Buffer.create (String.length s) in
  String.iter (fun c ->
    if c = '"' then Buffer.add_string b "'" else Buffer.add_char b c) s;
  Buffer.contents b

let render_mermaid ~generated_at ev =
  let s = ev.ev_spec in
  let b = Buffer.create 512 in
  Printf.bprintf b "%%%% generated from live state at %s\n" generated_at;
  Printf.bprintf b "%%%% map %s status: %s\n" s.id (map_status_to_string s.status);
  Buffer.add_string b "graph LR\n";
  List.iter (fun tr ->
    Printf.bprintf b "  subgraph track_%s[\"%s\"]\n"
      (mermaid_id tr.tr_id) (mermaid_escape tr.tr_title);
    let qs = List.filter (fun lq -> lq.lq_spec.q_track = tr.tr_id) ev.ev_quests in
    List.iter (fun lq ->
      let manual_tag = if lq.lq_spec.q_manual then ", manual" else "" in
      let lbl = Printf.sprintf "%s (%s%s)"
        (quest_display_name lq) (quest_status_to_string lq.lq_status) manual_tag in
      Printf.bprintf b "    %s[\"%s\"]\n"
        (mermaid_id lq.lq_spec.q_slug) (mermaid_escape lbl))
      qs;
    Buffer.add_string b "  end\n")
    s.tracks;
  List.iter (fun lq ->
    List.iter (fun d ->
      Printf.bprintf b "  %s -->|dep| %s\n"
        (mermaid_id d) (mermaid_id lq.lq_spec.q_slug))
      lq.lq_spec.q_depends_on)
    ev.ev_quests;
  List.iteri (fun i w ->
    Printf.bprintf b "  %%%% wave %d: %s\n" (i + 1) (String.concat ", " w))
    ev.ev_waves;
  List.iter (fun (bl, ws) ->
    Printf.bprintf b "  %%%% %s starves: %s\n" bl (String.concat ", " ws))
    ev.ev_starved;
  (match s.shared_context with
   | Some sc when sc.sc_diagrams <> [] ->
       let sanitize_comment str =
         String.map (fun c -> if c = '\n' || c = '\r' then ' ' else c) str in
       List.iter (fun d ->
         Printf.bprintf b "  %%%% shared_diagram [%s]: %s\n"
           (diagram_format_to_string d.md_format) (sanitize_comment d.md_title))
         sc.sc_diagrams
   | _ -> ());
  Buffer.contents b

let summarize_metadata_value = function
  | `List xs -> Printf.sprintf "[%d items]" (List.length xs)
  | `Assoc fs -> Printf.sprintf "{%d keys}" (List.length fs)
  | v -> Yojson.Safe.to_string v

let render_table_rollup ev =
  let s = ev.ev_spec in
  let b = Buffer.create 512 in
  Printf.bprintf b "map %s [%s]%s%s — %s\n" s.id (map_status_to_string s.status)
    (eff_lc_tag ev.ev_effective_lifecycle)
    (match ev.ev_map_branch with Some br -> " branch:" ^ br | None -> "")
    s.title;
  if ev.ev_ready <> [] then
    Printf.bprintf b "ready: %s\n" (String.concat ", " ev.ev_ready);
  if ev.ev_ready_to_promote <> [] then
    Printf.bprintf b "ready_to_promote: %s\n" (String.concat ", " ev.ev_ready_to_promote);
  if ev.ev_landed_in_map <> [] then
    Printf.bprintf b "landed_in_map: %s\n" (String.concat ", " ev.ev_landed_in_map);
  let rows = List.map (fun lq ->
    [ lq.lq_spec.q_track;
      (match lq.lq_spec.q_label with Some l -> l | None -> "-");
      lq.lq_spec.q_slug;
      quest_status_to_string lq.lq_status;
      (if lq.lq_spec.q_manual then "yes" else "-");
      (if lq.lq_spec.q_depends_on = [] then "-" else String.concat "," lq.lq_spec.q_depends_on) ])
    ev.ev_quests in
  Buffer.add_string b (Db.format_table [ "track"; "label"; "quest"; "status"; "manual"; "depends_on" ] rows);
  (match s.shared_context with
   | Some sc when sc.sc_prose <> "" || sc.sc_diagrams <> [] || sc.sc_metadata <> [] ->
       Buffer.add_string b "shared_context:\n";
       if sc.sc_prose <> "" then
         Printf.bprintf b "  prose: %s\n" sc.sc_prose;
       if sc.sc_diagrams <> [] then begin
         Buffer.add_string b "  diagrams:\n";
         List.iter (fun d ->
           Printf.bprintf b "    [%s] %s\n" (diagram_format_to_string d.md_format) d.md_title;
           List.iter (fun l ->
             if l = "" then Buffer.add_char b '\n'
             else Printf.bprintf b "      %s\n" l) d.md_lines)
           sc.sc_diagrams
       end;
       if sc.sc_metadata <> [] then begin
         Buffer.add_string b "  metadata:\n";
         List.iter (fun (k, v) ->
           Printf.bprintf b "    %s: %s\n" k (summarize_metadata_value v))
           sc.sc_metadata
       end
   | _ -> ());
  Buffer.contents b

let render_table_check ?source ?graph_digest ~map_id ck =
  let b = Buffer.create 256 in
  let src_tag = match source with Some s -> " source:" ^ s | None -> "" in
  let dig_tag =
    match graph_digest with
    | Some d ->
        let prefix = if String.length d > 12 then String.sub d 0 12 else d in
        " digest:" ^ prefix
    | None -> "" in
  Printf.bprintf b "map %s check: %s (%d errors, %d warnings)%s%s\n"
    map_id (if ck.ck_ok then "ok" else "FAIL")
    (List.length ck.ck_errors) (List.length ck.ck_warnings)
    src_tag dig_tag;
  let all = ck.ck_errors @ ck.ck_warnings in
  if all <> [] then begin
    let rows = List.map (fun d ->
      [ (match d.d_level with Err -> "error" | Warn -> "warn"); d.d_code; d.d_message ]) all in
    Buffer.add_string b (Db.format_table [ "level"; "code"; "message" ] rows)
  end;
  Buffer.contents b

let render_table_wave wp =
  let b = Buffer.create 256 in
  Printf.bprintf b "map %s wave %d: %s%s%s\n"
    wp.wp_map_id wp.wp_wave
    (if wp.wp_ok then "ready" else "BLOCKED")
    (eff_lc_tag wp.wp_effective_lifecycle)
    (match wp.wp_map_branch with Some br -> " branch:" ^ br | None -> "");
  if not wp.wp_ok then begin
    let rows = List.map (fun d -> [ d.d_code; d.d_message ]) wp.wp_errors in
    Buffer.add_string b (Db.format_table [ "code"; "message" ] rows)
  end else begin
    Printf.bprintf b "members: %s; ready_for_gate: %b\n"
      (String.concat ", " wp.wp_members) wp.wp_ready_for_gate;
    (match wp.wp_merge_in_progress with
     | Some dm ->
         let short_mh =
           if String.length dm.dm_merge_head > 12 then String.sub dm.dm_merge_head 0 12
           else dm.dm_merge_head in
         let files_s =
           if dm.dm_unmerged_files = [] then "(none)"
           else String.concat ", " dm.dm_unmerged_files in
         Printf.bprintf b "merge_in_progress: %s (MERGE_HEAD=%s, unmerged: %s)\n"
           dm.dm_desk short_mh files_s
     | None -> ());
    let rows =
      List.map (fun s -> [ "unrecorded"; "-"; s; "verify and record integration" ]) wp.wp_unrecorded
      @ List.map (fun it -> [ "launchable"; it.wl_track; it.wl_slug; it.wl_desk_cmd ]) wp.wp_launchable
      @ List.map (fun it -> [ "manual_ready"; it.wl_track; it.wl_slug; "(owner-run)" ]) wp.wp_manual_ready
      @ List.map (fun s -> [ "in_flight"; "-"; s; "-" ]) wp.wp_in_flight
      @ List.map (fun s -> [ "needs_framing"; "-"; s; "frame with /quest" ]) wp.wp_needs_framing
      @ List.map (fun s -> [ "waiting_promotion"; "-"; s; "merge into map or bp3 release" ]) wp.wp_waiting_promotion
      @ List.map (fun s -> [ "landed_in_map"; "-"; s; "awaiting bp3 release --map" ]) wp.wp_landed_in_map in
    if rows <> [] then
      Buffer.add_string b (Db.format_table [ "bucket"; "track"; "quest"; "action" ] rows);
    if wp.wp_next_wave_preview <> [] then
      Printf.bprintf b "next_wave_preview: %s\n" (String.concat ", " wp.wp_next_wave_preview)
  end;
  Buffer.contents b
