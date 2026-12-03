(* syntax — tiny pure stdlib binding operators for railway Result/Option
   pipelines (zero external libraries). *)

module Result_syntax = struct
  let ( let* ) = Result.bind
  let ( let+ ) r f = Result.map f r

  (* Applicative pair with error-list accumulation for ('a, 'e list) result. *)
  let ( and+ ) a b =
    match a, b with
    | Ok x, Ok y -> Ok (x, y)
    | Error es, Ok _ -> Error es
    | Ok _, Error es -> Error es
    | Error es1, Error es2 -> Error (es1 @ es2)
end

module Option_syntax = struct
  let ( let* ) = Option.bind
  let ( let+ ) o f = Option.map f o

  let ( and+ ) a b =
    match a, b with
    | Some x, Some y -> Some (x, y)
    | _ -> None
end
