open Descriptor

type ('i, 'c, 'p, 'a) bindings = {
  events : string list;
  projection : string;
  review : string;
  input : 'i shape;
  context : 'c shape;
  proposal : 'p shape;
  answer : 'a shape;
  vocabulary : vocabulary;
}

type ('i, 'c, 'p, 'a) sample = {
  input : 'i;
  context : 'c;
  proposal : 'p;
  expected : 'a option;
}

type change =
  | Add_event of string
  | Bind_projection of string
  | Bind_review of string
  | Match_shape of string
  | Match_vocabulary of vocabulary

type error = Invalid_draft of Descriptor.error | Invalid_sample_utf8

type outcome =
  | Ready of { definition : t; simulated : string }
  | Blocked of { definition : t; change : change; simulated : string option }

(** Check a draft against one compiled projection/review pair. No lookup
    or callbacks. A missing event can still have a simulated illustration;
    incompatible types cannot. The illustration is transient JSON and never
    contains the expected answer. Invalid UTF-8 in displayed text fails
    separately from an invalid draft. Neither outcome grants capture. *)
val check :
  draft:t ->
  bindings:('i, 'c, 'p, 'a) bindings ->
  sample:('i, 'c, 'p, 'a) sample ->
  (outcome, error) result

(** Check compiled shapes, projection, review and vocabulary without a
    sample. Event support is checked separately by the caller. *)
val mismatch : t -> ('i, 'c, 'p, 'a) bindings -> change option
