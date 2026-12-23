module Numbers = struct
  type prediction = Guess of int
  type answer = Exact of int
  type difference = Wrong
  let differences (Guess n) (Exact m) = if n = m then [] else [Wrong]
end
open Numbers
module Grade = Bp3.Taste.Evals.Make (Numbers)
let prediction = Guess 1
let _ = Grade.score (Guess 1) (Some prediction)
