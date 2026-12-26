(* The SQLite boundary never returns engine messages or parameter values. *)
open Sqlite3
open Result

type error =
  | Wrong_profile | Foreign_store | Unsupported_schema | Busy
  | Conflict | Invalid | Storage | Stale | Deleted | Forbidden

let ( let* ) = Result.bind
let ( let+ ) x f = Result.map f x
let valid s = String.trim s <> "" && String.is_valid_utf_8 s && not (String.contains s '\000')
let text s = Data.TEXT s
let int n = Data.INT (Int64.of_int n)

let check = function
  | Rc.OK | DONE -> Ok ()
  | BUSY | LOCKED -> Error Busy
  | NOTADB -> Error Foreign_store
  | CONSTRAINT -> Error Conflict
  | _ -> Error Storage

let protect db f =
  try f () with
  | Sqlite3.Error _ | SqliteError _ | InternalError _ ->
      let* () = check (errcode db) in Error Storage

let exec db sql = protect db (fun () -> check (exec db sql))

let rows db sql params =
  protect db (fun () ->
    let stmt = prepare db sql in
    Fun.protect ~finally:(fun () -> ignore (finalize stmt)) (fun () ->
      let* () = check (bind_values stmt params) in
      let rc, rows = Sqlite3.fold stmt ~init:[] ~f:(fun acc row -> row :: acc) in
      let+ () = check rc in List.rev rows))

let write db sql params =
  let* result = rows db sql params in
  if result = [] then Ok () else Error Storage

type local = { db : db; name : string; version : int; labels : string list }

let transaction_with ~error ?(read_only=false) db f =
  let run sql = Result.map_error error (exec db sql) in
  let* () = run (if read_only then "BEGIN" else "BEGIN IMMEDIATE") in
  let finish = function
    | Error e -> ignore (exec db "ROLLBACK"); Error e
    | Ok _ as result -> result
  in
  match f () with
  | Ok value -> finish (let+ () = run "COMMIT" in value)
  | Error _ as e -> finish e
  | exception exn -> ignore (exec db "ROLLBACK"); raise exn

let transaction ?read_only db f = transaction_with ~error:Fun.id ?read_only db f

let traverse f xs =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | x :: tail -> let* y = f x in loop (y :: acc) tail
  in loop [] xs
