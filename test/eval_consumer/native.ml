open Bp3.Taste

let fail (status,code) =
  Printf.printf {|{"ok":false,"error":"%s"}%s|} code "\n";
  exit status

let valid labels =
  labels <> [] && (labels = ["unknown"] ||
    (List.for_all (fun t -> List.mem t ["bp3";"lifts"]) labels &&
     List.length labels = List.length (List.sort_uniq String.compare labels)))

let request ~authorized =
  if not authorized then fail (Agent.failure Forbidden);
  let bytes = Bytes.create (Agent.limit + 1) in
  let rec read start =
    match input stdin bytes start (Bytes.length bytes - start) with
    | 0 -> Bytes.sub_string bytes 0 start
    | n -> read (start+n) in
  match Agent.request ~authorized (List Text) ~valid (read 0) with
  | Error e -> fail (Agent.failure e)
  | Ok request -> request

let () =
  match Array.to_list Sys.argv with
  | [_;"taste";"suggest";"topics";"--json";"-"] ->
      ignore (request ~authorized:true);
      print_endline "decoded"
  | _ -> exit 2
