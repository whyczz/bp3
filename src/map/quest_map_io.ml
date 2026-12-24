(* quest_map_io — git/filesystem/SQLite adapter and CLI runner for
   `bp3 map list|ls|r|read|diagram|check|wave|start|unlock|merged|wave-pass|cancel`.
   Read verbs never write git refs, SQLite, or working-tree files; write verbs
   mutate SQLite maps/map_events while keeping map.json strictly read-only. *)

open Gitx
open Syntax.Result_syntax

type map_source =
  | Checkout
  | Ref of string
  | File of string

type loaded_map = {
  lm_slug : string;
  lm_path : string;        (* repo-relative path or explicit --file path *)
  lm_source : string;      (* checkout:<rel> | branch:<ref>:<rel> | file:<path> *)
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

let parse_map_file_r ~dir_slug ~rel_path ~source raw : (loaded_map, cli_err) result =
  match Quest_map.parse_string raw with
  | Error errs ->
      cli_error Names.e_invalid_spec
        (`Assoc [ ("file", json_str rel_path);
                  ("errors", `List (List.map json_str errs)) ])
        ("Invalid map spec " ^ rel_path ^ ": " ^ String.concat "; " errs) 1
  | Ok spec ->
      (match dir_slug with
       | Some expected when spec.id <> expected ->
           cli_error Names.e_invalid_spec
             (`Assoc [ ("file", json_str rel_path);
                       ("folder", json_str expected);
                       ("id", json_str spec.id) ])
             (Printf.sprintf "Map id %S does not match expected slug %S in %s" spec.id expected rel_path) 1
       | _ ->
           Ok { lm_slug = spec.id; lm_path = rel_path; lm_source = source; lm_spec = spec; lm_raw = raw })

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

let resolve_active_slug_r ~root : (string, cli_err) result =
  let* active = Map_store.list_active_maps ~root in
  match active with
  | [ r ] -> Ok r.Map_store.mr_slug
  | [] ->
      cli_error Names.e_not_found
        (`Assoc [ ("maps_dir", json_str Layout.maps_dir) ])
        "No active map in bp3.sqlite; run `bp3 map start <slug>`." 2
  | rs ->
      let ids = List.map (fun r -> r.Map_store.mr_slug) rs in
      cli_error Names.e_ambiguous_map
        (`Assoc [ ("maps", `List (List.map json_str ids)) ])
        ("Multiple active maps found (" ^ String.concat ", " ids ^ "); pass <slug> explicitly.") 2

let load_map_from_source_r ~root ~slug_opt ~source : (loaded_map, cli_err) result =
  match source with
  | Checkout ->
      let* slug =
        match slug_opt with
        | Some s -> Ok s
        | None -> resolve_active_slug_r ~root in
      let rel = rel_map_path slug in
      let abs = Filename.concat root rel in
      (match read_file_opt abs with
       | None -> cli_not_found "map" slug
       | Some raw ->
           parse_map_file_r ~dir_slug:(Some slug) ~rel_path:rel
             ~source:("checkout:" ^ rel) raw)
  | Ref br ->
      let* () =
        match resolve_commit br with
        | Some _ -> Ok ()
        | None -> cli_not_found "branch" br in
      let* slug =
        match slug_opt with
        | Some s -> Ok s
        | None -> resolve_active_slug_r ~root in
      let rel = rel_map_path slug in
      (match git_show_opt br rel with
       | None ->
           cli_error Names.e_not_found
             (`Assoc [ ("map", json_str slug);
                       ("branch", json_str br);
                       ("path", json_str rel) ])
             (Printf.sprintf "Map %s not found on ref %s (%s)." slug br rel) 2
       | Some raw ->
           parse_map_file_r ~dir_slug:(Some slug) ~rel_path:rel
             ~source:("branch:" ^ br ^ ":" ^ rel) raw)
  | File path ->
      let abs = if Filename.is_relative path then Filename.concat root path else path in
      (match read_file_opt abs with
       | None -> cli_not_found "file" path
       | Some raw ->
           parse_map_file_r ~dir_slug:slug_opt ~rel_path:path
             ~source:("file:" ^ path) raw)

let load_map_by_slug_r ~root slug : (loaded_map, cli_err) result =
  load_map_from_source_r ~root ~slug_opt:(Some slug) ~source:Checkout

let load_map_by_slug ~root slug =
  unwrap_cli_result (load_map_by_slug_r ~root slug)

let load_map_from_ref_r ~root ~slug ref_opt : (loaded_map, cli_err) result =
  let source = match ref_opt with Some br -> Ref br | None -> Checkout in
  load_map_from_source_r ~root ~slug_opt:(Some slug) ~source

let load_map_from_ref ~root ~slug ref_opt =
  unwrap_cli_result (load_map_from_ref_r ~root ~slug ref_opt)

let discover_maps ~root =
  List.map (load_map_by_slug ~root) (discover_map_dirs root)

let resolve_map_branch_r ~root ~slug branch_opt : (string option, cli_err) result =
  match branch_opt with
  | Some br ->
      (match resolve_commit br with
       | Some _ -> Ok (Some br)
       | None -> cli_not_found "branch" br)
  | None ->
      let* row_opt = Map_store.get_map ~root slug in
      let candidate =
        match row_opt with
        | Some r when r.Map_store.mr_branch <> "" -> r.mr_branch
        | _ -> Layout.map_branch slug in
      (match ref_tip ("refs/heads/" ^ candidate) with
       | Some _ -> Ok (Some candidate)
       | None ->
           (match resolve_commit candidate with
            | Some _ -> Ok (Some candidate)
            | None -> Ok None))

let resolve_map_branch ~root ~slug branch_opt =
  unwrap_cli_result (resolve_map_branch_r ~root ~slug branch_opt)

let resolve_target_branch ~root : string option =
  let configured =
    match Backpack.load_opt root with
    | Ok (Some cfg) ->
        (match cfg.Backpack.release_target with
         | Some t when String.trim t <> "" -> Some (String.trim t)
         | _ -> None)
    | Ok None | Error _ -> None in
  let candidates =
    match configured with
    | Some t -> [ t ]
    | None -> [ "master"; "main" ] in
  List.find_opt
    (fun br ->
      ref_tip ("refs/heads/" ^ br) <> None || resolve_commit br <> None)
    candidates

(* ---------- live quest & icebox readers ---------- *)

let read_quest_fm_status ~root ?(artifact_ref = None) ~map_branch slug =
  let rel_json = Layout.quest_dir slug ^ "/" ^ Layout.quest_json_file in
  match artifact_ref with
  | Some br -> Quest_spec.resolve_status_json (git_show_opt br rel_json)
  | None ->
      let disk_status =
        Quest_spec.resolve_status_json (read_file_opt (Filename.concat root rel_json)) in
      (match disk_status with
       | Some "landed" -> Some "landed"
       | _ ->
           (match map_branch with
            | Some br ->
                (match Quest_spec.resolve_status_json (git_show_opt br rel_json) with
                 | Some _ as s -> s
                 | None -> disk_status)
            | None -> disk_status))

let has_quest_json_file ~root ?(artifact_ref = None) slug =
  let rel = Layout.quest_dir slug ^ "/" ^ Layout.quest_json_file in
  match artifact_ref with
  | Some br -> git_show_opt br rel <> None
  | None ->
      let p = Filename.concat root rel in
      Sys.file_exists p && not (Sys.is_directory p)

let has_quest_files ~root ?(artifact_ref = None) slug =
  has_quest_json_file ~root ~artifact_ref slug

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

let reconcile_stacked_status ~map_branch ~target_branch ~(ledger : ledger_summary) ~fm_status =
  Quest_map.reconcile_stacked_status
    ~all_ancestors_of:(fun commits br -> List.for_all (fun sha -> is_ancestor sha br) commits)
    ~map_branch ~target_branch
    ~rollup:ledger.ls_rollup
    ~landed_commits:ledger.ls_landed_commits
    ~promoted:ledger.ls_promoted
    ~fm_status

let resolve_quest_status ~root ?(artifact_ref = None) ~map_branch ~target_branch ~has_icebox slug =
  let fm_status = read_quest_fm_status ~root ~artifact_ref ~map_branch slug in
  let has_files = has_quest_files ~root ~artifact_ref slug in
  let ledger = read_quest_ledger slug in
  let counts = Option.map (fun l -> l.ls_counts) ledger in
  let st =
    match fm_status with
    | Some "canceled" -> Quest_map.Canceled
    | Some "landed" -> Quest_map.Landed
    | _ ->
        (match ledger with
         | Some l -> reconcile_stacked_status ~map_branch ~target_branch ~ledger:l ~fm_status
         | None ->
             if has_files then Quest_map.Proposed
             else if has_icebox then Quest_map.Icebox
             else Quest_map.Planned) in
  (st, counts)

let read_quest_spec_opt ~root ?(artifact_ref = None) ~map_branch slug =
  let rel = Store.quest_json_path slug in
  let raw_opt =
    match artifact_ref with
    | Some br -> git_show_opt br rel
    | None ->
        (match read_file_opt (Filename.concat root rel) with
         | Some _ as hit -> hit
         | None -> Option.bind map_branch (fun br -> git_show_opt br rel)) in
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

let resolve_dep_ref ~root ?(artifact_ref = None) ~map_branch ~target_branch dep =
  match Dep_ref.parse dep with
  | Error _ -> Dep_ref.Unknown_target
  | Ok (Dep_ref.Local slug) ->
      if has_quest_files ~root ~artifact_ref slug || Store.fold_quest slug <> None then
        let (st, _) =
          resolve_quest_status ~root ~artifact_ref ~map_branch ~target_branch ~has_icebox:false slug in
        Dep_ref.Resolved st
      else Dep_ref.Unknown_target
  | Ok (Dep_ref.Cross_repo { repo; slug }) ->
      resolve_cross_repo_ref ~repo ~slug

let resolve_dep_for_chapter ~root dep : Dep_ref.target_status Dep_ref.resolution =
  let target_branch = resolve_target_branch ~root in
  match resolve_dep_ref ~root ~map_branch:None ~target_branch dep with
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

let inspect_desk_merge_at path : Quest_map.desk_merge_state option =
  match Git_discover.discover path with
  | None -> None
  | Some info ->
      let mh_path = Filename.concat info.Git_discover.git_dir "MERGE_HEAD" in
      if not (Git_discover.is_file mh_path) then None
      else
        let merge_head =
          match Git_discover.read_first_line mh_path with
          | Some s when s <> "" -> s
          | _ -> "" in
        if merge_head = "" then None
        else
          let head =
            match Git_discover.read_head info with
            | Some (Git_discover.Branch (_, sha_opt)) -> sha_opt
            | Some (Git_discover.Detached sha) -> Some sha
            | None -> None in
          let out, code = Worktree.git_in path [ "diff"; "--name-only"; "--diff-filter=U" ] in
          let unmerged =
            if code <> 0 || out = "" then []
            else
              String.split_on_char '\n' out
              |> List.map String.trim
              |> List.filter (fun s -> s <> "")
              |> List.sort_uniq String.compare in
          Some {
            Quest_map.dm_desk = path;
            dm_head = head;
            dm_merge_head = merge_head;
            dm_unmerged_files = unmerged;
          }

let inspect_desk_merge ~branch =
  match Worktree.worktrees_holding_branch branch with
  | [ path ] -> inspect_desk_merge_at path
  | _ -> None

let collect_facts_with_r ~fast ~artifact_ref ~root ~spec ~map_branch : (Quest_map.live_facts, cli_err) result =
  let* repo_cfg_opt =
    match Backpack.load_opt root with
    | Ok opt -> Ok opt
    | Error detail ->
        cli_error Names.e_invalid_config
          (`Assoc [("file", json_str Layout.manifest_file); ("detail", json_str detail)])
          ("Invalid " ^ Layout.manifest_file ^ ": " ^ detail) 1 in
  let repo_lc = Option.map (fun (c : Backpack.t) -> c.Backpack.lifecycle) repo_cfg_opt in
  let target_branch = resolve_target_branch ~root in
  let internal_slugs = List.map (fun q -> q.Quest_map.q_slug) spec.Quest_map.quests in
  let read_icebox rel_p =
    match artifact_ref with
    | Some br -> git_show_opt br rel_p
    | None -> read_file_opt (Filename.concat root rel_p) in
  let q_states, n_counts, has_qj, q_specs, missing_ib, promoted_ib, ext_deps =
    List.fold_left
      (fun (qs_acc, nc_acc, hj_acc, sp_acc, mib_acc, pib_acc, ed_acc) (q : Quest_map.map_quest_spec) ->
        let slug = q.q_slug in
        let (st, counts) =
          resolve_quest_status ~root ~artifact_ref ~map_branch ~target_branch
            ~has_icebox:(q.q_icebox <> []) slug in
        let nc_acc = match counts with Some nc -> (slug, nc) :: nc_acc | None -> nc_acc in
        let has_j = has_quest_json_file ~root ~artifact_ref slug in
        let sp_acc =
          match read_quest_spec_opt ~root ~artifact_ref ~map_branch slug with
          | Some qs -> (slug, qs) :: sp_acc
          | None -> sp_acc in
        let mib_acc, pib_acc =
          if (not fast) && q.q_icebox <> [] then
            let miss, prom =
              List.fold_left (fun (m, p) rel_p ->
                match read_icebox rel_p with
                | None -> (rel_p :: m, p)
                | Some text ->
                    let entry = Store.parse_icebox_entry slug text in
                    if entry.promoted <> None then (m, rel_p :: p) else (m, p))
                ([], []) q.q_icebox in
            ((if miss <> [] then (slug, List.rev miss) :: mib_acc else mib_acc),
             (if prom <> [] then (slug, List.rev prom) :: pib_acc else pib_acc))
          else (mib_acc, pib_acc) in
        let ed_acc =
          List.fold_left (fun acc d ->
            if not (List.mem d internal_slugs) && not (List.mem d acc) then d :: acc else acc)
            ed_acc q.q_depends_on in
        ((slug, st) :: qs_acc, nc_acc, (slug, has_j) :: hj_acc, sp_acc, mib_acc, pib_acc, ed_acc))
      ([], [], [], [], [], [], []) spec.quests in
  let ext_states =
    List.map (fun dep ->
      (dep, resolve_dep_ref ~root ~artifact_ref ~map_branch ~target_branch dep)) (List.rev ext_deps) in
  let* runtime_row = Map_store.get_map ~root spec.Quest_map.id in
  let+ map_events = Map_store.list_events ~root spec.Quest_map.id in
  let merge_verified =
    match map_branch with
    | None -> []
    | Some br ->
        map_events
        |> List.filter_map (fun (e : Quest_map.map_event) ->
             if e.me_edge = "quest_merged" || e.me_edge = "wave_pass" then e.me_commit_sha else None)
        |> List.sort_uniq String.compare
        |> List.map (fun sha -> (sha, is_ancestor sha br)) in
  let desk_merge =
    if fast then None
    else
      match map_branch with
      | Some br -> inspect_desk_merge ~branch:br
      | None -> None in
  {
    Quest_map.lf_quest_states = List.rev q_states;
    lf_external_states = ext_states;
    lf_node_counts = List.rev n_counts;
    lf_has_quest_json = List.rev has_qj;
    lf_quest_specs = List.rev q_specs;
    lf_repo_lifecycle = repo_lc;
    lf_missing_icebox = List.rev missing_ib;
    lf_promoted_icebox = List.rev promoted_ib;
    lf_map_branch = map_branch;
    lf_runtime_status = Option.map (fun r -> r.Map_store.mr_status) runtime_row;
    lf_current_wave = Option.map (fun r -> r.Map_store.mr_current_wave) runtime_row;
    lf_map_events = map_events;
    lf_merge_verified = merge_verified;
    lf_desk_merge = desk_merge;
  }

let collect_facts_with ~fast ~root ~spec ~map_branch =
  unwrap_cli_result (collect_facts_with_r ~fast ~artifact_ref:None ~root ~spec ~map_branch)

let collect_facts ~root ~spec ~map_branch =
  collect_facts_with ~fast:false ~root ~spec ~map_branch

let load_and_evaluate_r ~root ~fast ~slug_opt ~source
    : (loaded_map * Quest_map.live_facts * Quest_map.eval_result * Quest_map.check_result, cli_err) result =
  let* lm = load_map_from_source_r ~root ~slug_opt ~source in
  let artifact_ref =
    match source with
    | Ref br -> Some br
    | Checkout | File _ -> None in
  let* map_branch = resolve_map_branch_r ~root ~slug:lm.lm_slug None in
  let+ facts = collect_facts_with_r ~fast ~artifact_ref ~root ~spec:lm.lm_spec ~map_branch in
  let ev = Quest_map.evaluate lm.lm_spec facts in
  let ck =
    if fast then
      { Quest_map.ck_ok = true; ck_errors = []; ck_warnings = []; ck_waves = ev.Quest_map.ev_waves }
    else Quest_map.check lm.lm_spec facts in
  (lm, facts, ev, ck)

(* ---------- CLI dispatch ---------- *)

let help_map =
  "bp3 map - multi-quest chains, SQLite active map FSM, parallel waves, and conflict checks:\n\
  bp3 map list|ls [--format json|table|list]                                        list all maps under docs/maps/\n\
  bp3 map r|read [<slug>] [--branch <ref> | --file <path>] [--format json|table] [--fast]  live rollup + waves (auto-picks sole SQLite active map)\n\
  bp3 map diagram [<slug>] [--branch <ref> | --file <path>] [--format ascii|mermaid|json]  generated DAG diagram\n\
  bp3 map check [<slug>] [--branch <ref> | --file <path>] [--format json|table]     validate acyclicity, refs, merge drift, and same-wave owns overlaps\n\
  bp3 map wave [<slug>] [--branch <ref> | --file <path>] [--format json|table]      current members, unrecorded integrations and ready_for_gate\n\
  bp3 map start <slug> [--branch <ref>]                                             activate map in bp3.sqlite (idempotent; keeps map.json read-only)\n\
  bp3 map unlock <slug> --quest <q> --reason \"...\"                                  unlock a manual quest (requires BP3_DECIDER=human)\n\
  bp3 map merged <slug> --quest <q> --commit <sha> --reason \"...\"                   record quest merge commit on map/<slug>\n\
  bp3 map wave-pass <slug> --wave <N> --commit <sha> [--skip-verify] --reason \"...\" pass a complete wave at clean verified map HEAD (exact retries are no-ops; --skip-verify requires owner auth)\n\
  bp3 map cancel <slug> --reason \"...\"                                              cancel active map in bp3.sqlite (BP3_DECIDER=human if any quest blocked)\n\
  bp3 map -h | --help\n\n\
Exit codes:\n\
  0  ok (or check/wave clean)\n\
  1  spec/check/FSM error (E_INVALID_SPEC, E_CYCLE, E_OWNS_OVERLAP, E_ILLEGAL_EDGE, E_HUMAN_REQUIRED, ...)\n\
  2  usage, not-found, or ambiguous active map (E_USAGE, E_NOT_FOUND, E_AMBIGUOUS_MAP)\n"

let is_help = function "-h" | "--help" -> true | _ -> false

let parse_list_flags ?(stdout_is_tty = Db.stdout_is_tty ()) args =
  let rec loop fmt_opt args =
    match Db.split_opt_value "--format" args with
    | Some (Error msg) -> usage msg
    | Some (Ok (v, rest)) ->
        if fmt_opt <> None then usage "duplicate flag --format";
        loop (Some v) rest
    | None -> (
        match args with
        | [] ->
            (match Db.resolve_format ~allowed:[ "json"; "table"; "list" ] ~stdout_is_tty fmt_opt with
             | Ok fmt -> fmt
             | Error msg -> usage msg)
        | other :: _ -> usage ("unexpected argument in bp3 map list: " ^ other)) in
  loop None args

let parse_target_flags ?(allow_fast = false) ?(default_tty = "table") ?(default_pipe = "json")
    ~allowed_fmts ~cmd args =
  let rec loop slug branch file fmt_opt fast args =
    match Db.split_opt_value "--format" args with
    | Some (Error msg) -> usage msg
    | Some (Ok (v, rest)) ->
        if fmt_opt <> None then usage "duplicate flag --format";
        loop slug branch file (Some v) fast rest
    | None -> (
        match args with
        | [] ->
            let fmt =
              match
                Db.resolve_format ~default_tty ~default_pipe ~allowed:allowed_fmts
                  ~stdout_is_tty:(Db.stdout_is_tty ()) fmt_opt
              with
              | Ok f -> f
              | Error msg -> usage msg in
            let source =
              match branch, file with
              | Some _, Some _ -> usage "--branch and --file are mutually exclusive"
              | Some b, None -> Ref b
              | None, Some p -> File p
              | None, None -> Checkout in
            (slug, source, fmt, fast)
        | "--fast" :: rest ->
            if not allow_fast then usage ("--fast is only supported on bp3 map r|read (not " ^ cmd ^ ")");
            if fast then usage "duplicate flag --fast";
            loop slug branch file fmt_opt true rest
        | "--branch" :: b :: rest ->
            if branch <> None then usage "duplicate flag --branch";
            loop slug (Some b) file fmt_opt fast rest
        | [ "--branch" ] -> usage "--branch needs a value"
        | "--file" :: p :: rest ->
            if file <> None then usage "duplicate flag --file";
            loop slug branch (Some p) fmt_opt fast rest
        | [ "--file" ] -> usage "--file needs a value"
        | f :: _ when String.length f > 0 && f.[0] = '-' ->
            usage ("unknown flag in bp3 map " ^ cmd ^ ": " ^ f)
        | pos :: rest ->
            if slug <> None then usage ("unexpected extra positional in bp3 map " ^ cmd ^ ": " ^ pos);
            loop (Some pos) branch file fmt_opt fast rest) in
  loop None None None None false args

let do_list args =
  let fmt = parse_list_flags args in
  let root = current_root () in
  let maps = discover_maps ~root in
  if fmt = "list" then begin
    print_string (Db.format_list (List.map (fun lm -> lm.lm_slug) maps));
    0
  end else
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
    print_string (Db.format_table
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
  let (slug_opt, source, fmt, fast) =
    parse_target_flags ~allow_fast:true ~allowed_fmts:[ "json"; "table" ] ~cmd:"r" args in
  let root = current_root () in
  let (lm, _, ev, ck) = unwrap_cli_result (load_and_evaluate_r ~root ~fast ~slug_opt ~source) in
  if fmt = "table" then (print_string (Quest_map.render_table_rollup ev); 0)
  else
    (Render.print_verdict ~skip_version_check:fast ~fmt:"json"
       (Quest_map.rollup_json ~source:lm.lm_source ~path:lm.lm_path ev ck); 0)

let do_diagram args =
  let (slug_opt, source, fmt, _) =
    parse_target_flags ~default_tty:"ascii" ~default_pipe:"ascii"
      ~allowed_fmts:[ "ascii"; "mermaid"; "json" ] ~cmd:"diagram" args in
  let root = current_root () in
  let (lm, _, ev, ck) = unwrap_cli_result (load_and_evaluate_r ~root ~fast:false ~slug_opt ~source) in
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
        ("rollup", Quest_map.rollup_json ~source:lm.lm_source ~path:lm.lm_path ev ck);
      ] in
      Render.print_verdict ~fmt:"json" payload; 0

let do_check args =
  let (slug_opt, source, fmt, _) =
    parse_target_flags ~allowed_fmts:[ "json"; "table" ] ~cmd:"check" args in
  let root = current_root () in
  let (lm, _, _, ck) = unwrap_cli_result (load_and_evaluate_r ~root ~fast:false ~slug_opt ~source) in
  let digest = Quest_map.graph_digest lm.lm_spec in
  if fmt = "table" then
    print_string (Quest_map.render_table_check ~source:lm.lm_source ~graph_digest:digest ~map_id:lm.lm_slug ck)
  else
    Render.print_verdict ~fmt:"json"
      (Quest_map.check_json ~source:lm.lm_source ~graph_digest:digest ~map_id:lm.lm_slug ck);
  if ck.ck_ok then 0 else 1

let do_wave args =
  let (slug_opt, source, fmt, _) =
    parse_target_flags ~allowed_fmts:[ "json"; "table" ] ~cmd:"wave" args in
  let root = current_root () in
  let (lm, facts, _, _) = unwrap_cli_result (load_and_evaluate_r ~root ~fast:false ~slug_opt ~source) in
  let wp = Quest_map.wave_plan lm.lm_spec facts in
  let digest = Quest_map.graph_digest lm.lm_spec in
  if fmt = "table" then print_string (Quest_map.render_table_wave wp)
  else
    Render.print_verdict ~fmt:"json"
      (Quest_map.wave_plan_json ~source:lm.lm_source ~graph_digest:digest wp);
  if wp.wp_ok then 0 else 1

let decider_is_human () =
  match Db.getenv_opt "BP3_DECIDER" with
  | Some "human" -> true
  | _ -> false

let decider_can_skip_verify () =
  match Db.getenv_opt "BP3_DECIDER" with
  | Some ("human" | "human-lgtm-from-llm-session") -> true
  | _ -> false

let current_decider () =
  match Db.getenv_opt "BP3_DECIDER" with
  | Some s when String.trim s <> "" -> String.trim s
  | _ -> "agent"

type write_flags = {
  wf_slug : string option;
  wf_branch : string option;
  wf_quest : string option;
  wf_commit : string option;
  wf_wave : int option;
  wf_reason : string option;
  wf_skip_verify : bool;
}

let parse_write_flags ~cmd ~allowed args : (write_flags, cli_err) result =
  let init = {
    wf_slug = None; wf_branch = None; wf_quest = None;
    wf_commit = None; wf_wave = None; wf_reason = None;
    wf_skip_verify = false;
  } in
  let allow flag = List.mem flag allowed in
  let rec loop acc = function
    | [] -> Ok acc
    | ("--skip-verify" as f) :: rest when allow f ->
        if acc.wf_skip_verify then cli_usage "duplicate flag --skip-verify"
        else loop { acc with wf_skip_verify = true } rest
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

(* Always validate writes against the committed integration book, even
   when the caller is in the main checkout. *)
let checkpoint_plan ~root ~slug =
  let* branch = resolve_map_branch_r ~root ~slug None in
  match branch with
  | None -> cli_not_found "map branch" slug
  | Some branch ->
      let* tip = resolve_commit_r ("refs/heads/" ^ branch) in
      let* lm, facts, _, checks =
        load_and_evaluate_r ~root ~fast:false ~slug_opt:(Some slug) ~source:(Ref tip) in
      if List.exists (fun d -> d.Quest_map.d_code = Names.e_stale_world) checks.ck_errors then
        cli_error Names.e_stale_world (`Assoc [ "branch", json_str branch ])
          "Previously passed commit missing from map history. Reconcile before continuing." 1
      else Ok (tip, facts.lf_map_events, Quest_map.wave_plan lm.lm_spec facts)

(* Do not reuse the tip cache across the transaction boundary. *)
let check_tip ~branch ~tip =
  let current =
    match Git_discover.discover (current_root ()) with
    | Some info -> (
        match Git_discover.resolve_branch info branch with
        | Some sha -> Some sha
        | None when Sys.file_exists (Filename.concat info.common_dir "reftable") -> (
            match git_out [ "rev-parse"; "--verify"; "refs/heads/" ^ branch ] with
            | sha, 0 when sha <> "" -> Some sha
            | _ -> None)
        | None -> None)
    | None -> None
  in
  match current with
  | Some sha when sha = tip -> Ok ()
  | _ -> cli_error Names.e_stale_world (`Assoc [ "branch", json_str branch ])
           "Integration branch moved. Re-read the wave and rerun verification." 1

(* Check before creating a quest or worktree; bind the post-prepare event
   to that same plan. A legacy early desk is not proof of wave membership. *)
let prepare_quest_start ~root ~slug ~quest =
  let* row = Map_store.get_map ~root slug in
  match row with
  | None -> Ok (fun () -> Ok ())
  | Some r when r.mr_status <> Quest_map.Map_active ->
      Map_store.illegal_map_edge_r ~slug ~status:r.mr_status ~edge:"quest_started"
  | Some r ->
      let* tip, events, plan = checkpoint_plan ~root ~slug in
      let verify branch =
        if branch <> Layout.map_branch slug || not (List.mem quest plan.wp_members)
           || List.exists (fun it -> it.Quest_map.wl_slug = quest) plan.wp_manual_ready then
          cli_error Names.e_not_ready
            (`Assoc [ "quest", json_str quest; "map", json_str slug; "wave", `Int plan.wp_wave ])
            "Prepare only unlocked current wave members. Re-read map wave." 1
        else check_tip ~branch ~tip in
      let+ () = verify r.mr_branch in
      fun () -> Map_store.record_quest_started ~root ~slug ~quest ~wave:plan.wp_wave
                  ~commit_sha:tip ~events ~verify

let check_integration ~quest ~commit_sha ~tip =
  let invalid () =
    cli_error Names.e_not_ready
      (`Assoc [ "quest", json_str quest; "commit", json_str commit_sha ])
      "Require a landed quest and all its commits in the recorded integration on the map branch." 1 in
  match read_quest_ledger quest with
  | Some l when l.ls_rollup = "landed" && is_ancestor commit_sha tip ->
      (match l.ls_landed_commits with
       | [] when commit_sha = tip -> Ok ()
       | [] -> invalid ()
       | commits when List.for_all (fun sha -> is_ancestor sha commit_sha) commits -> Ok ()
       | _ -> invalid ())
  | _ -> invalid ()

let merge_in_progress_err ~branch (dm : Quest_map.desk_merge_state) =
  cli_error Names.e_merge_conflict
    (`Assoc [
      ("branch", json_str branch);
      ("desk", json_str dm.dm_desk);
      ("merge_head", json_str dm.dm_merge_head);
      ("unmerged_files", `List (List.map json_str dm.dm_unmerged_files));
    ])
    "Unfinished merge in map desk; finish resolving conflicts and commit, or run git merge --abort." 1

let check_desk_clean_for_merge ~branch =
  match Worktree.worktrees_holding_branch branch with
  | [ path ] -> (
      match inspect_desk_merge_at path with
      | Some dm -> merge_in_progress_err ~branch dm
      | None -> (
          match Worktree.git_in path [ "status"; "--porcelain" ] with
          | "", 0 -> Ok ()
          | _ ->
              cli_error Names.e_dirty_tree
                (`Assoc [ ("branch", json_str branch); ("desk", json_str path) ])
                "Clean the map desk before recording quest_merged." 1))
  | _ -> Ok ()

let check_gate_head ~branch ~tip ~commit_sha =
  let facts = `Assoc [ "branch", json_str branch; "commit", json_str commit_sha ] in
  let* () =
    if commit_sha <> tip then
      cli_error Names.e_stale_world facts "Pass must name the verified map branch HEAD." 1
    else
      match Worktree.worktrees_holding_branch branch with
      | [ path ] -> (
          match inspect_desk_merge_at path with
          | Some dm -> merge_in_progress_err ~branch dm
          | None -> (
              match Worktree.git_in path [ "status"; "--porcelain" ] with
              | "", 0 -> Ok ()
              | _ -> cli_error Names.e_dirty_tree facts "Clean the map desk and rerun the gate." 1))
      | _ -> cli_error Names.e_not_ready facts "Require one checked-out integration desk." 1 in
  check_tip ~branch ~tip

let do_merged_r args : (int, cli_err) result =
  let* fl = parse_write_flags ~cmd:"merged" ~allowed:[ "--quest"; "--commit"; "--reason" ] args in
  let* slug = require_opt ~msg:"bp3 map merged requires <slug>" fl.wf_slug in
  let* quest = require_opt ~msg:"bp3 map merged requires --quest <slug>" fl.wf_quest in
  let* raw_commit = require_opt ~msg:"bp3 map merged requires --commit <sha>" fl.wf_commit in
  let* reason = require_non_empty_reason_r ~cmd:"merged" fl.wf_reason in
  let root = current_root () in
  let* commit_sha = resolve_commit_r raw_commit in
  let* tip, events, plan = checkpoint_plan ~root ~slug in
  let proof = check_integration ~quest ~commit_sha ~tip in
  let verify branch =
    let* () = check_desk_clean_for_merge ~branch in
    let* () = proof in
    if not (List.mem quest plan.wp_unrecorded)
       || List.exists (fun it -> it.Quest_map.wl_slug = quest) plan.wp_manual_ready then
      cli_error Names.e_not_ready (`Assoc [ "quest", json_str quest ])
        "Only an unlocked, integrated member of the current wave can be recorded." 1
    else check_tip ~branch ~tip in
  let+ row, wave, idempotent =
    Map_store.record_merged ~root ~slug ~quest ~wave:plan.wp_wave ~commit_sha
      ~events ~verify ~decider:(current_decider ()) ~reason in
  let payload = `Assoc [
    ("ok", `Bool true);
    ("map", json_str row.mr_slug);
    ("status", json_str (Quest_map.map_status_to_string row.mr_status));
    ("event", json_str "quest_merged");
    ("idempotent", `Bool idempotent);
    ("wave", `Int wave);
    ("quest", json_str quest);
    ("commit", json_str commit_sha);
  ] in
  Render.print_verdict ~fmt:"json" payload;
  0

let do_wave_pass_r args : (int, cli_err) result =
  let* fl = parse_write_flags ~cmd:"wave-pass" ~allowed:[ "--wave"; "--commit"; "--reason"; "--skip-verify" ] args in
  let* slug = require_opt ~msg:"bp3 map wave-pass requires <slug>" fl.wf_slug in
  let* wave = require_opt ~msg:"bp3 map wave-pass requires --wave <N>" fl.wf_wave in
  let* raw_commit = require_opt ~msg:"bp3 map wave-pass requires --commit <sha>" fl.wf_commit in
  let* reason = require_non_empty_reason_r ~cmd:"wave-pass" fl.wf_reason in
  let* () =
    if fl.wf_skip_verify && not (decider_can_skip_verify ()) then
      cli_error Names.e_human_required
        (`Assoc [ ("map", json_str slug); ("wave", `Int wave); ("edge", json_str "wave_pass") ])
        "Bypassing full-suite wave verification requires explicit owner authorization (BP3_DECIDER=human or BP3_DECIDER=human-lgtm-from-llm-session)." 1
    else Ok () in
  let decider = current_decider () in
  let stored_reason =
    if not fl.wf_skip_verify then reason
    else if String.starts_with ~prefix:Quest_map.skip_verify_prefix reason then reason
    else Quest_map.skip_verify_prefix ^ reason in
  let root = current_root () in
  let* commit_sha = resolve_commit_r raw_commit in
  let* tip, events, plan = checkpoint_plan ~root ~slug in
  let verify branch =
    match plan.wp_merge_in_progress with
    | Some dm -> merge_in_progress_err ~branch dm
    | None ->
        if not plan.wp_ready_for_gate || plan.wp_wave <> wave then
          cli_error Names.e_not_ready
            (`Assoc [ "wave", `Int wave; "members", `List (List.map json_str plan.wp_members) ])
            "No complete recorded wave. Re-read map wave and finish all members before passing." 1
        else check_gate_head ~branch ~tip ~commit_sha in
  let+ row, _, idempotent =
    Map_store.record_wave_pass ~root ~slug ~wave ~commit_sha ~events ~verify
      ~decider ~reason:stored_reason in
  let sv_fields =
    if fl.wf_skip_verify then
      [
        ("skip_verify", `Bool true);
        ("full_suite_verify", json_str "skipped");
        ("skip_verify_auth", json_str decider);
        ("skip_verify_reason", json_str reason);
      ]
    else [] in
  let payload = `Assoc ([
    ("ok", `Bool true);
    ("map", json_str row.mr_slug);
    ("status", json_str (Quest_map.map_status_to_string row.mr_status));
    ("event", json_str "wave_pass");
    ("idempotent", `Bool idempotent);
    ("wave", `Int wave);
    ("next_wave", `Int row.mr_current_wave);
    ("commit", json_str commit_sha);
  ] @ sv_fields) in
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
