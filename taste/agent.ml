open Store

type error = Forbidden | Protocol_version | Invalid_suggestion | Grader_unavailable
type 'a assignment = {
  assignment_id : string;
  taste_version : int;
  stamp : stamp;
  payload : 'a;
}
type 'a request = {
  submission_id : string;
  assignment_id : string;
  advice : 'a assessment;
}

let limit = Wire.max_bytes
let failure = function
  | Forbidden -> 2,"E_FORBIDDEN"
  | Protocol_version -> 1,"E_PROTOCOL_VERSION"
  | Invalid_suggestion -> 2,"E_INVALID_SUGGESTION"
  | Grader_unavailable -> 1,"E_GRADER_UNAVAILABLE"

open Json_decode

let required name = field name (string ~field:name
  |> with_check Sql.valid (fun _ -> "invalid text"))
let natural min name = int ~field:name |> with_check ((<=) min) (fun _ -> "invalid index")
let positive name = field name (natural 1 name)

let displayed =
  strict_object ~scope:"stamp" ~allowed:["item_id";"evidence";"revision";"run_id"]
    (let+ item_id = required "item_id"
     and+ evidence = positive "evidence"
     and+ revision = field "revision" (natural 0 "revision")
     and+ run_id = field "run_id" (function
       | `Null -> Ok None
       | j -> Result.map Option.some (natural 1 "run_id" j)) in
     {item_id;evidence;revision;run_id})

let typed shape valid json =
  match Value.decode_json shape json with
  | Ok x when valid x -> Ok x
  | _ -> Error ["invalid typed value"]

let parse ~authorized decoder raw =
  if not authorized then Error Forbidden else
  let invalid = Error Invalid_suggestion in
  match Wire.preflight raw with
  | Error _ -> invalid
  | Ok () ->
      match Yojson.Safe.from_string raw with
      | exception Yojson.Json_error _ -> invalid
      | json ->
          match run (both (check_no_dup_keys ~scope:"") (field "version" (int ~field:"version"))) json with
          | Error _ -> invalid
          | Ok ((),1) -> run decoder json |> Result.map_error (fun _ -> Invalid_suggestion)
          | Ok _ -> Error Protocol_version

let decode ~authorized shape ~valid raw =
  if not authorized then Error Forbidden
  else
  let item = strict_object ~scope:"item"
    ~allowed:["version";"assignment_id";"taste_version";"stamp";"payload"]
    (let+ assignment_id = required "assignment_id"
     and+ taste_version = positive "taste_version"
     and+ stamp = field "stamp" displayed
     and+ payload = field "payload" (typed shape valid) in
     {assignment_id;taste_version;stamp;payload}) in
  let envelope = strict_object ~scope:"" ~allowed:["ok";"data"]
    (let+ _ = field "ok" (with_check Fun.id (fun _ -> "not ok") (bool ~field:"ok"))
     and+ value = field "data" (strict_object ~scope:"data" ~allowed:["item"] (field "item" value)) in
     value) in
  match Result.bind (Wire.preflight raw) (fun () -> run_string envelope raw) with
  | Error _ -> Error Invalid_suggestion
  | Ok `Null -> Ok None
  | Ok json -> Result.map Option.some (parse ~authorized item (Yojson.Safe.to_string json))

let render ~authorized shape ~valid work =
  if not authorized then Error Forbidden else
  let item = match work with
    | None -> `Null
    | Some {assignment_id;taste_version;stamp=s;payload} ->
        `Assoc ["version",`Int 1; "assignment_id",`String assignment_id;
                "taste_version",`Int taste_version;
                "stamp",`Assoc ["item_id",`String s.item_id; "evidence",`Int s.evidence;
                  "revision",`Int s.revision;
                  "run_id",(match s.run_id with None -> `Null | Some id -> `Int id)];
                "payload",Value.encode_json shape payload] in
  let raw = Yojson.Safe.to_string (`Assoc ["ok",`Bool true;"data",`Assoc ["item",item]]) in
  Result.map (fun _ -> raw) (decode ~authorized shape ~valid raw)

let disposition = function
  | `String "routine" -> Ok Routine
  | `String "cannot_judge" -> Ok Cannot_judge
  | `String "uncertain" -> Ok Uncertain
  | `String "flagged" -> Ok Flagged
  | _ -> Error ["invalid disposition"]

let request ~authorized shape ~valid =
  parse ~authorized (strict_object ~scope:""
    ~allowed:["version";"submission_id";"assignment_id";"stamp";"judge";"policy";
              "disposition";"reason";"edit"]
    (let+ submission_id = required "submission_id"
     and+ assignment_id = required "assignment_id"
     and+ displayed = field "stamp" displayed
     and+ judge = required "judge"
     and+ policy = required "policy"
     and+ reason = required "reason"
     and+ disposition = field "disposition" disposition
     and+ suggestion = opt_field "edit" (typed shape valid) in
     {submission_id;assignment_id;advice={displayed;judge;policy;reason;disposition;suggestion}}))
