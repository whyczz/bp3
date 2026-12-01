(* scratchpad_io — Unix.lockf-serialized I/O for quest-scoped scratchpads
   at <git-common-dir>/bp3/scratchpad/<quest>.jsonl
   (2026-11-30-quest-scratchpad core.1, Ticket #13).
   Reads are strictly read-only (never create directories or lockfiles);
   writes hold an exclusive F_LOCK on sibling <quest>.jsonl.lock. *)

let rec mkdir_p dir =
  if dir = "" || dir = "." || dir = "/" then ()
  else if Sys.file_exists dir then begin
    if not (Sys.is_directory dir) then
      failwith ("parent path is not a directory: " ^ dir)
  end else begin
    mkdir_p (Filename.dirname dir);
    try Unix.mkdir dir 0o755
    with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let canon_dir d = try Unix.realpath d with _ -> d

let validate_quest_slug quest =
  if Store.valid_slug quest then Ok ()
  else Error ("invalid quest slug: " ^ quest)

let path_for_in ~common_dir quest =
  match validate_quest_slug quest with
  | Error _ as e -> e
  | Ok () -> Ok (Layout.scratchpad_file (canon_dir common_dir) quest)

let lock_path_for_in ~common_dir quest =
  match validate_quest_slug quest with
  | Error _ as e -> e
  | Ok () -> Ok (Layout.scratchpad_lock_file (canon_dir common_dir) quest)

let read_file_strict_opt path =
  if not (Sys.file_exists path) then None
  else
    let ic = open_in_bin path in
    Fun.protect ~finally:(fun () -> close_in_noerr ic) (fun () ->
        let n = in_channel_length ic in
        Some (really_input_string ic n))

let read_raw_in ~common_dir quest =
  match path_for_in ~common_dir quest with
  | Error _ as e -> e
  | Ok path ->
      (try
         match read_file_strict_opt path with
         | None -> Ok []
         | Some text -> Ok (Scratchpad.parse_jsonl text)
       with exn -> Error (Printexc.to_string exn))

let read_folded_in ~common_dir quest =
  match read_raw_in ~common_dir quest with
  | Error _ as e -> e
  | Ok raw -> Ok (Scratchpad.fold raw)

let write_all fd s =
  let b = Bytes.unsafe_of_string s in
  let len = Bytes.length b in
  let rec go off =
    if off < len then
      let n = Unix.write fd b off (len - off) in
      go (off + n) in
  go 0

let append_line path line =
  let fd = Unix.openfile path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_APPEND ] 0o644 in
  Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> write_all fd line)

let with_lock ~common_dir quest f =
  match path_for_in ~common_dir quest, lock_path_for_in ~common_dir quest with
  | Error msg, _ | _, Error msg -> Error (`Usage msg)
  | Ok data_path, Ok lock_path ->
      try
        mkdir_p (Filename.dirname lock_path);
        let fd = Unix.openfile lock_path [ Unix.O_CREAT; Unix.O_RDWR ] 0o644 in
        Fun.protect
          ~finally:(fun () ->
            (try Unix.lockf fd Unix.F_ULOCK 0 with _ -> ());
            Unix.close fd)
          (fun () ->
            Unix.lockf fd Unix.F_LOCK 0;
            f data_path)
      with exn -> Error (`Io (Printexc.to_string exn))

let add_in ~common_dir ~quest ~node ~author ~kind ~key ~body ~refs =
  let body = String.trim body in
  if body = "" then Error (`Usage "body must be non-empty")
  else
    let key = match key with Some k when String.trim k <> "" -> Some (String.trim k) | _ -> None in
    let node = Scratchpad.norm_node node in
    with_lock ~common_dir quest (fun data_path ->
        let existing =
          match read_file_strict_opt data_path with
          | None -> []
          | Some text -> Scratchpad.parse_jsonl text in
        let entry = {
          Scratchpad.id = Scratchpad.next_id existing;
          ts = Gitx.now_ts ();
          node;
          author;
          kind;
          key;
          body;
          refs;
          active = true;
          resolved_at = None;
          resolution = None;
          resolves_id = None;
        } in
        append_line data_path (Scratchpad.serialize_line entry);
        Ok entry)

let resolve_in ~common_dir ~quest ~key ~id ~author ~reason =
  match key, id with
  | None, None -> Error (`Usage "resolve requires --key <k> or --id <id>")
  | Some _, Some _ -> Error (`Usage "pass either --key or --id, not both")
  | _ ->
      with_lock ~common_dir quest (fun data_path ->
          let existing =
            match read_file_strict_opt data_path with
            | None -> []
            | Some text -> Scratchpad.parse_jsonl text in
          match Scratchpad.resolve_target ~entries:existing ~key ~id
                  ~ts:(Gitx.now_ts ()) ~author ~reason with
          | Error msg -> Error (`Not_found msg)
          | Ok entry ->
              append_line data_path (Scratchpad.serialize_line entry);
              Ok entry)

(* ---------- repo-rooted wrappers ---------- *)

let require_common_dir () =
  match Gitx.git_common_dir () with
  | Some gd -> Ok (canon_dir gd)
  | None -> Error "not inside a git repository"

let read_folded quest =
  match require_common_dir () with
  | Error _ -> []
  | Ok common_dir ->
      (match read_folded_in ~common_dir quest with
       | Ok entries -> entries
       | Error _ -> [])

let add ~quest ~node ~author ~kind ~key ~body ~refs =
  match require_common_dir () with
  | Error msg -> Error (`Io msg)
  | Ok common_dir -> add_in ~common_dir ~quest ~node ~author ~kind ~key ~body ~refs

let resolve ~quest ~key ~id ~author ~reason =
  match require_common_dir () with
  | Error msg -> Error (`Io msg)
  | Ok common_dir -> resolve_in ~common_dir ~quest ~key ~id ~author ~reason
