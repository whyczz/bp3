(** Typed grading. The host owns the prediction, review and grading rules. *)

type 'difference verdict =
  | Pending  (** No reviewed answer. *)
  | Pass  (** The prediction meets the answer's requirements. *)
  | Fail of 'difference * 'difference list  (** First reason and remaining reasons, in order. *)

module type Domain = sig
  type prediction
  type answer
  type difference

  val differences : prediction -> answer -> difference list
  (** Return every mismatch in stable order, or [[]] for a match.
      This function must be deterministic. *)
end

module Make (D : Domain) : sig
  val score : D.prediction -> D.answer option -> D.difference verdict
  (** [score prediction None] returns [Pending] without calling [D.differences].
      With [Some answer], call it once and preserve its reason order. *)
end
