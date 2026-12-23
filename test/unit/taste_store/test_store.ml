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
  let exe = Sys.executable_name in
  let pid = Unix.create_process exe [|exe; "crash-writer"; path|]
    Unix.stdin Unix.stdout Unix.stderr in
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

let source = { event = "commit-1"; family = "work"; source_version = 1; position = Some 1 }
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
    ok (activate b ~at:1 ~authorized:true);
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
    ok (activate b ~at:1 ~authorized:true);
    let span key = { key; input = "same", (); context = Some None } in
    let a = span "0:4" and c = span "4:8" in
    assert (record b source [a;a] = Error Conflict);
    assert (examples b = Ok []);
    assert (record b source [a;c] = Ok Created);
    match ok (examples b) with
    | [x;y] -> assert (x.item = a && y.item = c && x.stamp.item_id <> y.stamp.item_id)
    | _ -> failwith "lost a span")

let recovery path order =
  let at f = with_profile path "A" (fun t -> ok (define t draft); f (work t)) in
  let commit n =
    let key = string_of_int n in
    { source with event = "e" ^ key; family = "f" ^ key; position = Some n } in
  let retry b n = record b (commit n) [item] in
  at (fun b ->
    assert (capturing b = Ok false);
    assert (activate b ~at:1 ~authorized:false = Error Invalid);
    assert (retry b 1 = Ok Excluded);
    ok (activate b ~at:2 ~authorized:true);
    (* Host committed 2 but the process stopped before projection. *)
    ok (pause b ~at:3));
  at (fun b ->
    assert (retry b 2 = Ok Excluded && retry b 3 = Ok Excluded);
    ok (activate b ~at:4 ~authorized:true);
    assert (pause b ~at:3 = Error Conflict);
    assert (record b {source with position=None} [item] = Ok (Gap Indeterminate_position));
    assert (examples b = Ok []);
    List.iter (fun n ->
      match n,retry b n with
      | (1|3),Ok Excluded | (2|4),Ok (Created|Identical) -> ()
      | _ -> failwith "unexpected recovered event") order;
    let snapshot = ok (examples b) in
    assert (List.map (fun x -> x.source) snapshot = [commit 2; commit 4]);
    assert (record b (commit 2) [{item with context=Some "later"}] = Error Conflict);
    assert (record b {(commit 2) with position = Some 3} [item] = Error Conflict);
    assert (examples b = Ok snapshot);
    let x = List.hd snapshot in
    ok (replay_expected b x.stamp ~predictor:"fixture" (Proposed "book"));
    ok (delete_family b ~family:"f2"));
  at (fun b ->
    assert (retry b 2 = Error Deleted);
    assert (record b {(commit 2) with family="other"} [item] = Error Deleted);
    assert (record b {(commit 2) with event="other"} [item] = Error Deleted);
    assert (retry b 1 = Ok Excluded && retry b 3 = Ok Excluded);
    assert (retry b 4 = Ok Identical);
    assert ((only (ok (examples b))).source = commit 4));
  sqlite path (fun db -> assert (scalar db "SELECT count(*) FROM runs" = "0"))

let preview item run answer purpose =
  let rejected = match purpose,run with
    | Export Dpo,Some {prediction=Proposed p; _} -> Some p
    | _ -> None in
  Some { Review.prompt = item.input; preferred = answer; rejected }

let valid_answer answer = List.mem answer draft.vocabulary.labels
let save b stamp = save_expected b stamp ~valid_answer ~preview
let permission purpose run =
  { purpose; preview = Option.get (preview item run "book" purpose) }

let review path =
  let at f = with_profile path "A" (fun t -> ok (define t draft); f (work t)) in
  let read b = only (ok (examples b)) in
  let local = permission Local_training None in
  let decision = Save ("book", Some local) in
  let first = at (fun a ->
    ok (activate a ~at:1 ~authorized:true);
    assert (record a source [item] = Ok Created);
    let s = (read a).stamp in
    assert (save a s (Save ("bad",None)) = Error Invalid);
    assert (save a s (Save ("book",Some (permission (Export Sft) None))) = Error Invalid);
    assert (save a {s with evidence=2} decision = Error Stale);
    at (fun b ->
      (* B commits during A's conversion. A must compare again under lock. *)
      let interleave i r answer purpose =
        let won = ok (save b s decision) in
        assert (won.revision = 1);
        preview i r answer purpose in
      assert (save_expected a s ~valid_answer ~preview:interleave decision = Error Stale));
    let x = read a in
    assert (x.stamp.revision = 1 && x.runs = [] && x.answer = Some "book");
    assert (x.grant = Some {name=draft.name; version=1; approved=x.stamp; permission=local});
    x.stamp) in
  at (fun b ->
    assert ((read b).stamp = first);
    assert (save b first Withdraw = Ok {first with revision=2}));
  at (fun b ->
    let x = read b in
    assert (x.stamp.revision = 2 && x.grant = None && x.answer = Some "book" && x.runs = []);
    assert (save b first decision = Error Stale);
    assert (read b = x);
    let s = ok (save b x.stamp (Save ("film",None))) in
    assert ((read b).grant = None);
    ok (replay_expected b s ~predictor:"rule" (Proposed "film"));
    assert (save b s decision = Error Stale);
    let y = read b in
    let run = only y.runs in
    let dpo = permission (Export Dpo) (Some run) in
    let changed = {dpo with preview={dpo.preview with prompt="later"}} in
    assert (save b y.stamp (Save ("book",Some changed)) = Error Invalid);
    assert (read b = y);
    let stamp = ok (save b y.stamp (Save ("book",Some dpo))) in
    assert (stamp.run_id = Some run.id);
    assert ((read b).grant = Some {name=draft.name; version=1; approved=stamp; permission=dpo}));
  at (fun b ->
    let x = read b in
    assert (Option.is_some x.grant);
    ok (replay_expected b x.stamp ~predictor:"new" Abstain);
    let y = read b in
    assert (y.grant = None && y.answer = Some "book" && y.stamp.revision=x.stamp.revision);
    assert (save b x.stamp Withdraw = Error Stale);
    ok (delete_family b ~family:source.family);
    assert (save b y.stamp decision = Error Stale));
  sqlite path (fun db -> assert (scalar db "SELECT count(*) FROM reviews" = "0"))

let split path =
  let at f = with_profile path "A" (fun t ->
    ok (define t draft); f (work t)) in
  let event = source.event in
  let a = {item with key="0:4"} and b = {key="4:12";input="samebook";context=None} in
  let left = {item with key="4:8"} and right = {key="8:12";input="book";context=None} in
  let split = [a;left;right] in
  let read t = ok (projection t ~event) in
  let approve t x =
    let preview = Option.get (preview x.item None "book" Local_training) in
    ok (save t x.stamp (Save ("book",Some {purpose=Local_training;preview}))) in
  let a_stamp,b_stamp = at (fun t ->
    ok (activate t ~at:1 ~authorized:true);
    assert (record ~boundary:7 t source [a;b] = Ok Created);
    let _,first = read t in
    let a_stamp = approve t (List.hd first) in
    let b_stamp = approve t (List.nth first 1) in
    at (fun other ->
      let boundary,displayed = read other in
      assert (boundary = 7 && (List.hd displayed).stamp = a_stamp);
      assert (replace_expected t ~event ~boundary (List.hd first).stamp split = Error Stale);
      assert (replace_expected t ~event ~boundary b_stamp [a;left;left] = Error Conflict);
      assert (replace_expected t ~event ~boundary b_stamp split = Ok 8);
      (* Losing editor's A did not change. Its boundary did. *)
      assert (replace_expected other ~event ~boundary a_stamp [a;b] = Error Stale));
    a_stamp,b_stamp) in
  at (fun t ->
    assert (record ~boundary:7 t source [a;b] = Ok Identical);
    let rev,xs = read t in
    assert (rev = 8 && List.map (fun x -> x.item) xs = split && examples t = Ok xs);
    assert (List.for_all (fun x -> x.source = source) xs);
    let x = List.hd xs in
    assert (x.stamp = a_stamp && x.answer = Some "book" && Option.is_some x.grant);
    List.iter (fun y ->
      assert (y.stamp.revision = 0 && y.answer = None && y.grant = None && y.runs = []))
      (List.tl xs);
    assert (save t b_stamp Withdraw = Error Stale);
    assert (replay_expected t b_stamp ~predictor:"rule" Abstain = Error Stale);
    let changed = {a with context=Some "different"} in
    assert (replace_expected t ~event ~boundary:rev a_stamp [changed;left;right] = Ok 9);
    let r,ys = read t in
    let fresh = List.hd ys in
    assert (r = 9 && fresh.item = changed && fresh.stamp.item_id <> a_stamp.item_id);
    assert (fresh.answer = None && fresh.grant = None && fresh.source = source);
    assert (List.tl xs = List.tl ys && save t a_stamp Withdraw = Error Stale);
    (* First live run invalidates a grant made with no displayed run. *)
    let s = approve t fresh in
    assert (s.run_id = None && Option.is_some (List.hd (snd (read t))).grant);
    ok (replay_expected t s ~predictor:"rule" (Proposed "film"));
    let replayed = List.hd (snd (read t)) in
    assert (replayed.grant = None && replayed.answer = Some "book");
    assert (save t s Withdraw = Error Stale);
    ok (delete_family t ~family:source.family);
    assert (examples t = Ok []));
  sqlite path (fun db ->
    assert (scalar db "SELECT count(*) FROM members" = "0");
    assert (scalar db "SELECT count(*) FROM items" = "0"))

let () =
  if Array.length Sys.argv = 3 && Sys.argv.(1) = "crash-writer" then (
    let db = Sqlite3.db_open Sys.argv.(2) in
    sql db "PRAGMA journal_mode=WAL; CREATE TABLE host(x); INSERT INTO host VALUES(42)";
    Unix._exit 0);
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
      review (file "reviews");
      split (file "siblings");
      spans (file "memo");
      recovery (file "forward") [1;2;3;4;2;4];
      recovery (file "reverse") [4;4;3;2;2;1])
