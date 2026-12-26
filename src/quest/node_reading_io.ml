open Syntax.Result_syntax
open Gitx
open Code_lookup

let history root quest node =
  let lookup db =
    match Repo_store.resolve_repo_id_for_read_in db root, Repo_store.find_by_path_in db root with
    | Some repo_id, Some repo ->
        let events = Store_db.read_node_events_in db ~repo_id ~quest ~node in
        let ledger = Store_db.events_to_ledger_text events in
        let revisions = (Store.history_of_text ledger).revisions in
        if revisions = [] then cli_not_found "handoff" (quest ^ "/" ^ node)
        else Ok (repo.name, revisions)
    | _ -> cli_not_found "repository" root in
  try
    match Db.with_db_readonly lookup with
    | None -> cli_not_found "database" "bp3"
    | Some result -> result
  with
  | Db.Error (code, json) -> Store.cli_error_of_db_error code json
  | Sqlite3.Error m ->
      cli_error Names.e_db_error (`Assoc ["detail", json_str m]) ("SQLite error: " ^ m) 1

let parent_of ~valid sha bytes =
  match String.split_on_char '\n' bytes with
  | tree :: next :: _ when String.starts_with ~prefix:"tree " tree ->
      if String.starts_with ~prefix:"parent " next then
        let parent = String.sub next 7 (String.length next - 7) in
        if valid parent then Ok (Some parent) else invalid sha ["invalid first parent"]
      else if String.starts_with ~prefix:"author " next then Ok None
      else invalid sha ["incomplete commit headers"]
  | _ -> invalid sha ["missing tree header"]

let read ~git ~record ~object_id ~cwd ~quest ~node ~commit =
  let run ~path ?missing args = git ~path ?missing args in
  let* common = run ~path:cwd ~missing:"repository"
      ["rev-parse";"--path-format=absolute";"--git-common-dir"] in
  let* common = record cwd common in
  let common = Git_discover.canonicalize common in
  let root = if Filename.basename common = ".git" then Filename.dirname common else common in
  let* format = run ~path:root ["rev-parse";"--show-object-format"] in
  let valid s = object_id s && String.length s = (if format = "sha256\n" then 64 else 40) in
  let check sha =
    let* kind = run ~path:sha ~missing:"commit" ["cat-file";"-t";sha] in
    if kind = "commit\n" then Ok () else cli_not_found "commit" sha in
  let* () = match commit with
    | Some s when not (valid s) -> cli_usage read_help
    | _ -> Ok () in
  let* repo, revisions = history root quest node in
  let* () = match commit with Some sha -> check sha | None -> Ok () in
  let* revision = match Node_reading.select revisions commit with
    | Ok r -> Ok r
    | Error No_handoff -> cli_not_found "handoff" node
    | Error Commit_mismatch ->
        cli_error Names.e_commit_mismatch
          (`Assoc ["quest",json_str quest; "node",json_str node;
                   "commit",json_str (Option.value ~default:"" commit)])
          "Choose a recorded handoff for this node." 1 in
  let sha = revision.rev_commit in
  let* () = if not (valid sha) then invalid node ["invalid handoff ID"]
    else if commit = None then check sha else Ok () in
  let* bytes = run ~path:sha ~missing:"commit" ["cat-file";"commit";sha] in
  let* parent = parent_of ~valid sha bytes in
  let* pair = match parent with
    | None -> Ok ["--root";sha]
    | Some p -> let+ () = check p in [p;sha] in
  let diff flags = run ~path:sha
      (["diff-tree";"-r";"--no-commit-id";"-M";"--no-ext-diff";"--no-textconv";
        "--no-color";"--ignore-submodules=none";"--submodule=short"] @ flags @ pair @ ["--"]) in
  let* status = diff ["--name-status";"-z"] in
  let+ patch = diff ["--binary";"-p"] in
  Render.reading_packet ~repo ~quest ~node ~revision ~parent ~status ~patch
