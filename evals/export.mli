(** Project explicitly authorized training examples. The host must authorize
    the operation and supply the latest observation per case, grants and
    frozen evidence from one consistent snapshot. A grant alone does not
    trigger export. Later edits and replays cannot recall released data. *)

type ('p, 'a) candidate = {
  observation : ('p, 'a) Evals.observation;
  grant : Evals.grant option;
}

type sft = { prompt : string; completion : string }
type dpo = { prompt : string; chosen : string; rejected : string }
(** [rejected] is the original model output on the same prompt. *)

type encoder_error =
  | No_context  (** Missing approved snapshot. *)
  | Ambiguous  (** No unique target. *)
  | Unrepresentable  (** Changed target or one the model cannot express. *)

type projection_error = Duplicate_case of Evals.case_id

type counts = {
  pending_review : int;
  not_granted : int;
  stale_grant : int;
  no_context : int;
  ambiguous : int;
  unrepresentable : int;
  identical : int;
}

type 'a batch = private { examples : 'a list; skipped : counts }
(** Each case contributes one example or one skip. Read the emitted count
    with [List.length batch.examples]. Only projection creates a batch. *)

(** Both projections sort by bytewise case ID and reject the first repeated
    ID before any encoder call. In order, skip missing answers, absent or
    wrong-format grants, then stamps differing in case, run or revision.
    None of those cases calls [encode]. For each remaining case, call it once
    with the run and reviewed answer. It must reproduce the approved prompt
    and targets exactly from the snapshot, never today's settings. *)
val project_sft :
  encode:('p Evals.run -> 'a -> (sft, encoder_error) result) ->
  ('p, 'a) candidate list -> (sft batch, projection_error) result
(** Supervised fine-tuning needs no rejected target. *)

val project_dpo :
  encode:('p Evals.run -> 'a -> (dpo, encoder_error) result) ->
  ('p, 'a) candidate list -> (dpo batch, projection_error) result
(** Direct preference optimization also skips byte-identical chosen and
    rejected targets after encoding. *)

type serialization_error =
  | Invalid_text  (** Malformed UTF-8 in an example. *)
  | Too_large  (** More than 67,108,864 encoded bytes, including every LF. *)

(** Both serializers return compact UTF-8 JSON lines in batch order, without
    counts or I/O. Each object ends in LF; an empty batch yields [""].
    Quote and backslash are escaped, U+0000 through U+001F use lowercase
    six-byte escapes, and other scalars (including slash) stay literal.
    The first error in wire order rejects the whole batch: validate each
    scalar before counting its escaped bytes. *)
val sft_jsonl : sft batch -> (string, serialization_error) result
(** Keys in order: [prompt], [completion]. *)

val dpo_jsonl : dpo batch -> (string, serialization_error) result
(** Keys in order: [prompt], [chosen], [rejected]. *)
