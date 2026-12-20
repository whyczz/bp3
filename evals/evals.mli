(** Typed grading. The host owns the prediction, review and grading rules. *)

type 'difference verdict =
  | Pending  (** No reviewed answer. *)
  | Pass  (** The prediction meets the answer's requirements. *)
  | Fail of 'difference * 'difference list  (** First reason and remaining reasons, in order. *)

(** The host allocates identifiers and revisions. It must reject exhaustion
    rather than wrap or reuse them. *)
type case_id = Case_id of string  (** Unique within the host store. *)
type run_id = Run_id of string  (** Unique within a case, fresh on replay. *)
type revision = Revision of int
(** Start at zero. Count committed review decisions, including regrants
    and withdrawals. Replaying a prediction does not advance this count. *)

type stamp = { case_id : case_id; run_id : run_id; revision : revision }
(** Identifies the evidence shown to a reviewer. *)

type 'p run = { case_id : case_id; run_id : run_id; prediction : 'p }
(** An immutable prediction, independent of review decisions. *)

type ('p, 'a) observation = { run : 'p run; revision : revision; answer : 'a option }
(** A view of one run at a review revision, not a new run. *)

val stamp_of : ('p, 'a) observation -> stamp
(** Copy both identifiers and the revision without retaining the payload. *)

type format =
  | Sft  (** Supervised fine-tuning example. *)
  | Dpo  (** Preference pair for direct preference optimization. *)

type grant = { stamp : stamp; format : format }
(** Explicit permission for one format and stamp only. No grant by default. *)

type change =
  | Unreviewed  (** No shared answer. *)
  | Improved  (** Fail to pass. *)
  | Regressed  (** Pass to fail. *)
  | Still_passing  (** Both pass. *)
  | Still_failing  (** Both fail, even if the reasons differ. *)

type comparison_error =
  | Different_case  (** The runs belong to different cases. *)
  | Different_revision  (** The projections use different review revisions. *)
  | Same_run  (** Both projections identify the same run. *)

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

  val compare :
    before:(D.prediction run * revision) ->
    after:(D.prediction run * revision) ->
    answer:D.answer option -> (change, comparison_error) result
  (** Check case, revision, then distinct run IDs, even without an answer.
      Errors and [Ok Unreviewed] never call [D.differences]. Otherwise
      score each prediction once against the same current answer. *)
end
