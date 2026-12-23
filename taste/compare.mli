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

(** Pure paired comparison. The host freezes one row per item, supplying
    exact source boundary keys and current reuse authority. Never pair
    by ordinal. Missing run is None, not an abstention. Outcomes are
    ordered by item ID. Versions must differ and labels must be valid,
    unique members of the supplied vocabulary. *)
val topics : vocabulary:string list -> current:string -> candidate:string ->
  frozen list -> (report, error) result
