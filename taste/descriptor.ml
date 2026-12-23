type _ shape =
  | Text : string shape
  | List : 'a shape -> 'a list shape
  | Optional : 'a shape -> 'a option shape
  | Record : string * 'a fields -> 'a shape
and _ fields =
  | End : unit fields
  | Field : string * 'a shape * 'b fields -> ('a * 'b) fields

type packed = Shape : 'a shape -> packed
type vocabulary = { version : int; labels : string list }
type 'a witness = { shape : 'a shape; vocabulary : vocabulary }
type (_, _) equality = Refl : ('a, 'a) equality

type t = {
  name : string;
  version : int;
  purpose : string;
  event : string;
  projection : string;
  review : string;
  input : packed;
  context : packed;
  proposal : packed;
  answer : packed;
  vocabulary : vocabulary;
  exclusions : string list;
}

type error = Invalid_descriptor of string list

let rec same_shape : type a b. a shape -> b shape -> (a, b) equality option =
  fun a b -> match a, b with
  | Text, Text -> Some Refl
  | List x, List y ->
      (match same_shape x y with Some Refl -> Some Refl | None -> None)
  | Optional x, Optional y ->
      (match same_shape x y with Some Refl -> Some Refl | None -> None)
  | Record (n, xs), Record (m, ys) when n = m -> same_fields xs ys
  | _ -> None
and same_fields : type a b. a fields -> b fields -> (a, b) equality option =
  fun a b -> match a, b with
  | End, End -> Some Refl
  | Field (n, x, xs), Field (m, y, ys) when n = m ->
      (match same_shape x y, same_fields xs ys with
       | Some Refl, Some Refl -> Some Refl
       | _ -> None)
  | _ -> None

let equal (a : _ witness) (b : _ witness) =
  if a.vocabulary = b.vocabulary then same_shape a.shape b.shape else None

let max_bytes = 65536
let max_depth = 32
let max_fields = 64
let max_items = 256

(* Yojson accepts extensions such as comments and unquoted keys. Count
   containers only outside strings, before allocating any JSON nodes. *)
let preflight raw =
  let len = String.length raw in
  let rec scan i depth previous =
    if depth > max_depth then Error ["depth exceeds 32"]
    else if i = len then Ok ()
    else match raw.[i] with
    | ' ' | '\t' | '\r' | '\n' -> scan (i + 1) depth previous
    | '"' -> quoted (i + 1) depth
    | ('{' | '[') as c -> scan (i + 1) (depth + 1) c
    | ('}' | ']') as c when depth > 0 && previous <> ',' ->
        scan (i + 1) (depth - 1) c
    | ':' when previous = '"' -> scan (i + 1) depth ':'
    | (',' | '-' | '0'..'9' | '.' | '+' | 'e' | 'E'
       | 't' | 'r' | 'u' | 'f' | 'a' | 'l' | 's' | 'n') as c ->
        scan (i + 1) depth c
    | _ -> Error ["invalid JSON token"]
  and quoted i depth =
    if i >= len then Error ["unterminated string"]
    else match raw.[i] with
    | '"' -> scan (i + 1) depth '"'
    | '\\' when i + 1 < len ->
        (match raw.[i + 1] with
         | '"' | '\\' | '/' | 'b' | 'f' | 'n' | 'r' | 't' | 'u' -> quoted (i + 2) depth
         | _ -> Error ["invalid JSON escape"])
    | '\000'..'\031' -> Error ["control character in string"]
    | _ -> quoted (i + 1) depth
  in
  if len > max_bytes then Error ["descriptor exceeds 64 KiB"]
  else if not (String.is_valid_utf_8 raw) then Error ["invalid UTF-8"]
  else scan 0 0 ' '

open Json_decode

let label field =
  string ~field |> with_check
    (fun s -> String.trim s <> "" && String.is_valid_utf_8 s)
    (fun _ -> field ^ " must be nonblank UTF-8")

let positive field =
  int ~field |> with_check (fun n -> n > 0) (fun _ -> field ^ " must be positive")

let labels name = function
  | `List xs when List.compare_length_with xs max_items > 0 ->
      Error [name ^ " exceeds 256 items"]
  | json ->
      let items = list_items ~field:name (fun i -> label (Printf.sprintf "%s[%d]" name i)) in
      bind items (fun xs _ -> check_unique ~kind:name Fun.id xs) json

type packed_fields = Fields : 'a fields -> packed_fields

let rec decode_shape scope json =
  let exact allowed dec = strict_object ~scope ~allowed dec in
  let item = field ~scope "item" (decode_shape (scope ^ ".item")) in
  let decode =
    let* tag = field ~scope "tag" (string ~field:(scope ^ ".tag")) in
    match tag with
    | "text" -> exact ["tag"] (succeed (Shape Text))
    | "list" -> exact ["tag"; "item"] (let+ Shape x = item in Shape (List x))
    | "optional" -> exact ["tag"; "item"] (let+ Shape x = item in Shape (Optional x))
    | "record" ->
        exact ["tag"; "name"; "fields"]
          (let+ name = field ~scope "name" (label (scope ^ ".name"))
           and+ Fields fs = field ~scope "fields" (decode_fields (scope ^ ".fields")) in
           Shape (Record (name, fs)))
    | _ -> fail (scope ^ ": unsupported shape")
  in
  decode json
and decode_fields scope = function
  | `Assoc fs as obj when List.compare_length_with fs max_fields <= 0 ->
      let member _ (name, json) =
        both (label (scope ^ " field")) (fun _ -> decode_shape (scope ^ "." ^ name) json)
          (`String name)
      in
      let add (name, Shape x) (Fields rest) = Fields (Field (name, x, rest)) in
      (let+ () = check_no_dup_keys ~scope
       and+ fields = (fun _ -> list_items ~field:scope member (`List fs)) in
       List.fold_right add fields (Fields End)) obj
  | `Assoc _ -> Error [scope ^ " exceeds 64 fields"]
  | _ -> Error [scope ^ " must be an object"]

let decode_vocabulary =
  strict_object ~scope:"vocabulary" ~allowed:["version"; "labels"]
    (let+ version = field ~scope:"vocabulary" "version" (positive "vocabulary.version")
     and+ labels = field ~scope:"vocabulary" "labels" (labels "vocabulary.labels") in
     { version; labels })

let definition =
  let allowed = ["format"; "name"; "version"; "purpose"; "event"; "projection"; "review";
                 "input"; "context"; "proposal"; "answer"; "vocabulary"; "exclusions"] in
  let required k = field k (label k) and schema k = field k (decode_shape k) in
  strict_object ~scope:"" ~allowed
    (let+ _ = field "format" (with_check ((=) 1) (fun _ -> "unsupported format") (int ~field:"format"))
     and+ name = required "name"
     and+ version = field "version" (positive "version")
     and+ purpose = required "purpose"
     and+ event = required "event"
     and+ projection = required "projection"
     and+ review = required "review"
     and+ input = schema "input"
     and+ context = schema "context"
     and+ proposal = schema "proposal"
     and+ answer = schema "answer"
     and+ vocabulary = field "vocabulary" decode_vocabulary
     and+ exclusions = field "exclusions" (labels "exclusions") in
     { name; version; purpose; event; projection; review; input; context;
       proposal; answer; vocabulary; exclusions })

let decode raw =
  Result.bind (preflight raw) (fun () -> run_string definition raw)
  |> Result.map_error (fun es -> Invalid_descriptor es)

(* JSON permits literal DEL. Yojson expands it by five bytes, which can
   push a valid wire over the cap. Skip escaped backslashes as pairs. *)
let compact_json json =
  let raw = Yojson.Safe.to_string json in
  let out = Buffer.create (String.length raw) in
  let rec copy start i =
    match String.index_from_opt raw i '\\' with
    | None -> Buffer.add_substring out raw start (String.length raw - start)
    | Some j when j + 6 <= String.length raw && String.sub raw j 6 = {|\u007f|} ->
        Buffer.add_substring out raw start (j - start);
        Buffer.add_char out '\x7f';
        copy (j + 6) (j + 6)
    | Some j -> copy start (j + 2)
  in
  copy 0 0;
  Buffer.contents out

(* Bound the traversal of caller-built shapes, including shared subtrees.
   Decode the canonical bytes so both directions enforce the same rules. *)
let encode d =
  let exception Limit of string in
  let remaining = ref max_bytes in
  let charge n =
    if n > !remaining then raise (Limit "descriptor exceeds 64 KiB");
    remaining := !remaining - n
  in
  let text s = charge (String.length s); `String s in
  let strings xs =
    if List.compare_length_with xs max_items > 0 then raise (Limit "list exceeds 256 items");
    `List (List.map text xs)
  in
  let rec shape : type a. int -> a shape -> Yojson.Safe.t = fun depth x ->
    if depth > max_depth then raise (Limit "depth exceeds 32");
    charge 1;
    let tagged tag fs = `Assoc (("tag", `String tag) :: fs) in
    match x with
    | Text -> tagged "text" []
    | List item -> tagged "list" ["item", shape (depth + 1) item]
    | Optional item -> tagged "optional" ["item", shape (depth + 1) item]
    | Record (name, fs) ->
        tagged "record" ["name", text name; "fields", `Assoc (fields (depth + 2) 0 fs)]
  and fields : type a. int -> int -> a fields -> (string * Yojson.Safe.t) list =
    fun depth count -> function
    | End -> []
    | Field (key, x, xs) ->
        if count >= max_fields then raise (Limit "record exceeds 64 fields");
        charge (String.length key);
        (key, shape depth x) :: fields depth (count + 1) xs
  in
  let schema (Shape s) = shape 2 s in
  try
    let json = `Assoc [
      "format", `Int 1; "name", text d.name; "version", `Int d.version;
      "purpose", text d.purpose; "event", text d.event;
      "projection", text d.projection; "review", text d.review;
      "input", schema d.input; "context", schema d.context;
      "proposal", schema d.proposal; "answer", schema d.answer;
      "vocabulary", `Assoc ["version", `Int d.vocabulary.version;
                            "labels", strings d.vocabulary.labels];
      "exclusions", strings d.exclusions
    ] in
    let raw = compact_json json in
    Result.map (fun _ -> raw) (decode raw)
  with Limit msg -> Error (Invalid_descriptor [msg])
