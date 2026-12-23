(** One dedicated SQLite file per resolved host profile. Never pass a
    business database. Use one handle per writer and close it after use. *)
type t
type error =
  | Wrong_profile | Foreign_store | Unsupported_schema | Busy
  | Conflict | Invalid | Storage

(** An absolute path and stable, nonempty identities are required. Only
    new or zero-byte files are initialized. Migration is transactional. *)
val open_profile : path:string -> host:string -> profile:string -> (t, error) result
val close : t -> unit

(** Immutable per (qualified name, version). Definition is not activation. *)
val define : t -> Descriptor.t -> (unit, error) result
val definition : t -> name:string -> version:int -> (Descriptor.t option, error) result
