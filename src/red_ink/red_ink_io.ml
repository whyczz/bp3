(* red_ink_io — thin SQLite v4 event I/O, working-copy snapshot/adopt,
   pre-adopt Chapter/Map validation, and CLI runner for `bp3 red-ink`. *)

open Gitx
open Syntax.Result_syntax

let help_red_ink =
  "bp3 red-ink - deterministic slice FSM and circuit breaker for /red-ink:\n\
  bp3 red-ink start (--quest <q> | --map <m> [--map-only])           start session & create .red-ink.json working copies\n\
  bp3 red-ink tick <target> [--pivot <note>]                         record slice turn and evaluate 5/8-turn circuit breaker\n\
  bp3 red-ink advance <target> --owner-quote <quote>                 advance slice after verbatim owner LGTM (alias --owner-lgtm)\n\
  bp3 red-ink back <target> --to <slice> --reason <text>             jump back to an earlier slice\n\
  bp3 red-ink resume <target> --diagnosis <text> --owner-quote <q>   clear PAUSE_AND_REFLECT breaker after owner direction\n\
  bp3 red-ink status [<target>] [--format json|table|handoff]        inspect active session or emit compact /compact handoff\n\
  bp3 red-ink finish <target> [--cancel]                             validate & adopt working copies (--cancel discards)\n\
  bp3 red-ink -h | --help\n\n\
Exit codes:\n\
  0  ok\n\
  1  FSM refusal, conflict, or invalid spec (E_ILLEGAL_EDGE, E_CONFLICT, E_INVALID_SPEC)\n\
  2  usage or not found (E_USAGE, E_NOT_FOUND)\n"

let is_help = function "-h" | "--help" -> true | _ -> false

(* ---------- file & path helpers ---------- *)

let red_ink_copy_of = Layout.red_ink_copy_of

let original_of_copy rel_copy =
  let suf = ".red-ink.json" in
  let sl = String.length suf and n = String.length rel_copy in
  if n > sl && String.sub rel_copy (n - sl) sl = suf then
    String.sub rel_copy 0 (n - sl) ^ ".json"
  else rel_copy

let read_file_r = Gitx.read_file_r

let write_file_r abs_path content : (unit, cli_err) result =
  try
    let oc = open_out_bin abs_path in
    Fun.protect ~finally:(fun () -> close_out oc)
      (fun () -> output_string oc content; Ok ())
  with Sys_error m ->
    cli_error Names.e_io (`Assoc [ ("path", json_str abs_path) ]) ("Failed to write " ^ abs_path ^ ": " ^ m) 1

let remove_file_if_exists abs_path =
  try
    if Sys.file_exists abs_path && not (Sys.is_directory abs_path) then Unix.unlink abs_path
  with Unix.Unix_error (Unix.ENOENT, _, _) | Sys_error _ -> ()

let sha256_of_string s =
  (* Compact deterministic hex content digest matching Brief.digest_of style *)
  Digest.to_hex (Digest.string s)

let primary_copy_rel (sess : Red_ink.session) =
  match sess.s_copied_files with
  | p :: _ -> Some p
  | [] ->
      (match sess.s_target_kind with
       | Red_ink.Quest -> Some (red_ink_copy_of (Store.quest_json_path sess.s_target_slug))
       | Red_ink.Map -> Some (red_ink_copy_of (Quest_map_io.rel_map_path sess.s_target_slug)))

type artifact_snapshot = {
  as_sha256 : string;
  as_shape_hash : string;
  as_graph_digest : string option;
  as_baseline_items : string list option;
  as_baseline_metrics : Red_ink.spec_metrics option;
}

let snapshot_artifact ~root (sess : Red_ink.session) =
  match primary_copy_rel sess with
  | None ->
      { as_sha256 = ""; as_shape_hash = ""; as_graph_digest = None;
        as_baseline_items = None; as_baseline_metrics = None }
  | Some rel ->
      let abs = Filename.concat root rel in
      match read_file_r abs with
      | Ok raw ->
          let graph_digest =
            match sess.s_target_kind with
            | Red_ink.Map ->
                (match Quest_map.parse_string raw with
                 | Ok spec -> Some (Quest_map.graph_digest spec)
                 | Error _ -> None)
            | Red_ink.Quest -> None in
          { as_sha256 = sha256_of_string raw;
            as_shape_hash = Red_ink.shape_scope_hash raw;
            as_graph_digest = graph_digest;
            as_baseline_items = Some (Red_ink.flatten_shape_scope raw);
            as_baseline_metrics = Red_ink.spec_metrics_of_json raw }
      | Error _ ->
          { as_sha256 = ""; as_shape_hash = ""; as_graph_digest = None;
            as_baseline_items = None; as_baseline_metrics = None }

(* ---------- SQLite v4 persistence ---------- *)

let row_to_event row =
  let kind =
    match Red_ink.event_kind_of_string (Db.data_to_str row.(1)) with
    | Some k -> k
    | None -> Red_ink.Tick in
  {
    Red_ink.ev_seq = Db.data_to_int row.(0);
    ev_kind = kind;
    ev_slice = Db.data_to_str row.(2);
    ev_payload_json = Db.data_to_str row.(3);
    ev_artifact_sha256 = Db.data_to_str row.(4);
    ev_ts = Db.data_to_str row.(5);
  }

let load_events_in db ~repo_id ~target_kind ~target_slug =
  Db.query_rows db
    "SELECT seq, kind, slice, payload_json, artifact_sha256, ts \
     FROM red_ink_events \
     WHERE repo_id = ? AND target_kind = ? AND target_slug = ? \
     ORDER BY seq ASC;"
    [
      Sqlite3.Data.INT (Int64.of_int repo_id);
      Sqlite3.Data.TEXT (Red_ink.target_kind_to_string target_kind);
      Sqlite3.Data.TEXT target_slug;
    ]
  |> List.map row_to_event

let list_distinct_targets_in db ~repo_id =
  Db.query_rows db
    "SELECT DISTINCT target_kind, target_slug FROM red_ink_events \
     WHERE repo_id = ? ORDER BY target_kind ASC, target_slug ASC;"
    [ Sqlite3.Data.INT (Int64.of_int repo_id) ]
  |> List.filter_map (fun row ->
       match Red_ink.target_kind_of_string (Db.data_to_str row.(0)) with
       | Some tk -> Some (tk, Db.data_to_str row.(1))
       | None -> None)

let append_event_in db ~repo_id ~target_kind ~target_slug (ev : Red_ink.event) =
  Db.exec_params db
    "INSERT INTO red_ink_events \
     (repo_id, target_kind, target_slug, seq, kind, slice, payload_json, artifact_sha256, ts) \
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);"
    [
      Sqlite3.Data.INT (Int64.of_int repo_id);
      Sqlite3.Data.TEXT (Red_ink.target_kind_to_string target_kind);
      Sqlite3.Data.TEXT target_slug;
      Sqlite3.Data.INT (Int64.of_int ev.ev_seq);
      Sqlite3.Data.TEXT (Red_ink.event_kind_to_string ev.ev_kind);
      Sqlite3.Data.TEXT ev.ev_slice;
      Sqlite3.Data.TEXT ev.ev_payload_json;
      Sqlite3.Data.TEXT ev.ev_artifact_sha256;
      Sqlite3.Data.TEXT ev.ev_ts;
    ]

let cli_err_of_db_error code json =
  match Json_decode.assoc_opt "error" json with
  | Some (`Assoc _ as eo) ->
      let ce_code =
        match Json_decode.assoc_opt "code" eo with
        | Some (`String s) -> s
        | _ -> Names.e_db_error in
      let ce_facts = Option.value (Json_decode.assoc_opt "facts" eo) ~default:(`Assoc []) in
      let ce_guidance =
        match Json_decode.assoc_opt "guidance" eo with
        | Some (`String s) -> s
        | _ -> "SQLite error" in
      Error { ce_code; ce_facts; ce_guidance; ce_exit = code }
  | _ -> cli_error Names.e_db_error (`Assoc []) "SQLite error" code

let with_db_r f =
  try f ()
  with Db.Error (code, json) -> cli_err_of_db_error code json

(* Read-only loader exported for bp3 warden Layer 1/2. *)
let load_all_events_for_target ~root ~target_kind ~target_slug =
  let db_path = Db.resolve_path () in
  if db_path <> ":memory:" && not (Sys.file_exists db_path) then []
  else
    let repo_root = Repo_store.resolve_main_root root in
    try
      Db.with_db ~path:db_path (fun db ->
        match Repo_store.resolve_repo_id_for_read_in db repo_root with
        | None -> []
        | Some repo_id -> load_events_in db ~repo_id ~target_kind ~target_slug)
    with Db.Error _ | Sqlite3.Error _ | Sys_error _ -> []

let resolve_session_in db ~repo_id target_opt : (Red_ink.session, cli_err) result =
  let targets = list_distinct_targets_in db ~repo_id in
  let folded =
    List.filter_map (fun (tk, slug) ->
      let evs = load_events_in db ~repo_id ~target_kind:tk ~target_slug:slug in
      Result.to_option (Red_ink.fold ~target_kind:tk ~target_slug:slug evs)) targets in
  match target_opt with
  | None ->
      let open_sessions = List.filter Red_ink.is_open folded in
      (match open_sessions with
       | [ s ] -> Ok s
       | [] ->
           cli_not_found "red-ink session" "(no active session)"
       | many ->
           let names = List.map (fun (s : Red_ink.session) -> s.s_target_slug) many in
           cli_error Names.e_conflict
             (`Assoc [ ("active_sessions", `List (List.map json_str names)) ])
             ("Multiple active red-ink sessions (" ^ String.concat ", " names ^ "); pass <target> explicitly.") 1)
  | Some slug ->
      let matches = List.filter (fun (s : Red_ink.session) -> s.s_target_slug = slug) folded in
      let open_matches = List.filter Red_ink.is_open matches in
      (match open_matches, matches with
       | [ s ], _ -> Ok s
       | _ :: _ :: _, _ ->
           cli_error Names.e_conflict
             (`Assoc [ ("target", json_str slug) ])
             ("Ambiguous red-ink target " ^ slug ^ " (both quest and map active)") 1
       | [], [ s ] -> Ok s
       | [], s :: _ -> Ok s
       | [], [] -> cli_not_found "red-ink session" slug)

(* ---------- pre-adopt & q check shared validation ---------- *)

type check_file_result = {
  cfr_file : string;
  cfr_digest : string;
  cfr_lifecycle : (Backpack.lifecycle * Quest_spec.lifecycle_source) option;
  cfr_findings : Chapter.finding list;
  cfr_prerequisites : Quest_spec.prerequisite list;
}

let resolve_quest_file_path ~root ~quest file_opt =
  match file_opt with
  | None ->
      let rel = Store.quest_json_path quest in
      (rel, Filename.concat root rel, false)
  | Some raw ->
      let p = String.trim raw in
      if p = "" then ("", "", true)
      else if not (Filename.is_relative p) then (p, p, true)
      else
        let from_cwd = Filename.concat (Sys.getcwd ()) p in
        let from_root = Filename.concat root p in
        if Sys.file_exists from_cwd then (p, from_cwd, true)
        else (p, from_root, true)

let validate_quest_file ~root ~quest ~file_opt ~chapter_opt : (check_file_result, cli_err) result =
  let (display_p, abs_path, explicit_file) = resolve_quest_file_path ~root ~quest file_opt in
  let missing_err () =
    if explicit_file then
      cli_error Names.e_not_found
        (`Assoc [ ("file", json_str display_p) ])
        ("Quest file not found or is a directory: " ^ display_p) 2
    else
      cli_not_found "quest" quest in
  let* () =
    if abs_path = "" || not (Sys.file_exists abs_path) || Sys.is_directory abs_path then
      missing_err ()
    else Ok () in
  let* raw =
    try
      let ic = open_in_bin abs_path in
      Fun.protect ~finally:(fun () -> close_in_noerr ic)
        (fun () -> Ok (really_input_string ic (in_channel_length ic)))
    with Sys_error m ->
      if explicit_file then
        cli_error Names.e_not_found
          (`Assoc [ ("file", json_str display_p) ])
          ("Cannot read quest file " ^ display_p ^ ": " ^ m) 2
      else
        cli_not_found "quest" quest in
  let* () =
    if (not explicit_file) && String.trim raw = "" then cli_not_found "quest" quest
    else Ok () in
  let resolved_file = try Unix.realpath abs_path with Unix.Unix_error _ -> abs_path in
  let digest = sha256_of_string raw in
  let* spec =
    match Quest_spec.parse_string raw with
    | Ok s -> Ok s
    | Error errs ->
        cli_error Names.e_invalid_spec
          (`Assoc [
            ("file", json_str resolved_file);
            ("digest", json_str digest);
            ("errors", `List (List.map json_str errs));
          ])
          ("Invalid quest spec " ^ resolved_file ^ ": " ^ String.concat "; " errs) 1 in
  let* () =
    if spec.Quest_spec.quest <> quest then
      let msg =
        Printf.sprintf "Quest slug mismatch in %s: expected %S, got %S"
          resolved_file quest spec.Quest_spec.quest in
      cli_error Names.e_invalid_spec
        (`Assoc [
          ("file", json_str resolved_file);
          ("digest", json_str digest);
          ("expected_quest", json_str quest);
          ("actual_quest", json_str spec.Quest_spec.quest);
          ("errors", `List [ json_str msg ]);
        ])
        msg 1
    else Ok () in
  let* repo_cfg_opt =
    match Backpack.load_opt root with
    | Ok opt -> Ok opt
    | Error detail ->
        cli_error Names.e_invalid_config
          (`Assoc [ ("file", json_str Layout.manifest_file); ("detail", json_str detail) ])
          ("Invalid " ^ Layout.manifest_file ^ ": " ^ detail) 1 in
  let repo_lc = Option.map (fun (c : Backpack.t) -> c.lifecycle) repo_cfg_opt in
  let expected_repo = Option.map (fun (c : Backpack.t) -> c.repo) repo_cfg_opt in
  let map_lcs = Brief.enclosing_maps_on_disk ~root ~quest in
  let lifecycle =
    match Quest_spec.resolve_lifecycle ~quest_lc:spec.lifecycle ~map_lcs ~repo_lc with
    | Ok lc -> lc
    | Error (`Ambiguous _) -> None in
  let* context_opt =
    match Context_spec.load_opt ?expected_repo root with
    | Ok opt -> Ok opt
    | Error errs ->
        cli_error Names.e_invalid_concepts
          (`Assoc [
            ("file", json_str Layout.repo_context_file);
            ("errors", `List (List.map json_str errs));
          ])
          ("Invalid " ^ Layout.repo_context_file ^ ": " ^ String.concat "; " errs) 1 in
  let landed_nodes =
    try
      List.filter_map (fun n ->
        match Store.fold_node quest n with
        | Some (_, ns, _) when ns.Store.st = "landed" -> Some n
        | _ -> None) (Store.list_nodes quest)
    with Db.Error _ | Sqlite3.Error _ -> [] in
  let map_has_full_preflight map_slug =
    let mrel = Quest_map_io.rel_map_path map_slug in
    let mcopy = Filename.concat root (red_ink_copy_of mrel) in
    let mpath = if Sys.file_exists mcopy then mcopy else Filename.concat root mrel in
    if not (Sys.file_exists mpath) || Sys.is_directory mpath then false
    else
      match Quest_map.parse_string (read_file_or mpath "") with
      | Ok mspec ->
          (match Option.bind mspec.Quest_map.chapters (fun ch ->
             Option.bind ch.mc_shape (fun sh -> sh.Quest_spec.sh_preflight_research)) with
           | Some (Quest_spec.Preflight_full _) -> true
           | _ -> false)
      | Error _ -> false in
  let ctx = {
    Chapter.rc_today = Config.today_ymd ();
    rc_lifecycle = lifecycle;
    rc_domains = (match repo_cfg_opt with Some c -> c.Backpack.domains | None -> []);
    rc_context = context_opt;
    rc_quest = spec;
    rc_bp3_in_bp3 = (Gitx.repo_mode () = "self");
    rc_map_owns = [];
    rc_landed_nodes = landed_nodes;
    rc_file_exists = Some (Store.file_exists_for_quest ~root ~quest);
    rc_map_has_preflight = Some map_has_full_preflight;
    rc_resolve_dep = Some (Quest_map_io.resolve_dep_for_chapter ~root);
    rc_execution_gates =
      (match repo_cfg_opt with
       | Some { Backpack.execution_gate = Some g; execution_fast_gate; _ } ->
           Some (g, execution_fast_gate)
       | _ -> None);
  } in
  let findings = Chapter.check_quest ?chapter:chapter_opt ctx in
  Ok {
    cfr_file = resolved_file;
    cfr_digest = digest;
    cfr_lifecycle = lifecycle;
    cfr_findings = findings;
    cfr_prerequisites = spec.prerequisites;
  }

let validate_quest_copy ~root ~rel_copy ~orig_rel : (unit, cli_err) result =
  let expected_quest = Filename.basename (Filename.dirname orig_rel) in
  let* res =
    validate_quest_file ~root ~quest:expected_quest
      ~file_opt:(Some rel_copy) ~chapter_opt:None in
  if Chapter.has_blocking res.cfr_findings then
    cli_error Names.e_invalid_spec
      (`Assoc [
        ("file", json_str res.cfr_file);
        ("digest", json_str res.cfr_digest);
        ("original", json_str orig_rel);
        ("findings", `List (List.map Chapter.finding_to_json res.cfr_findings));
      ])
      ("Pre-adopt quest check failed for " ^ rel_copy ^ "; resolve blocking findings before finish.") 1
  else Ok ()

let validate_map_copy ~root ~rel_copy ~orig_rel : (unit, cli_err) result =
  let* (_lm, _facts, _ev, ck) =
    Quest_map_io.load_and_evaluate_r ~root ~fast:false ~slug_opt:None
      ~source:(Quest_map_io.File rel_copy) in
  if not ck.ck_ok then
    cli_error Names.e_invalid_spec
      (`Assoc [
        ("file", json_str rel_copy);
        ("original", json_str orig_rel);
        ("errors", `List (List.map Quest_map.diag_json ck.ck_errors));
      ])
      ("Pre-adopt map check failed for " ^ rel_copy ^ "; resolve errors before finish.") 1
  else Ok ()

let validate_all_copies ~root copied_files : (unit, cli_err) result =
  let rec go = function
    | [] -> Ok ()
    | rel_copy :: rest ->
        let orig_rel = original_of_copy rel_copy in
        let* () =
          if String.ends_with ~suffix:"/map.red-ink.json" rel_copy then
            validate_map_copy ~root ~rel_copy ~orig_rel
          else
            validate_quest_copy ~root ~rel_copy ~orig_rel in
        go rest in
  go copied_files

let adopt_all_copies ~root copied_files : (unit, cli_err) result =
  let rec go = function
    | [] -> Ok ()
    | rel_copy :: rest ->
        let src = Filename.concat root rel_copy in
        let dst = Filename.concat root (original_of_copy rel_copy) in
        let* () =
          try Sys.rename src dst; Ok ()
          with Sys_error m ->
            cli_error Names.e_io (`Assoc [ ("src", json_str rel_copy); ("dst", json_str (original_of_copy rel_copy)) ])
              ("Failed to adopt " ^ rel_copy ^ ": " ^ m) 1 in
        go rest in
  go copied_files

(* ---------- CLI subcommands ---------- *)

let env_session_id () =
  match Db.getenv_opt "BP3_SESSION_ID" with
  | Some s when String.trim s <> "" -> Some (String.trim s)
  | _ ->
      (match Db.getenv_opt "PI_SESSION_ID" with
       | Some s when String.trim s <> "" -> Some (String.trim s)
       | _ -> None)

(* Read-only session ID fallback when BP3_SESSION_ID / PI_SESSION_ID is unset:
   Quest -> latest quest_sessions row; Map -> latest statusline red-ink file for the map. *)
let latest_quest_session_id_in db ~repo_id ~quest =
  try
    match
      Db.query_rows db
        "SELECT session_id FROM quest_sessions \
         WHERE repo_id = ? AND quest = ? \
         ORDER BY last_seen_at DESC LIMIT 1;"
        [
          Sqlite3.Data.INT (Int64.of_int repo_id);
          Sqlite3.Data.TEXT quest;
        ]
    with
    | row :: _ when Array.length row > 0 ->
        let sid = String.trim (Db.data_to_str row.(0)) in
        if sid <> "" then Some sid else None
    | _ -> None
  with Db.Error _ | Sqlite3.Error _ -> None

let map_statusline_sessions ~root ~map_slug : string list =
  try
    match Hooks.bp3_common_dir_of root with
    | None -> []
    | Some bp3_common ->
        let sdir = Filename.concat bp3_common Layout.session_to_statusline_subdir in
        if not (Sys.file_exists sdir && Sys.is_directory sdir) then []
        else
          Array.to_list (Sys.readdir sdir)
          |> List.filter_map (fun name ->
               if Filename.check_suffix name ".json" then
                 Hooks.read_session_to_statusline (Filename.concat sdir name)
               else None)
          |> List.filter (fun (r : Hooks.session_to_statusline) ->
               r.sts_mode = "red-ink" && r.sts_map = Some map_slug)
          |> List.sort (fun (a : Hooks.session_to_statusline) (b : Hooks.session_to_statusline) ->
               let c = Int.compare b.sts_updated_ts a.sts_updated_ts in
               if c <> 0 then c else String.compare b.sts_session_id a.sts_session_id)
          |> List.map (fun (r : Hooks.session_to_statusline) -> r.sts_session_id)
          |> List.fold_left (fun acc sid ->
               if sid <> "" && not (List.mem sid acc) then sid :: acc else acc) []
          |> List.rev
  with Sys_error _ | Unix.Unix_error _ -> []

let latest_map_statusline_session_id ~root ~map_slug =
  match map_statusline_sessions ~root ~map_slug with
  | sid :: _ -> Some sid
  | [] -> None

let resolve_transition_session_id ~db ~repo_id ~root ~target_kind ~target_slug =
  match env_session_id () with
  | Some _ as sid -> sid
  | None ->
      (match target_kind with
       | Red_ink.Quest -> latest_quest_session_id_in db ~repo_id ~quest:target_slug
       | Red_ink.Map -> latest_map_statusline_session_id ~root ~map_slug:target_slug)

let candidate_session_ids ~db ~repo_id ~root (sess : Red_ink.session) =
  let fallback =
    match sess.s_target_kind with
    | Red_ink.Quest -> latest_quest_session_id_in db ~repo_id ~quest:sess.s_target_slug
    | Red_ink.Map -> latest_map_statusline_session_id ~root ~map_slug:sess.s_target_slug in
  (Option.to_list (env_session_id ())
   @ List.rev sess.s_session_ids
   @ Option.to_list fallback)
  |> List.fold_left (fun acc sid -> if List.mem sid acc then acc else acc @ [ sid ]) []

let rec load_first_existing_session_turns = function
  | [] -> []
  | sid :: rest ->
      let (sf_opt, _ws) =
        Metrics_io.find_session_file ~sid ~dirs:[] ~pi_dirs:[] ~agy_dirs:[] in
      match sf_opt with
      | Some sf ->
          let turns = Metrics_io.read_interactions_of_file sf in
          if Metrics_io.is_cold_subagent_turns turns then [] else turns
      | None -> load_first_existing_session_turns rest

let eval_unrecorded_warnings ~db ~repo_id ~root (sess : Red_ink.session) =
  if not (Red_ink.is_open sess) || sess.s_current_slice = "settled" || sess.s_last_round_ts = None then []
  else
    try
      let turns = load_first_existing_session_turns (candidate_session_ids ~db ~repo_id ~root sess) in
      match Red_ink.unrecorded_rounds_warning sess turns with
      | Some w -> [ w ]
      | None -> []
    with Db.Error _ | Sqlite3.Error _ | Sys_error _ | Unix.Unix_error _ -> []

let is_map_canceled ~root ~mslug (spec : Quest_map.t) =
  spec.status = Quest_map.Map_canceled
  || match Map_store.get_map ~root mslug with
     | Ok (Some r) -> r.mr_status = Quest_map.Map_canceled
     | Ok None | Error _ -> false

(* Read-only derived downstream dependents across non-canceled parseable maps
   under docs/maps/*/map.json (Ticket #46). *)
let find_downstream_dependents ~root ~quest =
  Quest_map_io.discover_map_dirs root
  |> List.concat_map (fun mslug ->
       match Quest_map_io.load_map_by_slug_r ~root mslug with
       | Error _ -> []
       | Ok lm ->
           if is_map_canceled ~root ~mslug lm.lm_spec then []
           else
             Quest_map.downstream_dependents ~quest lm.lm_spec
             |> List.map (fun dep -> lm.lm_spec.id ^ ":" ^ dep))
  |> List.sort_uniq String.compare

let do_start_r args : (int, cli_err) result =
  let rec parse q_opt m_opt map_only = function
    | [] -> Ok (q_opt, m_opt, map_only)
    | "--quest" :: v :: rest ->
        if q_opt <> None then cli_usage "duplicate flag --quest"
        else parse (Some v) m_opt map_only rest
    | "--map" :: v :: rest ->
        if m_opt <> None then cli_usage "duplicate flag --map"
        else parse q_opt (Some v) map_only rest
    | "--map-only" :: rest ->
        if map_only then cli_usage "duplicate flag --map-only"
        else parse q_opt m_opt true rest
    | [ ("--quest" | "--map") as f ] -> cli_usage (f ^ " needs a value")
    | other :: _ -> cli_usage ("unexpected argument in bp3 red-ink start: " ^ other) in
  let* (q_opt, m_opt, map_only) = parse None None false args in
  let root = current_root () in
  let repo_root = Repo_store.resolve_main_root root in
  let db_path = Db.resolve_path () in
  match q_opt, m_opt with
  | Some _, Some _ -> cli_usage "pass either --quest <q> or --map <m>, not both"
  | None, None -> cli_usage "bp3 red-ink start requires --quest <q> or --map <m>"
  | Some q, None ->
      if map_only then cli_usage "--map-only is only valid with --map <m>"
      else
        let orig_rel = Store.quest_json_path q in
        let orig_abs = Filename.concat root orig_rel in
        let* raw =
          if Sys.file_exists orig_abs then read_file_r orig_abs
          else cli_not_found "quest" q in
        let* _spec =
          match Quest_spec.parse_string raw with
          | Ok s -> Ok s
          | Error errs ->
              cli_error Names.e_invalid_spec
                (`Assoc [ ("file", json_str orig_rel); ("errors", `List (List.map json_str errs)) ])
                ("Invalid quest spec " ^ orig_rel ^ ": " ^ String.concat "; " errs) 1 in
        let copy_rel = red_ink_copy_of orig_rel in
        let copy_abs = Filename.concat root copy_rel in
        let slices = Red_ink.slices_for_quest () in
        let baseline_items = Red_ink.flatten_shape_scope raw in
        let baseline_metrics = Red_ink.spec_metrics_of_json raw in
        let shape_hash = Red_ink.shape_scope_hash raw in
        let artifact_sha256 = sha256_of_string raw in
        let downstream_dependents = find_downstream_dependents ~root ~quest:q in
        with_db_r (fun () ->
          Db.with_db ~path:db_path (fun db ->
            let repo_id = Repo_store.resolve_repo_id_for_write_in db ~db_path repo_root in
            let existing = load_events_in db ~repo_id ~target_kind:Red_ink.Quest ~target_slug:q in
            let* next_seq =
              match Red_ink.fold ~target_kind:Red_ink.Quest ~target_slug:q existing with
              | Ok s when Red_ink.is_open s ->
                  cli_error Names.e_conflict
                    (`Assoc [ ("target_kind", json_str "quest"); ("target_slug", json_str q) ])
                    ("Active red-ink session already exists for quest " ^ q ^ "; use status, finish, or finish --cancel.") 1
              | Ok s -> Ok (s.s_last_seq + 1)
              | Error _ -> Ok 1 in
            let* () = write_file_r copy_abs raw in
            let session_id =
              resolve_transition_session_id ~db ~repo_id ~root
                ~target_kind:Red_ink.Quest ~target_slug:q in
            let ev =
              Red_ink.make_start_event ~seq:next_seq ~scope:"quest" ~slices
                ~copied_files:[ copy_rel ] ~baseline_items ?baseline_metrics ~shape_hash
                ?session_id ~artifact_sha256 ~ts:(now_ts ()) () in
            Db.with_tx_immediate db (fun db ->
              append_event_in db ~repo_id ~target_kind:Red_ink.Quest ~target_slug:q ev);
            match Red_ink.fold ~target_kind:Red_ink.Quest ~target_slug:q (existing @ [ ev ]) with
            | Ok sess ->
                Render.print_verdict ~fmt:"json"
                  (Red_ink.render_status_json ~downstream_dependents sess);
                Ok 0
            | Error msg -> cli_error Names.e_db_error (`Assoc []) msg 1))
  | None, Some m ->
      let* lm = Quest_map_io.load_map_by_slug_r ~root m in
      let map_branch = Quest_map_io.resolve_map_branch ~root ~slug:m None in
      let facts = Quest_map_io.collect_facts_with ~fast:true ~root ~spec:lm.lm_spec ~map_branch in
      let ev_map = Quest_map.evaluate lm.lm_spec facts in
      let by_slug = List.map (fun (lq : Quest_map.live_quest) -> (lq.lq_spec.q_slug, lq)) ev_map.ev_quests in
      let proposed_in_wave_order =
        ev_map.ev_waves
        |> List.concat
        |> List.filter (fun slug ->
             match List.assoc_opt slug by_slug with
             | Some lq -> lq.lq_status = Quest_map.Proposed && lq.lq_has_quest_json
             | None -> false) in
      let slices = Red_ink.slices_for_map ~map_only proposed_in_wave_order in
      let map_copy_rel = red_ink_copy_of lm.lm_path in
      let quest_pairs =
        if map_only then []
        else
          List.map (fun qslug ->
            let orig = Store.quest_json_path qslug in
            (orig, red_ink_copy_of orig)) proposed_in_wave_order in
      let copied_files = map_copy_rel :: List.map snd quest_pairs in
      let baseline_items = Red_ink.flatten_shape_scope lm.lm_raw in
      let baseline_metrics = Red_ink.spec_metrics_of_json lm.lm_raw in
      let shape_hash = Red_ink.shape_scope_hash lm.lm_raw in
      let artifact_sha256 = sha256_of_string lm.lm_raw in
      with_db_r (fun () ->
        Db.with_db ~path:db_path (fun db ->
          let repo_id = Repo_store.resolve_repo_id_for_write_in db ~db_path repo_root in
          let existing = load_events_in db ~repo_id ~target_kind:Red_ink.Map ~target_slug:m in
          let* next_seq =
            match Red_ink.fold ~target_kind:Red_ink.Map ~target_slug:m existing with
            | Ok s when Red_ink.is_open s ->
                cli_error Names.e_conflict
                  (`Assoc [ ("target_kind", json_str "map"); ("target_slug", json_str m) ])
                  ("Active red-ink session already exists for map " ^ m ^ "; use status, finish, or finish --cancel.") 1
            | Ok s -> Ok (s.s_last_seq + 1)
            | Error _ -> Ok 1 in
          let* () = write_file_r (Filename.concat root map_copy_rel) lm.lm_raw in
          let rec copy_quests = function
            | [] -> Ok ()
            | (orig, copy) :: rest ->
                let* qraw = read_file_r (Filename.concat root orig) in
                let* () = write_file_r (Filename.concat root copy) qraw in
                copy_quests rest in
          let* () = copy_quests quest_pairs in
          let scope = if map_only then "map-only" else "map" in
          let session_id =
            resolve_transition_session_id ~db ~repo_id ~root
              ~target_kind:Red_ink.Map ~target_slug:m in
          let ev =
            Red_ink.make_start_event ~seq:next_seq ~scope ~slices ~copied_files
              ~baseline_items ?baseline_metrics ~shape_hash ?session_id
              ~artifact_sha256 ~ts:(now_ts ()) () in
          Db.with_tx_immediate db (fun db ->
            append_event_in db ~repo_id ~target_kind:Red_ink.Map ~target_slug:m ev);
          match Red_ink.fold ~target_kind:Red_ink.Map ~target_slug:m (existing @ [ ev ]) with
          | Ok sess ->
              let graph_digest = Quest_map.graph_digest lm.lm_spec in
              Render.print_verdict ~fmt:"json" (Red_ink.render_status_json ~graph_digest sess);
              Ok 0
          | Error msg -> cli_error Names.e_db_error (`Assoc []) msg 1))

let apply_transition_r ?(check_unrecorded = false) ~target_slug build_cmd : (int, cli_err) result =
  let root = current_root () in
  let repo_root = Repo_store.resolve_main_root root in
  let db_path = Db.resolve_path () in
  with_db_r (fun () ->
    Db.with_db ~path:db_path (fun db ->
      let repo_id = Repo_store.resolve_repo_id_for_write_in db ~db_path repo_root in
      let* sess = resolve_session_in db ~repo_id (Some target_slug) in
      let snap = snapshot_artifact ~root sess in
      let cmd = build_cmd snap in
      let session_id =
        resolve_transition_session_id ~db ~repo_id ~root
          ~target_kind:sess.s_target_kind ~target_slug:sess.s_target_slug in
      match Red_ink.transition ?session_id ~artifact_sha256:snap.as_sha256 ~ts:(now_ts ()) sess cmd with
      | Error (code, msg) ->
          cli_error code
            (`Assoc [
              ("target_kind", json_str (Red_ink.target_kind_to_string sess.s_target_kind));
              ("target_slug", json_str sess.s_target_slug);
              ("current_slice", json_str sess.s_current_slice);
              ("breaker_state", json_str (Red_ink.breaker_state_to_string sess.s_breaker_state));
            ])
            msg 1
      | Ok ev ->
          let warnings =
            if check_unrecorded then eval_unrecorded_warnings ~db ~repo_id ~root sess
            else [] in
          Db.with_tx_immediate db (fun db ->
            append_event_in db ~repo_id ~target_kind:sess.s_target_kind ~target_slug:sess.s_target_slug ev);
          let sess' = Red_ink.apply_event sess ev in
          Render.print_verdict ~fmt:"json"
            (Red_ink.render_status_json ?graph_digest:snap.as_graph_digest ~warnings sess');
          Ok 0))

let do_tick_r args : (int, cli_err) result =
  let rec parse target pivot = function
    | [] -> Ok (target, pivot)
    | "--pivot" :: v :: rest ->
        if pivot <> None then cli_usage "duplicate flag --pivot"
        else parse target (Some v) rest
    | [ "--pivot" ] -> cli_usage "--pivot needs a value"
    | f :: _ when String.length f > 0 && f.[0] = '-' -> cli_usage ("unknown flag in bp3 red-ink tick: " ^ f)
    | pos :: rest ->
        if target <> None then cli_usage ("unexpected extra positional in bp3 red-ink tick: " ^ pos)
        else parse (Some pos) pivot rest in
  let* (target_opt, pivot_note) = parse None None args in
  match target_opt with
  | None -> cli_usage "bp3 red-ink tick requires <target>"
  | Some target_slug ->
      apply_transition_r ~target_slug (fun snap ->
        Red_ink.Cmd_tick { pivot_note; shape_hash = snap.as_shape_hash })

let do_advance_r args : (int, cli_err) result =
  let rec parse target quote = function
    | [] -> Ok (target, quote)
    | ("--owner-quote" | "--owner-lgtm") :: v :: rest ->
        if quote <> None then cli_usage "duplicate flag --owner-quote"
        else parse target (Some v) rest
    | [ ("--owner-quote" | "--owner-lgtm") as f ] -> cli_usage (f ^ " needs a value")
    | f :: _ when String.length f > 0 && f.[0] = '-' -> cli_usage ("unknown flag in bp3 red-ink advance: " ^ f)
    | pos :: rest ->
        if target <> None then cli_usage ("unexpected extra positional in bp3 red-ink advance: " ^ pos)
        else parse (Some pos) quote rest in
  let* (target_opt, quote_opt) = parse None None args in
  match target_opt with
  | None -> cli_usage "bp3 red-ink advance requires <target>"
  | Some target_slug ->
      let owner_quote = Option.value quote_opt ~default:"" in
      apply_transition_r ~check_unrecorded:true ~target_slug (fun snap ->
        Red_ink.Cmd_advance {
          owner_quote;
          shape_hash = snap.as_shape_hash;
          baseline_items = snap.as_baseline_items;
          baseline_metrics = snap.as_baseline_metrics;
        })

let do_back_r args : (int, cli_err) result =
  let rec parse target to_slice reason = function
    | [] -> Ok (target, to_slice, reason)
    | "--to" :: v :: rest ->
        if to_slice <> None then cli_usage "duplicate flag --to"
        else parse target (Some v) reason rest
    | "--reason" :: v :: rest ->
        if reason <> None then cli_usage "duplicate flag --reason"
        else parse target to_slice (Some v) rest
    | [ ("--to" | "--reason") as f ] -> cli_usage (f ^ " needs a value")
    | f :: _ when String.length f > 0 && f.[0] = '-' -> cli_usage ("unknown flag in bp3 red-ink back: " ^ f)
    | pos :: rest ->
        if target <> None then cli_usage ("unexpected extra positional in bp3 red-ink back: " ^ pos)
        else parse (Some pos) to_slice reason rest in
  let* (target_opt, to_opt, reason_opt) = parse None None None args in
  match target_opt, to_opt with
  | None, _ -> cli_usage "bp3 red-ink back requires <target>"
  | _, None -> cli_usage "bp3 red-ink back requires --to <slice>"
  | Some target_slug, Some target_slice ->
      let reason = Option.value reason_opt ~default:"" in
      apply_transition_r ~target_slug (fun snap ->
        Red_ink.Cmd_back { target_slice; reason; shape_hash = snap.as_shape_hash })

let do_resume_r args : (int, cli_err) result =
  let rec parse target diag quote = function
    | [] -> Ok (target, diag, quote)
    | "--diagnosis" :: v :: rest ->
        if diag <> None then cli_usage "duplicate flag --diagnosis"
        else parse target (Some v) quote rest
    | "--owner-quote" :: v :: rest ->
        if quote <> None then cli_usage "duplicate flag --owner-quote"
        else parse target diag (Some v) rest
    | [ ("--diagnosis" | "--owner-quote") as f ] -> cli_usage (f ^ " needs a value")
    | f :: _ when String.length f > 0 && f.[0] = '-' -> cli_usage ("unknown flag in bp3 red-ink resume: " ^ f)
    | pos :: rest ->
        if target <> None then cli_usage ("unexpected extra positional in bp3 red-ink resume: " ^ pos)
        else parse (Some pos) diag quote rest in
  let* (target_opt, diag_opt, quote_opt) = parse None None None args in
  match target_opt with
  | None -> cli_usage "bp3 red-ink resume requires <target>"
  | Some target_slug ->
      let diagnosis = Option.value diag_opt ~default:"" in
      let owner_quote = Option.value quote_opt ~default:"" in
      apply_transition_r ~target_slug (fun snap ->
        Red_ink.Cmd_resume { diagnosis; owner_quote; shape_hash = snap.as_shape_hash })

let do_status_r args : (int, cli_err) result =
  let rec parse target fmt fmt_set = function
    | [] -> Ok (target, fmt)
    | "--format" :: v :: rest ->
        if fmt_set then cli_usage "duplicate flag --format"
        else if v <> "json" && v <> "table" && v <> "handoff" then
          cli_usage "--format must be json, table, or handoff"
        else parse target v true rest
    | [ "--format" ] -> cli_usage "--format needs a value"
    | f :: _ when String.length f > 0 && f.[0] = '-' -> cli_usage ("unknown flag in bp3 red-ink status: " ^ f)
    | pos :: rest ->
        if target <> None then cli_usage ("unexpected extra positional in bp3 red-ink status: " ^ pos)
        else parse (Some pos) fmt fmt_set rest in
  let* (target_opt, fmt) = parse None "json" false args in
  let root = current_root () in
  let repo_root = Repo_store.resolve_main_root root in
  let db_path = Db.resolve_path () in
  if db_path <> ":memory:" && not (Sys.file_exists db_path) then
    cli_not_found "red-ink session" (Option.value target_opt ~default:"(no active session)")
  else
    with_db_r (fun () ->
      Db.with_db ~path:db_path (fun db ->
        match Repo_store.resolve_repo_id_for_read_in db repo_root with
        | None -> cli_not_found "red-ink session" (Option.value target_opt ~default:"(no active session)")
        | Some repo_id ->
            let* sess = resolve_session_in db ~repo_id target_opt in
            let (live_sha, live_dg) =
              if Red_ink.is_open sess then
                let snap = snapshot_artifact ~root sess in
                let sha_opt = if snap.as_sha256 <> "" then Some snap.as_sha256 else None in
                (sha_opt, snap.as_graph_digest)
              else (None, None) in
            let warnings = eval_unrecorded_warnings ~db ~repo_id ~root sess in
            (match fmt with
             | "handoff" ->
                 print_string (Red_ink.compact_handoff ?artifact_sha256:live_sha ?graph_digest:live_dg sess)
             | "table" ->
                 print_string (Red_ink.render_status_table ~warnings sess)
             | _ ->
                 Render.print_verdict ~fmt:"json"
                   (Red_ink.render_status_json ?artifact_sha256:live_sha ?graph_digest:live_dg ~warnings sess));
            Ok 0))

let do_finish_r args : (int, cli_err) result =
  let rec parse target cancel = function
    | [] -> Ok (target, cancel)
    | "--cancel" :: rest ->
        if cancel then cli_usage "duplicate flag --cancel"
        else parse target true rest
    | f :: _ when String.length f > 0 && f.[0] = '-' -> cli_usage ("unknown flag in bp3 red-ink finish: " ^ f)
    | pos :: rest ->
        if target <> None then cli_usage ("unexpected extra positional in bp3 red-ink finish: " ^ pos)
        else parse (Some pos) cancel rest in
  let* (target_opt, cancel) = parse None false args in
  match target_opt with
  | None -> cli_usage "bp3 red-ink finish requires <target>"
  | Some target_slug ->
      let root = current_root () in
      let repo_root = Repo_store.resolve_main_root root in
      let db_path = Db.resolve_path () in
      with_db_r (fun () ->
        Db.with_db ~path:db_path (fun db ->
          let repo_id = Repo_store.resolve_repo_id_for_write_in db ~db_path repo_root in
          let* sess = resolve_session_in db ~repo_id (Some target_slug) in
          let snap = snapshot_artifact ~root sess in
          let session_id =
            resolve_transition_session_id ~db ~repo_id ~root
              ~target_kind:sess.s_target_kind ~target_slug:sess.s_target_slug in
          let* ev =
            match Red_ink.transition ?session_id ~artifact_sha256:snap.as_sha256 ~ts:(now_ts ()) sess (Red_ink.Cmd_finish { cancel }) with
            | Ok ev -> Ok ev
            | Error (code, msg) ->
                cli_error code
                  (`Assoc [
                    ("target_kind", json_str (Red_ink.target_kind_to_string sess.s_target_kind));
                    ("target_slug", json_str sess.s_target_slug);
                    ("breaker_state", json_str (Red_ink.breaker_state_to_string sess.s_breaker_state));
                  ])
                  msg 1 in
          let* () =
            if cancel then begin
              List.iter (fun rel -> remove_file_if_exists (Filename.concat root rel)) sess.s_copied_files;
              Ok ()
            end else begin
              let* () = validate_all_copies ~root sess.s_copied_files in
              adopt_all_copies ~root sess.s_copied_files
            end in
          Db.with_tx_immediate db (fun db ->
            append_event_in db ~repo_id ~target_kind:sess.s_target_kind ~target_slug:sess.s_target_slug ev);
          let sess' = Red_ink.apply_event sess ev in
          Render.print_verdict ~fmt:"json"
            (Red_ink.render_status_json ?graph_digest:snap.as_graph_digest sess');
          Ok 0))

let run = function
  | [] -> print_string help_red_ink; 0
  | h :: _ when is_help h -> print_string help_red_ink; 0
  | "start" :: rest when List.exists is_help rest -> print_string help_red_ink; 0
  | "start" :: rest -> unwrap_cli_result (do_start_r rest)
  | "tick" :: rest when List.exists is_help rest -> print_string help_red_ink; 0
  | "tick" :: rest -> unwrap_cli_result (do_tick_r rest)
  | "advance" :: rest when List.exists is_help rest -> print_string help_red_ink; 0
  | "advance" :: rest -> unwrap_cli_result (do_advance_r rest)
  | "back" :: rest when List.exists is_help rest -> print_string help_red_ink; 0
  | "back" :: rest -> unwrap_cli_result (do_back_r rest)
  | "resume" :: rest when List.exists is_help rest -> print_string help_red_ink; 0
  | "resume" :: rest -> unwrap_cli_result (do_resume_r rest)
  | "status" :: rest when List.exists is_help rest -> print_string help_red_ink; 0
  | "status" :: rest -> unwrap_cli_result (do_status_r rest)
  | "finish" :: rest when List.exists is_help rest -> print_string help_red_ink; 0
  | "finish" :: rest -> unwrap_cli_result (do_finish_r rest)
  | sub :: _ ->
      usage ("unknown bp3 red-ink verb: " ^ sub ^ " (expected start, tick, advance, back, resume, status, finish)")
