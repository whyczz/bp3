type reference = {
  stamp : Store.stamp;
  boundary : string;
  permitted : bool;
  answer : string list option;
}
type proposal = { boundary : string; topics : string list Store.prediction }
type frozen = { reference : reference; before : proposal option; after : proposal option }
type outcome = Excluded | Pending | Boundary_miss | No_prediction | Abstained
             | Scored of Evals.change
type report = {
  current : string;
  candidate : string;
  total : int;
  excluded : int;
  pending : int;
  boundary_misses : int;
  no_prediction : int;
  abstained : int;
  improved : int;
  regressed : int;
  still_passing : int;
  still_failing : int;
  outcomes : (Store.stamp * outcome) list;
}
type error = No_test_cases | Invalid_snapshot

val valid_set : string list -> string list -> bool

(** Pure paired comparison. The host freezes one row per item, supplying
    exact source boundary keys and current reuse authority. Never pair
    by ordinal. Missing run is None, not an abstention. Outcomes are
    ordered by item ID. Versions must differ and labels must be valid,
    unique members of the supplied vocabulary. *)
val topics : vocabulary:string list -> current:string -> candidate:string ->
  frozen list -> (report, error) result

type step = Routine | Deferred | Flagged | Failed
type trace = { stage : string; step : step; elapsed_ms : int option; cost : int option }
type judgment = { decision : Store.disposition option; reason : string; path : trace list }
type 'i judge = { version : string; assess : 'i -> proposal option -> judgment }
type 'i case = { evidence : 'i; proposal : proposal option; reviewed : reference }
type totals = {
  reached : int; routine : int; deferred : int; flagged : int; failed : int;
  elapsed_ms : int option; cost : int option;
}
type funnel = {
  version : string;
  stages : (string * totals) list;
  results : (Store.stamp * judgment) list;
  verified : int; missed : int; unnecessary : int; unavailable : int; owner_groups : int;
}
type comparison = {
  baseline : funnel; alternative : funnel;
  excluded_cases : int; known_correct : int; known_errors : int;
  unverified : int; disagreements : int; regressions : int;
}

(** One host callback per judge. Supply only permitted as-of evidence;
    the independent reference never enters the callback. None means a
    failed assessment. An empty path means no telemetry. Aggregate cost
    and latency are unknown if any measurement for that stage is absent.
    Versions identify both implementation and policy. A regression is a
    new known miss or unnecessary flag on a previously correct decision. *)
val judges : vocabulary:string list -> baseline:'i judge -> alternative:'i judge ->
  'i case list -> (comparison, error) result
