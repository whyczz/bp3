open Bp3.Taste
open Store

let ok = Result.get_ok
let draft : Descriptor.t = {
  name = "dewey.category"; version = 1; purpose = "classify work";
  event = "registered"; projection = "work"; review = "label";
  input = Shape Text; context = Shape (Optional Text); proposal = Shape Text;
  answer = Shape Text; vocabulary = { version = 1; labels = ["book"; "film"] };
  exclusions = []
}

let with_profile path profile f =
  let t = ok (open_profile ~path ~host:"dewey" ~profile) in
  Fun.protect ~finally:(fun () -> close t) (fun () -> f t)

let load t = ok (definition t ~name:draft.name ~version:1)

let sqlite path f =
  let db = Sqlite3.db_open path in
  Fun.protect ~finally:(fun () -> assert (Sqlite3.db_close db)) (fun () -> f db)

let sql db stmt = Sqlite3.Rc.check (Sqlite3.exec db stmt)
let scalar db stmt =
  let s = Sqlite3.prepare db stmt in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.finalize s)) (fun () ->
    assert (Sqlite3.step s = ROW); Sqlite3.column_text s 0)

let refused path err =
  assert (open_profile ~path ~host:"dewey" ~profile:"A" = Error err)

let profiles a b =
  with_profile a "A" (fun t ->
    ok (define t draft); ok (define t draft);
    assert (define t { draft with purpose = "changed" } = Error Conflict));
  with_profile b "B" (fun t -> assert (load t = None));
  with_profile a "A" (fun t -> assert (load t = Some draft));
  refused b Wrong_profile;
  assert (open_profile ~path:a ~host:"other" ~profile:"A" = Error Wrong_profile);
  sqlite a (fun db ->
    sql db "BEGIN IMMEDIATE";
    refused a Busy;
    sql db "ROLLBACK; PRAGMA user_version=999");
  refused a Unsupported_schema

let foreign path =
  sqlite path (fun db ->
    sql db "CREATE TABLE host(x); INSERT INTO host VALUES(42)");
  let bytes () = In_channel.with_open_bin path In_channel.input_all in
  let before = bytes () in
  refused path Foreign_store;
  assert (bytes () = before);
  sqlite path (fun db ->
    assert (scalar db "PRAGMA journal_mode" = "delete");
    assert (scalar db "SELECT name FROM sqlite_schema" = "host");
    assert (scalar db "SELECT x FROM host" = "42"))

(* Last-writer close normally checkpoints. Crash after commit instead. *)
let foreign_wal path =
  let pid = Unix.fork () in
  if pid = 0 then (
    let db = Sqlite3.db_open path in
    sql db "PRAGMA journal_mode=WAL; CREATE TABLE host(x); INSERT INTO host VALUES(42)";
    Unix._exit 0);
  assert (snd (Unix.waitpid [] pid) = Unix.WEXITED 0);
  let bytes p = In_channel.with_open_bin p In_channel.input_all in
  let snapshot () = bytes path, bytes (path ^ "-wal") in
  let before = snapshot () in
  assert (snd before <> "");
  refused path Foreign_store;
  assert (snapshot () = before);
  sqlite path (fun db ->
    assert (scalar db "PRAGMA journal_mode" = "wal");
    assert (scalar db "SELECT x FROM host" = "42"))

let migration path =
  sqlite path (fun db ->
    sql db "PRAGMA application_id=0x54535445; PRAGMA user_version=1;
            CREATE TABLE taste_profile(host,profile);
            INSERT INTO taste_profile VALUES('dewey','A');
            CREATE TABLE definitions(old); INSERT INTO definitions VALUES(99)");
  refused path Storage;
  sqlite path (fun db ->
    assert (scalar db "PRAGMA user_version" = "1");
    assert (scalar db "SELECT old FROM definitions" = "99");
    sql db "DROP TABLE definitions");
  with_profile path "A" (fun t -> ok (define t draft));
  with_profile path "A" (fun t -> assert (load t = Some draft))

let bindings : (string,string option,string,string) Preview.bindings = {
  events = [draft.event]; projection = draft.projection; review = draft.review;
  input = Text; context = Optional Text; proposal = Text; answer = Text;
  vocabulary = draft.vocabulary
}

let source = { event = "commit-1"; family = "work"; source_version = 1; position = 1 }
let item = { key = "whole"; input = "same"; context = None }
let only = function [x] -> x | _ -> failwith "expected one example"
let work t = ok (bind t draft bindings)

let evidence path =
  let at = with_profile path "A" in
  let advice displayed = { displayed; judge = "fixture-v1"; policy = "triage-v1";
    disposition = Flagged; reason = "uncertain"; suggestion = Some "book" } in
  at (fun t ->
    ok (define t draft);
    assert (bind t draft { bindings with context = Text } = Error Invalid);
    let b = work t in
    assert (record b source [item] = Ok Created);
    let x = only (ok (examples b)) in
    assert (x.stamp.run_id = None && x.runs = [] && x.answer = None);
    ok (assess b (advice x.stamp)));
  at (fun t ->
    let b = work t in
    let x = only (ok (examples b)) in
    assert (x.item = item && x.source = source && x.assessments = [advice x.stamp]);
    assert (x.runs = [] && x.answer = None);
    ok (replay_expected b x.stamp ~predictor:"rule" Abstain);
    assert (assess b (advice x.stamp) = Error Stale);
    let y = only (ok (examples b)) in
    assert ((only y.runs).prediction = Abstain);
    ok (replay_expected b y.stamp ~predictor:"lookup" (Proposed "film")));
  at (fun t ->
    let x = only (ok (examples (work t))) in
    assert (List.map (fun r -> r.prediction) x.runs = [Abstain; Proposed "film"]);
    assert (x.answer = None && List.length x.assessments = 1))

let spans path =
  let input = Descriptor.Record ("message", Field ("text", Text, End)) in
  let d = {draft with name = "cap.topics"; input = Shape input;
                      context = Shape (Optional (Optional Text))} in
  let compiled = {bindings with input; context = Optional (Optional Text)} in
  let t = ok (open_profile ~path ~host:"cap" ~profile:"fixture") in
  Fun.protect ~finally:(fun () -> close t) (fun () ->
    ok (define t d);
    let b = ok (bind t d compiled) in
    let span key = { key; input = "same", (); context = Some None } in
    let a = span "0:4" and c = span "4:8" in
    assert (record b source [a;a] = Error Conflict);
    assert (examples b = Ok []);
    assert (record b source [a;c] = Ok Created);
    match ok (examples b) with
    | [x;y] -> assert (x.item = a && y.item = c && x.stamp.item_id <> y.stamp.item_id)
    | _ -> failwith "lost a span")

let () =
  let dir = Filename.temp_dir "taste" "" |> Unix.realpath in
  let file = Filename.concat dir in
  Fun.protect ~finally:(fun () ->
    Sys.readdir dir |> Array.iter (fun p -> Unix.unlink (file p)); Unix.rmdir dir)
    (fun () ->
      profiles (file "A") (file "B");
      foreign (file "host");
      foreign_wal (file "other");
      migration (file "prior");
      evidence (file "works");
      spans (file "memo"))
