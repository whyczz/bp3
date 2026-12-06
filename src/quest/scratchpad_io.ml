(* scratchpad_io — SQLite-backed I/O for quest-scoped scratchpads
   (`scratchpad_entries` table in bp3.sqlite, schema v3).
   Replaces the legacy Unix.lockf JSONL store; reads stay strictly read-only
   (never create bp3.sqlite or register ephemeral repos), and writes run
   inside BEGIN IMMEDIATE transactions with atomic entry_id allocation. *)

let validate_quest_slug quest =
  if Store.valid_slug quest then Ok ()
  else Error ("invalid quest slug: " ^ quest)

let opt_text = function
  | Some s when s <> "" -> Sqlite3.Data.TEXT s
  | _ -> Sqlite3.Data.NULL

let opt_int = function
  | Some n -> Sqlite3.Data.INT (Int64.of_int n)
  | None -> Sqlite3.Data.NULL

let parse_refs_json raw =
  try
    match Yojson.Safe.from_string raw with
    | `List xs ->
        List.filter_map (function
          | `String s when String.trim s <> "" -> Some (String.trim s)
          | _ -> None) xs
    | _ -> []
  with Yojson.Json_error _ -> []

let refs_to_json refs =
  Yojson.Safe.to_string (`List (List.map (fun r -> `String r) refs))

let entry_of_row (row : Sqlite3.Data.t array) : Scratchpad.entry option =
  let entry_id = Db.data_to_int row.(0) in
  let ts = Db.data_to_str row.(1) in
  let node = Option.value (Db.data_to_str_opt row.(2)) ~default:"" in
  let author = Db.data_to_str row.(3) in
  let kind_str = Db.data_to_str row.(4) in
  let key = Db.data_to_str_opt row.(5) in
  let body = Db.data_to_str row.(6) in
  let refs = parse_refs_json (Db.data_to_str row.(7)) in
  let resolves_n = Db.data_to_int_opt row.(8) in
  let resolution = Db.data_to_str_opt row.(9) in
  match Scratchpad.kind_of_string kind_str with
  | None -> None
  | Some kind ->
      let is_resolved = resolves_n <> None in
      let resolves_id =
        match key, resolves_n with
        | None, Some n -> Some (Printf.sprintf "sp-%d" n)
        | _ -> None in
      Some {
        Scratchpad.id = Printf.sprintf "sp-%d" entry_id;
        ts;
        node;
        author;
        kind;
        key;
        body;
        refs;
        active = not is_resolved;
        resolved_at = (if is_resolved then Some ts else None);
        resolution;
        resolves_id;
      }

let read_raw_rows_in db ~repo_id quest =
  Db.query_rows db
    "SELECT entry_id, ts, node, author, kind, key, body, refs_json, resolves_id, resolution \
     FROM scratchpad_entries \
     WHERE repo_id = ? AND quest = ? \
     ORDER BY entry_id ASC;"
    [ Sqlite3.Data.INT (Int64.of_int repo_id); Sqlite3.Data.TEXT quest ]
  |> List.filter_map entry_of_row

let resolve_db_path ?db_path () =
  match db_path with Some p -> p | None -> Db.resolve_path ()

let read_raw_in ~root ?db_path quest =
  match validate_quest_slug quest with
  | Error _ as e -> e
  | Ok () ->
      let p = resolve_db_path ?db_path () in
      if p <> ":memory:" && not (Sys.file_exists p) then Ok []
      else
        try
          let repo_root = Repo_store.resolve_main_root root in
          Db.with_db ~path:p (fun db ->
              match Repo_store.resolve_repo_id_for_read_in db repo_root with
              | None -> Ok []
              | Some repo_id -> Ok (read_raw_rows_in db ~repo_id quest))
        with
        | Db.Error (_, j) -> Error (Yojson.Safe.to_string j)
        | Sqlite3.Error m -> Error ("SQLite error: " ^ m)
        | Sys_error m -> Error m

let read_folded_in ~root ?db_path quest =
  match read_raw_in ~root ?db_path quest with
  | Error _ as e -> e
  | Ok raw -> Ok (Scratchpad.fold raw)

let clean_refs refs =
  List.filter_map (fun r ->
      let t = String.trim r in
      if t = "" then None else Some t) refs

let insert_row_in db ~repo_id ~quest ~entry_id ~(entry : Scratchpad.entry) ~resolves_n =
  Db.exec_params db
    "INSERT INTO scratchpad_entries \
     (repo_id, quest, entry_id, ts, node, author, kind, key, body, refs_json, resolves_id, resolution) \
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);"
    [
      Sqlite3.Data.INT (Int64.of_int repo_id);
      Sqlite3.Data.TEXT quest;
      Sqlite3.Data.INT (Int64.of_int entry_id);
      Sqlite3.Data.TEXT entry.ts;
      opt_text (if entry.node = "" then None else Some entry.node);
      Sqlite3.Data.TEXT entry.author;
      Sqlite3.Data.TEXT (Scratchpad.kind_to_string entry.kind);
      opt_text entry.key;
      Sqlite3.Data.TEXT entry.body;
      Sqlite3.Data.TEXT (refs_to_json entry.refs);
      opt_int resolves_n;
      opt_text entry.resolution;
    ]

let next_entry_id_in db ~repo_id quest =
  1 + Db.query_int db
        "SELECT COALESCE(MAX(entry_id), 0) FROM scratchpad_entries \
         WHERE repo_id = ? AND quest = ?;"
        [ Sqlite3.Data.INT (Int64.of_int repo_id); Sqlite3.Data.TEXT quest ]

let with_write_tx ~root ?db_path quest f =
  match validate_quest_slug quest with
  | Error msg -> Error (`Usage msg)
  | Ok () ->
      let p = resolve_db_path ?db_path () in
      try
        let repo_root = Repo_store.resolve_main_root root in
        Db.with_db ~path:p (fun db ->
            let repo_id = Repo_store.resolve_repo_id_for_write_in db ?db_path repo_root in
            Db.with_tx_immediate db (fun db -> f db repo_id))
      with
      | Db.Error (_, j) -> Error (`Io (Yojson.Safe.to_string j))
      | Sqlite3.Error m -> Error (`Io ("SQLite error: " ^ m))
      | Sys_error m -> Error (`Io m)

let add_in ~root ?db_path ~quest ~node ~author ~kind ~key ~body ~refs () =
  let body = String.trim body in
  if body = "" then Error (`Usage "body must be non-empty")
  else
    let key = match key with Some k when String.trim k <> "" -> Some (String.trim k) | _ -> None in
    let node = Scratchpad.norm_node node in
    let refs = clean_refs refs in
    with_write_tx ~root ?db_path quest (fun db repo_id ->
        let next_n = next_entry_id_in db ~repo_id quest in
        let entry = {
          Scratchpad.id = Printf.sprintf "sp-%d" next_n;
          ts = Gitx.now_ts ();
          node;
          author;
          kind;
          key;
          body;
          refs;
          active = true;
          resolved_at = None;
          resolution = None;
          resolves_id = None;
        } in
        insert_row_in db ~repo_id ~quest ~entry_id:next_n ~entry ~resolves_n:None;
        Ok entry)

let trim_target_opt = function
  | None -> Ok None
  | Some s ->
      let t = String.trim s in
      if t = "" then Error (`Usage "resolve target must be non-empty")
      else Ok (Some t)

let matched_prev_num ~existing ~key ~id =
  let folded = Scratchpad.fold existing in
  let matched =
    match key, id with
    | Some k, None -> List.find_opt (fun (e : Scratchpad.entry) -> e.key = Some k) folded
    | None, Some tid ->
        List.find_opt (fun (e : Scratchpad.entry) ->
          e.id = tid || e.resolves_id = Some tid) folded
    | _ -> None in
  match matched with
  | None -> None
  | Some prev ->
      let target_str = Option.value prev.resolves_id ~default:prev.id in
      Scratchpad.sp_num_of_id target_str

let resolve_in ~root ?db_path ~quest ~key ~id ~author ~reason () =
  match trim_target_opt key, trim_target_opt id with
  | Error _ as e, _ | _, (Error _ as e) -> e
  | Ok None, Ok None -> Error (`Usage "resolve requires --key <k> or --id <id>")
  | Ok (Some _), Ok (Some _) -> Error (`Usage "pass either --key or --id, not both")
  | Ok key, Ok id ->
      with_write_tx ~root ?db_path quest (fun db repo_id ->
          let existing = read_raw_rows_in db ~repo_id quest in
          match Scratchpad.resolve_target ~entries:existing ~key ~id
                  ~ts:(Gitx.now_ts ()) ~author ~reason with
          | Error msg -> Error (`Not_found msg)
          | Ok entry ->
              let next_n = next_entry_id_in db ~repo_id quest in
              let resolves_n =
                match matched_prev_num ~existing ~key ~id with
                | Some n -> Some n
                | None -> Some 0 in
              let entry' = { entry with id = Printf.sprintf "sp-%d" next_n } in
              insert_row_in db ~repo_id ~quest ~entry_id:next_n ~entry:entry' ~resolves_n;
              Ok entry')

(* ---------- repo-rooted wrappers ---------- *)

let read_folded quest =
  match read_folded_in ~root:(Gitx.current_root ()) quest with
  | Ok entries -> entries
  | Error _ -> []

let add ~quest ~node ~author ~kind ~key ~body ~refs =
  add_in ~root:(Gitx.current_root ()) ~quest ~node ~author ~kind ~key ~body ~refs ()

let resolve ~quest ~key ~id ~author ~reason =
  resolve_in ~root:(Gitx.current_root ()) ~quest ~key ~id ~author ~reason ()
