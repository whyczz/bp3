(* Private, lossless encoding for a validated shape. In particular Some
   None must not collapse into None as it would in a display preview. *)
open Descriptor

let rec encode_json : type a. a shape -> a -> Yojson.Safe.t = fun shape x ->
  match shape with
  | Text -> `String x
  | List item -> `List (List.map (encode_json item) x)
  | Optional item -> `List (Option.to_list (Option.map (encode_json item) x))
  | Record (_, fields) -> `Assoc (encode_fields fields x)
and encode_fields : type a. a fields -> a -> (string * Yojson.Safe.t) list =
  fun fields x -> match fields with
  | End -> []
  | Field (name, item, rest) ->
      let v, tail = x in (name, encode_json item v) :: encode_fields rest tail

let encode shape value =
  let raw = Yojson.Safe.to_string (encode_json shape value) in
  if String.is_valid_utf_8 raw then Ok raw else Error Sql.Invalid

let ( let* ) = Result.bind
let ( let+ ) x f = Result.map f x

let rec decode_json : type a. a shape -> Yojson.Safe.t -> (a, Sql.error) result =
  fun shape json -> match shape, json with
  | Text, `String s -> Ok s
  | List item, `List xs -> Sql.traverse (decode_json item) xs
  | Optional _, `List [] -> Ok None
  | Optional item, `List [x] -> let+ v = decode_json item x in Some v
  | Record (_, fields), `Assoc pairs -> decode_fields fields pairs
  | _ -> Error Sql.Storage
and decode_fields : type a. a fields -> (string * Yojson.Safe.t) list ->
    (a, Sql.error) result = fun fields pairs ->
  match fields, pairs with
  | End, [] -> Ok ()
  | Field (name, item, rest), (key, x) :: tail when name = key ->
      let* v = decode_json item x in
      let+ values = decode_fields rest tail in v, values
  | _ -> Error Sql.Storage

let decode shape raw =
  if not (String.is_valid_utf_8 raw) then Error Sql.Storage else
  try decode_json shape (Yojson.Safe.from_string raw)
  with Yojson.Json_error _ -> Error Sql.Storage
