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

type t = {
  version : int;
  id : string;
  title : string;
  tldr : string;
  context : string;
  refs : string list;
  shared_context : shared_context option;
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

type live_facts = {
  lf_quest_states : (string * quest_status) list;
  lf_external_states : (string * quest_status) list;
  lf_node_counts : (string * node_counts) list;
  lf_has_quest_json : (string * bool) list;
  lf_quest_specs : (string * Quest_spec.t) list;
  lf_repo_lifecycle : Backpack.lifecycle option;
  lf_missing_icebox : (string * string list) list;
  lf_promoted_icebox : (string * string list) list;
  lf_map_branch : string option;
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
  [ "list"; "ls"; "r"; "read"; "diagram"; "check"; "wave" ]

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

let is_runnable = function
  | Active | Ready_to_promote | Proposed | Planned -> true
  | Landed | Landed_in_map | Blocked | Icebox | Canceled -> false

(* ---------- JSON helpers ---------- *)

let assoc_opt k = function
  | `Assoc fs -> List.assoc_opt k fs
  | _ -> None

let non_empty_str = function
  | Some (`String s) ->
      let t = String.trim s in
      if t = "" then None else Some t
  | _ -> None

let dedup xs =
  let rec go seen acc = function
    | [] -> List.rev acc
    | x :: rest ->
        if List.mem x seen then go seen acc rest
        else go (x :: seen) (x :: acc) rest in
  go [] [] xs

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
        | _ ->
            errs :=
              (Printf.sprintf "%s[%d] must be a non-empty string" field idx) :: !errs)
        xs;
      let res = List.rev !out in
      if (not allow_empty) && res = [] then
        errs := (field ^ " must be a non-empty array") :: !errs;
      res
  | Some _ ->
      errs := (field ^ " must be an array of strings") :: !errs;
      []

let parse_opt_string ~field ~errs obj =
  match assoc_opt field obj with
  | None | Some `Null -> None
  | Some (`String s) ->
      let t = String.trim s in
      if t = "" then None else Some t
  | Some _ ->
      errs := (field ^ " must be a string or null") :: !errs;
      None

let parse_opt_bool ~field ~default ~errs obj =
  match assoc_opt field obj with
  | None | Some `Null -> default
  | Some (`Bool b) -> b
  | Some _ ->
      errs := (field ^ " must be a boolean") :: !errs;
      default

(* ---------- parser ---------- *)

let parse_track idx ~errs j =
  let prefix = Printf.sprintf "tracks[%d]" idx in
  match j with
  | `Assoc _ ->
      let tr_id = match non_empty_str (assoc_opt "id" j) with
        | Some s ->
            if not (Store.valid_slug s) then
              errs := (prefix ^ ".id is not a valid slug: " ^ s) :: !errs;
            s
        | None ->
            errs := (prefix ^ ".id must be a non-empty string") :: !errs;
            "" in
      let tr_title = match non_empty_str (assoc_opt "title" j) with
        | Some s -> s
        | None ->
            errs := (prefix ^ ".title must be a non-empty string") :: !errs;
            "" in
      let tr_context =
        match assoc_opt "context" j with
        | None | Some `Null -> ""
        | Some (`String s) -> String.trim s
        | Some _ ->
            errs := (prefix ^ ".context must be a string") :: !errs;
            "" in
      { tr_id; tr_title; tr_context }
  | _ ->
      errs := (prefix ^ " must be an object") :: !errs;
      { tr_id = ""; tr_title = ""; tr_context = "" }

let check_no_braces ~field ~errs globs =
  List.iter (fun g ->
    if String.contains g '{' || String.contains g '}' then
      errs :=
        (Printf.sprintf "%s does not support brace expansion ({a,b}); expand into flat entries: %s"
           field g) :: !errs)
    globs

let parse_quest idx ~errs j =
  let prefix = Printf.sprintf "quests[%d]" idx in
  match j with
  | `Assoc _ ->
      let q_slug = match non_empty_str (assoc_opt "slug" j) with
        | Some s ->
            if not (Store.valid_slug s) then
              errs := (prefix ^ ".slug is not a valid slug: " ^ s) :: !errs
            else if is_reserved_slug s then
              errs := (prefix ^ ".slug uses reserved slug: " ^ s) :: !errs;
            s
        | None ->
            errs := (prefix ^ ".slug must be a non-empty string") :: !errs;
            "" in
      let label_prefix = if q_slug <> "" then "quest " ^ q_slug else prefix in
      let q_label = parse_opt_string ~field:"label" ~errs j in
      let q_track = match non_empty_str (assoc_opt "track" j) with
        | Some s -> s
        | None ->
            errs := (label_prefix ^ ".track must be a non-empty string") :: !errs;
            "" in
      let q_summary = match non_empty_str (assoc_opt "summary" j) with
        | Some s -> s
        | None ->
            errs := (label_prefix ^ ".summary must be a non-empty string") :: !errs;
            "" in
      let q_depends_on = dedup (parse_string_list ~field:"depends_on" ~allow_empty:true ~errs j) in
      if q_slug <> "" && List.mem q_slug q_depends_on then
        errs := (label_prefix ^ " cannot depend on itself") :: !errs;
      let q_owns = dedup (parse_string_list ~field:"owns" ~allow_empty:true ~errs j) in
      check_no_braces ~field:(label_prefix ^ ".owns") ~errs q_owns;
      let q_manual = parse_opt_bool ~field:"manual" ~default:false ~errs j in
      let q_icebox = dedup (parse_string_list ~field:"icebox" ~allow_empty:true ~errs j) in
      let q_trigger = parse_opt_string ~field:"trigger" ~errs j in
      { q_slug; q_label; q_track; q_summary; q_depends_on; q_owns; q_manual; q_icebox; q_trigger }
  | _ ->
      errs := (prefix ^ " must be an object") :: !errs;
      { q_slug = ""; q_label = None; q_track = ""; q_summary = "";
        q_depends_on = []; q_owns = []; q_manual = false; q_icebox = []; q_trigger = None }

let check_allowed_keys ~prefix ~allowed ~errs fs =
  List.iter (fun (k, _) ->
    if not (List.mem k allowed) then
      errs := (Printf.sprintf "%s has unknown field: %s" prefix k) :: !errs)
    fs

let parse_diagram_lines ~field ~errs j =
  match assoc_opt "lines" j with
  | Some (`List xs) when xs <> [] ->
      let out = ref [] in
      let all_strings = ref true in
      List.iteri (fun idx item ->
        match item with
        | `String s -> out := s :: !out
        | _ ->
            all_strings := false;
            errs := (Printf.sprintf "%s[%d] must be a string" field idx) :: !errs)
        xs;
      let lines = List.rev !out in
      if !all_strings && not (List.exists (fun s -> String.trim s <> "") lines) then
        errs := (field ^ " must contain at least one non-whitespace line") :: !errs;
      lines
  | _ ->
      errs := (field ^ " must be a non-empty array of strings") :: !errs;
      []

let parse_map_diagram idx ~errs j =
  let prefix = Printf.sprintf "shared_context.diagrams[%d]" idx in
  match j with
  | `Assoc fs ->
      check_allowed_keys ~prefix ~allowed:[ "title"; "format"; "lines" ] ~errs fs;
      let md_title = match non_empty_str (assoc_opt "title" j) with
        | Some s -> s
        | None ->
            errs := (prefix ^ ".title must be a non-empty string") :: !errs;
            "" in
      let md_format = match non_empty_str (assoc_opt "format" j) with
        | Some s ->
            (match diagram_format_of_string s with
             | Some f -> f
             | None ->
                 errs := (Printf.sprintf "%s.format must be ascii or mermaid, got: %s" prefix s) :: !errs;
                 Diagram_ascii)
        | None ->
            errs := (prefix ^ ".format must be ascii or mermaid") :: !errs;
            Diagram_ascii in
      let md_lines = parse_diagram_lines ~field:(prefix ^ ".lines") ~errs j in
      { md_title; md_format; md_lines }
  | _ ->
      errs := (prefix ^ " must be an object") :: !errs;
      { md_title = ""; md_format = Diagram_ascii; md_lines = [] }

let parse_shared_context ~errs j =
  match assoc_opt "shared_context" j with
  | None | Some `Null -> None
  | Some (`Assoc fs as sc_j) ->
      check_allowed_keys ~prefix:"shared_context"
        ~allowed:[ "prose"; "diagrams"; "metadata" ] ~errs fs;
      let sc_prose = match assoc_opt "prose" sc_j with
        | None | Some `Null -> ""
        | Some (`String s) -> String.trim s
        | Some _ ->
            errs := "shared_context.prose must be a string or null" :: !errs;
            "" in
      let sc_diagrams = match assoc_opt "diagrams" sc_j with
        | None | Some `Null -> []
        | Some (`List xs) ->
            List.mapi (fun i item -> parse_map_diagram i ~errs item) xs
        | Some _ ->
            errs := "shared_context.diagrams must be an array" :: !errs;
            [] in
      let sc_metadata = match assoc_opt "metadata" sc_j with
        | None | Some `Null -> []
        | Some (`Assoc mfs) -> mfs
        | Some _ ->
            errs := "shared_context.metadata must be an object or null" :: !errs;
            [] in
      Some { sc_prose; sc_diagrams; sc_metadata }
  | Some _ ->
      errs := "shared_context must be an object or null" :: !errs;
      None

let parse_json j =
  match j with
  | `Assoc _ ->
      let errs = ref [] in
      let version = match assoc_opt "version" j with
        | Some (`Int 1) -> 1
        | Some (`Int n) ->
            errs := (Printf.sprintf "unsupported map version %d (expected 1)" n) :: !errs;
            n
        | _ ->
            errs := "version must be integer 1" :: !errs;
            0 in
      let id = match non_empty_str (assoc_opt "id" j) with
        | Some s ->
            if not (Store.valid_slug s) then
              errs := ("id is not a valid slug: " ^ s) :: !errs
            else if is_reserved_slug s then
              errs := ("id uses reserved slug: " ^ s) :: !errs;
            s
        | None ->
            errs := "id must be a non-empty string" :: !errs;
            "" in
      let title = match non_empty_str (assoc_opt "title" j) with
        | Some s -> s
        | None ->
            errs := "title must be a non-empty string" :: !errs;
            "" in
      let tldr = match non_empty_str (assoc_opt "tldr" j) with
        | Some s -> s
        | None ->
            errs := "tldr must be a non-empty string" :: !errs;
            "" in
      let context = match non_empty_str (assoc_opt "context" j) with
        | Some s -> s
        | None ->
            errs := "context must be a non-empty string" :: !errs;
            "" in
      let refs = dedup (parse_string_list ~field:"refs" ~allow_empty:true ~errs j) in
      let shared_context = parse_shared_context ~errs j in
      let status = match non_empty_str (assoc_opt "status" j) with
        | Some s ->
            (match map_status_of_string s with
             | Some st -> st
             | None ->
                 errs := ("status must be proposed, active, landed, or canceled, got: " ^ s) :: !errs;
                 Map_active)
        | None ->
            errs := "status must be proposed, active, landed, or canceled" :: !errs;
            Map_active in
      let lifecycle = match assoc_opt "lifecycle" j with
        | None | Some `Null -> None
        | Some (`String s) ->
            (match Backpack.lifecycle_of_string (String.trim s) with
             | Some lc -> Some lc
             | None ->
                 errs := ("invalid lifecycle: " ^ s ^ " (expected alpha|beta|prod)") :: !errs;
                 None)
        | Some _ ->
            errs := "lifecycle must be a string (alpha|beta|prod)" :: !errs;
            None in
      let overlap_files = dedup (parse_string_list ~field:"overlap_files" ~allow_empty:true ~errs j) in
      check_no_braces ~field:"overlap_files" ~errs overlap_files;
      let tracks = match assoc_opt "tracks" j with
        | Some (`List xs) when xs <> [] ->
            List.mapi (fun i item -> parse_track i ~errs item) xs
        | Some (`List []) ->
            errs := "tracks must be a non-empty array" :: !errs;
            []
        | _ ->
            errs := "tracks must be a non-empty array" :: !errs;
            [] in
      let seen_tr = Hashtbl.create 16 in
      List.iter (fun tr ->
        if tr.tr_id <> "" then begin
          if Hashtbl.mem seen_tr tr.tr_id then
            errs := ("duplicate track id: " ^ tr.tr_id) :: !errs
          else Hashtbl.add seen_tr tr.tr_id ()
        end) tracks;
      let quests = match assoc_opt "quests" j with
        | Some (`List xs) ->
            List.mapi (fun i item -> parse_quest i ~errs item) xs
        | _ ->
            errs := "quests must be an array" :: !errs;
            [] in
      let seen_q = Hashtbl.create 32 in
      List.iter (fun q ->
        if q.q_slug <> "" then begin
          if Hashtbl.mem seen_q q.q_slug then
            errs := ("duplicate quest slug: " ^ q.q_slug) :: !errs
          else Hashtbl.add seen_q q.q_slug ()
        end) quests;
      if !errs <> [] then Error (List.rev !errs)
      else Ok { version; id; title; tldr; context; refs; shared_context; status; lifecycle; overlap_files; tracks; quests }
  | _ -> Error [ "map.json root must be a JSON object" ]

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

let evaluate spec facts =
  let map_eff_lc =
    match spec.lifecycle with
    | Some lc -> Some (lc, Quest_spec.Map_src)
    | None ->
        (match facts.lf_repo_lifecycle with
         | Some lc -> Some (lc, Quest_spec.Repo_src)
         | None -> None) in
  let live_quests =
    List.map (fun q ->
      let st = match List.assoc_opt q.q_slug facts.lf_quest_states with
        | Some s -> s
        | None -> default_status_of_spec q in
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
      spec.quests in
  let status_of slug =
    match List.find_opt (fun lq -> lq.lq_spec.q_slug = slug) live_quests with
    | Some lq -> Some lq.lq_status
    | None -> List.assoc_opt slug facts.lf_external_states in
  let satisfied0 =
    List.filter_map (fun lq ->
      if is_dep_satisfied lq.lq_status then Some lq.lq_spec.q_slug else None) live_quests
    @ List.filter_map (fun (slug, st) ->
        if is_dep_satisfied st then Some slug else None) facts.lf_external_states in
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
    ev_spec = spec;
    ev_map_branch = facts.lf_map_branch;
    ev_effective_lifecycle = map_eff_lc;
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

(* ---------- check ---------- *)

let check spec facts =
  let ev = evaluate spec facts in
  let errs = ref [] in
  let warns = ref [] in
  let add_err code msg f =
    errs := { d_level = Err; d_code = code; d_message = msg; d_facts = f } :: !errs in
  let add_warn code msg f =
    warns := { d_level = Warn; d_code = code; d_message = msg; d_facts = f } :: !warns in
  let track_ids = List.map (fun tr -> tr.tr_id) spec.tracks in
  let quest_map = List.map (fun lq -> (lq.lq_spec.q_slug, lq)) ev.ev_quests in
  List.iter (fun q ->
    if not (List.mem q.q_track track_ids) then
      add_err "E_UNKNOWN_TRACK"
        (Printf.sprintf "quest %s references unknown track %s" q.q_slug q.q_track)
        [ ("quest", `String q.q_slug); ("track", `String q.q_track) ])
    spec.quests;
  List.iter (fun lq ->
    let q = lq.lq_spec in
    List.iter (fun dep ->
      match List.assoc_opt dep quest_map with
      | Some dep_lq ->
          if lq.lq_status <> Canceled && dep_lq.lq_status = Canceled then
            add_warn "W_DEPENDENCY_CANCELED"
              (Printf.sprintf "quest %s depends on canceled quest %s" q.q_slug dep)
              [ ("quest", `String q.q_slug); ("dependency", `String dep) ]
      | None ->
          (match List.assoc_opt dep facts.lf_external_states with
           | Some Canceled when lq.lq_status <> Canceled ->
               add_warn "W_DEPENDENCY_CANCELED"
                 (Printf.sprintf "quest %s depends on canceled external quest %s" q.q_slug dep)
                 [ ("quest", `String q.q_slug); ("dependency", `String dep) ]
           | Some _ -> ()
           | None ->
               add_err "E_UNKNOWN_DEP"
                 (Printf.sprintf "quest %s depends on unknown quest %s" q.q_slug dep)
                 [ ("quest", `String q.q_slug); ("dependency", `String dep) ]))
      q.q_depends_on)
    ev.ev_quests;
  (match find_cycle spec with
   | Some cyc ->
       add_err "E_CYCLE"
         ("dependency cycle: " ^ String.concat " -> " cyc)
         [ ("cycle", `List (List.map (fun s -> `String s) cyc)) ]
   | None -> ());
  List.iter (fun lq ->
    let q = lq.lq_spec in
    if lq.lq_status = Icebox then begin
      let missing = match List.assoc_opt q.q_slug facts.lf_missing_icebox with
        | Some ms -> ms | None -> [] in
      List.iter (fun p ->
        add_err "E_MISSING_ICEBOX"
          (Printf.sprintf "icebox quest %s references missing file %s" q.q_slug p)
          [ ("quest", `String q.q_slug); ("path", `String p) ])
        missing
    end;
    if q.q_icebox <> [] then begin
      let promoted_files = match List.assoc_opt q.q_slug facts.lf_promoted_icebox with
        | Some ps -> ps | None -> [] in
      if lq.lq_status <> Icebox || promoted_files <> [] then
        add_warn "W_ICEBOX_PROMOTED"
          (Printf.sprintf "quest %s still lists icebox path(s) after promotion/framing" q.q_slug)
          [ ("quest", `String q.q_slug);
            ("status", `String (quest_status_to_string lq.lq_status));
            ("icebox", `List (List.map (fun p -> `String p) q.q_icebox)) ]
    end)
    ev.ev_quests;
  let overlap_files = spec.overlap_files in
  List.iteri (fun idx wave ->
    let wave_num = idx + 1 in
    if List.length wave >= 2 then begin
      List.iter (fun slug ->
        match List.assoc_opt slug quest_map with
        | Some lq when lq.lq_spec.q_owns = [] ->
            add_warn "W_EMPTY_OWNS"
              (Printf.sprintf "wave %d parallel quest %s has empty owns[]" wave_num slug)
              [ ("wave", `Int wave_num); ("quest", `String slug) ]
        | _ -> ())
        wave;
      let rec check_pairs = function
        | [] -> ()
        | a :: rest ->
            List.iter (fun b ->
              match List.assoc_opt a quest_map, List.assoc_opt b quest_map with
              | Some lqa, Some lqb ->
                  let (qa, qb) = if a <= b then (lqa.lq_spec, lqb.lq_spec) else (lqb.lq_spec, lqa.lq_spec) in
                  let seen_pair = Hashtbl.create 8 in
                  List.iter (fun ga ->
                    if not (is_overlap_file ~overlap_files ga) then
                      List.iter (fun gb ->
                        if not (is_overlap_file ~overlap_files gb) && globs_overlap ga gb then begin
                          let key = (qa.q_slug, qb.q_slug, ga, gb) in
                          if not (Hashtbl.mem seen_pair key) then begin
                            Hashtbl.add seen_pair key ();
                            add_err "E_OWNS_OVERLAP"
                              (Printf.sprintf "wave %d owns overlap between %s (%s) and %s (%s)"
                                 wave_num qa.q_slug ga qb.q_slug gb)
                              [ ("wave", `Int wave_num);
                                ("quest_a", `String qa.q_slug);
                                ("quest_b", `String qb.q_slug);
                                ("glob_a", `String ga);
                                ("glob_b", `String gb) ]
                          end
                        end)
                        qb.q_owns)
                    qa.q_owns
              | _ -> ())
              rest;
            check_pairs rest in
      check_pairs wave
    end)
    ev.ev_waves;
  List.iter (fun lq ->
    let q = lq.lq_spec in
    if is_runnable lq.lq_status then begin
      match List.assoc_opt q.q_slug facts.lf_quest_specs with
      | Some qspec ->
          (match Quest_spec.validate_for_lifecycle
                   ~effective_lifecycle:(Option.map fst lq.lq_effective_lifecycle) qspec with
           | Ok () -> ()
           | Error `Missing_lifecycle ->
               add_err Names.e_lifecycle_missing
                 (Printf.sprintf "quest %s has no explicit lifecycle in quest.json, map.json, or %s"
                    q.q_slug Layout.manifest_file)
                 [ ("quest", `String q.q_slug) ]
           | Error (`Invalid es) ->
               add_err Names.e_invalid_spec
                 (Printf.sprintf "quest %s failed lifecycle validation: %s"
                    q.q_slug (String.concat "; " es))
                 [ ("quest", `String q.q_slug);
                   ("errors", `List (List.map (fun s -> `String s) es)) ])
      | None -> ()
    end)
    ev.ev_quests;
  let errors = List.rev !errs in
  let warnings = List.rev !warns in
  { ck_ok = (errors = []); ck_errors = errors; ck_warnings = warnings; ck_waves = ev.ev_waves }

(* ---------- Wave 1 launch planner ---------- *)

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
      wp_wave = 1;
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
    let w1 = match ev.ev_waves with w :: _ -> w | [] -> [] in
    let w2 = match ev.ev_waves with _ :: w :: _ -> w | [] -> [] | [_] -> [] in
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
        | Some lq when lq.lq_status = Proposed && not lq.lq_spec.q_manual -> Some (mk_item lq)
        | _ -> None)
        w1 in
    let manual_ready =
      List.filter_map (fun s ->
        match List.assoc_opt s by_slug with
        | Some lq when lq.lq_status = Proposed && lq.lq_spec.q_manual -> Some (mk_item lq)
        | _ -> None)
        w1 in
    let satisfied_set =
      List.filter_map (fun lq ->
        if is_dep_satisfied lq.lq_status then Some lq.lq_spec.q_slug else None) ev.ev_quests
      @ List.filter_map (fun (slug, st) ->
          if is_dep_satisfied st then Some slug else None) facts.lf_external_states in
    let w1_blocked =
      List.filter_map (fun lq ->
        if lq.lq_status = Blocked
           && List.for_all (fun d -> List.mem d satisfied_set) lq.lq_spec.q_depends_on
        then Some lq.lq_spec.q_slug
        else None)
        ev.ev_quests in
    let w1_in_flight =
      List.sort_uniq String.compare
        (w1_blocked @
         List.filter (fun s ->
           match List.assoc_opt s by_slug with
           | Some lq -> (match lq.lq_status with Active | Blocked | Ready_to_promote -> true | _ -> false)
           | None -> false)
           w1) in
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
      wp_wave = 1;
      wp_launchable = launchable;
      wp_manual_ready = manual_ready;
      wp_in_flight = w1_in_flight;
      wp_needs_framing = needs_framing;
      wp_waiting_promotion = ev.ev_ready_to_promote;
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

let rollup_json ~path ev (ck : check_result) =
  let s = ev.ev_spec in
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
      ("status", `String (map_status_to_string s.status));
      ("lifecycle", opt_str_json (Option.map Backpack.lifecycle_to_string s.lifecycle));
      ("path", `String path);
      ("map_branch", opt_str_json ev.ev_map_branch);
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

let check_json ~map_id ck =
  `Assoc [
    ("ok", `Bool ck.ck_ok);
    ("map", `String map_id);
    ("errors", `List (List.map diag_json ck.ck_errors));
    ("warnings", `List (List.map diag_json ck.ck_warnings));
    ("waves", `List (List.map (fun w -> `List (List.map (fun x -> `String x) w)) ck.ck_waves));
  ]

let wave_item_json it =
  `Assoc ([
    ("slug", `String it.wl_slug);
    ("label", opt_str_json it.wl_label);
    ("track", `String it.wl_track);
    ("owns", `List (List.map (fun g -> `String g) it.wl_owns));
    ("has_quest_json", `Bool it.wl_has_quest_json);
    ("desk_cmd", `String it.wl_desk_cmd);
  ] @ eff_lc_fields it.wl_effective_lifecycle)

let wave_plan_json wp =
  `Assoc ([
    ("ok", `Bool wp.wp_ok);
    ("map", `String wp.wp_map_id);
    ("map_branch", opt_str_json wp.wp_map_branch);
    ("wave", `Int wp.wp_wave);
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

let format_rows headers rows =
  let pad w s =
    let n = String.length s in
    if n >= w then s else s ^ String.make (w - n) ' ' in
  let widths = List.mapi (fun i h ->
    List.fold_left (fun w row ->
      match List.nth_opt row i with Some c -> max w (String.length c) | None -> w)
      (String.length h) rows) headers in
  let last = List.length headers - 1 in
  let fmt_line cells =
    String.concat "  " (List.mapi (fun i c ->
      if i = last then c
      else match List.nth_opt widths i with Some w -> pad w c | None -> c) cells) in
  String.concat "\n" (fmt_line headers :: List.map fmt_line rows) ^ "\n"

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
  Buffer.add_string b (format_rows [ "track"; "label"; "quest"; "status"; "manual"; "depends_on" ] rows);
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

let render_table_check ~map_id ck =
  let b = Buffer.create 256 in
  Printf.bprintf b "map %s check: %s (%d errors, %d warnings)\n"
    map_id (if ck.ck_ok then "ok" else "FAIL")
    (List.length ck.ck_errors) (List.length ck.ck_warnings);
  let all = ck.ck_errors @ ck.ck_warnings in
  if all <> [] then begin
    let rows = List.map (fun d ->
      [ (match d.d_level with Err -> "error" | Warn -> "warn"); d.d_code; d.d_message ]) all in
    Buffer.add_string b (format_rows [ "level"; "code"; "message" ] rows)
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
    Buffer.add_string b (format_rows [ "code"; "message" ] rows)
  end else begin
    let rows =
      List.map (fun it -> [ "launchable"; it.wl_track; it.wl_slug; it.wl_desk_cmd ]) wp.wp_launchable
      @ List.map (fun it -> [ "manual_ready"; it.wl_track; it.wl_slug; "(owner-run)" ]) wp.wp_manual_ready
      @ List.map (fun s -> [ "in_flight"; "-"; s; "-" ]) wp.wp_in_flight
      @ List.map (fun s -> [ "needs_framing"; "-"; s; "frame with /quest" ]) wp.wp_needs_framing
      @ List.map (fun s -> [ "waiting_promotion"; "-"; s; "merge into map or bp3 release" ]) wp.wp_waiting_promotion
      @ List.map (fun s -> [ "landed_in_map"; "-"; s; "awaiting bp3 release --map" ]) wp.wp_landed_in_map in
    if rows <> [] then
      Buffer.add_string b (format_rows [ "bucket"; "track"; "quest"; "action" ] rows);
    if wp.wp_next_wave_preview <> [] then
      Printf.bprintf b "next_wave_preview: %s\n" (String.concat ", " wp.wp_next_wave_preview)
  end;
  Buffer.contents b
