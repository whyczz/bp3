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
  if len > max_bytes then Error ["message exceeds 64 KiB"]
  else if not (String.is_valid_utf_8 raw) then Error ["invalid UTF-8"]
  else scan 0 0 ' '
