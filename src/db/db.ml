(* db — machine-local SQLite WAL store (schema v7).
   Bottom-layer plumbing: DB path resolution, WAL/busy_timeout/foreign_keys
   pragmas, PRAGMA user_version migrations, transactional helpers, and
   shared CLI verdict/slug/clock/result primitives for bp3_db / bp3_repo /
   bp3_ticket / bp3_quest / bp3_map / bp3_red_ink / bp3_registry. Zero dependency on bp3_quest. *)

let current_version = 7

exception Error of int * Yojson.Safe.t

module Result_syntax = struct
  let ( let* ) = Result.bind
  let ( let+ ) r f = Result.map f r
end

let json_str s = `String s

let err_json code facts guidance =
  `Assoc
    [
      ("ok", `Bool false);
      ( "error",
        `Assoc
          [
            ("code", json_str code);
            ("facts", facts);
            ("guidance", json_str guidance);
          ] );
    ]

let verdict_err code facts guidance exit_code =
  raise (Error (exit_code, err_json code facts guidance))

let usage msg =
  verdict_err "E_USAGE" (`Assoc [ ("detail", json_str msg) ]) ("Fix the call: " ^ msg) 2

let not_found ?(extra = []) what name =
  verdict_err "E_NOT_FOUND"
    (`Assoc ((what, json_str name) :: extra))
    (what ^ " not found: " ^ name) 2

let db_error detail =
  verdict_err "E_DB_ERROR"
    (`Assoc [ ("detail", json_str detail) ])
    ("SQLite error: " ^ detail) 1

let db_corrupt detail =
  verdict_err "E_DB_CORRUPT"
    (`Assoc [ ("detail", json_str detail) ])
    ("SQLite integrity failure: " ^ detail) 1

let backup_config_err detail =
  verdict_err "E_BACKUP_CONFIG"
    (`Assoc [ ("detail", json_str detail) ])
    ("Backup config error: " ^ detail) 2

let valid_slug s =
  let n = String.length s in
  n >= 1
  &&
  let ok c = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c = '-' in
  let rec loop i = i >= n || (ok s.[i] && loop (i + 1)) in
  ((s.[0] >= 'a' && s.[0] <= 'z') || (s.[0] >= '0' && s.[0] <= '9')) && loop 1

let slugify raw =
  let b = Buffer.create (String.length raw) in
  let prev_dash = ref true in
  String.iter
    (fun c ->
      let c = Char.lowercase_ascii c in
      if (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') then begin
        Buffer.add_char b c;
        prev_dash := false
      end else if not !prev_dash then begin
        Buffer.add_char b '-';
        prev_dash := true
      end)
    raw;
  let s = Buffer.contents b in
  let len = String.length s in
  let s = if len > 0 && s.[len - 1] = '-' then String.sub s 0 (len - 1) else s in
  if valid_slug s then Ok s
  else Error ("cannot derive a valid slug from: " ^ raw)

let format_utc_iso epoch_s =
  let t = Unix.gmtime (float_of_int epoch_s) in
  Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02dZ"
    (t.Unix.tm_year + 1900) (t.Unix.tm_mon + 1) t.Unix.tm_mday
    t.Unix.tm_hour t.Unix.tm_min t.Unix.tm_sec

let now_ts () = format_utc_iso (int_of_float (Unix.gettimeofday ()))

let non_empty = function Some s when s <> "" -> Some s | _ -> None

let resolve_path_of ~bp3_db ~xdg_data_home ~home =
  match non_empty bp3_db with
  | Some p -> p
  | None -> (
      match non_empty xdg_data_home with
      | Some xdg -> Filename.concat (Filename.concat xdg "bp3") "bp3.sqlite"
      | None ->
          let h = Option.value ~default:"." (non_empty home) in
          Filename.concat
            (Filename.concat (Filename.concat (Filename.concat h ".local") "share") "bp3")
            "bp3.sqlite")

let env_overrides : (string * string option) list ref = ref []

let getenv_opt k =
  match List.assoc_opt k !env_overrides with
  | Some v -> v
  | None -> Sys.getenv_opt k

let with_env overrides f =
  let prev = !env_overrides in
  env_overrides := overrides @ prev;
  Fun.protect ~finally:(fun () -> env_overrides := prev) f

let resolve_default_path () =
  resolve_path_of
    ~bp3_db:None
    ~xdg_data_home:(getenv_opt "XDG_DATA_HOME")
    ~home:(getenv_opt "HOME")

let resolve_path () =
  resolve_path_of
    ~bp3_db:(getenv_opt "BP3_DB")
    ~xdg_data_home:(getenv_opt "XDG_DATA_HOME")
    ~home:(getenv_opt "HOME")

let is_explicit_db_override ?path () =
  if non_empty (getenv_opt "BP3_DB") <> None then true
  else
    match path with
    | Some p -> p <> resolve_default_path ()
    | None -> false

let has_path_prefix ~prefix p =
  let plen = String.length prefix in
  let n = String.length p in
  n >= plen
  && String.sub p 0 plen = prefix
  && (n = plen || p.[plen] = '/')

let is_ephemeral_path p =
  has_path_prefix ~prefix:"/tmp" p
  || has_path_prefix ~prefix:"/private/tmp" p
  || has_path_prefix ~prefix:"/var/folders" p
  || has_path_prefix ~prefix:"/private/var/folders" p

let contains_substr ~sub s =
  let slen = String.length sub in
  let n = String.length s in
  if slen = 0 then true
  else if slen > n then false
  else
    let rec loop i =
      if i > n - slen then false
      else if String.sub s i slen = sub then true
      else loop (i + 1)
    in
    loop 0

let is_cloud_sync_path p =
  contains_substr ~sub:"CloudDocs" p || contains_substr ~sub:"CloudStorage" p

let warnings_for_path p =
  if is_cloud_sync_path p then [ "W_DB_IN_CLOUD_SYNC" ] else []

let detect_mode_fs root_path =
  let has_quest =
    try Sys.file_exists (Filename.concat root_path "src/quest")
    with Sys_error _ -> false
  in
  let has_bin =
    try Sys.file_exists (Filename.concat root_path "bin/bp3")
    with Sys_error _ -> false
  in
  if has_quest && has_bin then "self" else "host"

let rec mkdir_p dir =
  if dir = "" || dir = "." || dir = "/" then ()
  else if Sys.file_exists dir then begin
    if not (Sys.is_directory dir) then
      db_error ("parent path is not a directory: " ^ dir)
  end else begin
    mkdir_p (Filename.dirname dir);
    try Unix.mkdir dir 0o755
    with
    | Unix.Unix_error (Unix.EEXIST, _, _) -> ()
    | Unix.Unix_error (e, _, _) ->
        db_error (Printf.sprintf "mkdir %s: %s" dir (Unix.error_message e))
  end

let check_rc db context rc =
  if not (Sqlite3.Rc.is_success rc) then
    db_error (Printf.sprintf "%s (%s): %s" context (Sqlite3.Rc.to_string rc) (Sqlite3.errmsg db))

let exec_sql db sql =
  match Sqlite3.exec db sql with
  | Sqlite3.Rc.OK -> ()
  | rc -> check_rc db "exec" rc

let bind_all db stmt params =
  List.iteri
    (fun i v ->
      let rc = Sqlite3.bind stmt (i + 1) v in
      check_rc db "bind" rc)
    params

let query_rows db sql params =
  let stmt =
    try Sqlite3.prepare db sql
    with Sqlite3.Error m -> db_error ("prepare: " ^ m)
  in
  Fun.protect
    ~finally:(fun () -> ignore (Sqlite3.finalize stmt))
    (fun () ->
      bind_all db stmt params;
      let rec loop acc =
        match Sqlite3.step stmt with
        | Sqlite3.Rc.ROW ->
            let row = Sqlite3.row_data stmt in
            loop (row :: acc)
        | Sqlite3.Rc.DONE -> List.rev acc
        | rc ->
            check_rc db "step" rc;
            List.rev acc
      in
      loop [])

let exec_params db sql params =
  let stmt =
    try Sqlite3.prepare db sql
    with Sqlite3.Error m -> db_error ("prepare: " ^ m)
  in
  Fun.protect
    ~finally:(fun () -> ignore (Sqlite3.finalize stmt))
    (fun () ->
      bind_all db stmt params;
      match Sqlite3.step stmt with
      | Sqlite3.Rc.DONE | Sqlite3.Rc.OK | Sqlite3.Rc.ROW -> ()
      | rc -> check_rc db "step" rc)

let data_to_int = function
  | Sqlite3.Data.INT i -> Int64.to_int i
  | Sqlite3.Data.TEXT s -> (try int_of_string s with Failure _ -> 0)
  | Sqlite3.Data.FLOAT f -> int_of_float f
  | Sqlite3.Data.BLOB _ | Sqlite3.Data.NULL | Sqlite3.Data.NONE -> 0

let data_to_str = function
  | Sqlite3.Data.TEXT s -> s
  | Sqlite3.Data.INT i -> Int64.to_string i
  | Sqlite3.Data.FLOAT f -> string_of_float f
  | Sqlite3.Data.BLOB s -> s
  | Sqlite3.Data.NULL | Sqlite3.Data.NONE -> ""

let data_to_str_opt = function
  | Sqlite3.Data.NULL | Sqlite3.Data.NONE -> None
  | d -> Some (data_to_str d)

let data_to_int_opt = function
  | Sqlite3.Data.NULL | Sqlite3.Data.NONE -> None
  | d -> Some (data_to_int d)

let query_int db sql params =
  match query_rows db sql params with
  | row :: _ when Array.length row > 0 -> data_to_int row.(0)
  | _ -> 0

let query_str db sql params =
  match query_rows db sql params with
  | row :: _ when Array.length row > 0 -> data_to_str row.(0)
  | _ -> ""

let with_tx_immediate db f =
  exec_sql db "BEGIN IMMEDIATE;";
  try
    let res = f db in
    exec_sql db "COMMIT;";
    res
  with e ->
    (try ignore (Sqlite3.exec db "ROLLBACK;") with Sqlite3.Error _ -> ());
    raise e

let schema_v2_base_tables_sql =
  {|
CREATE TABLE IF NOT EXISTS repos (
  repo_id      INTEGER PRIMARY KEY AUTOINCREMENT,
  name         TEXT NOT NULL UNIQUE,
  root_path    TEXT NOT NULL UNIQUE,
  mode         TEXT NOT NULL CHECK (mode IN ('self', 'host')) DEFAULT 'host',
  added_at     TEXT NOT NULL,
  last_seen_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS tickets (
  id                INTEGER PRIMARY KEY AUTOINCREMENT,
  from_repo         TEXT NOT NULL,
  to_repo           TEXT NOT NULL,
  kind              TEXT NOT NULL CHECK (kind IN ('bug', 'feature', 'note')),
  title             TEXT NOT NULL,
  body              TEXT NOT NULL DEFAULT '',
  status            TEXT NOT NULL CHECK (status IN ('open', 'claimed', 'done', 'dismissed')),
  claimed_by        TEXT,
  claimed_at        TEXT,
  resolved_at       TEXT,
  resolution_reason TEXT,
  created_at        TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_tickets_to_status ON tickets(to_repo, status);
|}

let schema_v2_new_tables_sql =
  {|
CREATE TABLE IF NOT EXISTS kv_config (
  key        TEXT PRIMARY KEY,
  value      TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS quests (
  repo_id         INTEGER NOT NULL REFERENCES repos(repo_id),
  slug            TEXT NOT NULL,
  map_slug        TEXT,
  goal_type       TEXT NOT NULL,
  status          TEXT NOT NULL CHECK (status IN ('active', 'landed', 'canceled')),
  depends_on_json TEXT NOT NULL,
  started_at      TEXT NOT NULL,
  landed_at       TEXT,
  release_tag     TEXT,
  created_at      TEXT NOT NULL,
  PRIMARY KEY (repo_id, slug)
);

CREATE TABLE IF NOT EXISTS nodes (
  repo_id         INTEGER NOT NULL REFERENCES repos(repo_id),
  quest           TEXT NOT NULL,
  node            TEXT NOT NULL,
  kind            TEXT NOT NULL,
  lane            TEXT NOT NULL,
  depends_on_json TEXT NOT NULL,
  state           TEXT NOT NULL,
  cycle           INTEGER NOT NULL,
  seq             INTEGER NOT NULL,
  last_commit     TEXT,
  created_at      TEXT NOT NULL,
  PRIMARY KEY (repo_id, quest, node)
);

CREATE TABLE IF NOT EXISTS ledger_events (
  id          INTEGER PRIMARY KEY AUTOINCREMENT,
  repo_id     INTEGER NOT NULL REFERENCES repos(repo_id),
  quest       TEXT NOT NULL,
  node        TEXT NOT NULL DEFAULT '',
  seq         INTEGER NOT NULL,
  ts          TEXT NOT NULL,
  edge        TEXT NOT NULL,
  from_st     TEXT NOT NULL,
  to_st       TEXT NOT NULL,
  cycle       INTEGER NOT NULL,
  commit_sha  TEXT,
  verdict     TEXT,
  reason      TEXT NOT NULL,
  harness     TEXT NOT NULL,
  model       TEXT NOT NULL,
  decider     TEXT NOT NULL,
  bp3_version TEXT NOT NULL,
  run_id      TEXT NOT NULL DEFAULT '',
  checkpoint  TEXT,
  extra_json  TEXT NOT NULL DEFAULT '{}'
);

CREATE INDEX IF NOT EXISTS idx_ledger_events_lookup
  ON ledger_events(repo_id, quest, node, id);

CREATE TABLE IF NOT EXISTS metrics (
  id         INTEGER PRIMARY KEY AUTOINCREMENT,
  repo_id    INTEGER NOT NULL REFERENCES repos(repo_id),
  quest      TEXT NOT NULL,
  node       TEXT NOT NULL,
  ts         TEXT NOT NULL,
  metric     TEXT NOT NULL,
  value_json TEXT NOT NULL,
  unit       TEXT NOT NULL,
  cycle      INTEGER NOT NULL,
  run_id     TEXT NOT NULL DEFAULT '',
  harness    TEXT NOT NULL,
  model      TEXT NOT NULL,
  UNIQUE (repo_id, quest, node, metric, cycle, run_id)
);

CREATE TABLE IF NOT EXISTS commit_changes_cache (
  repo_id      INTEGER NOT NULL REFERENCES repos(repo_id),
  commit_sha   TEXT NOT NULL,
  changes_json TEXT NOT NULL,
  PRIMARY KEY (repo_id, commit_sha)
);
|}

let schema_v3_new_tables_sql =
  {|
CREATE TABLE IF NOT EXISTS maps (
  repo_id      INTEGER NOT NULL REFERENCES repos(repo_id),
  slug         TEXT NOT NULL,
  status       TEXT NOT NULL CHECK (status IN ('active', 'landed', 'canceled')),
  map_branch   TEXT NOT NULL,
  current_wave INTEGER NOT NULL DEFAULT 1,
  started_at   TEXT NOT NULL,
  landed_at    TEXT,
  PRIMARY KEY (repo_id, slug)
);

CREATE TABLE IF NOT EXISTS map_events (
  id         INTEGER PRIMARY KEY AUTOINCREMENT,
  repo_id    INTEGER NOT NULL REFERENCES repos(repo_id),
  map_slug   TEXT NOT NULL,
  ts         TEXT NOT NULL,
  edge       TEXT NOT NULL CHECK (edge IN (
               'start', 'wave_start', 'quest_started', 'quest_unlocked',
               'quest_merged', 'wave_pass', 'promote', 'cancel'
             )),
  wave       INTEGER,
  quest      TEXT,
  commit_sha TEXT,
  decider    TEXT,
  reason     TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_map_events_lookup
  ON map_events(repo_id, map_slug, id);

CREATE TABLE IF NOT EXISTS scratchpad_entries (
  id          INTEGER PRIMARY KEY AUTOINCREMENT,
  repo_id     INTEGER NOT NULL REFERENCES repos(repo_id),
  quest       TEXT NOT NULL,
  entry_id    INTEGER NOT NULL,
  ts          TEXT NOT NULL,
  node        TEXT,
  author      TEXT NOT NULL,
  kind        TEXT NOT NULL,
  key         TEXT,
  body        TEXT NOT NULL,
  refs_json   TEXT NOT NULL DEFAULT '[]',
  resolves_id INTEGER,
  resolution  TEXT,
  UNIQUE (repo_id, quest, entry_id)
);

CREATE INDEX IF NOT EXISTS idx_scratchpad_lookup
  ON scratchpad_entries(repo_id, quest, entry_id);

CREATE TABLE IF NOT EXISTS quest_sessions (
  repo_id       INTEGER NOT NULL REFERENCES repos(repo_id),
  quest         TEXT NOT NULL,
  session_id    TEXT NOT NULL,
  harness       TEXT NOT NULL,
  first_seen_at TEXT NOT NULL,
  last_seen_at  TEXT NOT NULL,
  phases_json   TEXT NOT NULL DEFAULT '[]',
  PRIMARY KEY (repo_id, quest, session_id)
);

CREATE TABLE IF NOT EXISTS desks (
  repo_id    INTEGER NOT NULL REFERENCES repos(repo_id),
  run_id     TEXT NOT NULL,
  kind       TEXT NOT NULL,
  quest      TEXT,
  node       TEXT,
  path       TEXT NOT NULL,
  ref_name   TEXT NOT NULL,
  detached   INTEGER NOT NULL DEFAULT 0,
  created_ts INTEGER NOT NULL,
  PRIMARY KEY (repo_id, run_id)
);

CREATE INDEX IF NOT EXISTS idx_desks_repo
  ON desks(repo_id, kind, run_id);
|}

let schema_v4_new_tables_sql =
  {|
CREATE TABLE IF NOT EXISTS red_ink_events (
  id              INTEGER PRIMARY KEY AUTOINCREMENT,
  repo_id         INTEGER NOT NULL REFERENCES repos(repo_id),
  target_kind     TEXT NOT NULL CHECK (target_kind IN ('quest', 'map')),
  target_slug     TEXT NOT NULL,
  seq             INTEGER NOT NULL,
  kind            TEXT NOT NULL CHECK (kind IN (
                    'start', 'tick', 'advance', 'back', 'resume', 'finish', 'cancel'
                  )),
  slice           TEXT NOT NULL,
  payload_json    TEXT NOT NULL DEFAULT '{}',
  artifact_sha256 TEXT NOT NULL DEFAULT '',
  ts              TEXT NOT NULL,
  UNIQUE (repo_id, target_kind, target_slug, seq)
);

CREATE INDEX IF NOT EXISTS idx_red_ink_events_lookup
  ON red_ink_events(repo_id, target_kind, target_slug, seq);
|}

let schema_v5_new_tables_sql =
  {|
CREATE TABLE IF NOT EXISTS deployments (
  id           INTEGER PRIMARY KEY AUTOINCREMENT,
  repo_id      INTEGER NOT NULL REFERENCES repos(repo_id),
  target       TEXT NOT NULL,
  kind         TEXT NOT NULL CHECK (kind IN ('local_tool', 'local_service', 'remote_service')),
  ref_tag      TEXT,
  commit_sha   TEXT,
  status       TEXT NOT NULL CHECK (status IN ('ok', 'failed', 'skipped', 'rolled_back')),
  exit_code    INTEGER NOT NULL,
  triggered_by TEXT NOT NULL,
  detail       TEXT NOT NULL DEFAULT '',
  created_at   TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_deployments_repo_target
  ON deployments(repo_id, target, id);
|}

let schema_v6_new_tables_sql =
  {|
CREATE TABLE IF NOT EXISTS release_acks (
  id               INTEGER PRIMARY KEY AUTOINCREMENT,
  repo_id          INTEGER NOT NULL REFERENCES repos(repo_id),
  session_id       TEXT NOT NULL,
  turn_step        INTEGER NOT NULL,
  preview_digest   TEXT NOT NULL,
  approver         TEXT NOT NULL,
  executor_decider TEXT NOT NULL,
  executor_harness TEXT NOT NULL,
  executor_model   TEXT NOT NULL,
  mode             TEXT NOT NULL,
  target_id        TEXT NOT NULL,
  release_tag      TEXT,
  created_at       TEXT NOT NULL,
  UNIQUE (repo_id, session_id, turn_step)
);

CREATE INDEX IF NOT EXISTS idx_release_acks_repo
  ON release_acks(repo_id, created_at);
|}

let schema_v7_migration_sql =
  {|ALTER TABLE tickets ADD COLUMN auto_land INTEGER NOT NULL DEFAULT 0;|}

let migrate_v5_to_v6 db =
  exec_sql db schema_v6_new_tables_sql;
  exec_sql db schema_v7_migration_sql;
  exec_sql db (Printf.sprintf "PRAGMA user_version = %d;" current_version)

let migrate_v6_to_v7 db =
  exec_sql db schema_v7_migration_sql;
  exec_sql db (Printf.sprintf "PRAGMA user_version = %d;" current_version)

let upgrade_v1_repos_to_v2 db =
  exec_sql db
    {|
CREATE TABLE repos_v2 (
  repo_id      INTEGER PRIMARY KEY AUTOINCREMENT,
  name         TEXT NOT NULL UNIQUE,
  root_path    TEXT NOT NULL UNIQUE,
  mode         TEXT NOT NULL CHECK (mode IN ('self', 'host')) DEFAULT 'host',
  added_at     TEXT NOT NULL,
  last_seen_at TEXT NOT NULL
);
|};
  let old_rows =
    query_rows db
      "SELECT name, root_path, added_at, last_seen_at FROM repos ORDER BY name ASC;" []
  in
  let kept =
    old_rows
    |> List.filter_map (fun row ->
           let name = data_to_str row.(0) in
           let root_path = data_to_str row.(1) in
           let added_at = data_to_str row.(2) in
           let last_seen_at = data_to_str row.(3) in
           if is_ephemeral_path root_path then None
           else Some (name, root_path, detect_mode_fs root_path, added_at, last_seen_at))
  in
  List.iter
    (fun (name, root_path, mode, added_at, last_seen_at) ->
      exec_params db
        "INSERT INTO repos_v2 (name, root_path, mode, added_at, last_seen_at) \
         VALUES (?, ?, ?, ?, ?);"
        [
          Sqlite3.Data.TEXT name;
          Sqlite3.Data.TEXT root_path;
          Sqlite3.Data.TEXT mode;
          Sqlite3.Data.TEXT added_at;
          Sqlite3.Data.TEXT last_seen_at;
        ])
    kept;
  exec_sql db "DROP TABLE repos;";
  exec_sql db "ALTER TABLE repos_v2 RENAME TO repos;"

let is_self_dev_binary ~self_root ~exe_path =
  non_empty self_root <> None
  || contains_substr ~sub:"/_build/" exe_path
  || has_path_prefix ~prefix:"/tmp/bp3-desks" exe_path
  || has_path_prefix ~prefix:"/private/tmp/bp3-desks" exe_path

let allow_schema_migrate_of_env = function
  | Some s ->
      let v = String.lowercase_ascii (String.trim s) in
      v = "1" || v = "true"
  | None -> false

let should_block_self_schema_migrate
    ?(ephemeral_check = is_ephemeral_path)
    ~db_path ~default_path ~bp3_db_env ~self_root ~exe_path
    ~allow_migrate ~cur_ver ~target_ver () =
  cur_ver > 0
  && cur_ver < target_ver
  && non_empty bp3_db_env = None
  && db_path = default_path
  && not (ephemeral_check db_path)
  && not allow_migrate
  && is_self_dev_binary ~self_root ~exe_path

let migrate_with
    ?(ephemeral_check = is_ephemeral_path)
    ~db_path ~default_path ~bp3_db_env ~self_root ~exe_path
    ~allow_migrate db =
  let ver = query_int db "PRAGMA user_version;" [] in
  if ver = current_version then ()
  else
    with_tx_immediate db (fun db ->
        let ver = query_int db "PRAGMA user_version;" [] in
        if
          should_block_self_schema_migrate ~ephemeral_check ~db_path ~default_path ~bp3_db_env
            ~self_root ~exe_path ~allow_migrate
            ~cur_ver:ver ~target_ver:current_version ()
        then
          db_error
            (Printf.sprintf
               "Refusing auto-migration of shared DB %s from schema v%d to v%d from an unlanded self-mode dev build. Use BP3_DB=<tmp-path> for dev/test isolation, or set BP3_ALLOW_SCHEMA_MIGRATE=1 to explicitly migrate the shared DB."
               db_path ver current_version)
        else if ver = 0 then begin
          exec_sql db schema_v2_base_tables_sql;
          exec_sql db schema_v2_new_tables_sql;
          exec_sql db schema_v3_new_tables_sql;
          exec_sql db schema_v4_new_tables_sql;
          exec_sql db schema_v5_new_tables_sql;
          exec_sql db schema_v6_new_tables_sql;
          exec_sql db schema_v7_migration_sql;
          exec_sql db (Printf.sprintf "PRAGMA user_version = %d;" current_version)
        end else if ver = 1 then begin
          upgrade_v1_repos_to_v2 db;
          exec_sql db schema_v2_new_tables_sql;
          exec_sql db schema_v3_new_tables_sql;
          exec_sql db schema_v4_new_tables_sql;
          exec_sql db schema_v5_new_tables_sql;
          exec_sql db schema_v6_new_tables_sql;
          exec_sql db schema_v7_migration_sql;
          exec_sql db (Printf.sprintf "PRAGMA user_version = %d;" current_version)
        end else if ver = 2 then begin
          exec_sql db schema_v3_new_tables_sql;
          exec_sql db schema_v4_new_tables_sql;
          exec_sql db schema_v5_new_tables_sql;
          exec_sql db schema_v6_new_tables_sql;
          exec_sql db schema_v7_migration_sql;
          exec_sql db (Printf.sprintf "PRAGMA user_version = %d;" current_version)
        end else if ver = 3 then begin
          exec_sql db schema_v4_new_tables_sql;
          exec_sql db schema_v5_new_tables_sql;
          exec_sql db schema_v6_new_tables_sql;
          exec_sql db schema_v7_migration_sql;
          exec_sql db (Printf.sprintf "PRAGMA user_version = %d;" current_version)
        end else if ver = 4 then begin
          exec_sql db schema_v5_new_tables_sql;
          exec_sql db schema_v6_new_tables_sql;
          exec_sql db schema_v7_migration_sql;
          exec_sql db (Printf.sprintf "PRAGMA user_version = %d;" current_version)
        end else if ver = 5 then begin
          migrate_v5_to_v6 db
        end else if ver = 6 then begin
          migrate_v6_to_v7 db
        end else if ver = current_version then ()
        else if ver > current_version then
          db_error
            (Printf.sprintf "DB schema v%d is newer than this bp3 (v%d)" ver current_version)
        else
          db_error (Printf.sprintf "unsupported DB schema version: %d" ver))

let migrate ?db_path db =
  let p = match db_path with Some p -> p | None -> resolve_path () in
  migrate_with
    ~db_path:p
    ~default_path:(resolve_default_path ())
    ~bp3_db_env:(getenv_opt "BP3_DB")
    ~self_root:(getenv_opt "BP3_SELF_ROOT")
    ~exe_path:Sys.executable_name
    ~allow_migrate:(allow_schema_migrate_of_env (getenv_opt "BP3_ALLOW_SCHEMA_MIGRATE"))
    db

let open_db ?path () =
  let p = match path with Some p -> p | None -> resolve_path () in
  if p <> ":memory:" then mkdir_p (Filename.dirname p);
  let db =
    try Sqlite3.db_open p
    with
    | Sqlite3.Error m -> db_error (Printf.sprintf "open %s: %s" p m)
    | Sys_error m -> db_error m
  in
  try
    exec_sql db "PRAGMA busy_timeout = 5000;";
    ignore (query_str db "PRAGMA journal_mode = WAL;" []);
    exec_sql db "PRAGMA foreign_keys = ON;";
    migrate ~db_path:p db;
    db
  with
  | Error _ as e ->
      ignore (Sqlite3.db_close db);
      raise e
  | Sqlite3.Error m ->
      ignore (Sqlite3.db_close db);
      db_error m
  | Sys_error m ->
      ignore (Sqlite3.db_close db);
      db_error m
  | Unix.Unix_error (e, fn, arg) ->
      ignore (Sqlite3.db_close db);
      db_error (Printf.sprintf "%s %s: %s" fn arg (Unix.error_message e))

let with_db ?path f =
  let db = open_db ?path () in
  Fun.protect
    ~finally:(fun () -> ignore (Sqlite3.db_close db))
    (fun () ->
      try f db
      with
      | Error _ as e -> raise e
      | Sqlite3.Error m -> db_error m
      | Sys_error m -> db_error m
      | Unix.Unix_error (e, fn, arg) ->
          db_error (Printf.sprintf "%s %s: %s" fn arg (Unix.error_message e)))

(* Strictly read-only DB opener: returns None if path does not exist (never
   creates files or directories), opens with ~mode:`READONLY, and runs ONLY
   PRAGMA busy_timeout = 5000 (zero write pragmas such as journal_mode = WAL
   and zero schema migrations). *)
let with_db_readonly ?path f =
  let p = match path with Some p -> p | None -> resolve_path () in
  if p <> ":memory:" && not (Sys.file_exists p) then None
  else
    let db =
      try
        if p = ":memory:" then Sqlite3.db_open ":memory:"
        else Sqlite3.db_open ~mode:`READONLY p
      with
      | Sqlite3.Error m -> db_error (Printf.sprintf "open readonly %s: %s" p m)
      | Sys_error m -> db_error m
    in
    Fun.protect
      ~finally:(fun () -> ignore (Sqlite3.db_close db))
      (fun () ->
        try
          exec_sql db "PRAGMA busy_timeout = 5000;";
          Some (f db)
        with
        | Error _ as e -> raise e
        | Sqlite3.Error m -> db_error m
        | Sys_error m -> db_error m
        | Unix.Unix_error (e, fn, arg) ->
            db_error (Printf.sprintf "%s %s: %s" fn arg (Unix.error_message e)))

type db_counts = {
  repos : int;
  tickets_open : int;
  tickets_total : int;
  quests : int;
  nodes : int;
  ledger_events : int;
  metrics : int;
}

let counts_in db =
  {
    repos = query_int db "SELECT COUNT(*) FROM repos;" [];
    tickets_open = query_int db "SELECT COUNT(*) FROM tickets WHERE status = 'open';" [];
    tickets_total = query_int db "SELECT COUNT(*) FROM tickets;" [];
    quests = query_int db "SELECT COUNT(*) FROM quests;" [];
    nodes = query_int db "SELECT COUNT(*) FROM nodes;" [];
    ledger_events = query_int db "SELECT COUNT(*) FROM ledger_events;" [];
    metrics = query_int db "SELECT COUNT(*) FROM metrics;" [];
  }

let counts_json (c : db_counts) =
  `Assoc
    [
      ("repos", `Int c.repos);
      ("tickets_open", `Int c.tickets_open);
      ("tickets_total", `Int c.tickets_total);
      ("quests", `Int c.quests);
      ("nodes", `Int c.nodes);
      ("ledger_events", `Int c.ledger_events);
      ("metrics", `Int c.metrics);
    ]

type db_info = {
  db_path : string;
  schema_version : int;
  journal_mode : string;
  repos_count : int;
  tickets_open : int;
  tickets_total : int;
  counts : db_counts;
  warnings : string list;
}

let info ?path () =
  let p = match path with Some p -> p | None -> resolve_path () in
  with_db ~path:p (fun db ->
      let schema_version = query_int db "PRAGMA user_version;" [] in
      let journal_mode =
        String.lowercase_ascii (query_str db "PRAGMA journal_mode;" [])
      in
      let counts = counts_in db in
      {
        db_path = p;
        schema_version;
        journal_mode;
        repos_count = counts.repos;
        tickets_open = counts.tickets_open;
        tickets_total = counts.tickets_total;
        counts;
        warnings = warnings_for_path p;
      })

let info_json (i : db_info) =
  `Assoc
    [
      ("ok", `Bool true);
      ("db_path", json_str i.db_path);
      ("schema_version", `Int i.schema_version);
      ("journal_mode", json_str i.journal_mode);
      ("warnings", `List (List.map json_str i.warnings));
      ("counts", counts_json i.counts);
    ]

type release_ack_record = {
  ra_repo_id : int;
  ra_session_id : string;
  ra_turn_step : int;
  ra_preview_digest : string;
  ra_approver : string;
  ra_executor_decider : string;
  ra_executor_harness : string;
  ra_executor_model : string;
  ra_mode : string;
  ra_target_id : string;
  ra_release_tag : string option;
  ra_created_at : string;
}

let claim_release_ack_in db (r : release_ack_record) :
    (int, [ `Replay | `Db_err of string ]) result =
  try
    with_tx_immediate db (fun db ->
        let exists =
          query_int db
            "SELECT COUNT(*) FROM release_acks WHERE repo_id = ? AND session_id = ? AND turn_step = ?;"
            [
              Sqlite3.Data.INT (Int64.of_int r.ra_repo_id);
              Sqlite3.Data.TEXT r.ra_session_id;
              Sqlite3.Data.INT (Int64.of_int r.ra_turn_step);
            ]
        in
        if exists > 0 then Result.error `Replay
        else begin
          let tag_val =
            match r.ra_release_tag with
            | Some t -> Sqlite3.Data.TEXT t
            | None -> Sqlite3.Data.NULL
          in
          exec_params db
            "INSERT INTO release_acks \
             (repo_id, session_id, turn_step, preview_digest, approver, \
              executor_decider, executor_harness, executor_model, mode, target_id, \
              release_tag, created_at) \
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);"
            [
              Sqlite3.Data.INT (Int64.of_int r.ra_repo_id);
              Sqlite3.Data.TEXT r.ra_session_id;
              Sqlite3.Data.INT (Int64.of_int r.ra_turn_step);
              Sqlite3.Data.TEXT r.ra_preview_digest;
              Sqlite3.Data.TEXT r.ra_approver;
              Sqlite3.Data.TEXT r.ra_executor_decider;
              Sqlite3.Data.TEXT r.ra_executor_harness;
              Sqlite3.Data.TEXT r.ra_executor_model;
              Sqlite3.Data.TEXT r.ra_mode;
              Sqlite3.Data.TEXT r.ra_target_id;
              tag_val;
              Sqlite3.Data.TEXT r.ra_created_at;
            ];
          Result.ok (Int64.to_int (Sqlite3.last_insert_rowid db))
        end)
  with
  | Error (_, j) -> Result.error (`Db_err (Yojson.Safe.to_string j))
  | Sqlite3.Error m -> Result.error (`Db_err m)

let rollback_release_ack_in db ~row_id =
  with_tx_immediate db (fun db ->
      exec_params db "DELETE FROM release_acks WHERE id = ?;"
        [ Sqlite3.Data.INT (Int64.of_int row_id) ])

let claim_release_ack ?path (r : release_ack_record) =
  with_db ?path (fun db -> claim_release_ack_in db r)

let rollback_release_ack ?path ~row_id () =
  with_db ?path (fun db -> rollback_release_ack_in db ~row_id)

let split_opt_value flag args =
  let prefix = flag ^ "=" in
  match args with
  | f :: v :: rest when f = flag -> Some (Ok (v, rest))
  | [ f ] when f = flag -> Some (Error (flag ^ " requires a value"))
  | a :: rest when String.starts_with ~prefix a ->
      let plen = String.length prefix in
      let v = String.sub a plen (String.length a - plen) in
      Some (Ok (v, rest))
  | _ -> None

let stdout_is_tty () =
  try Unix.isatty Unix.stdout with Unix.Unix_error _ -> false

let resolve_format ?(default_tty = "table") ?(default_pipe = "json")
    ~allowed ~stdout_is_tty = function
  | Some raw ->
      let v = String.trim raw in
      if List.mem v allowed then Ok v
      else
        Error
          (Printf.sprintf "unsupported --format: %s (expected %s)"
             v (String.concat "|" allowed))
  | None ->
      let chosen = if stdout_is_tty then default_tty else default_pipe in
      if List.mem chosen allowed then Ok chosen
      else
        Error
          (Printf.sprintf "unsupported default format: %s (expected %s)"
             chosen (String.concat "|" allowed))

let uchar_width u =
  let cp = Uchar.to_int u in
  if cp < 0x20 || (cp >= 0x7f && cp < 0xa0) then 0
  else if
    (cp >= 0x0300 && cp <= 0x036f)
    || (cp >= 0x1ab0 && cp <= 0x1aff)
    || (cp >= 0x1dc0 && cp <= 0x1dff)
    || (cp >= 0x200b && cp <= 0x200f)
    || (cp >= 0x202a && cp <= 0x202e)
    || (cp >= 0x2060 && cp <= 0x206f)
    || (cp >= 0x20d0 && cp <= 0x20ff)
    || (cp >= 0xfe00 && cp <= 0xfe0f)
    || (cp >= 0xfe20 && cp <= 0xfe2f)
    || cp = 0xfeff
  then 0
  else if
    (cp >= 0x1100 && cp <= 0x115f)
    || cp = 0x2329 || cp = 0x232a
    || (cp >= 0x2e80 && cp <= 0x303e)
    || (cp >= 0x3040 && cp <= 0xa4cf)
    || (cp >= 0xac00 && cp <= 0xd7a3)
    || (cp >= 0xf900 && cp <= 0xfaff)
    || (cp >= 0xfe10 && cp <= 0xfe19)
    || (cp >= 0xfe30 && cp <= 0xfe6f)
    || (cp >= 0xff00 && cp <= 0xff60)
    || (cp >= 0xffe0 && cp <= 0xffe6)
    || (cp >= 0x1f300 && cp <= 0x1f9ff)
    || (cp >= 0x1fa00 && cp <= 0x1faff)
    || (cp >= 0x20000 && cp <= 0x2fffd)
    || (cp >= 0x30000 && cp <= 0x3fffd)
  then 2
  else 1

let display_width s =
  let len = String.length s in
  let rec skip_csi i =
    if i >= len then len
    else
      let c = Char.code s.[i] in
      if c >= 0x40 && c <= 0x7e then i + 1
      else skip_csi (i + 1)
  in
  let rec loop i acc =
    if i >= len then acc
    else if s.[i] = '\x1b' then
      if i + 1 < len && s.[i + 1] = '[' then loop (skip_csi (i + 2)) acc
      else loop (i + 1) acc
    else
      let d = String.get_utf_8_uchar s i in
      let step = max 1 (Uchar.utf_decode_length d) in
      let w =
        if Uchar.utf_decode_is_valid d then uchar_width (Uchar.utf_decode_uchar d)
        else 1
      in
      loop (i + step) (acc + w)
  in
  loop 0 0

let pad_to w s =
  let n = display_width s in
  if n >= w then s else s ^ String.make (w - n) ' '

let format_table headers rows =
  let widths =
    List.mapi
      (fun i h ->
        List.fold_left
          (fun w row ->
            match List.nth_opt row i with Some c -> max w (display_width c) | None -> w)
          (display_width h) rows)
      headers
  in
  let last = List.length headers - 1 in
  let fmt_line cells =
    String.concat "  "
      (List.mapi
         (fun i c ->
           if i = last then c
           else match List.nth_opt widths i with Some w -> pad_to w c | None -> c)
         cells)
  in
  String.concat "\n" (fmt_line headers :: List.map fmt_line rows) ^ "\n"

let format_list = function
  | [] -> ""
  | xs -> String.concat "\n" xs ^ "\n"
