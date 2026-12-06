(* quest_map_io — git/filesystem/SQLite adapter and CLI runner for
   `bp3 map list|ls|r|read|diagram|check|wave|start|unlock|merged|wave-pass|cancel`.
   Read verbs never write git refs, SQLite, or working-tree files; write verbs
   mutate SQLite maps/map_events while keeping map.json strictly read-only. *)

open Gitx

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

let parse_map_file ~dir_slug ~rel_path raw =
  match Quest_map.parse_string raw with
  | Error errs ->
      err Names.e_invalid_spec
        (`Assoc [ ("file", json_str rel_path);
                  ("errors", `List (List.map json_str errs)) ])
        ("Invalid map spec " ^ rel_path ^ ": " ^ String.concat "; " errs) 1
  | Ok spec ->
      if spec.id <> dir_slug then
        err Names.e_invalid_spec
          (`Assoc [ ("file", json_str rel_path);
                    ("folder", json_str dir_slug);
                    ("id", json_str spec.id) ])
          (Printf.sprintf "Map id %S does not match folder name %S in %s" spec.id dir_slug rel_path) 1
      else
        { lm_slug = dir_slug; lm_path = rel_path; lm_spec = spec; lm_raw = raw }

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

let load_map_by_slug ~root slug =
  let rel = rel_map_path slug in
  let abs = Filename.concat root rel in
  match read_file_opt abs with
  | None -> not_found "map" slug
  | Some raw -> parse_map_file ~dir_slug:slug ~rel_path:rel raw

let load_map_from_ref ~root ~slug ref_opt =
  let rel = rel_map_path slug in
  let raw_opt =
    match ref_opt with
    | Some br ->
        (match git_show_opt br rel with
         | Some s -> Some s
         | None -> read_file_opt (Filename.concat root rel))
    | None -> read_file_opt (Filename.concat root rel) in
  match raw_opt with
  | None -> not_found "map" slug
  | Some raw -> parse_map_file ~dir_slug:slug ~rel_path:rel raw

let discover_maps ~root =
  List.map (load_map_by_slug ~root) (discover_map_dirs root)

let resolve_map ~root slug_opt =
  match slug_opt with
  | Some slug -> load_map_by_slug ~root slug
  | None ->
      let active = Map_store.list_active_maps ~root in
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

let resolve_map_branch ~slug branch_opt =
  match branch_opt with
  | Some br ->
      (match resolve_commit br with
       | Some _ -> Some br
       | None -> not_found "branch" br)
  | None ->
      let candidate = Layout.map_branch slug in
      (match ref_tip ("refs/heads/" ^ candidate) with
       | Some _ -> Some candidate
       | None -> None)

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
    List.filter_map (fun dep ->
      if has_quest_files ~root dep || Store.fold_quest dep <> None then
        let (st, _) = resolve_quest_status ~root ~map_branch ~has_icebox:false dep in
        Some (dep, st)
      else None) (List.rev !ext_deps) in
  let runtime_row = Map_store.get_map ~root spec.Quest_map.id in
  let map_events = Map_store.list_events ~root spec.Quest_map.id in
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
  let map_branch = resolve_map_branch ~slug:lm.lm_slug branch_opt in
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
    let map_branch = resolve_map_branch ~slug:lm.lm_slug None in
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

let require_non_empty_reason ~cmd = function
  | Some r when String.trim r <> "" -> String.trim r
  | _ -> usage ("bp3 map " ^ cmd ^ " requires --reason <text>")

let require_quest_in_map (lm : loaded_map) quest =
  if List.exists (fun (q : Quest_map.map_quest_spec) -> q.q_slug = quest) lm.lm_spec.quests then ()
  else not_found "quest" quest

let do_start args =
  let rec loop slug branch reason = function
    | [] -> (slug, branch, reason)
    | "--branch" :: b :: rest ->
        if branch <> None then usage "duplicate flag --branch";
        loop slug (Some b) reason rest
    | [ "--branch" ] -> usage "--branch needs a value"
    | "--reason" :: r :: rest ->
        if reason <> None then usage "duplicate flag --reason";
        loop slug branch (Some r) rest
    | [ "--reason" ] -> usage "--reason needs a value"
    | f :: _ when String.length f > 0 && f.[0] = '-' ->
        usage ("unknown flag in bp3 map start: " ^ f)
    | pos :: rest ->
        if slug <> None then usage ("unexpected extra positional in bp3 map start: " ^ pos);
        loop (Some pos) branch reason rest in
  let (slug_opt, branch_opt, reason_opt) = loop None None None args in
  let slug = match slug_opt with Some s -> s | None -> usage "bp3 map start requires <slug>" in
  let root = current_root () in
  let lm = load_map_by_slug ~root slug in
  if lm.lm_spec.status = Quest_map.Map_landed || lm.lm_spec.status = Quest_map.Map_canceled then
    Map_store.illegal_map_edge ~slug ~status:lm.lm_spec.status ~edge:"start";
  let branch = Option.value branch_opt ~default:(Layout.map_branch slug) in
  let reason = Option.value reason_opt ~default:"map started" in
  let (row, idempotent) =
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

let do_unlock args =
  let rec loop slug quest reason = function
    | [] -> (slug, quest, reason)
    | "--quest" :: q :: rest ->
        if quest <> None then usage "duplicate flag --quest";
        loop slug (Some q) reason rest
    | [ "--quest" ] -> usage "--quest needs a value"
    | "--reason" :: r :: rest ->
        if reason <> None then usage "duplicate flag --reason";
        loop slug quest (Some r) rest
    | [ "--reason" ] -> usage "--reason needs a value"
    | f :: _ when String.length f > 0 && f.[0] = '-' ->
        usage ("unknown flag in bp3 map unlock: " ^ f)
    | pos :: rest ->
        if slug <> None then usage ("unexpected extra positional in bp3 map unlock: " ^ pos);
        loop (Some pos) quest reason rest in
  let (slug_opt, quest_opt, reason_opt) = loop None None None args in
  let slug = match slug_opt with Some s -> s | None -> usage "bp3 map unlock requires <slug>" in
  let quest = match quest_opt with Some q -> q | None -> usage "bp3 map unlock requires --quest <slug>" in
  let reason = require_non_empty_reason ~cmd:"unlock" reason_opt in
  if not (decider_is_human ()) then
    err Names.e_human_required
      (`Assoc [ ("map", json_str slug); ("quest", json_str quest); ("edge", json_str "unlock") ])
      "Unlocking a manual quest requires a human decision (BP3_DECIDER=human)." 1;
  let root = current_root () in
  let lm = load_map_by_slug ~root slug in
  require_quest_in_map lm quest;
  let row = Map_store.unlock_quest ~root ~slug ~quest ~decider:"human" ~reason in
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

let do_merged args =
  let rec loop slug quest commit reason = function
    | [] -> (slug, quest, commit, reason)
    | "--quest" :: q :: rest ->
        if quest <> None then usage "duplicate flag --quest";
        loop slug (Some q) commit reason rest
    | [ "--quest" ] -> usage "--quest needs a value"
    | "--commit" :: c :: rest ->
        if commit <> None then usage "duplicate flag --commit";
        loop slug quest (Some c) reason rest
    | [ "--commit" ] -> usage "--commit needs a value"
    | "--reason" :: r :: rest ->
        if reason <> None then usage "duplicate flag --reason";
        loop slug quest commit (Some r) rest
    | [ "--reason" ] -> usage "--reason needs a value"
    | f :: _ when String.length f > 0 && f.[0] = '-' ->
        usage ("unknown flag in bp3 map merged: " ^ f)
    | pos :: rest ->
        if slug <> None then usage ("unexpected extra positional in bp3 map merged: " ^ pos);
        loop (Some pos) quest commit reason rest in
  let (slug_opt, quest_opt, commit_opt, reason_opt) = loop None None None None args in
  let slug = match slug_opt with Some s -> s | None -> usage "bp3 map merged requires <slug>" in
  let quest = match quest_opt with Some q -> q | None -> usage "bp3 map merged requires --quest <slug>" in
  let raw_commit = match commit_opt with Some c -> c | None -> usage "bp3 map merged requires --commit <sha>" in
  let reason = require_non_empty_reason ~cmd:"merged" reason_opt in
  let root = current_root () in
  let lm = load_map_by_slug ~root slug in
  require_quest_in_map lm quest;
  let commit_sha =
    match resolve_commit raw_commit with
    | Some sha -> sha
    | None -> not_found "commit" raw_commit in
  let row =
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

let do_wave_pass args =
  let rec loop slug wave commit reason = function
    | [] -> (slug, wave, commit, reason)
    | "--wave" :: w :: rest ->
        if wave <> None then usage "duplicate flag --wave";
        (match int_of_string_opt w with
         | Some n when n >= 1 -> loop slug (Some n) commit reason rest
         | _ -> usage ("--wave must be a positive integer: " ^ w))
    | [ "--wave" ] -> usage "--wave needs a value"
    | "--commit" :: c :: rest ->
        if commit <> None then usage "duplicate flag --commit";
        loop slug wave (Some c) reason rest
    | [ "--commit" ] -> usage "--commit needs a value"
    | "--reason" :: r :: rest ->
        if reason <> None then usage "duplicate flag --reason";
        loop slug wave commit (Some r) rest
    | [ "--reason" ] -> usage "--reason needs a value"
    | f :: _ when String.length f > 0 && f.[0] = '-' ->
        usage ("unknown flag in bp3 map wave-pass: " ^ f)
    | pos :: rest ->
        if slug <> None then usage ("unexpected extra positional in bp3 map wave-pass: " ^ pos);
        loop (Some pos) wave commit reason rest in
  let (slug_opt, wave_opt, commit_opt, reason_opt) = loop None None None None args in
  let slug = match slug_opt with Some s -> s | None -> usage "bp3 map wave-pass requires <slug>" in
  let wave = match wave_opt with Some w -> w | None -> usage "bp3 map wave-pass requires --wave <N>" in
  let raw_commit = match commit_opt with Some c -> c | None -> usage "bp3 map wave-pass requires --commit <sha>" in
  let reason = require_non_empty_reason ~cmd:"wave-pass" reason_opt in
  let root = current_root () in
  ignore (load_map_by_slug ~root slug);
  let commit_sha =
    match resolve_commit raw_commit with
    | Some sha -> sha
    | None -> not_found "commit" raw_commit in
  let row =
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

let do_cancel args =
  let rec loop slug reason = function
    | [] -> (slug, reason)
    | "--reason" :: r :: rest ->
        if reason <> None then usage "duplicate flag --reason";
        loop slug (Some r) rest
    | [ "--reason" ] -> usage "--reason needs a value"
    | f :: _ when String.length f > 0 && f.[0] = '-' ->
        usage ("unknown flag in bp3 map cancel: " ^ f)
    | pos :: rest ->
        if slug <> None then usage ("unexpected extra positional in bp3 map cancel: " ^ pos);
        loop (Some pos) reason rest in
  let (slug_opt, reason_opt) = loop None None args in
  let slug = match slug_opt with Some s -> s | None -> usage "bp3 map cancel requires <slug>" in
  let reason = require_non_empty_reason ~cmd:"cancel" reason_opt in
  let root = current_root () in
  let lm = load_map_by_slug ~root slug in
  let map_branch = resolve_map_branch ~slug None in
  let facts = collect_facts_with ~fast:true ~root ~spec:lm.lm_spec ~map_branch in
  let ev = Quest_map.evaluate lm.lm_spec facts in
  let any_blocked =
    List.exists (fun (lq : Quest_map.live_quest) -> lq.lq_status = Quest_map.Blocked) ev.ev_quests in
  if any_blocked && not (decider_is_human ()) then
    err Names.e_human_required
      (`Assoc [ ("map", json_str slug); ("edge", json_str "cancel") ])
      "A quest in this map is blocked; canceling requires a human decision (BP3_DECIDER=human)." 1;
  let row = Map_store.cancel_map ~root ~slug ~decider:(current_decider ()) ~reason in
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
  | "start" :: rest -> do_start rest
  | "unlock" :: rest when List.exists is_help rest -> print_string help_map; 0
  | "unlock" :: rest -> do_unlock rest
  | "merged" :: rest when List.exists is_help rest -> print_string help_map; 0
  | "merged" :: rest -> do_merged rest
  | "wave-pass" :: rest when List.exists is_help rest -> print_string help_map; 0
  | "wave-pass" :: rest -> do_wave_pass rest
  | "cancel" :: rest when List.exists is_help rest -> print_string help_map; 0
  | "cancel" :: rest -> do_cancel rest
  | sub :: _ -> usage ("unknown bp3 map verb: " ^ sub ^ " (expected list|ls, r|read, diagram, check, wave, start, unlock, merged, wave-pass, cancel)")
