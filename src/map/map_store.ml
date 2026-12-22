(* map_store — thin SQLite CRUD for active map FSM (`maps` + append-only
   `map_events`, schema v3). Lives in bp3_map (one-way dep on bp3_db,
   bp3_repo, bp3_quest). Pure event-fold rules stay in Quest_map.
   All operations return ('a, Gitx.cli_err) result and never raise Verdict. *)

open Gitx
open Syntax.Result_syntax

type map_row = {
  mr_slug : string;
  mr_status : Quest_map.map_status;
  mr_branch : string;
  mr_current_wave : int;
  mr_started_at : string;
  mr_landed_at : string option;
}

let wrap_db_r f : ('a, cli_err) result =
  try f ()
  with
  | Db.Error (code, j) -> Store.cli_error_of_db_error code j
  | Sqlite3.Error m ->
      cli_error Names.e_db_error (`Assoc [ ("detail", json_str m) ]) ("SQLite error: " ^ m) 1

let status_of_db s =
  match Quest_map.map_status_of_string s with
  | Some st -> st
  | None -> Quest_map.Map_active

let opt_text = function
  | Some s when s <> "" -> Sqlite3.Data.TEXT s
  | _ -> Sqlite3.Data.NULL

let opt_int = function
  | Some n -> Sqlite3.Data.INT (Int64.of_int n)
  | None -> Sqlite3.Data.NULL

let row_of_sql (row : Sqlite3.Data.t array) =
  {
    mr_slug = Db.data_to_str row.(0);
    mr_status = status_of_db (Db.data_to_str row.(1));
    mr_branch = Db.data_to_str row.(2);
    mr_current_wave = max 1 (Db.data_to_int row.(3));
    mr_started_at = Db.data_to_str row.(4);
    mr_landed_at = Db.data_to_str_opt row.(5);
  }

let event_of_sql (row : Sqlite3.Data.t array) : Quest_map.map_event =
  {
    me_id = Db.data_to_int row.(0);
    me_ts = Db.data_to_str row.(1);
    me_edge = Db.data_to_str row.(2);
    me_wave = Db.data_to_int_opt row.(3);
    me_quest = Db.data_to_str_opt row.(4);
    me_commit_sha = Db.data_to_str_opt row.(5);
    me_decider = Db.data_to_str_opt row.(6);
    me_reason = Db.data_to_str row.(7);
  }

let with_repo_read_r ~root ~default f : ('a, cli_err) result =
  let db_path = Db.resolve_path () in
  if db_path <> ":memory:" && not (Sys.file_exists db_path) then Ok default
  else
    wrap_db_r (fun () ->
        let repo_root = Repo_store.resolve_main_root root in
        Db.with_db ~path:db_path (fun db ->
            match Repo_store.resolve_repo_id_for_read_in db repo_root with
            | None -> Ok default
            | Some repo_id -> Ok (f db repo_id)))

let with_repo_write_r ~root f : ('a, cli_err) result =
  let db_path = Db.resolve_path () in
  let repo_root = Repo_store.resolve_main_root root in
  wrap_db_r (fun () ->
      Db.with_db ~path:db_path (fun db ->
          let repo_id = Repo_store.resolve_repo_id_for_write_in db ~db_path repo_root in
          Db.with_tx_immediate db (fun db -> f db repo_id)))

let get_map_in db ~repo_id slug =
  match
    Db.query_rows db
      "SELECT slug, status, map_branch, current_wave, started_at, landed_at \
       FROM maps WHERE repo_id = ? AND slug = ?;"
      [ Sqlite3.Data.INT (Int64.of_int repo_id); Sqlite3.Data.TEXT slug ]
  with
  | row :: _ -> Some (row_of_sql row)
  | [] -> None

let append_event_in db ~repo_id ~slug ~edge ?wave ?quest ?commit_sha ?decider ~reason () =
  let ts = Db.now_ts () in
  Db.exec_params db
    "INSERT INTO map_events \
     (repo_id, map_slug, ts, edge, wave, quest, commit_sha, decider, reason) \
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);"
    [
      Sqlite3.Data.INT (Int64.of_int repo_id);
      Sqlite3.Data.TEXT slug;
      Sqlite3.Data.TEXT ts;
      Sqlite3.Data.TEXT edge;
      opt_int wave;
      opt_text quest;
      opt_text commit_sha;
      opt_text decider;
      Sqlite3.Data.TEXT reason;
    ]

let get_map ~root slug =
  with_repo_read_r ~root ~default:None (fun db repo_id ->
      get_map_in db ~repo_id slug)

let list_maps ~root =
  with_repo_read_r ~root ~default:[] (fun db repo_id ->
      Db.query_rows db
        "SELECT slug, status, map_branch, current_wave, started_at, landed_at \
         FROM maps WHERE repo_id = ? ORDER BY slug ASC;"
        [ Sqlite3.Data.INT (Int64.of_int repo_id) ]
      |> List.map row_of_sql)

let list_active_maps ~root =
  with_repo_read_r ~root ~default:[] (fun db repo_id ->
      Db.query_rows db
        "SELECT slug, status, map_branch, current_wave, started_at, landed_at \
         FROM maps WHERE repo_id = ? AND status = 'active' ORDER BY slug ASC;"
        [ Sqlite3.Data.INT (Int64.of_int repo_id) ]
      |> List.map row_of_sql)

let list_events_in db ~repo_id ~slug =
  Db.query_rows db
    "SELECT id, ts, edge, wave, quest, commit_sha, decider, reason \
     FROM map_events WHERE repo_id = ? AND map_slug = ? ORDER BY id ASC;"
    [ Sqlite3.Data.INT (Int64.of_int repo_id); Sqlite3.Data.TEXT slug ]
  |> List.map event_of_sql

let list_events ~root slug =
  with_repo_read_r ~root ~default:[] (fun db repo_id -> list_events_in db ~repo_id ~slug)

let illegal_map_edge_r ~slug ~status ~edge =
  cli_error Names.e_illegal_edge
    (`Assoc
      [
        ("map", json_str slug);
        ("status", json_str (Quest_map.map_status_to_string status));
        ("edge", json_str edge);
      ])
    (Printf.sprintf "Cannot run %s on map %s in state %s." edge slug
       (Quest_map.map_status_to_string status))
    1

let check_can_start ~root ~slug : (unit, cli_err) result =
  let* existing = get_map ~root slug in
  match existing with
  | Some r when r.mr_status = Quest_map.Map_landed || r.mr_status = Quest_map.Map_canceled ->
      illegal_map_edge_r ~slug ~status:r.mr_status ~edge:"start"
  | _ -> Ok ()

let start_map ~root ~slug ~branch ~decider ~reason : (map_row * bool, cli_err) result =
  with_repo_write_r ~root (fun db repo_id ->
      match get_map_in db ~repo_id slug with
      | Some r when r.mr_status = Quest_map.Map_active ->
          Ok (r, true)
      | Some r ->
          illegal_map_edge_r ~slug ~status:r.mr_status ~edge:"start"
      | None ->
          let ts = Db.now_ts () in
          Db.exec_params db
            "INSERT INTO maps (repo_id, slug, status, map_branch, current_wave, started_at, landed_at) \
             VALUES (?, ?, 'active', ?, 1, ?, NULL);"
            [
              Sqlite3.Data.INT (Int64.of_int repo_id);
              Sqlite3.Data.TEXT slug;
              Sqlite3.Data.TEXT branch;
              Sqlite3.Data.TEXT ts;
            ];
          append_event_in db ~repo_id ~slug ~edge:"start" ~wave:1 ~decider ~reason ();
          let r =
            {
              mr_slug = slug;
              mr_status = Quest_map.Map_active;
              mr_branch = branch;
              mr_current_wave = 1;
              mr_started_at = ts;
              mr_landed_at = None;
            } in
          Ok (r, false))

let start_if_needed ~root ~slug ~branch : (unit, cli_err) result =
  let map_file =
    Filename.concat (Filename.concat (Filename.concat root Layout.maps_dir) slug) Layout.map_file in
  if Sys.file_exists map_file && not (Sys.is_directory map_file) then
    let+ _ = start_map ~root ~slug ~branch ~decider:"auto" ~reason:"desk prepare --map" in
    ()
  else Ok ()

let require_active_in db ~repo_id ~slug ~edge =
  match get_map_in db ~repo_id slug with
  | Some r when r.mr_status = Quest_map.Map_active -> Ok r
  | Some r -> illegal_map_edge_r ~slug ~status:r.mr_status ~edge
  | None -> illegal_map_edge_r ~slug ~status:Quest_map.Map_proposed ~edge

let unlock_quest ~root ~slug ~quest ~decider ~reason : (map_row, cli_err) result =
  with_repo_write_r ~root (fun db repo_id ->
      let* r = require_active_in db ~repo_id ~slug ~edge:"unlock" in
      append_event_in db ~repo_id ~slug ~edge:"quest_unlocked"
        ~wave:r.mr_current_wave ~quest ~decider ~reason ();
      Ok r)

(* Serialize compare-and-append. A retry after losing the reply is a read,
   not another edge, even when the map has since advanced. *)
let checkpoint ~root ~slug ~edge ~quest ~wave ~commit_sha ~events ~verify append =
  with_repo_write_r ~root (fun db repo_id ->
      let* r = require_active_in db ~repo_id ~slug ~edge in
      let current = list_events_in db ~repo_id ~slug in
      let same_key (e : Quest_map.map_event) =
        e.me_edge = edge && e.me_quest = quest
        && (quest <> None || e.me_wave = Some wave) in
      let stale () =
        cli_error Names.e_stale_world
          (`Assoc [ ("map", json_str slug); ("current_wave", `Int r.mr_current_wave) ])
          "Checkpoint changed or conflicts with recorded history; re-read map r and map wave." 1 in
      match List.find_opt same_key (List.rev current) with
      | Some e when e.me_commit_sha = Some commit_sha ->
          Ok (r, Option.value e.me_wave ~default:wave, true)
      | Some _ -> stale ()
      | None when wave <> r.mr_current_wave || current <> events -> stale ()
      | None ->
          let* () = verify r.mr_branch in
          Ok (append db repo_id r, wave, false))

let record_quest_started ~root ~slug ~quest ~wave ~commit_sha ~events ~verify =
  with_repo_write_r ~root (fun db repo_id ->
      let* r = require_active_in db ~repo_id ~slug ~edge:"quest_started" in
      let current = list_events_in db ~repo_id ~slug in
      (* A sibling desk changes no dependency or unlock. Only compare
         checkpoint evidence; deduplicate starts against the full log. *)
      let evidence = List.filter (fun e ->
        e.Quest_map.me_edge <> "quest_started" || e.me_wave <> Some wave) in
      if r.mr_current_wave <> wave || evidence current <> evidence events then
        cli_error Names.e_stale_world (`Assoc [ "map", json_str slug ])
          "Map changed during desk preparation. Re-read the current wave." 1
      else
        let+ () = verify r.mr_branch in
        if not (List.exists (fun e ->
          e.Quest_map.me_edge = "quest_started" && e.me_wave = Some wave
          && e.me_quest = Some quest) current) then
          append_event_in db ~repo_id ~slug ~edge:"quest_started"
            ~wave ~quest ~commit_sha ~decider:"auto"
            ~reason:"quest desk started on map branch" ())

let record_merged ~root ~slug ~quest ~wave ~commit_sha ~decider ~reason ~events ~verify =
  checkpoint ~root ~slug ~edge:"quest_merged" ~quest:(Some quest) ~wave ~commit_sha
    ~events ~verify (fun db repo_id r ->
      append_event_in db ~repo_id ~slug ~edge:"quest_merged"
        ~wave ~quest ~commit_sha ~decider ~reason ();
      r)

let record_wave_pass ~root ~slug ~wave ~commit_sha ~decider ~reason ~events ~verify =
  checkpoint ~root ~slug ~edge:"wave_pass" ~quest:None ~wave ~commit_sha
    ~events ~verify (fun db repo_id r ->
      let next_wave = wave + 1 in
      Db.exec_params db
        "UPDATE maps SET current_wave = ? WHERE repo_id = ? AND slug = ?;"
        [
          Sqlite3.Data.INT (Int64.of_int next_wave);
          Sqlite3.Data.INT (Int64.of_int repo_id);
          Sqlite3.Data.TEXT slug;
        ];
      append_event_in db ~repo_id ~slug ~edge:"wave_pass"
        ~wave ~commit_sha ~decider ~reason ();
      { r with mr_current_wave = next_wave })

let cancel_map ~root ~slug ~decider ~reason : (map_row, cli_err) result =
  with_repo_write_r ~root (fun db repo_id ->
      let* r = require_active_in db ~repo_id ~slug ~edge:"cancel" in
      Db.exec_params db
        "UPDATE maps SET status = 'canceled' WHERE repo_id = ? AND slug = ?;"
        [
          Sqlite3.Data.INT (Int64.of_int repo_id);
          Sqlite3.Data.TEXT slug;
        ];
      append_event_in db ~repo_id ~slug ~edge:"cancel"
        ~wave:r.mr_current_wave ~decider ~reason ();
      Ok { r with mr_status = Quest_map.Map_canceled })

let promote_map ~root ~slug ~branch ~commit_sha ~decider ~reason : (unit, cli_err) result =
  with_repo_write_r ~root (fun db repo_id ->
      let ts = Db.now_ts () in
      let* wave =
        match get_map_in db ~repo_id slug with
        | Some r when r.mr_status = Quest_map.Map_landed || r.mr_status = Quest_map.Map_canceled ->
            illegal_map_edge_r ~slug ~status:r.mr_status ~edge:"promote"
        | Some r ->
            Db.exec_params db
              "UPDATE maps SET status = 'landed', landed_at = ? WHERE repo_id = ? AND slug = ?;"
              [
                Sqlite3.Data.TEXT ts;
                Sqlite3.Data.INT (Int64.of_int repo_id);
                Sqlite3.Data.TEXT slug;
              ];
            Ok r.mr_current_wave
        | None ->
            Db.exec_params db
              "INSERT INTO maps (repo_id, slug, status, map_branch, current_wave, started_at, landed_at) \
               VALUES (?, ?, 'landed', ?, 1, ?, ?);"
              [
                Sqlite3.Data.INT (Int64.of_int repo_id);
                Sqlite3.Data.TEXT slug;
                Sqlite3.Data.TEXT branch;
                Sqlite3.Data.TEXT ts;
                Sqlite3.Data.TEXT ts;
              ];
            Ok 1 in
      append_event_in db ~repo_id ~slug ~edge:"promote"
        ~wave ~commit_sha ~decider ~reason ();
      Ok ())
