(** Local-only experiments. Use a handle from [Store.local]. The host
    supplies the complete selected cohort, never label or feature payloads.
    [available_at] is the first position at which the exact source, split,
    review and grant were all available. None means incomplete history. *)
type selection = { stamp : Store.stamp; available_at : int option }
type wait = Disabled | Insufficient_families | No_fresh_holdout | Retries_exhausted
type error = Wait of wait | Stale_evidence | Revoked_authority | Invalid_selection
           | Database of Store.error
type split = {
  train : string list;
  test : string list;
  excluded : string list;
  pending : string list;
}
type snapshot

(** Call only on a host-authorized policy change. Initially disabled. *)
val authorize : Store.local -> enabled:bool -> (unit,error) result

(** The cutoff is inclusive for training. Freeze before loading any payload.
    Repeating the identical request resumes the same snapshot. [split] lists
    item IDs; missed training history is excluded, never moved to test. *)
val reserve : Store.local -> cutoff:int -> selection list -> (snapshot,error) result
val id : snapshot -> string
val split : snapshot -> split
val consume : Store.local -> snapshot -> (unit,error) result

(** Recover abandoned reservations even after review or authority changes.
    Cancellation by ID is idempotent and never frees a consumed family. *)
val reservations : Store.local -> (string list,error) result
val cancel : Store.local -> string -> (unit,error) result

type report = {
  snapshot_id : string;
  training_items : int;
  training_families : int;
  test_families : int;
  fixed : Compare.report;
  lookup : Compare.report;
  cost : int option;
}
type candidate

(** Fit from earlier granted messages only. Both paired reports cover the
    entire original selection: training rows are excluded from scoring
    and counted separately in [training_items]. Cost None means unmeasured.
    No live predictor is returned. *)
val fit : Store.local -> snapshot -> (candidate,error) result
val report : candidate -> report
val same_model : candidate -> candidate -> bool
val guesses : candidate -> (string * string list Store.prediction) list

(** Idempotent publication of one model and both aggregate comparisons.
    Only the host can authenticate an independent human decision. Pass
    the exact ID the owner selected, not the latest available result. *)
val publish : Store.local -> candidate -> (unit,error) result
type decision = Declined | Owner_selected of string
val promote : Store.local -> snapshot -> decision -> (unit,error) result

type counts = {
  baseline : string; total : int; excluded : int; pending : int; abstained : int;
  improved : int; regressed : int; still_passing : int; still_failing : int;
}
type result_summary = {
  key : string; algorithm : string; trained : int; earlier : int; later : int;
  comparisons : counts list; measured_cost : int option;
}
type execution = Idle | Waiting_for_evidence | Running of string | Failed of string
type freshness = Absent | Stale of result_summary | Ready of result_summary
type facts = { enabled : bool; execution : execution; latest : freshness }

(** [reserve] starts work. Report an interrupted or failed attempt explicitly;
    publication wins over a delayed failure. A newer reservation or an
    invalid dependency makes the prior result stale, not absent. *)
val failed : Store.local -> snapshot -> (unit,error) result
val status : Store.local -> (facts,error) result

(** Independent host permission for the fixed rule. No implicit fallback.
    Always call [predict] for a new decision, including on a cached handle.
    The current pointer and evidence are checked before reading parameters. *)
val allow_fixed : Store.local -> allowed:bool -> (unit,error) result
val predict : Store.local -> string -> (string list Store.prediction,error) result

type progress = Published of string | Unchanged of string | In_progress of string | Interrupted_job of string
type delivery = Acknowledged | Already_delivered | Retry | Suppressed

(** Invoke from a bounded host worker after review commit, not inside save.
    One attempt per call, at most three per snapshot. Duplicate schedules
    never take over running work. Only [resume] a known interrupted worker
    (the host must first establish that the previous worker stopped). *)
val after_review : Store.local -> cutoff:int -> selection list -> (progress,error) result
val resume : Store.local -> string -> (progress,error) result

(** Separate post-publication callback. The local sink must deduplicate
    by [result_summary.key], the material snapshot ID. Return true only
    after durable acceptance. One attempt; bound retries in the host.
    The sink runs outside any transaction and may be replayed after a crash. *)
val dispatch : Store.local -> string -> sink:(result_summary -> bool) -> (delivery,error) result
