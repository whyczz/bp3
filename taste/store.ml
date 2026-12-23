open Sql

type t = { db : Sqlite3.db; host : string }
type error = Sql.error =
  | Wrong_profile | Foreign_store | Unsupported_schema | Busy
  | Conflict | Invalid | Storage

let close t = ignore (Sqlite3.db_close t.db)

let initialize db host profile =
  let* () = exec db {|
    PRAGMA application_id = 0x54535445;
    CREATE TABLE taste_profile(host TEXT NOT NULL, profile TEXT NOT NULL);
    PRAGMA user_version = 1;
  |} in
  write db "INSERT INTO taste_profile VALUES(?,?)" [text host; text profile]

let verify db host profile =
  let* marker = rows db "PRAGMA application_id" [] in
  if marker <> [[|int 0x54535445|]] then Error Foreign_store else
  let* schema = rows db "PRAGMA user_version" [] in
  match schema with
  | [[|Sqlite3.Data.INT (1L | 2L as version)|]] ->
      let* header = rows db "SELECT host,profile FROM taste_profile" [] in
      (match header with
       | [row] when row = [|text host; text profile|] -> Ok version
       | [_] -> Error Wrong_profile
       | _ -> Error Foreign_store)
  | _ -> Error Unsupported_schema

let migrate db version =
  if version = 2L then Ok () else
  exec db {|
    CREATE TABLE definitions(
      name TEXT NOT NULL, version INTEGER NOT NULL, descriptor TEXT NOT NULL,
      PRIMARY KEY(name,version));
    PRAGMA user_version = 2;
  |}

let dedicated_file path =
  try
    let fd = Unix.openfile path [O_CREAT; O_EXCL; O_WRONLY] 0o600 in
    Unix.close fd;
    Ok true
  with Unix.Unix_error (Unix.EEXIST, _, _) ->
    let st = Unix.lstat path in
    if st.st_kind <> Unix.S_REG then Error Foreign_store else Ok (st.st_size = 0)

let open_profile ~path ~host ~profile =
  if Filename.is_relative path || not (List.for_all valid [host; profile; path])
  then Error Invalid else
  try
    let* empty = dedicated_file path in
    (* Closing even an idle read-write connection can checkpoint someone
       else's WAL. Do not acquire one until identity is established. *)
    let* () =
      if empty then Ok () else
      let db = Sqlite3.db_open ~mode:`READONLY ~uri:false path in
      Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db))
        (fun () -> Result.map ignore (verify db host profile))
    in
    let db = Sqlite3.db_open ~mode:`NO_CREATE ~uri:false path in
    let t = { db; host } in
    let bind () =
      let* () = exec db "PRAGMA foreign_keys = ON" in
      (* No write transaction on a foreign file. Recheck under the write
         lock, including the empty-file race with a concurrent opener. *)
      transaction db (fun () ->
        let* () =
          if empty && (Unix.stat path).st_size = 0 then initialize db host profile
          else Ok ()
        in
        let* version = verify db host profile in
        migrate db version)
    in
    (match bind () with
     | Ok () -> Ok t
     | Error e -> close t; Error e
     | exception exn -> close t; raise exn)
  with
  | Unix.Unix_error _ | Sqlite3.Error _ | Sqlite3.SqliteError _ -> Error Storage

let definition t ~name ~version =
  let* result = rows t.db "SELECT descriptor FROM definitions WHERE name=? AND version=?"
    [text name; int version] in
  match result with
  | [] -> Ok None
  | [[|Sqlite3.Data.TEXT raw|]] ->
      (match Descriptor.decode raw with
       | Ok d when d.name = name && d.version = version -> Ok (Some d)
       | _ -> Error Storage)
  | _ -> Error Storage

let define t (d : Descriptor.t) =
  let* wire = Descriptor.encode d |> Result.map_error (fun _ -> Invalid) in
  if not (String.starts_with ~prefix:(t.host ^ ".") d.name) then Error Wrong_profile
  else transaction t.db (fun () ->
    let* current = definition t ~name:d.name ~version:d.version in
    match current with
    | Some old -> if old = d then Ok () else Error Conflict
    | None -> write t.db "INSERT INTO definitions VALUES(?,?,?)"
        [text d.name; int d.version; text wire])
