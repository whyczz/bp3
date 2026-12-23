(* As in taste/wire.ml, fence Yojson's extended syntax before decoding.
   Neither the approval file nor a v1 response nests beyond four levels. *)
let standard raw =
  let n = String.length raw in
  let rec scan i depth prev =
    depth <= 4 &&
    (i = n ||
     match raw.[i] with
     | ' ' | '\t' | '\r' | '\n' -> scan (i+1) depth prev
     | '"' -> quoted (i+1) depth
     | ('{' | '[') as c -> scan (i+1) (depth+1) c
     | ('}' | ']') as c when depth > 0 && prev <> ',' -> scan (i+1) (depth-1) c
     | ':' when prev = '"' -> scan (i+1) depth ':'
     | (',' | '-' | '0'..'9' | '.' | '+' | 'e' | 'E'
        | 't' | 'r' | 'u' | 'f' | 'a' | 'l' | 's' | 'n') as c -> scan (i+1) depth c
     | _ -> false)
  and quoted i depth =
    i < n &&
    match raw.[i] with
    | '"' -> scan (i+1) depth '"'
    | '\\' -> i+1 < n && String.contains "\"\\/bfnrtu" raw.[i+1] && quoted (i+2) depth
    | '\000'..'\031' -> false
    | _ -> quoted (i+1) depth
  in String.is_valid_utf_8 raw && scan 0 0 ' '

let decode decoder raw =
  if standard raw then Json_decode.run_string decoder raw
  else Error ["invalid JSON"]
