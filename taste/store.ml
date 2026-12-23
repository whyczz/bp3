open Sql

type t = { db : Sqlite3.db; host : string }
type error = Sql.error =
  | Wrong_profile | Foreign_store | Unsupported_schema | Busy
  | Conflict | Invalid | Storage | Stale | Deleted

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
  | [[|Sqlite3.Data.INT (1L | 2L | 3L | 4L as version)|]] ->
      let* header = rows db "SELECT host,profile FROM taste_profile" [] in
      (match header with
       | [row] when row = [|text host; text profile|] -> Ok version
       | [_] -> Error Wrong_profile
       | _ -> Error Foreign_store)
  | _ -> Error Unsupported_schema

let migrate db version =
  let* () = if version >= 2L then Ok () else
  exec db {|
    CREATE TABLE definitions(
      name TEXT NOT NULL, version INTEGER NOT NULL, descriptor TEXT NOT NULL,
      PRIMARY KEY(name,version));
    PRAGMA user_version = 2;
  |} in
  let* () = if version >= 3L then Ok () else
  exec db {|
    CREATE TABLE events(
      id INTEGER PRIMARY KEY, name TEXT NOT NULL, version INTEGER NOT NULL,
      event TEXT NOT NULL, family TEXT NOT NULL, source_version INTEGER NOT NULL,
      position INTEGER NOT NULL, UNIQUE(name,version,event),
      FOREIGN KEY(name,version) REFERENCES definitions(name,version));
    CREATE TABLE items(
      id TEXT PRIMARY KEY NOT NULL DEFAULT (lower(hex(randomblob(16)))),
      event_id INTEGER NOT NULL REFERENCES events ON DELETE CASCADE,
      evidence INTEGER NOT NULL, ordinal INTEGER NOT NULL, item_key TEXT NOT NULL,
      input TEXT NOT NULL, context TEXT NOT NULL, UNIQUE(event_id,evidence,item_key));
    CREATE TABLE runs(
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      item TEXT NOT NULL REFERENCES items ON DELETE CASCADE,
      predictor TEXT NOT NULL, proposal TEXT);
    CREATE TABLE assessments(
      id INTEGER PRIMARY KEY, item TEXT NOT NULL REFERENCES items ON DELETE CASCADE,
      revision INTEGER NOT NULL, run_id INTEGER REFERENCES runs,
      judge TEXT NOT NULL, policy TEXT NOT NULL, disposition TEXT NOT NULL,
      reason TEXT NOT NULL, suggestion TEXT);
    PRAGMA user_version = 3;
  |} in
  if version >= 4L then Ok () else
  exec db {|
    CREATE TABLE capture(
      name TEXT NOT NULL, version INTEGER NOT NULL, at_position INTEGER NOT NULL,
      active INTEGER NOT NULL CHECK(active IN (0,1)),
      PRIMARY KEY(name,version,at_position),
      FOREIGN KEY(name,version) REFERENCES definitions(name,version));
    CREATE TABLE suppressed(
      name TEXT NOT NULL, kind TEXT NOT NULL, identifier TEXT NOT NULL,
      PRIMARY KEY(name,kind,identifier));
    PRAGMA user_version = 4;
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

type ('i, 'c, 'p, 'a) bound = {
  store : t;
  draft : Descriptor.t;
  bindings : ('i, 'c, 'p, 'a) Preview.bindings;
}

type ('i, 'c) item = { key : string; input : 'i; context : 'c }
type source = { event : string; family : string; source_version : int; position : int option }
type gap = Indeterminate_position
type recorded = Created | Identical | Excluded | Gap of gap
type stamp = { item_id : string; evidence : int; revision : int; run_id : int option }
type 'p prediction = Abstain | Proposed of 'p
type 'p run = { id : int; predictor : string; prediction : 'p prediction }
type disposition = Routine | Flagged | Uncertain
type 'a assessment = {
  displayed : stamp;
  judge : string;
  policy : string;
  disposition : disposition;
  reason : string;
  suggestion : 'a option;
}
type ('i, 'c, 'p, 'a) example = {
  source : source;
  item : ('i, 'c) item;
  stamp : stamp;
  runs : 'p run list;
  assessments : 'a assessment list;
  answer : 'a option;
}

let bind store (draft : Descriptor.t) bindings =
  let* saved = definition store ~name:draft.name ~version:draft.version in
  if saved <> Some draft || Preview.mismatch draft bindings <> None ||
     not (List.mem draft.event bindings.events)
  then Error Invalid else Ok { store; draft; bindings }

let scope b = [text b.draft.name; int b.draft.version]

let encode_item b item =
  if not (valid item.key) then Error Invalid else
  let* input = Value.encode b.bindings.input item.input in
  let+ context = Value.encode b.bindings.context item.context in
  [text item.key; text input; text context]

let insert_item db event_id evidence ordinal fields =
  write db {|
    INSERT INTO items(event_id,evidence,ordinal,item_key,input,context)
    VALUES(?,?,?,?,?,?)|} (event_id :: int evidence :: int ordinal :: fields)

let project b source position fields =
  let db = b.store.db in
  let identity = scope b @ [text source.event] in
  let metadata = [text source.family; int source.source_version; int position] in
  let* prior = rows db {|
    SELECT id,family,source_version,position FROM events
    WHERE name=? AND version=? AND event=?|} identity in
  match prior with
  | [] ->
      let* () = write db {|
        INSERT INTO events(name,version,event,family,source_version,position)
        VALUES(?,?,?,?,?,?)|} (identity @ metadata) in
      let id = Sqlite3.Data.INT (Sqlite3.last_insert_rowid db) in
      let+ _ = fields |> List.mapi (fun i x -> i,x)
        |> traverse (fun (i,x) -> insert_item db id 1 i x) in
      Created
  | [[|id;family;version;position|]] ->
      let* saved = rows db {|
        SELECT item_key,input,context FROM items
        WHERE event_id=? AND evidence=1 ORDER BY ordinal|} [id] in
      if [family;version;position] = metadata && List.map Array.to_list saved = fields
      then Ok Identical else Error Conflict
  | _ -> Error Storage

let boundary b ~at active =
  let db = b.store.db in
  if at < 0 then Error Invalid else
  transaction db (fun () ->
    let* _ = bind b.store b.draft b.bindings in
    let* latest = rows db {|
      SELECT at_position,active FROM capture WHERE name=? AND version=?
      ORDER BY at_position DESC LIMIT 1|} (scope b) in
    let* future = rows db {|
      SELECT 1 FROM events WHERE name=? AND version=? AND position>=? LIMIT 1|}
      (scope b @ [int at]) in
    match latest with
    | [[|pos;state|]] when pos = int at && state = int active -> Ok ()
    | [[|Sqlite3.Data.INT pos;_|]] when pos >= Int64.of_int at -> Error Conflict
    | _ when future <> [] -> Error Conflict
    | _ -> write db "INSERT INTO capture VALUES(?,?,?,?)" (scope b @ [int at; int active]))

let activate b ~at ~authorized =
  if authorized then boundary b ~at 1 else Error Invalid
let pause b ~at = boundary b ~at 0

let active_at b position =
  let* state = rows b.store.db {|
    SELECT active FROM capture WHERE name=? AND version=? AND at_position<=?
    ORDER BY at_position DESC LIMIT 1|} (scope b @ [int position]) in
  Ok (state = [[|int 1|]])

let capturing b = active_at b max_int

let delete_family b ~family =
  if not (valid family) then Error Invalid else
  let db = b.store.db and params = [text b.draft.name; text family] in
  transaction db (fun () ->
    let* () = write db {|
      INSERT OR IGNORE INTO suppressed VALUES(?,'family',?)|} params in
    let* () = write db {|
      INSERT OR IGNORE INTO suppressed
      SELECT name,'event',event FROM events WHERE name=? AND family=?|} params in
    write db "DELETE FROM events WHERE name=? AND family=?" params)

let eligible b source position =
  let* deleted = rows b.store.db {|
    SELECT 1 FROM suppressed WHERE name=? AND
    ((kind='family' AND identifier=?) OR (kind='event' AND identifier=?))|}
    [text b.draft.name; text source.family; text source.event] in
  if deleted <> [] then Error Deleted else
  let* moved = rows b.store.db {|
    SELECT 1 FROM events WHERE name=? AND version=? AND event=? AND position<>?|}
    (scope b @ [text source.event; int position]) in
  if moved <> [] then Error Conflict else
  let* now = capturing b in
  if not now then Ok false else active_at b position

let record b source items =
  match source.position with
  | None -> Ok (Gap Indeterminate_position)
  | Some position ->
      if not (valid source.event && valid source.family) ||
         source.source_version < 1 || position < 0 then Error Invalid else
      transaction b.store.db (fun () ->
        let* allowed = eligible b source position in
        if not allowed then Ok Excluded else
        let* fields = traverse (encode_item b) items in
        project b source position fields)

let number n =
  if n <= Int64.of_int max_int && n >= 0L then Ok (Int64.to_int n) else Error Storage

let optional f = function
  | Sqlite3.Data.NULL -> Ok None
  | data -> let+ x = f data in Some x

let optional_id = optional (function Sqlite3.Data.INT n -> number n | _ -> Error Storage)
let nullable f = function None -> Sqlite3.Data.NULL | Some x -> f x

let read_run shape = function
  | [|Sqlite3.Data.INT n; TEXT predictor; proposal|] ->
      let* id = number n in
      let+ prediction = match proposal with
        | Sqlite3.Data.NULL -> Ok Abstain
        | TEXT raw -> let+ x = Value.decode shape raw in Proposed x
        | _ -> Error Storage
      in
      { id; predictor; prediction }
  | _ -> Error Storage

let read_assessment shape item_id evidence = function
  | [|Sqlite3.Data.INT rev; run; TEXT judge; TEXT policy; TEXT status; TEXT reason; edit|] ->
      let* revision = number rev in
      let* run_id = optional_id run in
      let* disposition = match status with
        | "routine" -> Ok Routine | "flagged" -> Ok Flagged
        | "uncertain" -> Ok Uncertain | _ -> Error Storage in
      let+ suggestion = optional (function
        | Sqlite3.Data.TEXT raw -> Value.decode shape raw
        | _ -> Error Storage) edit in
      { displayed = { item_id; evidence; revision; run_id };
        judge; policy; disposition; reason; suggestion }
  | _ -> Error Storage

let read_example b = function
  | [|Sqlite3.Data.TEXT event; TEXT family; INT version; INT pos; TEXT item_id;
      INT generation; TEXT key; TEXT raw_input; TEXT raw_context|] ->
      let db = b.store.db in
      let* source_version = number version in
      let* position = number pos in
      let* evidence = number generation in
      let* input = Value.decode b.bindings.input raw_input in
      let* context = Value.decode b.bindings.context raw_context in
      let* predictions = rows db
        "SELECT id,predictor,proposal FROM runs WHERE item=? ORDER BY id"
        [text item_id] in
      let* runs = traverse (read_run b.bindings.proposal) predictions in
      let run_id = match List.rev runs with [] -> None | r :: _ -> Some r.id in
      let* advice = rows db {|
        SELECT revision,run_id,judge,policy,disposition,reason,suggestion
        FROM assessments WHERE item=? ORDER BY id|} [text item_id] in
      let+ assessments = traverse (read_assessment b.bindings.answer item_id evidence) advice in
      { source = { event; family; source_version; position = Some position }; item = {key; input; context};
        stamp = { item_id; evidence; revision = 0; run_id }; runs; assessments; answer = None }
  | _ -> Error Storage

let examples b =
  transaction ~read_only:true b.store.db (fun () ->
    let* data = rows b.store.db {|
      SELECT e.event,e.family,e.source_version,e.position,i.id,i.evidence,
             i.item_key,i.input,i.context
      FROM events e JOIN items i ON i.event_id=e.id
      WHERE e.name=? AND e.version=? ORDER BY e.position,e.event,i.ordinal|} (scope b) in
    traverse (read_example b) data)

let check_stamp b expected =
  let* current = rows b.store.db {|
    SELECT i.evidence,(SELECT max(id) FROM runs WHERE item=i.id)
    FROM items i JOIN events e ON i.event_id=e.id
    WHERE e.name=? AND e.version=? AND i.id=?|} (scope b @ [text expected.item_id]) in
  if expected.revision = 0 &&
     current = [[|int expected.evidence; nullable int expected.run_id|]]
  then Ok () else Error Stale

let replay_expected b expected ~predictor prediction =
  if not (valid predictor) then Error Invalid else
  let* proposal = match prediction with
    | Abstain -> Ok Sqlite3.Data.NULL
    | Proposed p -> let+ raw = Value.encode b.bindings.proposal p in text raw in
  transaction b.store.db (fun () ->
    let* () = check_stamp b expected in
    write b.store.db "INSERT INTO runs(item,predictor,proposal) VALUES(?,?,?)"
      [text expected.item_id; text predictor; proposal])

let assess b a =
  if not (List.for_all valid [a.judge; a.policy; a.reason]) then Error Invalid else
  let* edit = match a.suggestion with
    | None -> Ok Sqlite3.Data.NULL
    | Some x -> let+ raw = Value.encode b.bindings.answer x in text raw in
  let status = match a.disposition with
    | Routine -> "routine" | Flagged -> "flagged" | Uncertain -> "uncertain" in
  let s = a.displayed in
  transaction b.store.db (fun () ->
    let* () = check_stamp b s in
    write b.store.db {|
      INSERT INTO assessments(item,revision,run_id,judge,policy,disposition,reason,suggestion)
      VALUES(?,?,?,?,?,?,?,?)|}
      [text s.item_id; int s.revision; nullable int s.run_id; text a.judge;
       text a.policy; text status; text a.reason; edit])
