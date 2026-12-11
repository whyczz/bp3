(* quest_map_io — git/filesystem/SQLite adapter and CLI runner for
   `bp3 map list|ls|r|read|diagram|check|wave|start|unlock|merged|wave-pass|cancel`.
   Read verbs never write git refs, SQLite, or working-tree files; write verbs
   mutate SQLite maps/map_events while keeping map.json strictly read-only. *)

open Gitx
open Syntax.Result_syntax

type loaded_map = {
  lm_slug : string;
  lm_path : string;        (* repo-relative path: docs/maps/<slug>/map.json *)
  lm_spec : Quest_map.t;
  lm_raw : string;
}

let read_file_opt path =
  if not (Sys.file_exists path) || Sys.is_directory path then None
  else
    try
      let ic = open_in_bin path in
      Fun.protect ~finally:(fun () -> close_in ic)
        (fun () -> Some (really_input_string ic (in_channel_length ic)))
    with Sys_error _ | End_of_file -> None

let git_show_opt ref_spec path =
  let out, code = git_out [ "show"; ref_spec ^ ":" ^ path ] in
  if code = 0 then Some out else None

let is_ancestor sha ref_name =
  let _, code = git_out [ "merge-base"; "--is-ancestor"; sha; ref_name ] in
  code = 0

let rel_map_path slug =
  Layout.maps_dir ^ "/" ^ slug ^ "/" ^ Layout.map_file

let parse_map_file_r ~dir_slug ~rel_path raw : (loaded_map, cli_err) result =
  match Quest_map.parse_string raw with
  | Error errs ->
      cli_error Names.e_invalid_spec
        (`Assoc [ ("file", json_str rel_path);
                  ("errors", `List (List.map json_str errs)) ])
        ("Invalid map spec " ^ rel_path ^ ": " ^ String.concat "; " errs) 1
  | Ok spec ->
      if spec.id <> dir_slug then
        cli_error Names.e_invalid_spec
          (`Assoc [ ("file", json_str rel_path);
                    ("folder", json_str dir_slug);
                    ("id", json_str spec.id) ])
          (Printf.sprintf "Map id %S does not match folder name %S in %s" spec.id dir_slug rel_path) 1
      else
        Ok { lm_slug = dir_slug; lm_path = rel_path; lm_spec = spec; lm_raw = raw }

let parse_map_file ~dir_slug ~rel_path raw =
  unwrap_cli_result (parse_map_file_r ~dir_slug ~rel_path raw)

let discover_map_dirs root =
  let base = Filename.concat root Layout.maps_dir in
  if not (Sys.file_exists base && Sys.is_directory base) then []
  else
    Sys.readdir base
    |> Array.to_list
    |> List.sort String.compare
    |> List.filter (fun entry ->
         let p = Filename.concat (Filename.concat base entry) Layout.map_file in
         Sys.file_exists p && not (Sys.is_directory p))

let load_map_by_slug_r ~root slug : (loaded_map, cli_err) result =
  let rel = rel_map_path slug in
  let abs = Filename.concat root rel in
  match read_file_opt abs with
  | None -> cli_not_found "map" slug
  | Some raw -> parse_map_file_r ~dir_slug:slug ~rel_path:rel raw

let load_map_by_slug ~root slug =
  unwrap_cli_result (load_map_by_slug_r ~root slug)

let load_map_from_ref_r ~root ~slug ref_opt : (loaded_map, cli_err) result =
  let rel = rel_map_path slug in
  let raw_opt =
    match ref_opt with
    | Some br ->
        (match git_show_opt br rel with
         | Some s -> Some s
         | None -> read_file_opt (Filename.concat root rel))
    | None -> read_file_opt (Filename.concat root rel) in
  match raw_opt with
  | None -> cli_not_found "map" slug
  | Some raw -> parse_map_file_r ~dir_slug:slug ~rel_path:rel raw

let load_map_from_ref ~root ~slug ref_opt =
  unwrap_cli_result (load_map_from_ref_r ~root ~slug ref_opt)

let discover_maps ~root =
  List.map (load_map_by_slug ~root) (discover_map_dirs root)

let resolve_map ~root slug_opt =
  match slug_opt with
  | Some slug -> load_map_by_slug ~root slug
  | None ->
      let active = unwrap_cli_result (Map_store.list_active_maps ~root) in
      (match active with
       | [ r ] -> load_map_by_slug ~root r.Map_store.mr_slug
       | [] ->
           err Names.e_not_found
             (`Assoc [ ("maps_dir", json_str Layout.maps_dir) ])
             "No active map in bp3.sqlite; run `bp3 map start <slug>`." 2
       | rs ->
           let ids = List.map (fun r -> r.Map_store.mr_slug) rs in
           err Names.e_ambiguous_map
             (`Assoc [ ("maps", `List (List.map json_str ids)) ])
             ("Multiple active maps found (" ^ String.concat ", " ids ^ "); pass <slug> explicitly.") 2)

let resolve_map_branch ~root ~slug branch_opt =
  match branch_opt with
  | Some br ->
      (match resolve_commit br with
       | Some _ -> Some br
       | None -> not_found "branch" br)
  | None ->
      let candidate =
        match unwrap_cli_result (Map_store.get_map ~root slug) with
        | Some r when r.Map_store.mr_branch <> "" -> r.mr_branch
        | _ -> Layout.map_branch slug in
      (match ref_tip ("refs/heads/" ^ candidate) with
       | Some _ -> Some candidate
       | None ->
           (match resolve_commit candidate with
            | Some _ -> Some candidate
            | None -> None))

(* ---------- live quest & icebox readers ---------- *)

let read_quest_fm_status ~root ~map_branch slug =
  let rel_json = Layout.quest_dir slug ^ "/" ^ Layout.quest_json_file in
  let disk_status =
    Quest_spec.resolve_status_json (read_file_opt (Filename.concat root rel_json)) in
  match disk_status with
  | Some "landed" -> Some "landed"
  | _ ->
      (match map_branch with
       | Some br ->
           (match Quest_spec.resolve_status_json (git_show_opt br rel_json) with
            | Some _ as s -> s
            | None -> disk_status)
       | None -> disk_status)

let has_quest_json_file ~root slug =
  let p = Filename.concat root (Layout.quest_dir slug ^ "/" ^ Layout.quest_json_file) in
  Sys.file_exists p && not (Sys.is_directory p)

let has_quest_files ~root slug = has_quest_json_file ~root slug

type ledger_summary = {
  ls_rollup : string;
  ls_counts : Quest_map.node_counts;
  ls_landed_commits : string list;
  ls_promoted : bool;
}

let read_quest_ledger slug =
  match Store.fold_quest slug with
  | None -> None
  | Some (qrow, qs, _, _, qtext) ->
      let nodes = Store.list_nodes slug in
      let node_states = List.map (fun n ->
        match Store.fold_node slug n with
        | Some (_, s, _) -> s
        | None -> Store.fresh_state ()) nodes in
      let total = List.length node_states in
      let landed = List.length (List.filter (fun s -> s.Store.st = "landed" || s.st = "deleted") node_states) in
      let blocked = List.length (List.filter (fun s -> s.Store.st = "blocked") node_states) in
      let active = total - landed - blocked in
      let rollup =
        if qs.Store.st = "deleted" || qrow.Store_db.q_status = "canceled" then "deleted"
        else if node_states <> [] && List.for_all (fun s -> s.Store.st = "landed" || s.st = "deleted") node_states then "landed"
        else if List.exists (fun s -> s.Store.st = "blocked") node_states then "blocked"
        else "active" in
      let landed_commits =
        List.filter_map (fun s ->
          if s.Store.st = "landed" then s.Store.last_commit else None) node_states in
      let promoted =
        qrow.Store_db.q_status = "landed" || Release_io.quest_promoted_info qtext <> None in
      Some {
        ls_rollup = rollup;
        ls_counts = { nc_total = total; nc_landed = landed; nc_active = active; nc_blocked = blocked };
        ls_landed_commits = landed_commits;
        ls_promoted = promoted;
      }

let resolve_quest_status ~root ~map_branch ~has_icebox slug =
  let fm_status = read_quest_fm_status ~root ~map_branch slug in
  let has_files = has_quest_files ~root slug in
  let ledger = read_quest_ledger slug in
  let counts = Option.map (fun l -> l.ls_counts) ledger in
  let st =
    match fm_status with
    | Some "canceled" -> Quest_map.Canceled
    | Some "landed" -> Quest_map.Landed
    | _ ->
        (match ledger with
         | Some l ->
             if l.ls_promoted then Quest_map.Landed
             else
             (match l.ls_rollup with
              | "deleted" -> Quest_map.Canceled
              | "blocked" -> Quest_map.Blocked
              | "landed" ->
                  (match map_branch with
                   | Some br when List.for_all (fun sha -> is_ancestor sha br) l.ls_landed_commits ->
                       Quest_map.Landed_in_map
                   | _ ->
                       (match fm_status with
                        | Some ("active" | "proposed") -> Quest_map.Ready_to_promote
                        | _ -> Quest_map.Landed))
              | _ -> Quest_map.Active)
         | None ->
             if has_files then Quest_map.Proposed
             else if has_icebox then Quest_map.Icebox
             else Quest_map.Planned) in
  (st, counts)

let read_quest_spec_opt ~root ~map_branch slug =
  let rel = Store.quest_json_path slug in
  let raw_opt =
    match read_file_opt (Filename.concat root rel) with
    | Some _ as hit -> hit
    | None -> Option.bind map_branch (fun br -> git_show_opt br rel) in
  Option.bind raw_opt (fun raw -> Result.to_option (Quest_spec.parse_string raw))

let json_status_of_file path =
  match read_file_opt path with
  | None -> None
  | Some raw ->
      (try
         match Yojson.Safe.from_string raw with
         | `Assoc fs ->
             (match List.assoc_opt "status" fs with
              | Some (`String s) -> Some (String.lowercase_ascii (String.trim s))
              | _ -> None)
         | _ -> None
       with Yojson.Json_error _ -> None)

let sibling_quest_status db ~repo_id ~root_path slug =
  let qpath = Filename.concat root_path (Store.quest_json_path slug) in
  let file_exists = Sys.file_exists qpath && not (Sys.is_directory qpath) in
  let jst = if file_exists then json_status_of_file qpath else None in
  let row = Store_db.get_quest_in db ~repo_id ~slug in
  match jst, row with
  | Some "canceled", _ -> Some Quest_map.Canceled
  | Some "landed", _ -> Some Quest_map.Landed
  | _, Some qrow ->
      (match qrow.Store_db.q_status with
       | "landed" -> Some Quest_map.Landed
       | "canceled" -> Some Quest_map.Canceled
       | _ -> Some Quest_map.Active)
  | _, None when file_exists -> Some Quest_map.Proposed
  | _, None -> None

let sibling_map_status db ~repo_id ~root_path slug =
  let mpath = Filename.concat root_path (rel_map_path slug) in
  let file_exists = Sys.file_exists mpath && not (Sys.is_directory mpath) in
  let jst = if file_exists then json_status_of_file mpath else None in
  let row = Map_store.get_map_in db ~repo_id slug in
  match jst, row with
  | Some "canceled", _ -> Some Quest_map.Canceled
  | Some "landed", _ -> Some Quest_map.Landed
  | _, Some mrow ->
      (match mrow.Map_store.mr_status with
       | Quest_map.Map_landed -> Some Quest_map.Landed
       | Quest_map.Map_canceled -> Some Quest_map.Canceled
       | Quest_map.Map_proposed -> Some Quest_map.Proposed
       | Quest_map.Map_active -> Some Quest_map.Active)
  | _, None when file_exists -> Some Quest_map.Proposed
  | _, None -> None

let resolve_cross_repo_ref ~repo ~slug =
  Db.with_db (fun db ->
    match Repo_store.find_by_name_in db repo with
    | None -> Dep_ref.Missing_repo repo
    | Some r ->
        if not (Sys.file_exists r.Repo_store.root_path && Sys.is_directory r.root_path) then
          Dep_ref.Missing_repo_path { repo; root_path = r.root_path }
        else
          let q_st = sibling_quest_status db ~repo_id:r.repo_id ~root_path:r.root_path slug in
          let m_st = sibling_map_status db ~repo_id:r.repo_id ~root_path:r.root_path slug in
          match q_st, m_st with
          | Some _, Some _ -> Dep_ref.Ambiguous_target
          | Some st, None | None, Some st -> Dep_ref.Resolved st
          | None, None -> Dep_ref.Unknown_target)

let resolve_dep_ref ~root ~map_branch dep =
  match Dep_ref.parse dep with
  | Error _ -> Dep_ref.Unknown_target
  | Ok (Dep_ref.Local slug) ->
      if has_quest_files ~root slug || Store.fold_quest slug <> None then
        let (st, _) = resolve_quest_status ~root ~map_branch ~has_icebox:false slug in
        Dep_ref.Resolved st
      else Dep_ref.Unknown_target
  | Ok (Dep_ref.Cross_repo { repo; slug }) ->
      resolve_cross_repo_ref ~repo ~slug

let resolve_dep_for_chapter ~root dep : Dep_ref.target_status Dep_ref.resolution =
  match resolve_dep_ref ~root ~map_branch:None dep with
  | Dep_ref.Resolved st ->
      let ts =
        match st with
        | Quest_map.Landed | Quest_map.Landed_in_map -> Dep_ref.Target_landed
        | Quest_map.Canceled -> Dep_ref.Target_canceled
        | _ -> Dep_ref.Target_unlanded (Quest_map.quest_status_to_string st) in
      Dep_ref.Resolved ts
  | Dep_ref.Missing_repo r -> Dep_ref.Missing_repo r
  | Dep_ref.Missing_repo_path p -> Dep_ref.Missing_repo_path p
  | Dep_ref.Unknown_target -> Dep_ref.Unknown_target
  | Dep_ref.Ambiguous_target -> Dep_ref.Ambiguous_target

let collect_facts_with ~fast ~root ~spec ~map_branch =
  let q_states = ref [] in
  let n_counts = ref [] in
  let has_qj = ref [] in
  let q_specs = ref [] in
  let missing_ib = ref [] in
  let promoted_ib = ref [] in
  let repo_lc =
    match Backpack.load_opt root with
    | Ok (Some cfg) -> Some cfg.Backpack.lifecycle
    | Ok None -> None
    | Error detail ->
        err Names.e_invalid_config
          (`Assoc [("file", json_str Layout.manifest_file); ("detail", json_str detail)])
          ("Invalid " ^ Layout.manifest_file ^ ": " ^ detail) 1 in
  let internal_slugs = List.map (fun q -> q.Quest_map.q_slug) spec.Quest_map.quests in
  let ext_deps = ref [] in
  List.iter (fun q ->
    let slug = q.Quest_map.q_slug in
    let (st, counts) = resolve_quest_status ~root ~map_branch ~has_icebox:(q.q_icebox <> []) slug in
    q_states := (slug, st) :: !q_states;
    (match counts with Some nc -> n_counts := (slug, nc) :: !n_counts | None -> ());
    let has_j = has_quest_json_file ~root slug in
    has_qj := (slug, has_j) :: !has_qj;
    (match read_quest_spec_opt ~root ~map_branch slug with
     | Some qs -> q_specs := (slug, qs) :: !q_specs
     | None -> ());
    if (not fast) && q.q_icebox <> [] then begin
      let miss = ref [] and prom = ref [] in
      List.iter (fun rel_p ->
        let abs_p = Filename.concat root rel_p in
        match read_file_opt abs_p with
        | None -> miss := rel_p :: !miss
        | Some text ->
            let entry = Store.parse_icebox_entry slug text in
            if entry.promoted <> None then prom := rel_p :: !prom)
        q.q_icebox;
      if !miss <> [] then missing_ib := (slug, List.rev !miss) :: !missing_ib;
      if !prom <> [] then promoted_ib := (slug, List.rev !prom) :: !promoted_ib
    end;
    List.iter (fun d ->
      if not (List.mem d internal_slugs) && not (List.mem d !ext_deps) then
        ext_deps := d :: !ext_deps) q.q_depends_on)
    spec.quests;
  let ext_states =
    List.map (fun dep ->
      (dep, resolve_dep_ref ~root ~map_branch dep)) (List.rev !ext_deps) in
  let runtime_row = unwrap_cli_result (Map_store.get_map ~root spec.Quest_map.id) in
  let map_events = unwrap_cli_result (Map_store.list_events ~root spec.Quest_map.id) in
  let merge_verified =
    match map_branch with
    | None -> []
    | Some br ->
        map_events
        |> List.filter_map (fun (e : Quest_map.map_event) ->
             if e.me_edge = "quest_merged" then e.me_commit_sha else None)
        |> List.sort_uniq String.compare
        |> List.map (fun sha -> (sha, is_ancestor sha br)) in
  {
    Quest_map.lf_quest_states = List.rev !q_states;
    lf_external_states = ext_states;
    lf_node_counts = List.rev !n_counts;
    lf_has_quest_json = List.rev !has_qj;
    lf_quest_specs = List.rev !q_specs;
    lf_repo_lifecycle = repo_lc;
    lf_missing_icebox = List.rev !missing_ib;
    lf_promoted_icebox = List.rev !promoted_ib;
    lf_map_branch = map_branch;
    lf_runtime_status = Option.map (fun r -> r.Map_store.mr_status) runtime_row;
    lf_current_wave = Option.map (fun r -> r.Map_store.mr_current_wave) runtime_row;
    lf_map_events = map_events;
    lf_merge_verified = merge_verified;
  }

let collect_facts ~root ~spec ~map_branch =
  collect_facts_with ~fast:false ~root ~spec ~map_branch

let load_and_evaluate ~root ?ref_override ?(fast = false) ~slug_opt ~branch_opt () =
  let lm =
    match slug_opt, ref_override with
    | Some s, Some r -> load_map_from_ref ~root ~slug:s (Some r)
    | _ -> resolve_map ~root slug_opt in
  let map_branch = resolve_map_branch ~root ~slug:lm.lm_slug branch_opt in
  let facts = collect_facts_with ~fast ~root ~spec:lm.lm_spec ~map_branch in
  let ev = Quest_map.evaluate lm.lm_spec facts in
  let ck =
    if fast then
      { Quest_map.ck_ok = true; ck_errors = []; ck_warnings = []; ck_waves = ev.Quest_map.ev_waves }
    else Quest_map.check lm.lm_spec facts in
  (lm, facts, ev, ck)

(* ---------- CLI dispatch ---------- *)

let help_map =
  "bp3 map - multi-quest chains, SQLite active map FSM, parallel waves, and conflict checks:\n\
  bp3 map list|ls [--format json|table]                                list all maps under docs/maps/\n\
  bp3 map r|read [<slug>] [--branch <ref>] [--format json|table] [--fast]  live rollup + waves (auto-picks sole SQLite active map)\n\
  bp3 map diagram [<slug>] [--branch <ref>] [--format ascii|mermaid|json]  generated DAG diagram\n\
  bp3 map check [<slug>] [--branch <ref>] [--format json|table]        validate acyclicity, refs, merge drift, and same-wave owns overlaps\n\
  bp3 map wave [<slug>] [--branch <ref>] [--format json|table]         hard-gated wave launch plan\n\
  bp3 map start <slug> [--branch <ref>]                                activate map in bp3.sqlite (idempotent; keeps map.json read-only)\n\
  bp3 map unlock <slug> --quest <q> --reason \"...\"                     unlock a manual quest (requires BP3_DECIDER=human)\n\
  bp3 map merged <slug> --quest <q> --commit <sha> --reason \"...\"      record quest merge commit on map/<slug>\n\
  bp3 map wave-pass <slug> --wave <N> --commit <sha> --reason \"...\"    record Stage B Wave Warden pass and advance wave\n\
  bp3 map cancel <slug> --reason \"...\"                                 cancel active map in bp3.sqlite (BP3_DECIDER=human if any quest blocked)\n\
  bp3 map -h | --help\n\n\
Exit codes:\n\
  0  ok (or check/wave clean)\n\
  1  spec/check/FSM error (E_INVALID_SPEC, E_CYCLE, E_OWNS_OVERLAP, E_ILLEGAL_EDGE, E_HUMAN_REQUIRED, ...)\n\
  2  usage, not-found, or ambiguous active map (E_USAGE, E_NOT_FOUND, E_AMBIGUOUS_MAP)\n"

let is_help = function "-h" | "--help" -> true | _ -> false

let parse_list_flags args =
  let rec loop fmt fmt_set = function
    | [] -> fmt
    | "--format" :: v :: rest ->
        if fmt_set then usage "duplicate flag --format";
        if v <> "json" && v <> "table" then usage "--format must be json or table";
        loop v true rest
    | [ "--format" ] -> usage "--format needs a value"
    | other :: _ -> usage ("unexpected argument in bp3 map list: " ^ other) in
  loop "json" false args

let parse_target_flags ?(allow_fast = false) ~allowed_fmts ~default_fmt ~cmd args =
  let rec loop slug branch fmt fmt_set fast = function
    | [] -> (slug, branch, fmt, fast)
    | "--fast" :: rest ->
        if not allow_fast then usage ("--fast is only supported on bp3 map r|read (not " ^ cmd ^ ")");
        if fast then usage "duplicate flag --fast";
        loop slug branch fmt fmt_set true rest
    | "--format" :: v :: rest ->
        if fmt_set then usage "duplicate flag --format";
        if not (List.mem v allowed_fmts) then
          usage ("--format must be one of " ^ String.concat "|" allowed_fmts);
        loop slug branch v true fast rest
    | [ "--format" ] -> usage "--format needs a value"
    | "--branch" :: b :: rest ->
        if branch <> None then usage "duplicate flag --branch";
        loop slug (Some b) fmt fmt_set fast rest
    | [ "--branch" ] -> usage "--branch needs a value"
    | f :: _ when String.length f > 0 && f.[0] = '-' ->
        usage ("unknown flag in bp3 map " ^ cmd ^ ": " ^ f)
    | pos :: rest ->
        if slug <> None then usage ("unexpected extra positional in bp3 map " ^ cmd ^ ": " ^ pos);
        loop (Some pos) branch fmt fmt_set fast rest in
  loop None None default_fmt false false args

let do_list args =
  let fmt = parse_list_flags args in
  let root = current_root () in
  let maps = discover_maps ~root in
  let rows = List.map (fun lm ->
    let map_branch = resolve_map_branch ~root ~slug:lm.lm_slug None in
    let facts = collect_facts ~root ~spec:lm.lm_spec ~map_branch in
    let ev = Quest_map.evaluate lm.lm_spec facts in
    (lm, ev)) maps in
  if fmt = "table" then begin
    let table_rows = List.map (fun (lm, ev) ->
      [ lm.lm_slug;
        Quest_map.map_status_to_string ev.Quest_map.ev_spec.status;
        (match ev.Quest_map.ev_map_branch with Some b -> b | None -> "-");
        string_of_int (List.length ev.ev_quests);
        string_of_int (List.length ev.ev_landed);
        string_of_int (List.length ev.ev_landed_in_map);
        string_of_int (List.length ev.ev_ready);
        string_of_int (List.length ev.ev_in_flight);
        string_of_int (List.length ev.ev_icebox);
        lm.lm_spec.title ]) rows in
    print_string (Quest_map.format_rows
      [ "id"; "status"; "branch"; "total"; "landed"; "in_map"; "ready"; "active"; "icebox"; "title" ]
      table_rows);
    0
  end else begin
    let json_maps = List.map (fun (lm, ev) ->
      `Assoc [
        ("id", `String lm.lm_slug);
        ("title", `String lm.lm_spec.title);
        ("status", `String (Quest_map.map_status_to_string ev.Quest_map.ev_spec.status));
        ("path", `String lm.lm_path);
        ("map_branch", Quest_map.opt_str_json ev.Quest_map.ev_map_branch);
        ("quests_total", `Int (List.length ev.ev_quests));
        ("quests_landed", `Int (List.length ev.ev_landed));
        ("quests_landed_in_map", `Int (List.length ev.ev_landed_in_map));
        ("quests_ready", `Int (List.length ev.ev_ready));
        ("quests_active", `Int (List.length ev.ev_in_flight));
        ("quests_icebox", `Int (List.length ev.ev_icebox));
      ]) rows in
    Render.print_verdict ~fmt:"json" (`Assoc [ ("ok", `Bool true); ("maps", `List json_maps) ]);
    0
  end

let do_read args =
  let (slug_opt, branch_opt, fmt, fast) =
    parse_target_flags ~allow_fast:true ~allowed_fmts:[ "json"; "table" ] ~default_fmt:"json" ~cmd:"r" args in
  let root = current_root () in
  let (lm, _, ev, ck) = load_and_evaluate ~root ~fast ~slug_opt ~branch_opt () in
  if fmt = "table" then (print_string (Quest_map.render_table_rollup ev); 0)
  else (Render.print_verdict ~skip_version_check:fast ~fmt:"json" (Quest_map.rollup_json ~path:lm.lm_path ev ck); 0)

let do_diagram args =
  let (slug_opt, branch_opt, fmt, _) =
    parse_target_flags ~allowed_fmts:[ "ascii"; "mermaid"; "json" ] ~default_fmt:"ascii" ~cmd:"diagram" args in
  let root = current_root () in
  let (lm, _, ev, ck) = load_and_evaluate ~root ~slug_opt ~branch_opt () in
  let generated_at = now_ts () in
  let ascii = Quest_map.render_ascii ~generated_at ev in
  let mermaid = Quest_map.render_mermaid ~generated_at ev in
  match fmt with
  | "ascii" -> print_string ascii; 0
  | "mermaid" -> print_string mermaid; 0
  | _ ->
      let payload = `Assoc [
        ("ok", `Bool true);
        ("map", `String lm.lm_slug);
        ("generated_at", `String generated_at);
        ("ascii", `String ascii);
        ("mermaid", `String mermaid);
        ("shared_diagrams", Quest_map.shared_diagrams_json lm.lm_spec);
        ("rollup", Quest_map.rollup_json ~path:lm.lm_path ev ck);
      ] in
      Render.print_verdict ~fmt:"json" payload; 0

let do_check args =
  let (slug_opt, branch_opt, fmt, _) =
    parse_target_flags ~allowed_fmts:[ "json"; "table" ] ~default_fmt:"json" ~cmd:"check" args in
  let root = current_root () in
  let (lm, _, _, ck) = load_and_evaluate ~root ~slug_opt ~branch_opt () in
  if fmt = "table" then print_string (Quest_map.render_table_check ~map_id:lm.lm_slug ck)
  else Render.print_verdict ~fmt:"json" (Quest_map.check_json ~map_id:lm.lm_slug ck);
  if ck.ck_ok then 0 else 1

let do_wave args =
  let (slug_opt, branch_opt, fmt, _) =
    parse_target_flags ~allowed_fmts:[ "json"; "table" ] ~default_fmt:"json" ~cmd:"wave" args in
  let root = current_root () in
  let (lm, facts, _, _) = load_and_evaluate ~root ~slug_opt ~branch_opt () in
  let wp = Quest_map.wave_plan lm.lm_spec facts in
  if fmt = "table" then print_string (Quest_map.render_table_wave wp)
  else Render.print_verdict ~fmt:"json" (Quest_map.wave_plan_json wp);
  if wp.wp_ok then 0 else 1

let decider_is_human () =
  match Sys.getenv_opt "BP3_DECIDER" with
  | Some "human" -> true
  | _ -> false

let current_decider () =
  match Sys.getenv_opt "BP3_DECIDER" with
  | Some s when String.trim s <> "" -> String.trim s
  | _ -> "agent"

type write_flags = {
  wf_slug : string option;
  wf_branch : string option;
  wf_quest : string option;
  wf_commit : string option;
  wf_wave : int option;
  wf_reason : string option;
}

let parse_write_flags ~cmd ~allowed args : (write_flags, cli_err) result =
  let init = {
    wf_slug = None; wf_branch = None; wf_quest = None;
    wf_commit = None; wf_wave = None; wf_reason = None;
  } in
  let allow flag = List.mem flag allowed in
  let rec loop acc = function
    | [] -> Ok acc
    | ("--branch" as f) :: v :: rest when allow f ->
        if acc.wf_branch <> None then cli_usage "duplicate flag --branch"
        else loop { acc with wf_branch = Some v } rest
    | ("--quest" as f) :: v :: rest when allow f ->
        if acc.wf_quest <> None then cli_usage "duplicate flag --quest"
        else loop { acc with wf_quest = Some v } rest
    | ("--commit" as f) :: v :: rest when allow f ->
        if acc.wf_commit <> None then cli_usage "duplicate flag --commit"
        else loop { acc with wf_commit = Some v } rest
    | ("--wave" as f) :: v :: rest when allow f ->
        if acc.wf_wave <> None then cli_usage "duplicate flag --wave"
        else
          (match int_of_string_opt v with
           | Some n when n >= 1 -> loop { acc with wf_wave = Some n } rest
           | _ -> cli_usage ("--wave must be a positive integer: " ^ v))
    | ("--reason" as f) :: v :: rest when allow f ->
        if acc.wf_reason <> None then cli_usage "duplicate flag --reason"
        else loop { acc with wf_reason = Some v } rest
    | [ f ] when allow f -> cli_usage (f ^ " needs a value")
    | f :: _ when String.length f > 0 && f.[0] = '-' ->
        cli_usage ("unknown flag in bp3 map " ^ cmd ^ ": " ^ f)
    | pos :: rest ->
        if acc.wf_slug <> None then
          cli_usage ("unexpected extra positional in bp3 map " ^ cmd ^ ": " ^ pos)
        else loop { acc with wf_slug = Some pos } rest in
  loop init args

let require_opt ~msg = function
  | Some v -> Ok v
  | None -> cli_usage msg

let require_non_empty_reason_r ~cmd = function
  | Some r when String.trim r <> "" -> Ok (String.trim r)
  | _ -> cli_usage ("bp3 map " ^ cmd ^ " requires --reason <text>")

let require_quest_in_map_r (lm : loaded_map) quest : (unit, cli_err) result =
  if List.exists (fun (q : Quest_map.map_quest_spec) -> q.q_slug = quest) lm.lm_spec.quests then Ok ()
  else cli_not_found "quest" quest

let resolve_commit_r raw_commit : (string, cli_err) result =
  match resolve_commit raw_commit with
  | Some sha -> Ok sha
  | None -> cli_not_found "commit" raw_commit

let do_start_r args : (int, cli_err) result =
  let* fl = parse_write_flags ~cmd:"start" ~allowed:[ "--branch"; "--reason" ] args in
  let* slug = require_opt ~msg:"bp3 map start requires <slug>" fl.wf_slug in
  let root = current_root () in
  let* lm = load_map_by_slug_r ~root slug in
  let* () =
    if lm.lm_spec.status = Quest_map.Map_landed || lm.lm_spec.status = Quest_map.Map_canceled then
      Map_store.illegal_map_edge_r ~slug ~status:lm.lm_spec.status ~edge:"start"
    else Ok () in
  let branch = Option.value fl.wf_branch ~default:(Layout.map_branch slug) in
  let reason = Option.value fl.wf_reason ~default:"map started" in
  let+ (row, idempotent) =
    Map_store.start_map ~root ~slug ~branch ~decider:(current_decider ()) ~reason in
  let payload = `Assoc [
    ("ok", `Bool true);
    ("map", json_str row.mr_slug);
    ("status", json_str (Quest_map.map_status_to_string row.mr_status));
    ("event", json_str "start");
    ("wave", `Int row.mr_current_wave);
    ("map_branch", json_str row.mr_branch);
    ("idempotent", `Bool idempotent);
  ] in
  Render.print_verdict ~fmt:"json" payload;
  0

let do_unlock_r args : (int, cli_err) result =
  let* fl = parse_write_flags ~cmd:"unlock" ~allowed:[ "--quest"; "--reason" ] args in
  let* slug = require_opt ~msg:"bp3 map unlock requires <slug>" fl.wf_slug in
  let* quest = require_opt ~msg:"bp3 map unlock requires --quest <slug>" fl.wf_quest in
  let* reason = require_non_empty_reason_r ~cmd:"unlock" fl.wf_reason in
  let* () =
    if decider_is_human () then Ok ()
    else
      cli_error Names.e_human_required
        (`Assoc [ ("map", json_str slug); ("quest", json_str quest); ("edge", json_str "unlock") ])
        "Unlocking a manual quest requires a human decision (BP3_DECIDER=human)." 1 in
  let root = current_root () in
  let* lm = load_map_by_slug_r ~root slug in
  let* () = require_quest_in_map_r lm quest in
  let+ row = Map_store.unlock_quest ~root ~slug ~quest ~decider:"human" ~reason in
  let payload = `Assoc [
    ("ok", `Bool true);
    ("map", json_str row.mr_slug);
    ("status", json_str (Quest_map.map_status_to_string row.mr_status));
    ("event", json_str "quest_unlocked");
    ("wave", `Int row.mr_current_wave);
    ("quest", json_str quest);
  ] in
  Render.print_verdict ~fmt:"json" payload;
  0

let do_merged_r args : (int, cli_err) result =
  let* fl = parse_write_flags ~cmd:"merged" ~allowed:[ "--quest"; "--commit"; "--reason" ] args in
  let* slug = require_opt ~msg:"bp3 map merged requires <slug>" fl.wf_slug in
  let* quest = require_opt ~msg:"bp3 map merged requires --quest <slug>" fl.wf_quest in
  let* raw_commit = require_opt ~msg:"bp3 map merged requires --commit <sha>" fl.wf_commit in
  let* reason = require_non_empty_reason_r ~cmd:"merged" fl.wf_reason in
  let root = current_root () in
  let* lm = load_map_by_slug_r ~root slug in
  let* () = require_quest_in_map_r lm quest in
  let* commit_sha = resolve_commit_r raw_commit in
  let+ row =
    Map_store.record_merged ~root ~slug ~quest ~commit_sha ~decider:(current_decider ()) ~reason in
  let payload = `Assoc [
    ("ok", `Bool true);
    ("map", json_str row.mr_slug);
    ("status", json_str (Quest_map.map_status_to_string row.mr_status));
    ("event", json_str "quest_merged");
    ("wave", `Int row.mr_current_wave);
    ("quest", json_str quest);
    ("commit", json_str commit_sha);
  ] in
  Render.print_verdict ~fmt:"json" payload;
  0

let do_wave_pass_r args : (int, cli_err) result =
  let* fl = parse_write_flags ~cmd:"wave-pass" ~allowed:[ "--wave"; "--commit"; "--reason" ] args in
  let* slug = require_opt ~msg:"bp3 map wave-pass requires <slug>" fl.wf_slug in
  let* wave = require_opt ~msg:"bp3 map wave-pass requires --wave <N>" fl.wf_wave in
  let* raw_commit = require_opt ~msg:"bp3 map wave-pass requires --commit <sha>" fl.wf_commit in
  let* reason = require_non_empty_reason_r ~cmd:"wave-pass" fl.wf_reason in
  let root = current_root () in
  let* _ = load_map_by_slug_r ~root slug in
  let* commit_sha = resolve_commit_r raw_commit in
  let+ row =
    Map_store.record_wave_pass ~root ~slug ~wave ~commit_sha ~decider:(current_decider ()) ~reason in
  let payload = `Assoc [
    ("ok", `Bool true);
    ("map", json_str row.mr_slug);
    ("status", json_str (Quest_map.map_status_to_string row.mr_status));
    ("event", json_str "wave_pass");
    ("wave", `Int wave);
    ("next_wave", `Int row.mr_current_wave);
    ("commit", json_str commit_sha);
  ] in
  Render.print_verdict ~fmt:"json" payload;
  0

let do_cancel_r args : (int, cli_err) result =
  let* fl = parse_write_flags ~cmd:"cancel" ~allowed:[ "--reason" ] args in
  let* slug = require_opt ~msg:"bp3 map cancel requires <slug>" fl.wf_slug in
  let* reason = require_non_empty_reason_r ~cmd:"cancel" fl.wf_reason in
  let root = current_root () in
  let* lm = load_map_by_slug_r ~root slug in
  let map_branch = resolve_map_branch ~root ~slug None in
  let facts = collect_facts_with ~fast:true ~root ~spec:lm.lm_spec ~map_branch in
  let ev = Quest_map.evaluate lm.lm_spec facts in
  let any_blocked =
    List.exists (fun (lq : Quest_map.live_quest) -> lq.lq_status = Quest_map.Blocked) ev.ev_quests in
  let* () =
    if any_blocked && not (decider_is_human ()) then
      cli_error Names.e_human_required
        (`Assoc [ ("map", json_str slug); ("edge", json_str "cancel") ])
        "A quest in this map is blocked; canceling requires a human decision (BP3_DECIDER=human)." 1
    else Ok () in
  let+ row = Map_store.cancel_map ~root ~slug ~decider:(current_decider ()) ~reason in
  let payload = `Assoc [
    ("ok", `Bool true);
    ("map", json_str row.mr_slug);
    ("status", json_str (Quest_map.map_status_to_string row.mr_status));
    ("event", json_str "cancel");
    ("wave", `Int row.mr_current_wave);
  ] in
  Render.print_verdict ~fmt:"json" payload;
  0

let run = function
  | [] -> print_string help_map; 0
  | h :: _ when is_help h -> print_string help_map; 0
  | ("list" | "ls") :: rest when List.exists is_help rest -> print_string help_map; 0
  | ("list" | "ls") :: rest -> do_list rest
  | ("r" | "read") :: rest when List.exists is_help rest -> print_string help_map; 0
  | ("r" | "read") :: rest -> do_read rest
  | "diagram" :: rest when List.exists is_help rest -> print_string help_map; 0
  | "diagram" :: rest -> do_diagram rest
  | "check" :: rest when List.exists is_help rest -> print_string help_map; 0
  | "check" :: rest -> do_check rest
  | "wave" :: rest when List.exists is_help rest -> print_string help_map; 0
  | "wave" :: rest -> do_wave rest
  | "start" :: rest when List.exists is_help rest -> print_string help_map; 0
  | "start" :: rest -> unwrap_cli_result (do_start_r rest)
  | "unlock" :: rest when List.exists is_help rest -> print_string help_map; 0
  | "unlock" :: rest -> unwrap_cli_result (do_unlock_r rest)
  | "merged" :: rest when List.exists is_help rest -> print_string help_map; 0
  | "merged" :: rest -> unwrap_cli_result (do_merged_r rest)
  | "wave-pass" :: rest when List.exists is_help rest -> print_string help_map; 0
  | "wave-pass" :: rest -> unwrap_cli_result (do_wave_pass_r rest)
  | "cancel" :: rest when List.exists is_help rest -> print_string help_map; 0
  | "cancel" :: rest -> unwrap_cli_result (do_cancel_r rest)
  | sub :: _ -> usage ("unknown bp3 map verb: " ^ sub ^ " (expected list|ls, r|read, diagram, check, wave, start, unlock, merged, wave-pass, cancel)")
