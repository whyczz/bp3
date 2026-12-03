(* migrate_md_cli — CLI entrypoint wrapped by scripts/migrate-md-to-json.
   Usage: migrate_md_cli <repo-root> [--dry-run] [--delete-md] [--include-root] *)

let usage () =
  prerr_endline "usage: scripts/migrate-md-to-json <repo-root> [--dry-run] [--delete-md] [--include-root]";
  exit 2

let () =
  let repo_root = ref None in
  let dry_run = ref false in
  let delete_md = ref false in
  let include_root = ref false in
  let args = Array.to_list Sys.argv |> List.tl in
  let rec parse = function
    | [] -> ()
    | ("-h" | "--help") :: _ -> usage ()
    | "--dry-run" :: rest -> dry_run := true; parse rest
    | "--delete-md" :: rest -> delete_md := true; parse rest
    | "--include-root" :: rest -> include_root := true; parse rest
    | flag :: _ when String.length flag > 0 && flag.[0] = '-' ->
        prerr_endline ("migrate-md-to-json: unknown flag: " ^ flag);
        usage ()
    | path :: rest ->
        (match !repo_root with
         | None -> repo_root := Some path; parse rest
         | Some _ ->
             prerr_endline ("migrate-md-to-json: unexpected extra argument: " ^ path);
             usage ()) in
  parse args;
  let root = match !repo_root with
    | Some p -> p
    | None -> usage () in
  if not (Sys.file_exists root && Sys.is_directory root) then begin
    prerr_endline ("migrate-md-to-json: not a directory: " ^ root);
    exit 2
  end;
  let report = Migrate_md.migrate_repo
    ~repo_root:root ~dry_run:!dry_run ~delete_md:!delete_md ~include_root:!include_root in
  print_endline (Yojson.Safe.pretty_to_string report);
  match report with
  | `Assoc fs ->
      (match List.assoc_opt "ok" fs with
       | Some (`Bool true) -> exit 0
       | _ -> exit 1)
  | _ -> exit 1
