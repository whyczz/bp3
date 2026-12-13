(* db_backup — cloud-safe VACUUM INTO backups and integrity health checks.
   Pure snapshot naming/pruning and sandbox_hint logic separated from
   thin SQLite/filesystem I/O shell; linear Result_syntax pipelines. *)

let default_keep = 14

type backup_result = {
  bk_source : string;
  bk_snapshot : string;
  bk_latest : string;
  bk_bytes : int;
  bk_pruned : string list;
}

type check_result = {
  ck_path : string;
  ck_schema_version : int;
  ck_integrity : string;
  ck_foreign_keys : string;
  ck_warnings : string list;
  ck_counts : Db.db_counts;
  ck_sandbox_hint : Yojson.Safe.t;
}

let is_digit c = c >= '0' && c <= '9'

(* Strict match for ^bp3-[0-9]{4}-[0-9]{2}-[0-9]{2}\.sqlite$ (21 chars). *)
let is_daily_snapshot_name name =
  String.length name = 21
  && String.sub name 0 4 = "bp3-"
  && is_digit name.[4]
  && is_digit name.[5]
  && is_digit name.[6]
  && is_digit name.[7]
  && name.[8] = '-'
  && is_digit name.[9]
  && is_digit name.[10]
  && name.[11] = '-'
  && is_digit name.[12]
  && is_digit name.[13]
  && String.sub name 14 7 = ".sqlite"

let select_pruned_snapshots ~keep entries =
  if keep < 1 then []
  else
    let daily =
      entries
      |> List.filter is_daily_snapshot_name
      |> List.sort (fun a b -> String.compare b a)
    in
    let rec drop n xs =
      match (n, xs) with
      | 0, rest -> rest
      | _, [] -> []
      | k, _ :: rest -> drop (k - 1) rest
    in
    drop keep daily |> List.sort String.compare

let utc_date_of_time t =
  let tm = Unix.gmtime t in
  Printf.sprintf "%04d-%02d-%02d"
    (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday

let sandbox_hint_json db_path =
  let dir = Filename.dirname db_path in
  let dir_slash = if String.ends_with ~suffix:"/" dir then dir else dir ^ "/" in
  `Assoc
    [
      ("settings_file", Db.json_str "~/.gemini/antigravity-cli/settings.json");
      ( "read_only_note",
        Db.json_str
          "bp3 never modifies harness settings automatically; add these allow rules to permit bp3.sqlite under terminal sandboxes."
      );
      ( "allow_rules",
        `List
          [
            Db.json_str ("read_file(" ^ dir_slash ^ ")");
            Db.json_str ("write_file(" ^ dir_slash ^ ")");
          ] );
    ]

let unlink_if_exists p =
  try Unix.unlink p with Unix.Unix_error (Unix.ENOENT, _, _) -> ()

let rmdir_if_exists p =
  try Unix.rmdir p with Unix.Unix_error ((Unix.ENOENT | Unix.ENOTEMPTY), _, _) -> ()

let copy_atomic ~src ~dst =
  let dir = Filename.dirname dst in
  let tmp =
    Filename.concat dir
      (Printf.sprintf ".bp3-snap.%d.%d.tmp" (Unix.getpid ()) (Random.int 1_000_000))
  in
  let buf = Bytes.create 65536 in
  let write_tmp () =
    let ic = open_in_bin src in
    Fun.protect
      ~finally:(fun () -> close_in_noerr ic)
      (fun () ->
        let oc = open_out_bin tmp in
        Fun.protect
          ~finally:(fun () -> close_out_noerr oc)
          (fun () ->
            let rec loop total =
              let n = input ic buf 0 (Bytes.length buf) in
              if n = 0 then total
              else begin
                output oc buf 0 n;
                loop (total + n)
              end
            in
            let total = loop 0 in
            flush oc;
            total))
  in
  try
    let bytes = write_tmp () in
    Unix.rename tmp dst;
    Ok bytes
  with
  | Sys_error m ->
      unlink_if_exists tmp;
      Error (1, Db.err_json "E_DB_ERROR" (`Assoc [ ("detail", Db.json_str m) ]) ("Backup copy failed: " ^ m))
  | Unix.Unix_error (e, fn, arg) ->
      unlink_if_exists tmp;
      let msg = Printf.sprintf "%s %s: %s" fn arg (Unix.error_message e) in
      Error (1, Db.err_json "E_DB_ERROR" (`Assoc [ ("detail", Db.json_str msg) ]) ("Backup copy failed: " ^ msg))

let verify_integrity_raw db =
  let stmt =
    try Ok (Sqlite3.prepare db "PRAGMA integrity_check;")
    with Sqlite3.Error m ->
      Error (1, Db.err_json "E_DB_CORRUPT" (`Assoc [ ("detail", Db.json_str m) ]) ("SQLite integrity failure: " ^ m))
  in
  let open Db.Result_syntax in
  let* stmt = stmt in
  Fun.protect
    ~finally:(fun () -> ignore (Sqlite3.finalize stmt))
    (fun () ->
      let rec collect acc =
        match Sqlite3.step stmt with
        | Sqlite3.Rc.ROW ->
            let row = Sqlite3.row_data stmt in
            let s = if Array.length row > 0 then Db.data_to_str row.(0) else "" in
            collect (s :: acc)
        | Sqlite3.Rc.DONE -> Ok (List.rev acc)
        | (Sqlite3.Rc.CORRUPT | Sqlite3.Rc.NOTADB) as rc ->
            let detail = Printf.sprintf "%s: %s" (Sqlite3.Rc.to_string rc) (Sqlite3.errmsg db) in
            Error (1, Db.err_json "E_DB_CORRUPT" (`Assoc [ ("detail", Db.json_str detail) ]) ("SQLite integrity failure: " ^ detail))
        | rc ->
            let detail = Printf.sprintf "integrity_check (%s): %s" (Sqlite3.Rc.to_string rc) (Sqlite3.errmsg db) in
            Error (1, Db.err_json "E_DB_ERROR" (`Assoc [ ("detail", Db.json_str detail) ]) ("SQLite error: " ^ detail))
      in
      let* rows = collect [] in
      match rows with
      | [ "ok" ] -> Ok "ok"
      | other ->
          let detail = String.concat "; " other in
          Error (1, Db.err_json "E_DB_CORRUPT" (`Assoc [ ("detail", Db.json_str detail) ]) ("SQLite integrity failure: " ^ detail)))

let verify_snapshot_file path =
  let open Db.Result_syntax in
  let* db =
    try Ok (Sqlite3.db_open ~mode:`READONLY path)
    with Sqlite3.Error m ->
      Error (1, Db.err_json "E_DB_CORRUPT" (`Assoc [ ("detail", Db.json_str m) ]) ("Cannot open snapshot: " ^ m))
  in
  Fun.protect
    ~finally:(fun () -> ignore (Sqlite3.db_close db))
    (fun () ->
      let+ _ = verify_integrity_raw db in
      ())

let resolve_backup_dest ~to_dir db =
  match Db.non_empty to_dir with
  | Some d -> Ok d
  | None -> (
      match Db.non_empty (Sys.getenv_opt "BP3_BACKUP_DIR") with
      | Some d -> Ok d
      | None -> (
          match Kv_config.get_in db "backup_dir" with
          | Some d when String.trim d <> "" -> Ok (String.trim d)
          | _ ->
              Error
                ( 2,
                  Db.err_json "E_BACKUP_CONFIG"
                    (`Assoc [ ("detail", Db.json_str "backup destination is not configured") ])
                    "Pass --to <dir>, set BP3_BACKUP_DIR, or run: bp3 db config set backup_dir <dir>"
                )))

let resolve_backup_keep ~keep db =
  let k =
    match keep with
    | Some n -> n
    | None -> Option.value ~default:default_keep (Kv_config.get_int_in db "backup_keep")
  in
  if k < 1 then
    Error
      ( 2,
        Db.err_json "E_BACKUP_CONFIG"
          (`Assoc [ ("keep", `Int k) ])
          "--keep must be >= 1" )
  else Ok k

let prune_dest ~dest ~keep =
  let entries =
    try Sys.readdir dest |> Array.to_list
    with Sys_error _ -> []
  in
  let to_prune = select_pruned_snapshots ~keep entries in
  List.iter (fun name -> unlink_if_exists (Filename.concat dest name)) to_prune;
  to_prune

let backup ?path ?to_dir ?keep () =
  let open Db.Result_syntax in
  let source = match path with Some p -> p | None -> Db.resolve_path () in
  let run_with_db db =
    let* dest = resolve_backup_dest ~to_dir db in
    let* keep_n = resolve_backup_keep ~keep db in
    let tmp_dir = Filename.temp_dir "bp3-backup." "" in
    let tmp_snap = Filename.concat tmp_dir "bp3-snap.sqlite" in
    Fun.protect
      ~finally:(fun () ->
        unlink_if_exists tmp_snap;
        rmdir_if_exists tmp_dir)
      (fun () ->
        Db.exec_params db "VACUUM INTO ?;" [ Sqlite3.Data.TEXT tmp_snap ];
        let* () = verify_snapshot_file tmp_snap in
        Db.mkdir_p dest;
        let date = utc_date_of_time (Unix.gettimeofday ()) in
        let snap_dst = Filename.concat dest (Printf.sprintf "bp3-%s.sqlite" date) in
        let latest_dst = Filename.concat dest "bp3-latest.sqlite" in
        let* bytes = copy_atomic ~src:tmp_snap ~dst:snap_dst in
        let* _ = copy_atomic ~src:tmp_snap ~dst:latest_dst in
        let pruned = prune_dest ~dest ~keep:keep_n in
        Ok
          {
            bk_source = source;
            bk_snapshot = snap_dst;
            bk_latest = latest_dst;
            bk_bytes = bytes;
            bk_pruned = pruned;
          })
  in
  try Db.with_db ~path:source run_with_db
  with Db.Error (code, json) -> Error (code, json)

let check ?path () =
  let open Db.Result_syntax in
  let p = match path with Some p -> p | None -> Db.resolve_path () in
  try
    if p <> ":memory:" then Db.mkdir_p (Filename.dirname p);
    let db =
      try Sqlite3.db_open p
      with
      | Sqlite3.Error m -> Db.db_error (Printf.sprintf "open %s: %s" p m)
      | Sys_error m -> Db.db_error m
    in
    Fun.protect
      ~finally:(fun () -> ignore (Sqlite3.db_close db))
      (fun () ->
        Db.exec_sql db "PRAGMA busy_timeout = 5000;";
        let* integrity = verify_integrity_raw db in
        ignore (Db.query_str db "PRAGMA journal_mode = WAL;" []);
        Db.exec_sql db "PRAGMA foreign_keys = ON;";
        Db.migrate ~db_path:p db;
        let fk_rows = Db.query_rows db "PRAGMA foreign_key_check;" [] in
        let* foreign_keys =
          match fk_rows with
          | [] -> Ok "ok"
          | rows ->
              let detail =
                Printf.sprintf "%d foreign key violation(s)" (List.length rows)
              in
              Error
                ( 1,
                  Db.err_json "E_DB_CORRUPT"
                    (`Assoc [ ("detail", Db.json_str detail); ("violations", `Int (List.length rows)) ])
                    ("SQLite foreign key check failed: " ^ detail) )
        in
        let schema_version = Db.query_int db "PRAGMA user_version;" [] in
        let counts = Db.counts_in db in
        Ok
          {
            ck_path = p;
            ck_schema_version = schema_version;
            ck_integrity = integrity;
            ck_foreign_keys = foreign_keys;
            ck_warnings = Db.warnings_for_path p;
            ck_counts = counts;
            ck_sandbox_hint = sandbox_hint_json p;
          })
  with
  | Db.Error (code, json) -> Error (code, json)
  | Sqlite3.Error m ->
      Error (1, Db.err_json "E_DB_ERROR" (`Assoc [ ("detail", Db.json_str m) ]) ("SQLite error: " ^ m))
  | Sys_error m ->
      Error (1, Db.err_json "E_DB_ERROR" (`Assoc [ ("detail", Db.json_str m) ]) ("SQLite error: " ^ m))
  | Unix.Unix_error (e, fn, arg) ->
      let msg = Printf.sprintf "%s %s: %s" fn arg (Unix.error_message e) in
      Error (1, Db.err_json "E_DB_ERROR" (`Assoc [ ("detail", Db.json_str msg) ]) ("SQLite error: " ^ msg))

let backup_result_json (r : backup_result) =
  `Assoc
    [
      ("ok", `Bool true);
      ("source", Db.json_str r.bk_source);
      ("snapshot", Db.json_str r.bk_snapshot);
      ("latest", Db.json_str r.bk_latest);
      ("bytes", `Int r.bk_bytes);
      ("integrity", Db.json_str "ok");
      ("pruned", `List (List.map Db.json_str r.bk_pruned));
    ]

let check_result_json (r : check_result) =
  `Assoc
    [
      ("ok", `Bool true);
      ("db_path", Db.json_str r.ck_path);
      ("schema_version", `Int r.ck_schema_version);
      ("integrity", Db.json_str r.ck_integrity);
      ("foreign_keys", Db.json_str r.ck_foreign_keys);
      ("warnings", `List (List.map Db.json_str r.ck_warnings));
      ("counts", Db.counts_json r.ck_counts);
      ("sandbox_hint", r.ck_sandbox_hint);
    ]
