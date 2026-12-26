(** A record's value is an ordered product ending in [()]. Its name,
    field names and order all participate in compatibility. *)
type _ shape =
  | Text : string shape
  | List : 'a shape -> 'a list shape
  | Optional : 'a shape -> 'a option shape
  | Record : string * 'a fields -> 'a shape
and _ fields =
  | End : unit fields
  | Field : string * 'a shape * 'b fields -> ('a * 'b) fields

type packed = Shape : 'a shape -> packed
type vocabulary = { version : int; labels : string list }
type 'a witness = { shape : 'a shape; vocabulary : vocabulary }
type (_, _) equality = Refl : ('a, 'a) equality

type t = {
  name : string;
  version : int;
  purpose : string;
  event : string;
  projection : string;
  review : string;
  input : packed;
  context : packed;
  proposal : packed;
  answer : packed;
  vocabulary : vocabulary;
  exclusions : string list;
}

type error = Invalid_descriptor of string list

(** A proof requires the complete shape and the same versioned vocabulary.
    The host, not this proof, defines membership and scoring. *)
val equal : 'a witness -> 'b witness -> ('a, 'b) equality option

(** Format 1. Both directions check the definition. Wire limits: 64 KiB,
    32 nested objects/arrays, 64 fields per object, 256 items per list. *)
val decode : string -> (t, error) result
val encode : t -> (string, error) result
