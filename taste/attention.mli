type entry = {
  target : Store.stamp;
  disposition : Store.disposition;
  reason : string;
  at : int;
}
type group = { focus : entry; count : int }
type digest = { attention : group list; spots : group list }
type row = { stamp : Store.stamp; original : string; proposal : string; suggestion : string; answer : string }
type card = { parent : string; boundary : int; rows : row list }
type change = Split of string | Merge_next | Relabel of string
type mode = Browse | Help | Editing of change | Confirm of change
type action = Stay of mode | Save of change | Skip | Next | Previous | Switch | Quit

(** No stored queue. Group flags by disposition and reason; sample routine
    decisions independently by stable seeded order within the age window. *)
val digest : as_of:int -> max_age:int -> limit:int -> samples:int -> seed:int ->
  ('a Store.assessment * int) list -> digest
val step : mode -> Review.key -> action
val render : columns:int -> group -> card -> mode -> string

(** Freeze the digest for this visit. The host loads the current parent,
    checks the target stamp and applies the confirmed change against the
    displayed card. Skip only removes a group for this visit. *)
val run : digest -> load:(Store.stamp -> (card,Store.error) result) ->
  save:(card -> Store.stamp -> change -> (unit,Store.error) result) ->
  display:(string -> unit) -> read:(unit -> Review.key option) ->
  columns:int -> (unit,Store.error) result

(** Refuse redirected stdin or stdout before invoking the host. Restore
    terminal mode and signal handlers on normal and exceptional returns. *)
val terminal : (unit -> 'a) -> ('a,Review.error) result
