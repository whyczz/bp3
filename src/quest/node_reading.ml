type selection_error = No_handoff | Commit_mismatch

(* Ledger order is authoritative even when clocks or commits repeat. *)
let select revisions commit =
  match List.rev revisions with
  | [] -> Error No_handoff
  | latest :: _ when commit = None -> Ok latest
  | newest_first ->
      match List.find_opt (fun r -> Some r.Store.rev_commit = commit) newest_first with
      | Some revision -> Ok revision
      | None -> Error Commit_mismatch


type range = { start : int; count : int }
type hunk = {
  path : string; heading : string option; old_range : range; new_range : range;
  offset : int; length : int; changes : int;
}
type analysis = {
  key_hunks : hunk list; changed_lines : int option; concepts : string list;
}

let paths status =
  let rec loop acc = function
    | [""] -> Some (List.rev acc)
    | op :: _old :: path :: rest when String.starts_with ~prefix:"R" op ->
        loop ((path, "rename") :: acc) rest
    | (("A" | "D" | "M" | "T") as op) :: path :: rest when path <> "" ->
        let concept = match op with
          | "A" -> "addition" | "D" -> "deletion" | "T" -> "type change"
          | _ -> "modification" in
        (* Git emits one T status but separate deletion and creation patches. *)
        let section = path, concept in
        let acc = if op = "T" then section :: acc else acc in
        loop (section :: acc) rest
    | _ -> None
  in loop [] (String.split_on_char '\000' status)

let header = Str.regexp
  "^@@ -\\([0-9]+\\)\\(,[0-9]+\\)? +\\+\\([0-9]+\\)\\(,[0-9]+\\)? @@\\( .*\\)?$"

let ranges line =
  if not (Str.string_match header line 0) then None else
  let group i = try Str.matched_group i line with Not_found -> "" in
  let range i =
    let n = group (i+1) in
    let count = if n = "" then 1 else int_of_string (String.sub n 1 (String.length n - 1)) in
    { start = int_of_string (group i); count } in
  try
    let heading = match String.trim (group 5) with "" -> None | s -> Some s in
    Some (range 1, range 3, heading)
  with Failure _ -> None

(* Positions refer to the original bytes, including any final newline. *)
let lines patch =
  let rec loop acc pos =
    if pos = String.length patch then List.rev acc else
    let stop = Option.value ~default:(String.length patch) (String.index_from_opt patch pos '\n') in
    let line = String.sub patch pos (stop - pos) in
    loop ((pos,line) :: acc) (min (String.length patch) (stop+1))
  in loop [] 0

let boundary line = String.starts_with ~prefix:"diff --git " line

let body rows =
  let rec loop old_count new_count changes = function
    | (_,line) :: rest when String.starts_with ~prefix:"-" line ->
        loop (old_count+1) new_count (changes+1) rest
    | (_,line) :: rest when String.starts_with ~prefix:"+" line ->
        loop old_count (new_count+1) (changes+1) rest
    | (_,line) :: rest when String.starts_with ~prefix:" " line ->
        loop (old_count+1) (new_count+1) changes rest
    | (_,"\\ No newline at end of file") :: rest -> loop old_count new_count changes rest
    | tail -> old_count, new_count, changes, tail
  in loop 0 0 0 rows

let metadata line =
  List.exists (fun prefix -> String.starts_with ~prefix line)
    ["index "; "new file mode "; "deleted file mode "; "old mode "; "new mode ";
     "similarity index "; "rename from "; "rename to "; "--- "; "+++ "]

let unknown = { key_hunks = []; changed_lines = None; concepts = [] }

let excerpts ~status patch =
  let rows = lines patch in
  let rec scan files path valid hunks = function
    | [] ->
        let sorted = List.stable_sort (fun a b -> compare b.changes a.changes) (List.rev hunks) in
        let total = List.fold_left (fun n h -> n + h.changes) 0 hunks in
        { key_hunks = List.take 2 sorted;
          changed_lines = (if valid then Some total else None); concepts = [] }
    | (_,line) :: rest when boundary line ->
        (match files with
         | (file,_) :: tail -> scan tail (Some file) valid hunks rest
         | [] -> unknown)
    | (offset,line) :: rest ->
        match path, ranges line with
        | Some file, Some (old_range,new_range,heading) ->
            let old_n,new_n,changes,tail = body rest in
            let stop = match tail with [] -> String.length patch | (pos,_)::_ -> pos in
            if changes = 0 || old_n <> old_range.count || new_n <> new_range.count then
              scan files path false hunks tail
            else
              let h = { path = file; heading; old_range; new_range; offset;
                        length = stop - offset; changes } in
              scan files path valid (h :: hunks) tail
        | _ -> scan files path (valid && path <> None && metadata line) hunks rest
  in
  match paths status with
  | Some files when List.length files = List.length (List.filter (fun (_,s) -> boundary s) rows) ->
      let result = scan files None true [] rows in
      { result with concepts = List.sort_uniq String.compare (List.map snd files) }
  | _ -> unknown
