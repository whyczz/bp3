open Evals

type ('p, 'a) selection = { observation : ('p, 'a) observation; grant : grant option }
type preview = { prompt : string; preferred : string; rejected : string option }
type 'a decision = Save of 'a * (format * preview) option | Withdraw

type navigation =
  | First | Move_previous of case_id | Move_next of case_id
  | Advance of case_id | Reload of case_id

type 'a request =
  | Load of navigation
  | Save_expected of stamp * 'a decision
  | Replay_expected of stamp

type error = Stale | Busy | Missing | Invalid_answer | Unavailable
           | Protocol_error | Not_interactive

type ('p, 'a) response =
  | Loaded of (('p, 'a) selection option, error) result
  | Saved of (unit, error) result
  | Replayed of (unit, error) result

type ('p, 'a) host = {
  load : navigation -> (('p, 'a) selection option, error) result;
  save_expected : stamp -> 'a decision -> (unit, error) result;
  replay_expected : stamp -> (unit, error) result;
}

type key = Char of char | Enter | Esc | Backspace
type ('a, 'd) edit = Continue of 'd | Submit of 'a | Cancel | Invalid of string

type ('p, 'a, 'd) editor = {
  accept : 'p -> ('a, string) result;
  start : ('p, 'a) observation -> 'd;
  edit_key : 'd -> key -> ('a, 'd) edit;
  preview : ('p, 'a) observation -> 'a -> format -> (preview, string) result;
}

type ('a, 'd) screen = Browse | Edit of 'd | Grant of 'a | Confirm of 'a decision
type ('p, 'a, 'd) phase =
  | Start
  | Ready of ('p, 'a) selection * ('a, 'd) screen
  | Waiting of 'a request * ('p, 'a) selection option
  | Finished
  | Failed of error

type summary = { grades : int; withdrawals : int; replays : int; skips : int }
type ('p, 'a, 'd) state = {
  phase : ('p, 'a, 'd) phase;
  summary : summary;
  help : bool;
  warning : string option;
}

type ('p, 'a) event = Begin | Key of key | Reply of ('p, 'a) response | Eof

let respond ~host = function
  | Load nav -> Loaded (host.load nav)
  | Save_expected (stamp, decision) -> Saved (host.save_expected stamp decision)
  | Replay_expected stamp -> Replayed (host.replay_expected stamp)

let initial = {
  phase = Start;
  summary = { grades = 0; withdrawals = 0; replays = 0; skips = 0 };
  help = false;
  warning = None;
}

let enter state phase = { state with phase; help = false; warning = None }
let warn state message = { state with warning = Some message }
let load state nav = enter state (Waiting (Load nav, None))
let browse state item = enter state (Ready (item, Browse))
let protocol_error state = enter state (Failed Protocol_error)

let loaded state nav prior result =
  match nav, result, prior with
  | Reload id, Error Missing, _ -> load state (Advance id)
  | _, Error error, _ -> enter state (Failed error)
  | Reload id, Ok (Some item), _ when id <> item.observation.run.case_id ->
      protocol_error state
  | _, Ok (Some item), _ -> { (browse state item) with warning = state.warning }
  | (First | Advance _), Ok None, _ -> enter state Finished
  | (Move_next _ | Move_previous _), Ok None, Some item -> browse state item
  | _ -> protocol_error state

let written state item operation result =
  let id = item.observation.run.case_id in
  let count summary nav = load { state with summary } nav in
  let s = state.summary in
  match result with
  | Error Stale -> warn (load state (Reload id)) "Stale"
  | Error Missing -> load state (Advance id)
  | Error Busy -> warn (browse state item) "Busy"
  | Error Invalid_answer -> warn (browse state item) "Invalid answer"
  | Error error -> enter state (Failed error)
  | Ok () ->
      match operation with
      | `Replay -> count { s with replays = s.replays + 1 } (Reload id)
      | `Save Withdraw -> count { s with withdrawals = s.withdrawals + 1 } (Reload id)
      | `Save (Save _) -> count { s with grades = s.grades + 1 } (Advance id)

let reply state response =
  match state.phase, response with
  | Waiting (Load nav, prior), Loaded result -> loaded state nav prior result
  | Waiting (Save_expected (_, decision), Some item), Saved result ->
      written state item (`Save decision) result
  | Waiting (Replay_expected _, Some item), Replayed result ->
      written state item `Replay result
  | _ -> protocol_error state

let preview editor item answer format =
  match editor.preview item.observation answer format with
  | Error _ as error -> error
  | Ok p ->
      match format, p.rejected with
      | Sft, None -> Ok p
      | Dpo, Some rejected when rejected <> p.preferred -> Ok p
      | Sft, Some _ -> Error "Sft needs one target"
      | Dpo, _ -> Error "Dpo needs distinct alternatives"

let current_grant item =
  match item.grant with
  | Some grant when grant.stamp = stamp_of item.observation -> Some grant.format
  | _ -> None

let on_key editor state item screen key =
  let stamp = stamp_of item.observation in
  let show screen = enter state (Ready (item, screen)) in
  let request req = enter state (Waiting (req, Some item)) in
  let confirm answer permission = show (Confirm (Save (answer, permission))) in
  let save decision = request (Save_expected (stamp, decision)) in
  match screen, key with
  | _, (Char '?' | Esc) when state.help -> { state with help = false }
  | _, _ when state.help -> state
  | _, Esc -> show Browse
  | Edit draft, key ->
      (match editor.edit_key draft key with
       | Continue next -> show (Edit next)
       | Submit answer -> show (Grant answer)
       | Invalid message -> warn state message
       | Cancel -> show Browse)
  | _, Char '?' -> { state with help = true }
  | _, Char 'q' -> enter state Finished
  | Browse, Char 'j' -> request (Load (Move_next stamp.case_id))
  | Browse, Char 'k' -> request (Load (Move_previous stamp.case_id))
  | Browse, Char 's' ->
      let summary = { state.summary with skips = state.summary.skips + 1 } in
      load { state with summary } (Advance stamp.case_id)
  | Browse, Char 'r' -> request (Replay_expected stamp)
  | Browse, Char 'w' when Option.is_some (current_grant item) -> show (Confirm Withdraw)
  | Browse, Char 'e' -> show (Edit (editor.start item.observation))
  | Browse, Char 'a' ->
      (match editor.accept item.observation.run.prediction with
       | Ok answer -> show (Grant answer)
       | Error message -> warn state message)
  | Grant answer, (Enter | Char 'g') -> confirm answer None
  | Grant answer, Char ('s' | 'd' as choice) ->
      let format = if choice = 's' then Sft else Dpo in
      (match preview editor item answer format with
       | Ok evidence -> confirm answer (Some (format, evidence))
       | Error message -> warn state message)
  | Confirm _, (Enter | Char 'n') -> show Browse
  | Confirm (Save (answer, Some (format, evidence)) as decision), Char 'y' ->
      if preview editor item answer format = Ok evidence then save decision
      else warn (load state (Reload stamp.case_id)) "Stale"
  | Confirm decision, Char 'y' -> save decision
  | _ -> state

let step ~editor state = function
  | Reply response -> reply state response
  | Eof -> enter state Finished
  | Begin -> (match state.phase with Start -> load state First | _ -> protocol_error state)
  | Key key ->
      match state.phase with
      | Ready (item, screen) -> on_key editor state item screen key
      | _ -> state

type ('p, 'a, 'd) view = {
  evidence : ('p, 'a) observation -> string;
  answer : 'a -> string;
  draft : 'd -> string;
}

let format_name = function Sft -> "Sft" | Dpo -> "Dpo"

let shortcuts item = function
  | Browse ->
      ["[j/k] move  [s] skip  [r] replay"; "[a] accept  [e] edit"] @
      (match current_grant item with None -> [] | Some _ -> ["[w] withdraw"])
  | Edit _ -> ["[Esc] cancel"]
  | Grant _ -> ["[Enter/g] grade only"; "[s] Sft  [d] Dpo  [Esc] cancel"]
  | Confirm _ -> ["[y] approve  [Enter] cancel"; "[n/Esc] cancel"]

(* Host text may itself contain layout separators and field labels. *)
let quoted value = Printf.sprintf "%S" value

let staged view screen =
  let answer a = "answer: " ^ quoted (view.answer a) in
  match screen with
  | Browse -> []
  | Edit d -> ["draft: " ^ quoted (view.draft d)]
  | Grant a -> ["choose permission"; answer a]
  | Confirm Withdraw -> ["withdraw permission"]
  | Confirm (Save (a, None)) -> ["grade only (clear permission)"; answer a]
  | Confirm (Save (a, Some (format, p))) ->
      ["save + " ^ format_name format; answer a;
       "prompt: " ^ quoted p.prompt;
       "preferred: " ^ quoted p.preferred] @
      (match p.rejected with None -> [] | Some r -> ["rejected: " ^ quoted r])

let fields view state item screen =
  let controls = shortcuts item screen in
  if state.help then
    "[?/Esc] close help" :: controls @ ["[q] quit outside help";
      "Only y on confirmation saves."; "Sft: one target."; "Dpo: prefer answer over prediction."]
  else
    let o = item.observation in
    let Case_id id = o.run.case_id and Run_id run = o.run.run_id and Revision rev = o.revision in
    let status = match o.answer with None -> "pending" | Some _ -> "reviewed" in
    let title = Printf.sprintf "%S/%S  rev %d  %s" id run rev status in
    [title; quoted (view.evidence o)] @
    (match o.answer with None -> [] | Some a -> ["current answer: " ^ quoted (view.answer a)]) @
    (match current_grant item with None -> [] | Some f -> ["permission: " ^ format_name f]) @
    staged view screen @
    (match state.warning with None -> [] | Some w -> ["warning: " ^ quoted w]) @
    controls @ (match screen with Edit _ -> [] | _ -> ["[?] help  [q] quit"])

(* Never split a field just to pack it beside another one. After escaping,
   every displayed byte occupies one column. *)
let layout columns fields =
  let width = max 1 columns in
  let out = Buffer.create 256 in
  let rec wrap text start =
    let remaining = String.length text - start in
    Buffer.add_substring out text start (min width remaining);
    if remaining > width then (Buffer.add_char out '\n'; wrap text (start + width))
    else remaining
  in
  let append used text =
    if width >= 80 && used > 0 && used + 3 + String.length text <= width then (
      Buffer.add_string out " | ";
      Buffer.add_string out text;
      used + 3 + String.length text)
    else (
      if Buffer.length out > 0 then Buffer.add_char out '\n';
      wrap text 0)
  in
  ignore (List.fold_left append 0 fields);
  Buffer.contents out

let render ~columns ~view state =
  match state.phase with
  | Ready (item, screen) -> layout columns (fields view state item screen)
  | _ -> ""

type io = {
  columns : unit -> int;
  display : string -> (unit, error) result;
  read_key : unit -> (key option, error) result;
}

type terminal = {
  with_terminal : 'a. (io -> 'a) -> ('a, error) result;
}

let next_event io frame =
  let ( let* ) = Result.bind in
  let* () = io.display frame in
  let* key = io.read_key () in
  Ok (match key with None -> Eof | Some key -> Key key)

let run ~host ~editor ~view ~terminal =
  let rec loop io state =
    let advance event = loop io (step ~editor state event) in
    match state.phase with
    | Start -> advance Begin
    | Waiting (request, _) -> advance (Reply (respond ~host request))
    | Ready _ ->
        let frame = render ~columns:(io.columns ()) ~view state in
        (match next_event io frame with
         | Ok event -> advance event
         | Error error -> Error (error, state.summary))
    | Finished -> Ok state.summary
    | Failed error -> Error (error, state.summary)
  in
  match terminal.with_terminal (fun io -> loop io initial) with
  | Error error -> Error (error, initial.summary)
  | Ok result -> result
