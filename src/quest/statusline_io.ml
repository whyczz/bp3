(* statusline_io — strictly read-only, zero-fork snapshot collector and CLI door
   for `bp3 harness statusline [--format ansi|json] [--cwd <dir>] [--no-color]`.
   Uses Git_discover, direct filesystem reads, and Db.with_db_readonly (never
   creates bp3.sqlite, never spawns git/bp3/jq/stty/date subprocesses). *)

let help_statusline =
  "bp3 harness statusline - zero-fork live statusline & Pi FSM snapshot (read-only):\n\
   \  bp3 harness statusline [--format ansi|json] [--cwd <dir>] [--no-color]\n\
   \  Default format: ansi (reads optional agy JSON payload on stdin; fail-open exit 0).\n\
   \  --format json emits { ok, repo_root, repo_name, has_backpack, desks, quest, map, red_ink }.\n"

(* ---------- bounded non-blocking stdin read ---------- *)

let read_stdin_bounded ?(timeout_s = 1.5) ?(max_bytes = 65536) () =
  let is_tty =
    try Unix.isatty Unix.stdin
    with Unix.Unix_error _ -> true in
  if is_tty then ""
  else
    let deadline = Unix.gettimeofday () +. timeout_s in
    let buf = Buffer.create 1024 in
    let chunk = Bytes.create 4096 in
    let rec loop () =
      if Buffer.length buf >= max_bytes then Buffer.contents buf
      else
        let rem = deadline -. Unix.gettimeofday () in
        if rem <= 0.0 then Buffer.contents buf
        else
          let ready =
            try
              let (r, _, _) = Unix.select [ Unix.stdin ] [] [] rem in
              r <> []
            with Unix.Unix_error (Unix.EINTR, _, _) -> false
               | Unix.Unix_error _ -> false in
          if not ready then Buffer.contents buf
          else
            match Unix.read Unix.stdin chunk 0 (min 4096 (max_bytes - Buffer.length buf)) with
            | 0 -> Buffer.contents buf
            | n ->
                Buffer.add_subbytes buf chunk 0 n;
                loop ()
            | exception Unix.Unix_error (Unix.EINTR, _, _) -> loop ()
            | exception Unix.Unix_error _ -> Buffer.contents buf in
    loop ()

(* ---------- filesystem helpers (zero forks, explicit exceptions) ---------- *)

let read_file_opt path =
  try
    let ic = open_in_bin path in
    Fun.protect ~finally:(fun () -> close_in ic) (fun () ->
      let len = in_channel_length ic in
      Some (really_input_string ic len))
  with Sys_error _ | Unix.Unix_error _ -> None

let is_dir path =
  try Sys.file_exists path && Sys.is_directory path
  with Sys_error _ -> false

let is_file path =
  try Sys.file_exists path && not (Sys.is_directory path)
  with Sys_error _ -> false

let realpath_or p =
  try Unix.realpath p
  with Unix.Unix_error _ -> p

let decode_json_opt dec txt =
  match Yojson.Safe.from_string txt with
  | exception Yojson.Json_error _ -> None
  | j -> (match dec j with Ok v -> Some v | Error _ -> None)

let read_project_name ~root ~common_dir =
  let repo_dec =
    Json_decode.(object_ ~scope:"backpack.json" (field "repo" (non_empty_string ~field:"repo"))) in
  let from_backpack =
    Option.bind (read_file_opt (Filename.concat root Layout.manifest_file)) (decode_json_opt repo_dec) in
  match from_backpack with
  | Some name -> name
  | None ->
      if Filename.basename common_dir = ".git" then
        let parent = Filename.dirname common_dir in
        if parent <> "" && parent <> "/" then Filename.basename parent
        else Filename.basename root
      else Filename.basename root

let json_root_status path =
  let st_dec =
    Json_decode.(object_ ~scope:"book" (field "status" (non_empty_string ~field:"status"))) in
  Option.bind (read_file_opt path) (decode_json_opt st_dec)

let quest_root_status ~root slug =
  json_root_status (Filename.concat root (Filename.concat Layout.quests_root (Filename.concat slug Layout.quest_json_file)))

let scan_active_quests ~root =
  let qdir = Filename.concat root Layout.quests_root in
  if not (is_dir qdir) then (0, None)
  else
    let entries =
      try Array.to_list (Sys.readdir qdir) |> List.sort String.compare
      with Sys_error _ -> [] in
    List.fold_left (fun (cnt, last) slug ->
      let qj = Filename.concat qdir (Filename.concat slug Layout.quest_json_file) in
      match json_root_status qj with
      | Some "active" -> (cnt + 1, Some slug)
      | _ -> (cnt, last)) (0, None) entries

let find_local_red_ink ~root =
  let scan_dir ~kind ~base ~files =
    if not (is_dir base) then None
    else
      let entries =
        try Array.to_list (Sys.readdir base) |> List.sort String.compare
        with Sys_error _ -> [] in
      List.fold_left (fun acc slug ->
        let d = Filename.concat base slug in
        if List.exists (fun f -> is_file (Filename.concat d f)) files then Some (kind, slug)
        else acc) None entries in
  match scan_dir ~kind:"quest" ~base:(Filename.concat root Layout.quests_root)
          ~files:[ "quest.red-ink.json"; "quest.2b-reviewed.json" ] with
  | Some _ as hit -> hit
  | None ->
      scan_dir ~kind:"map" ~base:(Filename.concat root Layout.maps_dir)
        ~files:[ "map.red-ink.json"; "map.2b-reviewed.json" ]

let verify_red_ink_copy ~root ~desk ~red_ink_path =
  match red_ink_path with
  | None -> false
  | Some rp ->
      if not (Statusline.safe_rel_path rp) then false
      else
        match desk with
        | Some d when d <> "" ->
            if Filename.is_relative d || not (is_dir d) then false
            else is_file (Filename.concat d rp)
        | _ -> is_file (Filename.concat root rp)

(* ---------- read-only SQLite queries (never creates bp3.sqlite) ---------- *)

let with_readonly_repo ~common_dir ~root f =
  let main_root =
    if Filename.basename common_dir = ".git" then realpath_or (Filename.dirname common_dir)
    else realpath_or root in
  try
    match Db.with_db_readonly (fun db ->
      match Repo_store.resolve_repo_id_for_read_in db main_root with
      | None -> None
      | Some repo_id -> Some (f db repo_id)) with
    | Some (Some v) -> Some v
    | _ -> None
  with Db.Error _ | Sqlite3.Error _ | Sys_error _ | Unix.Unix_error _ -> None

let parse_str_list_json raw =
  match Yojson.Safe.from_string raw with
  | exception Yojson.Json_error _ -> []
  | `List xs ->
      List.filter_map (function `String s -> Some s | _ -> None) xs
  | _ -> []

type quest_rollup_data = {
  qrd_summary : Statusline.quest_summary;
  qrd_json : Yojson.Safe.t;
}

let read_quest_rollup_in db ~repo_id ~parent_map quest_slug =
  let qrows =
    Db.query_rows db
      "SELECT status, goal_type, created_at FROM quests WHERE repo_id = ? AND slug = ?;"
      [ Sqlite3.Data.INT (Int64.of_int repo_id); Sqlite3.Data.TEXT quest_slug ] in
  match qrows with
  | [] -> None
  | qrow :: _ ->
      let q_status = Db.data_to_str qrow.(0) in
      let q_created_at = Db.data_to_str qrow.(2) in
      let created_epoch =
        Util.parse_iso_int ~allow_date:false ~allow_offset:true ~end_of_day:false q_created_at in
      let nrows =
        Db.query_rows db
          "SELECT node, kind, depends_on_json, state, cycle FROM nodes \
           WHERE repo_id = ? AND quest = ? ORDER BY node ASC;"
          [ Sqlite3.Data.INT (Int64.of_int repo_id); Sqlite3.Data.TEXT quest_slug ] in
      let nodes =
        List.map (fun r ->
          let name = Db.data_to_str r.(0) in
          let kind_s = Db.data_to_str r.(1) in
          let deps = parse_str_list_json (Db.data_to_str r.(2)) in
          let state = Db.data_to_str r.(3) in
          let cycle = Db.data_to_int r.(4) in
          (name, kind_s, deps, state, cycle)) nrows in
      let state_of n =
        match List.find_opt (fun (nm, _, _, _, _) -> nm = n) nodes with
        | Some (_, _, _, st, _) -> st
        | None -> "todo" in
      let ready =
        List.filter_map (fun (nm, _, deps, st, _) ->
          if st = "todo"
             && List.for_all (fun d -> let ds = state_of d in ds = "landed" || ds = "deleted") deps
          then Some nm else None) nodes in
      let total = List.length nodes in
      let landed = List.length (List.filter (fun (_, _, _, st, _) -> st = "landed") nodes) in
      let q_state =
        if q_status = "canceled" then "deleted"
        else if q_status = "landed" then "landed"
        else if nodes <> [] && List.for_all (fun (_, _, _, st, _) -> st = "deleted") nodes then "deleted"
        else "active" in
      let focus =
        let first_with st =
          List.find_map (fun (nm, _, _, s, cyc) ->
            if s = st then Some Statusline.{ nf_node = nm; nf_state = s; nf_cycle = cyc }
            else None) nodes in
        match first_with "handed_off" with
        | Some _ as f -> f
        | None ->
            (match first_with "blocked" with
             | Some _ as f -> f
             | None ->
                 (match ready with
                  | r0 :: _ ->
                      List.find_map (fun (nm, _, _, s, cyc) ->
                        if nm = r0 then Some Statusline.{ nf_node = nm; nf_state = s; nf_cycle = cyc }
                        else None) nodes
                  | [] -> None)) in
      let nodes_json =
        List.map (fun (nm, kind_s, _, st, cyc) ->
          let nk = Option.value (Store.node_kind_of_string kind_s) ~default:Store.Code in
          let legal = Store.legal_edges_for nk st in
          `Assoc [
            ("node", `String nm);
            ("state", `String st);
            ("kind", `String kind_s);
            ("cycle", `Int cyc);
            ("legal_edges", `List (List.map (fun e -> `String e) legal));
          ]) nodes in
      let rollup_s =
        if q_state = "deleted" then "deleted"
        else if nodes <> [] && List.for_all (fun (_, _, _, st, _) -> st = "landed" || st = "deleted") nodes then "landed"
        else if List.exists (fun (_, _, _, st, _) -> st = "blocked") nodes then "blocked"
        else "active" in
      let qrd_json =
        `Assoc [
          ("ok", `Bool true);
          ("quest", `String quest_slug);
          ("state", `String q_state);
          ("rollup", `String rollup_s);
          ("ready", `List (List.map (fun s -> `String s) ready));
          ("nodes", `List nodes_json);
        ] in
      Some {
        qrd_summary = {
          qs_slug = quest_slug;
          qs_state = q_state;
          qs_total = total;
          qs_landed = landed;
          qs_focus = focus;
          qs_created_epoch = created_epoch;
          qs_parent_map = parent_map;
        };
        qrd_json;
      }

type desk_row = {
  dr_run_id : string;
  dr_kind : string;
  dr_quest : string;
  dr_node : string;
  dr_path : string;
  dr_ref : string;
  dr_detached : bool;
}

let desk_row_is_draft d =
  String.starts_with ~prefix:"draft-" d.dr_run_id
  || String.starts_with ~prefix:"draft/" d.dr_ref
  || d.dr_node = "(draft)"

let desk_row_to_json d =
  `Assoc [
    ("run_id", `String d.dr_run_id);
    ("kind", `String d.dr_kind);
    ("quest", `String d.dr_quest);
    ("node", `String d.dr_node);
    ("path", `String d.dr_path);
    ("ref", `String d.dr_ref);
    ("detached", `Bool d.dr_detached);
  ]

let read_desks_in db ~repo_id =
  let rows =
    Db.query_rows db
      "SELECT run_id, kind, quest, node, path, ref_name, detached FROM desks \
       WHERE repo_id = ? ORDER BY created_ts ASC, run_id ASC;"
      [ Sqlite3.Data.INT (Int64.of_int repo_id) ] in
  List.map (fun r ->
    {
      dr_run_id = Db.data_to_str r.(0);
      dr_kind = Db.data_to_str r.(1);
      dr_quest = Db.data_to_str r.(2);
      dr_node = Db.data_to_str r.(3);
      dr_path = Db.data_to_str r.(4);
      dr_ref = Db.data_to_str r.(5);
      dr_detached = Db.data_to_int r.(6) <> 0;
    }) rows

type red_ink_live = {
  ril_kind : string;
  ril_slug : string;
  ril_slice : string;
  ril_turns : int;
  ril_breaker : string;
  ril_json : Yojson.Safe.t;
}

let eval_red_ink_breaker ~turns ~pivots ~oscillations =
  if turns >= 8 || pivots >= 2 || oscillations >= 2 then "pause_and_reflect"
  else if turns >= 5 then "warn"
  else "clear"

let tick_is_pivot payload_s =
  let dec =
    let open Json_decode in
    object_ ~scope:"tick"
      (let+ b = opt_field_default "is_pivot" false (bool ~field:"is_pivot")
       and+ note = opt_field "pivot_note" (non_empty_string ~field:"pivot_note")
       and+ piv = opt_field "pivot" (non_empty_string ~field:"pivot") in
       b || note <> None || piv <> None) in
  match decode_json_opt dec payload_s with
  | Some v -> v
  | None ->
      (* Fallback when individual optional fields have non-string/null shapes *)
      (match Yojson.Safe.from_string payload_s with
       | exception Yojson.Json_error _ -> false
       | j ->
           (match Json_decode.assoc_opt "is_pivot" j with
            | Some (`Bool true) -> true
            | _ -> false))

let fold_red_ink_session ~target_kind ~target_slug rows =
  let rec loop slice turns pivots oscillations breaker finished canceled = function
    | [] ->
        if finished || canceled then None
        else
          let json =
            `Assoc [
              ("ok", `Bool true);
              ("target_kind", `String target_kind);
              ("target_slug", `String target_slug);
              ("current_slice", `String slice);
              ("turns_in_slice", `Int turns);
              ("breaker_state", `String breaker);
              ("finished", `Bool false);
              ("canceled", `Bool false);
            ] in
          Some {
            ril_kind = target_kind;
            ril_slug = target_slug;
            ril_slice = slice;
            ril_turns = turns;
            ril_breaker = breaker;
            ril_json = json;
          }
    | (kind, ev_slice, payload_s) :: rest ->
        (match kind with
         | "start" -> loop ev_slice 0 0 0 "clear" false false rest
         | "tick" ->
             let turns' = turns + 1 in
             let pivots' = if tick_is_pivot payload_s then pivots + 1 else pivots in
             let breaker' = eval_red_ink_breaker ~turns:turns' ~pivots:pivots' ~oscillations in
             loop slice turns' pivots' oscillations breaker' false false rest
         | "advance" ->
             loop ev_slice 0 0 oscillations "clear" false false rest
         | "back" ->
             let oscillations' = oscillations + 1 in
             let breaker' = eval_red_ink_breaker ~turns:0 ~pivots:0 ~oscillations:oscillations' in
             loop ev_slice 0 0 oscillations' breaker' false false rest
         | "resume" ->
             loop slice 0 0 0 "clear" false false rest
         | "finish" -> loop "settled" turns pivots oscillations breaker true false rest
         | "cancel" -> loop slice turns pivots oscillations breaker false true rest
         | _ -> loop slice turns pivots oscillations breaker finished canceled rest) in
  loop "shape" 0 0 0 "clear" false false rows

let group_red_ink_rows rows =
  let add_group groups k ev =
    let rec update = function
      | [] -> [ (k, [ ev ]) ]
      | (k', evs) :: rest when k' = k -> (k', ev :: evs) :: rest
      | hd :: rest -> hd :: update rest in
    update groups in
  List.fold_left (fun acc r ->
    let k = (Db.data_to_str r.(0), Db.data_to_str r.(1)) in
    let ev = (Db.data_to_str r.(2), Db.data_to_str r.(3), Db.data_to_str r.(4)) in
    add_group acc k ev) [] rows
  |> List.map (fun (k, evs) -> (k, List.rev evs))

let read_red_ink_in db ~repo_id ?target_slug () =
  let rows =
    match target_slug with
    | Some slug ->
        Db.query_rows db
          "SELECT target_kind, target_slug, kind, slice, payload_json FROM red_ink_events \
           WHERE repo_id = ? AND target_slug = ? ORDER BY seq ASC;"
          [ Sqlite3.Data.INT (Int64.of_int repo_id); Sqlite3.Data.TEXT slug ]
    | None ->
        Db.query_rows db
          "SELECT target_kind, target_slug, kind, slice, payload_json FROM red_ink_events \
           WHERE repo_id = ? ORDER BY id ASC;"
          [ Sqlite3.Data.INT (Int64.of_int repo_id) ] in
  let open_sessions =
    group_red_ink_rows rows
    |> List.filter_map (fun ((tk, ts), evs) ->
         fold_red_ink_session ~target_kind:tk ~target_slug:ts evs) in
  match target_slug, open_sessions with
  | Some _, s :: _ -> Some s
  | None, [ s ] -> Some s
  | _, _ -> None

(* Zero-fork map evaluation from map.json + SQLite (quests, nodes, maps, map_events) + Git_discover *)
type map_eval_result = {
  mer_summary : Statusline.map_summary;
  mer_wave : int;
  mer_json : Yojson.Safe.t;
}

type map_doc = {
  md_status : string;
  md_quests : (string * string list * bool) list;
}

let map_quest_decoder _idx j =
  let open Json_decode in
  object_ ~scope:"map.quest"
    (let+ slug = req_non_empty_string "slug"
     and+ deps = opt_field_default "depends_on" [] (string_list ~field:"depends_on" ~allow_empty:true)
     and+ ib = opt_field_default "icebox" [] (string_list ~field:"icebox" ~allow_empty:true) in
     (slug, deps, ib <> [])) j

let map_doc_decoder : map_doc Json_decode.t =
  let open Json_decode in
  object_ ~scope:"map.json"
    (let+ md_status = opt_field_default "status" "proposed" (non_empty_string ~field:"status")
     and+ md_quests = opt_field_default "quests" [] (list_items ~field:"quests" map_quest_decoder) in
     { md_status; md_quests })

let read_map_eval_in db_opt ~repo_id_opt ~root ~git_info slug =
  let mpath = Filename.concat root (Filename.concat Layout.maps_dir (Filename.concat slug "map.json")) in
  match Option.bind (read_file_opt mpath) (decode_json_opt map_doc_decoder) with
  | None -> None
  | Some doc ->
      let disk_status = doc.md_status in
      let (db_status_opt, db_wave, db_branch_opt) =
        match db_opt, repo_id_opt with
        | Some db, Some rid ->
            (match Db.query_rows db
               "SELECT status, current_wave, map_branch FROM maps WHERE repo_id = ? AND slug = ?;"
               [ Sqlite3.Data.INT (Int64.of_int rid); Sqlite3.Data.TEXT slug ] with
             | r :: _ ->
                 let mb = String.trim (Db.data_to_str r.(2)) in
                 (Some (Db.data_to_str r.(0)), max 1 (Db.data_to_int r.(1)), if mb = "" then None else Some mb)
             | [] -> (None, 1, None))
        | _ -> (None, 1, None) in
      let eff_status =
        if disk_status = "landed" || disk_status = "canceled" then disk_status
        else Option.value db_status_opt ~default:disk_status in
      let map_ref =
        match db_branch_opt with
        | Some mb when String.starts_with ~prefix:"refs/" mb -> mb
        | Some mb -> "refs/heads/" ^ mb
        | None -> "refs/heads/map/" ^ slug in
      let map_tip = Git_discover.resolve_ref git_info map_ref in
      let merged_quests =
        match db_opt, repo_id_opt with
        | Some db, Some rid ->
            Db.query_rows db
              "SELECT quest FROM map_events WHERE repo_id = ? AND map_slug = ? AND edge = 'quest_merged' AND quest IS NOT NULL;"
              [ Sqlite3.Data.INT (Int64.of_int rid); Sqlite3.Data.TEXT slug ]
            |> List.map (fun r -> Db.data_to_str r.(0))
        | _ -> [] in
      let parsed_quests = doc.md_quests in
           let classify_quest qslug has_icebox =
             match quest_root_status ~root qslug with
             | Some "canceled" -> "canceled"
             | Some "landed" -> "landed"
             | _ ->
                 let db_state =
                   match db_opt, repo_id_opt with
                   | Some db, Some rid ->
                       (match Db.query_rows db
                          "SELECT status FROM quests WHERE repo_id = ? AND slug = ?;"
                          [ Sqlite3.Data.INT (Int64.of_int rid); Sqlite3.Data.TEXT qslug ] with
                        | [] -> None
                        | qr :: _ ->
                            let qst = Db.data_to_str qr.(0) in
                            if qst = "canceled" then Some "canceled"
                            else if qst = "landed" then Some "landed"
                            else
                              let nrs = Db.query_rows db
                                "SELECT state, last_commit FROM nodes WHERE repo_id = ? AND quest = ?;"
                                [ Sqlite3.Data.INT (Int64.of_int rid); Sqlite3.Data.TEXT qslug ] in
                              let states = List.map (fun r -> (Db.data_to_str r.(0), Db.data_to_str r.(1))) nrs in
                              if List.exists (fun (s, _) -> s = "blocked") states then Some "blocked"
                              else if states <> [] && List.for_all (fun (s, _) -> s = "landed" || s = "deleted") states then
                                let landed_shas = List.filter_map (fun (s, c) -> if s = "landed" && c <> "" then Some c else None) states in
                                let in_map =
                                  List.mem qslug merged_quests
                                  || (match map_tip with
                                      | Some tip -> landed_shas <> [] && List.for_all (fun c -> c = tip) landed_shas
                                      | None -> false) in
                                Some (if in_map then "in_map" else "to_merge")
                              else Some "active")
                   | _ -> None in
                 (match db_state with
                  | Some s -> s
                  | None -> if has_icebox then "icebox" else "proposed") in
           let raw_classified =
             List.map (fun (qslug, deps, has_ib) ->
               (qslug, deps, classify_quest qslug has_ib)) parsed_quests in
           let is_done qslug =
             match List.find_opt (fun (s, _, _) -> s = qslug) raw_classified with
             | Some (_, _, ("landed" | "in_map" | "canceled")) -> true
             | _ -> false in
           let scope =
             List.filter (fun (_, _, st) -> st <> "icebox" && st <> "canceled") raw_classified in
           let total = List.length scope in
           let count_st target = List.length (List.filter (fun (_, _, st) -> st = target) scope) in
           let landed = count_st "landed" in
           let in_map = count_st "in_map" in
           let done_n = landed + in_map in
           let blocked = count_st "blocked" in
           let active = count_st "active" in
           let to_merge = count_st "to_merge" in
           let ready =
             List.length (List.filter (fun (_, deps, st) ->
               st = "proposed" && List.for_all is_done deps) scope) in
           let waves_remaining =
             if List.exists (fun (_, _, st) -> st <> "landed" && st <> "in_map") scope then 1 else 0 in
           let summary : Statusline.map_summary = {
             ms_slug = slug;
             ms_status = eff_status;
             ms_total = total;
             ms_done = done_n;
             ms_landed = landed;
             ms_in_map = in_map;
             ms_blocked = blocked;
             ms_active = active;
             ms_to_merge = to_merge;
             ms_ready = ready;
             ms_waves_remaining = waves_remaining;
           } in
           let json =
             `Assoc [
               ("ok", `Bool true);
               ("map", `Assoc [ ("id", `String slug); ("status", `String eff_status); ("wave", `Int db_wave) ]);
               ("wave", `Int db_wave);
             ] in
           Some { mer_summary = summary; mer_wave = db_wave; mer_json = json }

let find_sole_active_map_in db ~repo_id =
  let rows =
    Db.query_rows db
      "SELECT slug FROM maps WHERE repo_id = ? AND status = 'active' ORDER BY slug ASC;"
      [ Sqlite3.Data.INT (Int64.of_int repo_id) ] in
  match rows with
  | [ r ] -> Some (Db.data_to_str r.(0))
  | _ -> None

(* ---------- Pi JSON snapshot collector ---------- *)

let collect_json_snapshot ~cwd =
  let cwd_abs = realpath_or cwd in
  match Git_discover.discover cwd_abs with
  | None ->
      Statusline.snapshot_json ~ok:false ~repo_root:None ~repo_name:None
        ~has_backpack:false ~desks:[] ~quest:None ~map:None ~red_ink:None
  | Some info ->
      let root = realpath_or info.toplevel in
      let common_dir = realpath_or info.common_dir in
      let has_backpack = is_file (Filename.concat root Layout.manifest_file) in
      let is_bp3 = has_backpack || is_dir (Filename.concat root Layout.quests_root) || is_dir (Filename.concat root Layout.maps_dir) in
      if not is_bp3 then
        Statusline.snapshot_json ~ok:false ~repo_root:(Some root) ~repo_name:None
          ~has_backpack:false ~desks:[] ~quest:None ~map:None ~red_ink:None
      else
        let repo_name = read_project_name ~root ~common_dir in
        let main_root =
          if Filename.basename common_dir = ".git" then realpath_or (Filename.dirname common_dir)
          else root in
        let (desks, quest_json, map_json, red_ink_json) =
          match with_readonly_repo ~common_dir ~root (fun db repo_id ->
            let desk_rows = read_desks_in db ~repo_id in
            let desks = List.map desk_row_to_json desk_rows in
            (* Resolve active quest matching Pi's resolveActiveQuestDesk:
               1. exact non-draft desk containing cwd_abs
               2. else first non-draft desk when cwd_abs is inside main_root *)
            let desk_info =
              List.filter_map (fun d ->
                if d.dr_path = "" || d.dr_quest = "" then None
                else Some (d.dr_quest, realpath_or d.dr_path, desk_row_is_draft d)) desk_rows in
            let is_inside ~target ~dir =
              target = dir || String.starts_with ~prefix:(dir ^ "/") target in
            let exact_desk =
              List.fold_left (fun best ((_, dpath, _) as d) ->
                if is_inside ~target:cwd_abs ~dir:dpath then
                  match best with
                  | None -> Some d
                  | Some (_, bpath, _) when String.length dpath > String.length bpath -> Some d
                  | _ -> best
                else best) None desk_info in
            let target_quest =
              match exact_desk with
              | Some (_, _, true) -> None
              | Some (q, _, false) -> Some q
              | None ->
                  if is_inside ~target:cwd_abs ~dir:main_root || is_inside ~target:cwd_abs ~dir:root then
                    List.find_map (fun (q, _, is_draft) -> if not is_draft then Some q else None) desk_info
                  else None in
            let quest_json =
              match target_quest with
              | None -> None
              | Some q ->
                  (match read_quest_rollup_in db ~repo_id ~parent_map:None q with
                   | Some r -> Some r.qrd_json
                   | None -> None) in
            let map_json =
              match find_sole_active_map_in db ~repo_id with
              | None -> None
              | Some mslug ->
                  (match read_map_eval_in (Some db) ~repo_id_opt:(Some repo_id) ~root ~git_info:info mslug with
                   | Some ev -> Some ev.mer_json
                   | None -> None) in
            let red_ink_json =
              match read_red_ink_in db ~repo_id () with
              | Some ril -> Some ril.ril_json
              | None -> None in
            (desks, quest_json, map_json, red_ink_json)) with
          | Some res -> res
          | None -> ([], None, None, None) in
        Statusline.snapshot_json ~ok:true ~repo_root:(Some root) ~repo_name:(Some repo_name)
          ~has_backpack ~desks ~quest:quest_json ~map:map_json ~red_ink:red_ink_json

(* ---------- ANSI collector (exact parity with scripts/agy-statusline) ---------- *)

let collect_and_render_ansi ~cwd_override ~no_color ~stdin_raw =
  let payload = Statusline.parse_stdin_payload stdin_raw in
  let cwd =
    match cwd_override with
    | Some c when c <> "" -> c
    | _ -> Option.value payload.cwd ~default:"." in
  let no_color =
    no_color
    || (match Db.getenv_opt "NO_COLOR" with Some s when s <> "" -> true | _ -> false) in
  let max_cols =
    Statusline.resolve_max_cols
      ?env_width:(Db.getenv_opt "BP3_STATUSLINE_WIDTH")
      ?json_width:payload.terminal_width
      ?env_columns:(Db.getenv_opt "COLUMNS")
      () in
  let now_epoch = int_of_float (Clock.time ()) in
  let sid_raw =
    match payload.sid with
    | Some _ as s -> s
    | None ->
        (match Option.bind payload.transcript_path Statusline.extract_sid_from_transcript with
         | Some _ as s -> s
         | None ->
             (match Db.getenv_opt "AGY_CONVERSATION_ID" with
              | Some s when s <> "" -> Some s
              | _ ->
                  (match Db.getenv_opt "CLAUDE_SESSION_ID" with
                   | Some s when s <> "" -> Some s
                   | _ -> None))) in
  let had_sid_input = sid_raw <> None in
  let sid_opt =
    match sid_raw with
    | Some s when Statusline.valid_sid s -> Some s
    | _ -> None in
  match Git_discover.discover cwd with
  | None ->
      Statusline.render_ansi {
        project_name = ""; mode = Non_bp3; active_quest_count = 0;
        ctx = payload.ctx; max_cols; now_epoch; no_color;
      }
  | Some info ->
      let root = realpath_or info.toplevel in
      let common_dir = realpath_or info.common_dir in
      let has_bp3_dirs =
        is_dir (Filename.concat root Layout.quests_root)
        || is_dir (Filename.concat root Layout.maps_dir) in
      if not has_bp3_dirs then
        Statusline.render_ansi {
          project_name = ""; mode = Non_bp3; active_quest_count = 0;
          ctx = payload.ctx; max_cols; now_epoch; no_color;
        }
      else
        let project_name = read_project_name ~root ~common_dir in
        let branch =
          match Git_discover.read_head info with
          | Some (Git_discover.Branch (b, _)) -> b
          | Some (Git_discover.Detached _) | None -> "" in
        let branch_target () =
          if String.starts_with ~prefix:"quest/" branch then
            Some (`Quest (String.sub branch 6 (String.length branch - 6), None))
          else if String.starts_with ~prefix:"map/" branch then
            Some (`Map (String.sub branch 4 (String.length branch - 4)))
          else None in
        let (target, active_count) =
          if had_sid_input then
            let from_session =
              match sid_opt with
              | None -> None
              | Some sid ->
                  let sfile = Filename.concat common_dir (Filename.concat "bp3" (Filename.concat Layout.session_to_statusline_subdir (sid ^ ".json"))) in
                  (match Option.bind (read_file_opt sfile) Statusline.parse_session_record with
                   | None -> None
                   | Some sr ->
                       if sr.sr_mode = "red-ink" then
                         match sr.sr_target_kind, sr.sr_map, sr.sr_quest with
                         | "map", Some m, _ when verify_red_ink_copy ~root ~desk:sr.sr_desk ~red_ink_path:sr.sr_red_ink_path ->
                             Some (`Red_ink ("map", m))
                         | _, _, Some q when verify_red_ink_copy ~root ~desk:sr.sr_desk ~red_ink_path:sr.sr_red_ink_path ->
                             Some (`Red_ink ("quest", q))
                         | _ -> None
                       else if sr.sr_target_kind = "map" || sr.sr_mode = "map" then
                         Option.map (fun m -> `Map m) sr.sr_map
                       else
                         Option.map (fun q -> `Quest (q, sr.sr_map)) sr.sr_quest) in
            let chosen = match from_session with Some _ as c -> c | None -> branch_target () in
            match chosen with
            | None -> (`Idle, 0)
            | Some (`Quest (q, _)) when sid_opt <> None && quest_root_status ~root q = Some "landed" ->
                (`Idle, 0)
            | Some (`Quest _ as qt) ->
                let (ac, _) = scan_active_quests ~root in
                (qt, ac)
            | Some other -> (other, 0)
          else
            let bt = branch_target () in
            let (ac, active_q) =
              match bt with
              | Some (`Map _) -> (0, None)
              | _ -> scan_active_quests ~root in
            let chosen =
              match bt with
              | Some _ as c -> c
              | None ->
                  (match find_local_red_ink ~root with
                   | Some (k, s) -> Some (`Red_ink (k, s))
                   | None ->
                       (match active_q with
                        | Some q -> Some (`Quest (q, None))
                        | None ->
                            let hint_p = Filename.concat common_dir "bp3/cache/active-quest" in
                            (match read_file_opt hint_p with
                             | Some h ->
                                 let q = String.trim h in
                                 if q <> "" && quest_root_status ~root q <> Some "landed"
                                    && quest_root_status ~root q <> Some "canceled"
                                 then Some (`Quest (q, None))
                                 else None
                             | None -> None))) in
            match chosen with
            | None -> (`Idle, ac)
            | Some c -> (c, ac) in
        let mode : Statusline.render_mode =
          match target with
          | `Idle -> Idle
          | `Red_ink (kind, slug) ->
              let ri_db =
                with_readonly_repo ~common_dir ~root (fun db repo_id ->
                  read_red_ink_in db ~repo_id ~target_slug:slug ())
                |> Option.join in
              Red_ink {
                ri_kind = kind;
                ri_slug = slug;
                ri_slice = Option.map (fun r -> r.ril_slice) ri_db;
                ri_turns = Option.map (fun r -> r.ril_turns) ri_db;
                ri_breaker = Option.map (fun r -> r.ril_breaker) ri_db;
              }
          | `Map slug ->
              let eval_opt =
                match with_readonly_repo ~common_dir ~root (fun db repo_id ->
                  read_map_eval_in (Some db) ~repo_id_opt:(Some repo_id) ~root ~git_info:info slug) with
                | Some (Some ev) -> Some ev
                | _ -> read_map_eval_in None ~repo_id_opt:None ~root ~git_info:info slug in
              (match eval_opt with
               | None -> Map_fallback slug
               | Some ev ->
                   if sid_opt <> None && (ev.mer_summary.ms_status = "landed" || ev.mer_summary.ms_status = "canceled") then
                     Idle
                   else Map_live ev.mer_summary)
          | `Quest (slug, parent_map) ->
              let q_opt =
                with_readonly_repo ~common_dir ~root (fun db repo_id ->
                  read_quest_rollup_in db ~repo_id ~parent_map slug)
                |> Option.join in
              (match q_opt with
               | None -> Quest_fallback { qf_slug = slug; qf_parent_map = parent_map }
               | Some r ->
                   if r.qrd_summary.qs_state = "deleted" then Idle
                   else if sid_opt <> None && r.qrd_summary.qs_state = "landed" then Idle
                   else Quest_live r.qrd_summary) in
        Statusline.render_ansi {
          project_name;
          mode;
          active_quest_count = active_count;
          ctx = payload.ctx;
          max_cols;
          now_epoch;
          no_color;
        }

(* ---------- CLI entrypoint ---------- *)

type cli_opts = {
  fmt : string;
  cwd : string option;
  no_color : bool;
  help : bool;
}

let parse_args args =
  let rec loop fmt cwd no_color = function
    | [] -> Ok { fmt; cwd; no_color; help = false }
    | ("-h" | "--help") :: _ -> Ok { fmt; cwd; no_color; help = true }
    | "--no-color" :: rest -> loop fmt cwd true rest
    | "--format" :: v :: rest ->
        if v = "ansi" || v = "json" then loop v cwd no_color rest
        else Error ("--format must be ansi or json (got: " ^ v ^ ")")
    | tok :: rest when String.starts_with ~prefix:"--format=" tok ->
        let v = String.sub tok 9 (String.length tok - 9) in
        if v = "ansi" || v = "json" then loop v cwd no_color rest
        else Error ("--format must be ansi or json (got: " ^ v ^ ")")
    | "--cwd" :: v :: rest -> loop fmt (Some v) no_color rest
    | tok :: rest when String.starts_with ~prefix:"--cwd=" tok ->
        let v = String.sub tok 6 (String.length tok - 6) in
        loop fmt (Some v) no_color rest
    | [ "--format" ] | [ "--cwd" ] -> Error "flag requires a value"
    | other :: _ -> Error ("unknown argument: " ^ other) in
  loop "ansi" None false args

let run args =
  match parse_args args with
  | Error msg ->
      let err_json =
        `Assoc [
          ("ok", `Bool false);
          ("error", `Assoc [
            ("code", `String Names.e_usage);
            ("facts", `Assoc [ ("detail", `String msg) ]);
            ("guidance", `String ("Usage: bp3 harness statusline [--format ansi|json] [--cwd <dir>] [--no-color]"));
          ]);
        ] in
      print_endline (Yojson.Safe.to_string err_json);
      2
  | Ok { help = true; _ } ->
      print_string help_statusline;
      0
  | Ok { fmt = "json"; cwd; _ } ->
      let dir = Option.value cwd ~default:(try Sys.getcwd () with Sys_error _ -> ".") in
      let j =
        try collect_json_snapshot ~cwd:dir
        with Sys_error _ | Unix.Unix_error _ | Db.Error _ | Sqlite3.Error _ ->
          Statusline.snapshot_json ~ok:false ~repo_root:None ~repo_name:None
            ~has_backpack:false ~desks:[] ~quest:None ~map:None ~red_ink:None in
      print_endline (Yojson.Safe.to_string j);
      0
  | Ok { fmt = _; cwd; no_color; _ } ->
      (try
         let stdin_raw = read_stdin_bounded () in
         let line = collect_and_render_ansi ~cwd_override:cwd ~no_color ~stdin_raw in
         if line <> "" then print_endline line
       with Sys_error _ | Unix.Unix_error _ | Db.Error _ | Sqlite3.Error _ -> ());
      0
