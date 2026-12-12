(* registry_store — thin SQLite v5 append-only `deployments` persistence.
   Strictly read-only when BP3_DB does not exist on read queries (never creates
   the DB file on `list`, `find`, `status`, or `history`). *)

let opt_text = function
  | Some s -> Sqlite3.Data.TEXT s
  | None -> Sqlite3.Data.NULL

let select_cols =
  "d.id, d.repo_id, r.name, d.target, d.kind, d.ref_tag, d.commit_sha, \
   d.status, d.exit_code, d.triggered_by, d.detail, d.created_at"

let row_to_deployment row : Registry.deployment_row =
  {
    dr_id = Db.data_to_int row.(0);
    dr_repo_id = Db.data_to_int row.(1);
    dr_repo_name = Db.data_to_str row.(2);
    dr_target = Db.data_to_str row.(3);
    dr_kind = Db.data_to_str row.(4);
    dr_ref_tag = Db.data_to_str_opt row.(5);
    dr_commit_sha = Db.data_to_str_opt row.(6);
    dr_status = Db.data_to_str row.(7);
    dr_exit_code = Db.data_to_int row.(8);
    dr_triggered_by = Db.data_to_str row.(9);
    dr_detail = Db.data_to_str row.(10);
    dr_created_at = Db.data_to_str row.(11);
  }

let db_exists_for_read ?db_path () =
  let p = match db_path with Some p -> p | None -> Db.resolve_path () in
  p = ":memory:" || Sys.file_exists p

let record_in db ~repo_id ~target ~kind ~ref_tag ~commit_sha ~status ~exit_code
    ~triggered_by ~detail ~created_at : int =
  Db.exec_params db
    "INSERT INTO deployments \
       (repo_id, target, kind, ref_tag, commit_sha, status, exit_code, triggered_by, detail, created_at) \
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);"
    [
      Sqlite3.Data.INT (Int64.of_int repo_id);
      Sqlite3.Data.TEXT target;
      Sqlite3.Data.TEXT kind;
      opt_text ref_tag;
      opt_text commit_sha;
      Sqlite3.Data.TEXT status;
      Sqlite3.Data.INT (Int64.of_int exit_code);
      Sqlite3.Data.TEXT triggered_by;
      Sqlite3.Data.TEXT detail;
      Sqlite3.Data.TEXT created_at;
    ];
  Int64.to_int (Sqlite3.last_insert_rowid db)

let record ?db_path ~repo_id ~target ~kind ~ref_tag ~commit_sha ~status ~exit_code
    ~triggered_by ~detail () : int =
  let created_at = Db.now_ts () in
  Db.with_db ?path:db_path (fun db ->
      Db.with_tx_immediate db (fun db ->
          record_in db ~repo_id ~target ~kind ~ref_tag ~commit_sha ~status
            ~exit_code ~triggered_by ~detail ~created_at))

let latest_by_target_in db ~repo_id ~target : Registry.deployment_row option =
  match
    Db.query_rows db
      ("SELECT " ^ select_cols
       ^ " FROM deployments d JOIN repos r ON r.repo_id = d.repo_id \
          WHERE d.repo_id = ? AND d.target = ? ORDER BY d.id DESC LIMIT 1;")
      [ Sqlite3.Data.INT (Int64.of_int repo_id); Sqlite3.Data.TEXT target ]
  with
  | row :: _ -> Some (row_to_deployment row)
  | [] -> None

let latest_by_target ?db_path ~repo_id ~target () : Registry.deployment_row option =
  if not (db_exists_for_read ?db_path ()) then None
  else Db.with_db ?path:db_path (fun db -> latest_by_target_in db ~repo_id ~target)

let list_history_in db ?repo_name ?target ?(last = 20) () : Registry.deployment_row list =
  let limit = max 1 last in
  let clauses, params =
    let add cond p (cs, ps) = (cond :: cs, p :: ps) in
    ([], [])
    |> (match repo_name with
        | Some n -> add "r.name = ?" (Sqlite3.Data.TEXT n)
        | None -> Fun.id)
    |> (match target with
        | Some t -> add "d.target = ?" (Sqlite3.Data.TEXT t)
        | None -> Fun.id) in
  let where =
    match List.rev clauses with
    | [] -> ""
    | cs -> " WHERE " ^ String.concat " AND " cs in
  let sql =
    "SELECT " ^ select_cols
    ^ " FROM deployments d JOIN repos r ON r.repo_id = d.repo_id"
    ^ where
    ^ " ORDER BY d.id DESC LIMIT ?;" in
  let all_params = List.rev params @ [ Sqlite3.Data.INT (Int64.of_int limit) ] in
  Db.query_rows db sql all_params |> List.map row_to_deployment

let list_history ?db_path ?repo_name ?target ?(last = 20) () : Registry.deployment_row list =
  if not (db_exists_for_read ?db_path ()) then []
  else Db.with_db ?path:db_path (fun db -> list_history_in db ?repo_name ?target ~last ())
