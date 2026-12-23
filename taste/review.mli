(** Synchronous review of immutable observations. The host owns the queue,
    editor, inference, atomic writes and any permission storage. *)
open Evals

type ('p, 'a) selection = { observation : ('p, 'a) observation; grant : grant option }
type preview = { prompt : string; preferred : string; rejected : string option }
type 'a decision = Save of 'a * (format * preview) option | Withdraw
(** [Save (answer, None)] clears prior permission. [Withdraw] preserves the answer. *)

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
(** Freeze a unique ordered queue at First (pending unless requested otherwise).
    Skip deleted IDs on moves and Advance; return [Ok None] at a bound and
    [Error Missing] for a vanished Reload. Never hold a transaction across input.

    Save must atomically compare the displayed stamp, validate the answer and
    exact preview (including context/encoding), and commit the next revision
    with only the requested permission. Reject ambiguous targets, expired
    evidence and exhausted IDs without mutation. Replay checks the stamp before
    inference and atomically again before appending a fresh run. Preserve case,
    answer and revision; clear permission. Neither operation delivers anything. *)

val respond : host:('p, 'a) host -> 'a request -> ('p, 'a) response
(** Perform exactly one callback for an outstanding request. *)

type key = Char of char | Enter | Esc | Backspace
type ('a, 'd) edit = Continue of 'd | Submit of 'a | Cancel | Invalid of string

type ('p, 'a, 'd) editor = {
  accept : 'p -> ('a, string) result;
  start : ('p, 'a) observation -> 'd;
  edit_key : 'd -> key -> ('a, 'd) edit;
  preview : ('p, 'a) observation -> 'a -> format -> (preview, string) result;
}
(** Pure conversions. Return an explanation instead of a preview unless the
    answer has a unique model target. Supply the exact prompt and target bytes,
    plus a distinct rejected prediction only for Dpo. Supply current conversion
    rules to [step] on confirmation; changed evidence causes a stale reload. *)

type ('a, 'd) screen = Browse | Edit of 'd | Grant of 'a | Confirm of 'a decision
type ('p, 'a, 'd) phase =
  | Start
  | Ready of ('p, 'a) selection * ('a, 'd) screen
  | Waiting of 'a request * ('p, 'a) selection option
  | Finished
  | Failed of error

type summary = { grades : int; withdrawals : int; replays : int; skips : int }
type ('p, 'a, 'd) state = private {
  phase : ('p, 'a, 'd) phase;
  summary : summary;
  help : bool;
  warning : string option;
}

type ('p, 'a) event = Begin | Key of key | Reply of ('p, 'a) response | Eof
val initial : ('p, 'a, 'd) state
val step : editor:('p, 'a, 'd) editor -> ('p, 'a, 'd) state -> ('p, 'a) event ->
  ('p, 'a, 'd) state
(** Pure. Begin loads First. In Browse, j/k move, s skips and advances, r
    requests replay. All staging is local: a accepts, e edits, w proposes
    withdrawal of a current grant. Edit owns every key except Esc. Submit
    opens Grant: Enter/g grade only, s Sft, d Dpo. Only y in Confirm requests
    a save; Enter/n cancel. Outside Edit, q quits, ? toggles modal help.
    Esc closes help or discards the draft. EOF stops. Ignore keys in Waiting;
    feed exactly one matching reply before reading more input. Only successful
    replies count writes. A stale write reloads, never retries. *)

type ('p, 'a, 'd) view = {
  evidence : ('p, 'a) observation -> string;
  answer : 'a -> string;
  draft : 'd -> string;
}
(** Pure labels: show the source and prediction in [evidence], and include
    the host's native choices and keys in [draft]. No terminal formatting. *)

val render : columns:int -> view:('p, 'a, 'd) view -> ('p, 'a, 'd) state -> string
(** Plain text for the private display only. Delimit each host value as an
    escaped OCaml string literal, so even embedded labels and separators
    cannot change field boundaries. Stack below 80 columns and wrap without
    dropping evidence. Nonpositive widths mean one column. Empty outside Ready. *)

type io = {
  columns : unit -> int;
  display : string -> (unit, error) result;
  read_key : unit -> (key option, error) result;
}

type terminal = {
  with_terminal : 'a. (io -> 'a) -> ('a, error) result;
}
(** Acquire once before loading. Refuse non-terminal stdin or stderr with
    [Error Not_interactive]. Otherwise call the continuation once, returning
    its result in [Ok]. Bracket each acquisition separately, restoring modes
    and handlers even on partial setup, exceptions and handled interrupts.
    Read stdin ([Ok None] for EOF), size and display on stderr, never stdout. *)

val run : host:('p, 'a) host -> editor:('p, 'a, 'd) editor ->
  view:('p, 'a, 'd) view -> terminal:terminal -> (summary, error * summary) result
(** Dispatch one request at a time. Only Ready displays and reads input.
    Failures retain acknowledged counts, not evidence. Exceptions propagate
    through the terminal scope. Only the host may publish a summary. *)
