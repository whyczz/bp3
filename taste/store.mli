(** One dedicated SQLite file per resolved host profile. Never pass a
    business database. Use one handle per writer and close it after use. *)
type t
type error =
  | Wrong_profile | Foreign_store | Unsupported_schema | Busy
  | Conflict | Invalid | Storage | Stale

(** An absolute path and stable, nonempty identities are required. Only
    new or zero-byte files are initialized. Migration is transactional. *)
val open_profile : path:string -> host:string -> profile:string -> (t, error) result
val close : t -> unit

(** Immutable per (qualified name, version). Definition is not activation. *)
val define : t -> Descriptor.t -> (unit, error) result
val definition : t -> name:string -> version:int -> (Descriptor.t option, error) result

type ('i, 'c, 'p, 'a) bound
type ('i, 'c) item = { key : string; input : 'i; context : 'c }
type source = { event : string; family : string; source_version : int; position : int }
type recorded = Created | Identical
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

(** Bind the exact stored version to its compiled witnesses. Host validates
    domain values, including vocabulary membership and projection keys. *)
val bind : t -> Descriptor.t -> ('i, 'c, 'p, 'a) Preview.bindings ->
  (('i, 'c, 'p, 'a) bound, error) result

(** One committed event, zero or more ordered items. A key identifies an
    occurrence (e.g. stable source span), never just the text or row number. *)
val record : ('i, 'c, 'p, 'a) bound -> source -> ('i, 'c) item list ->
  (recorded, error) result
val examples : ('i, 'c, 'p, 'a) bound ->
  (('i, 'c, 'p, 'a) example list, error) result

(** The host obtains a live prediction outside the transaction. Only an
    exact current stamp accepts a new run or advisory assessment. *)
val replay_expected : ('i, 'c, 'p, 'a) bound -> stamp -> predictor:string ->
  'p prediction -> (unit, error) result
val assess : ('i, 'c, 'p, 'a) bound -> 'a assessment -> (unit, error) result
