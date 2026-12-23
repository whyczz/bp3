(* repo_store — machine-local git repo registry in bp3.sqlite (schema v2).
   Zero dependency on bp3_quest; resolves worktrees and symlinks to the
   canonical main repository root via git --git-common-dir + Unix.realpath,
   derives self/host mode, and guards default DB against ephemeral /tmp paths. *)

type repo = {
  repo_id : int;
  name : string;
  root_path : string;
  mode : string;
  added_at : string;
  last_seen_at : string;
}

let is_ephemeral_path = Db.is_ephemeral_path

let resolve_main_root path =
  if not (Sys.file_exists path) then Db.not_found "path" path;
  match Git_discover.discover path with
  | Some info -> info.Git_discover.main_root
  | None ->
      if Git_discover.is_git_dir path then Git_discover.canonicalize path
      else Db.not_found "git repository" path

let select_cols = "repo_id, name, root_path, mode, added_at, last_seen_at"

let row_to_repo row =
  {
    repo_id = Db.data_to_int row.(0);
    name = Db.data_to_str row.(1);
    root_path = Db.data_to_str row.(2);
    mode = Db.data_to_str row.(3);
    added_at = Db.data_to_str row.(4);
    last_seen_at = Db.data_to_str row.(5);
  }

let find_by_name_in db name =
  match
    Db.query_rows db
      ("SELECT " ^ select_cols ^ " FROM repos WHERE name = ?;")
      [ Sqlite3.Data.TEXT name ]
  with
  | row :: _ -> Some (row_to_repo row)
  | [] -> None

let find_by_path_in db root_path =
  match
    Db.query_rows db
      ("SELECT " ^ select_cols ^ " FROM repos WHERE root_path = ?;")
      [ Sqlite3.Data.TEXT root_path ]
  with
  | row :: _ -> Some (row_to_repo row)
  | [] -> None

let list_in db =
  Db.query_rows db
    ("SELECT " ^ select_cols ^ " FROM repos ORDER BY name ASC;") []
  |> List.map row_to_repo

let list_names_in db = list_in db |> List.map (fun r -> r.name)

let exists_in db name = find_by_name_in db name <> None

let default_caller_path () =
  match Sys.getenv_opt "BP3_ROOT" with
  | Some r when r <> "" -> r
  | _ -> Sys.getcwd ()

let upsert_in db ~root_path ~mode ?name ~ts () =
  match (name, find_by_path_in db root_path) with
  | None, Some existing ->
      Db.exec_params db
        "UPDATE repos SET mode = ?, last_seen_at = ? WHERE repo_id = ?;"
        [
          Sqlite3.Data.TEXT mode;
          Sqlite3.Data.TEXT ts;
          Sqlite3.Data.INT (Int64.of_int existing.repo_id);
        ];
      { existing with mode; last_seen_at = ts }
  | _ -> (
      let repo_name =
        match name with
        | Some n -> n
        | None -> (
            match Db.slugify (Filename.basename root_path) with
            | Ok s -> s
            | Error m -> Db.usage m)
      in
      (match find_by_name_in db repo_name with
       | Some existing when existing.root_path <> root_path ->
           Db.verdict_err "E_EXISTS"
             (`Assoc
                [
                  ("name", Db.json_str repo_name);
                  ("existing_path", Db.json_str existing.root_path);
                  ("requested_path", Db.json_str root_path);
                ])
             (Printf.sprintf "Repo name %S already points to %s." repo_name existing.root_path)
             1
       | _ -> ());
      (match find_by_path_in db root_path with
       | Some existing when existing.name <> repo_name ->
           Db.verdict_err "E_EXISTS"
             (`Assoc
                [
                  ("root_path", Db.json_str root_path);
                  ("existing_name", Db.json_str existing.name);
                  ("requested_name", Db.json_str repo_name);
                ])
             (Printf.sprintf "Repo path %s is already registered as %S." root_path existing.name)
             1
       | _ -> ());
      match find_by_name_in db repo_name with
      | Some existing ->
          Db.exec_params db
            "UPDATE repos SET mode = ?, last_seen_at = ? WHERE repo_id = ?;"
            [
              Sqlite3.Data.TEXT mode;
              Sqlite3.Data.TEXT ts;
              Sqlite3.Data.INT (Int64.of_int existing.repo_id);
            ];
          { existing with mode; last_seen_at = ts }
      | None ->
          Db.exec_params db
            "INSERT INTO repos (name, root_path, mode, added_at, last_seen_at) \
             VALUES (?, ?, ?, ?, ?);"
            [
              Sqlite3.Data.TEXT repo_name;
              Sqlite3.Data.TEXT root_path;
              Sqlite3.Data.TEXT mode;
              Sqlite3.Data.TEXT ts;
              Sqlite3.Data.TEXT ts;
            ];
          let repo_id = Int64.to_int (Sqlite3.last_insert_rowid db) in
          { repo_id; name = repo_name; root_path; mode; added_at = ts; last_seen_at = ts })

let add ?db_path ?path ?name () =
  let target =
    match path with Some p when p <> "" -> p | _ -> default_caller_path ()
  in
  let root_path = resolve_main_root target in
  (match name with
   | Some n when not (Db.valid_slug n) ->
       Db.usage ("invalid repo name (must be kebab-case [a-z0-9-]): " ^ n)
   | _ -> ());
  let mode = Db.detect_mode_fs root_path in
  let ts = Db.now_ts () in
  Db.with_db ?path:db_path (fun db ->
      Db.with_tx_immediate db (fun db -> upsert_in db ~root_path ~mode ?name ~ts ()))

let should_skip_ephemeral ?db_path root_path =
  is_ephemeral_path root_path && not (Db.is_explicit_db_override ?path:db_path ())

let auto_register ?db_path ?path () =
  let target =
    match path with Some p when p <> "" -> p | _ -> default_caller_path ()
  in
  let root_path = resolve_main_root target in
  if should_skip_ephemeral ?db_path root_path then None
  else
    let mode = Db.detect_mode_fs root_path in
    let ts = Db.now_ts () in
    Some
      (Db.with_db ?path:db_path (fun db ->
           Db.with_tx_immediate db (fun db -> upsert_in db ~root_path ~mode ~ts ())))

let resolve_repo_id_for_read_in db ?db_path:_ root_path =
  let canon_root = Git_discover.canonicalize root_path in
  Option.map (fun r -> r.repo_id) (find_by_path_in db canon_root)

let resolve_repo_id_for_write_in db ?db_path root_path =
  let canon_root = Git_discover.canonicalize root_path in
  match find_by_path_in db canon_root with
  | Some r -> r.repo_id
  | None ->
      if should_skip_ephemeral ?db_path canon_root then
        Db.usage "scratch /tmp repo; set BP3_DB or run bp3 repo add"
      else
        let mode = Db.detect_mode_fs canon_root in
        let ts = Db.now_ts () in
        let r =
          Db.with_tx_immediate db (fun db -> upsert_in db ~root_path:canon_root ~mode ~ts ())
        in
        r.repo_id

let list ?db_path () = Db.with_db ?path:db_path list_in

let remove ?db_path name =
  if not (Db.valid_slug name) then Db.usage ("invalid repo name: " ^ name);
  Db.with_db ?path:db_path (fun db ->
      Db.with_tx_immediate db (fun db ->
          Db.exec_params db "DELETE FROM repos WHERE name = ?;" [ Sqlite3.Data.TEXT name ];
          if Sqlite3.changes db = 0 then Db.not_found "repo" name))

let infer_from_root_in db path =
  try
    let root_path = resolve_main_root path in
    match find_by_path_in db root_path with
    | Some r -> Some r.name
    | None -> (
        match Db.slugify (Filename.basename root_path) with
        | Ok s -> Some s
        | Error _ -> None)
  with Db.Error _ -> None

let repo_json (r : repo) =
  `Assoc
    [
      ("repo_id", `Int r.repo_id);
      ("name", Db.json_str r.name);
      ("root_path", Db.json_str r.root_path);
      ("mode", Db.json_str r.mode);
      ("added_at", Db.json_str r.added_at);
      ("last_seen_at", Db.json_str r.last_seen_at);
    ]
