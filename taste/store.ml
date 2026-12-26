open Sql

type t = { db : Sqlite3.db; host : string }
type error = Sql.error =
  | Wrong_profile | Foreign_store | Unsupported_schema | Busy
  | Conflict | Invalid | Storage | Stale | Deleted | Forbidden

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
  | [[|Sqlite3.Data.INT (1L | 2L | 3L | 4L | 5L | 6L | 7L | 8L | 9L | 10L | 11L | 12L | 13L | 14L as version)|]] ->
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
  let* () = if version >= 4L then Ok () else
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
  |} in
  let* () = if version >= 5L then Ok () else
  exec db {|
    CREATE TABLE reviews(
      item TEXT NOT NULL REFERENCES items ON DELETE CASCADE,
      revision INTEGER NOT NULL, run_id INTEGER REFERENCES runs, answer TEXT NOT NULL,
      purpose TEXT, prompt TEXT, preferred TEXT, rejected TEXT,
      PRIMARY KEY(item,revision));
    PRAGMA user_version = 5;
  |} in
  let* () = if version >= 6L then Ok () else
  exec db {|
    ALTER TABLE events ADD COLUMN initial INTEGER NOT NULL DEFAULT 1;
    CREATE TABLE members(
      event_id INTEGER NOT NULL REFERENCES events ON DELETE CASCADE,
      revision INTEGER NOT NULL, ordinal INTEGER NOT NULL,
      item TEXT NOT NULL REFERENCES items ON DELETE CASCADE,
      PRIMARY KEY(event_id,revision,ordinal), UNIQUE(event_id,revision,item));
    INSERT INTO members SELECT event_id,1,ordinal,id FROM items;
    CREATE VIEW current_items AS
      SELECT i.*,m.ordinal AS current_ordinal,m.revision AS boundary
      FROM members m JOIN items i ON i.id=m.item AND i.event_id=m.event_id
      WHERE m.revision=(SELECT max(revision) FROM members WHERE event_id=m.event_id);
    PRAGMA user_version = 6;
  |} in
  let* () = if version >= 7L then Ok () else
  exec db {|
    CREATE TABLE assignments(
      seq INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE DEFAULT (lower(hex(randomblob(16)))),
      item TEXT NOT NULL REFERENCES items ON DELETE CASCADE,
      revision INTEGER NOT NULL, run_id INTEGER REFERENCES runs ON DELETE CASCADE);
    CREATE UNIQUE INDEX assignment_stamp ON assignments(item,revision,coalesce(run_id,0));
    CREATE TRIGGER assign_capture AFTER INSERT ON items BEGIN
      INSERT INTO assignments(item,revision) VALUES(new.id,0);
    END;
    CREATE TRIGGER assign_prediction AFTER INSERT ON runs BEGIN
      INSERT INTO assignments(item,revision,run_id)
      VALUES(new.item,coalesce((SELECT max(revision) FROM reviews WHERE item=new.item),0),new.id);
    END;
    CREATE VIEW open_work AS
      SELECT a.*,i.evidence,i.item_key,i.input,i.context,e.name,e.version
      FROM assignments a JOIN current_items i ON a.item=i.id JOIN events e ON e.id=i.event_id
      WHERE a.run_id IS (SELECT max(id) FROM runs WHERE item=a.item)
        AND a.revision=coalesce((SELECT max(revision) FROM reviews WHERE item=a.item),0)
        AND NOT EXISTS (SELECT 1 FROM assessments s WHERE s.item=a.item
                        AND s.revision=a.revision AND s.run_id IS a.run_id);
    PRAGMA user_version = 7;
  |} in
  let* () = if version >= 8L then Ok () else
  exec db {|
    CREATE TABLE receipts(
      name TEXT NOT NULL, version INTEGER NOT NULL, submission_id TEXT NOT NULL,
      assignment TEXT NOT NULL UNIQUE REFERENCES assignments(id) ON DELETE CASCADE,
      assessment INTEGER NOT NULL UNIQUE REFERENCES assessments ON DELETE CASCADE,
      assessed_at INTEGER NOT NULL, PRIMARY KEY(name,version,submission_id));
    PRAGMA user_version = 8;
  |} in
  let* () = if version >= 9L then Ok () else
  exec db {|
    CREATE TABLE learning(
      name TEXT NOT NULL, version INTEGER NOT NULL, epoch INTEGER NOT NULL,
      enabled INTEGER NOT NULL, PRIMARY KEY(name,version),
      FOREIGN KEY(name,version) REFERENCES definitions(name,version));
    CREATE TABLE experiments(
      snapshot TEXT PRIMARY KEY NOT NULL DEFAULT (lower(hex(randomblob(16)))),
      name TEXT NOT NULL, version INTEGER NOT NULL, epoch INTEGER NOT NULL,
      selection TEXT NOT NULL, consumed INTEGER NOT NULL DEFAULT 0,
      UNIQUE(name,version,epoch,selection),
      FOREIGN KEY(name,version) REFERENCES learning(name,version));
    CREATE TABLE experiment_items(
      snapshot TEXT NOT NULL REFERENCES experiments(snapshot) ON DELETE CASCADE,
      item TEXT NOT NULL, family TEXT NOT NULL, training INTEGER NOT NULL,
      PRIMARY KEY(snapshot,item));
    CREATE INDEX contributed ON experiment_items(item);
    CREATE INDEX used_for_fit ON experiment_items(family,training);
    CREATE TABLE holdouts(
      name TEXT NOT NULL, family TEXT NOT NULL,
      snapshot TEXT NOT NULL REFERENCES experiments(snapshot) ON DELETE CASCADE,
      PRIMARY KEY(name,family));
    CREATE INDEX reserved_by ON holdouts(snapshot);
    PRAGMA user_version = 9;
  |} in
  let* () = if version >= 10L then Ok () else
  exec db {|
    CREATE TABLE reports(
      snapshot TEXT PRIMARY KEY NOT NULL REFERENCES experiments(snapshot),
      algorithm TEXT NOT NULL, parameters TEXT NOT NULL, summary TEXT NOT NULL);
    CREATE TABLE live_topics(
      name TEXT NOT NULL, version INTEGER NOT NULL,
      snapshot TEXT NOT NULL UNIQUE REFERENCES reports(snapshot),
      PRIMARY KEY(name,version));
    PRAGMA user_version = 10;
  |} in
  let* () = if version >= 11L then Ok () else
  exec db {|
    ALTER TABLE experiments ADD COLUMN failed INTEGER NOT NULL DEFAULT 0;
    PRAGMA user_version = 11;
  |} in
  let* () = if version >= 12L then Ok () else
  exec db {|
    CREATE TABLE fixed_rules(
      name TEXT NOT NULL, version INTEGER NOT NULL, rule TEXT NOT NULL,
      PRIMARY KEY(name,version), FOREIGN KEY(name,version) REFERENCES definitions(name,version));
    CREATE TRIGGER disable_live AFTER UPDATE OF parameters ON reports
    WHEN new.parameters='' BEGIN
      DELETE FROM live_topics WHERE snapshot=new.snapshot;
    END;
    PRAGMA user_version = 12;
  |} in
  let* () = if version >= 13L then Ok () else
  exec db {|
    ALTER TABLE experiments ADD COLUMN attempted INTEGER NOT NULL DEFAULT 0;
    UPDATE experiments SET attempted=rowid;
    CREATE INDEX last_attempt ON experiments(name,version,attempted);
    PRAGMA user_version = 13;
  |} in
  if version >= 14L then Ok () else
  exec db {|
    ALTER TABLE experiments ADD COLUMN checkpoint TEXT;
    ALTER TABLE experiments ADD COLUMN attempts INTEGER NOT NULL DEFAULT 0;
    ALTER TABLE reports ADD COLUMN delivered INTEGER NOT NULL DEFAULT 0;
    DROP TRIGGER IF EXISTS revoke_learning;
    DROP TRIGGER IF EXISTS invalidate_review;
    DROP TRIGGER IF EXISTS invalidate_run;
    DROP TRIGGER IF EXISTS invalidate_deleted;
    DROP TRIGGER IF EXISTS invalidate_split;
    CREATE TRIGGER invalidate_parameters AFTER UPDATE OF checkpoint ON experiments
    WHEN new.checkpoint='' BEGIN
      UPDATE reports SET parameters='' WHERE snapshot=new.snapshot;
    END;
    CREATE TRIGGER clear_checkpoint AFTER INSERT ON reports BEGIN
      UPDATE experiments SET checkpoint=NULL WHERE snapshot=new.snapshot;
    END;
    CREATE TRIGGER revoke_learning AFTER UPDATE OF epoch ON learning BEGIN
      UPDATE experiments SET checkpoint='' WHERE snapshot IN
        (SELECT snapshot FROM experiments WHERE name=new.name AND version=new.version);
    END;
    CREATE TRIGGER invalidate_review AFTER INSERT ON reviews BEGIN
      UPDATE experiments SET checkpoint='' WHERE snapshot IN
        (SELECT snapshot FROM experiment_items WHERE item=new.item);
    END;
    CREATE TRIGGER invalidate_run AFTER INSERT ON runs BEGIN
      UPDATE experiments SET checkpoint='' WHERE snapshot IN
        (SELECT snapshot FROM experiment_items WHERE item=new.item);
    END;
    CREATE TRIGGER invalidate_deleted BEFORE DELETE ON items BEGIN
      UPDATE experiments SET checkpoint='' WHERE snapshot IN
        (SELECT snapshot FROM experiment_items WHERE item=old.id);
    END;
    CREATE TRIGGER invalidate_split AFTER INSERT ON members BEGIN
      UPDATE experiments SET checkpoint='' WHERE snapshot IN
        (SELECT d.snapshot FROM experiment_items d JOIN items i ON i.id=d.item
         WHERE i.event_id=new.event_id);
    END;
    PRAGMA user_version = 14;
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
type disposition = Routine | Flagged | Uncertain | Cannot_judge
type 'a assessment = {
  displayed : stamp;
  judge : string;
  policy : string;
  disposition : disposition;
  reason : string;
  suggestion : 'a option;
}
type purpose = Local_training | Export of Evals.format
type permission = { purpose : purpose; preview : Review.preview }
type grant = { name : string; version : int; approved : stamp; permission : permission }
type 'a decision = Save of 'a * permission option | Withdraw
type ('i, 'c, 'p, 'a) example = {
  source : source;
  item : ('i, 'c) item;
  stamp : stamp;
  runs : 'p run list;
  assessments : 'a assessment list;
  answer : 'a option;
  grant : grant option;
}

let bind store (draft : Descriptor.t) bindings =
  let* saved = definition store ~name:draft.name ~version:draft.version in
  if saved <> Some draft || Preview.mismatch draft bindings <> None ||
     not (List.mem draft.event bindings.events)
  then Error Invalid else Ok { store; draft; bindings }

type local = Sql.local
let local b : local =
  {db=b.store.db; name=b.draft.name; version=b.draft.version; labels=b.draft.vocabulary.labels}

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

let project b source position initial fields =
  let db = b.store.db in
  let identity = scope b @ [text source.event] in
  let metadata = [text source.family; int source.source_version; int position; int initial] in
  let* prior = rows db {|
    SELECT id,family,source_version,position,initial FROM events
    WHERE name=? AND version=? AND event=?|} identity in
  match prior with
  | [] ->
      let* () = write db {|
        INSERT INTO events(name,version,event,family,source_version,position,initial)
        VALUES(?,?,?,?,?,?,?)|} (identity @ metadata) in
      let id = Sqlite3.Data.INT (Sqlite3.last_insert_rowid db) in
      let* _ = fields |> List.mapi (fun i x -> i,x)
        |> traverse (fun (i,x) -> insert_item db id initial i x) in
      let+ () = write db {|
        INSERT INTO members SELECT event_id,evidence,ordinal,id FROM items WHERE event_id=?|}
        [id] in
      Created
  | [[|id;family;version;position;first|]] ->
      let* saved = rows db {|
        SELECT item_key,input,context FROM items
        WHERE event_id=? AND evidence=? ORDER BY ordinal|} [id;first] in
      if [family;version;position;first] = metadata && List.map Array.to_list saved = fields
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

let record ?(boundary=1) b source items =
  match source.position with
  | None -> Ok (Gap Indeterminate_position)
  | Some position ->
      if not (valid source.event && valid source.family) ||
         source.source_version < 1 || position < 0 || boundary < 1 then Error Invalid else
      transaction b.store.db (fun () ->
        let* allowed = eligible b source position in
        if not allowed then Ok Excluded else
        let* fields = traverse (encode_item b) items in
        project b source position boundary fields)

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
        | "uncertain" -> Ok Uncertain | "cannot_judge" -> Ok Cannot_judge | _ -> Error Storage in
      let+ suggestion = optional (function
        | Sqlite3.Data.TEXT raw -> Value.decode shape raw
        | _ -> Error Storage) edit in
      { displayed = { item_id; evidence; revision; run_id };
        judge; policy; disposition; reason; suggestion }
  | _ -> Error Storage

(* A permission belongs to exactly one review and optional run. Neither
   later reviews nor new runs inherit it. Keep the history append-only. *)
let permission_of_row purpose prompt preferred rejected =
  match purpose, prompt, preferred, rejected with
  | Sqlite3.Data.NULL, Sqlite3.Data.NULL, Sqlite3.Data.NULL, Sqlite3.Data.NULL -> Ok None
  | TEXT kind, TEXT prompt, TEXT preferred, data ->
      let* purpose = match kind with
        | "local" -> Ok Local_training | "sft" -> Ok (Export Sft)
        | "dpo" -> Ok (Export Dpo) | _ -> Error Storage in
      let+ rejected = optional (function
        | Sqlite3.Data.TEXT x -> Ok x | _ -> Error Storage) data in
      Some { purpose; preview = { Review.prompt; preferred; rejected } }
  | _ -> Error Storage

let reviewed b item_id evidence run_id =
  let* review = rows b.store.db {|
    SELECT revision,run_id,answer,purpose,prompt,preferred,rejected
    FROM reviews WHERE item=? ORDER BY revision DESC LIMIT 1|} [text item_id] in
  match review with
  | [] -> Ok ({item_id; evidence; revision = 0; run_id}, None, None)
  | [[|Sqlite3.Data.INT n; run; TEXT raw; purpose; prompt; preferred; rejected|]] ->
      let* revision = number n in
      let* answer = Value.decode b.bindings.answer raw in
      let stamp = { item_id; evidence; revision; run_id } in
      let+ permission = permission_of_row purpose prompt preferred rejected in
      let grant =
        if run <> nullable int run_id then None else
        Option.map (fun permission ->
          { name = b.draft.name; version = b.draft.version; approved = stamp; permission })
          permission in
      stamp, Some answer, grant
  | _ -> Error Storage

let read_example b = function
  | [|Sqlite3.Data.TEXT event; TEXT family; INT version; INT pos; TEXT item_id;
      INT generation; TEXT key; TEXT raw_input; TEXT raw_context; _|] ->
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
      let* assessments = traverse (read_assessment b.bindings.answer item_id evidence) advice in
      let+ stamp,answer,grant = reviewed b item_id evidence run_id in
      { source = { event; family; source_version; position = Some position }; item = {key; input; context};
        stamp; runs; assessments; answer; grant }
  | _ -> Error Storage

let projected b ~event ~item_id =
  rows b.store.db {|
    SELECT e.event,e.family,e.source_version,e.position,i.id,i.evidence,
           i.item_key,i.input,i.context,i.boundary
    FROM events e JOIN current_items i ON i.event_id=e.id
    WHERE e.name=? AND e.version=? AND (?3 IS NULL OR i.id=?3)
      AND (?4 IS NULL OR e.event=?4)
    ORDER BY e.position,e.event,i.current_ordinal|}
    (scope b @ [nullable text item_id; nullable text event])

let snapshot b item_id =
  transaction ~read_only:true b.store.db (fun () ->
    let* data = projected b ~event:None ~item_id in
    traverse (read_example b) data)

let examples b = snapshot b None

let check_stamp b expected =
  let* current = rows b.store.db {|
    SELECT i.evidence,(SELECT max(id) FROM runs WHERE item=i.id),
           coalesce((SELECT max(revision) FROM reviews WHERE item=i.id),0)
    FROM current_items i JOIN events e ON i.event_id=e.id
    WHERE e.name=? AND e.version=? AND i.id=?|} (scope b @ [text expected.item_id]) in
  if current = [[|int expected.evidence; nullable int expected.run_id; int expected.revision|]]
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

let assessment_fields b a =
  if not (List.for_all valid [a.judge; a.policy; a.reason]) then Error Invalid else
  let* edit = match a.suggestion with
    | None -> Ok Sqlite3.Data.NULL
    | Some x -> let+ raw = Value.encode b.bindings.answer x in text raw in
  let status = match a.disposition with
    | Routine -> "routine" | Flagged -> "flagged" | Uncertain -> "uncertain"
    | Cannot_judge -> "cannot_judge" in
  let s = a.displayed in
  Ok [text s.item_id; int s.revision; nullable int s.run_id; text a.judge;
      text a.policy; text status; text a.reason; edit]

let insert_assessment db fields =
  write db {|
    INSERT INTO assessments(item,revision,run_id,judge,policy,disposition,reason,suggestion)
    VALUES(?,?,?,?,?,?,?,?)|} fields

let assess b a =
  let* fields = assessment_fields b a in
  transaction b.store.db (fun () ->
    let* () = check_stamp b a.displayed in
    insert_assessment b.store.db fields)

let permission_fields = function
  | None -> List.init 4 (fun _ -> Sqlite3.Data.NULL)
  | Some {purpose; preview = {prompt; preferred; rejected}} ->
      let kind = match purpose with
        | Local_training -> "local" | Export Sft -> "sft" | Export Dpo -> "dpo" in
      [text kind; text prompt; text preferred; nullable text rejected]

let valid_preview purpose run (p : Review.preview) =
  List.for_all valid (p.prompt :: p.preferred :: Option.to_list p.rejected) &&
  match purpose,run,p.rejected with
  | Local_training,_,None -> true
  | Export Sft,Some {prediction=Proposed _; _},None -> true
  | Export Dpo,Some {prediction=Proposed _; _},Some other -> other <> p.preferred
  | _ -> false

let prepare_review x ~valid_answer ~preview decision =
  match decision with
  | Withdraw ->
      (match x.answer with Some answer -> Ok (answer,None) | None -> Error Invalid)
  | Save (answer,_) when not (valid_answer answer) -> Error Invalid
  | Save (answer,None) -> Ok (answer,None)
  | Save (answer,Some permission) ->
      let run = List.nth_opt (List.rev x.runs) 0 in
      if valid_preview permission.purpose run permission.preview &&
         preview x.item run answer permission.purpose = Some permission.preview
      then Ok (answer,Some permission) else Error Invalid

let save_expected b expected ~valid_answer ~preview decision =
  (* Convert against a consistent snapshot outside the write transaction.
     No caller code runs between the guarded comparison and the append. *)
  let* current = snapshot b (Some expected.item_id) in
  match current with
  | [x] when x.stamp = expected ->
      if expected.revision = max_int then Error Invalid else
      let* answer,permission = prepare_review x ~valid_answer ~preview decision in
      let* raw = Value.encode b.bindings.answer answer in
      let next = { expected with revision = expected.revision + 1 } in
      transaction b.store.db (fun () ->
        let* () = check_stamp b expected in
        let+ () = write b.store.db {|
          INSERT INTO reviews(item,revision,run_id,answer,purpose,prompt,preferred,rejected)
          VALUES(?,?,?,?,?,?,?,?)|}
          ([text next.item_id; int next.revision; nullable int next.run_id; text raw]
            @ permission_fields permission) in
        next)
  | _ -> Error Stale

let projection b ~event =
  transaction ~read_only:true b.store.db (fun () ->
    let* data = projected b ~event:(Some event) ~item_id:None in
    match data with
    | [] -> Error Stale
    | first :: _ ->
        let* boundary = match first.(9) with
          | Sqlite3.Data.INT n -> number n | _ -> Error Storage in
        let+ items = traverse (read_example b) data in
        boundary,items)

let replace_expected ?also b ~event ~boundary expected items =
  if boundary < 1 || boundary = max_int || items = [] then Error Invalid else
  let* fields = traverse (encode_item b) items in
  let keys = List.map (fun i -> i.key) items in
  if List.length (List.sort_uniq String.compare keys) <> List.length keys
  then Error Conflict else
  let db = b.store.db and next = boundary + 1 in
  transaction db (fun () ->
    let* () = check_stamp b expected in
    let* () = match also with None -> Ok () | Some other -> check_stamp b other in
    let* parent = rows db {|
      SELECT e.id FROM events e JOIN current_items i ON i.event_id=e.id
      WHERE e.name=? AND e.version=? AND e.event=? AND i.boundary=? AND i.id=?|}
      (scope b @ [text event; int boundary; text expected.item_id]) in
    let* id = match parent with [[|id|]] -> Ok id | _ -> Error Stale in
    (* Freeze the old membership before inserting the first new reference.
       Never search older revisions for reusable evidence. *)
    let* prior = rows db {|
      SELECT id,item_key,input,context FROM current_items WHERE event_id=?|} [id] in
    let attach (ordinal,values) =
      let same row = [row.(1); row.(2); row.(3)] = values in
      let* item = match List.find_opt same prior with
        | Some row -> Ok row.(0)
        | None ->
            let* () = insert_item db id next ordinal values in
            let* fresh = rows db "SELECT id FROM items WHERE rowid=last_insert_rowid()" [] in
            (match fresh with [[|item|]] -> Ok item | _ -> Error Storage) in
      write db "INSERT INTO members VALUES(?,?,?,?)" [id; int next; int ordinal; item]
    in
    let+ _ = fields |> List.mapi (fun i x -> i,x) |> traverse attach in
    next)

type ('i,'c,'p) work = {
  assignment_id : string;
  taste_version : int;
  displayed : stamp;
  evidence_item : ('i,'c) item;
  prediction_run : 'p run option;
}

let next b ~authorized =
  if not authorized then Error Forbidden else
  let* work = rows b.store.db {|
    SELECT w.id,w.item,w.evidence,w.revision,w.item_key,w.input,w.context,
           r.id,r.predictor,r.proposal
    FROM open_work w LEFT JOIN runs r ON r.id=w.run_id
    WHERE w.name=? AND w.version=? ORDER BY w.seq LIMIT 1|} (scope b) in
  match work with
  | [] -> Ok None
  | [[|Sqlite3.Data.TEXT assignment_id; TEXT item_id; INT generation; INT rev;
        TEXT key; TEXT raw_input; TEXT raw_context; run; predictor; proposal|]] ->
      let* evidence = number generation in
      let* revision = number rev in
      let* input = Value.decode b.bindings.input raw_input in
      let* context = Value.decode b.bindings.context raw_context in
      let+ prediction_run = optional (fun id ->
        read_run b.bindings.proposal [|id;predictor;proposal|]) run in
      let run_id = Option.map (fun r -> r.id) prediction_run in
      Some {assignment_id; taste_version=b.draft.version;
            displayed={item_id;evidence;revision;run_id};
            evidence_item={key;input;context};prediction_run}
  | _ -> Error Storage

type receipt = { submission_id : string; assignment_id : string; disposition : disposition }

(* Reconstruct the canonical request from immutable rows. No second
   stored copy of the stamp, edit or explanation. *)
let submit b ~at ~assignment_id ~submission_id (a:_ assessment) fields =
  let db = b.store.db and s = a.displayed in
  let key = scope b @ [text submission_id] in
  let* previous = rows db {|
    SELECT r.assignment,i.evidence,s.item,s.revision,s.run_id,s.judge,s.policy,
           s.disposition,s.reason,s.suggestion
    FROM receipts r JOIN assessments s ON r.assessment=s.id JOIN items i ON i.id=s.item
    WHERE r.name=? AND r.version=? AND r.submission_id=?|} key in
  match previous with
  | [row] ->
      if Array.to_list row = text assignment_id :: int s.evidence :: fields
      then Ok () else Error Conflict
  | [] ->
      let* current = rows db {|
        SELECT item,evidence,revision,run_id FROM open_work WHERE name=? AND version=? AND id=?|}
        (scope b @ [text assignment_id]) in
      if current <> [[|text s.item_id;int s.evidence;int s.revision;nullable int s.run_id|]]
      then Error Stale else
      let* () = insert_assessment db fields in
      write db "INSERT INTO receipts VALUES(?,?,?,?,last_insert_rowid(),?)"
        (key @ [text assignment_id;int at])
  | _ -> Error Storage

let suggest b ~authorized ~valid_edit ~at ~assignment_id ~submission_id a =
  if not authorized then Error Forbidden else
  if at < 0 || not (valid assignment_id && valid submission_id) ||
     not (Option.fold ~none:true ~some:valid_edit a.suggestion) then Error Invalid else
  let* fields = assessment_fields b a in
  let db = b.store.db in
  Sqlite3.busy_timeout db 3000;
  Fun.protect ~finally:(fun () -> Sqlite3.busy_timeout db 0) (fun () ->
    let+ () = transaction db (fun () -> submit b ~at ~assignment_id ~submission_id a fields) in
    {submission_id;assignment_id;disposition=a.disposition})

let triage b =
  let* data = rows b.store.db {|
    SELECT i.id,i.evidence,r.assessed_at,s.revision,s.run_id,s.judge,s.policy,
           s.disposition,s.reason,s.suggestion
    FROM receipts r JOIN assessments s ON r.assessment=s.id
    JOIN current_items i ON i.id=s.item
    WHERE r.name=? AND r.version=?
      AND s.run_id IS (SELECT max(id) FROM runs WHERE item=s.item)
      AND s.revision=coalesce((SELECT max(revision) FROM reviews WHERE item=s.item),0)
    ORDER BY r.assessed_at DESC,s.id DESC|} (scope b) in
  traverse (function
    | [|Sqlite3.Data.TEXT id; INT generation; INT time; rev; run; judge; policy; d; why; edit|] ->
        let* evidence = number generation in
        let* at = number time in
        let+ assessment = read_assessment b.bindings.answer id evidence
          [|rev;run;judge;policy;d;why;edit|] in
        assessment,at
    | _ -> Error Storage) data
