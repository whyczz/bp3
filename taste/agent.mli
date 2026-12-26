open Store

type error = Forbidden | Protocol_version | Invalid_suggestion | Grader_unavailable
type 'a assignment = {
  assignment_id : string;
  taste_version : int;
  stamp : stamp;
  payload : 'a;
}
type 'a request = {
  submission_id : string;
  assignment_id : string;
  advice : 'a assessment;
}

(** Pure version-1 native protocol. The host supplies authority and a
    compiled shape plus domain validation. 64 KiB maximum, no partial
    evidence or parser diagnostics on failure. Optional values within a
    typed payload use [] or [value] on the wire. *)
val limit : int
val failure : error -> int * string
val render : authorized:bool -> 'a Descriptor.shape -> valid:('a -> bool) ->
  'a assignment option -> (string, error) result
val decode : authorized:bool -> 'a Descriptor.shape -> valid:('a -> bool) ->
  string -> ('a assignment option, error) result
val request : authorized:bool -> 'a Descriptor.shape -> valid:('a -> bool) ->
  string -> ('a request, error) result
