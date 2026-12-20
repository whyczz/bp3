type 'difference verdict = Pending | Pass | Fail of 'difference * 'difference list

module type Domain = sig
  type prediction
  type answer
  type difference

  val differences : prediction -> answer -> difference list
end

let verdict_of_differences = function
  | [] -> Pass
  | first :: rest -> Fail (first, rest)

module Make (D : Domain) = struct
  let score prediction = function
    | None -> Pending
    | Some answer -> verdict_of_differences (D.differences prediction answer)
end
