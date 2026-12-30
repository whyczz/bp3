(* json_decode — pure stdlib + Yojson.Safe Applicative JSON decoder with
   error accumulation (zero mutable errs := refs, zero external libraries). *)

type 'a t = Yojson.Safe.t -> ('a, string list) result

let succeed x _ = Ok x
let fail msg _ = Error [ msg ]
let fail_many msgs _ = Error msgs

let map f dec j = Result.map f (dec j)

let apply f_dec x_dec j =
  match f_dec j, x_dec j with
  | Ok f, Ok x -> Ok (f x)
  | Error e1, Ok _ -> Error e1
  | Ok _, Error e2 -> Error e2
  | Error e1, Error e2 -> Error (e1 @ e2)

let both a b j =
  match a j, b j with
  | Ok x, Ok y -> Ok (x, y)
  | Error e1, Ok _ -> Error e1
  | Ok _, Error e2 -> Error e2
  | Error e1, Error e2 -> Error (e1 @ e2)

let bind dec f j =
  match dec j with
  | Ok x -> f x j
  | Error es -> Error es

let ( let+ ) dec f = map f dec
let ( and+ ) = both
let ( let* ) = bind

let map_error f dec j =
  match dec j with
  | Ok _ as ok -> ok
  | Error es -> Error (List.map f es)

let with_check pred msg dec j =
  match dec j with
  | Ok x when pred x -> Ok x
  | Ok x -> Error [ msg x ]
  | Error _ as err -> err

let value j = Ok j

let assoc_opt k = function
  | `Assoc fs -> List.assoc_opt k fs
  | _ -> None

let string ~field = function
  | `String s -> Ok s
  | _ -> Error [ field ^ " must be a string" ]

let non_empty_string ~field = function
  | `String s ->
      let t = String.trim s in
      if t <> "" then Ok t
      else Error [ field ^ " must be a non-empty string" ]
  | _ -> Error [ field ^ " must be a non-empty string" ]

let int ~field = function
  | `Int n -> Ok n
  | _ -> Error [ field ^ " must be an integer" ]

let bool ~field = function
  | `Bool b -> Ok b
  | _ -> Error [ field ^ " must be a boolean" ]

let one_of_strings ~field ~valid = function
  | `String s ->
      let t = String.trim s in
      if List.mem t valid then Ok t
      else
        Error
          [ Printf.sprintf "%s invalid: %s (expected %s)" field s
              (String.concat "|" valid) ]
  | _ ->
      Error
        [ Printf.sprintf "%s must be %s" field (String.concat "|" valid) ]

let object_ ~scope dec = function
  | `Assoc _ as j -> dec j
  | _ -> Error [ scope ^ " must be an object" ]

let check_no_dup_keys ~scope = function
  | `Assoc fs ->
      let seen = Hashtbl.create (List.length fs) in
      let dups =
        List.filter_map
          (fun (k, _) ->
            let full = if scope = "" then k else scope ^ "." ^ k in
            if Hashtbl.mem seen k then Some ("duplicate key " ^ full)
            else (Hashtbl.add seen k (); None))
          fs in
      if dups = [] then Ok () else Error dups
  | _ -> Error [ (if scope = "" then "root" else scope) ^ " must be an object" ]

let check_allowed_keys ~scope ~allowed = function
  | `Assoc fs ->
      let unknown =
        List.filter_map
          (fun (k, _) ->
            if List.mem k allowed then None
            else
              let full = if scope = "" then k else scope ^ "." ^ k in
              Some ("unknown key " ^ full))
          fs in
      if unknown = [] then Ok () else Error unknown
  | _ -> Error [ (if scope = "" then "root" else scope) ^ " must be an object" ]

let strict_object ~scope ~allowed dec =
  object_ ~scope
    (let+ () = check_no_dup_keys ~scope
     and+ () = check_allowed_keys ~scope ~allowed
     and+ v = dec in
     v)

let field ?scope name dec j =
  let full = match scope with Some s when s <> "" -> s ^ "." ^ name | _ -> name in
  match assoc_opt name j with
  | Some v -> dec v
  | None -> Error [ full ^ " is required" ]

let opt_field name dec j =
  match assoc_opt name j with
  | None | Some `Null -> Ok None
  | Some v -> Result.map (fun x -> Some x) (dec v)

let opt_field_default name default dec j =
  match assoc_opt name j with
  | None | Some `Null -> Ok default
  | Some v -> dec v

let req_non_empty_string ?(scope = "") name : string t =
  let full = if scope = "" then name else scope ^ "." ^ name in
  fun j ->
    match assoc_opt name j with
    | Some (`String s) when String.trim s <> "" -> Ok (String.trim s)
    | _ -> Error [ full ^ " must be a non-empty string" ]

let list_items ~field item_dec = function
  | `List xs ->
      let rec go idx acc_ok acc_err = function
        | [] ->
            if acc_err = [] then Ok (List.rev acc_ok)
            else Error (List.rev acc_err)
        | x :: rest ->
            (match item_dec idx x with
             | Ok v -> go (idx + 1) (v :: acc_ok) acc_err rest
             | Error es -> go (idx + 1) acc_ok (List.rev_append es acc_err) rest) in
      go 0 [] [] xs
  | _ -> Error [ field ^ " must be an array" ]

let non_empty_list ~field item_dec j =
  match list_items ~field item_dec j with
  | Ok [] -> Error [ field ^ " must be a non-empty array" ]
  | other -> other

let string_list ?(trim = true) ~field ~allow_empty = function
  | `List xs ->
      let res =
        list_items ~field
          (fun idx -> function
            | `String s when String.trim s <> "" -> Ok (if trim then String.trim s else s)
            | _ -> Error [ Printf.sprintf "%s[%d] must be a non-empty string" field idx ])
          (`List xs) in
      (match res with
       | Ok [] when not allow_empty -> Error [ field ^ " must be a non-empty array" ]
       | other -> other)
  | _ -> Error [ field ^ " must be an array of strings" ]

let string_list_field ?missing ~allow_empty name : string list t =
  fun obj ->
    match assoc_opt name obj with
    | None | Some `Null ->
        if allow_empty then Ok []
        else
          let msg =
            match missing with
            | Some m -> m
            | None -> name ^ " is required" in
          Error [ msg ]
    | Some v -> string_list ~field:name ~allow_empty v

let check_unique ~kind key_of xs =
  let seen = Hashtbl.create (List.length xs) in
  let dups =
    List.filter_map
      (fun x ->
        let k = key_of x in
        if k = "" then None
        else if Hashtbl.mem seen k then Some (Printf.sprintf "duplicate %s: %s" kind k)
        else (Hashtbl.add seen k (); None))
      xs in
  if dups = [] then Ok xs else Error dups

let pos_unique_ints ~field : int list t = function
  | `List _ as l ->
      (match
         list_items ~field
           (fun idx -> function
             | `Int n when n >= 1 -> Ok n
             | _ -> Error [ Printf.sprintf "%s[%d] must be a positive integer" field idx ])
           l
       with
       | Error _ as e -> e
       | Ok xs -> check_unique ~kind:(field ^ " entry") string_of_int xs)
  | _ -> Error [ field ^ " must be an array of positive integers" ]

let run dec j = dec j

let run_string dec raw =
  match Yojson.Safe.from_string raw with
  | j -> dec j
  | exception Yojson.Json_error msg -> Error [ "malformed JSON: " ^ msg ]
