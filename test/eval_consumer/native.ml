open Bp3.Taste

let fail (status,code) =
  Printf.printf {|{"ok":false,"error":"%s"}%s|} code "\n";
  exit status

let request ~authorized =
  if not authorized then fail (Agent.failure Forbidden);
  let bytes = Bytes.create (Agent.limit + 1) in
  let rec read start =
    match input stdin bytes start (Bytes.length bytes - start) with
    | 0 -> Bytes.sub_string bytes 0 start
    | n -> read (start+n) in
  match Agent.request ~authorized (List Text) ~valid:Memo.valid (read 0) with
  | Error e -> fail (Agent.failure e)
  | Ok request -> request

let at f = Memo.with_store ~file:"native.sqlite" f

let suggest b (r:_ Agent.request) =
  match Store.suggest b ~authorized:true ~valid_edit:Memo.valid ~at:42
    ~assignment_id:r.assignment_id ~submission_id:r.submission_id r.advice with
  | Error Stale -> fail (1,"E_STALE_REVIEW")
  | Error Conflict -> fail (2,"E_SUBMISSION_CONFLICT")
  | Error Forbidden -> fail (Agent.failure Forbidden)
  | Error Invalid -> fail (Agent.failure Invalid_suggestion)
  | Error _ -> fail (Agent.failure Grader_unavailable)
  | Ok receipt ->
      let disposition = match receipt.disposition with
        | Routine -> "routine" | Flagged -> "flagged"
        | Cannot_judge -> "cannot_judge" | Uncertain -> "uncertain" in
      print_endline (Yojson.Safe.to_string (`Assoc ["ok",`Bool true;
        "data",`Assoc ["receipt",`String receipt.submission_id;
                       "disposition",`String disposition]]))

let read () = match input_char stdin with
  | '\r' | '\n' -> Some Review.Enter
  | '\027' -> Some Esc
  | '\008' | '\127' -> Some Backspace
  | '\004' | exception End_of_file -> None
  | ch -> Some (Char ch)

let review () =
  let session () = Memo.with_bound ~file:"native.sqlite" (fun b ->
    let ( let* ) = Result.bind in
    let* inbox = Memo.inbox b in
    Attention.run inbox ~load:(Memo.load b) ~save:(Memo.save b)
      ~display:(fun s -> print_endline s;flush stdout) ~read ~columns:40) in
  match Attention.terminal session with
  | Error Not_interactive -> fail (2,"E_NOT_INTERACTIVE")
  | Ok (Error Stale) -> fail (1,"E_STALE_REVIEW")
  | Ok (Ok ()) -> ()
  | Ok (Error Invalid) -> fail (2,"E_INVALID_SUGGESTION")
  | Ok (Error _) | Error _ -> fail (1,"E_REVIEW_UNAVAILABLE")
  | exception Sys.Break -> exit 130

let interrupt () =
  let before = Unix.tcgetattr Unix.stdin in
  let raise_signal () =
    let mode = Unix.tcgetattr Unix.stdin in
    assert (not (mode.c_echo || mode.c_icanon));
    Unix.kill (Unix.getpid ()) Sys.sigint in
  (match Attention.terminal raise_signal with
   | exception Sys.Break -> ()
   | _ -> failwith "expected interrupt");
  assert (before = Unix.tcgetattr Unix.stdin);
  print_endline "review: interrupted tty restored"

let () =
  match Array.to_list Sys.argv with
  | [_;"rehearse"] -> Memo.rehearse ()
  | [_;"interrupt"] -> interrupt ()
  | [_;"taste";"review";"topics"] -> review ()
  | [_;"fixture"] -> at (fun b ->
      Memo.ok (Store.activate b ~authorized:true ~at:1);
      assert (Store.record b Memo.source [{key="0:5";input="squat";context="M"}] = Ok Created))
  | [_;"taste";"next";"topics";"--format";"json"] ->
      at (fun b -> print_endline (Memo.next_json b))
  | [_;"taste";"suggest";"topics";"--json";"-"] ->
      let r = request ~authorized:true in
      at (fun b -> suggest b r)
  | _ -> exit 2
