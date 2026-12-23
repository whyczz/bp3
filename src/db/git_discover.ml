(* git_discover — pure-OCaml zero-fork git repository/desk discovery and
   files-backend ref/HEAD reader in bottom-layer bp3_db.
   Walks .git / gitdir: / commondir and reads per-desk HEAD, loose refs,
   and packed-refs via Unix.stat / open_in / Unix.realpath without spawning git. *)

type repo_info = {
  toplevel : string;
  git_dir : string;
  common_dir : string;
  main_root : string;
}

type head_state =
  | Branch of string * string option
  | Detached of string

let stat_kind path =
  try Some (Unix.stat path).Unix.st_kind
  with Unix.Unix_error _ -> None

let is_dir path = stat_kind path = Some Unix.S_DIR
let is_file path = stat_kind path = Some Unix.S_REG

let canonicalize path =
  try Unix.realpath path
  with Unix.Unix_error _ -> path

let read_first_line path =
  try
    let ic = open_in path in
    Fun.protect
      ~finally:(fun () -> close_in_noerr ic)
      (fun () ->
        match input_line ic with
        | line -> Some (String.trim line)
        | exception End_of_file -> Some "")
  with Sys_error _ | Unix.Unix_error _ -> None

let strip_prefix ~prefix s =
  let plen = String.length prefix in
  let slen = String.length s in
  if slen >= plen && String.sub s 0 plen = prefix then
    Some (String.sub s plen (slen - plen))
  else None

let resolve_rel base rel =
  if Filename.is_relative rel then Filename.concat base rel else rel

let is_hex_oid s =
  let n = String.length s in
  (n = 40 || n = 64)
  &&
  let rec loop i =
    if i >= n then true
    else
      let c = s.[i] in
      ((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) && loop (i + 1)
  in
  loop 0

let is_safe_ref refname =
  let n = String.length refname in
  n > 0
  && refname.[0] <> '/'
  && not (String.contains refname '\000')
  && not (String.contains refname '\\')
  &&
  let parts = String.split_on_char '/' refname in
  List.for_all (fun seg -> seg <> "" && seg <> "." && seg <> "..") parts

let has_head dir = is_file (Filename.concat dir "HEAD")

let is_reftable info = is_dir (Filename.concat info.common_dir "reftable")

let resolve_gitdir_file dir dot_git =
  match read_first_line dot_git with
  | None -> None
  | Some line -> (
      match strip_prefix ~prefix:"gitdir:" line with
      | None -> None
      | Some raw ->
          let target = String.trim raw in
          if target = "" then None
          else
            let full = resolve_rel dir target in
            if is_dir full && has_head full then Some (canonicalize full)
            else None)

let discover start_dir =
  if start_dir = "" || not (is_dir start_dir) then None
  else
    let rec walk cur =
      if Filename.basename cur = ".git" && has_head cur then None
      else
        let dot_git = Filename.concat cur ".git" in
        match stat_kind dot_git with
        | Some Unix.S_DIR when has_head dot_git ->
            let gd = canonicalize dot_git in
            Some { toplevel = cur; git_dir = gd; common_dir = gd; main_root = cur }
        | Some Unix.S_REG -> (
            match resolve_gitdir_file cur dot_git with
            | None -> None
            | Some gd -> (
                let cd_file = Filename.concat gd "commondir" in
                match read_first_line cd_file with
                | Some raw when raw <> "" ->
                    let cd_path = resolve_rel gd raw in
                    if is_dir cd_path then
                      let cd = canonicalize cd_path in
                      let mr =
                        if Filename.basename cd = ".git" then Filename.dirname cd
                        else cd
                      in
                      Some { toplevel = cur; git_dir = gd; common_dir = cd; main_root = mr }
                    else None
                | _ ->
                    Some { toplevel = cur; git_dir = gd; common_dir = gd; main_root = cur }))
        | _ ->
            let parent = Filename.dirname cur in
            if parent = cur then None else walk parent
    in
    walk (canonicalize start_dir)

let toplevel path = Option.map (fun i -> i.toplevel) (discover path)
let common_dir path = Option.map (fun i -> i.common_dir) (discover path)
let git_dir path = Option.map (fun i -> i.git_dir) (discover path)

let is_bare_git_dir path =
  is_dir path
  && is_file (Filename.concat path "HEAD")
  && is_dir (Filename.concat path "objects")

let is_git_dir path =
  discover path <> None || is_bare_git_dir path

let read_loose_line info refname =
  let p1 = Filename.concat info.git_dir refname in
  if is_file p1 then read_first_line p1
  else
    let p2 = Filename.concat info.common_dir refname in
    if p2 <> p1 && is_file p2 then read_first_line p2 else None

let read_symref info refname =
  if is_reftable info || not (is_safe_ref refname) then None
  else
    match read_loose_line info refname with
    | Some line -> (
        match strip_prefix ~prefix:"ref:" line with
        | Some target ->
            let t = String.trim target in
            if t = "" then None else Some t
        | None -> None)
    | None -> None

let lookup_packed_refs info refname =
  let packed = Filename.concat info.common_dir "packed-refs" in
  if not (is_file packed) then None
  else
    try
      let ic = open_in packed in
      Fun.protect
        ~finally:(fun () -> close_in_noerr ic)
        (fun () ->
          let rec scan () =
            match input_line ic with
            | exception End_of_file -> None
            | raw ->
                let line = String.trim raw in
                if line = "" || line.[0] = '#' || line.[0] = '^' then scan ()
                else
                  match String.index_opt line ' ' with
                  | None -> scan ()
                  | Some sp ->
                      let oid = String.sub line 0 sp in
                      let name = String.trim (String.sub line (sp + 1) (String.length line - sp - 1)) in
                      if name = refname && is_hex_oid oid then Some oid
                      else scan ()
          in
          scan ())
    with Sys_error _ | Unix.Unix_error _ -> None

let rec resolve_ref_depth info refname depth =
  if is_reftable info || depth > 8 || not (is_safe_ref refname) then None
  else
    match read_loose_line info refname with
    | Some line -> (
        match strip_prefix ~prefix:"ref:" line with
        | Some target -> resolve_ref_depth info (String.trim target) (depth + 1)
        | None -> if is_hex_oid line then Some line else None)
    | None -> lookup_packed_refs info refname

let resolve_ref info refname = resolve_ref_depth info refname 0

let resolve_branch info branch =
  if branch = "" then None else resolve_ref info ("refs/heads/" ^ branch)

let read_head info =
  if is_reftable info then None
  else
    match read_first_line (Filename.concat info.git_dir "HEAD") with
    | None -> None
    | Some line -> (
        match strip_prefix ~prefix:"ref:" line with
        | Some raw -> (
            let target = String.trim raw in
            match strip_prefix ~prefix:"refs/heads/" target with
            | Some short when short <> "" ->
                Some (Branch (short, resolve_ref info target))
            | _ ->
                Option.map (fun oid -> Detached oid) (resolve_ref info target))
        | None -> if is_hex_oid line then Some (Detached line) else None)

let rec dir_has_regular_file dir =
  if not (is_dir dir) then false
  else
    let entries =
      try Array.to_list (Sys.readdir dir)
      with Sys_error _ | Unix.Unix_error _ -> []
    in
    List.exists
      (fun name ->
        let p = Filename.concat dir name in
        match stat_kind p with
        | Some Unix.S_REG -> true
        | Some Unix.S_DIR -> dir_has_regular_file p
        | _ -> false)
      entries

let packed_has_local_branch info =
  let packed = Filename.concat info.common_dir "packed-refs" in
  if not (is_file packed) then false
  else
    try
      let ic = open_in packed in
      Fun.protect
        ~finally:(fun () -> close_in_noerr ic)
        (fun () ->
          let rec scan () =
            match input_line ic with
            | exception End_of_file -> false
            | raw ->
                let line = String.trim raw in
                if line = "" || line.[0] = '#' || line.[0] = '^' then scan ()
                else
                  match String.index_opt line ' ' with
                  | None -> scan ()
                  | Some sp ->
                      let oid = String.sub line 0 sp in
                      let name = String.trim (String.sub line (sp + 1) (String.length line - sp - 1)) in
                      if is_hex_oid oid && strip_prefix ~prefix:"refs/heads/" name <> None then true
                      else scan ()
          in
          scan ())
    with Sys_error _ | Unix.Unix_error _ -> false

let has_local_branch info =
  if is_reftable info then false
  else
    dir_has_regular_file (Filename.concat (Filename.concat info.common_dir "refs") "heads")
    || packed_has_local_branch info
