(** One dedicated SQLite file per resolved host profile. Never pass a
    business database. Use one handle per writer and close it after use. *)
type t
type error = Sql.error =
  | Wrong_profile | Foreign_store | Unsupported_schema | Busy
  | Conflict | Invalid | Storage | Stale | Deleted | Forbidden

(** An absolute path and stable, nonempty identities are required. Only
    new or zero-byte files are initialized. Migration is transactional. *)
val open_profile : path:string -> host:string -> profile:string -> (t, error) result
val close : t -> unit

(** Immutable per (qualified name, version). Definition is not activation. *)
val define : t -> Descriptor.t -> (unit, error) result
val definition : t -> name:string -> version:int -> (Descriptor.t option, error) result

type ('i, 'c, 'p, 'a) bound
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

(** Bind the exact stored version to its compiled witnesses. Host validates
    domain values, including vocabulary membership and projection keys. *)
val bind : t -> Descriptor.t -> ('i, 'c, 'p, 'a) Preview.bindings ->
  (('i, 'c, 'p, 'a) bound, error) result

(** Handle to this profile's local topic experiments, not permission. *)
type local = Sql.local
val local : (string, 'c, string list, string list) bound -> local

(** Bind to the first position covered by the new policy. The host
    supplies durable, monotonically advancing boundaries and current
    authority. A pause excludes recovery until explicitly resumed. *)
val activate : ('i, 'c, 'p, 'a) bound -> at:int -> authorized:bool -> (unit, error) result
val pause : ('i, 'c, 'p, 'a) bound -> at:int -> (unit, error) result
val capturing : ('i, 'c, 'p, 'a) bound -> (bool, error) result

(** Remove all versions of this Taste's family and suppress recovery.
    Supply opaque family and event identifiers, never evidence text. *)
val delete_family : ('i, 'c, 'p, 'a) bound -> family:string -> (unit, error) result

(** One committed event, zero or more ordered items. A key identifies an
    occurrence (e.g. stable source span), never just the text or row number.
    Pass None for an unprovable position; do not substitute today's context
    for a missing original snapshot. An uncertain position writes nothing.
    Optional initial host boundary revision defaults to 1. *)
val record : ?boundary:int -> ('i, 'c, 'p, 'a) bound -> source -> ('i, 'c) item list ->
  (recorded, error) result
val examples : ('i, 'c, 'p, 'a) bound ->
  (('i, 'c, 'p, 'a) example list, error) result

(** The host obtains a live prediction outside the transaction. Only an
    exact current stamp accepts a new run or advisory assessment. *)
val replay_expected : ('i, 'c, 'p, 'a) bound -> stamp -> predictor:string ->
  'p prediction -> (unit, error) result
val assess : ('i, 'c, 'p, 'a) bound -> 'a assessment -> (unit, error) result

(** Validate outside the write lock. Supply the host's current answer rule
    and pure encoder of the exact approved prompt and targets. Export
    requires a proposal; Dpo also requires a distinct rejected target.
    Withdraw keeps the answer and, like Save, advances the review revision
    once. Only the resulting stamp may carry the requested permission. *)
val save_expected : ('i, 'c, 'p, 'a) bound -> stamp ->
  valid_answer:('a -> bool) ->
  preview:(('i, 'c) item -> 'p run option -> 'a -> purpose -> Review.preview option) ->
  'a decision -> (stamp, error) result

(** The host validates coverage and supplies stable keys (e.g. source
    spans). Read the projection revision and ordered examples together.
    For a nonempty replacement, compare both the displayed item stamp and
    the host's boundary revision, then advance the latter once. Only exact
    current siblings in this source event and Taste version are reused. *)
val projection : ('i, 'c, 'p, 'a) bound -> event:string ->
  (int * ('i, 'c, 'p, 'a) example list, error) result
val replace_expected : ?also:stamp -> ('i, 'c, 'p, 'a) bound -> event:string -> boundary:int ->
  stamp -> ('i, 'c) item list -> (int, error) result

type ('i,'c,'p) work = {
  assignment_id : string;
  taste_version : int;
  displayed : stamp;
  evidence_item : ('i,'c) item;
  prediction_run : 'p run option;
}

(** Oldest unassessed capture or new run, in creation order. Nonexclusive
    snapshot: no lease and no owner answer. Recheck permission on every read.
    Owner review supersedes work; only a fresh run reopens a reviewed item. *)
val next : ('i,'c,'p,'a) bound -> authorized:bool ->
  (('i,'c,'p) work option, error) result

type receipt = { submission_id : string; assignment_id : string; disposition : disposition }

(** At most one assessment per open assignment. Supply current authority,
    the host's edit rule and local assessment time in seconds. A retry
    may arrive later; time is not part of the submitted content. *)
val suggest : ('i,'c,'p,'a) bound -> authorized:bool -> valid_edit:('a -> bool) ->
  at:int -> assignment_id:string -> submission_id:string -> 'a assessment ->
  (receipt, error) result

(** Current receipt-backed assessments and their local observation times.
    Superseded stamps and deleted items never enter this projection. *)
val triage : ('i,'c,'p,'a) bound -> (('a assessment * int) list,error) result
