open Bp3.Taste.Evals

let case = Case_id "c1"
let run = Run_id "r1"
let swapped : stamp = { case_id = run; run_id = case; revision = Revision 3 }
