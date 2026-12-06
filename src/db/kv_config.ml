(* kv_config — machine-global whitelisted key/value config in bp3.sqlite.
   Strict key whitelist with pure type validation; zero dependency on bp3_quest. *)

type key_spec =
  | Non_empty_path
  | Positive_int

let whitelist =
  [
    ("backup_dir", Non_empty_path);
    ("backup_keep", Positive_int);
    ("setup_slow_s", Positive_int);
    ("depth_cap", Positive_int);
  ]

let known_keys = List.map fst whitelist

let spec_of_key k = List.assoc_opt k whitelist

let is_known_key k = Option.is_some (spec_of_key k)

let unknown_key_msg k =
  Printf.sprintf "unknown config key %S (allowed: %s)" k (String.concat ", " known_keys)

let validate_key k =
  if is_known_key k then Ok k else Error (unknown_key_msg k)

let validate_key_value k raw =
  match spec_of_key k with
  | None -> Error (unknown_key_msg k)
  | Some Non_empty_path ->
      let v = String.trim raw in
      if v = "" then Error (Printf.sprintf "config key %S must be a non-empty path" k)
      else Ok v
  | Some Positive_int -> (
      let v = String.trim raw in
      match int_of_string_opt v with
      | Some n when n >= 1 -> Ok (string_of_int n)
      | _ -> Error (Printf.sprintf "config key %S must be a positive integer (>= 1): %S" k raw))

let ensure_known_key k =
  match validate_key k with
  | Ok _ -> ()
  | Error msg -> Db.usage msg

let get_in db k =
  ensure_known_key k;
  match
    Db.query_rows db "SELECT value FROM kv_config WHERE key = ?;" [ Sqlite3.Data.TEXT k ]
  with
  | row :: _ when Array.length row > 0 -> Some (Db.data_to_str row.(0))
  | _ -> None

let get_int_in db k =
  match get_in db k with
  | Some s -> int_of_string_opt s
  | None -> None

let set_in db k raw =
  let v =
    match validate_key_value k raw with
    | Ok v -> v
    | Error msg -> Db.usage msg
  in
  let ts = Db.now_ts () in
  Db.exec_params db
    "INSERT INTO kv_config (key, value, updated_at) VALUES (?, ?, ?) \
     ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at;"
    [ Sqlite3.Data.TEXT k; Sqlite3.Data.TEXT v; Sqlite3.Data.TEXT ts ];
  v

let unset_in db k =
  ensure_known_key k;
  Db.exec_params db "DELETE FROM kv_config WHERE key = ?;" [ Sqlite3.Data.TEXT k ];
  Sqlite3.changes db > 0

let list_in db =
  Db.query_rows db "SELECT key, value, updated_at FROM kv_config ORDER BY key ASC;" []
  |> List.map (fun row ->
         (Db.data_to_str row.(0), Db.data_to_str row.(1), Db.data_to_str row.(2)))

let get ?db_path k =
  ensure_known_key k;
  Db.with_db ?path:db_path (fun db -> get_in db k)

let set ?db_path k raw =
  let v =
    match validate_key_value k raw with
    | Ok v -> v
    | Error msg -> Db.usage msg
  in
  Db.with_db ?path:db_path (fun db ->
      Db.with_tx_immediate db (fun db -> set_in db k v))

let unset ?db_path k =
  ensure_known_key k;
  Db.with_db ?path:db_path (fun db ->
      Db.with_tx_immediate db (fun db -> unset_in db k))

let list ?db_path () = Db.with_db ?path:db_path list_in
