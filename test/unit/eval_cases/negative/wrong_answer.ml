module Eval = Bp3.Taste.Evals.Make (struct
  type prediction = string
  type answer = int
  type difference = int

  let differences text length =
    if String.length text = length then [] else [length]
end)

let _ = Eval.score "abc" (Some "three")
